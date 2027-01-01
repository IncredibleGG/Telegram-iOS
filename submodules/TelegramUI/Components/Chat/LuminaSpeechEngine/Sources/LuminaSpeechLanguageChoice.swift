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

    /// How sure tinylid has to be of its first guess after this much speech: short clips mislead it.
    public static func requiredProbability(speechSeconds: Double) -> Double {
        if speechSeconds <= 1.0 {
            return 0.85
        } else if speechSeconds <= 2.0 {
            return 0.85 - 0.10 * (speechSeconds - 1.0)
        } else if speechSeconds < 5.0 {
            return 0.75 - 0.15 * (speechSeconds - 2.0) / 3.0
        } else {
            return 0.60
        }
    }

    /// - Parameters:
    ///   - speechSeconds: how much speech tinylid heard (without the silence around it).
    ///   - probabilities: what it says, by label. `other` (a language it has no name for) is never chosen.
    ///   - textLanguage: what the sender writes in this chat, when that is clear.
    ///   - interfaceLanguage: the app's own language.
    ///   - downloadedLanguages: those whose recognizer is on the device.
    /// All languages are tinylid's labels (`LuminaSpeechManifest.heardLabel(forLanguageCode:)`).
    public static func choose(speechSeconds: Double, probabilities: [String: Double], textLanguage: String?, interfaceLanguage: String?, downloadedLanguages: Set<String>) -> Choice {
        // In the order of the names, so a tie doesn't depend on the dictionary.
        let heard = probabilities.filter { $0.key != "other" }.sorted(by: { $0.key < $1.key })

        var likeliest: (language: String, probability: Double)?
        for (language, probability) in heard where probability > (likeliest?.probability ?? -1.0) {
            likeliest = (language, probability)
        }
        if let likeliest, likeliest.probability >= LuminaSpeechLanguageChoice.requiredProbability(speechSeconds: speechSeconds) {
            return Choice(language: likeliest.language, how: .direct)
        }

        var best: (language: String, score: Double)?
        for (language, probability) in heard {
            var weight = 1.0
            if language == textLanguage {
                weight *= 4.0
            }
            if language == interfaceLanguage {
                weight *= 2.0
            }
            if downloadedLanguages.contains(language) {
                weight *= 1.5
            }
            guard probability >= (weight > 1.0 ? 0.10 : 0.40) else {
                continue
            }
            let score = probability * weight
            if score > (best?.score ?? 0.0) {
                best = (language, score)
            }
        }
        if let best {
            return Choice(language: best.language, how: .weighed)
        }

        if let textLanguage, !textLanguage.isEmpty {
            return Choice(language: textLanguage, how: .text)
        }
        return Choice(language: nil, how: .unknown)
    }

    /// Whether that is why nothing was chosen: a language is heard, and it is none of those tinylid has a name for.
    /// Another engine may still understand it.
    public static func isOtherLanguage(probabilities: [String: Double]) -> Bool {
        // As sure as it has to be of a language that no hint speaks for.
        return (probabilities["other"] ?? 0.0) >= 0.40
    }
}
