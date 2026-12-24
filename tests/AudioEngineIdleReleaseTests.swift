import XCTest
import AVFoundation
@testable import ClipboardTTSApp

/// When the player lets its audio engine stop.
///
/// macOS keeps the Mac from sleeping for as long as an audio engine runs, whether or not it plays
/// anything, so an engine left running after speech is a Mac that never sleeps by itself. The player
/// schedules each release for later, and these tests hold those releases and run them where they
/// want the delay to have passed. The engine is the real one, so what they read is its own state.
final class AudioEngineIdleReleaseTests: XCTestCase {
    /// Runs every release scheduled so far, as if its delay had passed.
    private func runHeldReleases(in context: ConfigurationChangePlayerContext) {
        while context.heldEngineReleases.scheduledActionCount > 0 {
            context.heldEngineReleases.runNextAction()
        }
    }

    /// Publishes the end of `generation`'s request and lets the publication land.
    private func finish(_ generation: Int, in context: ConfigurationChangePlayerContext,
                        as termination: SpeechStreamTermination = .finished) {
        let published = context.stateUpdates.expectNextUpdate()
        context.player.finishStream(streamGeneration: generation, termination: termination)
        wait(for: [published], timeout: 1.0)
    }

    private func reachBufferedEnd(in context: ConfigurationChangePlayerContext) {
        context.renderedPosition.sampleTime = 24_000 // the whole second these tests buffer
        context.progressTimer.fireTick()
        XCTAssertFalse(context.player.isPlaying, "Precondition: playback reached the end of the buffered PCM.")
    }

    func testAnAppThatHasNotSpokenReleasesTheEngineItsLaunchStarted() {
        // WHY: The app launches at login and then mostly waits. The start at launch only proves that
        // audio works, and left alone it would keep the Mac awake until the app quits.
        let context = makeConfigurationChangePlayer()
        XCTAssertTrue(context.engine.isRunning, "Precondition: the launch started the engine.")

        runHeldReleases(in: context)

        XCTAssertFalse(context.engine.isRunning)
        XCTAssertNil(context.player.sampleRateError)
        XCTAssertTrue(context.player.isReadyForNewStream)
    }

    func testEveryLastingStopReleasesTheEngineOnlyAfterADelay() {
        // WHY: Each of these leaves nothing that could play by itself. The engine must outlast the
        // stop, though: the node finishes its last buffer before that sound has left the time-pitch
        // unit and the output device, and stopping the engine there would cut the last syllable off.
        let stops: [(name: String, stop: (ConfigurationChangePlayerContext, Int) -> Void)] = [
            ("Pause", { context, _ in context.player.pause() }),
            ("Clear Buffer", { context, _ in context.player.stop() }),
            ("a seek to the end", { context, _ in context.player.seek(to: 1.0) }),
            ("the end of the speech", { context, generation in
                self.finish(generation, in: context)
                self.reachBufferedEnd(in: context)
            })
        ]
        for (name, stop) in stops {
            let context = makeConfigurationChangePlayer()
            let generation = startPlayingStream(in: context)
            runHeldReleases(in: context)
            XCTAssertTrue(context.engine.isRunning, "Precondition for \(name): speech is playing.")

            stop(context, generation)

            XCTAssertTrue(context.engine.isRunning, "\(name) must let the last sound out first.")
            XCTAssertEqual(context.heldEngineReleases.scheduledDelays.last, 5.0, name)
            runHeldReleases(in: context)
            XCTAssertFalse(context.engine.isRunning, "\(name) must release the engine.")
        }
    }

    func testAStreamThatCanStillStartByItselfKeepsTheEngine() {
        // WHY: Audio that arrives for an open stream starts or resumes without a click. A released
        // engine would leave an underrun silent for good, because its resume stands down while the
        // engine is stopped.
        let waiting = makeConfigurationChangePlayer()
        _ = waiting.player.startNewStream()
        runHeldReleases(in: waiting)
        XCTAssertTrue(waiting.engine.isRunning, "A request that has sent no audio yet can still start.")

        let prebuffering = makeConfigurationChangePlayer()
        bufferStream(ConfigurationChangePCM.oneSecond, in: prebuffering)
        runHeldReleases(in: prebuffering)
        XCTAssertTrue(prebuffering.engine.isRunning, "The automatic start is still pending.")

        let underrun = makeConfigurationChangePlayer()
        let generation = startPlayingStream(in: underrun)
        reachBufferedEnd(in: underrun)
        runHeldReleases(in: underrun)
        XCTAssertTrue(underrun.engine.isRunning, "The open request can still end the underrun.")
        let resumed = underrun.stateUpdates.expectNextUpdate()
        underrun.player.scheduleAudio(data: ConfigurationChangePCM.halfSecond, streamGeneration: generation)
        wait(for: [resumed], timeout: 1.0)
        XCTAssertTrue(underrun.player.isPlaying)
    }

    func testSpeechThatIsPlayingKeepsTheEngineAfterItsRequestEnded() {
        // WHY: Speech usually outlasts its request by far more than the delay. Once a Pause has revoked
        // the automatic start, nothing but the playback itself says that the engine is needed, and a
        // release would silence the speech while the menu still shows it playing.
        let context = makeConfigurationChangePlayer()
        let generation = startPlayingStream(in: context)
        finish(generation, in: context)
        runHeldReleases(in: context)
        XCTAssertTrue(context.engine.isRunning)

        context.player.pause()
        context.player.play()
        runHeldReleases(in: context)

        XCTAssertTrue(context.engine.isRunning)
        XCTAssertTrue(context.player.isPlaying)
        XCTAssertTrue(context.player.isNodePlaying)
    }

    func testAShortUtteranceThatFinishedBeforeItsAutomaticStartStillPlays() {
        // WHY: A short sentence can arrive whole inside the prebuffer window, so its request ends
        // before its speech begins.
        let context = makeConfigurationChangePlayer()
        let buffered = context.stateUpdates.expectNextUpdate()
        let generation = context.player.startNewStream()
        context.player.scheduleAudio(data: ConfigurationChangePCM.oneSecond, streamGeneration: generation)
        wait(for: [buffered], timeout: 1.0)
        finish(generation, in: context)

        runHeldReleases(in: context)
        XCTAssertTrue(context.engine.isRunning)
        runAutomaticStart(in: context)

        XCTAssertTrue(context.player.isPlaying)
        XCTAssertTrue(context.player.isNodePlaying)
    }

    func testARequestThatEndsWithNothingLeftToPlayReleasesTheEngine() {
        // WHY: These streams come to rest when the request ends, not when playback stops, so the end
        // of the request has to release the engine they were kept for.
        let withoutAudio = makeConfigurationChangePlayer()
        let failedGeneration = withoutAudio.player.startNewStream()
        runHeldReleases(in: withoutAudio)
        finish(failedGeneration, in: withoutAudio, as: .failed)
        runHeldReleases(in: withoutAudio)
        XCTAssertFalse(withoutAudio.engine.isRunning, "A failed request must not keep the engine.")

        let underrun = makeConfigurationChangePlayer()
        let generation = startPlayingStream(in: underrun)
        reachBufferedEnd(in: underrun)
        runHeldReleases(in: underrun)
        finish(generation, in: underrun)
        runHeldReleases(in: underrun)
        XCTAssertFalse(underrun.engine.isRunning, "No more audio can end this underrun.")
    }

    func testASeekBackDuringAnUnderrunReleasesTheEngineWhileTheRequestIsOpen() {
        // WHY: The seek is the user's choice of position, so later audio no longer resumes playback.
        // The underrun's own release has already stood down by then, and a slow request can stay open
        // for long, so the seek itself has to ask for the next one.
        let context = makeConfigurationChangePlayer()
        startPlayingStream(in: context)
        reachBufferedEnd(in: context)
        runHeldReleases(in: context)
        XCTAssertTrue(context.engine.isRunning, "Precondition: the open underrun keeps the engine.")

        context.player.seek(to: 0.25)
        runHeldReleases(in: context)

        XCTAssertFalse(context.engine.isRunning)
        XCTAssertEqual(context.player.playbackProgress, 0.25, accuracy: 0.000_001)
    }

    func testAReleaseScheduledBeforeLaterSpeechDoesNotCutThatSpeechOff() {
        // WHY: A release is judged when it runs. One left over from an earlier Pause can run just
        // after later speech ended, when nothing is playing but its last sound is still on its way.
        let context = makeConfigurationChangePlayer()
        let generation = startPlayingStream(in: context)
        runHeldReleases(in: context)
        context.player.pause()
        XCTAssertEqual(context.heldEngineReleases.scheduledActionCount, 1, "Precondition: only the Pause's release is held.")
        context.player.play()
        finish(generation, in: context)
        reachBufferedEnd(in: context)

        context.heldEngineReleases.runNextAction()
        XCTAssertTrue(context.engine.isRunning, "The earlier Pause's release must stand down.")
        runHeldReleases(in: context)
        XCTAssertFalse(context.engine.isRunning)
    }

    func testPlayAfterAReleaseContinuesFromThePausedPosition() {
        // WHY: The release is invisible to the user: Play must continue where Pause left the speech,
        // including audio that arrived in between.
        let context = makeConfigurationChangePlayer()
        let generation = startPlayingStream(in: context)
        context.player.seek(to: 0.5)
        context.player.pause()
        runHeldReleases(in: context)
        XCTAssertFalse(context.engine.isRunning, "Precondition: the paused engine was released.")
        let buffered = context.stateUpdates.expectNextUpdate()
        context.player.scheduleAudio(data: ConfigurationChangePCM.halfSecond, streamGeneration: generation)
        wait(for: [buffered], timeout: 1.0)
        XCTAssertFalse(context.player.isPlaying, "Later audio must not undo the Pause.")

        context.player.play()

        XCTAssertTrue(context.engine.isRunning)
        XCTAssertTrue(context.player.isNodePlaying)
        XCTAssertEqual(context.player.progress(forRenderedSampleTime: 0) ?? -1, 0.5, accuracy: 0.000_001)
        XCTAssertEqual(context.scheduledBuffers.lastFrameLength, 24_000, "Everything after 0.5 s must be scheduled once.")
    }

    func testANewSessionAfterAReleaseStartsTheEngineAndSpeaks() {
        // WHY: Every session after the first few idle seconds now begins on a stopped engine.
        let context = makeConfigurationChangePlayer()
        runHeldReleases(in: context)

        XCTAssertTrue(context.player.prepareForNewStream())
        startPlayingStream(in: context)

        XCTAssertTrue(context.engine.isRunning)
        XCTAssertTrue(context.player.isNodePlaying)
    }

    func testASettingsSyncWithoutARateChangeLeavesAReleasedEngineStopped() {
        // WHY: Settings applies the rate again on every edit of a model, a voice or a key, so a sync
        // that started the engine would wake the audio output on every keystroke.
        let context = makeConfigurationChangePlayer()
        runHeldReleases(in: context)
        let startsBefore = context.starter.callCount

        XCTAssertEqual(context.player.setSampleRate(AudioPlayerManager.defaultSampleRate), .unchanged)

        XCTAssertFalse(context.engine.isRunning)
        XCTAssertEqual(context.starter.callCount, startsBefore)
    }

    func testAnOutputChangeWhileIdleReleasesTheEngineItRestarted() {
        // WHY: Recovery restarts the engine on the new output. Unplugging headphones from an idle Mac
        // must not be what keeps it awake afterwards.
        let context = makeConfigurationChangePlayer()
        runHeldReleases(in: context)

        postConfigurationChange(in: context)
        XCTAssertTrue(context.engine.isRunning, "Precondition: the recovery restarted the engine.")
        runHeldReleases(in: context)

        XCTAssertFalse(context.engine.isRunning)
    }
}
