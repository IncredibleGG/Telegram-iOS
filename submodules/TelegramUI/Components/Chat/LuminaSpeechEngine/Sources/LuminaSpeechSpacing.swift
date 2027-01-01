import Foundation

/// Whether two words are written with a space between them. Within a window the library says so itself (`join`), but it
/// says nothing about a window's first word, so a long Chinese message would get a space every 30 seconds.
enum LuminaSpeechSpacing {
    /// Whether `word` follows `previous` without a space: a Chinese or Japanese character is on either side of the gap
    /// (the library's own rule within a window).
    static func joins(_ word: String, after previous: String) -> Bool {
        return LuminaSpeechSpacing.isUnspaced(word.unicodeScalars.first(where: LuminaSpeechSpacing.isLetterOrDigit)) || LuminaSpeechSpacing.isUnspaced(previous.unicodeScalars.last(where: LuminaSpeechSpacing.isLetterOrDigit))
    }

    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private static func isUnspaced(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else {
            return false
        }
        // Korean is written with spaces.
        return scalar.value >= 0x2E80 && !(0xAC00 ... 0xD7FF).contains(scalar.value) && scalar.properties.isAlphabetic
    }
}
