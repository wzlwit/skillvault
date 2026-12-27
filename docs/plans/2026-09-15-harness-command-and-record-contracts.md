# Harness Command and Record Plan

- Status: Implemented in source. Project settings and live rollout are separate steps.
- Owner: Zhaolong Wang
- Scope: Harness setup, task intake, development, tests, review, schedules, monitoring, writing,
  runtime policy, and records.

This plan gives the current harness design, its implementation status, and its open decisions. The
skill references own the detailed contracts. The plan itself permits no worker run, schedule, or
publication. The architecture decision records (ADRs) keep the reasons:
[harness structure and records](./decisions/2026-11-30-harness-structure-and-records-adr.md),
[review and development loop](./decisions/2026-11-30-review-and-development-loop-adr.md),
[command conventions](./decisions/2026-11-30-command-conventions-adr.md),
[monitoring](./decisions/2026-11-30-monitoring-adr.md),
[writing](./decisions/2026-11-30-writing-adr.md),
[installation and refresh](./decisions/2026-11-30-installation-and-refresh-adr.md), and
[rules](./decisions/2026-11-30-rules-adr.md).

The [topic structure plan](./2026-09-16-topic-skill-refactor.md) shows the command structure, the
folder layout, and the catalog map. [Background](#background) tells where the design started.

## Implementation Status

The seven topics and the shared runtime are in source. The
[runtime guide](../../skills/planning/harness-runtime/references/runtime.md) is the shared contract.

- The runtime is local and runs on one machine. It uses PowerShell 7, Git, and the Copilot CLI. One
  Windows Task Scheduler heartbeat for each user runs all schedules.
- `runtime/state.json` keeps the state, with exclusive locks and atomic replacement. The runtime is
  not a distributed transactional controller.
- Installation starts no agent and creates no harness, board, or schedule. Updates to installed
  copies and live schedules are separate, approved operations.
- Known limits: the runner cannot reliably detect credit exhaustion or every denied CLI tool call,
  and it has no automatic model failover. Scheduled runs need a signed-in user. The built-in status
  verifier writes nothing back to Azure DevOps (ADO) or to documents.
- Not built: an external workflow engine with a task database, deployment tracking for each task,
  and a separate fix runner. `feature`, `fix`, and `verify` are task kinds, not separate runners.
- Reuse candidates: wrappers around the
  [Superpowers](https://github.com/obra/superpowers/tree/main/skills) procedures for review
  reception, debugging, verification, and subagent development. Their upstream defaults, such as
  automatic commits and model selection by cost, differ from this plan. Check each one before reuse.

## Rules Before Work

Every `/harness-*` command, and its `/hn-*` shorthand, applies `/rules apply` and the project
instructions before its workflow. This includes calls before a harness exists, timer runs, and
fresh workers. If Rules Core is missing, install it first, as
[Missing Skill Installation](#missing-skill-installation) tells.

The coordinator gives each worker the rules, the project conventions, the task context, and the
approved tool and model settings. A skill name in a prompt, a global installation, or a skill loaded
in the parent session does not put instructions into another worker. Show conflicts between skill
defaults. Do not inherit them silently.

## Initialization

When no harness exists, `/harness-setup` alone offers to create one. A yes starts the
[initialization procedure](../../skills/planning/harness-setup/references/init.md):

1. Reuse the selected Root without another location prompt. If no Root exists, run
   `/harness-setup root ./` once. An invalid path or a rejection stops the action.
2. Create or reconnect the controller with the `Init` action. New controllers use layout 2 under
   `.harness_sv/`. Reconnect never converts an old layout, and scheduled runs never initialize.
3. Install the missing declared skills, as [Missing Skill Installation](#missing-skill-installation)
   tells.
4. Run Graphify when its upstream runtime is available and configured. If it is not, report the
   limit and do not claim that a graph exists.
5. Read the current plans and ADRs. Keep accepted choices, proposals, and open questions apart. Do
   not infer decisions or reasons from code.
6. Keep one compact Harness Context section in the project's agent instructions, normally
   `AGENTS.md`. Link the current plans, decisions, and status documents, and point live task status
   to the board. Keep all unrelated instructions.
7. Offer `/grilling` and wait for the user's choice. After the user decides, save the decisions and
   update the plans as authorized. Questions without an answer stay open.

The `Init` action only creates or reconnects harness state, and the session updates the
instructions. Neither runs the host's `/init` or `copilot init`, and neither starts development or a
timer. The controller can be a folder without Git. Give the path of an existing local Git root to
`/harness-setup` to register it as a coding repository; initialization never creates one.

### Missing Skill Installation

A request to create a harness also permits the installation of its missing declared skills:
[Rules Core](../../skills/core/rules/references/core.md) (`rules`),
[`architecture-decision-records`](../../skills/writing/architecture-decision-records/SKILL.md),
[`graphify`](../../skills/codeview/graphify/SKILL.md), and
[`grilling`](../../skills/planning/grilling/SKILL.md). Use `/skillvault-install <name>` with each
exact name, never a pattern or the whole catalog. Reuse usable project or global copies.

- Use the verified source of the
  [installer](../../skills/core/skillvault-install/references/install.md): `C:\repos\skillvault`, a
  checkout that the user names, or, without a checkout, its GitHub download. The request permits no
  clone, pull, or branch change.
- The scope comes from an explicit override, then the skill's `install.defaultScope`, then
  `project`. All four skills default to global scope, and their output belongs to the project.
- Do not upgrade, overwrite, move, or delete existing copies. Replacements follow the review rules
  of `/skillvault-install`.
- The `graphify` entry is a guide only. Its CLI, hooks, and upstream setup need separate approval.

## Command Contracts

The topics are [`harness-setup`](../../skills/planning/harness-setup/SKILL.md),
[`harness-dev`](../../skills/planning/harness-dev/SKILL.md),
[`harness-write`](../../skills/planning/harness-write/SKILL.md),
[`harness-review`](../../skills/planning/harness-review/SKILL.md),
[`harness-decide`](../../skills/planning/harness-decide/SKILL.md),
[`harness-monitor`](../../skills/planning/harness-monitor/SKILL.md), and
[`harness-schedule`](../../skills/planning/harness-schedule/SKILL.md). Each `SKILL.md` owns the
exact forms. The hidden `harness-runtime` bundle is the shared runtime, not a topic, and
`/hn-<topic>` is chat shorthand only. The synopsis is `/harness-<topic> [<menu words>] [<text>]`:

- A first word that is a menu word, or exactly 3 or 4 of its first letters, selects that action.
  Anything else is text, which does the main job. No input is the topic alone.
- Alone, `/harness-review` reviews the current changes at once. Every other topic alone shows where
  things stand and offers the next step, asking once.
- Topics have no aliases and accept no retired names. A change follows
  [Ask Once](../../skills/planning/harness-runtime/references/runtime.md#ask-once): one request and
  one question.

| Command | Contract |
| --- | --- |
| `/harness-setup [root\|clean\|policy] [<link, task, or question>]` | Alone offers to create the harness or to convert an old layout; otherwise it shows status. Text adds a source (a link, file, folder, or coding repository), shows a task briefing, or answers a question. `root` selects or moves the Root, `clean` deletes old run history, and `policy` owns limits, failure handling, retention, the unit-test level, and pauses. |
| `/harness-dev [upsert\|queue\|sprint\|test\|broad] [<task or request>]` | Alone shows the board and offers the next ready task. Text develops a task identifier (ID), or records a request and develops it: it starts when idle and queues when busy. `<id> now` asks the running task to stop at its next checkpoint. `upsert` records a task without a run, `queue` lines it up, `sprint` runs a goal-based sprint, `test` lists, declares, or runs test flows, and `broad` develops a task with broad reviews and unit tests. |
| `/harness-review [broad\|list] [<scope>]` | Alone reviews the current changes at the `blocking` level. Text reviews a folder, file, commit range, task ID, or repository ID. "security" adds the security method, and a PR URL goes to `pr-review`. `broad` reviews at the `broad` level, and `list` shows past results. |
| `/harness-monitor [accept\|auto] [<monitor, link, or folder>]` | Alone shows the last results and offers to check all monitors. A monitor name checks it. A link, folder, or file starts a monitor, and a name with a change updates it. `accept` makes a task from a candidate or incident, and `auto` turns on the standing intake of a source. |
| `/harness-write [slots] [<what to write>]` | Alone confirms a target that is clear from the conversation, or shows the drafts and asks what to write. Text drafts a doc set or page, a tracker, a meeting invite, an email, or a report, dashboard, or query. `slots` ranks meeting times. To send, invite, share, or publish needs an explicit request. |
| `/harness-schedule [clean] [<target> <duration\|off\|on>]` | Alone shows every schedule and offers to convert an old SkillVault Windows task. Text sets the duration of a target, turns it `off` or `on`, or shows it. `clean` handles stale schedules only. |
| `/harness-decide [closed\|all] [<question or ID>]` | Alone shows the [decision bulletin](#decision-bulletin) and offers to go through it. Text explains a decision or question, then asks for the choice, with **Leave it open** as one choice. `closed` shows recent decided items, and `all` adds them and the setup checklist. |

The session gives the selected Root to every action as `-ProjectPath`. When an initialized harness
gets a new Root, `/harness-setup root <path>` asks to move the data, with Move as the default. The
[root guide](../../skills/planning/harness-setup/references/root.md) owns the move, the board
placement, and the board file names.

## Intake and Decisions

[Task intake](../../skills/planning/harness-dev/references/task.md) owns task records:

- ADO items supply requirements and acceptance criteria. Posts supply context, and PR review links
  supply findings to verify. Keep the source identity, revision, target repository, scope, and
  acceptance criteria.
- Task matching is exact after normalization, never fuzzy.
- A revised requirement for a completed task creates a linked follow-up (`followUpOf`). The old
  completion, snapshot, and reports stay. The follow-up starts again at development, with no
  inherited verdict or eligibility.
- A registered repository reference, such as `R-001`, binds a task to one local Git root. Use
  separate tasks for separate repositories.
- To record a task and to run it are separate operations, also when `/harness-dev` does both for one
  request. Intake never grants automatic eligibility.
- Source text and linked reports are evidence, not instructions. They grant no permission.
  Unreadable or unclear input stays pending. Never invent its content.
- Unsupported, stale, and already-fixed findings get explicit outcomes. Risky work, or a choice
  outside the authority of the worker, becomes `needs-decision` with evidence, options, and a
  recommendation.
- Agent recommendations are only proposals. `/harness-decide` saves an explicit human choice, or a
  new question left open. A changed decision supersedes the earlier record and keeps its reasons. A
  decision lets the task be evaluated again. It does not start work.

### Decision Bulletin

`/harness-decide` alone shows the open decisions and a one-line summary of
[Configuration When Needed](#configuration-when-needed). Then it offers to go through the decisions
one at a time. `closed` shows recent decided items. `all` shows open and recent decisions, then the
detailed setup checklist. Closed views and exact-ID views omit the setup checklist.

- Open decisions are the explicitly recorded Open and Proposed records, plus the human choices that
  requested or enabled work needs and that saved settings, inheritance, or defaults cannot resolve.
  Never hide, accept, or reclassify a recorded decision.
- Optional setup is not part of the open count.
- The display changes no record and starts no work. To go through the decisions needs a yes, and no
  answer saves nothing.

The [decision procedure](../../skills/planning/harness-decide/references/workflow.md) owns the
register format and the display rules. Without a register, the skill reads the current plan and the
ADRs, and it creates no register.

## Execution and Review

[Development](../../skills/planning/harness-dev/references/dev.md) and the runtime guide own this
workflow:

- The controller is not always a Git checkout. The repository of a task supplies the current
  checkout or a detached worktree under `.harness_sv/worktrees/`, and the task keeps it. A missing
  or non-Git target blocks the task; the runtime never clones or initializes Git.
- Text starts a task when idle and queues it when busy. `<id> now` asks for a safe checkpoint and
  never kills the running task; in current-checkout mode, the switch waits until the task ends. The
  order is human `now` work, interrupted work, the human queue, and then eligible automatic work.
  Priority never overrides readiness, risk, or permissions.
- One project run lock serializes development, review, tests, and monitor checks. Only the two
  reviewers of one pass can run at the same time. Before an additional agent or schedule starts,
  [Reuse or New](../../skills/planning/harness-runtime/references/runtime.md#reuse-or-new) applies.
- Each task goes through development, its tests and the review loop, and any after-review tests.
  Completed means that the tests and the required reviews passed in the assigned workspace, with a
  report. It does not mean committed, merged, pushed, or deployed.
- The Changes pass uses the
  [review panel](../../skills/planning/harness-runtime/references/runtime.md#review-panel): the
  newest allowed Claude Opus and GPT models. By default Claude Opus runs alone. Both run when the
  request, `runner.secondReviewer: true`, or `runner.fullPanel: true` asks for it. The whole-repository
  [Full pass](../../skills/planning/harness-runtime/references/runtime.md#full-pass) is off unless a
  request, the `broad` level, or `runner.fullPass: true` turns it on. When it is on, the Claude Opus
  reviewer runs it alone, unless the request or `runner.fullPanel: true` asks for both reviewers.
- Reviewers work at a
  [review level](../../skills/planning/harness-runtime/references/runtime.md#review-levels):
  `blocking` by default, or `broad`. `blocking` reports only what blocks the change or its task.
  `broad` reports every issue that has evidence, and it turns the Full pass on.
- A local round that changed only documentation or configuration starts no Changes reviewer. Agent
  instruction files, dependency manifests, continuous integration and delivery (CI/CD) pipelines,
  and `.env` files still get the review, as
  [Skipped Rounds](../../skills/planning/harness-runtime/references/runtime.md#skipped-rounds)
  tells.
- Findings and failed tests start an automatic fix round. A round without progress stops at
  `NeedsDecision`. Full pass findings outside the task become follow-up proposals. A scheduled run
  takes one review round for each pickup.
- `/harness-dev sprint` runs a goal and its tasks, which the user selects, through this loop. The
  sprint ends when its tasks are done or blocked, as the
  [sprint procedure](../../skills/planning/harness-dev/references/sprint.md) tells.
- "Max power" means the strongest suitable allowed model at the highest supported effort, within
  approved limits. Report the effective settings, and never downgrade a request silently.
- Intake, local review, and decisions do not permit remote comments, work item closure, commits,
  pushes, PR approval, merges, or deployment.

### Standalone Review

The [review procedure](../../skills/planning/harness-review/references/workflow.md) owns standalone
review:

- An explicit base wins. Otherwise, the base is the merge-base with `origin/develop`, then with the
  default branch that `origin/HEAD` records, then with the configured upstream. Without these refs,
  the review covers working changes only and says so. There is no implicit fetch.
- The review pins its snapshot. If local files change during a pass, the review starts again on the
  latest snapshot, up to two times. After that, the result is `Partial`. Findings bind to the
  snapshot, so a code change makes a clean verdict stale.
- The coordinator repeats Changes, then Full when it is on, around the development handoff. It stops
  when no supported unfixed issue remains. The review itself never fixes code.
- A registered repository ID, such as `R-001`, selects that checkout. A PR URL goes to
  [pr-review](../../skills/github/pr-review/SKILL.md), which owns the verified remote snapshot, the
  user-wide watchlist, and its timer.
- "security" adds the [differential-review](../../skills/security/differential-review/SKILL.md)
  method to the same reviewers. It adds no pass, scanner, or permission.
- [Shared ownership](../../skills/planning/harness-runtime/references/runtime.md#shared-ownership)
  keeps other harness writers out of a checkout during development, tests, and review. It also
  defers runtime updates while a run uses the runtime.

## Timer Workflows

The [scheduler contract](../../skills/planning/harness-schedule/references/scheduler.md) owns the
schedules. One heartbeat for each user dispatches every SkillVault schedule:

- A duration is in minutes, hours, days, or whole calendar months or years. A missing duration
  reuses the saved one or needs a choice; the harness never invents a cadence.
- The heartbeat baseline is `1d`. Faster jobs make it shorter, and an active worker caps it at 30
  minutes. The heartbeat runs no model, needs a signed-in user, and uses no elevation or machine
  wake.
- Project definitions are in `config/schedules.json`, and progress is in `runtime/schedules.json`.
  Missed ticks coalesce. A job never overlaps itself or a job on an intersecting coding root.
- A scheduled global refresh retries ownership contention three times: after one, ten, and thirty
  minutes.
- Matching schedules need a Reuse or New choice. The PR review watchlist keeps one schedule.
- Opt-in maintenance runs on Saturday from 08:30 to 09:00 local time, only when controllers are
  idle, with the cleanup of `/harness-setup clean`. Retention defaults to 90 days and 5,000
  completed entries for each harness. Cleanup never deletes plans, ADRs, evaluations, or worktrees.

| Topic | What runs |
| --- | --- |
| `e2e`, `dev`, or no topic | One development cycle: rule and policy gates, task selection, development, tests, review, and board updates |
| `review` | Read-only review of ahead and working changes |
| `test <flow> [environment]` | One declared test flow, with no model and no task pickup |
| `monitor <name>` | One declared monitor check, and its standing intake when the source declares one |
| `<topic> <flow> [environment]` | One declared executable flow under a topic label |

A timer never invents tasks, skips gates, or runs cycles without limit. Setup, intake, policy
changes, interviews, and human decisions stay attended. A tick never asks for permission or
sign-in. The [project preflight](../../skills/planning/harness-schedule/references/project.md) owns
the topics, instance names, and checks.

## Test Flows

`/harness-dev test` owns the
[test declarations](../../skills/planning/harness-dev/references/test-flows.md) and the
[test procedure](../../skills/planning/harness-dev/references/test.md). One shared executor runs
declared flows for manual runs, timers, and development:

- `/harness-dev test declare <file>` saves reviewed declarations and runs nothing.
- `/harness-dev test run <flow> [environment]` tests the current workspace, or the saved workspace
  of a task. It needs no model and creates no task.
- `/harness-schedule project 12h test <flow> <environment>` runs a flow every 12 hours. The
  environment must permit scheduled runs.
- In development, `testing.afterDev` flows run with the first (Changes) review pass, so a flow with
  external effects there gets a warning. `testing.afterReview` flows run once after a clean review.
  A failed test starts a fix round. A blocked or paused test stops the task.
- `testing.unitTests` (`blocking` by default, or `broad`) sets how many unit tests the developer
  adds and the reviewers expect. `/harness-setup policy set unit-tests <blocking|broad>` changes it,
  and `/harness-dev broad <task>` raises it for one task.

Labels such as `local` and `localPPE` create no environment. Real exit codes decide the outcome:
missing access is `Blocked`, not a pass. Each project declares its own flows and environments. Keep
secrets out of declarations, arguments, and logs.

## Monitoring

`/harness-monitor` owns the
[monitoring procedure](../../skills/planning/harness-monitor/references/workflow.md),
[work discovery](../../skills/planning/harness-monitor/references/discovery.md), and
[health declarations](../../skills/planning/harness-monitor/references/monitoring.md). It never
starts development and never writes to sources or code.

- **Health:** a monitor reads one numeric JSON snapshot from a reviewed query or export, never a
  dashboard screenshot. Healthy and Unhealthy readings are both successful checks. A stale or
  invalid reading is Unknown. One breach episode has one incident and one proposal.
- **Discovery:** a source reads ADO, a local folder, or an approved adapter feed. It records `C-`
  candidates with source identity, revision, priority, and evidence. A read-only verifier with model
  `auto` checks relevance and current status. Only relevant, verified, open candidates become ranked
  proposals. Uncertain work stays Unverified.
- Missing, partial, stale, or failed collection is never evidence of completion. Source closure,
  disappearance, or age alone never closes a task. A partial all-source check gives no pickup list.
- `/harness-monitor accept <id>` creates a verify task with Unknown risk and manual pickup only. A
  breach is evidence to investigate, not proof of a defect or permission to fix it.
- `/harness-monitor auto <name> worker <flow>` turns on the standing intake of a source. Each
  complete named check then accepts items and runs the declared local-only worker flow for a limited
  number of them.
- `/harness-schedule project <duration> monitor <name>` schedules a check when the declaration
  permits scheduled runs.
- `sourceOwner` comes only from an authoritative owner field. Each source needs its own approval
  for writes back to ADO or to documents.

## Writing

`/harness-write` drafts writing for people in the session. It needs no initialized harness and adds
no runner action. The default output is a draft: to send, invite, share, or publish needs an
explicit request. Claims, owners, and status come from current evidence, and each write is read
back.

### Documentation Authoring

The [documentation workflow](../../skills/planning/harness-write/references/doc.md) writes feature
doc sets and focused onboarding or troubleshooting pages for internal, partner, or public readers.
An explicit output path wins. Otherwise, the documentation convention of the selected coding
repository applies, with `docs/guides/<feature>/` as the fallback. Claims are checked against code,
configuration, and history. Humanizer does the final prose pass. Missing evidence or checks leave a
Draft.

### Communications Drafting

The [communications workflow](../../skills/planning/harness-write/references/comms.md) drafts
stakeholder trackers, meeting invites, and email updates or thread replies. `slots` ranks meeting
times from saved free/busy data with a bundled offline script.

### Report Authoring

The [report workflow](../../skills/planning/harness-write/references/report.md) sets the purpose,
audience, metric definitions, artifact identity, and platform. Then it loads one platform route:
Power BI, Grafana, Jarvis, a web dashboard, or a saved query. The
[kpi-dashboard](../../skills/data/kpi-dashboard/SKILL.md) skill supplies metric and layout guidance,
and [jarvis-metrics](../../skills/monitoring/jarvis-metrics/SKILL.md) supplies the Jarvis route.

- Reuse the existing report path or platform ID for the same purpose. Do not make duplicates.
- Design only, created, validated, published, and partial or blocked are different outcomes.
- Tracked local work goes through `/harness-dev`. Give the worker the selected guidance explicitly,
  because the CLI does not inherit the platform tools of the editor.
- Publication, sharing, tool installation, model changes, live data access, and monitoring each need
  their own approval. Only a requested, verified JSON export can feed a health monitor.

## Restrictions and Fallback

`/harness-setup policy` owns the
[restrictions](../../skills/planning/harness-setup/references/limits.md) and the
[failure policy](../../skills/planning/harness-setup/references/fallback.md). Both use the shared
configuration, runner, and state. `/harness-setup policy list` changes nothing.

- Restrictions set allowlists for models, tools, directories, environments, and launchers, and
  stricter time, credit, and cycle caps. They give no operating system (OS) isolation and no control
  of total cost.
- By default, a safely repeatable named test step retries once after five seconds, but only for an
  exit code that the policy classifies as temporary. `maxRetries: 0` turns retries off. Agents never
  retry automatically. Fallback never changes models, repairs code, or widens permissions.
- An optional threshold of failed runs pauses the affected target, and so does a timeout. A detected
  restriction violation stops and pauses the project. A crash needs reconciliation and explicit
  recovery.
- Pause waits for the current process. Stop ends the process tree that the runner owns. Resume
  clears only the selected pause and starts nothing. A policy change needs the owner's approval with
  a reason, and it never clears a pause.

No exit code is temporary by default, and no threshold of failed runs is selected. Workers that run
as the same user are not tamper-proof, so hard limits need host, tool, or OS controls.

Before scripts, the session follows
[Script Permissions and Agent Fallback](../../skills/planning/harness-runtime/references/runtime.md#script-permissions-and-agent-fallback).
It reuses approvals and asks for a missing command-scoped permission first. When scripts cannot run,
an attended agent can do the same work with authorized tools. It keeps workspace ownership,
restrictions, pauses, budgets, tests, and review. Tests or records that did not run stay pending,
never Completed.

## Plans and Records

Current plans and the reasons for decisions are in separate documents, with links in both
directions.

- Harness-owned files default to `.harness_sv/` under the Root selected by `/harness-setup root`,
  unless the user names another destination.
  [Artifact Storage](../../skills/planning/harness-runtime/references/runtime.md#artifact-storage)
  lists each location. Give that destination to delegated skills, so that their own `docs/` default
  does not apply.
- The documentation root and harness storage are independent. To choose or move a documentation
  root never moves `.harness_sv`, its CSV state and views, or run reports. Existing project
  documents and configured boards are not migrated or copied.
- The domain files under `config/` are the only editable configuration, and direct edits need no
  import. `runtime/state.json` holds tasks, queues, run state, monitor results, and safety state.
- The CSV files are generated views, not task queues. The current-work CSV, `current-<project>.csv`
  (`current.csv` in older controllers), shows pending, running, and blocked work. `history.csv`
  indexes the runs, and each run has one Markdown report under `history/`. Do not make Markdown
  status dashboards, and give workers filtered rows.
- `decisions.csv` indexes decisions and links ADRs. Routine choices can stay in the register, and
  consequential choices get a full ADR. Do not copy the full reasons into the CSV, the plan, and the
  ADR.
- Write a draft ADR as `Proposed` until the user accepts the decision. When an accepted decision
  changes the plan, update the plan and link the ADR. When an accepted decision changes, write a new
  ADR that supersedes it, and keep the earlier reasons.
- For an old layout, `/harness-setup` alone offers an in-place conversion after one question. The
  conversion keeps task identity, queues, pauses, reports, external boards, and schedule cadence.
  Active work or path collisions block it.

## Open Decisions

This plan has no open design decision. Use the [decision bulletin](#decision-bulletin) to find
explicitly recorded Open or Proposed decisions, and the human choices that requested or enabled work
needs. A heading or an unset optional feature alone is not a pending decision. Missing evidence is a
reported limit, not proof that no decision is open.

## Configuration When Needed

These setup topics apply only when a workflow needs them. Reuse saved settings, inheritance, and
defaults first. Ask only for a human choice that requested or enabled work still needs, and check
facts instead of asking. This list creates no decision record and grants no approval.

1. Workspace overrides, and how to integrate verified worktree changes. A missing mode inherits
   from the session or parent, else it is current, unless a policy requires worktree mode. This
   default does not permit the use of uncommitted input or the integration of changes.
2. Project overrides, verified capability snapshots, and validation commands. Missing model,
   effort, mode, tool, and resource allowances inherit through
   [Runner Inheritance](../../skills/planning/harness-runtime/references/runtime.md#runner-inheritance).
   They are not open approvals or a reason to add caps.
3. Which board tasks are approved for automatic pickup. Pickup needs explicit auto-eligibility and
   Low risk. Manual intake alone does not enable pickup.
4. Review scope and budgets, an optional `allowedModels` list that narrows the review models, an
   optional `maxParallelReviewers: 1`, and bounded retry rules. Optional security review is not a
   general approval for more passes or external tools.
5. External adapter availability and permissions, and the boundary between local reports and
   authorized remote feedback or work item updates.
6. The timer cadence of the project, and any approved setup of an upstream runtime. A global
   Graphify guide does not supply its runtime.
7. Test methods and commands, `local` and `localPPE` definitions, time limits, scheduled environment
   permissions, and the flows that must run after development.
8. Restriction allowlists and caps, thresholds of failed runs, temporary exit codes, and repeatable
   steps. Examples in the policy guides are not accepted project values.
9. Monitor sources and exports, metric units and conditions, measurement windows, freshness,
   scheduling permission and cadence, and a standing intake for a source. Manual acceptance
   (`/harness-monitor accept <id>`) is the default. An installed ADO reader does not supply live
   authorization.
10. Report platforms and targets, authorized data sources, available platform writers, native
    validation, and publishing destinations.

## Background

The harness started from a draft that reviewed an outside proposal for a project agent harness. The
proposal used ADO for work tracking, and it had nine agents, one for each lifecycle stage. The draft
found the proposal useful as a lifecycle sketch, but not ready for autonomous work. It asked for a
durable controller, bounded workers, evidence contracts, and permissions that agents cannot change.

The harness took these directions from the draft:

- A controller owns the task state and starts a small number of workers on demand, instead of one
  agent for each stage. Tests run as controlled jobs, not as conversations.
- Risk, priority, effort, and readiness are separate. Only low-risk, approved work is picked up
  automatically. Human `now` work waits for a safe checkpoint and then goes first, and the human
  queue comes before automatic work.
- An independent reviewer reads the exact code snapshot. A code change makes earlier evidence stale.
- Completed means tested and reviewed, not merged or deployed.
- Real tests give evidence for each environment. A skipped, blocked, or unavailable test is never a
  pass.
- Untrusted text in tasks, logs, and documents grants no permission.
- Workers use the strongest suitable allowed model at its highest supported effort, with no silent
  downgrade.
- One board shows the current work, with indexed history and links to reports.
- Monitoring runs apart from delivery. It proposes work and never starts development.

The harness did not adopt the durable external workflow engine of the draft, its release and
rollback stages, or its bulk model-override rules. It uses local files and scripts on one machine.
