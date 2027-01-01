import Foundation
import CoreGraphics

let phrasePauseThreshold: Double = 0.7
private let phraseLinger: Double = 1.5

/// Drops empty and whitespace-only words, clamps `end >= start` and sorts by start (stable).
public func captionsSanitizedWords(_ words: [CaptionWord]) -> [CaptionWord] {
    var result: [CaptionWord] = []
    for word in words {
        if word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            continue
        }
        var word = word
        if word.end < word.start {
            word.end = word.start
        }
        result.append(word)
    }
    return result.enumerated().sorted { lhs, rhs in
        if lhs.element.start != rhs.element.start {
            return lhs.element.start < rhs.element.start
        }
        return lhs.offset < rhs.offset
    }.map { $0.element }
}

private func captionsWordEndsSentence(_ text: String) -> Bool {
    guard let last = text.last else {
        return false
    }
    if last == "." || last == "?" || last == "!" || last == "\u{2026}" {
        return true
    }
    // LuminaGram: the marks of Chinese and Japanese, where a quote or a bracket closes after them.
    let mark = text.last(where: { character in
        switch character.unicodeScalars.first?.properties.generalCategory {
        case .closePunctuation, .finalPunctuation:
            return false
        default:
            return true
        }
    })
    return mark == "。" || mark == "？" || mark == "！" || mark == "｡"
}

/// Splits words (already sanitized) into phrases. `fits(range)` answers whether those words wrap into at most 3 lines.
public func captionsPhrases(words: [CaptionWord], fits: (Range<Int>) -> Bool) -> [CaptionsPhrase] {
    var ranges: [Range<Int>] = []
    var first = 0
    for index in 0 ..< words.count {
        let isLast = index == words.count - 1
        var ends = isLast
        if !isLast {
            let next = words[index + 1]
            if captionsWordEndsSentence(words[index].text) {
                ends = true
            } else if next.start - words[index].end >= phrasePauseThreshold - 1e-9 {
                ends = true
            } else if !fits(first ..< (index + 2)) {
                ends = true
            }
        }
        if ends {
            ranges.append(first ..< (index + 1))
            first = index + 1
        }
    }

    var phrases: [CaptionsPhrase] = []
    for (i, range) in ranges.enumerated() {
        let start = words[range.lowerBound].start
        var end = words[range.upperBound - 1].end + phraseLinger
        if i + 1 < ranges.count {
            end = min(end, words[ranges[i + 1].lowerBound].start)
        }
        phrases.append(CaptionsPhrase(words: range, start: start, end: end))
    }
    return phrases
}

/// Greedy line breaking. Returns word indices per line; a word wider than `width` gets its own line. LuminaGram: `joins`
/// says which words have no space before them (`CaptionWord.joinsPrevious`).
public func captionsWrap(words: [String], joins: [Bool]? = nil, face: CaptionsFace, fontSize: CGFloat, width: CGFloat, measurer: CaptionsTextMeasurer) -> [[Int]] {
    var breaker = CaptionsLineBreaker(face: face, fontSize: fontSize, width: width, measurer: measurer)
    for (index, word) in words.enumerated() {
        breaker.append(word, joinsPrevious: joins?[index] ?? false)
    }
    return breaker.lines
}

/// LuminaGram: `captionsWrap` word by word. A phrase is tried with one word more each time, and its lines but the last
/// stay as they are then: measured from the first word on each time, a few minutes of Chinese took seconds.
struct CaptionsLineBreaker {
    let face: CaptionsFace
    let fontSize: CGFloat
    let width: CGFloat
    let measurer: CaptionsTextMeasurer

    /// Word indices per line.
    private(set) var lines: [[Int]] = []
    private(set) var count = 0
    private var lastLine = ""

    init(face: CaptionsFace, fontSize: CGFloat, width: CGFloat, measurer: CaptionsTextMeasurer) {
        self.face = face
        self.fontSize = fontSize
        self.width = width
        self.measurer = measurer
    }

    mutating func append(_ word: String, joinsPrevious: Bool) {
        let candidate = self.lastLine + (joinsPrevious ? "" : " ") + word
        if !self.lines.isEmpty && self.measurer.width(of: candidate, face: self.face, fontSize: self.fontSize) <= self.width {
            self.lines[self.lines.count - 1].append(self.count)
            self.lastLine = candidate
        } else {
            self.lines.append([self.count])
            self.lastLine = word
        }
        self.count += 1
    }
}
