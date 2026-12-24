# Clipboard TTS Design

This document owns the product requirements, the app's current architecture, the design assumptions, the coverage policy and the user's accepted decisions. [README](README.md) owns installation, build, test and operating procedures. [tests/HARNESS.md](tests/HARNESS.md) owns the design of the test harness. Where a rule names a declaration, the doc comment of that declaration carries the detailed reasoning. `Dnn` points to [Accepted Decisions](#accepted-decisions), and task IDs point to the records in [tasks/](tasks/).

## Product Requirements

Clipboard TTS is an improved macOS text-to-speech service. This section owns the user-visible behavior.

### App Appearance

- The app should reside in the menu bar, with a macOS native look and feel (built using Native Swift/SwiftUI).
- Clicking on the app button in the menu bar should open a drop-down menu with the following options:
    - Speak Copied Text/Clear Buffer
    - A progress slider representing the currently buffered audio. Its maximum length grows as more audio arrives dynamically.
    - Pause/Resume
    - Playback Speed, adjusted with a continuous slider from 0.5x to 2.5x (0.1x increments)
    - Settings (Model Selection, Voice Selection, API Key, Local/Online API Base URL, Test Voice, About, etc.). The provider list is a left sidebar with About below it, and the configuration pane fills the window at any window size.
- Voice selection lives only in Settings, alongside the model and API key it belongs with. The drop-down is for playback control; it neither offers nor displays the configured voice.
- The menu bar icon is a fixed `waveform.circle` and does not reflect playback state. The stateful-icon requirement was withdrawn on 2026-08-03 and is not planned.

### Starting Playback

- The user should be able to select text in any application and right-click -> Services -> click "Speak Selected Text with Clipboard TTS" to send to TTS engine for playback. Note that Services is not available in all applications, so there is also the next item.
- The user should be able to copy text in any application and click "Speak Copied Text" from the menu bar app to send to TTS engine for playback.
- The app should start streaming audio within 2 seconds after the user clicks the button.
- When OpenAI is the selected provider and the copied text is longer than the 4,096 characters the app sends OpenAI in one request, the click starts no request and shows a pop-up naming that maximum and how long the copied text is, so the user learns what is wrong instead of waiting for a generic failure. Text within the limit, Gemini and Custom requests, the Services entry point, and Settings' Test Voice are unaffected.
- When the clipboard holds no text, or only spaces and line breaks, the click starts no request and shows a pop-up that says so.
- When OpenAI or Gemini is the selected provider and the app has no key for it, every way to start speech fails at once with a message that points at Settings. Nothing is sent.
- While audio is streaming or buffered, the "Speak Copied Text" button becomes "Clear Buffer": clicking it stops playback and discards the buffer. Speaking new text is a second click of "Speak Copied Text" — the app deliberately does not interrupt-and-replace in one click.

### Control and Navigation During Playback

- The user should be able to pause and resume the currently playing audio from the menu bar.
- The user should be able to stop playback entirely from the menu bar to cancel a read and discard content that has yet to be sent to the TTS engine.
- The user should be able to change the playback speed anywhere from 0.5x to 2.5x (continuous slider, 0.1x increments) during playback.
- The user should be able to drag the slider thumb to jump to a precise point in the buffered audio.

## Architecture Overview

The menu, macOS Services, and Settings' Test Voice each prepare text under their own entry-point rules. All three call [SpeechSessionCoordinator](Sources/Managers/SpeechSessionCoordinator.swift), which starts the audio generation and connects the network request's callbacks to it. The network manager delivers PCM and a terminal event; the audio manager buffers and plays that PCM.

```mermaid
flowchart TD
    Menu["Menu: Speak Copied Text"] --> Session["SpeechSessionCoordinator"]
    Services["macOS Services: selected text"] --> Session
    Settings["Settings: Test Voice"] --> Session
    Session -->|start request| Network["TTSNetworkManager"]
    Session -->|open audio generation| Audio["AudioPlayerManager"]
    Network -->|ordered PCM and terminal event callbacks| Audio
    Audio --> Engine["AVAudioEngine playback"]
```

The coordinator binds each callback to the audio generation it started. Request and audio generations independently reject work from a replaced session. Cancellation revokes the request before clearing its audio; a normal terminal event follows accepted PCM and lets playback distinguish completion from a temporary underrun.

| Responsibility | Owner and confinement |
|---|---|
| Entry-point UI and session sequencing | `SpeechSessionCoordinator` runs on main; SwiftUI, AppKit, and Services UI work is handed to main. |
| Request settings, parsing, and generation | [TTSNetworkManager.stateQueue](Sources/Managers/TTSNetworkManager.swift) serializes mutable request state. |
| Callback authorization and revocation | [RecursiveCallbackAuthority](Sources/Managers/CallbackAuthority.swift) provides the recursive lock spanning authorization, the complete client callback, and revocation. |
| Ordered client delivery | [TTSNetworkManager.audioDeliveryQueue](Sources/Managers/TTSNetworkManager.swift) runs handlers outside the request-state queue. |
| Buffered PCM and audio generation | [AudioPlayerManager.bufferQueue](Sources/Managers/AudioPlayerManager.swift) serializes buffer access and seek-related node operations; engine control and published playback state belong on main. |

The [Architecture](#architecture) section describes the behavior of each subsystem. [Concurrency](#concurrency) states the ordering constraints, including lock acquisition and terminal delivery. The [test harness](tests/HARNESS.md) explains how tests own these resources.

## Source Layout

```
Sources/
  ClipboardTTSApp.swift       # app entry point, menu bar setup
  Managers/
    AudioPlayerManager.swift
    OutputDeviceMonitor.swift   # which device the engine plays through, and when that changes
    TextExtractionManager.swift
    CallbackAuthority.swift     # the lock spanning delivery authorization and revocation
    DeferredClipboardAction.swift # ownership of the menu's pending deferred clipboard read
    TTSNetworkManager.swift     # request settings, state publication, response delegate entry
    TTSNetworkManager+RequestSettings.swift # the configuration a launch resolves for one provider
    TTSNetworkManager+RequestLifecycle.swift # starting, retrying, replacing, and stopping a request, and its guarded PCM and terminal delivery
    TTSNetworkManager+Requests.swift        # endpoint and request-body construction
    TTSNetworkManager+GeminiStreaming.swift # Gemini SSE parsing and HTTP response chunks
    TTSNetworkManager+RealtimeStreaming.swift # OpenAI Realtime frames: delivery and how a request ends
    OpenAIRealtimeSpeech.swift              # the Realtime contract: endpoint, client events, server events
    RealtimeSpeechConnection.swift          # the WebSocket seam a Realtime request runs on
    TTSNetworkManager+Failures.swift        # task completion and sanitized failure text
    GeminiErrorCause.swift                  # what the body of a rejected Gemini request says went wrong
    ProviderMetadataCatalog.swift           # what each provider documents (models, voices) and the fresh-install defaults
    TTSNetworkManager+Redirects.swift       # where a started request may be redirected, and with what
    TTSNetworkManager+SessionPolicy.swift   # non-persistent URLSession policy for production requests
    EndpointTransportPolicy.swift # the HTTPS-or-loopback and same-origin rules for credential-bearing endpoints
    SpeechResponseFormatPolicy.swift # what a response must declare itself to be before it is played as PCM
    SpeechSessionCoordinator.swift # the one owner of a speech session: start, cancel, terminal event
    ServicesCoordinator.swift   # bridges the macOS Services flow into the speech-session owner
  Views/
    MenuBarView.swift
    MenuAlertPresenter.swift    # app-owned modal alerts for a menu action that refused to run
    SettingsView.swift
    SettingsSecretState.swift   # the form's keys, and recovery from a failed key read or migration
    SavedKeyRecoveryView.swift  # the Settings retries for an unread or unsecured saved key
    ModelVoiceConfigurationView.swift # the model/voice fields shared by every provider form
    SettingsActionButton.swift  # AppKit push button backing every Settings action
    SuggestionPicker.swift      # AppKit pop-up button offering a model or voice row's suggestions
    MenuSlider.swift            # AppKit slider backing the menu's position and speed controls
    MenuSpokenValues.swift      # the words the menu's sliders state to assistive technology
tests/                        # XCTest, including focused request state/race suites, shared
                              # MockURLProtocol, and OwnedDefaults (test-owned settings storage)
scripts/                      # the gates, the coverage policy, the mutation runner, their verifiers, packaging
project.yml                   # XcodeGen source of truth (*.xcodeproj is gitignored)
kokoro/compose.yaml           # optional local Kokoro-82M server for the Custom provider
kokoro/start-native.sh        # the same server run natively, on the Apple GPU
```

## Architecture

- **UI**: SwiftUI `MenuBarExtra` holds the playback controls. A separate `Window` hosts Settings, so that the dropdown keeps to play, pause, progress and speed.
  - Settings includes an endpoint test action. It also offers the read and migration retries described under Settings below. Each appears only while a saved key is still unread or unsecured.
  - An About control opens macOS's standard panel with the name of the app bundle and its marketing version. Its credits point to the bundled `LICENSE` (AGPL-3.0).
  - The panel also names the commit that `scripts/package.sh` built from, in place of the build number, which never changes. A build of any other kind calls itself a development build (`BundleAboutMetadata`).
  - SwiftUI draws its own `Button`, and from macOS 27 its `Picker` and `Slider`, without backing an `NSView`, which leaves a hosted regression no control to press and no accessibility tree to search, so Settings' actions, the suggestion pickers, and the menu's sliders render as AppKit views behind `NSViewRepresentable` (D36): every Settings action renders through [SettingsActionButton](Sources/Views/SettingsActionButton.swift) (AppKit's standard rounded push button), the model and voice suggestions through [SuggestionPicker](Sources/Views/SuggestionPicker.swift) (an `NSPopUpButton` in the row's 30-point slot), and the menu's position and speed controls through [MenuSlider](Sources/Views/MenuSlider.swift) (a continuous `NSSlider`). The strict `swiftui_self_drawn_control` lint rule refuses SwiftUI's `Picker` and `Slider` type names anywhere in `Sources/` (D37).
  - `MenuSlider` and `SuggestionPicker` each require a name for assistive technology, and a slider describes its value in words through `MenuSpokenValues`. A hosted test cannot see the accessibility labels of SwiftUI buttons and text fields, so a VoiceOver session is their check (NB54, NB60).
  - Only the user's own operation of a control reports an edit, so each Settings row's `onChange` runs once per edit. The speed slider delivers the values SwiftUI's `Slider(step: 0.1)` wrote, `0.5 + n * 0.1` in `Float` arithmetic, with a tick mark per step. A slider being dragged holds a value published mid-drag and applies the latest one when the drag ends, so the thumb stays under the pointer (`MenuSlider`'s doc comments give the mechanics).
- **Audio**: `AVAudioEngine` + `AVAudioPlayerNode` (not `AVPlayer`) so playback speed can be adjusted via `AVAudioUnitTimePitch` without altering pitch. [AudioPlayerManager](Sources/Managers/AudioPlayerManager.swift) states its queue confinement and the reasoning behind each rule below.
  - *Buffered PCM*: the serialized count of complete 16-bit PCM frames is the source of truth for buffered duration, seek boundaries, and the decision that playback has reached the end of that PCM — never a sum of per-chunk floating-point durations, and never the published duration, which lags it by a main-queue turn (`serializedBufferedDuration`). A final byte that cannot complete another frame is silently ignored once at least one frame exists (D3). Seek-related node operations and buffered-data reads share the audio-buffer queue.
  - *Automatic start*: the first playable frame of each stream starts one 0.1-second prebuffer window; later packets keep scheduling without moving its deadline. The delayed action is generation-bound, so stopping, replacing a stream, or rebuilding the format cannot restart old audio. Any stop of that stream (the menu's Pause or the stop at the buffered end) and a seek to the current end each revoke its pending start, leaving Play free to resume it and a later stream's deadline untouched. Pausing revokes only that pending start, never the stream, so PCM arriving while paused keeps buffering for Resume (`pause()`).
  - *Progress*: playback runs a repeating 0.1-second driver and stops it with the playback it reports. Each tick reads the node's rendered position and publishes it within one main-queue turn, so a position rendered before a seek is never added to the offset that seek installed; a tick that reads no position leaves the published one alone (`applyProgressTick()`).
  - *End of buffered PCM*: reaching it stops playback, and the stream's terminal record decides what may restart it (`stopAtBufferedEnd`). A stream whose request has published its terminal event stops for good and only Play restarts it. A stream still open has run dry, so its generation is suspended and its next PCM resumes the node where it stopped, rescheduling nothing and opening no second prebuffer window, with the tick discounting the node's overshoot so the position tracks the sound (`resumeAfterUnderrun()`). Only that suspension is resumable: Pause, a seek, `stop()`, and a replacing stream each release it. Seeking to the exact end stops playback while retaining audio for replay from zero, which is also what Play does on a stream suspended at that end (`play()`).
  - *Output change* (D10): the output hardware can change in two ways, and both lead to one recovery.
    - If the new device needs another format, AVFoundation stops the engine and posts `AVAudioEngineConfigurationChange`. The player observes it for its own engine only, and without an operation queue.
    - If both devices have one format, the engine's output unit moves to the new device by itself. The engine goes on running and posts nothing (T24). The player therefore listens to the unit's own report of its device ([OutputDeviceMonitor](Sources/Managers/OutputDeviceMonitor.swift)).
    - A report counts only if the running engine plays through another device than the accepted one. That is the device it started on, or the last one that it moved to (`pauseIfOutputMoved`). This passes over repeated reports, the echo of a start, and a move under an idle engine.
    - A move under speech that only Play can start is accepted and changes nothing else, so the idle engine still stops on time.
    - A new device of another format gives both signals. The engine is then stopped, so only the notification pauses the speech.
    - The unit reports about 10 ms after sound restarts on the new device, measured on macOS 27.3.1. That much speech can be heard there. The unit's earlier signal, that it stopped, does not tell a move from the player's own stops, so the player does not use it.
    - The notification is counted on the thread that delivers it, behind a lock of its own, before the hop to the main queue. AVFoundation's thread therefore never waits on the main thread or the audio-buffer queue. The count preserves several outstanding changes: a stream started after the first recovery still waits for a second.
    - A report is not counted, because it may be a repeated one. Work that stood down for it would be lost. An automatic start, an underrun resume and a seek compare the device themselves and pause at once if it moved.
    - While a recovery is outstanding, nothing starts speech unasked. A queued automatic start stands down. An underrun resume and a seek of a playing stream do not play the node either (`canPlayNode`).
    - The engine stops before its notification is posted, so `canPlayNode` asks for a running engine too. On macOS 27.3.1 the node of a stopped engine logs a warning and plays nothing. What macOS 14 to 26 do is not verified (T13).
    - Recovery pauses the session at its published position exactly as Pause would, and that is the position of a seek that came first. It revokes the pending automatic start, even before the first PCM, and any underrun resume. Speech never moves to a different output device unasked.
    - The request, its generations and the buffered PCM are kept. The engine restarts through the shared start owner, the remaining PCM is rescheduled from that position, and Play continues from there (`recoverFromEngineConfigurationChange()`).
    - If that restart fails, its error is shown. A Play that has to start a stopped engine then restarts it and reschedules from the published position. An ordinary Play on a running engine keeps the node's own schedule.
    - Automated tests state both signals through seams. One test uses Core Audio itself: it moves a silent engine to a private device and then removes that device. A switch between real devices is a check for the user ([README](README.md#manual-smoke-checks)).
  - *Idle engine* (T11): macOS keeps the Mac awake for as long as an audio engine runs, also when it plays nothing. The engine therefore runs only while speech plays or can still start without a click.
    - An open request, a pending automatic start and an underrun of an open request keep it running. A Pause, a seek to the end, a seek during an underrun, Clear Buffer and the end of the speech do not (`canStartWithoutPlay`).
    - The release waits 5 seconds, because the last sound leaves the time-pitch unit and the output device after the node has finished. Only the latest scheduled release counts, so an earlier one cannot cut later speech off (`scheduleEngineRelease()`).
    - The starts at launch, at a rate change and in the recovery from an output change still prove that audio works. Each is released the same way.
    - The next Play or session starts the engine again. After a release, Play continues from the last published position. Playback publishes it about every 0.1 second, so Play can repeat the speech since then.
    - Settings does not start an idle engine when it applies an unchanged rate. It still retries one whose last start failed.
- **Text**: [TextExtractionManager](Sources/Managers/TextExtractionManager.swift) reads through an injected, read-only pasteboard adapter. The production adapter uses `NSPasteboard.general`.
  - *Blank text* (D52): text of whitespace alone counts as no text. Any other text is returned exactly as copied.
  - *Deferred read*: the menu-bar flow deactivates the app and defers the read by 0.2 seconds before starting TTS. A Services request, Test Voice, a Clear Buffer click, a replacement or a second click can claim the pipeline inside that window.
  - *Revalidation*: the deferred action therefore checks again immediately before it reads the clipboard or changes any generation ([MenuBarView](Sources/Views/MenuBarView.swift)). It needs the complete idle condition: no stream, no retained buffer, and a startable audio graph. The request generation that it captured must also be unchanged (`TTSNetworkManager.currentRequestGeneration()`).
  - *Why the generation*: published state cannot express it. A finished request can still have accepted audio in flight. To speak then would revoke the audio that the user is about to hear.
  - *Bursts*: [DeferredClipboardAction](Sources/Managers/DeferredClipboardAction.swift) drops every attempt that a later click superseded. One burst of clicks therefore reads the pasteboard once, even when the clipboard holds nothing to speak and no request records that the pipeline changed hands.
  - *Refusals*: a click reports a clipboard without text (D52), and an OpenAI input over the limit below, through the injected `MenuAlertPresenting`. It owns both the return of the app to the foreground and the modal panel, so a test substitutes one double.
- **Network**: `URLSession` streams Custom's OpenAI-compatible raw PCM chunks directly, and OpenAI speech over a Realtime WebSocket task built from the same session (see OpenAI Realtime speech under Design Assumptions).
  - *Session policy* (D6, D21): every manager session begins from an explicit ephemeral policy with no URL cache, no cache reads, and neither cookie nor credential storage. A caller can layer only request routing (protocol classes and added headers) onto it, never replace it; production startup layers none (`productionSessionConfiguration()`, `SessionRouting`).
  - *Gemini*: requests use the documented [Generate Content streaming endpoint](https://ai.google.dev/api/generate-content), `:streamGenerateContent?alt=sse`, with `x-goog-api-key` authentication. Every request goes to Google's fixed address, whatever base URL a caller supplied. The model is encoded as one path segment, so no typed character changes the rest of the address (`geminiURL`). The request-owned parser accepts LF and CRLF Server-Sent Events, waits for a complete base64 `inlineData` event, and forwards the selected candidate's playable 16-bit PCM frames from every audio part in source order before task completion.
  - *Settings snapshots*: each task captures its provider, endpoint, credentials, request inputs, decoder, and incremental parsing state at creation; later settings changes apply only to the next request. The configuration future requests read is one value under the request-state lock, resolved at launch from stored preferences by a pure function whose fallbacks are `ProviderDefaults` (`RequestSettings.resolved`), and replaced whole by `updateSettings`, which requires the caller to name a provider; the manager never infers one from an endpoint.
  - *Whitespace*: a request uses the endpoint, model, voice and key without the spaces and line breaks around them (`RequestSettings.trimmed`). Settings shows and stores each value as typed, and the text to speak is sent as it is.
  - *Suggestions*: the manager holds no model or voice suggestions and sends no metadata request. Each list is a documented catalog; model discovery was removed on 2026-11-02 (NB50, D31), and each Settings form looks up the pure [ProviderMetadataCatalog](Sources/Managers/ProviderMetadataCatalog.swift) for the provider it renders (D38), so even the render a provider switch makes before `onChange` resynchronizes the manager offers the new provider's catalogs.
  - *Ordered, generation-authorized delivery*: a delegate callback validates and records task state under a private serial queue, then enqueues its audio on a second serial delivery queue while still holding the state lock, so PCM reaches handlers in accepted callback order. Immediately before the handler runs, the delivery queue rechecks its request generation under the state queue. A separate recursive callback-authority lock spans that recheck, the complete handler call, and generation revocation. A stop or replacement therefore cannot return while a revoked handoff could begin. Normal completion leaves already accepted audio authorized. Advancing the generation is separate from publishing request state, so a caller that must not touch the main queue can revoke delivery without queuing a `@Published` update (`revokeActiveRequest()`). Paths that need both locks acquire callback authority before request state. A fatal Gemini event advances the generation under request state before waiting for callback authority, so PCM queued earlier in that same delegate callback is also rejected ([TTSNetworkManager](Sources/Managers/TTSNetworkManager.swift)). Handlers run outside the state lock and may synchronously stop or replace their stream; a stop or replacement on another thread waits for an in-progress handler to return.
  - *Re-entrant publication*: because `@Published` notifies observers before storing a value, a request-state publication records that it is in progress, defers any replacement request an observer starts until it finishes, and applies the publications observers queued (D14) in order before it returns, each judged against the state it replaces (`publishRequestState`, `withRequestStatePublication`).
  - *Failures*: invalid configuration, encoding, HTTP, transport, empty or malformed provider-audio, and provider-declared early-stop failures publish a short, application-owned message in the menu bar; provider response bodies are never rendered, and a new request or Clear Buffer clears the message. The one exception is Gemini's documented transient server error, retried once before anything is published (see Design Assumptions).
  - Minimizing Time-To-First-Byte is a primary design goal.
- **Provider identity**: `APIKeyProvider` normalizes every persisted and direct provider string before the manager stores it, and that typed identity travels through request snapshots. Endpoint text never selects a provider: a Custom host can contain Google's hostname while still using OpenAI-compatible speech and offering no catalog, whereas only canonical Gemini uses its native request and catalog paths.
- **Settings**: API keys are generic-password Keychain items under the stable `com.clipboardtts.api-keys` service, one account per provider. [SettingsKeys](Sources/SettingsKeys.swift) owns only persisted preferences plus the three temporary plaintext names used to migrate existing installs.
  - *Migration*: a legacy value is removed only after Keychain accepts the write; a failure preserves it and presents Keychain-access guidance. If both stores contain a key, the existing Keychain value wins (`APIKeyMigrationService`).
  - *Recovery*: while a legacy value remains, Settings offers **Retry Securing Saved Keys**, the only rerun of that migration outside creating a manager. It runs against the same injected secret store and preferences startup migrated — `SettingsView.init` takes that `UserDefaults` without a default value — and which providers are pending comes from the retained legacy values themselves (`APIKeyMigrationService.pendingProviders`). While a key the store refused to read remains unread, Settings offers **Retry Reading Saved Keys**, which reads only providers still unread, never one the user has stored an edit for since, and counts an answer that no key is saved as a successful read (`SettingsSecretState.retryUnreadableSecrets()`). A secured or recovered key is adopted from that result rather than read again. The plaintext copy is gone by then: a second read failure would leave the app with no credential, and a retry would also retire its recovery action. Startup likewise reads the store only when the launch migration did not secure the selected key (`APIKeyStartupState.load`). A recovered key reaches future requests and changes no suggestion list; a provider that fails again keeps its guidance and its retry.
  - *Failure reporting*: the form shows one storage failure at a time but remembers them per provider, so resolving one names the next key still unreadable or unsaved, in provider order, a refused edit outranking that provider's older read failure ([SettingsSecretState](Sources/Views/SettingsSecretState.swift)).
  - *User edits*: saving or clearing a key, once the store confirms the write, retires that provider's plaintext copy, migration retry, menu-bar migration warning, and the form's read failure and read retry, so nothing here or on a later launch can restore a key the user replaced or withdrew (`SettingsSecretState.saveSecret`). A refused edit leaves the plaintext where it was. A startup read-failure message in the menu bar stays until the next speech request or stop clears it.
  - *Menu-bar warnings*: recovery withdraws the startup migration warning once nothing is pending, or renames it to the provider still pending, and withdraws the startup read-failure message for a recovered key — each only while it is still the message on screen, because a request that published or cleared that line since owns it (`TTSNetworkManager.updateMigrationFailureWarning`, `withdrawKeyReadFailure`). An unresolved migration stays visible in Settings either way.
- **Speech sessions**: `SpeechSessionCoordinator` is the one owner of what is speaking (D1). The menu's Speak Copied Text click, the Services flow, and Settings' Test Voice all start and cancel through it. It owns exactly what all three do identically: refuse a session while the audio graph cannot play the selected format, start a stopped engine before the session begins, open the audio generation the new session's PCM belongs to, and bind that request's audio and terminal event to it. Each entry point keeps its own policy, and the owner holds no catalog, persistence, clipboard read, or modal presentation.
  - A session is named by the audio generation `startNewStream()` returns. Replacing one takes exactly two steps because each manager revokes its own half: `startNewStream()` retires the old audio generation and its buffer, and `streamTTS` opens by revoking the old request. Cancelling the request in the owner as well would advance the request generation twice for one action, which the menu's deferred clipboard read would misread (`start(text:)`). Applying a PCM format also goes through the owner (see PCM sample rate).
  - A failed engine start and an unusable format are separate failures because they recover differently (`AudioPlayerManager.formatError`, `engineStartError`). An unsupported or unconstructible format makes the graph not ready and refuses every session until another rate is chosen. A failed start leaves the graph ready, and each later Play, automatic start, Settings format sync, or new session retries it (D11 for new speech attempts); the first success clears "Couldn't start audio playback. Try again.", and a session whose retry fails again starts no request. Where both failures are present, the format failure is shown.
- **Stream terminations**: a request delivers its client every byte of PCM and then exactly one terminal event saying whether it finished or failed. The event takes the same serial delivery queue, callback authority, and generation check as the audio, so it is ordered behind every chunk the request delivered and withdrawn once a stop or replacement owns the pipeline (`enqueueStreamTermination`). A request refused before it owns a task still terminates its session (`failRequestBeforeItStarts`); a request whose automatic retry starts does not. A fatal Gemini event terminates against the generation its own revocation advanced to. `AudioPlayerManager.finishStream` records the event on the buffer queue behind that stream's PCM and publishes it as `streamTermination`, which `stop()` clears. Cancellation is deliberately not a termination. Playback reads that record in one place — the progress tick reaching the end of buffered PCM — which is what makes an underrun recoverable and the end of a finished request final.
- **Services**: the macOS right-click "Speak Selected Text with Clipboard TTS" service posts a notification handled by [ServicesCoordinator](Sources/Managers/ServicesCoordinator.swift), which lives for the whole app lifetime (created in `ClipboardTTSApp.init`). The observer explicitly hands the whole playback-start action to the main actor, because notifications can be posted from any thread, and speaks through `SpeechSessionCoordinator`. This is deliberately *not* in `MenuBarView`: `MenuBarExtra(.window)` builds its body only when the dropdown is first opened, so a view-hosted observer would drop the service until then.

## Design Assumptions

- **OpenAI-compatible endpoints**: Local TTS engines must expose `/v1/audio/speech`. Cloud APIs that differ (e.g. Google Gemini) get dedicated payload formatters.
- **Custom provider contract**: Custom endpoints use the OpenAI-compatible speech payload. Users must configure a non-whitespace model and voice; every Custom request includes both values with `input` and PCM `response_format`. As with OpenAI, a successful response must contain at least one complete 16-bit PCM frame; otherwise the app reports a no-playable-audio failure.
  - *Key* (D51): OpenAI and Gemini authenticate every request, so one without a key fails before it connects (`missingSettingFailure`). The message does not claim that no key is saved, because a key that could not be read ends there too. Custom is exempt: a local server such as Kokoro ignores the key.
  - *Transport*: every speech endpoint that carries the saved key must use HTTPS, or plain HTTP only to a loopback literal (`localhost`, the IPv4 `127.0.0.0/8` block, or `::1`), so a local engine without a certificate stays usable while a cleartext remote endpoint is refused before a request or credential exists. This is the app's own contract, not Application Transport Security, which the app does not configure. It matches the parsed host against those literals only, so a private-network address, a name that merely resolves locally, and an ambiguous numeric or percent-encoded form are all refused, because the endpoint alone cannot say where that traffic ends up ([EndpointTransportPolicy](Sources/Managers/EndpointTransportPolicy.swift)).
  - *Redirects* (D5): because URLSession follows redirects itself, and a 307 or 308 replays the method and body, a redirect target must pass the same transport rule and also be the same origin — scheme, host, and effective port — the request was built for ([TTSNetworkManager+Redirects](Sources/Managers/TTSNetworkManager+Redirects.swift)). Transport is decided first, so a cleartext target reports the endpoint failure whose remedy the user has even when it is a foreign origin too. A permitted same-origin redirect carries exactly the credential headers its own request was given, restored from that request, which also drops a credential the response introduced: verified by loopback probe on Xcode 26.6 (CFNetwork 3860.700.1), URLSession forwards this app's `x-goog-api-key` header and the POST body across a cross-origin redirect while stripping `Authorization` from every redirect it builds, same-origin ones included. A Realtime handshake's redirect is always refused, because the origin rule recognizes only `http` and `https`, so a `wss` request names no origin a target could share.
  - *Refusals*: a refused endpoint or redirect publishes a short configuration failure that echoes neither the endpoint, the key, nor the provider-controlled target; a refused redirect reports that failure rather than the provider's redirect status. A refusal is recorded only against the speech request that owns the refused task, so a redirect of any other task, such as a Realtime handshake, cannot stop speech already streaming.
- **Failure messages** (D53): a message names what the user can change, and it never quotes provider text (`userFacingHTTPError`).
  - Status 401 and 403 point at the key, 402 at the credit of the account, and 429 at its limits. A 404 from Gemini points at the model, the only part of that address the user chooses. Any other status is reported by its number.
  - Google answers an invalid key, a rejected request and an account without billing with the same status 400 ([API errors](https://ai.google.dev/gemini-api/docs/generate-content/api-errors), read 2026-12-24). For that case alone, the app keeps the first 16 KiB of the error body and reads its documented `status` and `reason` (`GeminiErrorCause`). An error that does not end within them, or that names no known cause, leaves the generic message.
  - Every other error body is dropped unread. A Custom server documents no error shape.
- **PCM sample rate**: OpenAI and Gemini audio always uses the fixed 24,000 Hz mono Int16 format. Custom endpoints default to 24,000 Hz and may select any finite rate from 8,000 through 48,000 Hz in Settings; a valid fractional selection is preserved exactly when Settings opens or reopens.
  - *Format changes* (D2): Settings hands the session owner every rate it applies. A rate that replaces the active format discards the prior buffer before rebuilding the audio graph and ends the request filling it, both through the session owner, because both were decoded for the rate being replaced (`SpeechSessionCoordinator.applyAudioFormat`). The request is cancelled before the graph is rebuilt, and only while a logical request — its one permitted retry included — owns the pipeline; the ownership decision and the cancellation are one visit to the request-state queue, because a completion takes that queue without taking callback authority, so holding authority is not what stops it (`stopActiveSpeechRequest()`). Ownership means the request context's own generation is still current, so a fatally malformed Gemini stream, whose generation has already advanced, is not cancelled and still publishes the failure the user must see (`revokeRequestIfActive()`). An unsupported rate applies no format, an unchanged one leaves the session speaking, and a change with nothing paired to it leaves the request generation where it was, which a menu click waiting out its deferred clipboard read and a failure still on screen both depend on.
  - *Observer seams*: the manager carries two observer seams that do nothing in production — one inside that transaction, one between a retry's task being created and that retry owning the pipeline — because an invariant about what may interleave there can only be stated from inside that window (`requestObservers`).
  - *Draft and persistence*: the visible Custom draft is the authoritative requested rate for validation and retry, while persistence changes only after a successful graph update. Invalid draft edits do not replace the saved last-known-good rate, and a corrupt legacy value blocks new speech until it is corrected rather than silently decoding at 24 kHz.
- **Declared response format** (D4): every byte the player receives is read as raw little-endian 16-bit PCM, so a body that is something else plays as noise; [SpeechResponseFormatPolicy](Sources/Managers/SpeechResponseFormatPolicy.swift) decides what a response must declare before any of it is played. Both of its rules drop parameters, fold case, accept only an absent or blank header as silence, and refuse any other value that is not one media type whose type and subtype are both HTTP tokens.
  - An OpenAI-compatible or Custom body is judged by its `Content-Type`: nothing declared, any `audio/*`, `application/octet-stream`, and `binary/octet-stream` are accepted (`permitsPCMBody`). Anything else is dropped the way a non-2xx body already is, and completion publishes "The TTS endpoint returned a response that is not audio. Check the API endpoint in Settings and try again.", which quotes nothing the provider sent and is reported after an HTTP status and before a transport error (`userFacingFailure`).
  - Gemini is exempt from that rule, because `text/event-stream` is the correct declaration for its transport and its audio is declared inside each event.
- **Provider authentication**: OpenAI's Realtime handshake and Custom requests carry their saved key in `Authorization: Bearer`; native Gemini requests use the raw saved key in `x-goog-api-key`. Keys are never appended to URLs or included in app-owned errors.
- **Gemini audio**: The supported Gemini TTS models, `gemini-3.8-flash-lite-tts` (the default) and `gemini-3.8-flash-tts`, stream base64-encoded `inlineData` through Server-Sent Events. The app treats malformed/provider-error events and streams that finish without playable audio as a sanitized no-playable-audio failure; valid non-audio metadata events that declare no finish reason are ignored, and valid Gemini output is 24-kHz mono, 16-bit PCM.
  - *Part declarations*: each part's own `mimeType` decides whether its bytes are decoded. A part declaring anything but `audio/L16` or `audio/pcm` is a malformed event and takes the fatal path; a part declaring nothing, or a `mimeType` of another JSON type, is still decoded (`SpeechResponseFormatPolicy.permitsInlinePCM`). A part that cannot be read or declares a non-audio type fails its whole event, including audio parts earlier in that event; this was kept on 2026-11-02 (NB27, accepted without change).
  - *Event cap* (D13): the event parser runs while request state is held, so its cost is bounded: each received byte is searched for a line ending once, and one event may occupy at most 64 MiB before it ends, charged independently of how the stream is split; an event over the cap fails as malformed (`GeminiSSEEventParser`). The largest event Google documents is about 42 MB. Every Gemini TTS model is limited to 16,384 output tokens, billed at 25 audio tokens per second, which is 655 s of this PCM base64-encoded ([model pages](https://ai.google.dev/gemini-api/docs/models/gemini-3.8-flash-lite-tts), [pricing](https://ai.google.dev/gemini-api/docs/pricing), re-verified 2026-11-01).
  - *Live evidence*: the 3.8 models and the `gemini-3.1-flash-tts-preview` model they replace stream TTS in many events, whereas a 2.5 model typed in Settings sends that whole utterance as one event. A live probe on 2026-11-01 sent the app's request body to `:streamGenerateContent?alt=sse` for each 3.8 model and received `audio/l16; rate=24000; channels=1` parts ending in `STOP`, for a 4–5 s and a 108–121 s utterance.
- **Gemini early stop**: each decoded event records the `candidates[0].finishReason` it declares, and a completed stream whose most recently declared reason is not `STOP` publishes "The TTS service stopped early. The speech that arrived is incomplete. Please try again.", because the PCM already delivered stays playable (`truncatedResponseFailure`). It is checked after the refused-redirect, HTTP-status, malformed-stream, transport-error, and incomplete-event outcomes but before the PCM-frame check, so a truncation that arrived with no audio still explains itself. Only an explicit string reason counts; a candidate-free metadata event, an omitted field, and a non-string `finishReason` declare nothing and never erase an earlier reason (`declaresProviderTruncation`).
  - The rule exists because Google's `:streamGenerateContent?alt=sse` endpoint has an open defect for `gemini-3.1-flash-tts-preview` that truncates audio past roughly 60–70 seconds with `finishReason: OTHER` under HTTP 200 while the identical body to non-streaming `:generateContent` returns `STOP` and complete audio; a Google engineer confirmed reproduction on 2026-06-23 and the thread was still unresolved when re-checked on 2026-09-03 ([report](https://discuss.ai.google.dev/t/gemini-3-1-flash-tts-preview-streamgeneratecontent-truncates-audio-finishreason-other-past-60s-while-generatecontent-non-streaming-works/169063)). The same probe found no truncation from either 3.8 model in one long run each, which does not show the defect cannot reach them, and a saved or typed 3.1 model is still sent as configured, so the rule applies to every model.
  - The app deliberately neither chunks the request text nor moves Gemini to the non-streaming endpoint; it reports the loss instead. The bounded HTTP 500 retry below is never extended to a non-`STOP` finish reason.
- **Gemini transient failure**: Google documents that the model occasionally returns text tokens instead of audio, that the server then fails the request with HTTP 500, and that applications should retry those automatically ([limitations](https://ai.google.dev/gemini-api/docs/generate-content/speech-generation), re-verified 2026-08-17 against the Generate Content variant the app's endpoint uses). A Gemini speech request that finishes with exactly that — status 500 and no transport error — is therefore retried once, silently (`permittedRetryAttempt`).
  - The retry continues the same logical request: it replays the URL, headers, and body its first attempt sent rather than rebuilding them from edited settings, keeps the same handler and cancellation generation, and publishes no state of its own, so the menu bar stays streaming across the handoff and a stop, Clear Buffer, or replacement in that window prevents the retry from starting (`RetryAttempt`, `startRetryAttempt`). Because a 500 response is never parsed for audio, the retry cannot duplicate anything already delivered.
  - Recovery is bounded to that single extra attempt: a second 500 publishes the sanitized HTTP failure once and finishes normally. Nothing else is retried — another provider, another status, a transport error accompanying the response, a refused redirect, malformed SSE, and a stream without playable audio each publish their failure after one attempt.
- **OpenAI input limit**: the menu's **Speak Copied Text** click refuses OpenAI clipboard text longer than 4,096 characters. The retired Speech API documented that maximum for `input`, re-verified 2026-09-03 against its [create speech reference](https://developers.openai.com/api/reference/resources/audio/subresources/speech/methods/create). The Realtime API documents none, and the cap was kept on 2026-11-02 rather than raised because live trials found `gpt-realtime-2.1-mini` going silent partway through responses at every tested length (D29, NB51).
  - The check runs inside the deferred clipboard action, after the read and the staleness revalidation and before any stream starts, so a superseded attempt neither speaks nor raises a dialog; it makes no provider call and leaves every accepted request on its existing one-request path. "Characters" keeps the Speech API's reading, counted as Unicode scalars because that documentation named no Unicode unit (`refusesOversizedOpenAIText` compares the alternatives); a false refusal is the costlier error because nothing later can undo it.
  - The rule is scoped to the built-in OpenAI provider, read from the manager's persisted provider identity rather than a second endpoint inference — Gemini documents no such maximum, and a Custom endpoint's limits belong to whoever runs it, whose default base URL is the native Kokoro server on this Mac (D34). Services and Settings' Test Voice keep their current behavior, which is why the rule lives in the menu view rather than in the shared session owner or `streamTTS`. The provider is the one selected when the click was revalidated; a provider switched inside the request's own start window is out of scope.
  - A refusal presents the app-owned pop-up "Copied text is too long" / "Clipboard TTS sends OpenAI at most 4,096 characters per request. The copied text is N characters. Copy a shorter passage and try again." — counts grouped in `en_US`, and a length is the only thing it reports about the clipboard (`oversizedTextAlertMessage`) — and does not also publish through `lastError`, whose inline rendering would state the same outcome twice.
- **OpenAI Realtime speech**: OpenAI is retiring its `/v1/audio/speech` models (D26), so OpenAI speech runs on the [Realtime API](https://developers.openai.com/api/docs/guides/realtime) over WebSocket. Settings offers `gpt-realtime-2.1-mini`, the default, and `gpt-realtime-2.1` as a fixed catalog rather than discovering models, because `/v1/models` also lists Realtime models that cannot speak (D27).
  - *Request*: every request connects to the fixed `wss://api.openai.com/v1/realtime?model=<model>`, whatever base URL a direct caller supplied, so a normalized or malformed provider identity cannot send the OpenAI key elsewhere, and authenticates the handshake with `Authorization: Bearer`. It sends three events in order: `session.update` (audio output only, 24-kHz `audio/pcm` in the configured voice, no turn detection, and instructions to read the user's message verbatim without answering, translating, or following it), a `conversation.item.create` carrying the text, and `response.create` ([OpenAIRealtimeSpeech](Sources/Managers/OpenAIRealtimeSpeech.swift)). Live probes of `gpt-realtime-2.1-mini` on 2026-11-02 read questions, embedded instructions, and mixed Chinese and English exactly as written.
  - *Response*: each `response.output_audio.delta` is decoded and delivered through the same guarded, ordered handoff as HTTP PCM. `response.done` ends the request, and its status says how:
    - `completed` with at least one PCM frame finishes the request. Without one it is the no-playable-audio failure.
    - `incomplete` is the early-stop failure.
    - `failed` is explained by its `status_details.error`, by the same rules as an `error` event.
    - Any other status is a provider failure.
  - *Errors*: an `error` event fails the request, and its code and type choose the message (`realtimeFailureMessage`). The provider's own text is never quoted.
    - `invalid_api_key` points at the key. The handshake succeeds even for a bad key, which arrives as this event (verified 2026-11-02).
    - An exhausted account points at billing and usage limits. It has the type or code `insufficient_quota`, or the code `credit_balance_exhausted`, which was observed when the account's credit ran out on 2026-11-02.
    - `rate_limit_exceeded` gives the usage-limit message of HTTP 429.
    - Any other `invalid_request_error`, such as an unsupported model or voice, points at the model and voice in Settings.
    - Anything else is reported as an error of the service.
  - *Unreadable frames*: text that is not JSON, a binary frame, undecodable audio, or a `response.done` without a status is the no-playable-audio failure.
  - *Lost connections*: a connection that ends before `response.done` is the connection failure, after any audio it already delivered.
  - *Refused handshakes*: a server that answers the handshake with an HTTP status was reached, so that status chooses the message (`refusedHandshakeStatus`). A loopback probe on macOS 27.3.1 showed that the failed task keeps the status.
  - *Silence limit* (D49): `URLSession` never times out a WebSocket receive, so a connection that went silent without closing would keep its request open forever. A request that receives no frame for 30 seconds fails with the connection message, and the audio that arrived stays playable. Every frame starts the time again, so the limit does not bound a long passage (`realtimeSilenceLimit`).
  - *Lifecycle*: the request closes its own connection when it ends, and a stop or replacement closes it through the same revocation that cancels an HTTP task. It is never retried. The connection is opened by an injected factory whose production form builds the WebSocket task from the manager's session, so the ephemeral policy and any routing apply — the hosted test graph's refusing protocol fails it locally, and [MockURLProtocol](tests/MockURLProtocol.swift) claims an unscripted one — while tests script frames through [ScriptedRealtimeConnection](tests/ScriptedRealtimeConnection.swift), since a URL-loading protocol can refuse a WebSocket but not answer one ([RealtimeSpeechConnection](Sources/Managers/RealtimeSpeechConnection.swift)).
  - *Migration* (D28): on launch, a saved OpenAI model naming a `tts` speech model becomes `gpt-realtime-2.1-mini` and a saved `fable`, `nova`, or `onyx` becomes `alloy`, the voices the Realtime API rejects (`migrateRetiredOpenAISpeechSettings`).
  - **Known limitation (NB51):** in live trials on 2026-11-02, 11 of 34 `gpt-realtime-2.1-mini` responses went silent partway through while still reporting `completed`, and the app cannot detect that from the protocol; `gpt-realtime-2.1` had none in 6. Those trials used repetitive synthetic text; a follow-up on five natural-prose passages of about 2,000 characters found no silent stretch for either model, so the defect may be specific to repetitive input, though five runs cannot rule it out. The mini default stands by decision (D30).
- **Provider normalization**: An unknown persisted provider value is normalized to OpenAI and its fixed endpoint before any request is built. This fails safely instead of pairing a key with an arbitrary Custom endpoint.
- **Voice metadata**: voice selection belongs to Settings alone. The menu-bar drop-down is playback control — speak/clear, play/pause, progress, speed — and neither offers nor displays the configured voice, so the voice lives beside the model and API key that decide what it means.
  - *Catalog lookup* (D38): [ModelVoiceConfigurationView](Sources/Views/ModelVoiceConfigurationView.swift) looks up `ProviderMetadataCatalog` for the provider whose form it is on every render, so nothing is fetched, published, or refreshed, and removing the menu's picker cost no lookup. Both catalogs depend only on the provider, so a key, model, voice, or endpoint edit only applies the configuration (`syncSettings`). Custom, the only provider with an editable endpoint, has no catalog and renders no picker. Each model and voice row observes its binding once, so typing and choosing from its picker each apply an edit once.
  - *Catalog sources*: OpenAI exposes no voice-discovery endpoint, so its suggestions are the ten built-in voices the Realtime API names when it rejects one — alloy, ash, ballad, coral, echo, sage, shimmer, verse, marin, and cedar, verified 2026-11-02 — offered for every Realtime model. Gemini documents no discovery endpoint either, so `ProviderMetadataCatalog` holds the complete voice list from the official [speech-generation guide](https://ai.google.dev/gemini-api/docs/speech-generation) — 30 voices as verified on 2026-08-20 — as a single production constant. Google changing the documented set is therefore a source change: re-verify the constant against that guide's "Voice options" table, in its order, rather than adding voices from another provider or a discovery request Gemini does not offer. A Custom endpoint has no discovery contract; its voice is whatever Settings has configured. No supported provider offers voice discovery, so the app makes no voice request at all and holds no decoder for a voice response; reinstating one is a provider-contract change, not a refactor.
  - *Values outside the catalog*: a model or voice the current catalog does not list — typed by the user, or saved before the documented set changed — is kept exactly as configured and offered by that provider's picker alongside the catalog it can be corrected from, because `SuggestionPicker` shows no selected item for a value missing from its choices and normalizing the value would speak in one the user never chose (`ModelVoiceConfigurationView.pickerChoices`).

## Concurrency

Keep queue-owned request/audio buffers behind their explicit serial queues, and hand UI, AppKit, and Services work to the main actor; `@unchecked Sendable` is reserved for the URL-session delegate bridge and documented confinement invariants.

For streaming requests, accept, parse, and account for provider data while holding request-state ownership; defer only the user audio handler to the ordered delivery queue. Completion must never be able to clear request state ahead of an accepted final Gemini event. Handlers must not run under the request-state queue, because they are allowed to synchronously stop or replace their stream. A request's terminal event takes that same queue, authority, and generation check, so it is ordered behind every byte of PCM that request delivered and is withdrawn rather than delivered once something else owns the pipeline.

## Coverage Gate

[check-coverage.sh](scripts/check-coverage.sh) enforces this policy, and its header and policy comments state each rule's reason; [README](README.md#test) shows how to run it.

- *Population* (D7, D16): every Swift source the app compiles is gated application logic. Exclusions are named symbol by symbol rather than by directory, so moving a file cannot change whether it is measured.
- *Two verdicts* (D48): each gated source must reach 90% on its own, and so must all of them together. No file can hide behind the others.
- *Fail closed*: measured coverage that falls short exits 1, and a report that cannot support a verdict exits 2. Before any percentage is compared, the report must measure exactly the sources on disk — every one present, none counted that no longer exists, none counted twice, each with at least one executable line — and every excluded symbol must be found in the source that names it. A report the script cannot read, in any of the shapes it checks, also exits 2. The comparison is exact integer arithmetic, and the percentage shown is truncated rather than rounded onto a threshold it did not reach.
- *Sources without executable lines*: such a source is named by no coverage record, or by one carrying none, and either is accepted, so it is listed in the script with its reason; [Sources/SettingsKeys.swift](Sources/SettingsKeys.swift), which declares nothing but `UserDefaults` key names, is the only one. A listing whose source has gained executable lines, or left the repository, is refused.
- *Exclusions*: an exclusion matches its symbol by substring, so the closures the compiler emits inside it are excluded with it; both of its counts leave the ratio, and an entry that matches nothing in its own source fails the gate. A source carrying an exclusion must have its function records sum to its own two counts, so subtraction is exact; no other source's function records are read.
- *Excluded adapters*: four platform adapters are excluded, 79 executable lines in all. A test that ran one would drive something that the test process must not touch.
    - `AppKitMenuAlertPresenter.presentAlert(title:message:)` activates the app and runs a modal `NSAlert` that nothing in a test would dismiss. `MenuBarView` builds the alert's copy, and tests assert it there.
    - `StandardAboutPanelPresenter.showAbout(applicationName:applicationVersion:build:)` orders AppKit's standard About panel to the front. Tests assert the panel's options in `StandardAboutPanelPresenter.aboutPanelOptions`.
    - `KeychainSecretStore`'s four members reach the developer's real Keychain, which the test rules forbid. Tests assert the account names in `APIKeyProvider`.
    - `GeneralPasteboardReader.string(forType:)` reads the developer's real pasteboard, which the test rules forbid. Tests assert the text and the empty-text rule in `TextExtractionManager`, through an injected reader that answers only for the types it holds.
    - Each adapter carries an end-to-end smoke check, listed under README's [manual smoke checks](README.md#manual-smoke-checks), to run by hand when the exclusion changes (D17).

## Accepted Decisions

This section records the user's accepted decisions with their rationale and the tasks that they affect. The task rules say how a decision is [recorded and superseded](tasks/README.md#record-decisions). Decisions made before 2026-11-16 were recorded in the former single plan file, which their wording calls TODO.

### Accepted user decisions — 2026-09-06

| ID | Decision | Applies to |
|---|---|---|
| D1 | Introduce one speech-session coordinator incrementally before fixing underruns. It owns start/cancel, the selected audio format, and ordered completion. | NB19, B2, NB9 |
| D2 | Applying a changed live PCM format clears the buffer and cancels its paired network request. Do not defer the change until the next session. | NB9 |
| D3 | Discard a trailing partial PCM byte silently when complete frames exist. Empty and single-byte responses still fail. | NB2 |
| D4 | OpenAI-compatible endpoints may omit Content-Type or use a generic type; reject explicitly unsupported formats. Validate Gemini's native PCM declaration. | NB1 |
| D5 | Refuse cross-origin credential-bearing redirects. Preserve credentials deliberately only on permitted same-origin redirects, subject to the transport rule. | NB4 |
| D6 | Use an explicit ephemeral policy with no persistent cache, shared cookie store, or credential store. | NB5 |
| D7 | Expand the 85% aggregate coverage gate to application logic outside Managers, with narrow documented platform UI/integration exceptions. | NB16 |
| D8 | Remove the unused clipboard-presence console messages. | NB24 |
| D9 | Keep AGENTS concise and principle-based, the review skill procedural, and TODO focused on future work with its own maintenance rules. This separates stable working policy from review operations and evolving plans. | Documentation ownership |

### Accepted user decisions — 2026-09-17

| ID | Decision | Applies to |
|---|---|---|
| D10 | An audio configuration change pauses the session at its position: restart the engine on the new output, keep the buffer and the running request, and cancel any pending automatic start or underrun resume. Play resumes from that position. Speech never moves to a different output device unasked. | NB11 |
| D11 | A new speech attempt (menu, Services, Test Voice) retries starting a stopped engine instead of silently refusing. Success clears the stale failure and starts speech; failure keeps "Couldn't start audio playback. Try again." visible and starts no request. | NB11 |

### Accepted user decisions — 2026-09-18

| ID | Decision | Applies to |
|---|---|---|
| D12 | Raise `ClipboardTTSApp`'s deployment target to macOS 14, the version the gates actually exercise, rather than keep a macOS 13 claim evidenced only by manual smoke checks. macOS 13 support is dropped. | NB29 |
| D13 | Cap one Gemini SSE event at 64 MiB before it ends, and fail a stream that exceeds it on the existing no-playable-audio path. The largest documented event is about 42 MB, which leaves roughly 50% headroom. That figure comes from each Gemini TTS model's 16,384-token output limit at the 25 audio tokens per second Google bills, as 24-kHz 16-bit mono PCM, base64-encoded. | NB6 |
| D14 | A request-state publication that an observer triggers while another publication is still running takes effect as soon as the outermost one finishes, in order and in the same main-queue turn, instead of inside it or on a later main-queue turn. State is then correct when the outer call returns, and main-queue work queued earlier cannot see a stopped request still marked as streaming. | NB8 |

### Accepted user decisions — 2026-09-20

| ID | Decision | Applies to |
|---|---|---|
| D15 | Superseded by D48. Expanding the gate must not weaken the floor it already has. `Sources/Managers/` keeps its own 85% verdict beside the new 85% verdict over all gated application logic, because a single combined aggregate would let Managers fall to roughly 78% before the combined number dipped, absorbed by the high-coverage views. | NB16 |
| D16 | Exclusions name symbols, not files or directories. Moving production code so that an exclusion could cover a whole file is refused: the adapters share their files with real logic, and per-function coverage records make the narrower arithmetic exact. | NB16 |
| D17 | Each exclusion's end-to-end smoke check is written down and run by the user rather than by the agent, and TODO records until then that the agent has not performed it. | NB16 |

### Accepted user decisions — 2026-09-21

| ID | Decision | Applies to |
|---|---|---|
| D18 | NB20 lands as two independent extractions with a commit and gates each: the pure provider catalogs and the OpenAI-compatible discovery contract first, then the manager's resolved request configuration. | NB20 |
| D19 | Superseded by D38. The static catalogs keep being published through the guarded metadata token path. The provider identity each published list carries is what lets a Settings form refuse the previous provider's list on the render before `onChange` resynchronizes the manager, so moving that protection into the form is not part of NB20. | NB20 |
| D20 | NB21 is accepted without change. Both layers it names carry behavior with no cheaper owner at this baseline, and replacing the hosted control presses with command-level tests would need its own boundary. | NB21 |

### Accepted user decisions — 2026-09-24

| ID | Decision | Applies to |
|---|---|---|
| D21 | `TTSNetworkManager` always builds its session from `productionSessionConfiguration()`, and a caller may inject only a routing layer applied on top of it, in place of a whole session configuration. Tests route through that layer, so every mock-routed test runs on the production policy, and startup built for a hosted test run passes a layer that fails every request locally. This supersedes NB26's shape, the `.productionDefault` token and `.provided` mode, because no test then needs a way to reach an unrouted manager; it trades a test-only parameter in production code for one session policy under test and the fix NB31 needs. | NB31, NB26 |

### Accepted user decisions — 2026-09-27

| ID | Decision | Applies to |
|---|---|---|
| D22 | Implement S3 and S4 alongside the mutation runner's open findings, one task per commit in this order: S3, NB39, NB40, NB41, NB34, S4. S3 goes first because it reshapes the acquisition-to-report structure NB39's restoration case tests, and S4 goes last so its case names cover the cases the others add. | S3, S4, NB39, NB40, NB41, NB34 |
| D23 | A failed run's named failures include the tests Xcode's `Failing tests:` summary names, so a test that crashes, exits, or exceeds an enabled execution allowance reads as `KILLED` by that test. `FAILED-UNNAMED` remains only for a finished failure that names no test at all, and it becomes unjudged (exit 1) instead of a verdict. The reading is verified against real Xcode 27.0 logs before it lands. | NB34 |

### Accepted user decisions — 2026-10-13

| ID | Decision | Applies to |
|---|---|---|
| D24 | Mutants that weaken network routing in tests may run through `run-mutants.py` when every request the selected tests issue targets a loopback literal and the main agent has inspected the spec and its selectors before the run. This is a standing approval of that isolation, replacing per-task approvals: the 2026-10-12 approval was given for NB31 alone, and NB46 had reused it without asking. Removing the test factory's mock routing stays excluded, because it would unroute every network suite, and those suites send to non-loopback mock hosts. | NB31, NB46, NB49, later routing work |

### Accepted user decisions — 2026-10-27

| ID | Decision | Applies to |
|---|---|---|
| D25 | Keep D8's removal by a strict SwiftLint rule that refuses a free `print`, `debugPrint` or `NSLog` call in `Sources/`, leaving `Tests/` free to print. No test can observe a reinstated print, because stdout is shared with the test runner, so the guard is lint rather than XCTest. | NB24 |

### Accepted user decisions — 2026-11-02

| ID | Decision | Applies to |
|---|---|---|
| D26 | Migrate the OpenAI provider from the retiring `/v1/audio/speech` models (`tts-1`, `tts-1-hd`, and the dated `gpt-4o-mini-tts` snapshots, reported retiring 2027-01-06) to the Realtime API over WebSocket, with `gpt-realtime-2.1-mini` as the default. Custom keeps the OpenAI-compatible HTTP speech contract, because local engines such as Kokoro-FastAPI do not speak Realtime. | OpenAI Realtime migration |
| D27 | Offer a fixed OpenAI model catalog, `gpt-realtime-2.1-mini` then `gpt-realtime-2.1`, instead of `/v1/models` discovery, whose list also names Realtime models that cannot speak. | OpenAI Realtime migration, NB50 |
| D28 | Keep `alloy` as the OpenAI default voice. On launch, rewrite a saved `fable`, `nova`, or `onyx` (rejected by the Realtime API) to `alloy`, and a saved model naming a `tts` speech model to the default Realtime model; keep every other saved value, including a model the catalog does not list. | OpenAI Realtime migration |
| D29 | Keep the 4,096-character OpenAI clipboard cap, reworded as the app's own cap. This supersedes the same day's choice to raise it: live trials then showed `gpt-realtime-2.1-mini` going silent partway through responses at every tested length (NB51), so no evidence supports a higher cap. | OpenAI Realtime migration, NB51 |
| D30 | Keep `gpt-realtime-2.1-mini` as the default despite NB51, documenting the silent-gap defect as a known limitation, with `gpt-realtime-2.1` selectable in Settings. | NB51 |
| D31 | Remove model discovery rather than offer it to Custom endpoints: after D27 no Settings path reached it. Settings' suggestion lists are now the providers' fixed catalogs, and a key edit refreshes nothing. | NB50 |

### Accepted user decisions — 2026-11-03

| ID | Decision | Applies to |
|---|---|---|
| D32 | The app does not support Intel Macs; it is distributed for Apple silicon only. | NB57 |
| D33 | Superseded by D35. Settings saves an API key with a Save button instead of on every keystroke. | NB59 |
| D35 | Supersedes D33: Settings keeps saving an API key on every keystroke, because that leaves the user no decision to make and therefore nothing to be confused about. A Save button would raise whether an unsaved draft reaches requests and what an unsaved field shows after Settings closes. | NB59 |
| D34 | Custom's default endpoint is the native Kokoro server on the Apple GPU, `127.0.0.1:8881`, replacing the OpenAI speech fallback. | N13, S6 |

### Accepted user decisions — 2026-11-14

| ID | Decision | Applies to |
|---|---|---|
| D36 | B5 takes direction (a): Settings' model and voice suggestion pickers and the menu's position and speed sliders render through `NSViewRepresentable` wrappers over `NSPopUpButton` and `NSSlider`, and SwiftUI's `Picker` and `Slider` are no longer used there. The user asked for the approach recommended for macOS 27 and later and for execution to start. The recommendation's reasoning: a representable's AppKit view is part of the hosting view's tree by construction, so hosted tests depend only on views the app owns. macOS 27 showed that whether SwiftUI backs its own controls with AppKit is an implementation detail that changes between releases. The scratch probes found no public in-process route to SwiftUI's self-drawn controls (subviews, accessibility children, navigation order, and hit tests all return only the host). Direction (b) would leave the form's wiring (which provider's catalog a section renders, and whether a picker writes its binding) with no automated check. The accepted cost is production code for two control types and AppKit's drawing of these controls in place of SwiftUI's. | B5, NB62 |
| D37 | Guard D36 with a strict SwiftLint rule that refuses SwiftUI's `Picker` and `Slider` type names in `Sources/`, so a picker or slider is built from `SuggestionPicker` or `MenuSlider`, which hosted tests can see. The user chose this over an accessibility-driven UI-test target, after the main agent explained that the menu test's lookup cannot see a SwiftUI `Picker` on macOS 27. | NB63 |

These choices do not need to be asked again. Validate exact implementation details against the repository and version-appropriate APIs. Raise a newly discovered material trade-off before changing the boundary; do not reinterpret an accepted decision silently.

### Accepted user decisions — 2026-11-15

| ID | Decision | Applies to |
|---|---|---|
| D38 | Supersedes D19: Settings reads each provider's model and voice suggestions straight from `ProviderMetadataCatalog` for the provider the form renders, and the token-based path that publishes the catalogs through `TTSNetworkManager` is removed. Request-generation and speech callback-authority guards stay. The user accepted this when choosing S5 for grouped execution. The main agent's reasoning, given before that choice: D19 kept the token path because each published list named its provider, which let a form refuse the previous provider's list on the render before `onChange`; a form that names its own catalog by its own provider can never hold another provider's list, so that protection no longer needs the manager. | S5 |

### Accepted user decisions — 2026-11-16

| ID | Decision | Applies to |
|---|---|---|
| D39 | A strict SwiftLint rule, not an accepted surviving mutant, keeps a `KeychainSecretStore` default from returning once NB56 removes the two initializer defaults, because a reinstated default passes every test. The user chose it from the two options NB56 recorded, on the main agent's recommendation that it matches the existing settings-store rule. | NB56 |
| D40 | The repository mirrors the structure and the governance files of the reference project, with local adaptations. Tasks live under `tasks/`, with one file for each open task and for each completion record. DESIGN owns the product requirements and the accepted decisions, STYLE.md owns documentation style, and TESTING.md owns the test conventions. This supersedes D9's rule that TODO holds its own maintenance rules, and the document-ownership deviation of the [2026-10-12 governance sync](tasks/closed/governance-sync-2026-10-12.md). | Documentation ownership |
| D41 | New tasks take IDs `T1`, `T2` and so on from one counter, and an ad-hoc completion record takes the next `T` ID. Existing `B`, `NB`, `N` and `S` IDs are never renamed, because commit messages and completion records refer to them. A class prefix would freeze a classification that can change, and the priority line already carries it. | Task IDs |
| D42 | Superseded by D47. The documentation check, the review snapshot and the reviewer dispatch run from a checkout of the shared tools repository beside this one, at `../agent-workflow-common`. The repository holds no copy of them, because the project is developed on this machine only. That repository tests the tools, and they run on the Python that macOS provides. This supersedes the 2026-10-12 governance sync's choice of a manual snapshot contract. | Shared tools |

### Accepted user decisions — 2026-11-17

| ID | Decision | Applies to |
|---|---|---|
| D43 | The governance files neither require nor recommend subagents for implementation. The user cited current Anthropic guidance, which discourages the explicit use of subagents. | AGENTS, grouped task execution skill |
| D44 | If no automated test can observe an invariant, a recorded manual check is a valid substitute for its mutation evidence. | NB54, NB60, later work |
| D45 | Governance files should not be overly specific or restrictive. If a rule becomes too specific or too restrictive, consider its removal before a new constraint. | Governance files |
| D46 | Baseline evidence may be reused while no build input or test input has changed. A documentation-only commit does not make a baseline stale. This relaxes the same-revision rule. | Validation |

### Accepted user decisions — 2026-12-24

| ID | Decision | Applies to |
|---|---|---|
| D47 | The project installs tagged releases of `agent-workflow-common`, starting with `v5.6.1`, and commits the synced copy. WORKFLOW.md owns the shared rules, and AGENTS.md holds only the project's own. This supersedes D42, and D40 where a document changed its owner. The layout follows the release: the tests and their conventions live in `tests/`, and the scripts live in `scripts/`. Two stricter rules of the [2026-10-12 governance sync](tasks/closed/governance-sync-2026-10-12.md) stay in AGENTS.md: mutation evidence for each changed invariant, and the user's disposition of findings. | T9 |
| D48 | The coverage threshold is the 90% that the shared workflow recommends, for each gated source and for all of them together. This supersedes D15 and the 85% of D7. The separate floor for `Sources/Managers/` goes, because a floor for each file already stops the high-coverage views from hiding a regression in a manager. | T9 |
| D49 | An OpenAI Realtime request that receives no frame for 30 seconds fails with the connection message. The user chose the length. | T12 |
| D50 | The user accepted three proposals of the 2026-12-24 review. NB51 (silent realtime responses) closes without change. S10 (verifier size) narrows to parallel cases, so no verifier case is retired. The test-harness design and the reference of the mutation runner move out of DESIGN and README, to where test work and mutation work read them. | NB51, S10, T14 |
| D51 | A request to OpenAI or Gemini without a key fails before it connects, and the message points at Settings. Custom stays exempt. | T3 |
| D52 | A Speak Copied Text click over a clipboard without text shows a pop-up. A line in the menu would go unseen, because the click has already closed the menu. | T2 |
| D53 | To tell a bad Gemini key from a rejected request, the app reads a bounded part of the error body of HTTP 400. It never shows the provider's text. | T4 |
| D54 | The hardened runtime (T8) waits. It needs the user's own checks that the Keychain, audio and the Services item still work. | T8 |
| D55 | The main agent may fix a Non-blocking finding or a Nit without asking, if the fix stays inside the accepted boundary of the task. It reports each such fix, and the user decides every other disposition. This replaces the stricter rule on findings that D47 kept. The rule on mutation evidence stays. | AGENTS.md |

### Constraints that remain in force

- Preserve the [product requirements](#product-requirements): the fixed menu icon, Settings-only voice selection, two-click behavior of Clear Buffer and Speak, and the clipboard-only refusals of missing text and of an OpenAI input that is too long.
- Preserve DESIGN's immutable request snapshots, ordered generation-authorized callbacks, synchronous cancellation authority, and single bounded Gemini HTTP 500 retry. Completion cannot overtake accepted PCM; published isStreaming is not an end-of-stream signal.
- Preserve the 0.1-second initial prebuffer, 0.2-second deferred clipboard policy, exact-end seek/replay, and finite Custom sample rates from 8000 through 48000, including fractions.
- Tests state settings through storage they own (`makeOwnedDefaults`), never the developer's preferences. Do not reintroduce snapshot/clear/restore of the app's own domain, and do not seed real preferences to prove that tests avoid them; a scratch checkout alone does not isolate macOS preferences.
