# Topic Skill Refactor

- Status: Current
- Scope: Registered topic skills and their menus, the source folder layout, harness project storage,
  and the catalog mapping.

Each topic registers as one skill under its canonical name, and its actions are menu words inside
that skill. The command form is `/<skill> [<menu words>] [<text>]`. A first word that is a menu
word, or exactly its first 3 or 4 letters, selects that action when the rest of the request fits it.
Other input is text, which does the main job of the skill. Alone, a skill acts at once only on a
fixed target, such as `/harness-review` on the current changes. Other skills alone show where things
stand and offer the next step. Menus have no aliases. Authoring skills take what to create or change
as text, with no separate create or update action. The
[command conventions architecture decision record (ADR)](./decisions/2026-11-30-command-conventions-adr.md)
owns these rules, including the description and `argument-hint` forms, and
[AGENTS.md](../../AGENTS.md) summarizes them.

Harness topics register as `/harness-*` with matching folders: `harness-setup`, `harness-dev`,
`harness-write`, `harness-review`, `harness-decide`, `harness-monitor`, and `harness-schedule`. The
shared `harness-runtime` bundle is hidden from the `/` menu; install it beside the topics in the same
scope. `/hn-*` is only conversational shorthand: `/hn-setup root` selects `/harness-setup root`.
SkillVault management registers `skillvault-discover`, `skillvault-install`, and
`skillvault-author`, with `/sv-*` as shorthand in the same way. The slash picker shows only the full
names. No shorthand or alias bundles exist, and retired names are not accepted.

## Command Structure

```mermaid
flowchart LR
    ENTRY["Topic skills and menu words"]
    ENTRY --> SV["SkillVault management"]
    ENTRY --> HN["Project harness"]
    ENTRY --> PRS["Pull requests"]
    ENTRY --> RULES["rules<br/>apply, remove<br/>text: add or change a rule"]
    ENTRY --> DOMAIN["Independent domain skills"]
    SV --> DISCOVER["skillvault-discover<br/>explain<br/>text: search or evaluate"]
    SV --> INSTALL["skillvault-install<br/>list, update, uninstall, clean, refresh<br/>text: install"]
    SV --> AUTHOR["skillvault-author<br/>remove<br/>text: create or change<br/>SkillVault repository only"]
    HN --> SETUP["harness-setup<br/>root, clean, policy<br/>text: add a source, or ask"]
    HN --> DEV["harness-dev<br/>upsert, queue, sprint, test, broad<br/>text: develop"]
    HN --> HREVIEW["harness-review<br/>broad, list<br/>text: review that scope"]
    HN --> MONITOR["harness-monitor<br/>accept, auto<br/>text: check one, or a new link"]
    HN --> WRITE["harness-write<br/>slots<br/>text: write it"]
    HN --> DECIDE["harness-decide<br/>closed, all<br/>text: explain, then decide"]
    HN --> TIMER["harness-schedule<br/>clean<br/>text: set, off, on"]
    HN -.-> RUNTIME["harness-runtime<br/>hidden shared runtime"]
    PRS --> REVIEW["pr-review<br/>broad, list, configure<br/>text: review a PR"]
    PRS --> WATCH["pr-watch<br/>remove<br/>text: watch a URL"]
    PRS --> PUBLISH["pr-publish<br/>list<br/>text: adjust"]
    HREVIEW -.->|PR URLs| REVIEW
    TIMER --> HEARTBEAT["One user-wide heartbeat<br/>project, PR, refresh, maintenance"]
    INSTALL -->|Refresh schedule| TIMER
```

The diagram shows logical command relationships, not folders. Each workflow has one owning topic,
and other topics delegate to it. The [harness plan](./2026-09-15-harness-command-and-record-contracts.md)
owns the harness command contracts.

- **Tasks.** `harness-dev upsert` owns task records and identity. Text runs a task or a request,
  `queue` adds a task to the queue, `sprint` runs goal-based sprints over existing tasks, and
  `broad` increases the review and unit-test level of one task. See the
  [harness structure and records ADR](./decisions/2026-11-30-harness-structure-and-records-adr.md)
  and the [review and development loop ADR](./decisions/2026-11-30-review-and-development-loop-adr.md).
- **Reviews.** `/harness-review` sends pull request (PR) URLs to `/pr-review`, and `pr-watch` keeps
  the one user-wide watchlist.
- **Writing.** `harness-write` needs no initialized harness and saves drafts only. Sending,
  inviting, sharing, and publishing need explicit approval. See the
  [writing ADR](./decisions/2026-11-30-writing-adr.md).
- **Monitoring.** `harness-monitor` proposes ranked tasks and never starts development. See the
  [monitoring ADR](./decisions/2026-11-30-monitoring-adr.md).
- **Decisions.** `harness-decide` keeps the decision register of the project.
  `architecture-decision-records` writes ADRs.
- **History and schedules.** `/harness-setup clean` deletes old run history, and
  `/harness-setup policy set retention <file>` sets how much to keep. `harness-schedule` owns the
  heartbeat and the logical schedules; Saturday maintenance runs the same history cleanup. The
  [scheduler contract](../../skills/planning/harness-schedule/references/scheduler.md) owns
  durations, the heartbeat baseline, maintenance, and stale schedules. `schedule-manage`
  administers selected Windows tasks outside the harness.
- **SkillVault.** Only `skillvault-install` installs copies, and `harness-schedule` owns its refresh
  schedule. `skillvault-author` edits skill sources only in a verified SkillVault repository, never
  the application source of the working project. See the
  [repository and catalog ADR](./decisions/2026-11-30-repository-and-catalog-adr.md) and the
  [installation and refresh ADR](./decisions/2026-11-30-installation-and-refresh-adr.md).
- **Rules.** `/rules apply` applies rules to the current chat. `apply core` and `apply extra` write
  the core rules into the global instructions and the extra rules into the project instructions.
  When another skill says to apply `/rules apply`, it means the current chat. See the
  [rules skill](../../skills/core/rules/SKILL.md) and the [rules ADR](./decisions/2026-11-30-rules-adr.md).

## Folder Layout

Each skill has one folder, `skills/<category>/<skill>/`, with the registered name. Actions use
operation guides in the `references/` folder of the skill, not more skill folders. The tree shows
the core, GitHub, and planning categories. The other categories (`api`, `codeview`, `data`,
`finance`, `gamedev`, `monitoring`, `security`, `system`, `testing`, and `writing`) use the same
pattern, and `catalog.json` gives each path. Reusable scaffolds and draft skills are in the
top-level `templates/` folder. The
[repository and catalog ADR](./decisions/2026-11-30-repository-and-catalog-adr.md) gives the reasons
for this layout.

```text
skills/
|-- core/
|   |-- rules/
|   |-- skillvault-author/
|   |-- skillvault-discover/
|   `-- skillvault-install/
|-- github/
|   |-- github-issues/
|   |-- pr-publish/
|   |-- pr-review/
|   `-- pr-watch/
`-- planning/
    |-- brainstorming/
    |-- grilling/
    |-- handoff/
    |-- harness-decide/
    |-- harness-dev/
    |-- harness-monitor/
    |-- harness-review/
    |-- harness-runtime/
    |-- harness-schedule/
    |-- harness-setup/
    |-- harness-write/
    `-- planning-with-files/
```

Installed copies are separate from the source. The committed project copies in `.github/skills/` and
the global copies use the same folder names.

## Project Storage

`/harness-setup root` shows the selected Root, and `/harness-setup root <path>` selects it. The
harness workspace is **`<root>/.harness_sv/`**, not a visible `harness/` folder and not the
installed skill bundle. All harness-owned information and files go there unless the user names
another destination. This is the complete default hierarchy:

```text
<root>/
`-- .harness_sv/
    |-- README.md
    |-- config/
    |   |-- project.json
    |   |-- monitors.json
    |   |-- tests.json
    |   |-- policy.json
    |   `-- schedules.json
    |-- board/
    |   |-- current-<project>.csv
    |   |-- history.csv
    |   |-- references.csv
    |   |-- decisions.csv
    |   |-- decisions.lock
    |   `-- .harness-board.json
    |-- runtime/
    |   |-- state.json
    |   |-- schedules.json
    |   `-- locks/
    |-- history/
    |   `-- YYYY-MM/
    |       `-- <UTC-timestamp>-<topic>-<run-id>.md
    |-- docs/
    |   |-- plans/
    |   |   |-- <plan>.md
    |   |   `-- decisions/
    |   |       `-- <decision>.md
    |   `-- handoffs/
    |       `-- <handoff>.md
    |-- definitions/
    |-- adapters/
    |-- observations/
    |-- artifacts/
    |   `-- <report-query-diagram-or-export>/
    `-- worktrees/
        `-- <task-id>/
```

`config/` holds the declarations, which are the only editable authority. `runtime/` holds state,
schedule progress, and locks. The `board/` CSV files are generated views, except the decision
register, which `harness-decide` owns. `history/` holds one report for each run and any requested
logs. An authorized operation creates the other folders only when it needs them.

Reader-facing `harness-write` docs follow the documentation convention of the coding repository, or
an explicit path. Application source, linked documents, installed skills, and host instruction files
stay where they are, and the user-wide PR and refresh controllers keep their own storage. When
`.harness_sv` is absent, a verified legacy SkillVault `.harness` controller is used in place.

The [runtime guide](../../skills/planning/harness-runtime/references/runtime.md#artifact-storage)
owns the artifact table and delegated output paths. The
[root guide](../../skills/planning/harness-setup/references/root.md#explicit-relocation) owns Root
selection and moves to a new parent. `/harness-setup` alone offers to convert an old layout. The
[harness structure and records ADR](./decisions/2026-11-30-harness-structure-and-records-adr.md)
records the declarative layout and the project-qualified board names.

## Catalog Mapping

Every catalog skill registers under its own canonical name. The
[command conventions ADR](./decisions/2026-11-30-command-conventions-adr.md) retires the former topic
and command names. The former-name map of the installer only retires installed copies under those
names. Each row gives the command and its menu words. The description of each skill starts with
what it does alone and with text.

| Skill | Command and menu words |
| --- | --- |
| archify | archify |
| architecture-decision-records | architecture-decision-records |
| awesome-gamedev-agent-skills | awesome-gamedev-agent-skills |
| brainstorming | brainstorming |
| differential-review | differential-review |
| dri | dri investigate |
| github-issues | github-issues |
| graphify | graphify |
| grilling | grilling |
| handoff | handoff |
| harness-decide | harness-decide closed, all |
| harness-dev | harness-dev upsert, queue, sprint, test, broad |
| harness-monitor | harness-monitor accept, auto |
| harness-review | harness-review broad, list |
| harness-schedule | harness-schedule clean |
| harness-setup | harness-setup root, clean, policy |
| harness-write | harness-write slots |
| humanizer | humanizer |
| humanizer-ch | humanizer-ch |
| jarvis-metrics | jarvis-metrics |
| kpi-dashboard | kpi-dashboard |
| office-documents | office-documents |
| openapi-spec | openapi-spec |
| planning-with-files | planning-with-files |
| powerbi-build | powerbi-build convert |
| powerbi-localize | powerbi-localize review |
| powerbi-modeling | powerbi-modeling |
| powerbi-test | powerbi-test compare |
| ppt-master | ppt-master |
| pr-publish | pr-publish list |
| pr-review | pr-review broad, list, configure |
| pr-watch | pr-watch remove |
| rag-implementation | rag-implementation |
| rules | rules apply, remove |
| schedule-manage | schedule-manage enable, disable, delete |
| skillvault-author | skillvault-author remove |
| skillvault-discover | skillvault-discover explain |
| skillvault-install | skillvault-install list, update, uninstall, clean, refresh |
| supabase-postgres-best-practices | supabase-postgres-best-practices |
| trading-signal-analysis | trading-signal-analysis |
| webapp-testing | webapp-testing |

## Boundaries

- Workers get the core rules explicitly. Installing or naming a skill does not add it to the context
  of a worker.
- `grilling` stays a human decision interview for an important open decision. Unattended workers
  report questions and defer the dependent actions.
- A Root selection or a new artifact default moves no stored data. Only an approved Root move or
  layout conversion moves it.
- Source changes do not refresh installed copies, initialize controllers, change live schedules,
  clone repositories, commit, push, or publish. Each of these is a separate approved operation.
- This plan sets no project-specific models, permissions, work schedules, or monitoring targets.

## Verification

[test-skill-files.mjs](../../scripts/test-skill-files.mjs) checks that the catalog mapping covers
every user-facing catalog skill, that the folder tree matches the catalog paths under `core`,
`github`, and `planning`, and that command examples use current menu words. For other changes,
follow [Validation](../../AGENTS.md#validation) in AGENTS.md.
[verify-installed-skills.ps1](../../scripts/verify-installed-skills.ps1) checks installed copies,
and `/harness-schedule` alone shows the live schedules.
