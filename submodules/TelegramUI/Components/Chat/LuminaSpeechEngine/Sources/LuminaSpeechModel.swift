import Foundation

// LuminaGram: the speech models behind our own transcribe button. The official client gets its models from Telegram's
// servers (`messages.getTranscriptionModels`, behind the `speech_to_text` app config and a killswitch); ours are the same
// files on our own mirror, named here with their sizes and checksums, so the button works whatever the server offers.
// Everything is fixed when the app is built (`LuminaSpeechManifest`): nothing but the files themselves is ever fetched.

/// One file of the mirror. It is stored there gzipped; the libraries read it unzipped.
public struct LuminaSpeechModel: Hashable {
    public enum Kind: String {
        /// A recognizer pack, for one or more languages.
        case recognizer = "asr"
        /// Silero VAD: finds the speech in a recording, for every recognizer and for the language identifier.
        case voiceActivity = "vad"
        /// tinylid: says which language is spoken.
        case languageIdentifier = "lid"
        /// tinypar: paragraph breaks. On the mirror, not used here.
        case paragraphs = "par"
    }

    /// The name on the mirror: "zh.tzf.gz".
    public let file: String
    public let kind: Kind
    /// What a recognizer can write, in the codes its file has: "zh-Hans", "no-Bokmål".
    public let languages: [String]
    public let gzSize: Int64
    public let gzSha256: String
    public let rawSize: Int64
    public let rawSha256: String

    public init(file: String, kind: Kind, languages: [String], gzSize: Int64, gzSha256: String, rawSize: Int64, rawSha256: String) {
        self.file = file
        self.kind = kind
        self.languages = languages
        self.gzSize = gzSize
        self.gzSha256 = gzSha256
        self.rawSize = rawSize
        self.rawSha256 = rawSha256
    }

    /// The name once unzipped, which is also what the official client calls its copy: "zh.tzf".
    public var name: String {
        return self.file.hasSuffix(".gz") ? String(self.file.dropLast(3)) : self.file
    }

    /// Where it is downloaded from. The folder is named after the file's checksum, so an address never changes content.
    public var url: URL {
        return URL(string: "\(LuminaSpeechManifest.mirror)/\(self.gzSha256.prefix(16))/\(self.file)")!
    }
}

/// The recognizer for one language: its file, and the code that file knows the language by.
public struct LuminaSpeechPack: Hashable {
    public let model: LuminaSpeechModel
    public let code: String

    public init(model: LuminaSpeechModel, code: String) {
        self.model = model
        self.code = code
    }
}

/// What the mirror has for the library this build links. The lists are in `LuminaSpeechManifest+Files.swift`, written by
/// `generate-manifest.py`.
public enum LuminaSpeechManifest {
    public static let mirror = "https://pub-d6a54d2e5f5947e2b0b23fb8e27ce0a5.r2.dev/models/tinyasr"

    struct Target {
        let file: String
        let code: String
    }

    private static let modelsByFile: [String: LuminaSpeechModel] = {
        var result: [String: LuminaSpeechModel] = [:]
        for model in LuminaSpeechManifest.models {
            result[model.file] = model
        }
        return result
    }()

    public static func model(file: String) -> LuminaSpeechModel? {
        return LuminaSpeechManifest.modelsByFile[file]
    }

    /// The two small files that every transcription needs before a language is known.
    public static let languageIdentifier: LuminaSpeechModel = LuminaSpeechManifest.models.first(where: { $0.kind == .languageIdentifier })!
    public static let voiceActivity: LuminaSpeechModel = LuminaSpeechManifest.models.first(where: { $0.kind == .voiceActivity })!

    /// The recognizer for what tinylid heard (its label: "zh", "yue", "ku-Sorani"); nil for a language without one.
    /// Chinese is written in the script of the app's own language: one recognizer, two codes ("zh" itself mixes them).
    public static func pack(forHeard label: String, traditionalChinese: Bool) -> LuminaSpeechPack? {
        guard let target = LuminaSpeechManifest.targets[label], let model = LuminaSpeechManifest.model(file: target.file) else {
            return nil
        }
        if label == "zh" {
            return LuminaSpeechPack(model: model, code: traditionalChinese ? "zh-Hant" : "zh-Hans")
        }
        return LuminaSpeechPack(model: model, code: target.code)
    }

    /// The labels tinylid may say that lead to `model`, in order. The same language under two names (Kurdish's, in the
    /// two versions of tinylid's file) is there once, as the linked library says it.
    public static func heardLabels(of model: LuminaSpeechModel) -> [String] {
        return LuminaSpeechManifest.targets.filter { $0.value.file == model.file && LuminaSpeechManifest.olderLabels[$0.key] == nil }.map(\.key).sorted()
    }

    /// The labels of tinylid's file, where the library renames them.
    private static let olderLabels: [String: String] = ["ckb": "ku-Sorani", "kmr": "ku-Kurmanji"]

    /// The recognizers that some language leads to: what the settings list. (A pack whose languages all have a better one
    /// is never asked for.)
    public static let recognizers: [LuminaSpeechModel] = LuminaSpeechManifest.models.filter { $0.kind == .recognizer && !LuminaSpeechManifest.heardLabels(of: $0).isEmpty }

    /// tinylid's label for a language code that text, a keyboard or the interface names ("zh-Hant-TW", "nb", "iw"): what
    /// the hints of `LuminaSpeechLanguageChoice` are given in.
    public static func heardLabel(forLanguageCode code: String) -> String {
        let parts = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.lowercased() }
        guard let base = parts.first else {
            return ""
        }
        return LuminaSpeechManifest.renamedCodes[base] ?? base
    }

    private static let renamedCodes: [String: String] = [
        "nb": "no", "nn": "no",
        "iw": "he", "in": "id", "ji": "yi",
        "fil": "tl",
        "ckb": "ku-Sorani", "kmr": "ku-Kurmanji", "ku": "ku-Kurmanji",
        "cmn": "zh",
        "sh": "sr"
    ]

    /// What people call the language of a label in `interfaceLanguage` (a language code): "Japanese", "日文".
    public static func name(ofHeard label: String, interfaceLanguage: String) -> String {
        guard var name = Locale(identifier: interfaceLanguage).localizedString(forLanguageCode: LuminaSpeechManifest.languageCode(forHeard: label)), let first = name.first else {
            return label
        }
        // "Kurdish, Sorani", as the system has it in English, would read as two languages.
        if let comma = name.range(of: ", ") {
            name = "\(name[..<comma.lowerBound]) (\(name[comma.upperBound...]))"
        }
        // As at the beginning of a line, also where it is written small inside a sentence ("Japonais").
        return first.uppercased() + name.dropFirst()
    }

    /// The code the system can name a label by ("ku-Sorani" has no name, "ckb" has).
    public static func languageCode(forHeard label: String) -> String {
        switch label {
        case "ku-Sorani":
            return "ckb"
        case "ku-Kurmanji":
            return "kmr"
        default:
            return label
        }
    }
}
