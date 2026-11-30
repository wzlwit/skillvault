# ADR: Harness Structure and Records

- Status: Accepted
- Date: 2026-11-30 (consolidates decisions from 2026-09-15 to 2026-10-15)
- Decision owner: Zhaolong Wang
- Scope: Harness topics, runtime, storage, records, tasks, worker limits, failures, and schedules.

## Context

The harness coordinates development, tests, review, monitoring, and decisions for one project through
shared task and run state, attended or on a schedule. Each record needs one owner, each run must stay
inspectable, and no schedule or worker can widen its own permissions.

## Decisions

### 1. Seven topics and a hidden runtime

The topics are `harness-setup`, `harness-dev`, `harness-write`, `harness-review`, `harness-decide`,
`harness-monitor`, and `harness-schedule`; `/hn-<x>` is only chat shorthand. The hidden
`harness-runtime` bundle holds the scripts, the
[runtime guide](../../../skills/planning/harness-runtime/references/runtime.md), and the review
models. It installs beside the topics in the same scope. Reason: hosts often show only skill names,
so each separate intent keeps its own topic.

### 2. Reusable baseline

The baseline is a shared coordinator, one executor for development, tests, and fixes, independent
read-only review, and `now` (switch at a checkpoint) or `next` (queue only). One project run lock
serializes all runs. Before a second agent or schedule for the same purpose, ask **Reuse (singleton)
or New?**; no answer changes nothing. Every entrypoint, tick, and worker applies `/rules apply` and
project instructions, passed explicitly to each worker. Per-project settings are raised only when
work needs them (Configuration When Needed in the
[harness plan](../2026-09-15-harness-command-and-record-contracts.md)). Reason: one coordinator and
lock prevent competing writers, and a worker inherits no parent context.

### 3. Root and storage

Root is the existing parent folder of `.harness_sv/`, which holds all harness-owned files; an explicit
destination overrides only its own output. `/harness-setup root <path>` selects Root, and later
actions reuse it without a new prompt. A Root change offers to move an initialized harness, with Move
as the default, and invalid paths never fall back. Moving documentation never moves `.harness_sv`.
Tasks select a registered Git repository by its `R-*` reference, so the controller can be a plain
folder. Reason: an explicit location stops writes to an incidental folder.

### 4. Creating a harness

Creation installs missing declared dependencies by exact name without a prompt per skill, reads plans
and architecture decision records (ADRs), and offers grilling. It keeps one Harness Context section of
links in the project's agent instructions, never runs the host's `/init`, and starts no work or
schedule. Reason: one approval covers the declared set, and status stays on the board.

### 5. Declarative layout and conversion

New controllers use layout 2. `config/` holds one editable file per domain; commands and direct edits
change the same file, and the runtime validates the set in memory at the next operation, so a running
operation keeps its snapshot. `runtime/` holds state and locks, `board/` generated views, and
`history/` monthly reports. `/harness-setup` alone, or a Root move, offers in-place conversion of an
old layout and asks once; old layouts stay runnable until then. Conversion refuses active work,
collisions, and real links (symbolic links and junctions, not cloud-synced folders), and keeps
identities, queues, pauses, reports, and cadence. Custom adapters stay unchanged, so convert only
after no adapter writes old paths. Reason: one authority per domain prevents edits to a wrong copy,
and custom files need review.

### 6. Records

`runtime/state.json` holds tasks, references, queues, runs, and safety state. The board holds
generated CSV views, never edited as queues: `current-<project-slug>.csv`, `history.csv`, and
`references.csv`. Runs write Markdown reports under `history/YYYY-MM/`, and rows link them; past
results come from there, not a status dashboard. The view name comes once from the Root folder and is
saved as `currentFileName`; older configurations keep `current.csv`, only an explicit Board rename
changes it, and filtered views exist only on request. `/harness-decide` owns `decisions.csv`: short
rows that link ADRs, where a changed choice adds a superseding row. Reason: CSV stays filterable, and
Markdown holds the evidence.

### 7. Task identity, completion, and follow-ups

Tasks match by source, scope, and repository reference after meaning-preserving normalization
([task intake](../../../skills/planning/harness-dev/references/task.md)). Intake starts no work, and
timer pickup needs an explicit grant, Low risk, and Queued status. Completed means tests and required
reviews passed in the assigned workspace, with a report, not committed or deployed. A revised
requirement on a completed task creates a linked follow-up that inherits no risk, eligibility, or
verdict, reuses the saved workspace in the same repository, and protects its ancestors' evidence while
open. A source revision alone creates nothing. Reason: the earlier outcome stays intact, and unmerged
work stays the base.

### 8. Worker allowances and permissions

Missing allowances, including `null`, `None`, and `Max`, come from the session, then its parent, then
the strongest verified profile or the CLI's native `auto` routing; explicit project values win. No cap
is invented, explicit caps are never raised, and a cap the CLI refuses blocks the run. Workers keep
native credentials and tools, with no added allow-all, and return one JSON object; `Idle` proves
nothing. Before a script runs, reuse approvals and request missing command-scoped permission. An
attended session can do the same work with agent tools under the same limits but never repeats a
denial; ticks never ask. Reason: fixed flags and budgets blocked real work, and a denial stays a
denial.

### 9. Failures, pauses, and recovery

Limits and failure handling are separate objects in `config/policy.json`
([limits](../../../skills/planning/harness-setup/references/limits.md),
[failure policy](../../../skills/planning/harness-setup/references/fallback.md)); a change asks once and
never clears a pause. Pause and stop apply at once, and resume starts nothing. A timeout pauses its
target, a restriction mismatch stops the project, and an interrupted run waits for
`Recover -ConfirmStopped`. Nothing fails over, retries an agent, or requeues by itself. A stopped claim
that held only reads is removed by the next run; one that held a write stays until the owner confirms
the worker stopped. Reason: a failed write can leave partial changes, but a stopped read leaves
nothing.

### 10. Auto status verification

Discovery checks status with a read-only worker on the CLI's model `auto`, not Max. Evidence-backed
already-fixed or stale outcomes update local tasks when revisions, ownership, and task records are
unchanged; unproven status stays unverified, and source closure or age never completes work. Reason:
development still double-checks, and terminal outcomes need their own evidence.

### 11. Schedules and history retention

One current-user Windows task, the heartbeat, dispatches the project, PR, refresh, and maintenance
schedules ([scheduler contract](../../../skills/planning/harness-schedule/references/scheduler.md)).
It runs signed in, with no elevation or machine wake, never overlaps a job or intersecting roots, and
never asks, invents work, or clears pauses. The baseline is `1d`; shorter enabled jobs, or 30 minutes
while a worker result is pending, shorten it, and an earlier deadline wins. A job that waits only
behind a running job rechecks every 2 minutes. `/harness-setup clean` owns run-history cleanup and
retention: 90 days and 5,000 completed entries per harness by default, with evidence protected.
Opt-in maintenance runs it in a Saturday 08:30-09:00 window, and `/harness-schedule clean` handles only
stale schedules. Reason: fewer idle wakes without late jobs, and one cleanup implementation.

## Alternatives Not Chosen

- Separate development and fix runners: separate state duplicates work.
- A worker that reviews its own changes: it gives no independent check.
- Per-workflow task stores, or a second editable configuration: records get competing owners.
- Silent conversion at creation: custom adapters and boards need review.
- `todo-<project>.csv`, or one board per source: the view holds more than queued work.
- Fuzzy matching, or reopening completed tasks: both lose identities or recorded evidence.
- A fixed default credit cap: one number does not fit every project or CLI version.
- Claim expiry by age: age cannot prove that a worker stopped.
- A fixed 30-minute or daily heartbeat: too many wakes, or late jobs.

## Consequences

- These contracts authorize no worker, schedule, remote write, commit, push, or deployment, and
  installing skills creates no live state or timer.
- The runtime is a single-machine coordinator, not a sandbox: unattended workers need a restricted
  account.
- Consumers get the board path from the runtime; workers get filtered rows, not whole CSV files.

## References

- [Setup topic](../../../skills/planning/harness-setup/SKILL.md), [Root guide](../../../skills/planning/harness-setup/references/root.md), and [discovery contract](../../../skills/planning/harness-monitor/references/discovery.md)
- [Topic structure](../2026-09-16-topic-skill-refactor.md) and [AGENTS.md](../../../AGENTS.md)
- [Command Conventions](./2026-11-30-command-conventions-adr.md), [Installation and Refresh](./2026-11-30-installation-and-refresh-adr.md), [Review and Development Loop](./2026-11-30-review-and-development-loop-adr.md), and [Monitoring](./2026-11-30-monitoring-adr.md)
