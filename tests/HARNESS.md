# Test harness

This file owns the design of the support that tests share: how it isolates, owns and synchronizes state. [README.md](README.md) owns the conventions for writing a test, and [AGENTS.md](../AGENTS.md#tests) owns the rules that both apply. The doc comments of the helpers named below carry the detailed reasoning. `Dnn` points to the [accepted decisions](../DESIGN.md#accepted-decisions).

## Hosted startup

XCTest launches the hosted macOS app before it runs any `setUp()`. `ClipboardTTSApp.init` therefore detects that host and builds a separate dependency graph:

- The graph holds a fresh process-private defaults suite, an `InMemorySecretStore`, and a manager whose session routes through `RefusingURLProtocol`. That protocol claims every request and fails it locally with a URL-loading error.
- The startup manager reads and migrates only that owned state. It cannot read, migrate, delete or block on the installed app's settings or Keychain.
- Nothing that the graph is asked to speak can leave the machine. This includes a Services notification posted to the process-wide center.
- [SettingsView](../Sources/Views/SettingsView.swift) binds each of its `@AppStorage` properties to the domain that it is handed. The window that the graph opens therefore shows and writes that private domain.

Production startup uses `UserDefaults.standard` and `KeychainSecretStore`, and it layers no routing onto its session. `AppStartupDependencies.make` is the supported injection seam for regressions:

- Its hosted-test branch always refuses requests. Only the routing of the production branch is injectable, and startup regressions pass a marked refusing routing there. No test therefore builds an unrouted session.
- Regressions read the production choice from `AppStartupDependencies.productionSessionRouting`, which `make` takes as the default of that argument. That default argument is the one routing choice that no test observes.
- No test holds the graph that `ClipboardTTSApp.init` itself builds. The startup regressions call the same automatic branch, not that instance.

These rules apply to startup and its regressions:

- Every initializer reached from the startup graph must receive the selected defaults explicitly. A default parameter on a downstream migration or manager is not sufficient isolation.
- Startup regressions must exercise the automatic hosted branch as well as the injected branches.
- They seed conspicuous values into an owned store that stands in for a developer installation. They then prove that the automatic graph uses neither that store nor `UserDefaults.standard`, that it selects an `InMemorySecretStore`, and that the values are unchanged. The last check compares the domain by identity and does not read it.
- Do not test a Keychain regression by running a Keychain-backed hosted startup, because the expected failure can block on macOS. The baseline must prove instead that startup selects the in-memory store.

## Settings storage

The unit-test bundle is hosted inside the app, so `UserDefaults.standard` in a test is the real app's defaults domain. No test reads or writes it.

- Every regression that states a setting creates its own storage with `makeOwnedDefaults` ([OwnedDefaults.swift](OwnedDefaults.swift)). It hands that storage to the manager, the hosted form or the migration under test, so there is nothing to clear or restore.
- `TestNetworkFactory.makeManager` gives each manager fresh owned storage unless the caller passes its own. That is how a test that drives both a manager and a hosted form puts them in one domain.
- Defaults that a regression seeds must live in memory (`InMemoryDefaults`). `cfprefsd` writes a `UserDefaults(suiteName:)` suite back into `~/Library/Preferences`. The automatic hosted branch keeps the production fresh suite, which creates no file because nothing writes through it.
- A test-owned `UserDefaults` subclass must keep its values out of the app's own domain as well as off disk.
- No regression asserts this by listing the developer's preferences directory, because reading that state is the access that owned storage removes. The proof is that owned storage reads back exactly what its owner set and nothing else. A separately owned store shows that one owner's seed reaches no other.

A behavioral assertion passes whichever domain the code under test was given. A call site that injected the process domain would therefore pass its own assertions, and only two isolation tests name the domain, by identity. Three guards cover that gap, in descending order of strength:

- **The compiler.** No settings API in `Sources` defaults to `.standard`, and no initializer defaults its secret store to `KeychainSecretStore`. `AppStartupDependencies.make` is the single composition root that names either, so code that omits a store fails to compile.
- **`InMemoryDefaults`.** It overrides the three primitive accessors. It also owns the inherited half of `UserDefaults` that its private superclass suite does not redirect.
  - The aggregate view, the process-wide registration and volatile domains, forced values, and any member that takes a domain name each answer for its owner.
  - It announces its changes through KVO, because `@AppStorage` observes its store that way. A hosted form therefore sees writes made from outside it, including those of `HostedSettings.selectProvider`.
- **Lint** ([.swiftlint.yml](../.swiftlint.yml)). These rules are regexes, so treat them as guards against a habit and not as a proof:
  - `process_default_settings_store` refuses the named routes into that domain, from `Sources/` and `tests/` alike. They are `UserDefaults.standard` in any spelling, the `defaults:` shorthand, the construction of a `UserDefaults`, `NSUserDefaultsController` and `CFPreferences`.
  - `AppStartupDependencies.make` carries the only two disables of that rule in `Sources/`, so it is the single place where production names the domain. The isolation suite carries line-scoped disables for the probes that compare that domain by identity.
  - `test_owned_settings_storage` refuses a test-local `@AppStorage`. It also refuses a `UserDefaults` subclass whose superclass is built against the default search list.
  - `keychain_secret_store` refuses the name `KeychainSecretStore` in either directory outside its own declaration. The composition root, with one disable, is therefore the only place that reaches the developer's Keychain.

## Network routing and lifecycle

Network tests must create managers and sessions through `TestNetworkFactory`. It routes every request through `MockURLProtocol` with an immutable identifier for each test. There are two exceptions:

- `sendOneRoutedRequestLeavingNoCompletion` ([QuiescentRequest.swift](QuiescentRequest.swift)) builds a session of its own, because only a session's creator chooses the queue that its completion runs on. It records a failure and creates no session for a configuration whose first protocol class is one of the system's own or does not claim the request.
- [RealtimeSpeechConnectionTests](RealtimeSpeechConnectionTests.swift) builds an unrouted session on the production policy, because a URL-loading protocol can refuse a WebSocket but cannot answer one. The user approved this on 2026-11-02.
  - Its server runs in the test on the `127.0.0.1` literal, and the task names that literal. Nothing leaves the machine even if the configuration were wrong.
  - The server ([LoopbackWebSocketServer.swift](LoopbackWebSocketServer.swift)) reports itself stopped only once its listener and every accepted connection have reported cancellation and no receive is outstanding. It cancels, without arming, a connection accepted after stopping begins.
  - [LoopbackWebSocketServerTests](LoopbackWebSocketServerTests.swift) proves this with a Network.framework client of its own on the same literal, which builds no `URLSession`.

A manager always builds its session from `productionSessionConfiguration()`. Its required `routing:` argument can only layer protocol classes and headers onto that policy, so every factory manager runs on the production policy. The policy test reads that policy from a mock-routed manager's own session. Production startup is the only construction that passes no routing, and two guards keep it so:

- A manager's `session` is read-only outside the type.
- The `test_routed_network_manager` lint rule refuses a manager built in `tests/` anywhere but in the factory's own file. It also refuses an `AppStartupDependencies.make` that does not name a non-nil `productionSessionRouting:`.
- `TTSNetworkManager.sessionConfiguration(routing: nil)`, which builds no session, stays legal. Like the settings rules, the lint rule guards a habit, and `.swiftlint.yml` lists the matched spellings and the known gaps.

An installed protocol class does not remove the system's own HTTP loader. A request that no installed protocol claims still loads normally, as a loopback probe on macOS 26.7.1 showed on 2026-10-12. `MockURLProtocol` and `RefusingURLProtocol` therefore each claim every request.

The factory drops the silence checks of a Realtime request unless a test holds them, because a check that ran on its real delay would outlive the test.

`MockURLProtocolTestCase` owns the network lifecycle ([TestNetworkSupport.swift](TestNetworkSupport.swift), [MockURLProtocolScope.swift](MockURLProtocolScope.swift)):

- It serializes mock-network tests, and it clears the installed response handler in setup and teardown.
- It fails a test that has an undeclared request without a handler. An explicitly declared unhandled request fails locally with a URL-loading error.
- The factory claims the construction of a manager before its initialization can read settings. A scope therefore cannot close while the migration of legacy keys is still running.

A test gives way to the next only after four things: its sessions are invalidated, its protocol loads are drained, its managers have finished initialization, and the audio-delivery queues that the factory owns are drained.

- **Shutdown.** The scope first revokes the pending delivery generation of each factory manager, and then drains every registered delivery queue. Revocation runs in two halves:
  - The half that waits for a client handler in flight runs off the thread that tears down, under the shutdown deadline. If it cannot release an owner inside that deadline, it reports a non-quiescent scope and does not block, and the recovery path finishes it.
  - The second half runs on the thread that tears down. It advances the generation again, so that the publications that the first half queued are stale.
  - If that thread is main, the second half also reads and restores the owner's main-queue-confined terminal state. That is what lets a test assert `lastError` after quiescence.
- **Timeout recovery.** It runs off-main, so revocation must not wait synchronously for the main queue. It neither reads nor restores terminal state, and it revokes through the non-publishing `revokeActiveRequest()`, not through `stopStreaming()`.
  - Recovery is bounded, because it holds the mock-test gate closed while it waits for whatever the deadline gave up on.
  - A scope that it cannot revoke inside that bound stays registered, and the run ends immediately with that scope's identifier. Otherwise the gate would open to a test that inherits a live callback owner.
- **The scope registry.** Its `NSCondition` remains the sole primitive for mutual exclusion, waiting and broadcasting. The `OSAllocatedUnfairLock` box exists only for strict concurrency, and it is entered only while the condition is held. A shutdown step must therefore keep taking the condition.
- [MockURLProtocolScopeState.swift](MockURLProtocolScopeState.swift) holds the shape of a scope and its quiescence rule. That is why those types are internal and not file-private.

The players that those queues deliver to are owned separately, each by its [AudioPlayerOwner](AudioPlayerOwner.swift). XCTest runs the owner's teardown block before `tearDown()`. Anything that a delivery hands a player after that is counted by its owner and is not seen by the test.

Clipboard tests inject `FakePasteboardReader`, and they never modify the user's shared pasteboard.

## Terminal-state assertions

Network-state tests wait for an explicit signal that orders the assertion after the behavior that it checks. Examples are the published terminal state (`lastError` and `isStreaming`) and a mock-protocol event. Install an observation before you release any action that can complete the request. Do not use elapsed-time polling to infer that an asynchronous request completed.

The helpers in [TerminalStateAssertion.swift](TerminalStateAssertion.swift) enforce the rest:

- A successful terminal-state assertion must also observe an active request. Every terminal-state assertion must observe a publication caused after its action started, because Combine replays the manager's current state on subscription.
- The helper first drains the main queue, so that a publication that an earlier request had already queued lands in the replayed value. If that drain cannot complete within the timeout, the helper fails and does not proceed.
- Call the helper from the main thread. It fails an off-main call site instead of racing.
- Pass the state-changing event to the helper's action, and do not perform it beforehand. A configuration or encoding failure published synchronously during the action still qualifies, so a failure need not pass through `isStreaming == true`.
- That boundary covers state that already exists or is already queued when the assertion starts. The generation-ownership tests cover a still-live earlier request that publishes concurrently with the action.
- `awaitTerminalState` returns the same outcome without failing the test. That is how a negative regression proves that a value from before the action cannot settle. A violated precondition still fails the test, and it returns `false` too.

Suggestion lists need no such signal. They are synchronous catalog lookups, so a hosted test reads the pickers that a settled form renders.

## Ordering and cross-thread state

- Concurrency tests use a controllable serial delivery queue and semaphores to force the order of completion, handler and callback deterministically.
- Use distinct PCM chunks when you assert order, because byte totals alone cannot reveal reordering.
- State that a callback on another thread writes and the test body reads belongs in [LockedValue](LockedValue.swift), not in an `NSLock` declared beside a `var`. Take a read-modify-write whose result decides the callback's next step in one `withValue`, so that it stays a single critical section.
- A Services test that posts from a background queue must exercise the production main-action executor and observe the action on main. It must not supply an executor that performs the hop itself.

A test that calls into the code under test from another queue must establish quiescence unconditionally after its bounded wait:

- If the test owns that queue, use a serial queue and a trailing `sync {}` barrier.
- If the code under test chose the queue, as a manager's WebSocket connection does, use a gate that is closed after the wait. Each callback holds the gate's lock while it decides, records and fulfils (`receiveOnceLeavingNoCallback` in [QuiescentRequest.swift](QuiescentRequest.swift)).
- Fulfilment is not quiescence. An expired wait leaves the dispatched work runnable. That work is then free to record failures after the expectation window closed, and to write results that the assertions are already reading.

A test that proves that a helper fails must scope its `XCTExpectFailure` with the `issueMatcher` of `XCTExpectedFailure.Options`, because the unfiltered form accepts any later issue from any thread. A match on the expected diagnostic couples the test to that wording. That trade-off is intended, because a rewording then fails the test instead of silently accepting something else.

## Hosted views

A view value alone runs no lifecycle action and installs no storage, so it exercises a different state identity from the production window. A test must therefore host the view in `NSHostingView` and lay it out in each of these cases:

- It verifies a SwiftUI `.onAppear` action or an `NSViewRepresentable` control.
- It reaches any lifecycle-managed `@State` or `@StateObject`.

These rules apply to the host:

- Do not wrap it in an `NSWindow`, because AppKit window teardown can outlive the test and crash the hosted process.
- Release the hosting view and drain one main-queue turn before `MockURLProtocolTestCase` invalidates its session. Deferred Settings observers then cannot create work after their test scope closes.

[HostedSettings.swift](HostedSettings.swift) owns that lifecycle for Settings, and its tests drive the form through it. It and the shared model and voice host are `@MainActor`, as is every test method that uses either. `NSHostingView` and the AppKit controls that they build are isolated to the main actor. The honest boundary is that isolation, not an escape at each call site.

- In a windowless host, SwiftUI backs its text fields with AppKit controls but draws its buttons and list rows itself. From macOS 27 it draws its pickers and sliders itself as well.
  - The app therefore renders the ones that it tests through representables (`SettingsActionButton`, `SuggestionPicker` and `MenuSlider`), whose AppKit views a hosted test reads and drives directly.
  - A window would not change this. Scratch probes found no public in-process route to SwiftUI's self-drawn controls.
- A test chooses a suggestion with the pop-up menu's `performActionForItem(at:)`. It moves a slider by setting its value and sending its action, as each step of AppKit's tracking does.
- A real drag cannot be reproduced without a window. The drag bracket in `mouseDown(with:)` is therefore checked by hand, while the deferral that it drives has tests.
- A test reaches an action by clicking its `SettingsActionButton`. For an action that the form renders conditionally, it proves the absence by asking the host whether it renders that title.
- A test selects a provider by writing the `@AppStorage` key of the sidebar list into the store that the form was mounted with. That is why [HostedSettings](HostedSettings.swift) keeps that store.
- A test delivers a text edit by assigning `stringValue` and posting `controlTextDidChange` to the SwiftUI coordinator that owns the field.
- A field is addressed by its position among the form's fields, and every edit states the text that it expects to find there. A reordered form then fails by name instead of silently editing a different field.
- Opening Settings sends no request, because every suggestion list is a local catalog (D31). A hosted test that must prove that no speech request started can therefore treat any request as a failure.
- A suggestion control is read back as the choices that it offers together with the choice that it displays. That is how a test proves that a rendered picker's selection is one of its own tags.
- The shared model and voice fields have a host of their own (`HostedModelVoiceFields`).
  - A provider switch renders them once before `onChange` resynchronizes the manager. SwiftUI commits no AppKit state for that render, so a hosted form cannot be read in it.
  - The fields take nothing from the manager, only the provider that they are given. Rendering them directly for a provider therefore states the choices that this render offers.

## Audio players and menu tests

Every `AudioPlayerManager` that a test builds comes from `makeOwnedAudioPlayer` ([AudioPlayerOwner.swift](AudioPlayerOwner.swift)). The `test_owned_audio_player` lint rule refuses any other construction in `tests/`. The player's `AudioPlayerOwner` does the following:

- It holds the 0.1-second automatic-playback start, and it keeps the progress timer off every run loop, unless the test injects its own scheduler. It drops the release of an idle engine unless a test holds it.
- It wraps the schedulers and observers that can create work after the test, which are the automatic start, the progress timer and the three audio observers.
- It registers its teardown as the player is built, so the teardown runs however the test ends.
- The teardown stops the player, whose `bufferQueue.sync` is the audio-queue barrier. It then drops every held start without running it, drains the main queue, and only then closes.
- A buffer, processing or publication callback after that is counted in the owner's ledger and reaches nothing of the test's.
- It holds the player weakly, so a lifetime test can still prove that a player is released.

Audio-manager tests wait for the manager's explicit hook for audio-queue processing or for state publication, or they assert directly where the operation is synchronous.

- Progress-tick tests state the rendered position that the manager reads. They keep its progress timer out of every run loop, so they fire that timer where they want a tick. They hold the prebuffer's deferred start until they release it themselves.
- They must assert the queued callback before they run it. Do not use a sleep or a real deadline as a synchronization boundary. This keeps tests of packet order, cancellation and delayed starts deterministic.

Menu tests that must own when the deferred clipboard read runs inject a `DeferredClipboardAction` scheduler. They assert the delay that it was asked for and do not wait it out.

- They also inject a `MenuAlertPresenting` recorder. No test may take the production presenter, which activates the app and runs a modal panel that nothing in a test would dismiss. `makeMenu` therefore defaults to the recorder, and `MenuBarView` itself declares no default.
- A menu test that must prove that exactly one request started counts the manager's request generation, drained until it settles. It does not count mock-handler invocations, for two reasons. A duplicate request can replace the first before its handler runs, and a start deferred during publication is queued onto the main queue again.
- `AppKitMenuAlertPresenter` is one of the production adapters that the suite never executes. The [coverage gate](../DESIGN.md#coverage-gate) lists them. What the alert would show is asserted where the message is built, in `MenuBarView`.
