import XCTest
@testable import ClipboardTTSApp

final class TextExtractionManagerTests: XCTestCase {

    func testTextExtractionReturnsInjectedPasteboardText() {
        // WHY: The "Speak Copied Text" flow depends on getCopiedText() handing back exactly what
        // the configured pasteboard reader reports. If the manager bypassed that dependency for
        // NSPasteboard.general, this deterministic fake value would not be returned.
        let manager = TextExtractionManager(pasteboard: FakePasteboardReader(text: "Hello clipboard"))
        XCTAssertEqual(manager.getCopiedText(), "Hello clipboard")
    }

    func testTextExtractionEmptyPasteboard() {
        // WHY: Ensure getCopiedText returns nil when pasteboard is empty.
        let manager = TextExtractionManager(pasteboard: FakePasteboardReader())
        let text = manager.getCopiedText()
        XCTAssertNil(text)
    }

    func testTextExtractionTreatsOnlyEmptyOrBlankTextAsNoText() {
        // WHY: A pasteboard can hold an empty string, or only spaces and line breaks, and a request for
        // either is spent on silence. Real text must come back exactly as copied: one character is
        // enough, and the whitespace around it stays, because the speech follows its line breaks.
        for blank in ["", " ", "\n", " \t\r\n\u{00A0}\u{3000}"] {
            XCTAssertNil(TextExtractionManager(pasteboard: FakePasteboardReader(text: blank)).getCopiedText())
        }
        for text in ["a", ".", " \n a \n"] {
            XCTAssertEqual(TextExtractionManager(pasteboard: FakePasteboardReader(text: text)).getCopiedText(), text)
        }
    }
}
