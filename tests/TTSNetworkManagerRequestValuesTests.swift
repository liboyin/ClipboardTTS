import XCTest
@testable import ClipboardTTSApp

/// What a request does with the endpoint, model, voice and key that a caller hands the manager.
final class TTSNetworkManagerRequestValuesTests: MockURLProtocolTestCase {
    private let geminiModels = "https://generativelanguage.googleapis.com/v1beta/models/"

    // MARK: - Gemini's address

    func testGeminiConnectsToGoogleWhateverBaseURLACallerSupplies() {
        // WHY: The request carries the Gemini key. If the address followed the caller, one mistaken
        // caller would hand that key and the copied text to another host, or send them in cleartext.
        for baseURL in ["https://elsewhere.example/v1beta", "http://generativelanguage.googleapis.com/v1beta", "not a url", ""] {
            let request = sentRequest(baseURL: baseURL, model: "gemini-tts", provider: "Gemini")
            XCTAssertEqual(request?.url?.absoluteString, geminiModels + "gemini-tts:streamGenerateContent?alt=sse")
            XCTAssertEqual(request?.value(forHTTPHeaderField: "x-goog-api-key"), "key")
        }
    }

    func testATypedGeminiModelStaysOnePathSegment() {
        // WHY: The model is free text. A delimiter in it must reach Google as part of a wrong name, which
        // the app can report, and not as another path, another method or a query the app never chose.
        let cases = [
            ("a/b", "a%2Fb"), ("../b", "..%2Fb"), ("a?alt=json", "a%3Falt=json"), ("a#b", "a%23b"),
            ("a:generateContent", "a%3AgenerateContent"), ("a%2Fb", "a%252Fb"), ("a b", "a%20b")
        ]
        for (model, segment) in cases {
            let request = sentRequest(baseURL: "", model: model, provider: "Gemini")
            XCTAssertEqual(request?.url?.absoluteString, geminiModels + segment + ":streamGenerateContent?alt=sse", model)
        }
    }

    // MARK: - Helpers

    /// Starts one request and returns what reached the mock, or nil when none did.
    private func sentRequest(baseURL: String,
                             apiKey: String = "key",
                             model: String,
                             voice: String = "voice",
                             provider: String,
                             file: StaticString = #filePath,
                             line: UInt = #line) -> URLRequest? {
        let manager = TestNetworkFactory.makeManager()
        manager.updateSettings(baseURL: baseURL, apiKey: apiKey, model: model, voice: voice, selectedProvider: provider)
        let sent = LockedValue<URLRequest?>(nil)
        let requestSent = expectation(description: "The request reaches the provider")
        MockURLProtocol.installRequestHandler { request in
            // A streamed body can be read only once, while the request is being answered.
            let body = requestBodyData(from: request)
            sent.withValue {
                $0 = request
                $0?.httpBody = body
            }
            requestSent.fulfill()
            return (mockHTTPResponse(for: request, statusCode: 503), nil)
        }
        manager.streamTTS(text: "Hello") { _ in XCTFail("An error response must not deliver audio.", file: file, line: line) }
        XCTAssertNotEqual(manager.lastError, "TTS configuration is invalid. Check the API endpoint and try again.",
                          file: file, line: line)
        wait(for: [requestSent], timeout: 2.0)
        return sent.value
    }
}
