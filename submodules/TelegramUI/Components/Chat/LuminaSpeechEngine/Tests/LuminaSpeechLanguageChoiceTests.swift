import Foundation
import XCTest
import LuminaSpeechEngine

final class LuminaSpeechLanguageChoiceTests: XCTestCase {
    /// The vectors all three LuminaGram apps have to answer alike, in whatever order the languages come.
    func testTheSharedVectors() throws {
        let vectors = try XCTUnwrap(try TestFiles.json("lang-choice-vectors.json")["vectors"] as? [[String: Any]])
        XCTAssertEqual(vectors.count, 403)
        for (index, vector) in vectors.enumerated() {
            let speechSeconds = try XCTUnwrap(vector["sec"] as? Double)
            let downloadedLanguages = Set(try XCTUnwrap(vector["downloaded"] as? [String]))
            for probabilities in self.inOtherOrders(try XCTUnwrap(vector["probs"] as? [String: Double])) {
                let choose: (String?) -> LuminaSpeechLanguageChoice.Choice = { textLanguage in
                    return LuminaSpeechLanguageChoice.choose(speechSeconds: speechSeconds, probabilities: probabilities, textLanguage: textLanguage, interfaceLanguage: vector["ui"] as? String, downloadedLanguages: downloadedLanguages)
                }
                let choice = choose(vector["text"] as? String)
                XCTAssertEqual(choice.language, vector["expect"] as? String, "vector \(index): \(vector)")
                XCTAssertEqual(choice.how.rawValue, vector["how"] as? String, "vector \(index): \(vector)")
                if LuminaSpeechLanguageChoice.isBeyondDoubt(probabilities: probabilities) {
                    // What the sender writes isn't looked up then.
                    XCTAssertEqual(choose(nil), choice, "vector \(index): \(vector)")
                }
            }
        }
    }

    /// A dictionary has its keys in another order when it has another size.
    private func inOtherOrders(_ probabilities: [String: Double]) -> [[String: Double]] {
        return (0 ..< 8).map { size in
            var result = [String: Double](minimumCapacity: 8 << size)
            for (language, probability) in probabilities {
                result[language] = probability
            }
            return result
        }
    }

    /// Nor does it depend on the order which of two it is that are heard alike.
    func testATie() {
        for probabilities in self.inOtherOrders(["fr": 0.45, "en": 0.45, "sk": 0.05, "cs": 0.05]) {
            XCTAssertEqual(LuminaSpeechLanguageChoice.choose(speechSeconds: 6.0, probabilities: probabilities, textLanguage: nil, interfaceLanguage: nil, downloadedLanguages: []), LuminaSpeechLanguageChoice.Choice(language: "en", how: .weighed))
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

    /// The sender's language is looked up unless one is heard so clearly that it can't matter.
    func testWhatIsBeyondDoubt() {
        for (probabilities, isBeyondDoubt) in [(["zh": 0.90, "yue": 0.02], true), (["zh": 0.89, "yue": 0.1], false), (["other": 0.95, "en": 0.02], false), ([:], false)] as [([String: Double], Bool)] {
            XCTAssertEqual(LuminaSpeechLanguageChoice.isBeyondDoubt(probabilities: probabilities), isBeyondDoubt, "\(probabilities)")
        }
    }

    /// When a recognizer had nothing to write, none of its close languages is chosen after it.
    func testWithoutWhatWasTried() {
        let heard = ["ms": 0.5, "id": 0.2, "yue": 0.15, "zh": 0.05, "other": 0.01]
        XCTAssertEqual(LuminaSpeechLanguageChoice.probabilities(heard, without: "id"), ["yue": 0.15, "zh": 0.05, "other": 0.01])
        XCTAssertEqual(LuminaSpeechLanguageChoice.probabilities(heard, without: "yue"), ["ms": 0.5, "id": 0.2, "zh": 0.05, "other": 0.01])
        XCTAssertEqual(LuminaSpeechLanguageChoice.probabilities(heard, without: "fr"), heard)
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
