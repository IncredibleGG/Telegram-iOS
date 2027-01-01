import Foundation
import XCTest
import CryptoKit
import zlib
import LuminaSpeechEngine

/// The test's files, from its runfiles: this module's data, the clips of the official dictation's tests, and the models
/// of `third-party/tinyasr`.
enum TestFiles {
    /// A workspace-relative path: Bazel starts a test in `$TEST_SRCDIR/$TEST_WORKSPACE`.
    static func url(_ path: String) -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let root = environment["TEST_SRCDIR"], let workspace = environment["TEST_WORKSPACE"] {
            return URL(fileURLWithPath: root).appendingPathComponent(workspace).appendingPathComponent(path)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(path)
    }

    static func json(_ name: String) throws -> [String: Any] {
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: TestFiles.url("submodules/TelegramUI/Components/Chat/LuminaSpeechEngine/Tests/Data/\(name)"))) as? [String: Any])
    }

    /// A model as the mirror serves it, gzipped.
    static func model(_ file: String) throws -> Data {
        return try Data(contentsOf: TestFiles.url("third-party/tinyasr/tinyasr/models/\(file)"), options: .mappedIfSafe)
    }

    /// A clip (WAV, 16 kHz mono, 16 bit; one of the system's voices speaks it) as the recognizer takes it: this module's
    /// own, or one of the official dictation's (its `make-clips.sh` says what is spoken).
    static func clip(_ name: String, of module: String = "ChatInputDictationEngine") throws -> [Float] {
        let data = try Data(contentsOf: TestFiles.url("submodules/TelegramUI/Components/Chat/\(module)/Tests/Clips/\(name).wav"))
        return try data.withUnsafeBytes { bytes -> [Float] in
            // From chunk to chunk, up to the one with the sound.
            var offset = 12
            while offset + 8 <= bytes.count {
                let size = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)))
                let body = offset + 8
                if bytes[offset ..< offset + 4].elementsEqual("data".utf8) {
                    return stride(from: body, to: min(body + size, bytes.count) - 1, by: 2).map { Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self))) / 32768.0 }
                }
                offset = body + size + size % 2
            }
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    static func temporaryFolder() -> URL {
        return FileManager.default.temporaryDirectory.appendingPathComponent("lumina-speech-\(UUID().uuidString)", isDirectory: true)
    }
}

/// A small file pretending to be a model of the mirror.
struct FakeModel {
    let raw: Data
    let zipped: Data
    let model: LuminaSpeechModel

    init(_ name: String, seed: UInt8, count: Int = 300_000, claimedRawSize: Int64? = nil) {
        // Nothing zlib could make small: the download has to have a length to be cut in.
        var state = UInt32(seed) &+ 1
        var raw = Data(capacity: count)
        for _ in 0 ..< count {
            state = state &* 1664525 &+ 1013904223
            raw.append(UInt8(truncatingIfNeeded: state >> 24))
        }
        self.init(name, raw: raw, claimedRawSize: claimedRawSize)
    }

    init(_ name: String, raw: Data, claimedRawSize: Int64? = nil, claimedRawSha256: String? = nil) {
        self.raw = raw
        self.zipped = FakeModel.gzip(raw)
        self.model = LuminaSpeechModel(file: "\(name).gz", kind: .recognizer, languages: [], gzSize: Int64(self.zipped.count), gzSha256: FakeModel.sha256(self.zipped), rawSize: claimedRawSize ?? Int64(raw.count), rawSha256: claimedRawSha256 ?? FakeModel.sha256(raw))
    }

    static func sha256(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func gzip(_ data: Data) -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gz")
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        let file = gzopen(url.path, "wb")
        data.withUnsafeBytes { bytes in
            _ = gzwrite(file, bytes.baseAddress, UInt32(bytes.count))
        }
        gzclose(file)
        return (try? Data(contentsOf: url)) ?? Data()
    }
}

/// The mirror, in this process: no test uses the network.
final class FakeMirror: URLProtocol {
    struct Answer {
        var status = 200
        /// Whether the server sends the rest when it is asked for the rest (`Range`).
        var honorsRange = true
        /// The connection breaks after this many bytes of the answer.
        var breaksAfter: Int?
        /// The answer ends after this many bytes, with the length the whole would have.
        var endsAfter: Int?
        /// A byte of the file that is another.
        var wrongByte: Int?
        /// Sent in place of the file.
        var body: Data?
        /// Nothing comes after the first half, until the download is stopped.
        var stallsHalfway = false
    }

    private static let lock = NSLock()
    private static var files: [String: Data] = [:]
    private static var answers: [String: [Answer]] = [:]
    private static var requests: [(path: String, range: String?)] = []

    private var isStopped = false

    static func reset() {
        FakeMirror.lock.lock()
        FakeMirror.files = [:]
        FakeMirror.answers = [:]
        FakeMirror.requests = []
        FakeMirror.lock.unlock()
    }

    /// Serves `data` for the model. `answers`: how the first requests go; the ones after them go well.
    static func serve(_ data: Data, for model: LuminaSpeechModel, answers: [Answer] = []) {
        FakeMirror.lock.lock()
        FakeMirror.files[model.url.path] = data
        FakeMirror.answers[model.url.path] = answers
        FakeMirror.lock.unlock()
    }

    /// The `Range` of each request for the model so far.
    static func ranges(_ model: LuminaSpeechModel) -> [String?] {
        FakeMirror.lock.lock()
        defer {
            FakeMirror.lock.unlock()
        }
        return FakeMirror.requests.filter { $0.path == model.url.path }.map(\.range)
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeMirror.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        guard let client = self.client, let url = self.request.url else {
            return
        }
        let range = self.request.value(forHTTPHeaderField: "Range")
        FakeMirror.lock.lock()
        FakeMirror.requests.append((url.path, range))
        let file = FakeMirror.files[url.path]
        var answer = Answer()
        if var answers = FakeMirror.answers[url.path], !answers.isEmpty {
            answer = answers.removeFirst()
            FakeMirror.answers[url.path] = answers
        }
        FakeMirror.lock.unlock()

        guard var body = answer.body ?? file, answer.status < 400 else {
            let response = HTTPURLResponse(url: url, statusCode: file == nil ? 404 : answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"])!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            return
        }
        if let wrongByte = answer.wrongByte {
            body[body.startIndex + wrongByte] ^= 0x5a
        }
        var status = answer.status
        var headers: [String: String] = [:]
        if answer.honorsRange, let range, let first = Int(range.dropFirst("bytes=".count).dropLast()) {
            status = 206
            headers["Content-Range"] = "bytes \(first)-\(body.count - 1)/\(body.count)"
            body = body.subdata(in: body.startIndex + first ..< body.endIndex)
        }
        headers["Content-Length"] = "\(body.count)"
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)

        let end = min(body.count, answer.breaksAfter ?? answer.endsAfter ?? (answer.stallsHalfway ? body.count / 2 : body.count))
        var offset = 0
        while offset < end && !self.isStopped {
            let next = min(offset + 64 * 1024, end)
            client.urlProtocol(self, didLoad: body.subdata(in: body.startIndex + offset ..< body.startIndex + next))
            offset = next
        }
        if answer.stallsHalfway {
            return
        }
        if answer.breaksAfter != nil {
            // The session drops what it hasn't handed on when a protocol fails: a broken connection doesn't.
            Thread.sleep(forTimeInterval: 0.1)
            client.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        self.isStopped = true
    }
}
