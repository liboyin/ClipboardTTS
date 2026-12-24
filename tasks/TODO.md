# TODO — Open work

This file holds the recommended order, the constraints that several tasks share, the index of open tasks and the index of deferred findings. [README.md](README.md) owns how tasks are recorded, bounded and closed.

- Read [AGENTS.md](../AGENTS.md), [DESIGN.md](../DESIGN.md) and the relevant operating instructions in the [project README](../README.md) before you accept an implementation task.
- A recorded task is not permission to combine unrelated changes or to redesign the app.
- For a group of related tasks, use the [grouped task execution skill](../.agents/skills/grouped-task-execution/SKILL.md).

Until 2026-11-16, one plan file held all of this content. Its other parts moved as follows:

- The accepted decisions and the constraints that remain in force are in [DESIGN.md](../DESIGN.md#accepted-decisions).
- The provenance of the review findings, the history of the task IDs and the legacy task mapping are in [project-reviews.md](../project-reviews.md).
- The outcome of each closed task is the Outcome line of its record in [closed/](closed/).

## Recommended order

No Blocking finding of a review is open, and no Nit is open. No open task is bounded for implementation.

- T24 (speech moves to another output) breaks an accepted decision (D10) in the released app. Do it first.
- T8 comes from the [2026-11-17 review](../project-reviews.md#full-project-review--2026-11-17). The user deferred T8 (D54).

## Shared constraints

**Integration.**

- Supplement an integration change with checks across entry points: playback, cancellation, switching of provider and format, failure and recovery, and settings isolation.
- Static analysis gives additional evidence. So does Thread Sanitizer, where it is relevant and supported. Clean output is not proof of race freedom.

**Manual checks.**

- The user runs the [manual smoke checks](../README.md#manual-smoke-checks) of the symbols that the coverage gate excludes (D17). No agent has performed them.
- A change of the recovery from an output change needs the user's check with real devices. The first such check, on 2026-12-25, found T24.

## Open tasks

- [T24](open/T24.md) — High. Speech goes on at a new audio output when both devices have the same format.
- [T8](open/T8.md) — Non-blocking proposal, deferred by the user. The packaged app is signed without the hardened runtime.

## Deferred findings

None.
