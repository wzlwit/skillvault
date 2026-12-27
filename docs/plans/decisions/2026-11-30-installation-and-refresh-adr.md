# ADR: Installation and Refresh

- Status: Accepted
- Date: 2026-11-30 (consolidates decisions from 2026-09-15 to 2026-10-14)
- Decision owner: Zhaolong Wang
- Scope: How SkillVault installs, coordinates, refreshes, and cleans skill copies.

## Context

`skillvault-install` installs skills from a verified checkout or a GitHub download and keeps them
current. Manual and scheduled runs can use one checkout or runtime at the same time, and adapted
skills must follow their originals. This architecture decision record (ADR) keeps the decisions; the
[installation guide](../../../skills/core/skillvault-install/references/install.md) and the
[refresh guide](../../../skills/core/skillvault-install/references/refresh.md) own the procedures.

## Decisions

### 1. Scopes and one copy per skill

`global` copies go to `~/.copilot/skills/`, `project` copies to `<repo>/.github/skills/`, and
`session` makes no copy. An omitted scope uses `install.defaultScope`, else `project`. Reusable
catalog skills default to `global`; a project copy is for a pinned or customized copy. Runtime
siblings share one scope. Scope gives availability, not approval, and a changed default moves no
copies. Before an installation, check both scopes, and ask whether to move a copy from the other
scope; keep two only for a reason that the user confirms. An adaptation never installs beside its
original. Reason: a reusable skill selects its target when it runs, and two copies load twice.

### 2. Source and metadata

Installation uses an explicit checkout or the known `C:\repos\skillvault`, after verification, never a
cache or another session's clone, and it never changes that checkout. Without a checkout, it downloads
the selected skills from one GitHub revision to a temporary folder, installs them, and deletes the
download (owner decision, 2026-12-27). `latest` copies the current files, including uncommitted work;
a pin reads the skill's tag. The installer copies files, never links, and records the source and
committed Git tree in `.skillvault-install.json`. `update` brings managed copies up to the source and
keeps pins. Reason: the user approves the source, and a computer that only uses skills needs no clone.

### 3. Current copies only

Keep one current copy per canonical name, with no archives, recovery folder, or retention rules.
Replacement, migration, and uninstall keep originals in the system temporary folder only while they
run; success or a verified rollback discards them. A failed rollback reports its temporary path and
keeps the originals. A former name retires only after its replacement verifies. Reason: backups
beside skills appeared in skill discovery, and the owner rejected archive storage.

### 4. Shared ownership

Cooperating runs share one user-wide claim registry (`~/.copilot/skillvault/ownership`). A claim
lists checkout or runtime paths in read or write mode, and it is active while its process holds a
lock file. Development, validation, and review hold their checkout exclusively; independent
reviewers can share one stable snapshot. Running bundles and their dependencies hold read claims;
installation, migration, uninstall, and refresh take write claims. A conflict returns `Busy` with
the owner, and the update waits: it never stops workers, and `-Force` does not bypass it. Worktrees
are separate resources, and symbolic links and junctions are refused. Reason: a controller's own
lock does not stop another controller or a manual update.

### 5. Stopped claims and older runtimes

Any later run removes a stopped claim that held only reads, because reads leave nothing partial. A
stopped claim that held a write returns `NeedsRecovery` to writers, and to readers of that write,
until the owner confirms that its worker stopped. Claims never expire by age. Participating
runtimes declare `ownershipProtocol`. An older runtime without it cannot prove that it is idle, so
its update needs stopped workers and `-ConfirmStopped` on the exact command, never saved for
scheduled runs. Reason: age cannot prove that a worker stopped.

### 6. Runtime interfaces

Executable bundles declare the interfaces that they provide (`runtimeInterfaces`) and require
(`requiredInterfaces`), with exact versions, apart from package versions. Before launch, admission
checks the same-scope bundles. A mismatch blocks the launch and names the companion updates, but
installs nothing. Reason: equal package versions do not prove that bundles work together.

### 7. Refresh

`/skillvault-install refresh` runs once; `/harness-schedule refresh <duration>` schedules it.

1. It merges upstream changes into adapted skills in its own clone, then commits and pushes when
   the credentials permit (owner decision, 2026-09-30). The same commit updates the repository's own
   copy in `.github/skills/` when that copy equaled its source before the merge (owner decision,
   2026-12-27). It never force-pushes, pushes the owner's commits, or commits in the owner's
   checkout.
2. It updates the recorded checkout when Git can do so cleanly. Then it updates managed global
   `latest` copies and merges changes made in them from the recorded base.

A conflict or a failed push defers that item and changes nothing. Refresh skips pinned copies and
other project copies, isolates failures per skill, and opens no sign-in prompt. It cannot replace
its own helpers while they run. Reason: adaptations stay current, and no work is lost.

### 8. Contention retries

A scheduled refresh retries a `Busy` target 1, 10, and 30 minutes after each previous attempt.
Each attempt frees its scheduler slot. A retry covers only the original targets with an unchanged
source and metadata. Recovery needs, older runtimes, dependencies that refresh holds, and Git or
copy failures get no retry. After the third retry, the target waits for the regular schedule. A
manual refresh makes no retries. Reason: a short conflict does not wait a full interval, and no
process sleeps in the slot.

### 9. Clean

`clean` finds copies that load twice or conflict and shows overlaps. It changes nothing until the
user picks findings, and it fixes them through the existing steps. It removes only copies that
SkillVault installed, and never a skill only because it overlaps. Reason: the user decides.

### 10. Bootstrap installers

`scripts/install-global.ps1` and `scripts/install-global.sh` globally install the one list in
`scripts/bootstrap-skills.json`, with `schedule-manage` on every platform. They replace a changed
or pinned copy only with `-Force` (`--force` in Bash). `scripts/setup.ps1` installs the same list from
a temporary GitHub download, and installs named skills for decision 2. The Bash installer runs the
PowerShell one when `pwsh` exists; without it, Bash changes nothing while a runtime bundle is
installed. Reason: one list costs less than a rule per platform, and Bash cannot check ownership.

### 11. Copies after source development

After validated skill-source development, update the affected managed `latest` copies in global
scope and the current project, plus selected targets (standing owner instruction). Preview the
targets, use the verified checkout and the guarded installer, update companions together, and check
parity with `scripts/verify-installed-skills.ps1`. Keep pinned or customized copies, other projects,
live state, and schedules. A request for source only skips this. Reason: source validation alone
does not update installed copies.

## Alternatives Not Chosen

- Backup archives with retention limits: the owner rejected the storage and upkeep.
- Claim expiry by age, or forced takeover: neither proves that workers stopped.
- One lock for all worktrees of a repository: blocks independent checkouts.
- Versioned runtime snapshots, or one version for all skills: adds lifecycle work, or couples
  unrelated updates.
- A refresh that sleeps between retries, or retries without limit: holds the slot, or never ends.

## Consequences

- An update can wait for a busy runtime, and unattended updates stop at older runtimes.
- After a verified replacement, no older copy remains; reinstall an earlier version from its tag.
- A partial installation needs its companion updates before work starts.

## References

- [Shared ownership](../../../skills/planning/harness-runtime/references/runtime.md#shared-ownership)
- [Refresh retries](../../../skills/planning/harness-schedule/references/scheduler.md#refresh-contention-retries)
- [Repository and catalog ADR](./2026-11-30-repository-and-catalog-adr.md)
