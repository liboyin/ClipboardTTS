import XCTest
import AVFoundation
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
        runEngineReleases(in: context)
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

    func testAReportUnderAnEngineThatTheFormatStoppedLeavesThePauseToTheNotification() {
        // WHY: Both signals tell of one switch. If the report paused the speech too, the user could press Play before
        // the notification is handled, and it would pause the speech a second time.
        let context = makeConfigurationChangePlayer(holdingRecoveries: true)
        let player = context.player
        defer { player.stop() }
        startPlayingStream(in: context)
        context.outputDevice.move(to: 2)
        context.engine.stop()
        context.outputDevice.report()
        postConfigurationChange(in: context)

        context.heldRecoveries!.runNextRecovery()
        XCTAssertTrue(player.isPlaying, "The report must not pause the speech.")
        XCTAssertFalse(context.engine.isRunning, "The report must not restart the engine.")
        context.heldRecoveries!.runNextRecovery()
        XCTAssertFalse(player.isPlaying)

        player.play()
        XCTAssertEqual(context.heldRecoveries!.heldCount, 0)
        XCTAssertTrue(player.isNodePlaying)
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

    func testSpeechThatWouldPlayOnBeforeTheReportIsHandledPausesInstead() {
        // WHY: Core Audio reports on its own thread. A seek, an automatic start or an underrun resume that reaches
        // the main queue before the report is handled would play the node on the new device (T13). The report
        // comes after the user's Play then, and must not undo it.
        for playback in playsWithoutPlay {
            let context = makeConfigurationChangePlayer(holdingRecoveries: true)
            let player = context.player
            defer { player.stop() }
            playback.prepare(context)
            context.outputDevice.move(to: 2)
            context.outputDevice.report()

            playback.act(context)

            XCTAssertFalse(player.isPlaying, playback.name)
            XCTAssertFalse(player.isNodePlaying, playback.name)
            player.play()
            context.heldRecoveries!.runNextRecovery()
            XCTAssertTrue(player.isPlaying, playback.name)
            XCTAssertTrue(player.isNodePlaying, playback.name)
        }
    }

    func testARepeatedReportThatIsStillUnhandledHoldsNoPlaybackBack() {
        // WHY: A repeated report means no change. Work that stood down for it would never run again, and the menu
        // would show speech that is silent, or an answer would never start.
        for playback in playsWithoutPlay {
            let context = makeConfigurationChangePlayer(holdingRecoveries: true)
            let player = context.player
            defer { player.stop() }
            playback.prepare(context)
            context.outputDevice.report()

            playback.act(context)
            context.heldRecoveries!.runNextRecovery()

            XCTAssertTrue(player.isPlaying, playback.name)
            XCTAssertTrue(player.isNodePlaying, playback.name)
        }
    }

    func testAReportIsHandledLaterThanOnTheThreadThatMakesIt() {
        // WHY: Core Audio reports on its own thread, and the published state belongs to the main thread.
        let context = makeConfigurationChangePlayer(holdingRecoveries: true)
        let player = context.player
        defer { player.stop() }
        startPlayingStream(in: context)
        context.outputDevice.move(to: 2)

        context.outputDevice.report()
        XCTAssertTrue(player.isPlaying)
        context.heldRecoveries!.runNextRecovery()
        XCTAssertFalse(player.isPlaying)
    }

    func testAMoveDuringTheIdlePeriodDoesNotPutOffTheReleaseOfTheEngine() {
        // WHY: A running engine keeps the Mac awake (T11). Each move would otherwise start the period again.
        let context = makeConfigurationChangePlayer()
        let player = context.player
        defer { player.stop() }
        startPlayingStream(in: context)
        player.pause()
        let releases = context.heldEngineReleases.scheduledActionCount

        move(context, to: 2)

        XCTAssertEqual(context.heldEngineReleases.scheduledActionCount, releases)
        runEngineReleases(in: context)
        XCTAssertFalse(context.engine.isRunning, "The Pause before the move decides when the engine stops.")
    }

    func testAMoveThatEndsAnUnderrunReleasesTheEngine() {
        // WHY: The open request kept the engine running past its idle period. After the move only Play can start the
        // speech, so the engine has to stop. It would otherwise keep the Mac awake for good (T11).
        let context = makeConfigurationChangePlayer(holdingRecoveries: true)
        defer { context.player.stop() }
        let underrun = underrunResume
        underrun.prepare(context)
        runEngineReleases(in: context)
        XCTAssertTrue(context.engine.isRunning, "Precondition: the open request keeps the engine.")
        context.outputDevice.move(to: 2)

        underrun.act(context)
        runEngineReleases(in: context)

        XCTAssertFalse(context.engine.isRunning)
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

    // MARK: - Helpers

    /// A way in which the node plays without a Play from the user: the state before, and what then plays it.
    private struct PlaybackWithoutPlay {
        let name: String
        let prepare: (ConfigurationChangePlayerContext) -> Void
        let act: (ConfigurationChangePlayerContext) -> Void
    }

    private var playsWithoutPlay: [PlaybackWithoutPlay] {
        [
            PlaybackWithoutPlay(name: "a seek", prepare: { self.startPlayingStream(in: $0) }, act: { $0.player.seek(to: 0.5) }),
            PlaybackWithoutPlay(name: "an automatic start",
                                prepare: { self.bufferStream(ConfigurationChangePCM.oneSecond, in: $0) },
                                act: { self.runAutomaticStart(in: $0) }),
            underrunResume
        ]
    }

    private var underrunResume: PlaybackWithoutPlay {
        var stream = 0
        return PlaybackWithoutPlay(name: "an underrun resume", prepare: { context in
            stream = self.startPlayingStream(in: context)
            context.renderedPosition.sampleTime = 24_000 // the whole second buffered so far
            context.player.applyProgressTick()
            XCTAssertFalse(context.player.isPlaying, "Precondition: the buffered speech ran out.")
        }, act: { context in
            let resumed = context.stateUpdates.expectNextUpdate()
            context.player.scheduleAudio(data: ConfigurationChangePCM.halfSecond, streamGeneration: stream)
            self.wait(for: [resumed], timeout: 1.0)
        })
    }

    private func move(_ context: ConfigurationChangePlayerContext, to device: AudioDeviceID) {
        context.outputDevice.move(to: device)
        reportAndDrain(context)
    }

    private func runEngineReleases(in context: ConfigurationChangePlayerContext) {
        while context.heldEngineReleases.scheduledActionCount > 0 { context.heldEngineReleases.runNextAction() }
    }

    private func reportAndDrain(_ context: ConfigurationChangePlayerContext) {
        context.outputDevice.report()
        drainConfigurationChangeMainQueue()
    }
}
