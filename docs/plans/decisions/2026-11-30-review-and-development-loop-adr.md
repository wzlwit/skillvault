# ADR: Review and Development Loop

- Status: Accepted
- Date: 2026-11-30 (consolidates decisions from 2026-09-18 to 2026-11-05)
- Decision owner: Zhaolong Wang
- Scope: How `/harness-review`, `/harness-dev`, and sprints review code and run tests, and how
  `/pr-review` differs.

## Context

The harness reviews local changes with independent artificial intelligence (AI) reviewers and
develops tasks in a loop of tests, reviews, and fixes. Reviewer time and AI credits are the main
costs.

## Decisions

### 1. Two-family review panel

The review panel has two independent, read-only reviewers: the newest allowed Claude Opus model and
the newest allowed GPT model. Two model families give more independent coverage than one model twice.

By default only the Claude Opus reviewer runs, in `/harness-review` and in `/harness-dev` (owner
decision, 2026-12-27). This halves the reviewer sessions. GPT joins one review or one task for
"both reviewers" or "both on full", and every run of a project that sets
`runner.secondReviewer: true`. When both run, they read the same pinned snapshot at the same time,
unless `maxParallelReviewers` is 1, and a pass is clean only when both are clean.

### 2. Reviewer models

Claude Opus reviews first, and GPT second. The newest version comes first in each family, and the
Astra models lead the GPT family (owner decisions, 2026-10-08 and 2026-12-27). The default
[review model list](../../../skills/planning/harness-runtime/scripts/review-models.json) is dynamic:
the scheduled refresh applies this rule to GitHub's public table of the models that the Copilot CLI
supports, and saves the result for the user. A failed update keeps the last list. Reason: a list that
someone must edit gets old, and the CLI has no documented command that lists an account's models.

A list that the user sets through a harness skill is fixed: runner-context `profiles`, the saved
`profiles` of `/pr-review`, or `allowedModels`. Default models start at `max` effort. The CLI rejects
an unavailable model or effort before model work, so the runtime tries the next one at no cost. A
family with no usable model drops out, and the result says so; when it was the only reviewer, the
other family takes its place. `runner.secondReviewer: false` keeps one reviewer everywhere. The
runner's own model never replaces an allowed listed model. A session that runs the reviewers as
sub-agents uses the newest models that its host offers, sets their effort, and never uses the Code
Review agent type: that type switches the whole chat, and the switch back stops all running agents.

### 3. Changes pass scope

In `/harness-review`, the Changes pass reads commits ahead of the comparison branch, plus working
and untracked changes. Without "since <ref>", the base is the merge-base with `origin/develop`, then
the branch that `origin/HEAD` names, then the upstream. This way, a feature branch gets a full
review, as its PR would. "security" adds the `differential-review` method to the same passes.

### 4. Review levels and `broad`

Every reviewer works at one level (owner decisions, 2026-10-08 and 2026-10-09). `blocking`, the
default, reports only what blocks merging the change or completing its task. `broad` reports every
issue with evidence, also minor and pre-existing ones, and turns the Full pass on. Every reported
finding keeps the loop going. `/harness-review broad` and `/pr-review broad` apply to one run.
`/harness-dev broad <task>` saves `broad` on the task and raises its unit tests to `broad`. Default
loops then stop when blocking issues are fixed.

### 5. Full pass

The whole-repository Full pass, called Fresh in the runtime, is off by default in every review path
(owner decision, 2026-10-28). It is the slowest pass. A clean Changes pass completes a review; in
development, the tests must also pass. "full pass", "both on full", or `broad` turns it on for one
request, and development saves it on the task. `runner.fullPass: true`, or the
`/pr-review` `fullPass` setting, turns it on for every run. "changes only" turns it off for one
review.

When on, it follows a Changes pass with no new findings. The Claude Opus reviewer runs it alone,
which is enough for this expensive pass (owner decision, 2026-10-21). "both on full" or
`runner.fullPanel: true` adds the GPT reviewer to both passes. GPT also runs it when no Claude Opus
model is usable. It starts a new reviewer context and reads the whole selected repository, including
unchanged code. At `blocking`, it looks only for what the change breaks elsewhere; at `broad`, it
audits the whole repository. When it cannot read enough, the result is blocked, not clean.

### 6. Review continuation

A result with findings is a checkpoint, not completion. The coordinator gives the findings to the
existing development or proposal workflow. After the fixes, review starts again at the Changes pass
without a new request and rechecks earlier findings. Only a stable clean round completes the
request. There is no fixed round count. Local edits during a round restart it at most twice; then
the result is `Partial`. Review stays read-only; the development workflow owns the fixes.

### 7. Skipped documentation and configuration rounds

A local round that changes only documentation or configuration starts no Changes reviewer (owner
decision, 2026-11-05). Reviewers at `max` effort cost too much for such edits. Documentation is
Markdown and other prose; configuration is JSON, YAML, TOML, INI-style, and Git settings files.
Some files still get a review like code, because they change what runs: AI instruction files,
dependency manifests and lock files, continuous integration and delivery (CI/CD) pipelines, and
`.env` files. A round is what changed since the last review that read the code. It still gets a
review when an earlier finding is in a file that it did not change, or when a request adds a second
reviewer that has not read the code. `/harness-review` returns `Skipped`; a development round runs
only its tests. "review anyway" keeps the review.
[Skipped Rounds](../../../skills/planning/harness-runtime/references/runtime.md#skipped-rounds) has
the file types and safeguards.

### 8. `/harness-review list`

`list` keeps no script. The agent reads past results from the board's run history and linked
reports, which already record each review.

### 9. Development loop

`/harness-dev` runs the developer, then the declared tests at the same time as the Changes pass, so
a round takes as long as the slower of the two. Failed tests and findings go back to the developer
as one fix round. The developer never weakens or skips a test. A clean Changes pass with passing
tests completes the review, or starts the Full pass when on. Findings outside the task become
follow-up proposals. The loop stops at `NeedsDecision` when a round makes no progress (no code
change, the same findings, or the same test failing again) or the developer disputes a finding. A
scheduled pickup does at most one round.

### 10. Declared tests only

The harness runs tests; the developer AI never chooses them. This keeps runs the same, and the
record shows what ran. Validation commands and `testing.afterDev` flows run with the Changes pass;
with neither, the repository test entry runs. `testing.afterReview` flows run once after the review
is clean. Other flows, such as pre-production (PPE) online checks, run on demand or on a timer. A
Completed task is verified in its workspace, not deployed. An `external` flow in `afterDev` gets a
warning, not a refusal (owner decision, 2026-10-08). The `unitTests` level, `blocking` or `broad`,
guides the developer and the reviewers. See
[When Tests Run](../../../skills/planning/harness-dev/references/test-flows.md#when-tests-run).

### 11. Unit tests and the build outside the loop

A session that fixes review findings itself follows the extra rule
["Run unit tests once the review is clean"](../../../skills/core/rules/references/extra.md). It runs
no unit tests or full build between review-and-fix rounds. It runs both once the review is clean,
and sends any fix through review again. The `/harness-dev` loop has no build step; it runs only
declared checks.

### 12. Bounded test retries

A test step gets one more attempt after five seconds by default. This applies only when the step
declares `repeatable: true` and the failure policy names its exit code as transient. No exit code
is transient for all commands, because codes and side effects differ. Explicit settings win. Only
the failed step repeats, in the same time budget. AI sessions never retry automatically.

### 13. Sprints

`/harness-dev sprint` is a session workflow, not a runtime action. The user picks the goal and
ready, Low-risk tasks, and each task goes through the development loop. Status drafts go through
`/harness-write`, and a PR goes through `/pr-publish` only on request. Retro proposals need a
separate request. A sprint has no time-box and ends when its tasks are done or blocked. The board
stays the source of truth.

### 14. `/pr-review` boundary

`/harness-review` gives a PR URL to `/pr-review`, with the same level, security, and Full pass
request. `/pr-review` uses one reviewer: the first allowed saved profile, or the first allowed model
of the default list. It never skips documentation or configuration rounds, because in another
person's PR configuration can matter as much as code. It needs no setup, and no AI credit cap
applies unless a setting declares one.

## Alternatives Not Chosen

- A separate automation command: it duplicates development and review ownership.
- A fixed fix-round cap: the no-progress stop ends loops that do not converge.
- All tests before review, or all after it: shared environments get unreviewed code, or each test
  failure needs another review.
- Skipped rounds for all configuration: dependency, pipeline, and `.env` changes alter builds and
  secrets.
- A `runner.fullPanel` that turns the Full pass on: it selects reviewers, not whether the pass runs.

## Consequences

- A standalone review round makes at most 3 reviewer sessions across two local restarts by default, 6
  with the second reviewer or the Full pass, 9 with the two together, and 12 with both reviewers in
  both passes.
- By default, no second model family checks a change. Ask for "both reviewers" when a change needs it.
- Automatic fix rounds can use more time and credits than a stop for a decision.
- By default, nothing reads unchanged code for what a change breaks elsewhere. Ask for "full pass"
  or `broad` when a change needs it.
- A skipped round's changes get a review only with the next round that changes code.

## References

- [Review workflow](../../../skills/planning/harness-review/references/workflow.md)
- [Development workflow](../../../skills/planning/harness-dev/references/dev.md) and
  [sprints](../../../skills/planning/harness-dev/references/sprint.md)
- [Runtime guide: Review Panel](../../../skills/planning/harness-runtime/references/runtime.md#review-panel)
- [Failure policy](../../../skills/planning/harness-setup/references/fallback.md#optional-policy)
- [PR runtime](../../../skills/github/pr-review/references/runtime.md)
