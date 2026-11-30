# ADR: Monitoring

- Status: Accepted
- Date: 2026-11-30 (consolidates decisions from 2026-09-15 to 2026-10-15)
- Decision owner: Zhaolong Wang
- Scope: How `harness-monitor` finds work and health problems, turns them into tasks, and follows
  them up without starting development.

## Context

Work appears in backlogs and documents, and health problems appear in metrics. Status, age, and
keywords cannot prove that work is relevant, open, or done. Sources can fail or overlap. Some
queues have a standing policy, such as "investigate every active item".

## Decisions

### 1. One source-agnostic pipeline

`harness-monitor` watches work sources (`kind: discovery`) through approved source adapters: the
built-in Azure DevOps (ADO) and document-folder readers, or a normalized JSON feed from any approved
adapter. Health monitors read one numeric observation from a local JSON file, so a dashboard takes
part only through a reviewed export. A new source then needs an adapter, not new rules.

### 2. Assess relevance, then verify with Auto

A check collects candidates, assesses relevance and priority against the declared scope, verifies
status with a read-only worker on AI model `auto`, reconciles local evidence, and ranks the result.
Only Relevant, verified-open candidates become proposals; uncertain work stays visible as
Unverified. A keyword match is not relevance, and `auto` is enough because development
double-checks.

### 3. Evidence, not labels

A missing item, a failed scan, a closed source state, or age never proves completion. A reused
completion needs current evidence, and a verified regression proposes a follow-up. Deferred work
stays as backlog by priority; only an explicit blocker blocks it. `sourceOwner` comes only from the
source's owner field. Labels and age do not show the state of the code.

### 4. Partial coverage stays Partial

When a source fails, the all-source result is Partial and has no pickup list. A labeled
`verifiedSubset` allows manual acceptance only, and checkpoints let the next check continue. A
failed source must not hide verified work or pass as a complete review.

### 5. Explicit correlation and declared authority

Sources share a requirement only through explicit links or declared correlations, and each keeps
its own evidence. A declared per-fact authority settles a contradiction; without one, the group is
Unverified. Guessed links can join different requirements.

### 6. Health incidents follow episodes

A healthy-to-unhealthy change opens one incident; later breaches update it, and a healthy reading
records recovery. Stale or invalid readings are Unknown, never healthy, and thresholds are declared,
never guessed. This gives one task per problem, not one per check.

### 7. Manual acceptance by default

A proposal becomes a task only through `accept <id>` or a standing intake, with Unknown risk and
automatic eligibility off. Monitoring never starts development or writes to sources or code. A
proposal is evidence, not permission to execute.

### 8. Standing intake lives in the declaration

A discovery or health monitor can declare `intake`: a worker flow, limits, `approvedBy`, and
`reason`. A complete named check then takes what manual acceptance would take; follow-ups and
blocked proposals wait for a human, and the all-source check takes nothing in. A health worker gets
only incidents that are still open. The approval sits beside the source it covers.

### 9. Workers are declared local-only flows

The worker is a `/harness-dev test` flow that declares `effects: "local"`: it writes only local
files, such as drafts, so it is safe to run unattended. The harness cannot prove this, so the owner
reviews the worker first. The item arrives in `HARNESS_*` environment variables, exit codes decide
the outcome, and the flow's pause, stop, budget, and failure limits apply. Worker tasks never enter
development; `/harness-dev <task>` requeues one for the next check.

### 10. `auto` turns intake on and off

Monitors own sources, so `harness-monitor` owns the switch. `auto <name> worker <flow>` shows the
intake and asks once; a yes saves it and delegates the timer to `/harness-schedule`, and
`auto <name> off` removes both. Without an answer it holds, because it starts automatic work. A
built-in AI worker is a later step with its own approval: a prompt contract, a credit cap, an
output format, and local drafts only.

### 11. Monitoring detects; `dri` investigates

`harness-monitor` detects health breaches and source work and proposes or queues it. `dri`
investigates one production incident, read-only, with the on-call directly responsible individual
(DRI), who stays accountable.

## Alternatives Not Chosen

- Hide all work when one source fails: this discards verified evidence.
- Take authority from provider, recency, or owner: this invents a decision.
- A separate `workers.json`: flows already supply the executor, budgets, pauses, and reports.
- Worker tasks in the development cycle: a non-code task could reach the AI development loop.

## Consequences

- A change to what a monitor reads or measures needs a new monitor name, so old candidates and
  incidents keep their meaning.
- Writes to ADO or documents need separate approval. Installing selects no source or schedule.
- A check with intake can run for up to `maxPerCheck` worker time budgets.
- `scripts/test-harness-monitor.ps1` and `scripts/test-harness-intake.ps1` cover these decisions.

## References

- [harness-monitor](../../../skills/planning/harness-monitor/SKILL.md), its
  [discovery and standing intake](../../../skills/planning/harness-monitor/references/discovery.md),
  and [health](../../../skills/planning/harness-monitor/references/monitoring.md) contracts
- [dri](../../../skills/monitoring/dri/SKILL.md)
- [Harness plan](../2026-09-15-harness-command-and-record-contracts.md)
- The [Command Conventions](./2026-11-30-command-conventions-adr.md) and
  [Writing](./2026-11-30-writing-adr.md) decision records
