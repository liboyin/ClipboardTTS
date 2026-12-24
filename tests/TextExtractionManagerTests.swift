import XCTest
import AppKit
@testable import ClipboardTTSApp

final class TextExtractionManagerTests: XCTestCase {

    func testTextExtractionReturnsInjectedPasteboardText() {
        // WHY: The "Speak Copied Text" flow depends on getCopiedText() handing back exactly what
        // the configured pasteboard reader reports. If the manager bypassed that dependency for
        // NSPasteboard.general, this deterministic fake value would not be returned.
        let manager = TextExtractionManager(pasteboard: FakePasteboardReader(text: "Hello clipboard"))
        XCTAssertEqual(manager.getCopiedText(), "Hello clipboard")
    }

    func testTextExtractionReadsThePlainTextBesideRicherVersionsOfIt() {
        // WHY: A copy from a browser or an editor holds the same text in several types. Any other type
        // than plain text would be read aloud with its markup, or not be found at all.
        let rich: [NSPasteboard.PasteboardType: String] = [.html: "<b>Hello</b>", .rtf: "{\\rtf1 Hello}", .URL: "https://a.test"]
        let copied = TextExtractionManager(pasteboard: FakePasteboardReader(contents: rich.merging([.string: "Hello"]) { $1 }))
        XCTAssertEqual(copied.getCopiedText(), "Hello")
        XCTAssertNil(TextExtractionManager(pasteboard: FakePasteboardReader(contents: rich)).getCopiedText())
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
