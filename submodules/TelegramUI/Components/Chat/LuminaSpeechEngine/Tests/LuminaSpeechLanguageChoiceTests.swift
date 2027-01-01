import Foundation
import XCTest
import LuminaSpeechEngine

final class LuminaSpeechLanguageChoiceTests: XCTestCase {
    /// The vectors all three LuminaGram apps have to answer alike.
    func testTheSharedVectors() throws {
        let vectors = try XCTUnwrap(try TestFiles.json("lang-choice-vectors.json")["vectors"] as? [[String: Any]])
        XCTAssertEqual(vectors.count, 249)
        for (index, vector) in vectors.enumerated() {
            let choice = LuminaSpeechLanguageChoice.choose(
                speechSeconds: try XCTUnwrap(vector["sec"] as? Double),
                probabilities: try XCTUnwrap(vector["probs"] as? [String: Double]),
                textLanguage: vector["text"] as? String,
                interfaceLanguage: vector["ui"] as? String,
                downloadedLanguages: Set(try XCTUnwrap(vector["downloaded"] as? [String]))
            )
            XCTAssertEqual(choice.language, vector["expect"] as? String, "vector \(index): \(vector)")
            XCTAssertEqual(choice.how.rawValue, vector["how"] as? String, "vector \(index): \(vector)")
        }
    }

    func testTheRequiredProbability() {
        for (seconds, expected) in [(0.3, 0.85), (1.0, 0.85), (1.5, 0.80), (2.0, 0.75), (3.5, 0.675), (5.0, 0.60), (30.0, 0.60)] {
            XCTAssertEqual(LuminaSpeechLanguageChoice.requiredProbability(speechSeconds: seconds), expected, accuracy: 1e-9)
        }
    }

    /// No hint makes up a language that isn't heard.
    func testAHintNeedsToBeHeard() {
        let choice = LuminaSpeechLanguageChoice.choose(speechSeconds: 6.0, probabilities: ["bn": 0.54, "hi": 0.2, "zh": 0.001], textLanguage: nil, interfaceLanguage: "zh", downloadedLanguages: ["zh"])
        XCTAssertEqual(choice, LuminaSpeechLanguageChoice.Choice(language: "bn", how: .weighed))
    }

    func testNothingHeard() {
        XCTAssertEqual(LuminaSpeechLanguageChoice.choose(speechSeconds: 1.0, probabilities: [:], textLanguage: nil, interfaceLanguage: "en", downloadedLanguages: ["en"]), LuminaSpeechLanguageChoice.Choice(language: nil, how: .unknown))
        XCTAssertEqual(LuminaSpeechLanguageChoice.choose(speechSeconds: 1.0, probabilities: ["other": 1.0], textLanguage: "zh", interfaceLanguage: "en", downloadedLanguages: []), LuminaSpeechLanguageChoice.Choice(language: "zh", how: .text))
    }

    /// A language without a name isn't chosen, however clearly it is heard. But it is known that there is one.
    func testALanguageWithoutAName() {
        let heard: [(probabilities: [String: Double], isOther: Bool)] = [
            (["other": 0.9, "en": 0.05], true),
            (["other": 0.40, "en": 0.06], true),
            (["other": 0.39, "en": 0.06], false),
            (["fr": 0.3, "de": 0.3], false),
            ([:], false)
        ]
        for (probabilities, isOther) in heard {
            XCTAssertEqual(LuminaSpeechLanguageChoice.choose(speechSeconds: 6.0, probabilities: probabilities, textLanguage: nil, interfaceLanguage: "en", downloadedLanguages: []), LuminaSpeechLanguageChoice.Choice(language: nil, how: .unknown), "\(probabilities)")
            XCTAssertEqual(LuminaSpeechLanguageChoice.isOtherLanguage(probabilities: probabilities), isOther, "\(probabilities)")
        }
    }
}
