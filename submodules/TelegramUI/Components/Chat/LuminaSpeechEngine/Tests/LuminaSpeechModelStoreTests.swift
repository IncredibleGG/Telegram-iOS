import Foundation
import XCTest
import LuminaSpeechEngine

final class LuminaSpeechModelStoreTests: XCTestCase {
    private var folder: URL!
    private var officialFolder: URL!

    override func setUp() {
        super.setUp()
        FakeMirror.reset()
        self.folder = TestFiles.temporaryFolder()
        self.officialFolder = TestFiles.temporaryFolder()
        try! FileManager.default.createDirectory(at: self.officialFolder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: self.folder)
        try? FileManager.default.removeItem(at: self.officialFolder)
        super.tearDown()
    }

    private func store() -> LuminaSpeechModelStore {
        return LuminaSpeechModelStore(folder: self.folder, officialFolder: self.officialFolder, configuration: FakeMirror.configuration, retryDelays: [0.01, 0.01])
    }

    private var files: [String] {
        return ((try? FileManager.default.contentsOfDirectory(atPath: self.folder.path)) ?? []).sorted()
    }

    /// Waits for the models; the percents told on the way.
    @discardableResult
    private func get(_ models: [LuminaSpeechModel], from store: LuminaSpeechModelStore) -> (result: Result<Void, LuminaSpeechDownloadError>?, progress: [Double]) {
        let done = self.expectation(description: "the models")
        var result: Result<Void, LuminaSpeechDownloadError>?
        var progress: [Double] = []
        let request = store.ensure(models, progress: { progress.append($0) }, completion: {
            XCTAssertNil(result)
            result = $0
            done.fulfill()
        })
        self.wait(for: [done], timeout: 20.0)
        withExtendedLifetime(request) {
        }
        return (result, progress)
    }

    private func assertSuccess(_ result: Result<Void, LuminaSpeechDownloadError>?, file: StaticString = #filePath, line: UInt = #line) {
        guard case .success? = result else {
            XCTFail("\(String(describing: result))", file: file, line: line)
            return
        }
    }

    private func assertFailure(_ result: Result<Void, LuminaSpeechDownloadError>?, _ error: LuminaSpeechDownloadError, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .failure(failure)? = result else {
            XCTFail("\(String(describing: result))", file: file, line: line)
            return
        }
        XCTAssertEqual(failure, error, file: file, line: line)
    }

    func testADownload() {
        let first = FakeModel("first.tzf", seed: 1)
        let second = FakeModel("second.tzf", seed: 2, count: 100_000)
        FakeMirror.serve(first.zipped, for: first.model)
        FakeMirror.serve(second.zipped, for: second.model)
        let store = self.store()
        XCTAssertFalse(store.isDownloaded(first.model))
        let changed = self.expectation(forNotification: LuminaSpeechModelStore.didChange, object: nil)
        let (result, progress) = self.get([first.model, second.model], from: store)
        self.assertSuccess(result)
        self.wait(for: [changed], timeout: 5.0)
        XCTAssertEqual(progress.first, 0.0)
        XCTAssertEqual(progress.last, 1.0)
        XCTAssertEqual(progress, progress.sorted())
        XCTAssertEqual(store.contents(of: first.model), first.raw)
        XCTAssertEqual(store.contents(of: second.model), second.raw)
        XCTAssertEqual(self.files.count, 2, "\(self.files)")

        // Here already: nothing is asked of the mirror, and no progress is shown.
        let again = self.get([first.model, second.model], from: store)
        self.assertSuccess(again.result)
        XCTAssertEqual(again.progress, [])
        XCTAssertEqual(FakeMirror.ranges(first.model).count, 1)
    }

    /// The end of the file never comes: it isn't used, and the next try asks for the rest only.
    func testATruncatedDownloadIsRefusedAndContinued() {
        let fake = FakeModel("model.tzf", seed: 3)
        let cut = FakeMirror.Answer(endsAfter: 200_000)
        let nothing = FakeMirror.Answer(breaksAfter: 0)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [cut, nothing, nothing, nothing])
        let store = self.store()
        self.assertFailure(self.get([fake.model], from: store).result, .offline)
        XCTAssertFalse(store.isDownloaded(fake.model))
        XCTAssertNil(store.contents(of: fake.model))
        XCTAssertEqual(self.files.count, 1, "the part that is here stays: \(self.files)")

        let (result, progress) = self.get([fake.model], from: store)
        self.assertSuccess(result)
        XCTAssertGreaterThan(progress.first ?? 0.0, 0.5)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        XCTAssertEqual(FakeMirror.ranges(fake.model).last, "bytes=200000-")
        XCTAssertEqual(self.files.count, 1)
    }

    /// A connection that breaks is picked up again without the user.
    func testABrokenConnectionIsPickedUp() {
        let fake = FakeModel("model.tzf", seed: 4)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(breaksAfter: 100_000), FakeMirror.Answer(breaksAfter: 70_000)])
        let store = self.store()
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        XCTAssertEqual(FakeMirror.ranges(fake.model), [nil, "bytes=100000-", "bytes=170000-"])
    }

    /// One wrong byte: refused, downloaded once more, and then given up, leaving nothing behind.
    func testAnAlteredDownloadIsRefused() {
        let fake = FakeModel("model.tzf", seed: 5)
        let altered = FakeMirror.Answer(wrongByte: 150_000)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [altered, altered])
        let store = self.store()
        self.assertFailure(self.get([fake.model], from: store).result, .damaged)
        XCTAssertFalse(store.isDownloaded(fake.model))
        XCTAssertNil(store.contents(of: fake.model))
        XCTAssertEqual(self.files, [])
        XCTAssertEqual(FakeMirror.ranges(fake.model), [nil, nil])

        // Right the second time.
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [altered])
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
    }

    /// Something else in place of the file, longer or shorter (a page of an access point).
    func testAnotherFileIsRefused() {
        let fake = FakeModel("model.tzf", seed: 6)
        for body in [Data("<html>Sign in</html>".utf8), fake.zipped + Data(count: 10)] {
            FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(body: body), FakeMirror.Answer(body: body)])
            let store = self.store()
            self.assertFailure(self.get([fake.model], from: store).result, .damaged)
            XCTAssertFalse(store.isDownloaded(fake.model))
            XCTAssertEqual(self.files, [])
        }
    }

    /// The zip file is the right one, but what is in it isn't the model: longer than it, or as long but another.
    func testAnotherContentIsRefused() {
        let long = FakeModel("long.tzf", raw: Data(count: 50_000_000), claimedRawSize: 1_000_000)
        let other = FakeModel("other.tzf", raw: Data(count: 1_000_000), claimedRawSha256: FakeModel.sha256(Data(count: 1_000_001)))
        let store = self.store()
        for fake in [long, other] {
            FakeMirror.serve(fake.zipped, for: fake.model)
            self.assertFailure(self.get([fake.model], from: store).result, .damaged)
            XCTAssertFalse(store.isDownloaded(fake.model))
            XCTAssertEqual(self.files, [])
        }
    }

    /// A server that sends all of it when asked for the rest.
    func testAServerWithoutRanges() {
        let fake = FakeModel("model.tzf", seed: 7)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(breaksAfter: 100_000), FakeMirror.Answer(honorsRange: false)])
        let store = self.store()
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
    }

    /// Such a server that never gets to the end of the file, whether its answer just ends or the connection breaks: it
    /// isn't asked for ever.
    func testAServerThatGetsNoFurther() {
        let fake = FakeModel("model.tzf", seed: 18)
        for answer in [FakeMirror.Answer(honorsRange: false, endsAfter: 200_000), FakeMirror.Answer(honorsRange: false, breaksAfter: 200_000)] {
            FakeMirror.reset()
            FakeMirror.serve(fake.zipped, for: fake.model, answers: Array(repeating: answer, count: 20))
            let store = self.store()
            self.assertFailure(self.get([fake.model], from: store).result, .offline)
            XCTAssertFalse(store.isDownloaded(fake.model))
            XCTAssertEqual(FakeMirror.ranges(fake.model).count, 3)
            store.delete([fake.model])
        }

        // A little further each time is enough, however often it breaks.
        FakeMirror.serve(fake.zipped, for: fake.model, answers: (1 ... 5).map { FakeMirror.Answer(honorsRange: false, breaksAfter: $0 * 50_000) })
        let store = self.store()
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
    }

    func testAMissingFile() {
        let fake = FakeModel("model.tzf", seed: 8)
        let store = self.store()
        self.assertFailure(self.get([fake.model], from: store).result, .server(404))
        XCTAssertEqual(FakeMirror.ranges(fake.model).count, 1)
        // Busy for a moment: tried again.
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(status: 503)])
        self.assertSuccess(self.get([fake.model], from: store).result)
    }

    /// Two messages waiting for one model: one download. It goes on for the one that still waits, stops with the last,
    /// and the next one continues it.
    func testCancelling() {
        let fake = FakeModel("model.tzf", seed: 9)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(stallsHalfway: true)])
        let store = self.store()
        let halfway = self.expectation(description: "halfway")
        halfway.expectedFulfillmentCount = 2
        halfway.assertForOverFulfill = false
        let requests = (0 ..< 2).map { _ in
            return store.ensure([fake.model], progress: { value in
                if value >= 0.49 {
                    halfway.fulfill()
                }
            }, completion: { _ in
                XCTFail("cancelled")
            })
        }
        self.wait(for: [halfway], timeout: 10.0)
        XCTAssertEqual(FakeMirror.ranges(fake.model).count, 1)
        requests[0].cancel()
        requests[1].cancel()
        requests[1].cancel()

        let (result, progress) = self.get([fake.model], from: store)
        self.assertSuccess(result)
        XCTAssertGreaterThan(progress.first ?? 0.0, 0.3)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        XCTAssertEqual(FakeMirror.ranges(fake.model).count, 2)
    }

    /// What one asked for, another sees, and can stop: both are told, and what is here of it stays.
    func testTheDownloadsOfOthers() {
        let fake = FakeModel("model.tzf", seed: 15)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(stallsHalfway: true)])
        let store = self.store()
        XCTAssertEqual(store.downloads, [:])

        let halfway = self.expectation(description: "halfway")
        halfway.expectedFulfillmentCount = 2
        halfway.assertForOverFulfill = false
        let stopped = self.expectation(description: "stopped")
        stopped.expectedFulfillmentCount = 2
        let isHalfway = self.expectation(forNotification: LuminaSpeechModelStore.downloadsDidChange, object: nil) { _ in
            return (store.downloads[fake.model] ?? 0.0) >= 0.49
        }
        let requests = (0 ..< 2).map { _ in
            return store.ensure([fake.model], progress: { value in
                if value >= 0.49 {
                    halfway.fulfill()
                }
            }, completion: { result in
                self.assertFailure(result, .stopped)
                stopped.fulfill()
            })
        }
        self.wait(for: [halfway, isHalfway], timeout: 10.0)
        XCTAssertEqual(store.downloads.keys.map(\.file), [fake.model.file])

        let isGone = self.expectation(forNotification: LuminaSpeechModelStore.downloadsDidChange, object: nil) { _ in
            return store.downloads.isEmpty
        }
        store.stop([fake.model])
        self.wait(for: [stopped, isGone], timeout: 10.0)
        withExtendedLifetime(requests) {
        }
        // Nothing to stop: nothing happens.
        store.stop([fake.model])

        let (result, progress) = self.get([fake.model], from: store)
        self.assertSuccess(result)
        XCTAssertGreaterThan(progress.first ?? 0.0, 0.3)
        XCTAssertEqual(store.downloads, [:])
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        XCTAssertEqual(FakeMirror.ranges(fake.model).count, 2)
    }

    /// Nobody waits any more, and what fails: neither is under way.
    func testWhatIsNotUnderWay() {
        let fake = FakeModel("model.tzf", seed: 16)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(stallsHalfway: true)])
        let missing = FakeModel("missing.tzf", seed: 17)
        let store = self.store()
        let halfway = self.expectation(description: "halfway")
        let request = store.ensure([fake.model], progress: { value in
            if value >= 0.49 {
                halfway.fulfill()
            }
        }, completion: { _ in
            XCTFail("cancelled")
        })
        self.wait(for: [halfway], timeout: 10.0)
        let isGone = self.expectation(forNotification: LuminaSpeechModelStore.downloadsDidChange, object: nil) { _ in
            return store.downloads.isEmpty
        }
        request.cancel()
        self.wait(for: [isGone], timeout: 10.0)

        self.assertFailure(self.get([missing.model], from: store).result, .server(404))
        XCTAssertEqual(store.downloads, [:])
    }

    /// One of two files fails: the other isn't downloaded for nobody.
    func testAFailureEndsTheRequest() {
        let good = FakeModel("good.tzf", seed: 10)
        let missing = FakeModel("missing.tzf", seed: 11)
        FakeMirror.serve(good.zipped, for: good.model, answers: [FakeMirror.Answer(stallsHalfway: true)])
        let store = self.store()
        self.assertFailure(self.get([good.model, missing.model], from: store).result, .server(404))
        self.assertSuccess(self.get([good.model], from: store).result)
        XCTAssertEqual(FakeMirror.ranges(good.model).count, 2)
    }

    func testDeleting() {
        let fake = FakeModel("model.tzf", seed: 12)
        FakeMirror.serve(fake.zipped, for: fake.model, answers: [FakeMirror.Answer(stallsHalfway: true)])
        let store = self.store()
        // While it is on its way.
        let halfway = self.expectation(description: "halfway")
        let deleted = self.expectation(description: "deleted")
        let request = store.ensure([fake.model], progress: { value in
            if value >= 0.49 {
                halfway.fulfill()
            }
        }, completion: { result in
            self.assertFailure(result, .deleted)
            deleted.fulfill()
        })
        self.wait(for: [halfway], timeout: 10.0)
        store.delete([fake.model])
        self.wait(for: [deleted], timeout: 10.0)
        XCTAssertEqual(self.files, [])
        withExtendedLifetime(request) {
        }
        // And when it is here.
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertTrue(store.isDownloaded(fake.model))
        store.delete([fake.model])
        let gone = self.expectation(description: "gone")
        store.take([fake.model]) { isHere in
            XCTAssertFalse(isHere)
            gone.fulfill()
        }
        self.wait(for: [gone], timeout: 10.0)
        XCTAssertEqual(self.files, [])
    }

    /// Changed on the disk since (the size is right, the content isn't): never given to the library.
    func testAFileChangedOnTheDiskIsNotRead() throws {
        let fake = FakeModel("model.tzf", seed: 13)
        FakeMirror.serve(fake.zipped, for: fake.model)
        let store = self.store()
        self.assertSuccess(self.get([fake.model], from: store).result)
        let url = self.folder.appendingPathComponent(try XCTUnwrap(self.files.first))
        var altered = fake.raw
        altered[1000] ^= 1
        try altered.write(to: url)
        XCTAssertNil(store.contents(of: fake.model))
        XCTAssertFalse(store.isDownloaded(fake.model))
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
    }

    /// The official client has the same file: no download, and its folder stays as it was, whatever happens to ours.
    func testTheOfficialFileIsTaken() throws {
        let fake = FakeModel("model.tzf", seed: 14)
        let official = self.officialFolder.appendingPathComponent("5210956-model.tzf")
        try fake.raw.write(to: official)
        try Data("{}".utf8).write(to: self.officialFolder.appendingPathComponent("manifest.json"))
        let store = self.store()
        XCTAssertTrue(store.isDownloaded(fake.model))
        let taken = self.expectation(description: "taken")
        store.take([fake.model]) { isHere in
            XCTAssertTrue(isHere)
            taken.fulfill()
        }
        self.wait(for: [taken], timeout: 10.0)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        XCTAssertEqual(FakeMirror.ranges(fake.model).count, 0)
        // The official client deletes its own: ours is still there.
        try FileManager.default.removeItem(at: official)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        // And the other way round.
        try fake.raw.write(to: official)
        store.delete([fake.model])
        store.take([]) { _ in
        }
        XCTAssertEqual(try Data(contentsOf: official), fake.raw)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: self.officialFolder.path).sorted(), ["5210956-model.tzf", "manifest.json"])
    }

    /// Another version of the same model there: not ours.
    func testAnotherOfficialFileIsNotTaken() throws {
        let fake = FakeModel("model.tzf", seed: 15)
        var other = fake.raw
        other[0] ^= 1
        try other.write(to: self.officialFolder.appendingPathComponent("77-model.tzf"))
        FakeMirror.serve(fake.zipped, for: fake.model)
        let store = self.store()
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        XCTAssertEqual(FakeMirror.ranges(fake.model).count, 1)
    }

    /// Nobody can tell by its name and size that it is another version. Once it was looked at, it doesn't count as
    /// downloaded any more, and whoever shows that is told.
    func testARefusedOfficialFileIsNotShownAsDownloaded() throws {
        let fake = FakeModel("model.tzf", seed: 16)
        var other = fake.raw
        other[0] ^= 1
        try other.write(to: self.officialFolder.appendingPathComponent("78-model.tzf"))
        let store = self.store()
        XCTAssertTrue(store.isDownloaded(fake.model))
        let changed = self.expectation(forNotification: LuminaSpeechModelStore.didChange, object: nil)
        let asked = self.expectation(description: "asked")
        store.take([fake.model]) { isHere in
            XCTAssertFalse(isHere)
            asked.fulfill()
        }
        self.wait(for: [asked, changed], timeout: 10.0)
        XCTAssertFalse(store.isDownloaded(fake.model))
        // Looked at once: the next time nothing has changed.
        let unchanged = self.expectation(forNotification: LuminaSpeechModelStore.didChange, object: nil)
        unchanged.isInverted = true
        store.take([fake.model]) { isHere in
            XCTAssertFalse(isHere)
        }
        self.wait(for: [unchanged], timeout: 0.5)
        // The right one beside it is taken.
        try fake.raw.write(to: self.officialFolder.appendingPathComponent("79-model.tzf"))
        XCTAssertTrue(store.isDownloaded(fake.model))
        self.assertSuccess(self.get([fake.model], from: store).result)
        XCTAssertEqual(store.contents(of: fake.model), fake.raw)
        XCTAssertEqual(FakeMirror.ranges(fake.model).count, 0)
    }

    /// What an older version of the app or a crash left in the folder goes; a part of a model we know stays.
    func testLeftoversAreRemoved() throws {
        let known = LuminaSpeechManifest.voiceActivity
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        let part = "\(known.gzSha256.prefix(12))-\(known.file).part"
        for name in ["0123456789ab-zh.tzf", "fedcba987654-zh.tzf.unfinished", part] {
            try Data("x".utf8).write(to: self.folder.appendingPathComponent(name))
        }
        let store = self.store()
        let tidied = self.expectation(description: "tidied")
        store.take([]) { _ in
            tidied.fulfill()
        }
        self.wait(for: [tidied], timeout: 10.0)
        XCTAssertEqual(self.files, [part])
        let values = try self.folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
