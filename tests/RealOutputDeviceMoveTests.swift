import XCTest
import AVFoundation
import Combine
@testable import ClipboardTTSApp

/// What a player does when Core Audio itself moves the engine's output unit to another device.
///
/// `OutputDeviceMoveTests` states the unit's reports. These tests get them from the real unit. The devices are
/// private to this process and lie over the default output, and all the audio is silence.
final class RealOutputDeviceMoveTests: XCTestCase {
    func testARealOutputUnitThatMovesUnderAPlayingEnginePausesTheSpeech() throws {
        // WHY: Every other test states the signal itself, and that is how speech could move to another output
        // in releases that passed them all. Here Core Audio moves the unit, first as a new default output does,
        // and then because the device it plays on is gone, as unplugged headphones are. The devices are private to
        // this process and lie over the default output, and all the audio is silence.
        let output = try makePlayerOfSilenceWithARealOutput()
        let (player, engine) = (output.player, output.engine)
        defer { player.stop() }

        for (move, name) in [({ try output.device.take(over: engine) }, "a new output"), ({ output.device.destroy() }, "a lost output")] {
            player.play()
            XCTAssertTrue(player.isNodePlaying, "Precondition: speech plays before \(name).")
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
        let output = try makePlayerOfSilenceWithARealOutput()
        let (player, engine) = (output.player, output.engine)
        defer { player.stop() }
        player.play()
        waitForProgress(of: player, beyond: 0)
        player.pause()
        let position = player.playbackProgress
        let oldDevice = OutputDeviceMonitor.outputUnit.currentDevice(engine)

        try output.device.take(over: engine)
        XCTAssertNotEqual(OutputDeviceMonitor.outputUnit.currentDevice(engine), oldDevice, "Precondition: the unit moved.")
        let settled = expectation(description: "The unit has reported its move")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        wait(for: [settled], timeout: 2.0)
        player.play()

        waitForProgress(of: player, beyond: position + 0.3)
        XCTAssertTrue(player.isPlaying)
    }

    // MARK: - Helpers

    private struct RealOutput {
        let player: AudioPlayerManager
        let engine: AVAudioEngine
        let device: PrivateOutputDevice
    }

    /// A player with ten seconds of buffered silence on the Mac's own output, and a device to move it to.
    private func makePlayerOfSilenceWithARealOutput() throws -> RealOutput {
        guard let device = try PrivateOutputDevice() else { throw XCTSkip("This Mac has no audio output.") }
        addTeardownBlock { device.destroy() }
        let capture = EngineCapture()
        let player = makeOwnedAudioPlayer(
            engineStarter: { capture.engine = $0; try $0.start() },
            renderedSampleTimeReader: { node in
                node.lastRenderTime.flatMap(node.playerTime(forNodeTime:))?.sampleTime
            },
            progressTimerScheduler: { RunLoop.main.add($0, forMode: .default) },
            outputDeviceMonitor: .outputUnit
        )
        let engine = try XCTUnwrap(capture.engine)
        let buffered = expectation(description: "The silence is buffered")
        let buffering = player.$hasAudio.filter { $0 }.first().sink { _ in buffered.fulfill() }
        player.scheduleAudio(data: Data(repeating: 0, count: 480_000), streamGeneration: player.startNewStream())
        wait(for: [buffered], timeout: 2.0)
        buffering.cancel()
        return RealOutput(player: player, engine: engine, device: device)
    }

    private func waitForProgress(of player: AudioPlayerManager, beyond position: Double) {
        let reached = expectation(description: "Playback renders beyond \(position) s")
        let progress = player.$playbackProgress.filter { $0 > position }.first().sink { _ in reached.fulfill() }
        wait(for: [reached], timeout: 5.0)
        progress.cancel()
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
