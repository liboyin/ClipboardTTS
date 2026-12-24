import XCTest
import AVFoundation
import Combine
@testable import ClipboardTTSApp

/// What a player does when its engine's output unit moves to another device and the engine posts nothing.
///
/// That is what macOS does when both devices have the same format. The unit then plays on the new device within
/// milliseconds, under an engine that never stopped.
final class OutputDeviceMoveTests: XCTestCase {
    func testAMoveOfThePlayingOutputPausesAtThePositionAndPlayContinuesFromIt() {
        // WHY: Unplugged headphones would otherwise read the text aloud on the speakers (D10).
        let context = makeConfigurationChangePlayer()
        let player = context.player
        defer { player.stop() }
        startPlayingStream(in: context)
        player.seek(to: 0.5)

        for device: AudioDeviceID in [2, 3] {
            move(context, to: device)

            XCTAssertFalse(player.isPlaying, "Speech must not go on at device \(device).")
            XCTAssertFalse(player.isNodePlaying)
            XCTAssertFalse(context.progressTimer.isRunning)
            XCTAssertTrue(context.engine.isRunning, "The engine never stopped, and Play needs it.")
            XCTAssertTrue(player.hasAudio)
            XCTAssertEqual(player.playbackProgress, 0.5, accuracy: 0.000_001)
            XCTAssertEqual(context.scheduledBuffers.lastFrameLength, 12_000)

            player.play()
            XCTAssertTrue(player.isNodePlaying, "Play accepts device \(device).")
        }
    }

    func testAReportOfTheDeviceThatAlreadyPlaysChangesNothing() {
        // WHY: The unit reports one move more than once, and it reports a start of the engine too. Speech that
        // paused at each report would stop just after the user pressed Play.
        let context = makeConfigurationChangePlayer()
        let player = context.player
        defer { player.stop() }
        startPlayingStream(in: context)

        reportAndDrain(context)

        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.isNodePlaying)
        move(context, to: 2)
        player.play()
        reportAndDrain(context)
        XCTAssertTrue(player.isNodePlaying, "A repeated report must not undo the Play that followed the move.")
    }

    func testAMoveWhileTheEngineIsStoppedIsAcceptedByTheNextPlay() {
        // WHY: Without speech the user changes the output freely. The move must not start the idle engine,
        // which would keep the Mac awake (T11), and the first Play afterwards must simply play.
        let context = makeConfigurationChangePlayer()
        let player = context.player
        defer { player.stop() }
        startPlayingStream(in: context)
        player.pause()
        while context.heldEngineReleases.scheduledActionCount > 0 { context.heldEngineReleases.runNextAction() }
        XCTAssertFalse(context.engine.isRunning, "Precondition: the idle engine was released.")

        move(context, to: 2)
        XCTAssertFalse(context.engine.isRunning, "A move must not start an idle engine.")

        player.play()
        reportAndDrain(context)

        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.isNodePlaying)
    }

    func testAMoveThatAlsoChangesTheFormatPausesOnce() {
        // WHY: A device of another format gives both signals, in either order. The later one must not undo
        // a Play that followed the first.
        for reportsFirst in [true, false] {
            let context = makeConfigurationChangePlayer()
            let player = context.player
            defer { player.stop() }
            startPlayingStream(in: context)
            context.outputDevice.move(to: 2)

            if reportsFirst {
                context.engine.stop()
                context.outputDevice.report()
            }
            postConfigurationChange(in: context)
            XCTAssertFalse(player.isPlaying)
            player.play()
            if !reportsFirst { reportAndDrain(context) }

            XCTAssertTrue(player.isPlaying, "The report came first: \(reportsFirst)")
            XCTAssertTrue(player.isNodePlaying)
        }
    }

    func testAMoveRevokesThePendingAutomaticStart() {
        // WHY: Speech that is about to start by itself would start on an output that nobody chose for it.
        let context = makeConfigurationChangePlayer()
        let player = context.player
        defer { player.stop() }
        bufferStream(ConfigurationChangePCM.oneSecond, in: context)

        move(context, to: 2)
        runAutomaticStart(in: context)

        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.hasAudio)
    }

    func testAReportCountsAsAChangeUntilItsRecoveryHasRun() {
        // WHY: Core Audio reports on its own thread. A seek that reaches the main queue before the recovery would
        // play the node on the new device, as it did for a configuration change (T13).
        let context = makeConfigurationChangePlayer(holdingRecoveries: true)
        let player = context.player
        defer { player.stop() }
        startPlayingStream(in: context)
        context.outputDevice.move(to: 2)
        context.outputDevice.report()
        XCTAssertTrue(player.isPlaying, "The report must be handled later, not on the thread that makes it.")

        player.seek(to: 0.5)
        XCTAssertFalse(player.isNodePlaying)
        context.heldRecoveries!.runNextRecovery()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.playbackProgress, 0.5, accuracy: 0.000_001)

        // An ignored report has to be counted down too, or no later seek could play on.
        player.play()
        context.outputDevice.report()
        context.heldRecoveries!.runNextRecovery()
        player.seek(to: 0.25)
        XCTAssertTrue(player.isNodePlaying)
    }

    func testReleasingThePlayerEndsItsObservation() {
        // WHY: Core Audio would go on calling into an observation that nothing ended.
        let outputDevice = FakeOutputDevice()
        autoreleasepool {
            let player = makeOwnedAudioPlayer(outputDeviceMonitor: outputDevice.monitor)
            withExtendedLifetime(player) { XCTAssertTrue(outputDevice.isObserved) }
        }
        XCTAssertFalse(outputDevice.isObserved)
    }

    func testARealOutputUnitThatMovesUnderAPlayingEnginePausesTheSpeech() throws {
        // WHY: Every other test states the signal itself, and that is how speech could move to another output
        // in releases that passed them all. Here Core Audio moves the unit, first as a new default output does,
        // and then because the device it plays on is gone, as unplugged headphones are. The devices are private to
        // this process and lie over the default output, and all the audio is silence.
        guard let device = try PrivateOutputDevice() else { throw XCTSkip("This Mac has no audio output.") }
        addTeardownBlock { device.destroy() }
        let capture = EngineCapture()
        let player = makeOwnedAudioPlayer(engineStarter: { capture.engine = $0; try $0.start() }, outputDeviceMonitor: .outputUnit)
        defer { player.stop() }
        let engine = try XCTUnwrap(capture.engine)
        let buffered = expectation(description: "The silence is buffered")
        let buffering = player.$hasAudio.filter { $0 }.first().sink { _ in buffered.fulfill() }
        player.scheduleAudio(data: Data(repeating: 0, count: 480_000), streamGeneration: player.startNewStream())
        wait(for: [buffered], timeout: 2.0)
        buffering.cancel()

        for (move, name) in [({ try device.take(over: engine) }, "a new output"), ({ device.destroy() }, "a lost output")] {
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

    // MARK: - Helpers

    private func move(_ context: ConfigurationChangePlayerContext, to device: AudioDeviceID) {
        context.outputDevice.move(to: device)
        reportAndDrain(context)
    }

    private func reportAndDrain(_ context: ConfigurationChangePlayerContext) {
        context.outputDevice.report()
        drainConfigurationChangeMainQueue()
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
