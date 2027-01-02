import Foundation

// LuminaGram: the same rule, with the same answers, as in our Android and desktop apps. All three are checked with the
// same vectors (Tests/Data/lang-choice-vectors.json): change none of them alone.

/// Which language a voice message is transcribed in: the one that is heard. Only when tinylid is unsure do hints count,
/// and then only for a language it does hear: a recognizer run in the wrong language writes fluent nonsense.
public enum LuminaSpeechLanguageChoice {
    public enum How: String {
        /// Heard clearly.
        case direct
        /// Heard less clearly: the likeliest with the hints counted in.
        case weighed
        /// Not heard: the language the sender writes in.
        case text
        /// Nothing to go by.
        case unknown
    }

    public struct Choice: Equatable {
        /// tinylid's label; nil when it is `unknown`.
        public let language: String?
        public let how: How

        public init(language: String?, how: How) {
            self.language = language
            self.how = how
        }
    }

    /// Languages that are easily taken for each other, and that one recognizer writes: what is heard of them counts
    /// together. A shared recognizer alone is not enough: nobody takes English for Russian.
    private static let closeLanguages: [[String]] = [["id", "ms"], ["ru", "uk"], ["bs", "hr", "sr"], ["cs", "sk"], ["hi", "ur"], ["da", "no"]]

    /// A language with those close to it, and what is heard of them.
    private struct Group {
        let languages: [String]
        private(set) var probability = 0.0
        /// The probability with the hints counted in.
        private(set) var score = 0.0
        private(set) var isHinted = false
        /// Which one of them it is, if it is one of them: the likeliest with the hints counted in, unless the sender writes in
        /// one of them, see `language(among:heard:textLanguage:)`.
        var language: String
        private var languageScore = -1.0

        init(of language: String) {
            self.languages = LuminaSpeechLanguageChoice.closeLanguages.first(where: { $0.contains(language) }) ?? [language]
            self.language = language
        }

        mutating func add(_ language: String, probability: Double, weight: Double) {
            let score = probability * weight
            self.probability += probability
            self.score += score
            self.isHinted = self.isHinted || weight > 1.0
            if score > self.languageScore {
                self.language = language
                self.languageScore = score
            }
        }
    }

    /// How much more what the sender writes counts than what is heard, to tell close languages apart.
    private static let textWeightAmongClose = 64.0

    /// Not even people can tell Malay from Indonesian by a few words, and Bosnian, Croatian and Serbian, or Hindi and Urdu,
    /// are spoken alike and written in different scripts. So when the sender writes in one of these it is that one, however
    /// clearly another one of them is heard.
    private static func isUpToSender(_ languages: [String]) -> Bool {
        return ["id", "bs", "hi"].contains(where: { languages.contains($0) })
    }

    /// Which of some close languages it is, if the sender writes in one of them. The ear can hardly tell them apart, but the
    /// sender has. Where that is not up to them another one can still be clear enough: many write Ukrainian and speak Russian,
    /// and with the wrong one of the two a recognizer writes nonsense.
    private static func language(among languages: [String], heard: [(key: String, value: Double)], textLanguage: String) -> String {
        if LuminaSpeechLanguageChoice.isUpToSender(languages) {
            return textLanguage
        }
        let score: ((key: String, value: Double)) -> Double = { entry in
            return entry.value * (entry.key == textLanguage ? LuminaSpeechLanguageChoice.textWeightAmongClose : 1.0)
        }
        return heard.filter({ languages.contains($0.key) }).max(by: { score($0) < score($1) })?.key ?? textLanguage
    }

    private static func isLanguage(_ label: String) -> Bool {
        return !label.isEmpty && label != "other"
    }

    /// How sure tinylid has to be of its first guess after this much speech: short clips mislead it.
    public static func requiredProbability(speechSeconds: Double) -> Double {
        if speechSeconds <= 1.0 {
            return 0.85
        } else if speechSeconds <= 2.0 {
            return 0.85 - 0.10 * (speechSeconds - 1.0)
        } else if speechSeconds <= 5.0 {
            return 0.75 - 0.05 * (speechSeconds - 2.0)
        } else {
            return 0.60
        }
    }

    /// The same for a language the sender doesn't write in, which speaks against it. More than any of those.
    private static let requiredProbabilityAgainstText = 0.90

    /// Whether a language is heard so clearly that it is chosen whatever the sender writes: that need not be looked up.
    public static func isBeyondDoubt(probabilities: [String: Double]) -> Bool {
        return probabilities.contains(where: {
            return LuminaSpeechLanguageChoice.isLanguage($0.key)
                && $0.value >= LuminaSpeechLanguageChoice.requiredProbabilityAgainstText
                && !LuminaSpeechLanguageChoice.isUpToSender(Group(of: $0.key).languages)
        })
    }

    /// - Parameters:
    ///   - speechSeconds: how much speech tinylid heard (without the silence around it).
    ///   - probabilities: what it says, by label. `other` (a language it has no name for) is never chosen.
    ///   - textLanguage: what the sender writes in this chat, when that is clear.
    ///   - interfaceLanguage: the app's own language.
    ///   - downloadedLanguages: those whose recognizer is on the device.
    /// All languages are tinylid's labels (`LuminaSpeechManifest.heardLabel(forLanguageCode:)`).
    public static func choose(speechSeconds: Double, probabilities: [String: Double], textLanguage: String?, interfaceLanguage: String?, downloadedLanguages: Set<String>) -> Choice {
        let textLanguage = textLanguage.flatMap { $0.isEmpty ? nil : $0 }
        // In the order of the names, so a tie doesn't depend on the dictionary.
        let heard = probabilities.filter { LuminaSpeechLanguageChoice.isLanguage($0.key) }.sorted(by: { $0.key < $1.key })

        // Whether a hint speaks for a language. Who speaks Cantonese writes Chinese; not the other way round.
        let speaks: (String?, String) -> Bool = { hint, language in
            return hint == language || (hint == "zh" && language == "yue")
        }
        let required: (Group) -> Double = { group in
            let required = LuminaSpeechLanguageChoice.requiredProbability(speechSeconds: speechSeconds)
            guard textLanguage != nil, !group.languages.contains(where: { speaks(textLanguage, $0) }) else {
                return required
            }
            return max(required, LuminaSpeechLanguageChoice.requiredProbabilityAgainstText)
        }

        if let likeliest = heard.max(by: { $0.value < $1.value }), likeliest.value >= required(Group(of: likeliest.key)) {
            let languages = Group(of: likeliest.key).languages
            if let textLanguage, languages.contains(textLanguage), LuminaSpeechLanguageChoice.isUpToSender(languages) {
                return Choice(language: textLanguage, how: .direct)
            }
            return Choice(language: likeliest.key, how: .direct)
        }

        var groups: [Group] = []
        for (language, probability) in heard {
            var weight = 1.0
            if speaks(textLanguage, language) {
                weight *= 4.0
            }
            if speaks(interfaceLanguage, language) {
                weight *= 2.0
            }
            if downloadedLanguages.contains(language) {
                weight *= 1.5
            }
            let index = groups.firstIndex(where: { $0.languages.contains(language) }) ?? groups.count
            if index == groups.count {
                groups.append(Group(of: language))
            }
            groups[index].add(language, probability: probability, weight: weight)
        }
        if let textLanguage, let index = groups.firstIndex(where: { $0.languages.contains(textLanguage) }) {
            groups[index].language = LuminaSpeechLanguageChoice.language(among: groups[index].languages, heard: heard, textLanguage: textLanguage)
        }

        if let likeliest = groups.max(by: { $0.probability < $1.probability }), likeliest.languages.count > 1, likeliest.probability >= required(likeliest) {
            return Choice(language: likeliest.language, how: .direct)
        }
        if let best = groups.filter({ $0.probability >= ($0.isHinted ? 0.10 : 0.40) }).max(by: { $0.score < $1.score }) {
            return Choice(language: best.language, how: .weighed)
        }

        guard let textLanguage else {
            return Choice(language: nil, how: .unknown)
        }
        // Who writes Chinese may speak Mandarin or Cantonese.
        let isCantonese = textLanguage == "zh" && (probabilities["yue"] ?? 0.0) > (probabilities["zh"] ?? 0.0)
        return Choice(language: isCantonese ? "yue" : textLanguage, how: .text)
    }

    /// For a second choice, when the recognizer of `language` had nothing to write: without that language, and without
    /// those close to it, which the same recognizer writes.
    public static func probabilities(_ probabilities: [String: Double], without language: String) -> [String: Double] {
        let tried = Group(of: language).languages
        return probabilities.filter { !tried.contains($0.key) }
    }

    // MARK: - What the sender writes in

    /// How much of it is enough to tell, in UTF-8: a fair measure of how much a text says in any script.
    private static let enoughBytes = 24
    /// How sure what tells the languages of texts apart has to be.
    private static let requiredTextProbability = 0.65
    /// Characters of written Cantonese that Mandarin does without. What tells the languages of texts apart knows only one
    /// Chinese, and somebody who writes these speaks Cantonese.
    private static let cantonese = Set("嘅咗喺唔佢哋冇啲嚟嗰咁嘢噉".unicodeScalars)
    /// Words that are common in one of these two languages and hardly ever used in the other one. The system takes every
    /// Malay text for Indonesian.
    private static let malayWords: Set<String> = [
        "akaun", "aktiviti", "awak", "baharu", "bahawa", "berbeza", "beza", "bilik", "cakap", "cuba", "dihantar",
        "diorang", "disember", "emel", "encik", "esok", "filem", "hantar", "iaitu", "isnin", "je", "jom", "julai",
        "jumaat", "kasut", "kat", "kenderaan", "kerana", "khamis", "kitorang", "korang", "kualiti", "lapan", "mahu",
        "maklumat", "menghantar", "mesej", "mesyuarat", "minit", "muzik", "nak", "ogos", "pautan", "perbezaan",
        "perkhidmatan", "polis", "sahaja", "saiz", "seluar", "sembang", "sikit", "sila", "syarikat", "takde", "telefon",
        "televisyen", "tengok", "tetapan", "universiti"
    ]
    private static let indonesianWords: Set<String> = [
        "agustus", "aja", "aktivitas", "akun", "ayo", "bahwa", "banget", "beda", "bener", "berbeda", "besok", "bikin",
        "bisa", "cewek", "coba", "cowok", "deh", "delapan", "desember", "doang", "dokter", "dong", "emang", "engga",
        "enggak", "ga", "gak", "gimana", "grup", "gue", "gw", "juli", "jumat", "juni", "kagak", "kalian", "kalo",
        "kamis", "kantor", "kapan", "karena", "karna", "kayak", "kemarin", "kendaraan", "ketemu", "kok", "kualitas",
        "makasih", "mencoba", "menit", "mobil", "musik", "ngga", "nggak", "ngomong", "nonton", "obrolan", "pengen",
        "perbedaan", "perusahaan", "polisi", "pria", "senin", "sih", "tautan", "telepon", "telpon", "temen", "uang",
        "udah", "universitas", "yaitu"
    ]

    /// `textLanguage` for somebody who has written `text` in this chat, or nil. A wrong hint does more harm than none: there
    /// has to be enough of it, and both halves of it have to be in the same language as the whole. `probabilities`: of the
    /// languages a text may be in, by their codes.
    public static func textLanguage(of text: String, probabilities: (String) -> [String: Double]) -> String? {
        guard text.utf8.count >= LuminaSpeechLanguageChoice.enoughBytes else {
            return nil
        }
        func label(_ text: String) -> String? {
            // Both ways of writing Chinese are one language here, and so are Malay and Indonesian.
            var labels: [String: Double] = [:]
            for (code, probability) in probabilities(text) where code != "und" {
                let label = LuminaSpeechManifest.heardLabel(forLanguageCode: code)
                labels[label == "ms" ? "id" : label, default: 0.0] += probability
            }
            guard let likeliest = labels.max(by: { $0.value < $1.value }), !likeliest.key.isEmpty, likeliest.value >= LuminaSpeechLanguageChoice.requiredTextProbability else {
                return nil
            }
            return likeliest.key
        }
        let half = text.count / 2
        guard let language = label(text), label(String(text.prefix(half))) == language, label(String(text.dropFirst(half))) == language else {
            return nil
        }
        // Who mixes Mandarin and Cantonese still writes Chinese: the whole text says which.
        switch language {
        case "zh":
            return LuminaSpeechLanguageChoice.isCantonese(text) ? "yue" : language
        case "id":
            return LuminaSpeechLanguageChoice.malayOrIndonesian(text) ?? language
        default:
            return language
        }
    }

    /// Which of the two a text is in, by the words that only one of them has: "ms" or "id", or nil when they don't tell.
    public static func malayOrIndonesian(_ text: String) -> String? {
        var malay = 0
        var indonesian = 0
        for word in text.lowercased().unicodeScalars.split(whereSeparator: { !("a" ... "z").contains($0) }) {
            let word = String(word)
            if LuminaSpeechLanguageChoice.malayWords.contains(word) {
                malay += 1
            } else if LuminaSpeechLanguageChoice.indonesianWords.contains(word) {
                indonesian += 1
            }
        }
        return malay > indonesian ? "ms" : (indonesian > malay ? "id" : nil)
    }

    /// Whether Chinese text is written the way Cantonese is spoken.
    public static func isCantonese(_ text: String) -> Bool {
        var cantonese = 0
        var all = 0
        for character in text.unicodeScalars where character.properties.isIdeographic {
            all += 1
            if LuminaSpeechLanguageChoice.cantonese.contains(character) {
                cantonese += 1
            }
        }
        return cantonese >= 2 && cantonese * 25 >= all
    }

    /// Whether that is why nothing was chosen: a language is heard, and it is none of those tinylid has a name for.
    /// Another engine may still understand it.
    public static func isOtherLanguage(probabilities: [String: Double]) -> Bool {
        // As sure as it has to be of a language that no hint speaks for.
        return (probabilities["other"] ?? 0.0) >= 0.40
    }
}
