import XCTest
@testable import ClipboardTTSApp

/// A request that needs an API key and has none ends before it connects, and says where to add one.
final class TTSNetworkManagerMissingKeyTests: MockURLProtocolTestCase {
    func testOpenAIAndGeminiWithoutAKeyFailBeforeTheyConnect() {
        // WHY: A fresh install selects OpenAI with no key, so this is the first thing a new user meets.
        // A request sent anyway carries the copied text to a provider that can only refuse it. Keys of
        // spaces and line breaks authenticate nothing either.
        let cases = [
            (provider: "OpenAI", baseURL: OpenAIRealtimeSpeech.endpoint),
            (provider: "Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta")
        ]
        for (provider, baseURL) in cases {
            for apiKey in ["", " \n"] {
                let connections = ScriptedRealtimeConnections()
                let manager = TestNetworkFactory.makeManager(realtimeConnections: connections)
                manager.updateSettings(baseURL: baseURL, apiKey: apiKey, model: "model", voice: "voice",
                                       selectedProvider: provider)
                let terminated = expectation(description: "The \(provider) session ends once")
                // No mock handler is installed, so a data task that did start fails the scope's teardown.
                manager.streamTTS(text: "Hello", client: SpeechStreamClient(
                    didReceiveAudio: { _ in XCTFail("A refused request must not deliver audio.") },
                    didTerminate: { termination in
                        XCTAssertEqual(termination, .failed)
                        terminated.fulfill()
                    }
                ))
                wait(for: [terminated], timeout: 2.0)

                XCTAssertEqual(manager.lastError,
                               "No \(provider) API key is available. Add or check the key in Settings and try again.")
                XCTAssertFalse(manager.isStreaming)
                XCTAssertTrue(connections.all.isEmpty, "\(provider) must not open a Realtime connection.")
                XCTAssertNil(manager.activeTaskForTesting, "\(provider) must not start a data task.")
            }
        }
    }

    func testACustomRequestWithoutAKeyStillStarts() {
        // WHY: A local server such as Kokoro ignores the key, and README tells the user to leave it empty.
        let manager = TestNetworkFactory.makeManager()
        manager.updateSettings(baseURL: "http://127.0.0.1:8881/v1/audio/speech", apiKey: "", model: "kokoro",
                               voice: "af_heart", selectedProvider: "Custom")
        let requestStarted = expectation(description: "The Custom request reaches its endpoint")
        MockURLProtocol.installRequestHandler { request in
            requestStarted.fulfill()
            return (mockHTTPResponse(for: request, statusCode: 200), Data([0, 1]))
        }

        assertTerminalState(of: manager, expectedError: nil) {
            manager.streamTTS(text: "Hello") { _ in }
        }
        wait(for: [requestStarted], timeout: 2.0)
    }
}
