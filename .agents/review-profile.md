# Review Profile

This file names the review focus areas and the scratch-copy safety rules of this project. The [review skill](skills/adversarial-review/SKILL.md) tells the reviewer to read it. It is local to this project, and a sync never touches it.

## Focus areas

- Actor isolation and lifetimes.
- The ordering of callbacks, and cancellation.
- Shared macOS state, such as preferences, the Keychain, the pasteboard and the audio engine.
- Lifecycle assumptions about AppKit and SwiftUI.
- Credentials: where a request may send a key, and what an error message shows.
- Tests that can pass for the wrong reason, or that reach state they do not own.

## Risk appetite

Classify findings against realistic use of this project:

- A finding is Blocking only if realistic use can lose or misplay speech, leak a credential, break a public interface or certify the wrong work.
- A finding that needs an unusual environment outside this project's documented assumptions is at most Non-blocking.
- A visible failure that stops clearly and succeeds on a retry after a fix is at most Non-blocking.

## Scratch-copy safety

- A scratch copy does not isolate settings, services or host data. The safety rules of [AGENTS.md](../AGENTS.md#safety) apply to every scratch run.
- An invalid endpoint, a synthetic credential or a temporary configuration does not prevent a network attempt or an access to macOS state.
- Preserve the test-owned startup, defaults, secret stores, pasteboard readers, network routing, audio scheduling and teardown. [DESIGN Test Harness](../DESIGN.md#test-harness) describes them.
- [README Isolation](../README.md#isolation) prohibits a mutant that weakens test isolation, and it states the disposition. Do not replace that disposition with ad hoc guards in the scratch copy.

## Scratch runner

`scripts/run-mutants.py` is the scratch runner for Swift. [README Mutation Testing](../README.md#mutation-testing) owns its procedure.

- Run the copy of the runner that the reviewer worktree holds, from that worktree. It tests the repository that it lies in.
- Keep the output directory outside every worktree and every disposable parent copy.
- Inspect `results.json` and the named failure in each mutant's log. Exit status 0 alone does not mean that every mutant was killed.
- Retain the exact spec, the recorded `HEAD` and digests, and the results of the control and the mutants.
- The coverage gate and the mutation runner have their own verifiers. Mutate each script against its verifier in a scratch copy, by the [manual procedure](skills/adversarial-review/references/scratch-testing.md#run-mutants-by-hand).
- A direct run of the built XCTest bundle has different scheduling. Do not use one to bypass the runner or the gates.
