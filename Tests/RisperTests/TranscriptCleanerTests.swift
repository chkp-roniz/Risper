import XCTest
@testable import RisperTranscription

final class TranscriptCleanerTests: XCTestCase {
    func testContainsHebrewDetectsHebrewText() {
        XCTAssertTrue(TranscriptCleaner.containsHebrew("שלום, זה מבחן קצר בעברית."))
    }

    func testContainsHebrewIgnoresEnglishText() {
        XCTAssertFalse(TranscriptCleaner.containsHebrew("Hello, this is a short English test."))
    }

    func testContainsHebrewIgnoresEmptyString() {
        XCTAssertFalse(TranscriptCleaner.containsHebrew(""))
    }

    func testContainsHebrewIgnoresNumbersAndPunctuation() {
        XCTAssertFalse(TranscriptCleaner.containsHebrew("12:34 - test, test! (ok)"))
    }

    func testContainsHebrewDetectsMixedLanguageText() {
        // A single stray Hebrew word inside otherwise-English output should
        // still trip the guardrail; partial drift is still wrong-language
        // output for a forced English request.
        XCTAssertTrue(TranscriptCleaner.containsHebrew("Please call שלום back later."))
    }

    func testCleanStillTrimsTimestampsAndWhitespace() {
        XCTAssertEqual(TranscriptCleaner.clean("  [00:00.000 --> 00:02.000]  hello   world  "), "hello world")
    }
}
