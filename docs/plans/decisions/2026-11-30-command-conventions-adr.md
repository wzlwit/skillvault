# ADR: Command Conventions

- Status: Accepted
- Date: 2026-12-09 (consolidates decisions from 2026-09-23 to 2026-12-09)
- Decision owner: Zhaolong Wang
- Scope: How users call SkillVault's own skills: names, input routing, options, hints, approval
  questions for harness changes, quiet script runs, and retired names.

## Context

The `/` picker shows full skill names and about the first 80 characters of each description, and it
shows `argument-hint` only after a pick. An AI agent can turn plain words into script parameters,
so most options and aliases add things to learn but no power.

## Decisions

### 1. Alone, text, and menu

A skill with a menu routes input in three ways (owner decisions, 2026-10-09):

- **Alone** (no input) acts at once only on a fixed target. `/harness-review` reviews the current
  changes, and `/pr-review` reviews the watched PRs that changed. `/pr-publish` commits after one
  question, pushes, and publishes the branch's PR. Other skills alone show where things stand and
  offer the next step, asking once. When the target comes from the conversation, the skill asks
  first.
- **Text**, anything that is not a menu word, does the skill's main job.
- **Menu** words are only the other actions, one outcome each, with no aliases. A skill with no
  other action keeps one or two quick-navigation words, such as `closed` and `all` in
  `harness-decide`.

Reason: a fixed-target command is the request. Elsewhere, looking first is the common case.

### 2. Action prefix matching

A first word can be a menu word or exactly 3 or 4 leading letters of one. It selects that action
when the rest of the request fits it. Otherwise the agent asks. Several matches show choices and run
nothing. Matching never applies to skill names, targets, paths, options, or other arguments. A short
form skips no approval and adds no confirmation.

| Topic | Input | Action |
| --- | --- | --- |
| `skillvault-discover` | `exp` or `expl` | `explain` |
| `skillvault-install` | `upd` or `upda` | `update` |
| `skillvault-install` | `ref` or `refr` | `refresh` |
| `harness-dev` | `que` or `queu` | `queue` |

Reason: the owner asked for short forms. A unique prefix needs no alias list and does not guess at
typing errors.

### 3. Names and shorthand

Multi-word skill names end in their main verb. Single-word names such as `rules` and `dri` stay.
Registered names are full. `/hn-<x>` means `/harness-<x>`, and `/sv-<x>` means `/skillvault-<x>`,
as chat shorthand only, with no folders, registrations, or `/sv-<verb>` shortcuts. `clean` means
the same in each skill: show stale things that the skill owns, then remove them after one question.
`remove` means to leave a list.

Reason: the picker shows full names, and a typed shortcut never autocompletes.

### 4. One owning topic per workflow

Each workflow has one owning topic, and other topics delegate to it. For example, `/harness-review`
sends PR URLs to `pr-review`, and `harness-schedule` owns SkillVault schedules, including PR review
and refresh. A name change alone does not change approvals.

Reason: one owner gives one behavior and one place to change it.

### 5. Concise commands

Defaults cover the common case (owner decision, 2026-10-08). An option exists only when plain words
cannot do its job, such as a required input, a safety hold, or a choice that scheduled runs need.
The agent maps plain words to the script
parameter, such as `hold`, `follow-up of <id>`, `as new <name>`, or
`auto <name> worker <flow> every <duration>`. Script parameters, check codes, and helper steps stay
out of menus, examples, and summaries. `--apply` still answers a question, but no example shows it.

Reason: plain words carry the same input and work the same way in every command.

### 6. Hints and descriptions

`argument-hint` uses synopsis notation: literal action names, `<value>`, `[optional]`, `a|b`, and
`...`. A menu skill keeps two brackets, menu words and then the kind of text, as in
`[broad|list] [<scope>]`. Its description starts with the same bracket, then `Alone:` and `Text:`,
within 80 characters: `[broad|list] Alone: review your changes. Text: review that scope.` A noun
after `Alone:` means the skill shows something; a verb means it acts.
[validate-skill-files.mjs](../../../scripts/validate-skill-files.mjs) checks this.

Reason: the picker shows the lead before a pick and the hint only after it.

### 7. Install selectors

In `/skillvault-install`, a name without `*` selects one skill exactly, in any letter case.
`name*`, `*name`, `*name*`, and `*` show their matches and ask once. No exact match installs
nothing. `uninstall` uses the same
[selector rules](../../../skills/core/skillvault-install/references/install.md#parameters), plus
the numbers from `list`.

Reason: an exact name never installs a different skill.

### 8. Ask Once for harness changes

A harness command that changes saved state shows the change and
[asks once](../../../skills/planning/harness-runtime/references/runtime.md#ask-once), **Save now**
or **Hold** (owner decisions, 2026-10-08). A fully specified change, such as
`/harness-monitor accept <id>` or a schedule target with a duration, `off`, or `on`, acts at once.
With no answer, a monitor or test declaration saves after 1 minute. Other changes hold, because they
start or stop automatic work, change limits, clear a pause, or move or delete data. An offered
schedule starts only on a yes. Commands outside the harness keep their own confirmations.

Reason: what an unanswered change can do sets its default.

### 9. Quiet script runs

Run routine scripts in the current terminal or tool, with no extra window or focus change where the
host supports it. Wait for one-shot scripts and keep their exit status and output. If a task really
needs a new window, start it in the background. Show interactive UI only on request or for
authentication, consent, or manual input, and say which window and account it uses
(owner decisions, 2026-12-09). When a command has no verified no-window option and can't start in
the background, use an approved non-GUI alternative, or explain and wait for permission.
Unattended launches have no window and no Git credential prompts. The
[core rules](../../../skills/core/rules/references/core.md) hold this guidance for all skills.

Reason: windows interrupt routine work, but a hidden or detached run can lose results and prompts.
A named window and account show the user where to act.

### 10. Retired names

Retired skill, command, and action names stay retired: agents do not accept, advertise, or
reintroduce them (owner decisions, 2026-10-07 and 2026-10-09). Only the installer's former-name map
(`Get-SkillFormerNames` in
[skill-files.ps1](../../../skills/core/skillvault-install/scripts/skill-files.ps1)) and the
bootstrap legacy lists keep them, to replace old installed copies. Retired names include their
`/hn-` and `/sv-` forms, and no `/skv-` form is current. A retired action word is text. `run` is no
longer an action, and `list` is one only where a menu shows it. Alone or text does each other word's
job, unless parentheses name the word that replaced it.

| Use | Retired names; retired action words |
| --- | --- |
| `harness-setup` | `harness`, `hn`, and `harness-` with `project`, `init`, `root`, `loc`, `context`, `management`, `ref`, `link`, `policy`, `restrict`, or `fallback`; `init`, `migrate`, `context`, `link`, `loc` (`root`) |
| `harness-dev` | `harness-work`, `harness-task`, `harness-test`; `now` (`<id> now`), `add`, `update` (`upsert`), `next` (`queue`) |
| `harness-decide` | `harness-decision`; `explain`, `record` |
| `harness-schedule` | `harness-timer`, `pr-review-timer`; `set`, `migrate`, `disable`, `resume` (`off`, `on`) |
| `harness-monitor` | `declare`, `check`, `task` (`accept`) |
| `harness-write` | `harness-doc`, `harness-comms`, `harness-report`, `harness-report-create`; `upsert`, `create`, `update` |
| `pr-watch` | `pr-review-add`, `pr-review-list`, `pr-review-remove`; `add` |
| `pr-publish` | `upsert`, `preview` |
| `schedule-manage` | `schedule-manager`; `remove`, `uninstall` (`delete`) |
| `skillvault-install` | `skillvault-` with `installation`, `list`, `uninstall`, `refresh`, `fresh`, or `sync`; `install`, `catalog` |
| `skillvault-discover` | `skillvault-` with `discovery`, `search`, `evaluate`, or `key-points`; `search`, `evaluate`, `eval` |
| `skillvault-author` | `skillvault-` with `authoring`, `source`, `upsert`, or `remove`; `upsert`, `create`, `update` |
| `rules` | `rules-core`; `upsert`, `add`, `update`, `modify`, `core` (`apply core`) |
| `jarvis-metrics`, `kpi-dashboard`, `openapi-spec` | `jarvis-metrics-create`, `kpi-dashboard-design`, `openapi-spec-generation` |

The review level `critical` is now `blocking`, and `runner.criticalReview` is
`runner.secondReviewer`; the runtime still reads saved old values. The `.skillvault-install.json`
marker and upstream folder names stay.

Reason: every chat loads skill descriptions, and an old name there invites use of a topic that is
gone.

## Alternatives Not Chosen

- **Alone always runs the verb in the name.** It spends credits and can pick the wrong item.
- **Every alone command that acts asks first.** It slows review and publishing.
- **Keep aliases or old words for a release.** They only add things to learn.
- **Register `hn-*` or `sv-*` names.** Short names are cryptic when the picker shows only names.

## Consequences

- A menu change updates the action list, hint, description lead, and routing table together.
  Durable instructions use full action words, because a new action can make a short form ambiguous.
  [test-skill-files.mjs](../../../scripts/test-skill-files.mjs) checks the examples in decision 2.
- The agent must tell a menu word from text. In a rare collision, such as `/hn-dev test the login
  flow`, it asks.

## References

- [AGENTS.md](../../../AGENTS.md), the [topic plan](../2026-09-16-topic-skill-refactor.md), and
  [Command Contracts](../2026-09-15-harness-command-and-record-contracts.md#command-contracts)
- [Repository and catalog ADR](./2026-11-30-repository-and-catalog-adr.md) and
  [review and development loop ADR](./2026-11-30-review-and-development-loop-adr.md)
