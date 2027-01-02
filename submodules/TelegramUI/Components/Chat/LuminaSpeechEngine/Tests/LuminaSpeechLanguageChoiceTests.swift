import Foundation
import XCTest
import LuminaSpeechEngine

final class LuminaSpeechLanguageChoiceTests: XCTestCase {
    /// The vectors all three LuminaGram apps have to answer alike, in whatever order the languages come.
    func testTheSharedVectors() throws {
        let vectors = try XCTUnwrap(try TestFiles.json("lang-choice-vectors.json")["vectors"] as? [[String: Any]])
        XCTAssertEqual(vectors.count, 447)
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
        for (probabilities, isBeyondDoubt) in [(["zh": 0.90, "yue": 0.02], true), (["zh": 0.89, "yue": 0.1], false), (["other": 0.95, "en": 0.02], false), (["ru": 0.97], true), (["hi": 0.97], false), (["hr": 0.95], false), ([:], false)] as [([String: Double], Bool)] {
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
    func testWhatTheSenderWritesIn() {
        let english = "see you tomorrow at the station"
        let all: (String) -> [String: Double] = { _ in ["en": 0.9, "de": 0.1] }
        XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: english, probabilities: all), "en")
        // Too little of it.
        XCTAssertNil(LuminaSpeechLanguageChoice.textLanguage(of: "see you tomorrow at ten", probabilities: all))
        XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: "see you tomorrow at ten.", probabilities: all), "en")
        // Not sure enough, or not known at all.
        XCTAssertNil(LuminaSpeechLanguageChoice.textLanguage(of: english, probabilities: { _ in ["en": 0.64, "de": 0.36] }))
        XCTAssertNil(LuminaSpeechLanguageChoice.textLanguage(of: english, probabilities: { _ in ["und": 1.0] }))
        XCTAssertNil(LuminaSpeechLanguageChoice.textLanguage(of: english, probabilities: { _ in [:] }))
        // One half says something else.
        for half in ["see", "station"] {
            XCTAssertNil(LuminaSpeechLanguageChoice.textLanguage(of: english, probabilities: { $0.contains(half) && $0 != english ? ["de": 0.9] : ["en": 0.9] }))
        }
        // As the engine calls it, and both ways of writing Chinese together.
        XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: "vi ses i morgen på stasjonen", probabilities: { _ in ["nb": 0.8] }), "no")
        XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: "明天早上在車站門口等你", probabilities: { _ in ["zh-Hant": 0.5, "zh-Hans": 0.4, "ja": 0.1] }), "zh")
    }

    func testWrittenCantonese() {
        let chinese: (String) -> [String: Double] = { _ in ["zh-Hant": 0.95] }
        for text in ["我今日唔得閒，你幫我攞啲嘢返嚟", "佢哋喺度等緊你，ok?", "系咁先，听日见，冇问题"] {
            XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: text, probabilities: chinese), "yue", text)
        }
        for text in ["我今天没有时间，你帮我拿点东西回来", "我今天沒有時間，你幫我拿點東西回來", "唔，好的，明天见，路上小心"] {
            XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: text, probabilities: chinese), "zh", text)
        }
        // Who mixes both writes Chinese, whichever half has the Cantonese.
        let mandarin = "我今天沒有時間，你幫我拿點東西回來"
        for text in [mandarin + "。唔該晒你哋", "唔該晒你哋。" + mandarin] {
            XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: text, probabilities: chinese), "yue", text)
        }
        // Only if it is Chinese at all.
        XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: "唔唔 see you tomorrow at ten", probabilities: { _ in ["en": 0.9] }), "en")
        // Two of them, and one of 25.
        XCTAssertTrue(LuminaSpeechLanguageChoice.isCantonese("唔唔" + String(repeating: "好", count: 48)))
        XCTAssertFalse(LuminaSpeechLanguageChoice.isCantonese("唔唔" + String(repeating: "好", count: 49)))
        for character in "嘅咗喺唔佢哋冇啲嚟嗰咁嘢噉" {
            XCTAssertFalse(LuminaSpeechLanguageChoice.isCantonese(String(character)))
            XCTAssertTrue(LuminaSpeechLanguageChoice.isCantonese(String(repeating: character, count: 2)))
        }
        for text in ["", "see you tomorrow", "今日は時間がありません。明日また来ます。"] {
            XCTAssertFalse(LuminaSpeechLanguageChoice.isCantonese(text), text)
        }
    }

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

    func testMalayAndIndonesianAreToldApart() {
        // The way the system sees it: it knows only one of them.
        let system: (String) -> [String: Double] = { _ in ["id": 1.0] }
        func language(_ text: String) -> String? {
            return LuminaSpeechLanguageChoice.textLanguage(of: text, probabilities: system)
        }
        XCTAssertEqual(language("Jom pergi tengok wayang malam ni"), "ms")
        XCTAssertEqual(language("Kenapa awak tak cakap awal-awal?"), "ms")
        XCTAssertEqual(language("Ayo nonton film malam ini"), "id")
        XCTAssertEqual(language("Kenapa kamu nggak bilang dari awal?"), "id")
        XCTAssertEqual(language("Terima kasih banyak, sampai jumpa nanti"), "id")
        XCTAssertNil(language("Jom tengok"))

        // And where it is not sure which.
        XCTAssertEqual(LuminaSpeechLanguageChoice.textLanguage(of: "KERANA hujan, kita batalkan", probabilities: { _ in ["id": 0.4, "ms": 0.4, "tl": 0.2] }), "ms")
        XCTAssertNil(LuminaSpeechLanguageChoice.textLanguage(of: "KERANA hujan, kita batalkan", probabilities: { _ in ["id": 0.3, "ms": 0.3, "tl": 0.4] }))

        XCTAssertEqual(LuminaSpeechLanguageChoice.malayOrIndonesian("kerana,karena,kerana"), "ms")
        XCTAssertEqual(LuminaSpeechLanguageChoice.malayOrIndonesian("karena\nkerana\tkarena"), "id")
        XCTAssertNil(LuminaSpeechLanguageChoice.malayOrIndonesian("kerana karena"))
        XCTAssertNil(LuminaSpeechLanguageChoice.malayOrIndonesian("keranamu nakal jejak bisakah"))
        XCTAssertNil(LuminaSpeechLanguageChoice.malayOrIndonesian(""))
    }
}
