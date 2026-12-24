import XCTest
@testable import ClipboardTTSApp

/// What the body of a rejected Gemini request names, read from the documented fields alone.
final class GeminiErrorCauseTests: XCTestCase {
    func testTheDocumentedIdentifiersChooseTheCause() {
        // WHY: All three causes arrive as HTTP 400, and each has its own remedy. An invalid key also
        // carries the status of an invalid request, so its reason has to win.
        XCTAssertEqual(cause(status: "INVALID_ARGUMENT", reason: "API_KEY_INVALID"), .invalidKey)
        XCTAssertEqual(cause(status: "INVALID_ARGUMENT", reason: "SOMETHING_ELSE"), .invalidRequest)
        XCTAssertEqual(cause(status: "INVALID_ARGUMENT"), .invalidRequest)
        XCTAssertEqual(cause(status: "FAILED_PRECONDITION"), .billingRequired)
    }

    func testABodyThatNamesNoKnownCauseNamesNone() {
        // WHY: A guess would send the user to change a setting that is not at fault. The message is
        // free text, so even one that mentions the key must not choose the cause.
        XCTAssertNil(cause(status: "OUT_OF_RANGE", message: "API_KEY_INVALID INVALID_ARGUMENT"))
        for body in ["", "not json", "[]", "{}", #"{"error":"INVALID_ARGUMENT"}"#, #"{"error":{"status":7}}"#] {
            XCTAssertNil(GeminiErrorCause(errorBody: Data(body.utf8)), body)
        }
    }

    private func cause(status: String, reason: String? = nil, message: String = "text") -> GeminiErrorCause? {
        var details: [[String: Any]] = [["@type": "type.googleapis.com/google.rpc.LocalizedMessage", "locale": "en-US"]]
        if let reason {
            details.append(["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": reason])
        }
        let error: [String: Any] = ["code": 400, "message": message, "status": status, "details": details]
        // swiftlint:disable:next force_try
        return GeminiErrorCause(errorBody: try! JSONSerialization.data(withJSONObject: ["error": error]))
    }
}
