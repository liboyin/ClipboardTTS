import XCTest
import AVFoundation
import Combine
@testable import ClipboardTTSApp

/// What a player does when Core Audio itself moves the engine's output unit to another device.
///
/// `OutputDeviceMoveTests` states the unit's reports. These tests get them from the real unit. The devices are
/// private to this process and lie over the default output. The mixer is muted, so nothing is heard.
final class RealOutputDeviceMoveTests: XCTestCase {
    func testARealOutputUnitThatMovesUnderAPlayingEnginePausesTheSpeech() throws {
        // WHY: Every other test states the signal itself, and that is how speech could move to another output
        // in releases that passed them all. Here Core Audio moves the unit, first as a new default output does,
        // and then because the device it plays on is gone, as unplugged headphones are.
        let output = try makeMutedPlayerWithARealOutput()
        let (player, engine) = (output.player, output.engine)
        defer { player.stop() }

        for (move, name) in [({ try output.device.take(over: engine) }, "a new output"), ({ output.device.destroy() }, "a lost output")] {
            playAndWaitForTheBufferedSpeech(on: output, "Speech plays before \(name)")
            let paused = expectation(description: "Speech pauses after \(name)")
            let pausing = player.$isPlaying.filter { !$0 }.first().sink { _ in paused.fulfill() }

            try move()

            wait(for: [paused], timeout: 5.0)
            pausing.cancel()
            XCTAssertFalse(player.isNodePlaying)
            XCTAssertTrue(engine.isRunning, "The engine itself went on after \(name), which is why it posts nothing.")
        }
    }

    func testPlayAfterARealMoveUnderPausedSpeechRendersOnTheNewDevice() throws {
        // WHY: The player only accepts a move under paused speech and schedules nothing again. Play then relies on
        // what the node had scheduled before the move, which only Core Audio can show to be playable.
        let output = try makeMutedPlayerWithARealOutput()
        let (player, engine) = (output.player, output.engine)
        defer { player.stop() }
        playAndWaitForTheBufferedSpeech(on: output, "Speech plays before the pause")
        player.pause()
        let oldDevice = OutputDeviceMonitor.outputUnit.currentDevice(engine)
        let handled = expectation(description: "The player has handled the unit's report")
        handled.assertForOverFulfill = false
        output.reportHandled.withValue { $0 = handled }

        try output.device.take(over: engine)
        XCTAssertNotEqual(OutputDeviceMonitor.outputUnit.currentDevice(engine), oldDevice, "Precondition: the unit moved.")
        wait(for: [handled], timeout: 5.0)

        playAndWaitForTheBufferedSpeech(on: output, "Speech plays after the move")
        XCTAssertTrue(player.isPlaying)
    }

    // MARK: - Helpers

    /// A wait for the player to render a number of samples of the buffered speech.
    private struct SpeechWait: Sendable {
        var missingSampleCount: Int
        let rendered: XCTestExpectation
    }

    private struct RealOutput {
        let player: AudioPlayerManager
        let engine: AVAudioEngine
        let device: PrivateOutputDevice
        /// Counted down by each buffer that the player renders.
        let speechWait: LockedValue<SpeechWait?>
        /// Fulfilled when the player has next handled a report of the unit.
        let reportHandled: LockedValue<XCTestExpectation?>
    }

    /// A player with ten seconds of buffered speech on the Mac's own output, and a device to move it to.
    ///
    /// The speech is a constant and nearly silent level, and the mixer after the player node is muted as well. A tap
    /// on the node tells it from the silence that a node without buffers renders.
    private func makeMutedPlayerWithARealOutput() throws -> RealOutput {
        guard let device = try PrivateOutputDevice() else { throw XCTSkip("This Mac has no audio output.") }
        addTeardownBlock { device.destroy() }
        let capture = EngineCapture()
        let reportHandled = LockedValue<XCTestExpectation?>(nil)
        let player = makeOwnedAudioPlayer(
            engineStarter: { capture.engine = $0; try $0.start() },
            configurationChangeRecoveryScheduler: { recovery in
                AudioPlayerManager.mainQueueRecoveryScheduler {
                    recovery()
                    reportHandled.value?.fulfill()
                }
            },
            outputDeviceMonitor: .outputUnit
        )
        let engine = try XCTUnwrap(capture.engine)
        engine.mainMixerNode.outputVolume = 0
        let speechWait = LockedValue<SpeechWait?>(nil)
        let node = try XCTUnwrap(engine.attachedNodes.first { $0 is AVAudioPlayerNode })
        node.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, _ in
            let samples = UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength))
            let speechSampleCount = samples.count { $0 != 0 }
            speechWait.withValue { wait in
                wait?.missingSampleCount -= speechSampleCount
                if let wait, wait.missingSampleCount <= 0 { wait.rendered.fulfill() }
            }
        }
        let buffered = expectation(description: "The speech is buffered")
        let buffering = player.$hasAudio.filter { $0 }.first().sink { _ in buffered.fulfill() }
        let speech = [Int16](repeating: 8, count: 240_000).withUnsafeBytes { Data($0) }
        player.scheduleAudio(data: speech, streamGeneration: player.startNewStream())
        wait(for: [buffered], timeout: 2.0)
        buffering.cancel()
        return RealOutput(player: player, engine: engine, device: device, speechWait: speechWait, reportHandled: reportHandled)
    }

    /// Presses Play and waits for 0.3 seconds of speech. The first buffer of the tap can still hold about 0.1 seconds
    /// from before a pause, so a single one proves nothing.
    private func playAndWaitForTheBufferedSpeech(on output: RealOutput, _ description: String) {
        let rendered = expectation(description: description)
        rendered.assertForOverFulfill = false
        output.speechWait.withValue { $0 = SpeechWait(missingSampleCount: 7_200, rendered: rendered) }
        output.player.play()
        wait(for: [rendered], timeout: 5.0)
        output.speechWait.withValue { $0 = nil }
    }
}

/// An output device that only this process sees, over the Mac's default output.
private final class PrivateOutputDevice: @unchecked Sendable {
    private let device: AudioDeviceID
    private let isDestroyed = LockedValue(false)

    /// Fails without a default output to lie over. It asks Core Audio and not the monitor under test, whose
    /// failure would otherwise read as a Mac without audio.
    init?() throws {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var output = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        try Self.check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &output))
        guard output != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var outputUID = "" as CFString
        size = UInt32(MemoryLayout<CFString>.size)
        try Self.check(withUnsafeMutablePointer(to: &outputUID) { AudioObjectGetPropertyData(output, &address, 0, nil, &size, $0) })
        var created = AudioDeviceID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateAggregateDevice([
            kAudioAggregateDeviceNameKey: "ClipboardTTS test output",
            kAudioAggregateDeviceUIDKey: "com.clipboardtts.tests.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]]
        ] as CFDictionary, &created))
        device = created
    }

    /// Makes the engine's output unit play through this device, as macOS does for a new default output.
    func take(over engine: AVAudioEngine) throws {
        var newDevice = device
        try Self.check(AudioUnitSetProperty(try XCTUnwrap(engine.outputNode.audioUnit), kAudioOutputUnitProperty_CurrentDevice,
                                            kAudioUnitScope_Global, 0, &newDevice, UInt32(MemoryLayout<AudioDeviceID>.size)))
    }

    func destroy() {
        guard isDestroyed.withValue({ wasDestroyed in defer { wasDestroyed = true }; return !wasDestroyed }) else { return }
        AudioHardwareDestroyAggregateDevice(device)
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
