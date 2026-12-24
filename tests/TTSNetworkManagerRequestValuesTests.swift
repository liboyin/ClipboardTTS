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

    // MARK: - Whitespace around a value

    func testAGeminiRequestDropsTheWhitespaceAroundItsValues() throws {
        // WHY: A pasted key often ends in a line break. URLRequest drops such a header whole, so the
        // request would carry no key and the user would be told that a key they can see is wrong.
        let request = sentRequest(baseURL: "", apiKey: " key\n", model: "\tgemini tts ", voice: " Aoede \r\n", provider: "Gemini")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "x-goog-api-key"), "key")
        XCTAssertEqual(request?.url?.absoluteString, geminiModels + "gemini%20tts:streamGenerateContent?alt=sse")
        let config = try XCTUnwrap(sentBody(request)["generationConfig"] as? [String: Any])
        let voice = (config["speechConfig"] as? [String: Any])?["voiceConfig"] as? [String: Any]
        XCTAssertEqual((voice?["prebuiltVoiceConfig"] as? [String: Any])?["voiceName"] as? String, "Aoede")
    }

    func testACustomRequestDropsOnlyTheWhitespaceAroundItsValues() throws {
        // WHY: A space after a Custom address leads to another path, and one before it is refused as an
        // invalid address, though both look right in Settings. A space inside a name belongs to it.
        let request = sentRequest(baseURL: " https://custom.api/v1/audio/speech \n", apiKey: "\nmy key ",
                                  model: " my model ", voice: "\tmy voice\n", provider: "Custom")
        XCTAssertEqual(request?.url?.absoluteString, "https://custom.api/v1/audio/speech")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer my key")
        let body = try sentBody(request)
        XCTAssertEqual(body["model"] as? String, "my model")
        XCTAssertEqual(body["voice"] as? String, "my voice")
    }

    func testAnOpenAIRequestDropsTheWhitespaceAroundItsValues() throws {
        let connections = ScriptedRealtimeConnections()
        let manager = TestNetworkFactory.makeManager(realtimeConnections: connections)
        manager.updateSettings(baseURL: "", apiKey: " key\n", model: " gpt-realtime-2.1 ", voice: "cedar\n",
                               selectedProvider: "OpenAI")

        manager.streamTTS(text: " Hello \n") { _ in }

        let connection = try XCTUnwrap(connections.all.first)
        addTeardownBlock { connection.cancel(); connection.drain() }
        XCTAssertEqual(connection.request.value(forHTTPHeaderField: "Authorization"), "Bearer key")
        XCTAssertEqual(connection.request.url?.query, "model=gpt-realtime-2.1")
        let session = connection.sentEvents.first?["session"] as? [String: Any]
        let output = (session?["audio"] as? [String: Any])?["output"] as? [String: Any]
        XCTAssertEqual(output?["voice"] as? String, "cedar")
        // The text is the user's own, not a setting, so it is sent exactly as copied.
        let content = (connection.sentEvents.dropFirst().first?["item"] as? [String: Any])?["content"] as? [[String: Any]]
        XCTAssertEqual(content?.first?["text"] as? String, " Hello \n")
    }

    func testTheConfiguredValuesStayAsTyped() {
        // WHY: Settings shows and stores what the user typed. A manager that rewrote it would disagree
        // with the form about the same value.
        let manager = TestNetworkFactory.makeManager()
        manager.updateSettings(baseURL: " url ", apiKey: " key ", model: " model ", voice: " voice ",
                               selectedProvider: "Custom")
        let settings = manager.requestSettingsSnapshot()
        XCTAssertEqual([settings.baseURL, settings.apiKey, settings.model, settings.voice],
                       [" url ", " key ", " model ", " voice "])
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

    private func sentBody(_ request: URLRequest?) throws -> [String: Any] {
        let body = try XCTUnwrap(request?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}
