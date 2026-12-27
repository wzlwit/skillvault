---
name: harness-review
description: "[broad|list] Alone: review your changes. Text: review that scope. Review current-project changes for blocking issues with one independent reviewer, the newest Claude Opus model, restarting when local files change and skipping rounds that change only documentation or configuration; a second reviewer, GPT, and a whole-repository Full pass run only when asked, and broad adds the Full pass and also reports minor and existing issues. Shorthand: /hn-review. Overlaps with pr-review on general review, differential-review on security, and harness-dev, whose development loop runs the same passes; PR URLs delegate to pr-review."
metadata:
  author: wzlwit
  version: "2.0.0"
argument-hint: "[broad|list] [<scope>]"
---

# Harness Review

`/harness-review` reviews current-project changes with one independent reviewer, the newest Claude
Opus model. A second reviewer, GPT, joins only when asked. A whole-repository Full pass follows only
when it's turned on and no new findings appear. A round that changed only documentation or
configuration starts no Changes reviewer. PR URLs delegate to `pr-review`.
`/hn-review` is chat shorthand for the same topic, not a separate skill or folder.

Menu words are the actions in brackets. A first word that is a menu word, or exactly 3 or 4 leading letters
of one, selects that action when the rest of the request fits it; otherwise ask. Several matches show choices
and run nothing. Anything else is text, and no input at all is the skill alone. Matching never applies to
skill names, targets, paths, or other arguments, and never changes an action's arguments, permissions, or
confirmations. This is conversational routing, not script argument parsing.

| Input | What happens |
| --- | --- |
| Alone | [Reviews](./references/workflow.md) the current changes now, ahead commits plus working changes, at the `blocking` level |
| Text | [Reviews](./references/workflow.md) that scope at `blocking`: a folder or file, a commit range such as "since main", a task ID, "security", "both reviewers", "full pass", "both on full", "changes only", or "review anyway"; a PR URL goes to `pr-review` |
| `broad [<scope>]` | [Reviews](./references/workflow.md) at the `broad` level, which also reports minor and existing issues and adds the Full pass, auditing the whole repository |
| `list` | Shows past review results; starts nothing |

- **Alone** acts at once, because the target is fixed: committed work ahead of the comparison branch
  plus staged, unstaged, and untracked changes, at `blocking`, with the Claude Opus reviewer alone
  and no Full pass, unless the project turns on the second reviewer (`runner.secondReviewer: true`)
  or the Full pass (`runner.fullPass: true`). When everything that changed since the last review is
  documentation or configuration, it starts no Changes reviewer and returns `Skipped` with the
  changed files, or runs a turned-on Full pass alone (owner decision, 2026-11-05); Skipped Rounds in
  the runtime guide lists the file types and what still gets reviewed, such as AI instruction files.
  The loop runs until nothing more is found. Its report ends with one line naming the text uses: a
  folder, file, commit range, task ID, "security", "both reviewers", "full pass", or "review anyway"
  to review that way, or a PR URL.
- **Text** follows the same [review procedure](./references/workflow.md) at `blocking`. A folder or
  file guides the reviewers (`-Scope`). "since <ref>" sets the comparison base (`-BaseRef`), and
  "since HEAD" reviews only working changes. A task ID names that task as the scope and reviews its
  bound coding repository when it has one; a registered repository ID such as `R-001` selects that
  repository (`-RepositoryRef`). "security" adds the security methodology to the same passes
  (`-SecurityReview`). The second reviewer is off by default (owner decision, 2026-12-27):
  "both reviewers" adds GPT to the Changes pass (`-SecondReviewer`). The Full pass is off by default
  too (owner decision, 2026-10-28): "full pass" adds it with the Claude Opus reviewer alone
  (`-FullPass`), and "both on full" adds it and runs both reviewers in both passes (`-FullPanel`).
  "changes only" (`-ChangesOnly`) skips it even when the project turns it on. "review anyway"
  (`-ReviewAnyway`) runs the Changes review even when only documentation or configuration changed.
  Words combine, as in "security since main" or "broad changes only". With no changes at all, a
  review without the Full pass returns `NoChanges` and starts no reviewer; with it, the Full pass
  runs alone, so `broad` on a clean tree audits the whole repository. A PR URL loads `pr-review`
  with the same level, security, and Full pass request.
- **`broad`** maps to `-ReviewLevel broad` for the current changes or the scope that follows it.
  `blocking` reports only what blocks merging the change or completing its task, and its Full pass,
  when on, looks only for what the change breaks elsewhere. `broad` reports every issue with
  evidence, including minor and pre-existing ones, and turns the Full pass on, which audits the whole
  repository. Either level keeps the loop going until it finds nothing more; Review Levels in the
  runtime guide defines both.
- **`list`** shows past review results, newest first, from the board's run history and linked
  reports, without launching a reviewer.
- Apply `/rules apply` and project instructions, then the `harness-runtime` guide's Script Permissions and
  Agent Fallback, Runner Inheritance, and Reuse or New procedures.
- The coordinator repeats the round, Changes and then Full when it's on, until no supported unfixed
  issues remain: findings go through the existing dev/proposal workflow, and review resumes after
  fixes without a new request. Only a stable clean round with no outstanding issues completes the
  request; a `Skipped` round, whose earlier findings were all in the files it changed, counts as
  clean. Unavailable fixes, access, or validation leave it pending or blocked.
- Keep snapshots, read-only permissions, and up to two passes per snapshot. Inadequate coverage is
  blocked, not clean. Local edits restart review up to twice; continued edits return `Partial`.
- One independent read-only reviewer runs each pass by default: the newest allowed Claude Opus model
  (owner decision, 2026-12-27). The second reviewer is the newest allowed GPT model, with Astra
  before the other GPT tiers. It joins the Changes pass only when the request asks for both
  ("both reviewers") or the project sets `runner.secondReviewer: true`, and both passes only for
  "both on full" or `runner.fullPanel: true`. When no Claude Opus model is usable, it reviews
  instead. With `runner.secondReviewer: false`, it never joins. The session's or project's own model
  never replaces a listed reviewer. The scheduled refresh keeps the default list current; approved
  runner-context profiles or `allowedModels` fix it instead, and `/harness-setup policy list limits`
  shows it. Reviewers run at `max` effort or the highest the CLI accepts, and two run at the same
  time unless `maxParallelReviewers` is 1. Unavailable models are skipped at no cost. A pass with
  both reviewers is clean only when both are clean and blocked when either is. The result says when
  only one ran. PR review keeps its single approved profile.
- When the session runs the reviewers as its own sub-agents, it starts only the Claude Opus sub-agent
  in each pass, unless both are asked for. It sets each one's model explicitly to the newest one that
  the host offers in that family, unless the list is fixed, with `max` effort, instead of leaving the
  host's default. It starts no Changes reviewer for a round that changed only documentation or
  configuration unless asked to review anyway, and it runs the Full pass only when it's on. It starts
  them in the background as read-only general-purpose agents, never the Code Review agent type, whose
  launch switches the whole chat so that switching back stops every running agent. It then ends its
  turn and reads each result as it arrives, so it can answer the user meanwhile.
- Security guidance joins the same passes, not an extra pass. Existing budgets, limits, and
  pause/stop requests apply; no permissions are added. Do not add a fixer or busy-loop on unchanged code.
- Use `/grilling` in the attended coordinator only for a consequential design or risk choice;
  workers never launch interviews, and grilling never replaces independent review.
