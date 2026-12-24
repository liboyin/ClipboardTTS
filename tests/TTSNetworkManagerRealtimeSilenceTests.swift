import XCTest
@testable import ClipboardTTSApp

/// What happens when a Realtime connection stays open but delivers nothing.
///
/// URLSession never times out a WebSocket receive, so the manager schedules a check of its own after
/// each frame. These tests hold those checks and run them where they want the limit to have passed.
@MainActor
final class TTSNetworkManagerRealtimeSilenceTests: MockURLProtocolTestCase {
    private let pcm = Data([0x01, 0x02, 0x03, 0x04])

    /// The checks the manager scheduled, each kept until the test runs it.
    private final class HeldSilenceChecks: @unchecked Sendable {
        private let checks = LockedValue([(delay: TimeInterval, run: @Sendable () -> Void)]())

        var delays: [TimeInterval] { checks.withValue { $0.map(\.delay) } }

        @Sendable func schedule(after delay: TimeInterval, _ check: @escaping @Sendable () -> Void) {
            checks.withValue { $0.append((delay, check)) }
        }

        /// Runs one check as if its delay had passed. A check that was never scheduled fails the test
        /// rather than the process, so the assertions that explain it still run.
        func run(_ index: Int, file: StaticString = #filePath, line: UInt = #line) {
            let run = checks.withValue { $0.indices.contains(index) ? $0[index].run : nil }
            guard let run else {
                return XCTFail("The manager scheduled no silence check \(index).", file: file, line: line)
            }
            run()
        }
    }

    private struct Request {
        let manager: TTSNetworkManager
        let connection: ScriptedRealtimeConnection
        let checks: HeldSilenceChecks
        let events: SessionEventLog
        let terminated: XCTestExpectation
    }

    /// Starts one Realtime request whose silence checks the test holds.
    private func startRequest() throws -> Request {
        let connections = ScriptedRealtimeConnections()
        let checks = HeldSilenceChecks()
        let manager = TestNetworkFactory.makeManager(realtimeConnections: connections,
                                                     realtimeSilenceScheduler: checks.schedule)
        manager.updateSettings(baseURL: OpenAIRealtimeSpeech.endpoint, apiKey: "realtime-key",
                               model: "gpt-realtime-2.1-mini", voice: "alloy", selectedProvider: "OpenAI")
        let events = SessionEventLog()
        let terminated = expectation(description: "The request terminates its session")
        manager.streamTTS(text: "Hello", client: SpeechStreamClient(
            didReceiveAudio: { events.record(.audio($0)) },
            didTerminate: { termination in
                events.record(.terminated(termination))
                terminated.fulfill()
            }
        ))
        let connection = try XCTUnwrap(connections.all.first)
        addTeardownBlock {
            connections.all.forEach { $0.cancel() }
            connections.drain()
        }
        return Request(manager: manager, connection: connection, checks: checks, events: events, terminated: terminated)
    }

    /// Waits until the manager has accounted for every frame delivered so far and queued its audio.
    private func settle(_ request: Request) {
        request.connection.drain()
        request.manager.audioDeliveryQueue.sync {}
    }

    func testAConnectionThatNeverAnswersFailsItsRequest() throws {
        // WHY: Without a limit the menu would offer Clear Buffer for a request that can never end, with
        // no message to say that anything is wrong.
        let request = try startRequest()
        XCTAssertEqual(request.checks.delays, [30])
        XCTAssertTrue(request.manager.isStreaming, "Precondition: the request is active.")

        request.checks.run(0)
        wait(for: [request.terminated], timeout: 2.0)
        drainSpeechMainQueueTurn()

        XCTAssertEqual(request.events.recorded, [.terminated(.failed)])
        XCTAssertEqual(request.manager.lastError, TTSNetworkManager.unreachableServiceFailure)
        XCTAssertFalse(request.manager.isStreaming)
        XCTAssertTrue(request.connection.isCancelled, "A silent connection must be closed.")
    }

    func testAConnectionThatGoesSilentMidResponseKeepsItsAudioAndFailsOnce() throws {
        // WHY: This is the change of network in the middle of speech. What arrived stays playable, and
        // the one terminal event is what tells the player that no more is coming.
        let request = try startRequest()
        request.connection.deliverAudio(pcm)
        settle(request)
        XCTAssertEqual(request.checks.delays, [30, 30], "Each frame must allow the next one the whole limit.")

        request.checks.run(1)
        wait(for: [request.terminated], timeout: 2.0)
        request.checks.run(1)
        settle(request)
        drainSpeechMainQueueTurn()

        XCTAssertEqual(request.events.recorded, [.audio(pcm), .terminated(.failed)])
        XCTAssertEqual(request.manager.lastError, TTSNetworkManager.unreachableServiceFailure)
    }

    func testEveryFrameRestartsTheLimitWhetherOrNotItCarriesAudio() throws {
        // WHY: A long passage streams for minutes, so a limit on the whole request would cut it off.
        // The events before the first audio show a working connection too.
        let request = try startRequest()
        request.connection.deliverEvent(["type": "session.created", "session": [:]])
        settle(request)
        request.checks.run(0)
        XCTAssertFalse(request.connection.isCancelled, "An event without audio must restart the limit.")
        request.connection.deliverAudio(pcm)
        settle(request)
        request.checks.run(1)
        XCTAssertFalse(request.connection.isCancelled, "Audio must restart the limit.")
        request.connection.deliverAudio(Data())
        settle(request)
        request.checks.run(2)
        XCTAssertFalse(request.connection.isCancelled, "An empty audio event must restart the limit.")
        settle(request)
        drainSpeechMainQueueTurn()
        XCTAssertEqual(request.events.recorded, [.audio(pcm)])
        XCTAssertNil(request.manager.lastError)
        XCTAssertTrue(request.manager.isStreaming)
        XCTAssertFalse(request.connection.isCancelled)

        request.connection.deliverResponseDone()
        wait(for: [request.terminated], timeout: 2.0)
        XCTAssertEqual(request.events.recorded, [.audio(pcm), .terminated(.finished)])
    }

    func testACheckThatOutlivesItsRequestTouchesNothing() throws {
        // WHY: Checks are never cancelled, so one always runs up to the limit after its request ended. By
        // then a later request can own the pipeline, and it must not inherit the earlier one's silence.
        let finished = try startRequest()
        finished.connection.deliverAudio(pcm)
        finished.connection.deliverResponseDone()
        wait(for: [finished.terminated], timeout: 2.0)
        drainSpeechMainQueueTurn()
        finished.checks.run(1)
        settle(finished)
        drainSpeechMainQueueTurn()
        XCTAssertEqual(finished.events.recorded, [.audio(pcm), .terminated(.finished)])
        XCTAssertNil(finished.manager.lastError)

        let replaced = try startRequest()
        replaced.terminated.isInverted = true
        let replacementEnded = LockedValue(false)
        replaced.manager.streamTTS(text: "Later", client: SpeechStreamClient(
            didReceiveAudio: { _ in },
            didTerminate: { _ in replacementEnded.withValue { $0 = true } }
        ))
        replaced.checks.run(0)
        settle(replaced)
        drainSpeechMainQueueTurn()
        XCTAssertTrue(replaced.events.recorded.isEmpty)
        XCTAssertFalse(replacementEnded.value)
        XCTAssertNil(replaced.manager.lastError)
        XCTAssertTrue(replaced.manager.isStreaming, "The replacement must still be running.")
        wait(for: [replaced.terminated], timeout: 0)
    }
}
