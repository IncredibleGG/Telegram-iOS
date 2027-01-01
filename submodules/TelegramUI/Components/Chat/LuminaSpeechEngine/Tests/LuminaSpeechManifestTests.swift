import Foundation
import XCTest
import ChatInputDictationEngine
import LuminaSpeechEngine

final class LuminaSpeechManifestTests: XCTestCase {
    private func manifest() throws -> [String: Any] {
        return try TestFiles.json("manifest-e20edf8d.json")
    }

    /// The constants in the app are the mirror's manifest (`generate-manifest.py` was run).
    func testTheConstantsAreTheManifest() throws {
        let manifest = try self.manifest()
        XCTAssertEqual(LuminaSpeechManifest.pin, manifest["pin"] as? String)
        XCTAssertEqual(Int(LuminaSpeechManifest.libraryVersion), manifest["libraryVersion"] as? Int)
        XCTAssertEqual(LuminaSpeechManifest.labelsWithoutPack, Set(try XCTUnwrap(manifest["noPack"] as? [String])))

        let models = try XCTUnwrap(manifest["models"] as? [[String: Any]])
        XCTAssertEqual(LuminaSpeechManifest.models.count, models.count)
        for entry in models {
            let file = try XCTUnwrap(entry["file"] as? String)
            let model = try XCTUnwrap(LuminaSpeechManifest.model(file: file), file)
            XCTAssertEqual(model.url.absoluteString, entry["url"] as? String)
            XCTAssertEqual(model.url.scheme, "https")
            XCTAssertEqual(model.kind.rawValue, entry["kind"] as? String)
            XCTAssertEqual(model.languages, entry["languages"] as? [String] ?? [])
            XCTAssertEqual(Int(model.gzSize), entry["gzSize"] as? Int)
            XCTAssertEqual(model.gzSha256, entry["gzSha256"] as? String)
            XCTAssertEqual(Int(model.rawSize), entry["rawSize"] as? Int)
            XCTAssertEqual(model.rawSha256, entry["rawSha256"] as? String)
        }
    }

    /// The manifest is for the library this build links.
    func testTheManifestIsForThisLibrary() {
        XCTAssertEqual(LuminaSpeechManifest.libraryVersion, TinyASRLibrary.version)
    }

    /// Whatever tinylid says leads to a file of the mirror that has the language, in that spelling, or is known to have
    /// none.
    func testEveryHeardLanguageHasItsPack() throws {
        let targets = try XCTUnwrap(try self.manifest()["lidToPack"] as? [String: [String: String]])
        XCTAssertEqual(targets.count, 76)
        for (label, target) in targets {
            let pack = try XCTUnwrap(LuminaSpeechManifest.pack(forHeard: label, traditionalChinese: false), label)
            XCTAssertEqual(pack.model.file, target["file"], label)
            XCTAssertEqual(pack.code, target["code"], label)
            XCTAssertEqual(pack.model.kind, .recognizer)
            XCTAssertTrue(pack.model.languages.contains(pack.code), "\(pack.code) isn't in \(pack.model.file)")
        }
        for label in LuminaSpeechManifest.labelsWithoutPack {
            XCTAssertNil(LuminaSpeechManifest.pack(forHeard: label, traditionalChinese: false), label)
        }
    }

    /// Plain "zh" would mix the two scripts.
    func testChineseIsWrittenInTheScriptOfTheInterface() throws {
        XCTAssertEqual(LuminaSpeechManifest.pack(forHeard: "zh", traditionalChinese: true)?.code, "zh-Hant")
        XCTAssertEqual(LuminaSpeechManifest.pack(forHeard: "zh", traditionalChinese: false)?.code, "zh-Hans")
        XCTAssertEqual(LuminaSpeechManifest.pack(forHeard: "yue", traditionalChinese: true)?.code, "yue")
    }

    /// Each language is in the settings' list once, with the pack it is transcribed with.
    func testTheListOfRecognizers() {
        let labels = LuminaSpeechManifest.recognizers.flatMap { LuminaSpeechManifest.heardLabels(of: $0) }
        XCTAssertEqual(labels.count, Set(labels).count)
        XCTAssertEqual(labels.count, 74)
        XCTAssertTrue(labels.contains("ku-Sorani") && !labels.contains("ckb"))
        // English and Persian are better in others.
        XCTAssertFalse(LuminaSpeechManifest.recognizers.contains(where: { $0.file == "en-fa.tzf.gz" }))
        XCTAssertEqual(LuminaSpeechManifest.heardLabels(of: LuminaSpeechManifest.model(file: "en-ru-uk.tzf.gz")!), ["en", "ru", "uk"])
    }

    func testLanguageCodes() {
        for (code, label) in [("zh-Hant-TW", "zh"), ("zh-hans", "zh"), ("zh_HK", "zh"), ("yue-Hant-HK", "yue"), ("nb", "no"), ("nn-NO", "no"), ("iw", "he"), ("in", "id"), ("pt-BR", "pt"), ("en", "en"), ("fil", "tl"), ("ckb", "ku-Sorani"), ("", "")] {
            XCTAssertEqual(LuminaSpeechManifest.heardLabel(forLanguageCode: code), label, code)
        }
        XCTAssertEqual(LuminaSpeechManifest.languageCode(forHeard: "ku-Kurmanji"), "kmr")
        XCTAssertEqual(LuminaSpeechManifest.languageCode(forHeard: "zh"), "zh")
    }

    /// What the question before a download and the settings' list call them.
    func testLanguageNames() {
        XCTAssertEqual(LuminaSpeechManifest.name(ofHeard: "ja", interfaceLanguage: "en"), "Japanese")
        XCTAssertEqual(LuminaSpeechManifest.name(ofHeard: "ja", interfaceLanguage: "fr"), "Japonais")
        for interfaceLanguage in ["en", "zh-hans", "zh-hant"] {
            var names = Set<String>()
            for label in LuminaSpeechManifest.recognizers.flatMap({ LuminaSpeechManifest.heardLabels(of: $0) }) + LuminaSpeechManifest.labelsWithoutPack.filter({ $0 != "other" }) {
                let name = LuminaSpeechManifest.name(ofHeard: label, interfaceLanguage: interfaceLanguage)
                XCTAssertNotEqual(name, label)
                XCTAssertFalse(name.contains(", "), name)
                XCTAssertTrue(names.insert(name).inserted, "\(name) twice in \(interfaceLanguage)")
            }
        }
    }
}
