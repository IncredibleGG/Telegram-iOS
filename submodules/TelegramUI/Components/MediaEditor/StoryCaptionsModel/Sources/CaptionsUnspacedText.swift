import Foundation

// LuminaGram: Chinese, Japanese, Thai, Lao, Khmer and Burmese are written without spaces. What the transcriber takes for
// a word there is a whole utterance, or one character that joins the one before it. An utterance as one caption word
// would be shrunk until it fits on a line, so it is cut where a line may break, and the pieces are shown as they are
// written, without spaces between them (`CaptionWord.joinsPrevious`).

/// The text of `words` as it is read.
public func captionsText(_ words: ArraySlice<CaptionWord>) -> String {
    var text = ""
    for word in words {
        text += (text.isEmpty || word.joinsPrevious ? "" : " ") + word.text
    }
    return text
}

/// The transcriber's words as caption words. Those that join the word before them make one text with it, unless there is
/// a pause between them. In a script without spaces that text is cut into the words a line can be made of: each keeps the
/// times its characters have, or its share of them where there is one time for all. Any other text stays one word.
public func captionsWords(_ units: [CaptionWord]) -> [CaptionWord] {
    var runs: [[CaptionWord]] = []
    for var unit in units {
        unit.text = unit.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if unit.text.isEmpty {
            continue
        }
        if unit.joinsPrevious, let last = runs.last?.last, unit.start - last.end < phrasePauseThreshold {
            runs[runs.count - 1].append(unit)
        } else {
            runs.append([unit])
        }
    }

    var result: [CaptionWord] = []
    for run in runs {
        // Lengths are in UTF-16: letters of two units may be one character in the text.
        var unit = 0
        var unitOffset = 0
        var offset = 0
        for (index, piece) in captionsPieces(run.map { $0.text }.joined()).enumerated() {
            while offset >= unitOffset + run[unit].text.utf16.count {
                unitOffset += run[unit].text.utf16.count
                unit += 1
            }
            let start = run[unit].time(at: offset - unitOffset)
            offset += piece.utf16.count
            while offset > unitOffset + run[unit].text.utf16.count {
                unitOffset += run[unit].text.utf16.count
                unit += 1
            }
            let end = run[unit].time(at: offset - unitOffset)
            result.append(CaptionWord(text: piece, start: start, end: max(start, end), joinsPrevious: index > 0 || run[0].joinsPrevious))
        }
    }
    return result
}

private extension CaptionWord {
    /// `offset` in UTF-16 units of the text: the times of its characters, as far as they are known.
    func time(at offset: Int) -> Double {
        let count = self.text.utf16.count
        return offset >= count ? self.end : self.start + (self.end - self.start) * Double(offset) / Double(count)
    }
}

/// `text`, which has no spaces, cut where a line may break if it is in one of these scripts. In Chinese and Japanese that
/// is at every character, but punctuation and signs stay with what they belong to.
private func captionsPieces(_ text: String) -> [String] {
    guard text.contains(where: { CaptionsCharacterKind($0) == .unspaced || CaptionsCharacterKind($0) == .dictionary }) else {
        return [text]
    }
    var pieces: [String] = []
    var needsDictionary: [Bool] = []
    // Whether a line may break after the last character, as far as that is for it to say.
    var breaks = false
    var previous: CaptionsCharacterKind?
    var following = text.dropFirst().makeIterator()
    for character in text {
        let kind = CaptionsCharacterKind(character, before: following.next())
        let isOpening = previous == .opening || previous == .sign || previous == .hyphen
        let startsPiece: Bool
        switch kind {
        case .unspaced, .opening:
            startsPiece = !isOpening
        case .letter, .dictionary, .sign:
            startsPiece = !isOpening && breaks
        case .hyphen:
            startsPiece = !isOpening && breaks && previous != .unspaced
        case .mark, .closing:
            startsPiece = false
        }
        if startsPiece || pieces.isEmpty {
            pieces.append("")
            needsDictionary.append(false)
        }
        pieces[pieces.count - 1].append(character)
        switch kind {
        case .unspaced, .closing:
            breaks = true
        case .letter:
            breaks = false
        case .dictionary:
            breaks = false
            needsDictionary[pieces.count - 1] = true
        case .opening, .mark, .sign, .hyphen:
            break
        }
        previous = kind
    }
    return zip(pieces, needsDictionary).flatMap { $0.1 ? captionsDictionaryPieces($0.0) : [$0.0] }
}

private enum CaptionsCharacterKind {
    /// A letter of Chinese or Japanese: a line may break on either side of it.
    case unspaced
    /// Theirs too, but it never begins a line.
    case closing
    /// A letter of Thai, Lao, Burmese or Khmer, whose words only a dictionary tells apart.
    case dictionary
    /// Any other letter, or a digit.
    case letter
    /// A bracket or a quote that belongs to what follows.
    case opening
    /// The sign of a price, a name or a number that follows: "$20", "@小明", "+5". It may belong to what is before it too:
    /// "NT$20".
    case sign
    /// The one of a number that is also written between two. So it doesn't begin a line right after a character: what is
    /// "-5" there may be "9點-10點".
    case hyphen
    /// Anything else: it belongs to what is before it.
    case mark

    private static let neverFirst: Set<Character> = Set("ーぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶ々〻ゝゞヽヾ")

    init(_ character: Character, before next: Character? = nil) {
        guard let scalar = character.unicodeScalars.first else {
            self = .mark
            return
        }
        if let next, let sign = CaptionsCharacterKind.sign(character, of: next) {
            self = sign
            return
        }
        let isLetter = scalar.properties.isAlphabetic || scalar.properties.numericType != nil
        switch scalar.value {
        case 0x2E80 ... 0x312F, 0x31A0 ... 0x9FFF, 0xF900 ... 0xFAFF, 0xFF00 ... 0xFF9F, 0x20000 ... 0x3FFFF:
            if scalar.properties.generalCategory == .openPunctuation {
                self = .opening
            } else {
                self = isLetter && !CaptionsCharacterKind.neverFirst.contains(character) ? .unspaced : .closing
            }
        case 0x0E00 ... 0x0EFF, 0x1000 ... 0x109F, 0x1780 ... 0x17FF:
            self = .dictionary
        default:
            if isLetter {
                self = .letter
            } else if scalar.properties.generalCategory == .openPunctuation || scalar.properties.generalCategory == .initialPunctuation {
                self = .opening
            } else {
                self = .mark
            }
        }
    }

    /// Nil: it isn't one, or not of what follows.
    private static func sign(_ character: Character, of next: Character) -> CaptionsCharacterKind? {
        guard let scalar = character.unicodeScalars.first, let nextScalar = next.unicodeScalars.first else {
            return nil
        }
        let isDigit = nextScalar.properties.generalCategory == .decimalNumber
        switch character {
        case "@", "＠", "#", "＃":
            return isDigit || nextScalar.properties.isAlphabetic ? .sign : nil
        case "+", "＋", "±", "−":
            return isDigit ? .sign : nil
        case "-", "－":
            return isDigit ? .hyphen : nil
        default:
            // Before a Chinese character it belongs to what is before it: "五十€".
            return scalar.properties.generalCategory == .currencySymbol && (isDigit || CaptionsCharacterKind(next) == .letter) ? .sign : nil
        }
    }
}

private func captionsDictionaryPieces(_ text: String) -> [String] {
    let string = text as NSString
    // The system's locale: the tokenizer of some languages cuts otherwise.
    guard let tokenizer = CFStringTokenizerCreate(nil, string, CFRange(location: 0, length: string.length), kCFStringTokenizerUnitLineBreak, CFLocaleGetSystem()) else {
        return [text]
    }
    var pieces: [String] = []
    var offset = 0
    while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
        let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
        let end = range.location + range.length
        if end > offset {
            pieces.append(string.substring(with: NSRange(location: offset, length: end - offset)))
            offset = end
        }
    }
    if offset < string.length {
        pieces.append(string.substring(from: offset))
    }
    return pieces
}
