import Foundation
import CoreGraphics
import CoreText
import XCTest
@testable import StoryCaptionsModel

/// LuminaGram: captions in the scripts that are written without spaces.
final class CaptionsUnspacedTextTests: XCTestCase {
    /// As tinyasr writes Chinese: a unit for each character, with its own times.
    private let chinese = CaptionsUnspacedTextTests.units([
        ("我", 0.0, 0.16), ("刚", 0.16, 0.2), ("刚", 0.48, 0.64), ("到", 0.64, 0.8), ("家", 0.8, 0.84), ("了，", 1.12, 1.32),
        ("你", 1.6, 1.76), ("吃", 1.76, 1.92), ("饭", 1.92, 2.08), ("了", 2.08, 2.12), ("吗？", 2.4, 2.72),
        ("要", 2.72, 2.76), ("不", 3.04, 3.08), ("要", 3.08, 3.12), ("我", 3.36, 3.4), ("顺", 3.68, 3.84), ("便", 3.84, 3.88),
        ("帮", 4.16, 4.32), ("你", 4.32, 4.48), ("带", 4.48, 4.52), ("点", 4.8, 4.96), ("东", 4.96, 5.0), ("西", 5.0, 5.04),
        ("回", 5.44, 5.6), ("去？", 5.6, 5.68)
    ])

    private static func units(_ items: [(String, Double, Double)]) -> [CaptionWord] {
        return items.enumerated().map { CaptionWord(text: $0.element.0, start: $0.element.1, end: $0.element.2, joinsPrevious: $0.offset > 0) }
    }

    private func pieces(_ text: String) -> [String] {
        let result = captionsWords([CaptionWord(text: text, start: 0.0, end: 1.0)])
        XCTAssertEqual(captionsText(result[...]), text)
        XCTAssertEqual(result.map { $0.joinsPrevious }, result.indices.map { $0 > 0 })
        return result.map { $0.text }
    }

    private func style(_ animation: CaptionsAnimation) -> CaptionsStyle {
        return CaptionsStyle(animation: animation, alignment: .center, background: .filled, fontName: nil, fontSize: 60.0, color: CaptionsColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
    }

    // MARK: - Words

    func testACharacterIsAWordWithItsOwnTimes() {
        XCTAssertEqual(captionsWords(self.chinese), self.chinese)
    }

    func testAnUtteranceIsCut() {
        // As it writes Cantonese, Japanese and Thai: one unit, with one time.
        let words = captionsWords([CaptionWord(text: "我而家仲喺公司，今晚要加班。", start: 1.0, end: 8.0)])
        XCTAssertEqual(words.map { $0.text }, ["我", "而", "家", "仲", "喺", "公", "司，", "今", "晚", "要", "加", "班。"])
        // 14 characters in 7 s.
        for (word, start) in zip(words, [1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0, 5.5, 6.0, 6.5, 7.0]) {
            XCTAssertEqual(word.start, start, accuracy: 1e-9, word.text)
        }
        for (word, next) in zip(words, words.dropFirst()) {
            XCTAssertEqual(word.end, next.start, accuracy: 1e-9, word.text)
        }
        XCTAssertEqual(words.last?.end, 8.0)
    }

    func testPunctuationStaysWhereItBelongs() {
        XCTAssertEqual(self.pieces("他说「你好，世界」，然后（大概）走了……真的？"), ["他", "说", "「你", "好，", "世", "界」，", "然", "后", "（大", "概）", "走", "了……", "真", "的？"])
        XCTAssertEqual(self.pieces("他说“好。”"), ["他", "说", "“好。”"])
        // A long vowel, a small kana and a repeated character don't begin a line.
        XCTAssertEqual(self.pieces("コーヒーとちょっと時々"), ["コー", "ヒー", "と", "ちょっ", "と", "時々"])
    }

    func testOtherLettersAndNumbersStayWhole() {
        XCTAssertEqual(self.pieces("我用iPhone拍了3.5%，don't"), ["我", "用", "iPhone", "拍", "了", "3.5%，", "don't"])
        XCTAssertEqual(self.pieces("iPhone、iPad、Mac都有"), ["iPhone、", "iPad、", "Mac", "都", "有"])
        for text in ["по-русски", "don't", "word(s)", "«да»", "3.5%", "t.me/durov", "안녕하세요", "مرحبا", "…", "—"] {
            XCTAssertEqual(self.pieces(text), [text])
        }
    }

    /// A price, a name and a number keep the sign that is written before them.
    func testASignStaysWithWhatItIsWrittenBefore() {
        XCTAssertEqual(self.pieces("昨天只花了$20就買到"), ["昨", "天", "只", "花", "了", "$20", "就", "買", "到"])
        XCTAssertEqual(self.pieces("請找@小明領取"), ["請", "找", "@小", "明", "領", "取"])
        XCTAssertEqual(self.pieces("誤差±5度，考了+5分"), ["誤", "差", "±5", "度，", "考", "了", "+5", "分"])
        XCTAssertEqual(self.pieces("€5、￥100，還有（＄20）和+3.5%"), ["€5、", "￥100，", "還", "有", "（＄20）", "和", "+3.5%"])
        XCTAssertEqual(self.pieces("@durov說#旅行……#1"), ["@durov", "說", "#旅", "行……", "#1"])
        // A hyphen may be that of a negative number, or be between two.
        XCTAssertEqual(self.pieces("溫度是-5度，9點-10點"), ["溫", "度", "是-5", "度，", "9", "點-10", "點"])
        XCTAssertEqual(self.pieces("很冷。-5度（-3度）"), ["很", "冷。", "-5", "度", "（-3", "度）"])
        // Where there is something before it that it belongs to, that stays whole.
        XCTAssertEqual(self.pieces("花了NT$200、HK＄20和20€買"), ["花", "了", "NT$200、", "HK＄20", "和", "20€", "買"])
        XCTAssertEqual(self.pieces("玩3-5天，用C++寫信到a@b.c"), ["玩", "3-5", "天，", "用", "C++", "寫", "信", "到", "a@b.c"])
        // And where it can't belong to what comes after it, it isn't parted from what is before it.
        XCTAssertEqual(self.pieces("五十€買，三-五天，加@、#"), ["五", "十€", "買，", "三-", "五", "天，", "加@、#"])
    }

    func testTheDictionaryKnowsTheWords() {
        XCTAssertEqual(self.pieces("ฉันไปเดินเล่นกับเพื่อน").prefix(2), ["ฉัน", "ไป"])
        for text in ["วันนี้อากาศดีมากฉันไปเดินเล่นที่สวนสาธารณะกับเพื่อน", "ខ្ញុំចង់ទៅផ្សារនៅថ្ងៃស្អែកជាមួយមិត្តភក្តិ", "ມື້ນີ້ອາກາດດີຫຼາຍຂ້ອຍໄປຍ່າງຫຼິ້ນ", "ဒီနေ့ရာသီဥတုကောင်းတယ်ကျွန်တော်"] {
            XCTAssertGreaterThan(self.pieces(text).count, 4, text)
        }
    }

    func testAPauseCutsTheText() {
        let words = captionsWords(Self.units([("你", 0.0, 0.2), ("nihao", 0.2, 0.5), ("ma", 1.3, 1.5), ("好", 1.5, 1.6)]))
        XCTAssertEqual(words, Self.units([("你", 0.0, 0.2), ("nihao", 0.2, 0.5), ("ma", 1.3, 1.5), ("好", 1.5, 1.6)]))
        let latin = captionsWords(Self.units([("nihao", 0.2, 0.5), ("ma", 1.1, 1.5), ("ba", 2.3, 2.6)]))
        XCTAssertEqual(latin, Self.units([("nihaoma", 0.2, 1.5), ("ba", 2.3, 2.6)]))
    }

    func testWordsWithSpacesAreAsTheyWere() {
        let words = captionsWords([
            CaptionWord(text: "Hello,", start: 0.0, end: 0.4), CaptionWord(text: " ", start: 0.4, end: 0.5),
            CaptionWord(text: "wor", start: 0.5, end: 0.7), CaptionWord(text: "ld", start: 0.7, end: 0.9, joinsPrevious: true),
            CaptionWord(text: "по-русски", start: 1.0, end: 1.4)
        ])
        XCTAssertEqual(words, [CaptionWord(text: "Hello,", start: 0.0, end: 0.4), CaptionWord(text: "world", start: 0.5, end: 0.9), CaptionWord(text: "по-русски", start: 1.0, end: 1.4)])
        XCTAssertEqual(captionsText(words[...]), "Hello, world по-русски")
        XCTAssertEqual(captionsText(words[1...]), "world по-русски")
    }

    // MARK: - Phrases and lines

    func testAChineseMarkEndsThePhrase() {
        for text in ["好。", "好？", "好！", "好｡", "好。」", "好？』", "好！”", "（好。）"] {
            let phrases = captionsPhrases(words: words([(text, 0.0, 0.5), ("我", 0.5, 1.0)]), fits: { _ in true })
            XCTAssertEqual(phrases.map { $0.words }, [0 ..< 1, 1 ..< 2], text)
        }
        for text in ["好", "好，", "好、", "「好」", "好：", "。好"] {
            let phrases = captionsPhrases(words: words([(text, 0.0, 0.5), ("我", 0.5, 1.0)]), fits: { _ in true })
            XCTAssertEqual(phrases.map { $0.words }, [0 ..< 2], text)
        }
    }

    /// An utterance used to be one word: 3.5 pt instead of 22 on a phone, for as long as it was spoken.
    func testAnUtteranceIsReadable() {
        let text = "大家好，我说一下这周的安排。周一上午，我们先开个短会，把上个月的问题整理一下。周二和周三主要是跟客户沟通，特别是上海那边的订单，他们已经催了好几次了。周四，我要去一趟深圳，所以有什么事情？"
        let caption = captionsWords([CaptionWord(text: text, start: 0.0, end: 20.0)])
        for animation in CaptionsAnimation.allCases where animation != .words {
            let layout = CaptionsLayout(words: caption, style: self.style(animation), width: 864.0, measurer: CoreTextCaptionsMeasurer())
            XCTAssertGreaterThan(layout.phrases.count, 3)
            var shown = ""
            for phrase in layout.phrases {
                shown += captionsText(layout.words[phrase.words])
                let state = layout.state(at: phrase.end - 0.001, trimRange: nil)
                XCTAssertFalse(state.isEmpty)
                for run in state.runs {
                    XCTAssertEqual(run.fontSize, 60.0, run.text)
                    XCTAssertLessThanOrEqual(run.frame.maxX, 864.01, run.text)
                    XCTAssertFalse("，。？".contains(run.text.first!), run.text)
                }
                if animation == .phrases {
                    XCTAssertEqual(state.runs.map { $0.text }.joined(), captionsText(layout.words[phrase.words]))
                    XCTAssertLessThanOrEqual(state.runs.count, 3)
                    XCTAssertEqual(state.runs.count, Set(state.runs.map { $0.frame.minY }).count, "a line is drawn at once")
                    for run in state.runs {
                        XCTAssertEqual(run.frame.height, CoreTextCaptionsMeasurer().lineHeight(face: run.face, fontSize: run.fontSize), accuracy: 0.01, "and no more than a line")
                    }
                }
            }
            XCTAssertEqual(shown, text)
        }
    }

    func testNoSpacesBetweenTheWords() {
        // 20 characters of 10 fill a line of 200; with spaces it would be 10.
        let characters = captionsWords([CaptionWord(text: String(repeating: "好", count: 25), start: 0.0, end: 5.0)])
        XCTAssertEqual(captionsWrap(words: characters.map { $0.text }, joins: characters.map { $0.joinsPrevious }, face: .system(bold: true), fontSize: 20.0, width: 200.0, measurer: FakeMeasurer()), [Array(0 ..< 20), Array(20 ..< 25)])
        XCTAssertEqual(captionsWrap(words: characters.map { $0.text }, face: .system(bold: true), fontSize: 20.0, width: 200.0, measurer: FakeMeasurer()).map { $0.count }, [10, 10, 5])

        // And those that are there stay.
        let mixed = [CaptionWord(text: "你", start: 0.0, end: 1.0), CaptionWord(text: "好", start: 1.0, end: 2.0, joinsPrevious: true), CaptionWord(text: "吗", start: 2.0, end: 3.0)]
        var style = self.style(.phrases)
        style.fontSize = 20.0
        style.alignment = .left
        let state = CaptionsLayout(words: mixed, style: style, width: 200.0, measurer: FakeMeasurer()).state(at: 2.5, trimRange: nil)
        XCTAssertEqual(state.runs.map { $0.text }, ["你好", "吗"])
        XCTAssertEqual(state.runs.map { $0.frame.minX }, [0.0, 30.0])
        XCTAssertEqual(state.runs.map { $0.frame.width }, [20.0, 10.0])
    }

    /// A word is drawn on its own, but where it is in the line as a whole: in the system font, a comma takes more room before
    /// another character than at the end of a text, and a Latin word is set off a little.
    func testWordsAreWhereTheyAreInTheLine() {
        func glyphs(_ text: String) -> [Int: CGFloat] {
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, [kCTFontAttributeName: captionsCTFont(face: .system(bold: true), fontSize: 60.0)] as CFDictionary))
            var result: [Int: CGFloat] = [:]
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var positions = Array(repeating: CGPoint(), count: count)
                var indices = Array(repeating: 0, count: count)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                for (index, position) in zip(indices, positions) {
                    result[index] = position.x
                }
            }
            return result
        }
        let text = "好，用iPhone拍「你好」，真的"
        let words = captionsWords([CaptionWord(text: text, start: 0.0, end: 7.0)])
        var style = self.style(.highlight)
        style.alignment = .left
        let layout = CaptionsLayout(words: words, style: style, width: 2000.0, measurer: CoreTextCaptionsMeasurer())
        let expected = glyphs(text)
        XCTAssertEqual(expected.count, text.count)
        var offset = 0
        for word in words {
            // The others are outside the trim.
            let runs = layout.state(at: word.start, trimRange: word.start + 1e-6 ..< word.end - 1e-6).runs
            XCTAssertEqual(runs.map { $0.text }, [word.text])
            for (index, x) in glyphs(word.text) {
                // The room before a bracket depends on what comes after it too: to a tenth of a character.
                XCTAssertEqual(runs[0].frame.minX + x, expected[offset + index] ?? .nan, accuracy: word.text.hasPrefix("「") ? 6.0 : 0.01, "\(word.text) \(index)")
            }
            offset += word.text.utf16.count
        }
    }

    /// In a line of Hebrew or Arabic, which runs from right to left, Chinese still reads from left to right.
    func testChineseInARightToLeftLine() {
        // A second for each word, 10 for each character, from the left edge.
        func layout(_ text: String, _ animation: CaptionsAnimation, measurer: CaptionsTextMeasurer = FakeMeasurer()) -> CaptionsLayout {
            let words = captionsWords(text.split(separator: " ").enumerated().map { CaptionWord(text: String($0.element), start: Double($0.offset), end: Double($0.offset + 1)) })
            var style = self.style(animation)
            style.fontSize = 20.0
            style.alignment = .left
            return CaptionsLayout(words: words, style: style, width: 400.0, measurer: measurer)
        }
        let lines: [(text: String, runs: [String], minX: [CGFloat])] = [
            ("שלום 你好", ["שלום", "你好"], [30.0, 0.0]),
            ("שלום 你好，世界 עולם", ["שלום", "你好，世界", "עולם"], [110.0, 50.0, 0.0]),
            ("שלום你好עולם", ["שלום", "你好", "עולם"], [60.0, 40.0, 0.0]),
            ("مرحبا iPhone很好", ["مرحبا", "iPhone很好"], [90.0, 0.0]),
            // Words with a space between them go from right to left, whatever they are.
            ("שלום 你好 世界", ["שלום", "你好", "世界"], [60.0, 30.0, 0.0])
        ]
        for line in lines {
            for animation in [CaptionsAnimation.phrases, .highlight] {
                let runs = layout(line.text, animation).state(at: 0.5, trimRange: nil).runs
                XCTAssertEqual(runs.map { $0.text }, line.runs, line.text)
                XCTAssertEqual(runs.map { $0.frame.minX }, line.minX, line.text)
                XCTAssertEqual(runs.map { $0.frame.width }, line.runs.map { CGFloat($0.count) * 10.0 }, line.text)
            }
        }

        // One by one: 2.5 times as large, and the second is on the right of the first.
        let appearing = layout("שלום 你好", .words).state(at: 1.55, trimRange: nil).runs
        XCTAssertEqual(appearing.map { $0.text }, ["שלום", "你", "好"])
        XCTAssertEqual(appearing.map { $0.frame.minX }, [75.0, 0.0, 25.0])

        // The plate goes from character to character, and leaves the comma out.
        let plates = layout("שלום 你好，世界", .wordHighlight)
        for (time, x) in [(0.5, 80.0), (1.19, 5.0), (1.5, 15.0), (1.79, 35.0), (1.99, 45.0)] as [(Double, CGFloat)] {
            XCTAssertEqual(plates.state(at: time, trimRange: nil).highlight?.rect.midX ?? .nan, x, accuracy: 1e-9, "\(time)")
        }

        // The cursor is where the next character comes: on the left of a Hebrew one, on the right of a Chinese one.
        let typed = layout("שלום iPhone很好", .typewriter)
        for (time, runs, cursor) in [(0.5, ["של"], 99.0), (1.4, ["שלום", "iPh"], 30.0), (1.9, ["שלום", "iPhone很"], 70.0), (2.1, ["שלום", "iPhone很好"], 80.0)] as [(Double, [String], CGFloat)] {
            let state = typed.state(at: time, trimRange: nil)
            XCTAssertEqual(state.runs.map { $0.text }, runs)
            XCTAssertEqual(state.runs.last?.frame.minX, runs.count == 1 ? 110.0 : 0.0, "\(time)")
            XCTAssertEqual(state.cursor?.minX ?? .nan, cursor, accuracy: 1e-9, "\(time)")
        }

        // With a real font they are as far apart as in a line of their own, though a comma is narrower at a line's end.
        let measurer = CoreTextCaptionsMeasurer()
        let real = ["", "שלום "].map { layout($0 + "好，拍「你好」，真的", .highlight, measurer: measurer) }
        let positions = real.map { line in
            return line.words.filter { $0.text != "שלום" }.map { word in
                // The others are outside the trim.
                return line.state(at: word.start, trimRange: word.start + 1e-6 ..< word.end - 1e-6).runs[0].frame.minX
            }
        }
        XCTAssertEqual(positions.map { $0.count }, [6, 6])
        for (alone, x) in zip(positions[0], positions[1]) {
            XCTAssertEqual(x - positions[1][0], alone - positions[0][0], accuracy: 0.01)
        }
        // And a space apart from the Hebrew word.
        let runs = real[1].state(at: 0.5, trimRange: nil).runs
        let widths = ["שלום ", "שלום"].map { measurer.width(of: $0, face: .system(bold: true), fontSize: 20.0) }
        XCTAssertEqual(runs[0].frame.minX - runs[1].frame.maxX, widths[0] - widths[1], accuracy: 0.01)
    }

    func testThePlateIsOnTheSpokenCharacter() {
        let layout = CaptionsLayout(words: captionsWords(self.chinese), style: self.style(.wordHighlight), width: 864.0, measurer: FakeMeasurer())
        // "我刚刚到家了，你吃饭了吗？": 30 a character; "家" is the fifth, and the mark of "了，" isn't covered.
        let left = (864.0 - 13.0 * 30.0) / 2.0
        XCTAssertEqual(layout.state(at: 1.118, trimRange: nil).highlight?.rect, CGRect(x: left + 4.0 * 30.0, y: 0.0, width: 30.0, height: 72.0))
        XCTAssertEqual(layout.state(at: 1.599, trimRange: nil).highlight?.rect, CGRect(x: left + 5.0 * 30.0, y: 0.0, width: 30.0, height: 72.0))
    }

    func testCharactersAppearOneByOne() {
        let layout = CaptionsLayout(words: captionsWords(self.chinese), style: self.style(.words), width: 864.0, measurer: FakeMeasurer())
        XCTAssertEqual(layout.state(at: 0.5, trimRange: nil).runs.map { $0.text }, ["我刚", "刚"])
        XCTAssertEqual(layout.state(at: 2.7, trimRange: nil).runs.map { $0.text }, ["我刚刚到家了，你吃饭了吗？"])
        XCTAssertEqual(layout.state(at: 0.5, trimRange: 0.3 ..< 9.0).runs.map { $0.text }, ["刚"])
    }

    /// The lines of a phrase that grows are those of the whole.
    func testLinesWordByWord() {
        var random = SystemRandomNumberGenerator()
        for _ in 0 ..< 200 {
            let words = (0 ..< 30).map { _ in String(repeating: "x", count: Int.random(in: 1 ... 12, using: &random)) }
            let joins = words.map { _ in Bool.random(using: &random) }
            var breaker = CaptionsLineBreaker(face: .heavy, fontSize: 20.0, width: 200.0, measurer: FakeMeasurer())
            for index in words.indices {
                breaker.append(words[index], joinsPrevious: joins[index])
                // As it was done before.
                var lines: [[Int]] = [[0]]
                var text = words[0]
                for other in 1 ..< index + 1 {
                    let candidate = text + (joins[other] ? "" : " ") + words[other]
                    if CGFloat(candidate.count) * 10.0 <= 200.0 {
                        lines[lines.count - 1].append(other)
                        text = candidate
                    } else {
                        lines.append([other])
                        text = words[other]
                    }
                }
                XCTAssertEqual(breaker.lines, lines)
            }
        }
    }

    /// Ten minutes of nothing but characters, as a layout is made on the main thread.
    func testALongTextIsQuick() {
        let caption = captionsWords([CaptionWord(text: String(repeating: "大家好我说一下这周的安排", count: 250), start: 0.0, end: 600.0)])
        XCTAssertEqual(caption.count, 3000)
        final class CountingMeasurer: CaptionsTextMeasurer {
            var count = 0
            func width(of text: String, face: CaptionsFace, fontSize: CGFloat) -> CGFloat {
                self.count += 1
                return FakeMeasurer().width(of: text, face: face, fontSize: fontSize)
            }
            func lineHeight(face: CaptionsFace, fontSize: CGFloat) -> CGFloat {
                return FakeMeasurer().lineHeight(face: face, fontSize: fontSize)
            }
        }
        let measurer = CountingMeasurer()
        let _ = CaptionsLayout(words: caption, style: self.style(.phrases), width: 864.0, measurer: measurer)
        XCTAssertLessThan(measurer.count, 3000 * 5)
    }

    // MARK: - Editing

    func testUnchangedTextIsTheSameWords() {
        for caption in [captionsWords(self.chinese), captionsWords([CaptionWord(text: "วันนี้อากาศดีมากฉันไปเดินเล่นที่สวนสาธารณะกับเพื่อน", start: 0.0, end: 9.0)])] {
            for range in [0 ..< caption.count, 3 ..< 8, caption.count - 2 ..< caption.count] {
                XCTAssertEqual(captionsReplacingWords(caption, in: range, with: captionsText(caption[range])), caption)
            }
        }
    }

    func testACharacterIsCorrected() {
        let caption = captionsWords(self.chinese)
        var expected = caption
        expected[4].text = "站"
        XCTAssertEqual(captionsReplacingWords(caption, in: 0 ..< 11, with: "我刚刚到站了，你吃饭了吗？"), expected)
    }

    func testCharactersAreAddedAndRemoved() {
        let caption = captionsWords(self.chinese)
        let longer = captionsReplacingWords(caption, in: 0 ..< 11, with: "我刚刚到家门口了，你吃饭了吗？")
        XCTAssertEqual(captionsText(longer[0 ..< 13]), "我刚刚到家门口了，你吃饭了吗？")
        XCTAssertEqual(Array(longer[0 ..< 4]), Array(caption[0 ..< 4]))
        // They share the time of the one before them.
        XCTAssertEqual(longer[4].start, caption[4].start)
        XCTAssertEqual(longer[6].end, caption[4].end)
        XCTAssertEqual(Array(longer[7...]), Array(caption[5...]))

        let shorter = captionsReplacingWords(caption, in: 0 ..< 11, with: "我到家了，你吃饭了吗？")
        XCTAssertEqual(shorter, [caption[0]] + Array(caption[3...]))
    }

    func testTheSpacesAreThoseThatWereTyped() {
        let caption = captionsWords(self.chinese)
        let spaced = captionsReplacingWords(caption, in: 0 ..< 11, with: "我刚刚到家了 你吃饭了吗？")
        XCTAssertEqual(captionsText(spaced[0 ..< 11]), "我刚刚到家了 你吃饭了吗？")
        XCTAssertEqual(captionsReplacingWords(spaced, in: 0 ..< 11, with: "我刚刚到家了 你吃饭了吗？"), spaced)
        XCTAssertEqual(captionsText(captionsReplacingWords(spaced, in: 0 ..< 11, with: "我刚刚到家了，你吃饭了吗？")[0 ..< 11]), "我刚刚到家了，你吃饭了吗？")
        let latin = captionsReplacingWords(caption, in: 0 ..< 11, with: "我用 iPhone 拍了video")
        XCTAssertEqual(captionsText(latin[0 ..< 6]), "我用 iPhone 拍了video")
    }

    func testWhatIsBeforeThePhraseIsStillBeforeIt() {
        let caption = captionsWords(self.chinese)
        for text in ["不要我", "要", "ok"] {
            let edited = captionsReplacingWords(caption, in: 11 ..< 25, with: text)
            XCTAssertTrue(edited[11].joinsPrevious, text)
        }
        XCTAssertFalse(captionsReplacingWords(caption, in: 0 ..< 11, with: "你好")[0].joinsPrevious)
        XCTAssertFalse(captionsReplacingWords(caption, in: 11 ..< 25, with: " 要")[11].joinsPrevious)
        XCTAssertEqual(captionsReplacingWords(caption, in: 11 ..< 25, with: " \n"), Array(caption[0 ..< 11]))
    }

    func testChineseIsTypedOverOtherWords() {
        let source = words([("zero", 0.0, 0.4), ("one", 0.5, 0.9), ("two", 1.0, 1.4)])
        let result = captionsReplacingWords(source, in: 1 ..< 2, with: "你好")
        XCTAssertEqual(result.map { $0.text }, ["zero", "你", "好", "two"])
        XCTAssertEqual(captionsText(result[...]), "zero 你好 two")
        XCTAssertEqual(result.map { $0.start }, [0.0, 0.5, 0.7, 1.0])
    }

    // MARK: - Storage

    func testStoredWords() throws {
        // As before, for all that is written with spaces.
        let plain = CaptionWord(text: "hi", start: 1.0, end: 1.5)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(data: try encoder.encode(plain), encoding: .utf8), "{\"end\":1.5,\"start\":1,\"text\":\"hi\"}")
        XCTAssertEqual(try JSONDecoder().decode(CaptionWord.self, from: Data("{\"text\":\"hi\",\"start\":1,\"end\":1.5}".utf8)), plain)

        let caption = captionsWords(self.chinese)
        XCTAssertEqual(try JSONDecoder().decode([CaptionWord].self, from: try encoder.encode(caption)), caption)
        var word = caption[1]
        XCTAssertTrue(word.joinsPrevious)
        word.joinsPrevious = false
        XCTAssertEqual(word, CaptionWord(text: caption[1].text, start: caption[1].start, end: caption[1].end))
    }
}
