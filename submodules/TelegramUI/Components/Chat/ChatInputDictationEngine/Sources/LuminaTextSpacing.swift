import Foundation

/// LuminaGram: Chinese and Japanese are written without spaces. Within one window the library says so itself
/// (`TinyASRWord.joinsPrevious`), but not where two windows meet, two recognizers' texts, or a dictation and the text that
/// was there before it; nor can their words be counted by the spaces between them.
public enum LuminaTextSpacing {
    /// Whether `text` follows `previous` without a space: a Chinese or Japanese character is on either side of the gap
    /// (the library's own rule, `char_units`), whatever punctuation is in it.
    public static func joins(_ text: String, after previous: String) -> Bool {
        return LuminaTextSpacing.isUnspaced(text.unicodeScalars.first(where: LuminaTextSpacing.isLetterOrDigit)) || LuminaTextSpacing.isUnspaced(previous.unicodeScalars.last(where: LuminaTextSpacing.isLetterOrDigit))
    }

    /// The words of `text`: the runs between spaces, where a Chinese or Japanese character is a word of its own. Marks
    /// stay with the word before them ("好，"), as the library has it.
    public static func words(in text: String) -> [String] {
        var words: [String] = []
        // The last letter or digit of the run so far; nil after a space.
        var previous: Unicode.Scalar?
        var continuesRun = false
        for character in text {
            if character.isWhitespace || character.isNewline {
                continuesRun = false
                previous = nil
                continue
            }
            let letter = character.unicodeScalars.first(where: LuminaTextSpacing.isLetterOrDigit)
            let startsWord = letter != nil && (LuminaTextSpacing.isUnspaced(letter) || LuminaTextSpacing.isUnspaced(previous))
            if continuesRun && !startsWord {
                words[words.count - 1].append(character)
            } else {
                words.append(String(character))
            }
            continuesRun = true
            previous = letter ?? previous
        }
        return words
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
