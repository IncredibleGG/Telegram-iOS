import Foundation

public enum LuminaSpeechDownloadError: Error, Equatable {
    /// No connection, or it broke and didn't come back.
    case offline
    /// The mirror answers, but not with the file: its HTTP status.
    case server(Int)
    /// What arrived isn't the file, and wasn't the second time either.
    case damaged
    case noSpace
    case disk(String)
    /// The file was deleted while it was on its way.
    case deleted
    /// The user stopped the download somewhere else (`stop`).
    case stopped
}

/// The models on this device, in a folder of our own, and their downloads from our mirror.
///
/// - A model gets its final name only after its checksum was right, by a rename; until then it is a `.part` that the next
///   try continues, whether the connection broke, the app was closed or the user cancelled. Read back, it is checked
///   again (`contents`), so the libraries never see a wrong or half a file.
/// - Anything may be waited for by several requests; it downloads once, and stops when nobody waits any more. What is on
///   its way is the same for everybody (`downloads`), whoever asked for it.
/// - Where the official client already has the same file, it is taken from there instead (a hard link: no download, no
///   second copy). Its folder is only read: its library deletes what its own list doesn't name, which is why ours has
///   to be another.
///
/// Any thread. Callbacks come on `callbackQueue`.
public final class LuminaSpeechModelStore {
    /// Posted on the main queue when a model has arrived or gone.
    public static let didChange = Notification.Name("LuminaSpeechModelStoreDidChange")
    /// Posted on the main queue when `downloads` is another.
    public static let downloadsDidChange = Notification.Name("LuminaSpeechModelStoreDownloadsDidChange")

    /// Someone waiting for models.
    public final class Request {
        private let lock = NSLock()
        private var isStopped = false
        fileprivate var stop: (() -> Void)?

        fileprivate init() {
        }

        /// Not waiting any more: none of the callbacks comes after this.
        public func cancel() {
            self.lock.lock()
            let wasStopped = self.isStopped
            self.isStopped = true
            self.lock.unlock()
            if !wasStopped {
                self.stop?()
            }
        }

        fileprivate var isCancelled: Bool {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return self.isStopped
        }
    }

    /// A request on the store's queue.
    private final class Waiter {
        let request: Request
        let models: [LuminaSpeechModel]
        var missing: Set<LuminaSpeechModel>
        let progress: (Double) -> Void
        let completion: (Result<Void, LuminaSpeechDownloadError>) -> Void
        /// The last whole percent told.
        var percent = -1

        init(request: Request, models: [LuminaSpeechModel], progress: @escaping (Double) -> Void, completion: @escaping (Result<Void, LuminaSpeechDownloadError>) -> Void) {
            self.request = request
            self.models = models
            self.missing = Set(models)
            self.progress = progress
            self.completion = completion
        }
    }

    /// A download on the store's queue.
    private final class Transfer {
        let model: LuminaSpeechModel
        var task: URLSessionDataTask?
        var output: FileHandle?
        /// Bytes of the gzipped file that are here.
        var received: Int64 = 0
        /// The most of them there have been: a server that begins with the first byte each time brings the same ones again.
        var furthest: Int64 = 0
        /// Tries in a row that got no further.
        var failures = 0
        /// Times that the finished file was the wrong one.
        var wrongFiles = 0
        var retry: DispatchWorkItem?

        init(model: LuminaSpeechModel) {
            self.model = model
        }
    }

    /// The session keeps its delegate for as long as it lives, so that isn't the store itself.
    private final class Relay: NSObject, URLSessionDataDelegate {
        weak var store: LuminaSpeechModelStore?

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            completionHandler(self.store?.accepts(response, for: dataTask) == true ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            self.store?.received(data, for: dataTask)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            self.store?.ended(task, error: error)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }
    }

    private let folder: URL
    private let officialFolder: URL?
    private let callbackQueue: DispatchQueue
    private let retryDelays: [Double]
    private let log: ((String) -> Void)?
    private let queue = DispatchQueue(label: "luminagram.speech-models", qos: .userInitiated)
    private let relay = Relay()
    private let session: URLSession

    // On the queue.
    private var transfers: [LuminaSpeechModel: Transfer] = [:] {
        didSet {
            self.updateDownloads()
        }
    }
    private var waiters: [Waiter] = []

    // Any thread.
    private let downloadsLock = NSLock()
    private var downloadPercents: [LuminaSpeechModel: Int] = [:]
    private let refusedLock = NSLock()
    /// Files of the official client that have the right name and size but another content.
    private var refusedOfficialFiles = Set<String>()

    /// - Parameters:
    ///   - folder: ours alone: what the manifest doesn't name is removed from it.
    ///   - officialFolder: where the official client keeps its models, to take the same ones from.
    ///   - retryDelays: how long to wait before each new try after the connection failed; then it is given up.
    public init(folder: URL, officialFolder: URL?, configuration: URLSessionConfiguration = .ephemeral, callbackQueue: DispatchQueue = .main, retryDelays: [Double] = [1.0, 3.0], log: ((String) -> Void)? = nil) {
        self.folder = folder
        self.officialFolder = officialFolder
        self.callbackQueue = callbackQueue
        self.retryDelays = retryDelays
        self.log = log

        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30.0
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = self.queue
        self.session = URLSession(configuration: configuration, delegate: self.relay, delegateQueue: delegateQueue)
        self.relay.store = self

        self.queue.async {
            self.tidy()
        }
    }

    deinit {
        self.session.invalidateAndCancel()
    }

    // MARK: - What is here

    /// Whether the model is on the device, here or with the official client (then `take` makes it ours).
    public func isDownloaded(_ model: LuminaSpeechModel) -> Bool {
        return self.isHere(model) || !self.officialFiles(of: model).isEmpty
    }

    /// The models in our own folder, in the manifest's order.
    public var downloaded: [LuminaSpeechModel] {
        return LuminaSpeechManifest.models.filter(self.isHere)
    }

    /// The languages (tinylid's labels) whose recognizer is on the device.
    public var downloadedLanguages: Set<String> {
        return Set(LuminaSpeechManifest.recognizers.filter(self.isDownloaded).flatMap(LuminaSpeechManifest.heardLabels(of:)))
    }

    private func isHere(_ model: LuminaSpeechModel) -> Bool {
        return LuminaSpeechFiles.size(self.url(of: model)) == model.rawSize
    }

    /// The model's bytes, checked; nil (and the file gone) when they aren't what they were. Blocking.
    public func contents(of model: LuminaSpeechModel) -> Data? {
        let url = self.url(of: model)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        guard LuminaSpeechFiles.matches(data, size: model.rawSize, sha256: model.rawSha256) else {
            self.log?("\(model.name) changed on the disk: removed")
            self.queue.sync {
                try? FileManager.default.removeItem(at: url)
                self.changed()
            }
            return nil
        }
        return data
    }

    /// The models that are on their way now, whoever asked for them, and how far each is: 0...1, in whole percents.
    public var downloads: [LuminaSpeechModel: Double] {
        self.downloadsLock.lock()
        defer {
            self.downloadsLock.unlock()
        }
        return self.downloadPercents.mapValues { Double($0) / 100.0 }
    }

    private func updateDownloads() {
        let percents = self.transfers.mapValues { LuminaSpeechModelStore.percent($0.received, of: $0.model.gzSize) }
        self.downloadsLock.lock()
        let isChanged = self.downloadPercents != percents
        self.downloadPercents = percents
        self.downloadsLock.unlock()
        if isChanged {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: LuminaSpeechModelStore.downloadsDidChange, object: nil)
            }
        }
    }

    private static func percent(_ received: Int64, of total: Int64) -> Int {
        return total > 0 ? Int(received * 100 / total) : 0
    }

    // MARK: - Getting models

    /// Whether `models` are all here without downloading anything; those the official client has are taken over.
    public func take(_ models: [LuminaSpeechModel], completion: @escaping (Bool) -> Void) {
        self.queue.async {
            let isHere = self.missing(of: models).isEmpty
            self.callbackQueue.async {
                completion(isHere)
            }
        }
    }

    /// Gets `models`, downloading what isn't here. `progress`: 0...1 of all that has to be downloaded, in whole percents;
    /// never called when nothing has to. `completion` comes once, unless the request is cancelled before.
    public func ensure(_ models: [LuminaSpeechModel], progress: @escaping (Double) -> Void, completion: @escaping (Result<Void, LuminaSpeechDownloadError>) -> Void) -> Request {
        let request = Request()
        request.stop = { [weak self] in
            self?.queue.async {
                self?.leave(request)
            }
        }
        self.queue.async {
            guard !request.isCancelled else {
                return
            }
            let missing = self.missing(of: models)
            let waiter = Waiter(request: request, models: missing, progress: progress, completion: completion)
            guard !missing.isEmpty else {
                self.finish(waiter, .success(Void()))
                return
            }
            self.waiters.append(waiter)
            let new = missing.filter { self.transfers[$0] == nil }.map(Transfer.init(model:))
            for transfer in new {
                self.transfers[transfer.model] = transfer
            }
            // One that fails at once ends the request, and the others with it.
            for transfer in new where self.transfers[transfer.model] === transfer {
                self.start(transfer)
            }
            if self.waiters.contains(where: { $0 === waiter }) {
                self.report(to: waiter)
            }
        }
        return request
    }

    /// Stops the downloads of `models`, whoever waits for them: they are told `.stopped`. What has arrived of them stays,
    /// for the next try.
    public func stop(_ models: [LuminaSpeechModel]) {
        self.queue.async {
            for model in models {
                if let transfer = self.transfers[model] {
                    self.fail(transfer, .stopped)
                }
            }
        }
    }

    /// Removes the models and what is downloaded of them. Whoever waits for one is told `.deleted`.
    public func delete(_ models: [LuminaSpeechModel]) {
        self.queue.async {
            for model in models {
                let transfer = self.transfers[model]
                transfer.map(self.disconnect)
                try? FileManager.default.removeItem(at: self.url(of: model))
                try? FileManager.default.removeItem(at: self.partURL(of: model))
                self.log?("\(model.name) deleted")
                if let transfer {
                    self.fail(transfer, .deleted)
                }
            }
            self.changed()
        }
    }

    // MARK: - Files

    /// Named after the checksum too: a model of another version is another file.
    private func url(of model: LuminaSpeechModel) -> URL {
        return self.folder.appendingPathComponent("\(model.rawSha256.prefix(12))-\(model.name)")
    }

    private func partURL(of model: LuminaSpeechModel) -> URL {
        return self.folder.appendingPathComponent("\(model.gzSha256.prefix(12))-\(model.file).part")
    }

    /// Being unzipped or copied: removed at the next launch if that never ends.
    private func unfinishedURL(of model: LuminaSpeechModel) -> URL {
        return self.url(of: model).appendingPathExtension("unfinished")
    }

    /// The folder, without what an earlier version of the app or a crash left in it.
    private func tidy() {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: self.folder, withIntermediateDirectories: true)
        var folder = self.folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        var names = Set<String>()
        for model in LuminaSpeechManifest.models {
            names.insert(self.url(of: model).lastPathComponent)
            names.insert(self.partURL(of: model).lastPathComponent)
        }
        for name in (try? fileManager.contentsOfDirectory(atPath: self.folder.path)) ?? [] where !names.contains(name) {
            self.log?("removing the leftover \(name)")
            try? fileManager.removeItem(at: self.folder.appendingPathComponent(name))
        }
    }

    private func changed() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: LuminaSpeechModelStore.didChange, object: nil)
        }
    }

    /// The official client's copies of the model, by name and size ("<document id>-zh.tzf"); what is in them is checked
    /// when one is taken. One that was refused then is no copy of it: the model still has to be downloaded.
    private func officialFiles(of model: LuminaSpeechModel) -> [URL] {
        guard let officialFolder = self.officialFolder, let names = try? FileManager.default.contentsOfDirectory(atPath: officialFolder.path) else {
            return []
        }
        self.refusedLock.lock()
        let refused = self.refusedOfficialFiles
        self.refusedLock.unlock()
        return names.filter { $0.hasSuffix("-\(model.name)") }.sorted().map { officialFolder.appendingPathComponent($0) }.filter { !refused.contains($0.path) && LuminaSpeechFiles.size($0) == model.rawSize }
    }

    private func takeOfficialFile(of model: LuminaSpeechModel) -> Bool {
        let fileManager = FileManager.default
        for source in self.officialFiles(of: model) {
            guard LuminaSpeechFiles.matches(source, size: model.rawSize, sha256: model.rawSha256) else {
                self.refusedLock.lock()
                self.refusedOfficialFiles.insert(source.path)
                self.refusedLock.unlock()
                // Until now it counted as downloaded, and lists say so.
                self.changed()
                continue
            }
            let unfinished = self.unfinishedURL(of: model)
            do {
                try? fileManager.removeItem(at: unfinished)
                do {
                    try fileManager.linkItem(at: source, to: unfinished)
                } catch {
                    try fileManager.copyItem(at: source, to: unfinished)
                }
                try LuminaSpeechFiles.rename(unfinished, to: self.url(of: model))
                try? fileManager.removeItem(at: self.partURL(of: model))
                self.log?("\(model.name) taken from the official client")
                self.changed()
                return true
            } catch {
                try? fileManager.removeItem(at: unfinished)
            }
        }
        return false
    }

    private func missing(of models: [LuminaSpeechModel]) -> [LuminaSpeechModel] {
        // One that is on its way already stays so: its file is being written.
        return models.filter { !self.isHere($0) && (self.transfers[$0] != nil || !self.takeOfficialFile(of: $0)) }
    }

    // MARK: - Waiting

    private func finish(_ waiter: Waiter, _ result: Result<Void, LuminaSpeechDownloadError>) {
        self.waiters.removeAll(where: { $0 === waiter })
        self.callbackQueue.async {
            if !waiter.request.isCancelled {
                waiter.completion(result)
            }
        }
    }

    private func leave(_ request: Request) {
        self.waiters.removeAll(where: { $0.request === request })
        self.stopUnwanted()
    }

    private func stopUnwanted() {
        for transfer in Array(self.transfers.values) where !self.waiters.contains(where: { $0.missing.contains(transfer.model) }) {
            self.log?("\(transfer.model.file) stopped at \(transfer.received) of \(transfer.model.gzSize) bytes")
            self.disconnect(transfer)
            self.transfers.removeValue(forKey: transfer.model)
        }
    }

    private func report(to waiter: Waiter) {
        var total: Int64 = 0
        var received: Int64 = 0
        for model in waiter.models {
            total += model.gzSize
            received += waiter.missing.contains(model) ? (self.transfers[model]?.received ?? 0) : model.gzSize
        }
        let percent = LuminaSpeechModelStore.percent(received, of: total)
        guard percent != waiter.percent else {
            return
        }
        waiter.percent = percent
        self.callbackQueue.async {
            if !waiter.request.isCancelled {
                waiter.progress(Double(percent) / 100.0)
            }
        }
    }

    private func report(_ model: LuminaSpeechModel) {
        self.updateDownloads()
        for waiter in self.waiters where waiter.missing.contains(model) {
            self.report(to: waiter)
        }
    }

    // MARK: - Downloading

    private func transfer(of task: URLSessionTask) -> Transfer? {
        return self.transfers.values.first(where: { $0.task === task })
    }

    private func start(_ transfer: Transfer) {
        let model = transfer.model
        let part = self.partURL(of: model)
        let fileManager = FileManager.default
        var received = LuminaSpeechFiles.size(part) ?? 0
        if received > model.gzSize {
            try? fileManager.removeItem(at: part)
            received = 0
        }
        transfer.received = received
        if received == model.gzSize {
            self.complete(transfer)
            return
        }
        do {
            if !fileManager.fileExists(atPath: part.path) {
                try Data().write(to: part)
            }
            let output = try FileHandle(forWritingTo: part)
            try output.seekToEnd()
            transfer.output = output
        } catch {
            self.fail(transfer, LuminaSpeechModelStore.diskError(error))
            return
        }
        var request = URLRequest(url: model.url, cachePolicy: .reloadIgnoringLocalCacheData)
        // As it is stored: the checksum is that of the gzipped file.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if received > 0 {
            request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range")
        }
        self.log?("\(model.file): downloading from byte \(received) of \(model.gzSize)")
        let task = self.session.dataTask(with: request)
        transfer.task = task
        self.report(model)
        task.resume()
    }

    private func disconnect(_ transfer: Transfer) {
        let task = transfer.task
        // First: what the task still says isn't listened to any more.
        transfer.task = nil
        task?.cancel()
        transfer.retry?.cancel()
        transfer.retry = nil
        try? transfer.output?.close()
        transfer.output = nil
    }

    private func accepts(_ response: URLResponse, for task: URLSessionTask) -> Bool {
        guard let transfer = self.transfer(of: task) else {
            return false
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        switch status {
        case 206:
            // The rest of the file, if it is the rest that was asked for.
            if transfer.received > 0, let range = http?.value(forHTTPHeaderField: "Content-Range"), range.hasPrefix("bytes \(transfer.received)-") {
                return true
            }
            self.disconnect(transfer)
            self.startOver(transfer)
            return false
        case 200:
            // The whole file, whatever was asked for.
            if transfer.received > 0 {
                do {
                    try transfer.output?.truncate(atOffset: 0)
                    transfer.received = 0
                } catch {
                    self.disconnect(transfer)
                    self.fail(transfer, LuminaSpeechModelStore.diskError(error))
                    return false
                }
            }
            if response.expectedContentLength >= 0 && response.expectedContentLength != transfer.model.gzSize {
                self.disconnect(transfer)
                self.startOver(transfer)
                return false
            }
            return true
        case 416:
            // Nothing after the bytes here: they aren't this file's.
            self.disconnect(transfer)
            self.startOver(transfer)
            return false
        default:
            self.log?("\(transfer.model.file): the mirror answers \(status)")
            self.disconnect(transfer)
            if status == 408 || status == 429 || status >= 500 {
                self.tryAgain(transfer, .server(status))
            } else {
                self.fail(transfer, .server(status))
            }
            return false
        }
    }

    private func received(_ data: Data, for task: URLSessionTask) {
        guard let transfer = self.transfer(of: task) else {
            return
        }
        guard transfer.received + Int64(data.count) <= transfer.model.gzSize else {
            self.disconnect(transfer)
            self.startOver(transfer)
            return
        }
        do {
            try transfer.output?.write(contentsOf: data)
        } catch {
            self.disconnect(transfer)
            self.fail(transfer, LuminaSpeechModelStore.diskError(error))
            return
        }
        transfer.received += Int64(data.count)
        if transfer.received > transfer.furthest {
            transfer.furthest = transfer.received
            transfer.failures = 0
        }
        self.report(transfer.model)
    }

    private func ended(_ task: URLSessionTask, error: Error?) {
        guard let transfer = self.transfer(of: task) else {
            return
        }
        self.disconnect(transfer)
        if transfer.received == transfer.model.gzSize {
            self.complete(transfer)
        } else {
            self.log?("\(transfer.model.file): the connection ended at byte \(transfer.received)\(error.map { " (\(($0 as NSError).domain) \(($0 as NSError).code))" } ?? "")")
            self.tryAgain(transfer, .offline)
        }
    }

    private func tryAgain(_ transfer: Transfer, _ error: LuminaSpeechDownloadError) {
        guard transfer.failures < self.retryDelays.count else {
            self.fail(transfer, error)
            return
        }
        let delay = self.retryDelays[transfer.failures]
        transfer.failures += 1
        let retry = DispatchWorkItem { [weak self, weak transfer] in
            guard let self, let transfer, self.transfers[transfer.model] === transfer else {
                return
            }
            transfer.retry = nil
            self.start(transfer)
        }
        transfer.retry = retry
        self.queue.asyncAfter(deadline: .now() + delay, execute: retry)
    }

    /// What is here isn't the file: once more from its first byte, then it is given up.
    private func startOver(_ transfer: Transfer) {
        try? FileManager.default.removeItem(at: self.partURL(of: transfer.model))
        transfer.received = 0
        transfer.furthest = 0
        transfer.wrongFiles += 1
        if transfer.wrongFiles < 2 {
            self.log?("\(transfer.model.file): not the file it should be, once more")
            self.start(transfer)
        } else {
            self.fail(transfer, .damaged)
        }
    }

    /// All its bytes are here: checked, unzipped, checked again, and only then under its name.
    private func complete(_ transfer: Transfer) {
        let model = transfer.model
        let part = self.partURL(of: model)
        guard LuminaSpeechFiles.matches(part, size: model.gzSize, sha256: model.gzSha256) else {
            self.startOver(transfer)
            return
        }
        let unfinished = self.unfinishedURL(of: model)
        do {
            try LuminaSpeechFiles.unzip(part, to: unfinished, size: model.rawSize, sha256: model.rawSha256)
            try LuminaSpeechFiles.rename(unfinished, to: self.url(of: model))
        } catch {
            try? FileManager.default.removeItem(at: unfinished)
            let failure = LuminaSpeechFiles.failure(error)
            if failure == .damaged {
                try? FileManager.default.removeItem(at: part)
            }
            self.fail(transfer, LuminaSpeechModelStore.diskError(failure))
            return
        }
        try? FileManager.default.removeItem(at: part)
        self.log?("\(model.name) is here")
        self.transfers.removeValue(forKey: model)
        self.changed()
        for waiter in self.waiters where waiter.missing.contains(model) {
            waiter.missing.remove(model)
            self.report(to: waiter)
            if waiter.missing.isEmpty {
                self.finish(waiter, .success(Void()))
            }
        }
    }

    private func fail(_ transfer: Transfer, _ error: LuminaSpeechDownloadError) {
        self.log?("\(transfer.model.file): given up (\(error))")
        self.disconnect(transfer)
        self.transfers.removeValue(forKey: transfer.model)
        for waiter in self.waiters where waiter.missing.contains(transfer.model) {
            self.finish(waiter, .failure(error))
        }
        self.stopUnwanted()
    }

    private static func diskError(_ error: Error) -> LuminaSpeechDownloadError {
        switch LuminaSpeechFiles.failure(error) {
        case .damaged:
            return .damaged
        case .noSpace:
            return .noSpace
        case let .disk(reason):
            return .disk(reason)
        }
    }
}
