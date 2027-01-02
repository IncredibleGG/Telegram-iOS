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
        /// Which one of them it is, if it is one of them: the likeliest with the hints counted in.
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
        return probabilities.contains(where: { LuminaSpeechLanguageChoice.isLanguage($0.key) && $0.value >= LuminaSpeechLanguageChoice.requiredProbabilityAgainstText })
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
            // Close languages are told apart better by what the sender writes than by ear.
            groups[index].language = textLanguage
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

    /// Whether that is why nothing was chosen: a language is heard, and it is none of those tinylid has a name for.
    /// Another engine may still understand it.
    public static func isOtherLanguage(probabilities: [String: Double]) -> Bool {
        // As sure as it has to be of a language that no hint speaks for.
        return (probabilities["other"] ?? 0.0) >= 0.40
    }
}
