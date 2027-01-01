import Foundation

/// tinylid's label for a locale identifier ("ru-RU", "ru_RU", "zh-Hans-CN" → "ru", "zh"): the language code, plus the
/// renames tinylid's label list needs. No model is needed, so candidates can be mapped before tinylid has loaded.
/// tinyasr's packs name their own codes, the label itself for most ("ru") but not all ("uz-Latn", "uz-Cyrl"):
/// `TinyASRLanguageCodes` maps between them.
public enum DictationLanguageLabel {
    /// Codes keyboards and locales name a language by where tinylid and the packs have another: Norwegian's two written
    /// forms are one language ("no"; the pack writes either, "no-Bokmål" or "no-Nynorsk"), as Kurdish's Sorani and
    /// Kurmanji are ("ku").
    private static let renames: [String: String] = ["nb": "no", "nn": "no", "ckb": "ku", "kmr": "ku"]

    /// tinylid's classes are ISO 639-1 codes, plus `yue` for Cantonese (`EngineValuesTests.testLabelsAreTheModels`
    /// checks the mapped labels against the real model). A language it has no class for keeps its own code; in a
    /// dictation `other` on top stands for the keyboard's or the system's language (`SpeechVerdict.judge`'s
    /// `otherFallback`).
    public static func label(forIdentifier identifier: String) -> String {
        let parts = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { String($0) }
        let code = parts.first?.lowercased() ?? identifier.lowercased()
        // Apple's Cantonese is zh-HK (and yue-CN); Chinese elsewhere is Mandarin.
        if code == "zh", parts.dropFirst().contains(where: { ["HK", "MO"].contains($0.uppercased()) }) {
            return "yue"
        }
        return DictationLanguageLabel.renames[code] ?? code
    }
}
