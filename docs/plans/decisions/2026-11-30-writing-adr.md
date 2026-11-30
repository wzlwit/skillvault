# ADR: Writing

- Status: Accepted
- Date: 2026-11-30 (consolidates decisions from 2026-09-15 to 2026-10-15)
- Decision owner: Zhaolong Wang
- Scope: How `harness-write` drafts reports, feature documentation, and stakeholder communications.

## Context

People need reports, guides, and short messages about owners and dates. A report can show unchecked
data, a guide can describe a plan as running code, and a message can go out too early or name the
wrong owner.

## Decisions

### 1. One writing topic

`harness-write` drafts and updates docs, trackers, meeting invites, emails, and reports in the
session. It needs no initialized harness and adds no runtime action, renderer, or task store. Plain
words give the kind, audience, location, and thread; `slots` is the only menu word. All kinds share
one set of evidence and approval rules.

### 2. Evidence and honest outcomes

Claims, status, dates, owners, and links come from current evidence. Owners come from authoritative
records, explicit statements, or the user; authorship and org charts only suggest candidates. The
skill reuses an existing draft, reads each write back, and reports Draft, Saved, Verified, or
Validated honestly. Missing evidence or checks leave a Draft, so readers can trust the label.

### 3. Drafts only

The skill never sends mail, sends or updates invites, shares pages, changes link permissions,
deletes items, or publishes without an explicit request for that action. Commits, pushes, and pull
requests need separate approval. The user sends, because a sent item cannot be taken back.

### 4. Reports dispatch to one platform

A report request selects one route (Power BI, Grafana, Jarvis, web, or query) and loads only that
specialist. `kpi-dashboard` supplies reusable metric and layout guidance, and `jarvis-metrics` owns
Jarvis metric sources and widgets. Tracked local work goes through `/harness-dev`, and a design is
not a created, validated, or published report. Platform tools differ, so the skill reuses them.

### 5. Reports do not start monitoring

On request, the skill prepares a verified JSON exporter and offers a declaration to
`/harness-monitor`, which owns checks and incidents. A dashboard is not a monitor input.

### 6. Evidence-grounded feature documentation

A full feature set uses the page template as page roles, not a page count. Onboarding guides,
troubleshooting guides, and focused updates change only the pages they need. Docs separate
implemented, planned, and unverified behavior, and an unresolved essential step is never shown as
ready. Design records keep decisions but do not teach new readers.

### 7. Location, audience, and final pass

Docs go to an explicit path, then the coding repository's documentation convention, then
`docs/guides/<feature>/`. The audience (internal, partner, or public) limits content. The
`humanizer` pass is the last prose edit, and fact, link, and diagram checks follow it, because a
style pass can change meaning.

### 8. Acronyms at first use

Docs and messages spell out each acronym where it first appears, except ones readers know better
than the full term. Never guess an expansion (owner decisions, 2026-10-15).

### 9. Safe communication drafts

An email that names a thread by its exact subject is a reply-all draft. The skill re-reads a draft
before it overwrites it and adds meeting attendees in Outlook on the web as a draft, because
Microsoft Graph can send invitations. Working files are uniquely named temporary files, deleted
when done, because they can hold other people's details.

### 10. `slots` ranks meeting times offline

`slots` compares meeting times read-only. A bundled script ranks saved free/busy data; it checks
working hours and lunch in each attendee's time zone, excluded dates, and the organizer's own hold.
Time-zone arithmetic by hand is easy to get wrong.

## Alternatives Not Chosen

- Separate doc, tracker, meeting, email, and report skills: they would repeat the shared rules.
- A `send` action: the riskiest step would be one command away.
- A universal reporting engine or copies of every platform guide: installed text is not a tool.

## Consequences

- The skill supplies procedures, a page template, and one script, not a mail, calendar, or report
  client. Without host tools it gives paste-ready content and says what it did not do.
- `scripts/test-harness-write.ps1` covers the slot ranking script.

## References

- [harness-write](../../../skills/planning/harness-write/SKILL.md), with its
  [report](../../../skills/planning/harness-write/references/report.md),
  [doc](../../../skills/planning/harness-write/references/doc.md), and
  [communications](../../../skills/planning/harness-write/references/comms.md) workflows
- [kpi-dashboard](../../../skills/data/kpi-dashboard/SKILL.md) and
  [jarvis-metrics](../../../skills/monitoring/jarvis-metrics/SKILL.md)
- [Harness plan](../2026-09-15-harness-command-and-record-contracts.md)
- [Monitoring decision record](./2026-11-30-monitoring-adr.md)
