import Foundation
import XCTest
import ChatInputDictationEngine

final class EngineValuesTests: XCTestCase {
    private func w(_ text: String) -> TinyASRWord {
        return TinyASRWord(text: text, start: 0.0, end: 0.0)
    }

    /// The text only: the words' segments are `TranscriptSegmentsTests`'.
    private func text(_ transcript: DictationTranscript) -> DictationTranscript {
        return DictationTranscript(finalized: transcript.finalized, volatile: transcript.volatile)
    }

    func testParsesEveryEventType() {
        let json = #"[{"type":"commit","words":[{"text":"Hello,","start":0.52,"end":0.9}]},{"type":"partial","open":[{"text":"how","start":1.0,"end":1.2}],"tail":[{"text":"are","start":1.3,"end":1.4}]},{"type":"language","lang":"uk"},{"type":"eou","at":3.1,"p":0.93},{"type":"future"}]"#
        XCTAssertEqual(TinyASREvent.parse(json), [
            .commit([TinyASRWord(text: "Hello,", start: 0.52, end: 0.9)]),
            .partial(open: [TinyASRWord(text: "how", start: 1.0, end: 1.2)], tail: [TinyASRWord(text: "are", start: 1.3, end: 1.4)]),
            .language("uk"),
            .endOfTurn(at: 3.1, probability: 0.93)
        ])
        XCTAssertEqual(TinyASREvent.parse("not json"), [])
    }

    /// tinyasr 3's packs name their languages ("uz-Latn", "uz-Cyrl", "uz-Latin-Russian"): a language event says the
    /// dictation's label, "uz".
    func testALanguageEventSaysTheLabel() {
        XCTAssertEqual(TinyASREvent.parse(#"[{"type":"language","lang":"uz-Cyrl"}]"#), [.language("uz")])
        XCTAssertEqual(TinyASREvent.parse(#"[{"type":"language","lang":"uk"}]"#), [.language("uk")])
    }

    /// The guide's §3.2 (2026-11-24; the user: "Follow the guide"): the variant picked, if the pack has it; else the
    /// model's default, the language's own code ("ar") or the one in its likely script by CLDR with nothing more
    /// ("uz-Latn"; Serbian is Cyrillic); else the pack's first code for it. No keyboard counts any more.
    func testAVariantIsThePickElseTheModelsDefault() {
        let arabic = ["ar", "ar-EG", "ar-Levantine", "ar-Gulf"]
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "ar", in: arabic, preferred: [:]), "ar")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "ar", in: arabic, preferred: ["ar": "ar-EG"]), "ar-EG")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "ar", in: arabic, preferred: ["ar": "ar-levantine"]), "ar-Levantine")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "ar", in: arabic, preferred: ["ar": "ar-SA"]), "ar")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "sr", in: ["sr-Latn", "sr-Cyrl"], preferred: [:]), "sr-Cyrl")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: ["uz-Latin-Russian", "uz-Cyrl", "uz-Latn"], preferred: [:]), "uz-Latn")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "xx", in: ["xx-Foo", "xx-Bar"], preferred: [:]), "xx-Foo")
        XCTAssertEqual(TinyASRLanguageCodes.defaultCode(for: "uz", in: ["en", "uz-Latn", "uz-Latin-Russian", "uz-Cyrl"]), "uz-Latn")
        XCTAssertEqual(TinyASRLanguageCodes.defaultCode(for: "ar", in: arabic), "ar")
        // Chinese, whose likely script is Simplified; Kurdish and Norwegian, whose variants are no scripts: the first.
        let chinese = ["zh-Hant", "zh-Hans"]
        XCTAssertEqual(TinyASRLanguageCodes.defaultCode(for: "zh", in: chinese), "zh-Hans")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "zh", in: chinese, preferred: ["zh": "zh-Hant"]), "zh-Hant")
        XCTAssertEqual(TinyASRLanguageCodes.defaultCode(for: "ku", in: ["ku-Kurmanji", "ku-Sorani"]), "ku-Kurmanji")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "no", in: ["nl", "no-Bokmål", "no-Nynorsk"], preferred: [:]), "no-Bokmål")
    }

    /// A label is its own code where the pack has it, else the default above; nil where the pack has none.
    func testALabelIsThePacksCode() {
        let uzbek = ["en", "uz-Latn", "uz-Latin-Russian", "uz-Cyrl"]
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "ru", in: ["en", "ru", "uk"], preferred: [:]), "ru")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: uzbek, preferred: [:]), "uz-Latn")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: uzbek, preferred: ["uz": "uz-Cyrl"]), "uz-Cyrl")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: uzbek, preferred: ["uz": "uz-Arab"]), "uz-Latn")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: ["en", "uz-Cyrl", "uz-Arab"], preferred: [:]), "uz-Cyrl")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "en", in: uzbek, preferred: ["uz": "uz-Cyrl"]), "en")
        XCTAssertNil(TinyASRLanguageCodes.code(for: "km", in: ["en", "ru", "uk"], preferred: [:]))
        XCTAssertEqual(TinyASRLanguageCodes.label(of: "uz-Latin-Russian"), "uz")
        XCTAssertEqual(TinyASRLanguageCodes.label(of: "ru"), "ru")
    }

    /// The server's version-3 record lists the Uzbek pack's codes in lower case ("uz-cyrl", "uz-latin-russian",
    /// "uz-latn"; seen 2026-11-24), the pack itself names them "uz-Cyrl", …: a variant picked in Speech to Text from the
    /// record's codes still gets the pack's own code, in the pack's own spelling.
    func testAPreferredCodeMatchesThePacksWhateverItsCase() {
        let uzbek = ["en", "uz-Latn", "uz-Latin-Russian", "uz-Cyrl"]
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: uzbek, preferred: ["uz": "uz-cyrl"]), "uz-Cyrl")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: uzbek, preferred: ["uz": "uz-latin-russian"]), "uz-Latin-Russian")
        XCTAssertEqual(TinyASRLanguageCodes.code(for: "uz", in: uzbek, preferred: ["uz": "UZ-LATN"]), "uz-Latn")
    }

    func testBuilderAppendsCommitsAndReplacesPartials() {
        var builder = TinyASRTranscriptBuilder()
        XCTAssertEqual(self.text(builder.apply([.partial(open: [w("Hello")], tail: [])])), DictationTranscript(finalized: "", volatile: "Hello"))
        XCTAssertEqual(self.text(builder.apply([.commit([w("Hello,"), w("world.")]), .partial(open: [], tail: [w("How")])])), DictationTranscript(finalized: "Hello, world.", volatile: " How"))
        XCTAssertEqual(self.text(builder.apply([.commit([w("How"), w("are")]), .partial(open: [], tail: [])])), DictationTranscript(finalized: "Hello, world. How are", volatile: ""))
    }

    /// Khmer is cut into syllables, each with its own times; tinyasr marks the ones written without a space before.
    func testJoinedWordsHaveNoSpace() {
        let events = TinyASREvent.parse(#"[{"type":"commit","words":[{"text":"ក","start":0,"end":0.1},{"text":"ខ","start":0.1,"end":0.2,"join":true}]}]"#)
        guard case let .commit(words)? = events.first else {
            return XCTFail("\(events)")
        }
        XCTAssertEqual(words.map(\.joinsPrevious), [false, true])
        var builder = TinyASRTranscriptBuilder()
        XCTAssertEqual(self.text(builder.apply(events)), DictationTranscript(finalized: "កខ", volatile: ""))
        // Joined across a commit and into the partial too.
        let more = TinyASREvent.parse(#"[{"type":"commit","words":[{"text":"គ","start":0.2,"end":0.3,"join":true}]},{"type":"partial","open":[{"text":"ឃ","start":0.3,"end":0.4,"join":true}],"tail":[]}]"#)
        XCTAssertEqual(self.text(builder.apply(more)), DictationTranscript(finalized: "កខគ", volatile: "ឃ"))
    }

    /// tinylid has a class for each of Kurdish's variants; the dictation's label is the language, "ku", as likely as both.
    func testVariantsCountAsTheirLanguage() {
        let scores = ["ku-Sorani": 0.4, "ku-Kurmanji": 0.3, "fa": 0.2, "other": 0.1]
        let labelled = TinyLIDModel.labelled(scores)
        XCTAssertEqual(Set(labelled.keys), ["ku", "fa", "other"])
        XCTAssertEqual(labelled["ku"] ?? 0.0, 0.7, accuracy: 1e-9)
        XCTAssertEqual(labelled["fa"], 0.2)
        XCTAssertEqual(TinyLIDModel.labelled([:]), [:])
    }

    /// The variant heard, for a message in that language: none for another, though a variant scored too.
    func testTheVariantHeardIsTheLikeliest() {
        let sorani = TinyLIDModel.heardVariant(["ku-Sorani": 0.4, "ku-Kurmanji": 0.3, "fa": 0.2, "other": 0.1])
        XCTAssertEqual(sorani?.label, "ku")
        XCTAssertEqual(sorani?.code, "ku-Sorani")
        // Kurdish is the likeliest language, though Persian is likelier than either of its variants.
        XCTAssertEqual(TinyLIDModel.heardVariant(["ku-Sorani": 0.28, "ku-Kurmanji": 0.32, "fa": 0.4])?.code, "ku-Kurmanji")
        XCTAssertNil(TinyLIDModel.heardVariant(["fa": 0.8, "ku-Sorani": 0.2]))
        XCTAssertNil(TinyLIDModel.heardVariant(["zh": 0.9, "yue": 0.1]))
        XCTAssertNil(TinyLIDModel.heardVariant([:]))
    }

    func testLabelsAreTheModels() throws {
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "ru_RU"), "ru")
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "zh-Hans-CN"), "zh")
        // Cantonese is a class of its own; Apple names it zh-HK (and yue-CN).
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "zh-HK"), "yue")
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "yue-CN"), "yue")
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "zh-Hant-TW"), "zh")
        // Norwegian's and Kurdish's written forms, which keyboards have a code each for.
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "nb-NO"), "no")
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "nn_NO"), "no")
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "ckb-IQ"), "ku")
        XCTAssertEqual(DictationLanguageLabel.label(forIdentifier: "ku-TR"), "ku")
        // Every mapped label is one tinylid really has (Kurdish's by its variants).
        let lid = try XCTUnwrap(TinyLIDModel(data: try Data(contentsOf: TestResources.tinylidModelURL)))
        let labels = Set(lid.languages.map { TinyASRLanguageCodes.label(of: $0) })
        for identifier in ["en-US", "ru_RU", "uk-UA", "es-ES", "it-IT", "pt-BR", "zh-Hans-CN", "zh-HK", "zh-TW", "de-DE", "fr-FR", "ja-JP", "ko-KR", "uz-UZ", "fa-IR", "km-KH", "ar-SA", "nb-NO", "ckb-IQ", "sw-KE"] {
            XCTAssertTrue(labels.contains(DictationLanguageLabel.label(forIdentifier: identifier)), identifier)
        }
        // A language outside them has no class: `other` stands for it.
        XCTAssertFalse(labels.contains(DictationLanguageLabel.label(forIdentifier: "cy-GB")))
        XCTAssertTrue(labels.contains("other"))
    }

    func testAudioStoreCapsAndDiscards() {
        var store = DictationAudioStore(capacitySeconds: 1.0)
        store.append([Float](repeating: 0.1, count: 24000))
        XCTAssertEqual(store.startIndex, 8000)
        XCTAssertEqual(store.endIndex, 24000)
        XCTAssertEqual(store.droppedSampleCount, 8000)
        XCTAssertEqual(store.samples(from: 0, to: 9000).count, 1000)
        store.discard(before: 20000)
        XCTAssertEqual(store.startIndex, 20000)
        XCTAssertEqual(store.samples(from: 0, to: 30000).count, 4000)
    }

    /// An arm64 Mac has `dotprod`.
    func testHostSupportsTinyASR() {
        XCTAssertTrue(DictationDeviceCapability.supportsTinyASR)
    }
}
