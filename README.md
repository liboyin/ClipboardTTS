# Clipboard TTS App

<img src="Sources/Assets.xcassets/AppIcon.appiconset/icon_256x256@2x.png" width="256" height="256" alt="Clipboard TTS app icon">

Native macOS menu bar app (Swift/SwiftUI, macOS 14+) that reads clipboard text aloud through OpenAI's Realtime API, an OpenAI-compatible TTS endpoint, or Google Gemini's own streaming speech endpoint. No external Swift dependencies; uses only Apple frameworks (AVAudioEngine, URLSession, NSPasteboard).

[DESIGN.md](DESIGN.md) describes the product requirements, the architecture and the design assumptions. [tests/README.md](tests/README.md) describes how tests are written, and [tests/HARNESS.md](tests/HARNESS.md) the support that they share. [tasks/](tasks/) holds the open tasks and the completion records.

## Requirements

- A Mac with Apple silicon running macOS 14 or later, and Xcode. The app is distributed for Apple silicon only and does not run on Intel Macs.
- The Python that macOS provides, which runs the scripts and the [shared tools](.agents/README.md). They need no package.
- `xcodegen` and `swiftlint` are user-managed. The app does not install or modify them. Every app build runs `swiftlint --strict` over `Sources` and `tests` and fails if SwiftLint is not on `PATH` or in Homebrew's `/opt/homebrew/bin` or `/usr/local/bin`.

## First use

To build your own copy, install the tools in [Requirements](#requirements), then run these commands from this repository:

```sh
scripts/package.sh
```

1. Move `build/package/Build/Products/Release/ClipboardTTS.app` to `/Applications`. If you received a packaged copy, move that app instead and follow the first-run instructions supplied by [package.sh](scripts/package.sh).
2. Launch ClipboardTTS from `/Applications` and open its menu-bar icon; it has no Dock icon.
3. Click the gear button to open **Settings** and select a provider in the sidebar. For OpenAI or Gemini, enter your API key and choose a model and voice. For Custom, configure your server's full speech URL, model, voice, key if required, and PCM sample rate; [Local Kokoro Server](#local-kokoro-server) gives a local setup.
4. Click **Test Voice** to check the configuration. Then copy text, open the menu-bar icon, and click **Speak Copied Text**. If the button says **Clear Buffer**, click it first to discard the previous speech, then click **Speak Copied Text**.

See [DESIGN](DESIGN.md#product-requirements) for playback behavior and provider-specific limits, and [Packaging](#packaging) to enable the selected-text service.

## Build

Regenerate Xcode project after editing `project.yml` or adding/removing source or test files, so Xcode discovers the current file set:
```
xcodegen generate
```

Build:
```
xcodebuild -project ClipboardTTSApp.xcodeproj -scheme ClipboardTTSApp -configuration Debug build
```

Both targets remain in Swift 5 language mode, and `project.yml` enables complete strict-concurrency checking for each of them. The setting sits on each target rather than on a command, so anything that builds a target checks it. An incremental build reports only the file batches that it recompiled. The [gates](#test) treat a source warning as an error, so they do not have that gap.

The `ClipboardTTSApp` target builds `ClipboardTTS.app`; its target, scheme, Swift module, and bundle identifier keep the `ClipboardTTSApp` name, so saved preferences and Keychain items carry over.

The app and its unit-test bundle both have a macOS 14 deployment target. Tests run on the host macOS version; a gate run on macOS 27.2.1 does not demonstrate runtime compatibility with macOS 14. [N12](tasks/closed/N12.md) records the `vtool` inspection of Xcode 27.2's XCTest libraries at revision `69e5e29` on Darwin 25.6.0: their minimum is macOS 14.

The generated project has one `ClipboardTTSApp` scheme, whose test action runs that bundle, so the coverage script selects it and the current host architecture explicitly to avoid a multiple-destination warning. Xcode 27.2 invokes AppIntents metadata extraction for both targets even though neither links AppIntents; its “Metadata extraction skipped, no AppIntents.framework dependency found” warning is benign tool metadata, not a source warning. Do not suppress compiler or lint diagnostics to hide it.

## Test

Run every gate:
```
scripts/run-gates.sh
```

The script is the one gate command, and [AGENTS](AGENTS.md#gates) names what it adds to the shared default. It regenerates the Xcode project, and it keeps its derived data in `build/`. The first gate that fails stops it.

To run the tests and the coverage check alone, run `scripts/check-coverage.sh` after `xcodegen generate`. It requires 90% line coverage of each gated source and of all of them together. It exits 1 when measured coverage falls short and 2 when the report cannot support a verdict. [DESIGN](DESIGN.md#coverage-gate) describes the measured population, the excluded symbols, and why.

The script also checks an existing result bundle, or an extracted xccov report whose path ends in `.json`. `scripts/verify-coverage-gate.py` uses the second form to drive the policy over synthetic reports, with no build and no network.

For focused XCTest runs, use the generated `ClipboardTTSApp` scheme with `-destination "platform=macOS,arch=$(uname -m)"`; its test action runs `ClipboardTTSAppTests`.

### Manual Smoke Checks

Each symbol the coverage gate excludes carries an end-to-end check to run by hand when its exclusion changes:

- **Menu alert** (`AppKitMenuAlertPresenter`): Copy an image and click **Speak Copied Text**, and confirm that the app comes to the front with an alert that the clipboard holds no text. With OpenAI selected, copy more than 4,096 characters and speak them from the menu, and confirm that the alert names the limit and the length of the text. The menu is the only path that presents these alerts.
- **About panel** (`StandardAboutPanelPresenter`): Open Settings and click **About Clipboard TTS** in the sidebar footer, and confirm the panel shows the application's name, its version, and in brackets the commit that `scripts/package.sh` printed.
- **Audio output** (no excluded symbol, but no test switches real devices): Start a long passage. Plug in headphones while it speaks, and confirm that speech pauses and that Play continues from the same place. Press Play, unplug them while it speaks, and confirm that nothing more is read on the speakers. Run this check before a release that changes the audio code.
- **Pasteboard** (`GeneralPasteboardReader`): Copy a short text, open the menu and click **Speak Copied Text**, and confirm that the app speaks that text.
- **Keychain** (`KeychainSecretStore`): Save an API key in Settings, quit, relaunch and confirm the key is still there, then clear that field, quit, relaunch and confirm it is gone — clearing a key is what reaches `deleteSecret`, which is excluded alongside the read and the write.

Those checks have not been run by the agent that introduced the exclusions; they are recorded as outstanding in [TODO](tasks/TODO.md#shared-constraints).

## Shared Workflow

The repository holds a copy of a release of `agent-workflow-common`: [WORKFLOW.md](WORKFLOW.md), the skills and the tools in `.agents/tools/`. `agent-workflow.json` records the release and this project's settings. [.agents/README.md](.agents/README.md) describes each tool and how to install a later release.

## Mutation Testing

### Isolation

The runner adds no isolation of its own.

- A mutant that weakens the tests' own [isolation](tests/HARNESS.md) must not run through the runner as it stands. That isolation is the hosted startup graph, the secret store, the preference domain and network routing.
- Record that category as not applicable for that reason, unless the user approves an isolation for it.
- For network routing, D24 in [DESIGN](DESIGN.md#accepted-decisions) approves one. Every request that the selected tests issue targets a loopback literal, and the main agent inspects the spec and its selectors first.

### Run mutations

Mutation evidence for code under XCTest runs through `scripts/run-mutants.py SPEC.json --out DIR`, where `DIR` lies outside the repository. The spec names exact text replacements. For example:

```json
{
  "tests": ["ClipboardTTSAppTests/SomeSuite"],
  "mutants": [
    {"name": "revert-guard", "edits": [
      {"path": "Sources/X.swift", "old": "exact text", "new": "replacement"}
    ]}
  ]
}
```

- `scripts/run-mutants.py --help` owns the reference: the spec, what a run tests, interrupts and deadlines, the verdicts, the exit codes and `results.json`.
- Exit 0 means that every mutant received a verdict, not that every mutant was killed. Read `results.json` and each mutant's log.
- `--jobs 4` runs the mutants over four copies at the same time, each with a control of its own. The merged `results.json` counts only if every selected mutant was judged once.
- `--evidence FILE` writes a new file with the diff and one failure of each mutant, in the form that a completion record holds. Read each failure before you accept the kill.

### Verifying the runner

`scripts/verify-mutation-runner.py` verifies the runner without Xcode, in about half a minute. Run it whenever the runner changes. Its `--help` lists the options, and its module docstring describes the cases and what their cleanup guarantees.

Tooling scripts are mutated against their own verifiers, not through this XCTest runner.

## Local Kokoro Server

`kokoro/compose.yaml` runs [Kokoro-FastAPI](https://github.com/remsky/Kokoro-FastAPI) v0.9.0, an OpenAI-compatible server for the Kokoro-82M v1.0 model, as a Custom provider on this Mac. The image is pinned by digest and already contains the model weights and voices, so after the first pull (about 3 GB) it needs no network. Docker on macOS cannot use the Apple GPU, so the model runs on the CPU. The port is published on `127.0.0.1` only, because the server has no authentication. Its log level is `INFO`, so `docker logs` shows each text chunk's token count and first 50 characters, which is copied text, kept until the 1 MB log cap rotates it out; `API_LOG_LEVEL: WARNING` keeps copied text out of the logs.

```
docker compose -f kokoro/compose.yaml up -d   # start; it restarts with Docker until brought down
docker compose -f kokoro/compose.yaml down    # stop and remove the container
```

Then select Custom in Settings:

| Field | Value |
|---|---|
| Base URL | `http://127.0.0.1:8880/v1/audio/speech` (the full speech URL, which the app posts to as written) |
| Model | `kokoro` |
| Voice | a voice ID such as `af_heart`; the first letter selects the language (`a` American English, `b` British English). `curl http://127.0.0.1:8880/v1/audio/voices` lists all of them. |
| API Key | anything, including empty; the server ignores it |
| PCM Sample Rate (Hz) | 24000 |

The server streams by default and labels its PCM `audio/pcm`, which the declared-format rule accepts. It streams one text chunk at a time, and the compose file lowers `TARGET_MAX_TOKENS` from 250 to 100 (with `TARGET_MIN_TOKENS` at 75), so a chunk is about one or two sentences and the first audio of a long passage arrives in about 3 s rather than 6 s on CPU. An unknown voice is answered with HTTP 400, which the app reports as an HTTP failure.

### Native on macOS

`kokoro/start-native.sh` runs the same Kokoro-FastAPI v0.9.0 directly on macOS, where PyTorch can use the Apple GPU (MPS). It needs a one-time checkout beside this repository, built with [uv](https://docs.astral.sh/uv/) from upstream's own lock file, which installs into the checkout's `.venv` with a uv-managed Python 3.12 — the version the Docker image uses — and leaves any other Python environment alone. The download script verifies the weights against upstream's pinned SHA-256 values.

```
git clone --branch v0.9.0 --depth 1 https://github.com/remsky/Kokoro-FastAPI.git ~/Code/Kokoro-FastAPI
cd ~/Code/Kokoro-FastAPI
uv sync --frozen --extra cpu --python 3.12   # macOS PyTorch builds include MPS despite the extra's name
.venv/bin/python docker/scripts/download_model.py --output api/src/models/v1_0
```

Return to your ClipboardTTS checkout before starting the server (adjust the path if you cloned it elsewhere):

```sh
cd ~/Code/ClipboardTTS
kokoro/start-native.sh         # Apple GPU; Ctrl-C stops it
kokoro/start-native.sh --cpu   # CPU only
```

It listens on `127.0.0.1:8881`, so it can run beside the Docker service. Its speech URL, `http://127.0.0.1:8881/v1/audio/speech`, is Custom's default Base URL until another is typed; the Settings values above otherwise apply unchanged. `KOKORO_FASTAPI_DIR` and `KOKORO_PORT` override the checkout location and port; the loopback host is fixed. It applies the compose file's chunk sizing and `INFO` log level, so the terminal shows copied text the same way `docker logs` does, and skips the Hugging Face update check. The first start after setup took about 54 s; later starts take about 8 s on the GPU and 7 s on the CPU. The startup banner says "warmed up on cuda" whatever the device; the `Loading Kokoro model on mps` log line is the reliable one.

Measured on 2026-10-29 on an Apple M2 with 16 GB, macOS 26.7.1, upstream commit `404d122`, with ClipboardTTS-shaped requests to each server in turn after one warm-up request, using text that server process had not spoken before (repeating a text makes the GPU look faster than it is, 0.31 s rather than about 1 s for a short sentence):

| Server | First audio, one sentence (6 runs) | First audio, 860–950 characters (3 runs) | Whole passage, about 50 s of audio |
|---|---|---|---|
| Docker, CPU | 1.07–1.10 s (3 runs of one repeated sentence) | 2.1–3.9 s | 17.6–18.3 s |
| Native, CPU | 0.54–0.87 s | 0.96–1.9 s | 8.5–10.2 s |
| Native, Apple GPU | 0.86–1.3 s | 0.72–1.2 s | 4.6–5.3 s |

Running natively removes most of Docker's latency. The GPU halves generation time and gave the steadiest first audio on long passages, but a sentence the GPU process has not seen before costs it a little more than the CPU; both stay well ahead of playback. These are a few runs on one machine, not a benchmark.

## Packaging

To distribute locally without an Apple Developer Program account (ad-hoc signed, not notarized), run `scripts/package.sh`. It builds from an empty `build/package/` and writes `build/package/ClipboardTTS.zip`. The archive appears only after the app inside it has passed these checks:

- It has the version of `project.yml`.
- It names the commit of the checkout. The About panel shows that commit, and adds `modified` if the checkout held other changes.
- It holds no coverage instrumentation.
- Its signature is valid.

`scripts/verify-package.py` verifies these checks with stand-in builds, and the gates run it.

The script names no destination, so `xcodebuild` builds for the first one it matches, which on an Apple silicon Mac is `arm64` alone. Package on Apple silicon, because the app is distributed for it only.

The right-click service stays out of the Services menu until it is enabled once in System Settings → Keyboard → Keyboard Shortcuts… → Services → Text → "Speak Selected Text with Clipboard TTS". An app already open when it is enabled may need relaunching before its context menu lists it.
