import Foundation
import XCTest
import ChatInputDictationEngine
import LuminaSpeechEngine

/// From a recording to its text as the app goes: the models from the mirror, what is heard, the choice, the pack, the
/// words. With the real models and real clips.
final class LuminaSpeechRecognizerTests: XCTestCase {
    private static var folder: URL!
    private static var store: LuminaSpeechModelStore!

    override class func setUp() {
        super.setUp()
        FakeMirror.reset()
        LuminaSpeechRecognizerTests.folder = TestFiles.temporaryFolder()
        LuminaSpeechRecognizerTests.store = LuminaSpeechModelStore(folder: LuminaSpeechRecognizerTests.folder, officialFolder: nil, configuration: FakeMirror.configuration)
    }

    override class func tearDown() {
        try? FileManager.default.removeItem(at: LuminaSpeechRecognizerTests.folder)
        super.tearDown()
    }

    private var store: LuminaSpeechModelStore {
        return LuminaSpeechRecognizerTests.store
    }

    /// Downloads `model` from the fake mirror, which serves the file of `third-party/tinyasr`.
    private func get(_ model: LuminaSpeechModel) throws {
        FakeMirror.serve(try TestFiles.model(model.file), for: model)
        let done = self.expectation(description: model.file)
        let request = self.store.ensure([model], progress: { _ in
        }, completion: { result in
            if case let .failure(error) = result {
                XCTFail("\(model.file): \(error)")
            }
            done.fulfill()
        })
        self.wait(for: [done], timeout: 60.0)
        withExtendedLifetime(request) {
        }
    }

    private func listen(_ samples: [Float], with recognizer: LuminaSpeechRecognizer) throws -> LuminaSpeechRecognizer.Heard {
        try self.get(LuminaSpeechManifest.languageIdentifier)
        try self.get(LuminaSpeechManifest.voiceActivity)
        let done = self.expectation(description: "heard")
        var heard: Result<LuminaSpeechRecognizer.Heard, LuminaSpeechRecognizer.Failure>?
        recognizer.listen(to: samples, ticket: LuminaSpeechRecognizer.Ticket(), completion: { result in
            heard = result
            done.fulfill()
        })
        self.wait(for: [done], timeout: 60.0)
        return try XCTUnwrap(heard).get()
    }

    private func write(_ samples: [Float], pack: LuminaSpeechPack, with recognizer: LuminaSpeechRecognizer) throws -> (words: [TinyASRWord], progress: [Double]) {
        try self.get(pack.model)
        try self.get(LuminaSpeechManifest.voiceActivity)
        let done = self.expectation(description: "written")
        var words: Result<[TinyASRWord], LuminaSpeechRecognizer.Failure>?
        var progress: [Double] = []
        recognizer.write(samples, pack: pack, ticket: LuminaSpeechRecognizer.Ticket(), progress: { progress.append($0) }, completion: { result in
            words = result
            done.fulfill()
        })
        self.wait(for: [done], timeout: 120.0)
        return (try XCTUnwrap(words).get(), progress)
    }

    /// The whole way, with no hint at all.
    private func transcribe(_ samples: [Float], traditionalChinese: Bool = false) throws -> (language: String?, text: String) {
        let recognizer = LuminaSpeechRecognizer(store: self.store)
        let heard = try self.listen(samples, with: recognizer)
        XCTAssertTrue(heard.isSpeech)
        let choice = LuminaSpeechLanguageChoice.choose(speechSeconds: heard.speechSeconds, probabilities: heard.probabilities, textLanguage: nil, interfaceLanguage: nil, downloadedLanguages: [])
        XCTAssertEqual(choice.how, .direct)
        let pack = try XCTUnwrap(choice.language.flatMap { LuminaSpeechManifest.pack(forHeard: $0, traditionalChinese: traditionalChinese) })
        let (words, progress) = try self.write(samples, pack: pack, with: recognizer)
        XCTAssertEqual(progress.last, 1.0)
        XCTAssertEqual(progress, progress.sorted())
        return (choice.language, TinyASRWord.joinedText(words))
    }

    /// Only the letters: what is written counts here, not how it is punctuated.
    private func letters(_ text: String) -> String {
        return String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    func testChinese() throws {
        let clip = try TestFiles.clip("zh")
        let simplified = try self.transcribe(clip)
        XCTAssertEqual(simplified.language, "zh")
        XCTAssertEqual(self.letters(simplified.text), self.letters("今天北京很冷，还在下雨，所以我想留在家里看书。"))
        XCTAssertFalse(simplified.text.contains(" "), simplified.text)
        let traditional = try self.transcribe(clip, traditionalChinese: true)
        XCTAssertEqual(traditional.language, "zh")
        XCTAssertEqual(self.letters(traditional.text), self.letters("今天北京很冷，還在下雨，所以我想留在家裡看書。"))
    }

    func testCantoneseIsNotMandarin() throws {
        let result = try self.transcribe(try TestFiles.clip("yue", of: "LuminaSpeechEngine"))
        XCTAssertEqual(result.language, "yue")
        XCTAssertTrue(result.text.contains("我而家"), result.text)
    }

    func testEnglish() throws {
        let result = try self.transcribe(try TestFiles.clip("en"))
        XCTAssertEqual(result.language, "en")
        XCTAssertEqual(self.letters(result.text), self.letters("The weather in London is cold and rainy today, so I will stay at home and read a book."))
    }

    /// A recording written in parts reads as one: every word once, in order, at its time, with no space where the parts
    /// meet, since Chinese has none.
    func testPartsReadAsOne() throws {
        let clip = try TestFiles.clip("zh")
        let second = Double(LuminaSpeechRecognizer.sampleRate)
        let pause = [Float](repeating: 0.0, count: LuminaSpeechRecognizer.sampleRate)
        let samples = clip + pause + clip
        let pack = try XCTUnwrap(LuminaSpeechManifest.pack(forHeard: "zh", traditionalChinese: false))
        let once = try self.write(clip, pack: pack, with: LuminaSpeechRecognizer(store: self.store)).words
        let longestPart = Double(clip.count + pause.count) / second
        XCTAssertEqual(LuminaSpeechParts.ranges(of: samples, sampleRate: LuminaSpeechRecognizer.sampleRate, longest: longestPart).count, 2)
        let (twice, progress) = try self.write(samples, pack: pack, with: LuminaSpeechRecognizer(store: self.store, longestPart: longestPart))
        XCTAssertEqual(self.letters(TinyASRWord.joinedText(twice)), self.letters(TinyASRWord.joinedText(once + once)))
        XCTAssertFalse(TinyASRWord.joinedText(twice).contains(" "), TinyASRWord.joinedText(twice))
        XCTAssertEqual(twice.map(\.start), twice.map(\.start).sorted())
        XCTAssertEqual(try XCTUnwrap(twice.last).end, try XCTUnwrap(once.last).end + Double(clip.count + pause.count) / second, accuracy: 0.5)
        XCTAssertEqual(progress, progress.sorted())
        XCTAssertEqual(progress.last, 1.0)
    }

    /// A recording that starts in the middle of its first word still has it, and its words have the times of the recording.
    func testStartingInTheMiddleOfAWord() throws {
        let recognizer = LuminaSpeechRecognizer(store: self.store)
        let pack = try XCTUnwrap(LuminaSpeechManifest.pack(forHeard: "ru", traditionalChinese: false))
        let clip = try TestFiles.clip("ru")
        let cut = Array(clip.dropFirst(6200))
        let words = try self.write(cut, pack: pack, with: recognizer).words
        XCTAssertEqual(self.letters(TinyASRWord.joinedText(words)), self.letters(TinyASRWord.joinedText(try self.write(clip, pack: pack, with: recognizer).words)))
        // The silence is put before it, so this recording needs none.
        let silence = [Float](repeating: 0.0, count: LuminaSpeechParts.leadingSilence(before: cut[...], sampleRate: LuminaSpeechRecognizer.sampleRate))
        let padded = try self.write(silence + cut, pack: pack, with: recognizer).words
        XCTAssertEqual(words.map(\.text), padded.map(\.text))
        for (word, paddedWord) in zip(words, padded) {
            XCTAssertEqual(word.start, max(0.0, paddedWord.start - 0.16), accuracy: 0.001)
            XCTAssertEqual(word.end, max(0.0, paddedWord.end - 0.16), accuracy: 0.001)
        }
    }

    /// Where it is put: the same in all three LuminaGram apps.
    func testTheSilenceBeforeARecording() {
        var samples = [Float](repeating: 0.0, count: 1000)
        let silence: (ArraySlice<Float>) -> Int = { LuminaSpeechParts.leadingSilence(before: $0, sampleRate: 16000) }
        XCTAssertEqual(silence(samples[...]), 0)
        XCTAssertEqual(silence([]), 0)
        samples[320] = 0.5
        XCTAssertEqual(silence(samples[...]), 0)
        // A later part of the recording has a beginning of its own.
        XCTAssertEqual(silence(samples[1...]), 2560)
        samples[319] = -399.0 / 32768.0
        XCTAssertEqual(silence(samples[...]), 0)
        samples[319] = -400.0 / 32768.0
        XCTAssertEqual(silence(samples[...]), 2560)
    }

    /// What the library gets of a part. A whole recording isn't copied for it, unless silence is put before it.
    func testTheSamplesOfAPart() {
        let samples = (0 ..< 1000).map { Float($0) / 1000.0 }
        XCTAssertEqual(LuminaSpeechParts.samples(of: samples[998...], after: 2), [0.0, 0.0, 0.998, 0.999])
        XCTAssertEqual(LuminaSpeechParts.samples(of: samples[998...], after: 0), [0.998, 0.999])
        XCTAssertEqual(LuminaSpeechParts.samples(of: samples[...], after: 2), [0.0, 0.0] + samples)
        let address: ([Float]) -> UnsafeRawPointer? = { $0.withUnsafeBytes { $0.baseAddress } }
        XCTAssertEqual(address(LuminaSpeechParts.samples(of: samples[...], after: 0)), address(samples))
    }

    /// For a second choice: the language that was tried is gone. After too little speech there is none.
    func testWhatIsLeftForASecondChoice() throws {
        let recognizer = LuminaSpeechRecognizer(store: self.store)
        let clip = try TestFiles.clip("yue", of: "LuminaSpeechEngine")
        let heard = try self.listen(clip, with: recognizer)
        let others = try XCTUnwrap(heard.without("yue"))
        XCTAssertEqual(others.speechSeconds, heard.speechSeconds)
        XCTAssertEqual(others.probabilities, heard.probabilities.filter { $0.key != "yue" })
        XCTAssertNotEqual(others, heard)
        let short = try self.listen(Array(clip.prefix(14000)), with: recognizer)
        XCTAssertTrue(short.isSpeech)
        XCTAssertLessThan(short.speechSeconds, 1.0)
        XCTAssertNil(short.without("yue"))
    }

    /// Silence, a hum, noise, and a word's beginning: nothing to transcribe.
    func testNoSpeech() throws {
        let recognizer = LuminaSpeechRecognizer(store: self.store)
        let second = LuminaSpeechRecognizer.sampleRate
        var state: UInt32 = 7
        let noise = (0 ..< 5 * second).map { _ -> Float in
            state = state &* 1664525 &+ 1013904223
            return (Float(state >> 8) / 16777216.0 * 2.0 - 1.0) * 0.1
        }
        let hum = (0 ..< 5 * second).map { 0.3 * sin(2.0 * Float.pi * 100.0 * Float($0) / Float(second)) }
        for samples in [[Float](repeating: 0.0, count: 5 * second), hum, noise, [], Array(try TestFiles.clip("en").prefix(second / 4))] {
            XCTAssertFalse(try self.listen(samples, with: recognizer).isSpeech)
        }
        // And if it is written all the same, there are no words.
        let pack = try XCTUnwrap(LuminaSpeechManifest.pack(forHeard: "zh", traditionalChinese: false))
        XCTAssertEqual(try self.write([Float](repeating: 0.0, count: 5 * second), pack: pack, with: recognizer).words, [])
    }

    /// Silence around the speech isn't counted, and speech after the first minute is heard too.
    func testOnlySpeechIsListenedTo() throws {
        let recognizer = LuminaSpeechRecognizer(store: self.store)
        let clip = try TestFiles.clip("zh")
        let heard = try self.listen([Float](repeating: 0.0, count: 70 * LuminaSpeechRecognizer.sampleRate) + clip, with: recognizer)
        XCTAssertLessThan(heard.speechSeconds, 7.0)
        XCTAssertGreaterThan(heard.speechSeconds, 4.0)
        XCTAssertGreaterThan(heard.probabilities["zh"] ?? 0.0, 0.6)
    }

    /// Without its model it says so, and a cancelled one says nothing.
    func testMissingModelAndCancelling() throws {
        let empty = LuminaSpeechModelStore(folder: TestFiles.temporaryFolder(), officialFolder: nil, configuration: FakeMirror.configuration)
        let recognizer = LuminaSpeechRecognizer(store: empty)
        let failed = self.expectation(description: "failed")
        let cancelled = LuminaSpeechRecognizer.Ticket()
        cancelled.cancel()
        recognizer.listen(to: [0.0], ticket: cancelled, completion: { _ in
            XCTFail("cancelled")
        })
        recognizer.listen(to: [0.0], ticket: LuminaSpeechRecognizer.Ticket(), completion: { result in
            XCTAssertEqual(result, .failure(.missingModel))
            failed.fulfill()
        })
        self.wait(for: [failed], timeout: 10.0)
    }

    /// A long recording is cut where nobody speaks, and nothing of it is left out.
    func testLongRecordingsAreCutInTheSilence() {
        let rate = 1000
        // 25 s, loud but for half a second at 8.0 and one second at 17.0.
        let samples = (0 ..< 25 * rate).map { index -> Float in
            let isQuiet = (8000 ..< 8500).contains(index) || (17000 ..< 18000).contains(index)
            return isQuiet ? 0.0 : (index % 2 == 0 ? 0.5 : -0.5)
        }
        let ranges = LuminaSpeechParts.ranges(of: samples, sampleRate: rate, longest: 10.0, search: 3.0)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, samples.count)
        for (range, next) in zip(ranges, ranges.dropFirst()) {
            XCTAssertEqual(range.upperBound, next.lowerBound)
            XCTAssertLessThanOrEqual(range.count, 10 * rate)
            XCTAssertEqual(samples[range.upperBound], 0.0)
        }
        XCTAssertEqual(ranges.count, 3)
        XCTAssertEqual(LuminaSpeechParts.ranges(of: [], sampleRate: rate, longest: 10.0), [])
        XCTAssertEqual(LuminaSpeechParts.ranges(of: [0.1, 0.2], sampleRate: rate, longest: 10.0), [0 ..< 2])
        // No quiet place, and no length that divides: still all of it, in parts that aren't too long.
        let loud = [Float](repeating: 0.5, count: 23_456)
        let parts = LuminaSpeechParts.ranges(of: loud, sampleRate: rate, longest: 10.0, search: 3.0)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.count }, loud.count)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 10 * rate && $0.count > 0 })
    }
}
