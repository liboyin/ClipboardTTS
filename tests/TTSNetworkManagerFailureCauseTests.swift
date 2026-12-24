import XCTest
@testable import ClipboardTTSApp

/// The failures whose remedy the user has: the key, the model and voice, or the limits of the account.
final class TTSNetworkManagerFailureCauseTests: MockURLProtocolTestCase {
    private let gemini = (provider: "Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta")
    private let custom = (provider: "Custom", baseURL: "https://mock.api/v1/audio/speech")
    private let generic400 = "Speech request failed (HTTP 400)."
    private let secret = "secret-key-fragment"

    func testAGemini400NamesWhatItsBodySaysTheUserCanChange() {
        // WHY: Google answers a bad key, a bad request and an account without billing with one status.
        // The provider's own text can hold part of the key, so no message may repeat it.
        let cases = [
            (errorBody("INVALID_ARGUMENT", reason: "API_KEY_INVALID"),
             "Authentication failed (HTTP 400). Check your API key and try again."),
            (errorBody("INVALID_ARGUMENT"),
             "The TTS service rejected the request (HTTP 400). Check the model and voice in Settings, or try a shorter text."),
            (errorBody("FAILED_PRECONDITION"),
             "Gemini refused this account (HTTP 400). Its free tier may not be available in your country. "
                + "Check billing in Google AI Studio and try again."),
            (Data("<html>\(secret)</html>".utf8), generic400)
        ]
        for (body, expected) in cases {
            assertFailure(gemini, statusCode: 400, body: body, expected: expected)
        }
    }

    func testOnlyAGemini400IsExplainedByItsBody() {
        // WHY: A Custom server documents no error shape, so its body proves nothing about its key. A
        // status that already says enough must not be overruled by the body either.
        let invalidKey = errorBody("INVALID_ARGUMENT", reason: "API_KEY_INVALID")
        assertFailure(custom, statusCode: 400, body: invalidKey, expected: generic400)
        assertFailure(gemini, statusCode: 503, body: invalidKey, expected: "Speech request failed (HTTP 503).")
    }

    func testAnExhaustedLimitOrCreditPointsAtTheAccount() {
        // WHY: Nothing in Settings fixes a limit or an empty balance, and waiting fixes only the first.
        for endpoint in [gemini, custom] {
            assertFailure(endpoint, statusCode: 429, body: Data(),
                          expected: "The TTS service refused the request because a usage limit was reached (HTTP 429). "
                            + "Wait and try again, or check your account's limits.")
            assertFailure(endpoint, statusCode: 402, body: Data(),
                          expected: "The account behind this API key has no credit left (HTTP 402). Add credit and try again.")
        }
    }

    func testOnlyAGemini404NamesTheModel() {
        // WHY: The model is the only part of Gemini's address that the user types. Behind a Custom 404 can
        // be the address as well, so naming the model there could send the user to the wrong setting.
        assertFailure(gemini, statusCode: 404, body: Data(),
                      expected: "Gemini couldn't find the model (HTTP 404). Check the model in Settings and try again.")
        assertFailure(custom, statusCode: 404, body: Data(), expected: "Speech request failed (HTTP 404).")
    }

    func testAnErrorBodyIsReadAcrossChunksUpToItsMaximum() {
        // WHY: URLSession may split a body anywhere, and a provider decides how long it is. The request
        // must not hold more than its maximum, so an error that does not end within it names no cause.
        // One that does was read whole, so the padding cut after it must not cost the user its message.
        let maximum = GeminiErrorCause.maximumBodyByteCount
        let empty = errorBody("INVALID_ARGUMENT", reason: "API_KEY_INVALID", padding: 0).count
        let authenticationFailure = "Authentication failed (HTTP 400). Check your API key and try again."
        let full = errorBody("INVALID_ARGUMENT", reason: "API_KEY_INVALID", padding: maximum - empty)
        let cut = errorBody("INVALID_ARGUMENT", reason: "API_KEY_INVALID", padding: maximum - empty + 1)
        XCTAssertEqual([full.count, cut.count], [maximum, maximum + 1])
        for (body, expected) in [(full, authenticationFailure), (cut, generic400),
                                 (full + Data(" \n".utf8), authenticationFailure)] {
            let manager = makeManager(gemini)
            let requestStarted = expectation(description: "The request starts")
            let releaseResponse = DispatchSemaphore(value: 0)
            defer { releaseResponse.signal() }
            MockURLProtocol.installRequestHandler { request in
                requestStarted.fulfill()
                _ = releaseResponse.wait(timeout: .now() + 1.0)
                return (mockHTTPResponse(for: request, statusCode: 400), nil)
            }
            manager.streamTTS(text: "Hello") { _ in XCTFail("An error body must not be played.") }
            wait(for: [requestStarted], timeout: 2.0)
            guard let task = manager.activeTaskForTesting else { return XCTFail("The request must own a task.") }

            manager.urlSession(manager.session, dataTask: task,
                               didReceive: mockHTTPResponse(for: task, statusCode: 400)) { _ in }
            for start in stride(from: 0, to: body.count, by: 5_000) {
                manager.urlSession(manager.session, dataTask: task,
                                   didReceive: body.subdata(in: start..<min(start + 5_000, body.count)))
            }
            assertTerminalState(of: manager, expectedError: expected) {
                manager.urlSession(manager.session, task: task, didCompleteWithError: nil)
            }
        }
    }

    func testARefusedHandshakeIsReportedByItsStatusRatherThanAsALostConnection() {
        // WHY: A server that answers the handshake was reached, so advice to check the connection
        // sends the user to the wrong place. Without an answer that advice is still right.
        let cases: [(status: Int?, expected: String)] = [
            (401, "Authentication failed (HTTP 401). Check your API key and try again."),
            (404, "Speech request failed (HTTP 404)."), // Not Gemini's message about its model.
            (429, TTSNetworkManager.usageLimitFailure(statusCode: 429)),
            (503, "Speech request failed (HTTP 503)."),
            (nil, TTSNetworkManager.unreachableServiceFailure)
        ]
        for (status, expected) in cases {
            let connections = ScriptedRealtimeConnections()
            let manager = makeManager(("OpenAI", OpenAIRealtimeSpeech.endpoint), realtimeConnections: connections)
            assertTerminalState(of: manager, expectedError: expected) {
                manager.streamTTS(text: "Hello") { _ in }
                guard let connection = connections.all.first else { return XCTFail("No connection was opened.") }
                addTeardownBlock { connection.cancel(); connection.drain() }
                connection.refuseHandshake(status: status)
            }
        }
    }

    func testTheProductionSocketReportsAStatusOnlyForAHandshakeItWasRefused() {
        // WHY: The scripted connection states its status, so only a real task shows where URLSession
        // leaves it. The mock answers the handshake with that status and cannot upgrade one.
        let manager = makeManager(("OpenAI", OpenAIRealtimeSpeech.endpoint))
        MockURLProtocol.installRequestHandler { request in
            (mockHTTPResponse(for: request, statusCode: 401), Data())
        }
        assertTerminalState(of: manager,
                            expectedError: "Authentication failed (HTTP 401). Check your API key and try again.") {
            manager.streamTTS(text: "Hello") { _ in }
        }
    }

    // MARK: - Helpers

    private func errorBody(_ status: String, reason: String? = nil, padding: Int = 0) -> Data {
        let details = reason.map { #"[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"\#($0)"}]"# } ?? "[]"
        let message = secret + String(repeating: "x", count: padding)
        return Data(#"{"error":{"code":400,"message":"\#(message)","status":"\#(status)","details":\#(details)}}"#.utf8)
    }

    private func makeManager(_ endpoint: (provider: String, baseURL: String),
                             realtimeConnections: ScriptedRealtimeConnections? = nil) -> TTSNetworkManager {
        let manager = TestNetworkFactory.makeManager(realtimeConnections: realtimeConnections)
        manager.updateSettings(baseURL: endpoint.baseURL, apiKey: "fake-key", model: "model", voice: "voice",
                               selectedProvider: endpoint.provider)
        return manager
    }

    private func assertFailure(_ endpoint: (provider: String, baseURL: String),
                               statusCode: Int,
                               body: Data,
                               expected: String) {
        let manager = makeManager(endpoint)
        MockURLProtocol.installRequestHandler { (mockHTTPResponse(for: $0, statusCode: statusCode), body) }
        assertTerminalState(of: manager, expectedError: expected) {
            manager.streamTTS(text: "Hello") { _ in XCTFail("A rejected request must not deliver audio.") }
        }
        XCTAssertFalse(manager.lastError?.contains(secret) ?? true)
    }
}
