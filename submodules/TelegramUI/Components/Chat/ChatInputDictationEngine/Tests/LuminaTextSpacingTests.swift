import XCTest
import ChatInputDictationEngine

final class LuminaTextSpacingTests: XCTestCase {
    func testNoSpaceNextToChineseOrJapanese() {
        for (previous, text) in [("我们", "走吧"), ("你好，", "我们走吧"), ("他说：「好」", "然后"), ("我在用", "Telegram"), ("Telegram", "很好用"), ("2026", "年"), ("食べ", "ます"), ("カメラ", "を"), ("你好😀", "走"), ("你好", "")] {
            XCTAssertTrue(LuminaTextSpacing.joins(text, after: previous), "\(previous)|\(text)")
        }
    }

    func testSpaceBetweenOthers() {
        for (previous, text) in [("Hello", "world"), ("Hello.", "How"), ("Привет", "мир"), ("안녕", "하세요"), ("مرحبا", "كيف"), ("你好 123", "apples"), ("Hi", ""), ("", ""), ("", "Hi"), ("…", "—")] {
            XCTAssertFalse(LuminaTextSpacing.joins(text, after: previous), "\(previous)|\(text)")
        }
    }

    func testChineseAndJapaneseCharactersAreWords() {
        XCTAssertEqual(LuminaTextSpacing.words(in: "你好，我们走吧。"), ["你", "好，", "我", "们", "走", "吧。"])
        XCTAssertEqual(LuminaTextSpacing.words(in: "我在用Telegram，很 good 2026年"), ["我", "在", "用", "Telegram，", "很", "good", "2026", "年"])
        XCTAssertEqual(LuminaTextSpacing.words(in: "食べます"), ["食", "べ", "ま", "す"])
        XCTAssertEqual(LuminaTextSpacing.words(in: "好 “Hello”"), ["好", "“Hello”"])
    }

    /// Anything else is counted by its spaces, as before.
    func testOtherWordsAreTheRunsBetweenSpaces() {
        for text in ["", "  ", "Hello", "  one two\nthree  ", "“Hello,” he said — twice.", "안녕하세요 여러분", "Привет, мир!", "state-of-the-art 3.5 @user #tag", "— … —", "नमस्ते दुनिया", "สวัสดีครับ", "e\u{301}te\u{301} 👍🏽 ok"] {
            XCTAssertEqual(LuminaTextSpacing.words(in: text), text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init), text)
        }
    }
}
