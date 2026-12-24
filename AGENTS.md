This file owns the working principles of this project and the standards that every change must meet.

- All agents MUST read [WORKFLOW.md](WORKFLOW.md), and follow it, this file and the user's explicit instructions.
- Platform instructions with a higher priority prevail.
- The capitalized requirement words, such as MUST and MAY, have the meanings that BCP 14 (RFC 2119 and RFC 8174) defines.

# This Project

The sections below add what is specific to this project. Each one is a heading, so other documents can link to it, such as `AGENTS.md#safety`.

## Environment

- The repository assumes macOS with the toolchain that [README Requirements](README.md#requirements) names.
- If a restriction of the harness prevents a required validation, report it. Do not weaken the check.
- A host check is a check that needs the running app, hardware, VoiceOver or a live provider. No automated test or gate performs it. Older documents call it a manual check.

## Documents

[DESIGN.md](DESIGN.md) owns the product requirements, the architecture, the concurrency rules and the user's accepted decisions.

- [README.md](README.md) owns the procedures to install, build, test, run mutants, package and operate.
- [tests/HARNESS.md](tests/HARNESS.md) owns the design of the support that tests share. Read it before you write or change a test.
- [project-reviews.md](project-reviews.md) owns the provenance of the review findings and of the task IDs. It is a historical record.
- New or changed non-test Swift declarations use documentation comments (`///`) as their docstrings.
- A new task takes the next unused `T` number. The IDs with the prefix `B`, `NB`, `N` or `S` predate this rule and are never renamed ([D41](DESIGN.md#accepted-decisions)).

## Public interfaces

- The menu, Settings and the macOS Services item.
- The clipboard contract, and the persisted preferences and Keychain items.
- The requests that the app sends to each provider, and the audio sessions that play the responses.

## Gates

`scripts/run-gates.sh` adds these gates to the default script:

- `scripts/verify-coverage-gate.py` verifies the coverage policy against synthetic reports.
- `scripts/verify-package.py` verifies that `scripts/package.sh` refuses an unsound app, with stand-in builds.
- A Debug build of the app runs strict SwiftLint and complete strict concurrency, with signing disabled. A source warning fails it.
- `scripts/check-coverage.sh` runs the tests and owns the coverage policy. It excludes only the platform symbols that it lists with their reasons, and each threshold is the shared 90%.

These rules also apply:

- A baseline MAY be reused while no build input or test input has changed, in the same environment. Record its provenance.
- A change to `scripts/run-mutants.py` also passes `scripts/verify-mutation-runner.py`, which the gates leave out.
- Do not commit generated Xcode project files.

## Tests

- No test accesses `NSPasteboard.general`, the developer's Keychain, the developer's real preferences or a speech provider. This holds even for a temporary access.
- Tests use test-owned state throughout hosted startup, the managers and SwiftUI persistence.
- Each added or changed invariant needs mutation evidence, not only a high-impact one. The mutants cover a revert, a plausible regression and an over-restriction, where each applies. Explain each category that does not apply.
- If no automated test can observe an invariant, a recorded host check is a valid substitute.

## Review

The user works with Claude Code and with Codex as the main harness. Every formal review uses Codex.

- Under Codex, the main agent starts the reviewer as a Codex subagent.
- Under Claude Code, `.agents/tools/dispatch.py` runs the Codex CLI without its sandbox, on the user's Mac. The user accepted that on 2026-09-24.
- The main agent MAY fix a Non-blocking finding or a Nit without asking, if the fix stays inside the accepted boundary of the task. It reports each such fix.
- The user decides every other disposition, such as a deferral or an acceptance without change.

## Safety

- Never point a development run or a test run at the developer's real preferences, Keychain or pasteboard.
- `.env` holds local secrets. It is git-ignored. Never read it, commit it or record its values.

Each run against a live provider, such as OpenAI or Gemini, needs the user's explicit authorization. This includes a manual smoke check.

- A live run spends the user's credit, and the authorization covers the stated runs only.
- Record no keys, no copied text and no returned audio.
- Keep hardware checks and live-provider checks separate from the automated tests.
