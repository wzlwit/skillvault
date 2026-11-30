# ADR: Repository and Catalog

- Status: Accepted
- Date: 2026-11-30 (consolidates decisions from 2026-09-18 to 2026-11-30)
- Decision owner: Zhaolong Wang
- Scope: How SkillVault stores, describes, licenses, versions, documents, and checks its skills.

## Context

SkillVault is a public catalog of Copilot skills. Its repository holds the skill sources, the
catalog, the documentation, and the local checks. This architecture decision record (ADR) states
how they work; [AGENTS.md](../../../AGENTS.md) applies it to every task.

## Decisions

### 1. 1.0.0 baseline (owner decision, 2026-11-30)

The owner squashed the Git history into one commit and removed all earlier tags. Every native skill
restarted at 1.0.0 with a `<skill>/v1.0.0` tag. The 35 earlier ADRs and 3 review records became
the 8 topic ADRs. The repository keeps no earlier history. Reason: the repository, its versions,
and its ADRs describe only the current design.

### 2. Layout

`skills/<category>/<skill>/` holds each bundle, with no `public` level; `skills/core/` holds the
management skills. `templates/` holds scaffolds outside the catalog, and `scripts/` holds
automation. `README.md` and `AGENTS.md` stay at the root, and skill guides stay in their bundles,
so installed copies are complete. The eight project copies in `.github/skills/` are committed on
purpose; keep them unless the owner asks otherwise (owner decision, 2026-10-20). Reason: an extra
level separated nothing, and scaffolds are not skills.

### 3. Catalog and descriptions

`catalog.json` is sorted by `name`, and each entry has only `name`, `description`, `path`, and
`version`. Every public skill has an entry, and its `name` and `version` agree with `skill.json`,
which holds all other metadata. A skill has one description, identical in `catalog.json`,
`skill.json`, and the `SKILL.md` frontmatter; change all three together. When skills overlap
materially, each description names the other skill and the shared work. Reason: a small index is
fast to read, and one text cannot drift.

### 4. Skill sources (owner decisions, 2026-09-30 and 2026-10-01)

- **Native:** the owner's own skill.
- **Native from other skills** (owner decision, 2026-10-16): new text in SkillVault's own words.
  `skill.json` lists each original, with its commit, under `origins`. An origin can be private;
  nothing else private goes into the skill.
- **Reference:** only `skill.json`, with `install.strategy: upstream` and the `upstream` repository,
  path, and version `latest` unless the author sets a pin. Installation fetches the original.
- **Adapted:** the adaptation under the original's name, with `install.strategy: adapted` and the
  merged `upstream.commit`. `SKILL.md` keeps the original text unchanged in one
  `<!-- upstream:begin -->` ... `<!-- upstream:end -->` section. Only a different workflow takes a
  new name; a renamed adaptation has no `origin` variant and never installs beside its original.
- **Guide:** SkillVault's own guide that links to an original that cannot install as one skill. It
  copies no files and installs like a native skill.

Installation picks the adaptation; `origin` installs the original. Reason: each type keeps its
rights and its update path clear.

### 5. External and adapted skills

Do not change an external-source skill (one whose metadata names an upstream author or source) or
its catalog entry unless the owner asks. Report the needed change, and put overlap notes in the
native counterpart. Change an adapted skill only on its wrapper side: `SKILL.md` outside the marked
section, and files that SkillVault added. Reason: refresh replaces the section and merges the
original's files automatically only while SkillVault leaves them unchanged.

### 6. Licenses (owner decisions, 2026-10-20)

The repository has no LICENSE file: the skills are public, and all rights are reserved. Five skills
are MIT on purpose: `rules`, `schedule-manage`, `skillvault-author`, `skillvault-discover`, and
`skillvault-install`. Other native skills, SkillVault guides, and the new-skill template declare
`license: null`. Adapted skills keep their originals' licenses. Copy upstream files only when their
license permits it; access alone gives no right to redistribute. Reason: others can reuse the
SkillVault tooling, and the owner keeps the rest.

### 7. Versions (owner decision, 2026-10-01)

A native skill's version changes with the change, in `skill.json`, `catalog.json`, and `SKILL.md`
metadata together:

| Change | Version |
| --- | --- |
| Wording, typos, docs, tests, or an internal change; nothing works differently | No change |
| Bug fix; it works the same way | Patch |
| Adds something; old use still works | Minor |
| Removes or renames an action or option, changes a default, or changes a saved file format | Major |

Changes between two tags take one step, the largest. A new native skill starts at 1.0.0. Adapted,
reference, and guide skills stay `null`. `version` is a non-empty string or explicit `null`;
`latest` is an installation policy. Reason: the version tells users whether behavior changed.

### 8. Tags and pins

Tag each version `<skill>/vX.Y.Z` on the commit that contains it, only when the owner asks for a
commit or push, and push the tags with it. Installations default to `latest`; `vX.Y.Z` pins a copy
to its tag, and refresh leaves pins alone. Reason: a pin installs from a tag.

### 9. Management topics

`skillvault-install` manages installed copies, including `refresh`; `skillvault-discover` searches,
evaluates, and explains; `skillvault-author` writes sources. `/sv-<topic>` is chat shorthand only,
with no alias or shortcut bundles. Installation changes no source except refresh's adaptation
merges, and authoring never installs. Reason: the bootstrap needs discovery but not authoring, and
typed shortcuts never show in the `/` list.

### 10. Authoring

Text after `/skillvault-author` runs the [upsert procedure](../../../skills/core/skillvault-author/references/upsert.md)
in a checkout that the read-only resolver verifies. It edits an existing skill, and it creates one
only when the verified catalog shows that it is absent; an ambiguous or inaccessible target is not
absent. Authoring commits or publishes only on request. Reason: the workflow, not the user, finds
out whether a skill exists.

### 11. Documentation

- `docs/` holds plans in `docs/plans/`, ADRs in `docs/plans/decisions/`, and evaluations in
  `docs/evaluations/`. Plans and guides describe the present state.
- ADRs are kept by topic and state the current decisions in current names. A new decision updates
  the topic ADR that it changes, or adds a topic ADR (owner decision, 2026-11-30).
- A public-safe evaluation goes in `docs/evaluations/<candidate>.md`, one per canonical source,
  unless the user asks for chat only. Evaluations keep the skill and command names they were
  written with; a rename fixes only their links (owner decision, 2026-10-14).
- Spell out each acronym at first use, except ones that readers know better than the full term and
  products known by their short form (owner decisions, 2026-10-15).
- Handoff notes are working notes: save them in the system temporary folder or a path that the
  user names, never under `docs/`. Long work continues in a new session from a handoff note.

Reason: readers find the current design in one place, and evaluations stay true to what they saw.

### 12. Instruction files

`AGENTS.md` holds only what every task needs and links to the rest. `SKILL.md` holds what every
use needs and says when to read each linked reference. A SkillVault reference over 100 lines starts
with a `Contents:` line. Reason: these files load on every use.

### 13. Validation (owner decisions, 2026-10-20)

There is no continuous integration (CI): every check runs locally. Run the cheapest check that
proves the change, as the [validation table](../../../AGENTS.md#validation) says. Run the Python
tests of `powerbi-test` and `powerbi-localize` by hand when those skills change.
`package-lock.json` resolves from the public npm registry. Reason: the owner chose local checks.

## Alternatives Not Chosen

- MIT or Apache-2.0 at the root, a GitHub Actions workflow, or Python tests in `test-all.ps1`: the
  owner reserves the rights and keeps all checks local.
- Discovery merged into another topic: hides evaluation and mixes the bootstrap with authoring.
- A lock file regenerated through a company npm feed: npm records the feed's address.

## Consequences

- A copy pinned to a removed tag stays as it is; reinstall it at `latest` or a current tag.
- Managed copies recorded a source revision from the earlier history. Update them once from the
  baseline, so that refresh has a merge base.
- A clone made before the baseline cannot merge the new history; replace it with a new clone.

## References

- [Installation and refresh ADR](./2026-11-30-installation-and-refresh-adr.md)
- [Command conventions ADR](./2026-11-30-command-conventions-adr.md)
