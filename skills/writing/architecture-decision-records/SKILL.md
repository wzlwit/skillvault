---
name: architecture-decision-records
description: Write or review architecture decision records. Use for ADRs, significant technology choices, design trade-offs, decision history, or superseding an accepted architectural decision. Overlaps with grilling on trade-offs, planning-with-files on decision notes, harness-decide on decision history, and harness-write on reader-facing rationale; focuses on lasting rationale and supersession.
metadata:
  author: Seth Hobson
  maintainer: wzlwit
  version: null
---

# Architecture Decision Records

Adapted from Seth Hobson's ADR skill (`https://github.com/wshobson/agents`,
`plugins/documentation-generation/skills/architecture-decision-records`), MIT; see
`UPSTREAM-LICENSE`. The original's templates and examples are in the Original section below.
Where it differs, the SkillVault rules above it win: save records as in Save Location, not the
original's `docs/adr/`; write the files directly instead of installing `adr-tools`; and use the
original's examples for structure only, not their historical claims.

Record why a consequential technical choice was made, not just what the implementation
does. Routine fixes and configuration edits do not need new decision records by default.

## Save Location

For a new ADR, use the first applicable destination:

1. The file or directory the user supplied for this request.
2. The target project's established ADR location, from its instructions, ADR index, or existing
   decision records.
3. `plans/decisions/` under the project's documentation root, discovered from project instructions,
   documentation configuration, README links, and existing content. Reuse `doc/` or `docs/` rather
   than creating a competing root.
4. `<project-root>/docs/plans/decisions/` when no documentation root is established. Create the
   directory when writing the record; this unambiguous fallback needs no location argument or
   extra prompt.

Resolve relative destinations against the target project's root, not the skill's installation
folder; global installation changes availability, not where records are saved. If both `doc/` and
`docs/` exist, follow the documented or used root and ask only if conventions remain ambiguous.
Keep an existing ADR in place unless the user requests a move, and do not relocate other projects'
records as part of this fallback.

## Workflow

1. Read the existing ADR index, template, and any governing design sections. Identify the
   decision owner, current status, scope, and relevant code or authoritative references.
2. Separate facts, constraints, alternatives, assumptions, and open decisions. Ask only for
   decisions the user must make. Do not turn a deferred question into an accepted decision.
3. Resolve the destination using Save Location above and use the repository's format and
   numbering. If no format exists, use a short Markdown record with status, context, decision,
   alternatives, consequences, and supporting links.
4. Draft with `Proposed` status unless acceptance is explicitly established. Include the
   chosen option's real costs, compatibility concerns, and reversibility; do not invent
   measurements, approval, deployment dates, or benefits to make the decision sound stronger.
   Keep the record short and easy to follow: state each point once and link supporting
   material instead of copying it. Spell out each acronym in full where it first appears in the
   record, as in Azure DevOps (ADO). Skip acronyms that readers know better than the full term:
   common ones such as URL, PDF, JSON, or HTML, and product or service names that go by their short
   form, such as DAS or PACS. Titles and headings may keep the short form, and a later `humanizer`
   pass keeps the expansions.
5. Preserve accepted history. When a decision changes, write a new record and link the
   superseded one, updating its status and index as authorized. Do not silently rewrite the
   rationale of an accepted record to match today's preference.
6. Read the finished record as a future maintainer: can they identify the decision, reasons,
   alternatives rejected, consequences, and unresolved questions without the chat? Check
   links, numbering, status consistency, and code-derived facts with the cheapest useful checks.
7. Report the record path, status, related records, and remaining decisions. Writing an ADR
   does not authorize implementation, commits, PRs, or notification to other people.

## Fit

- `grilling` resolves choices before documentation; `humanizer` can improve prose afterward
  without changing facts or status.
- `harness-decide` shows open/recent decision bulletins and keeps a compact CSV register; this
  skill owns the full architectural rationale and superseding ADRs.
- `harness-write` turns verified rationale into feature guides, onboarding, and troubleshooting
  material, referencing accepted records without replacing decision history or changing statuses.
- No CLI, external service, template bundle, or automatic hook is required by this skill.

## Supporting Research

For supporting research, inspect an explicit source first; otherwise use local evidence,
configured accessible internal sources, then authoritative external sources only as needed.
Keep private details out of public searches. This order never expands working permissions,
replaces an unavailable explicit target, or overrides a stricter source-specific procedure.

## Original

<!-- upstream:begin -->
<!-- Original: https://github.com/wshobson/agents plugins/documentation-generation/skills/architecture-decision-records at 6bd882757248cbe78282d8625b61fec169bf3045. Refresh replaces this section; put SkillVault changes outside it. -->

# Architecture Decision Records

Comprehensive patterns for creating, maintaining, and managing Architecture Decision Records (ADRs) that capture the context and rationale behind significant technical decisions.

## When to Use This Skill

- Making significant architectural decisions
- Documenting technology choices
- Recording design trade-offs
- Onboarding new team members
- Reviewing historical decisions
- Establishing decision-making processes

## Core Concepts

### 1. What is an ADR?

An Architecture Decision Record captures:

- **Context**: Why we needed to make a decision
- **Decision**: What we decided
- **Consequences**: What happens as a result

### 2. When to Write an ADR

| Write ADR                  | Skip ADR               |
| -------------------------- | ---------------------- |
| New framework adoption     | Minor version upgrades |
| Database technology choice | Bug fixes              |
| API design patterns        | Implementation details |
| Security architecture      | Routine maintenance    |
| Integration patterns       | Configuration changes  |

### 3. ADR Lifecycle

```
Proposed → Accepted → Deprecated → Superseded
              ↓
           Rejected
```

Before drafting a standard, lightweight, or Y-statement ADR, read [decision templates](references/decision-templates.md).

Before drafting a deprecation ADR or RFC, read [deprecation and RFC templates](references/deprecation-rfc-templates.md).

## ADR Management

### Directory Structure

```
docs/
├── adr/
│   ├── README.md           # Index and guidelines
│   ├── template.md         # Team's ADR template
│   ├── 0001-use-postgresql.md
│   ├── 0002-caching-strategy.md
│   ├── 0003-mongodb-user-profiles.md  # [DEPRECATED]
│   └── 0020-deprecate-mongodb.md      # Supersedes 0003
```

### ADR Index (README.md)

```markdown
# Architecture Decision Records

This directory contains Architecture Decision Records (ADRs) for [Project Name].

## Index

| ADR                                   | Title                              | Status     | Date       |
| ------------------------------------- | ---------------------------------- | ---------- | ---------- |
| [0001](0001-use-postgresql.md)        | Use PostgreSQL as Primary Database | Accepted   | 2024-01-10 |
| [0002](0002-caching-strategy.md)      | Caching Strategy with Redis        | Accepted   | 2024-01-12 |
| [0003](0003-mongodb-user-profiles.md) | MongoDB for User Profiles          | Deprecated | 2023-06-15 |
| [0020](0020-deprecate-mongodb.md)     | Deprecate MongoDB                  | Accepted   | 2024-01-15 |

## Creating a New ADR

1. Copy `template.md` to `NNNN-title-with-dashes.md`
2. Fill in the template
3. Submit PR for review
4. Update this index after approval

## ADR Status

- **Proposed**: Under discussion
- **Accepted**: Decision made, implementing
- **Deprecated**: No longer relevant
- **Superseded**: Replaced by another ADR
- **Rejected**: Considered but not adopted
```

### Automation (adr-tools)

```bash
# Install adr-tools
brew install adr-tools

# Initialize ADR directory
adr init docs/adr

# Create new ADR
adr new "Use PostgreSQL as Primary Database"

# Supersede an ADR
adr new -s 3 "Deprecate MongoDB in Favor of PostgreSQL"

# Generate table of contents (to a separate file, so the hand-written
# index and guidelines in README.md are not overwritten)
adr generate toc > docs/adr/toc.md

# Link related ADRs
adr link 2 "Complements" 1 "Is complemented by"
```

## Review Process

```markdown
## ADR Review Checklist

### Before Submission

- [ ] Context clearly explains the problem
- [ ] All viable options considered
- [ ] Pros/cons balanced and honest
- [ ] Consequences (positive and negative) documented
- [ ] Related ADRs linked

### During Review

- [ ] At least 2 senior engineers reviewed
- [ ] Affected teams consulted
- [ ] Security implications considered
- [ ] Cost implications documented
- [ ] Reversibility assessed

### After Acceptance

- [ ] ADR index updated
- [ ] Team notified
- [ ] Implementation tickets created
- [ ] Related documentation updated
```

## Best Practices

### Do's

- **Write ADRs early** - Before implementation starts
- **Keep them short** - 1-2 pages maximum
- **Be honest about trade-offs** - Include real cons
- **Link related decisions** - Build decision graph
- **Update status** - Deprecate when superseded

### Don'ts

- **Don't change accepted ADRs** - Write new ones to supersede
- **Don't skip context** - Future readers need background
- **Don't hide failures** - Rejected decisions are valuable
- **Don't be vague** - Specific decisions, specific consequences
- **Don't forget implementation** - ADR without action is waste
<!-- upstream:end -->
