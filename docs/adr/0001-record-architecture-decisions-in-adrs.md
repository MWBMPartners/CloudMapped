# 1. Record architecture decisions in ADRs

- **Status:** Accepted
- **Date:** 2026-09-04
- **Decision ID:** D-008
- **Brief:** §189, §1(9)

## Context

§189 mandates architecture decision records at `docs/adr/`, and §1 requires
that significant decisions are documented and that ADRs are *created or
superseded* as understanding changes.

Nothing in the surrounding tooling or estate will do this for us:

- **No house precedent exists.** A verified survey of iHymns, Go2My.Link,
  SIGNula.id, projectBookIT and WebMS-Intra found **zero** ADR files and zero
  `adr/` directories. Decisions in those repositories live in long-form
  CHANGELOG prose, numbered rules in `.claude/CLAUDE.md`, roughly seventy
  `.claude/<topic>-plan.md` files, `DEV_NOTES.md`, and workflow banner comments.
- **The dev-team plugin will not write them.** It records decisions only in
  `PROJECT.md ## Decision log`, and none of its skills — including
  `dev-team-docs`, whose scope covers readme, api, reference, docstrings,
  changelog, guides and architecture — writes to `docs/adr/`.

So CloudMapped is setting this convention rather than following one, and the
convention has to be written down or it will not survive contact with a busy
week.

## Decision

Architecture decisions are recorded as numbered Markdown files:

```text
docs/adr/NNNN-kebab-case-slug.md
```

- **Numbers are permanent and never reused**, including for abandoned drafts.
- **Status** is one of `Proposed`, `Accepted`, `Rejected`,
  `Superseded by ADR-NNNN`, or `Deprecated`. `Rejected` is deliberately in the
  list: an option that was considered and turned down is worth an ADR when the
  reasoning would otherwise be re-litigated, because the reasoning is the point,
  not the outcome.
- **ADRs are never deleted and never rewritten to match a later decision.**
  §189 says supersede, not erase. To change a decision, write a new ADR and set
  the old one's status to `Superseded by ADR-NNNN`, with a link. The old file
  keeps its original reasoning intact, exactly as §185 treats the original brief.
- Each ADR states its **Decision ID** (`D-NNN`) where it corresponds to a row in
  `PROJECT.md ## Decision log`, and cites the **brief sections** it derives from.
- Each ADR carries **Consequences**, including the ones the project would rather
  not have. An ADR listing only benefits is not finished.
- Where a decision is blocked, it names the **open gate** (`OG-N`) rather than
  guessing. A gate is never closed by an ADR written on the project's own
  authority.

`PROJECT.md ## Decision log` indexes decisions the **owner** took: one row per
`D-NNN`, linking to its ADR. The log says *what* was decided; the ADR says *why*,
and what it costs.

Not every ADR has a `D-NNN` row. Decisions derived directly from the brief —
where the project is recording an architectural consequence rather than choosing
between options put to the owner — are indexed only in
[`docs/adr/README.md`](README.md) and carry no Decision ID. Both indexes are
maintained; neither is optional.

## Consequences

- Reasoning survives its author. This matters more than usual here: the project
  is executed largely by AI agents across sessions that do not share memory, and
  an undocumented rationale is indistinguishable from an arbitrary choice to the
  next agent — which is exactly how sound decisions get silently reversed.
- Two places record every decision, so they can drift. Mitigated by requiring the
  `PROJECT.md` row and the ADR to land in the same commit, and by the §197
  after-every-task checklist.
- CloudMapped diverges from its sibling repositories. That is a deliberate cost
  of following §189, accepted rather than overlooked, and recorded in
  `PROJECT.md` under deliberate divergences.
- Superseded ADRs accumulate. This is intended: the history of a decision is
  frequently more useful than its current state, particularly when revisiting a
  constraint that has since changed.

## A worked example of superseding

Suppose D-006's macOS 15 floor later proves untenable because a required File
Provider capability is macOS 26-only:

1. Write `docs/adr/00NN-raise-macos-deployment-floor-to-26.md`, `Accepted`,
   explaining the capability that forced it and what it costs in install base.
2. Edit **only the status line** of `0007-macos-15-deployment-floor.md` to
   `Superseded by ADR-00NN`, with a link. Leave every other word alone — the
   original reasoning was correct given what was known then, and that is the
   record worth keeping.
3. Update the `PROJECT.md ## Decision log` row to point at the new ADR.

## Open questions

None. This ADR is self-contained.
