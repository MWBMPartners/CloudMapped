# CloudMapped — handoff

**Updated:** 2026-09-05 · **Branch:** `working/foundation` (tracks `origin/alpha`)

**Goal:** Foundation stage (§233) — governance, documentation, ADRs, CI and
GitHub state, before any product code. §259 puts deep provider work last.

**Status:** Foundation largely complete locally. **Nothing pushed yet.**

## Done

- **§184 preservation** — brief preserved byte-exact in `.claude/` and
  `.openai/`, sha256 recorded, and CI now *enforces* it cannot be edited (§185).
- **Governance** — `.gitignore` hardened (§204); `.dev-team/config.yml` pins the
  plugin's run base to `alpha`, which otherwise would have targeted `main`
  directly and bypassed §194.
- **`PROJECT.md`** — living plan (§186) with decisions D-001…D-008 and open
  gates OG-1…OG-9.
- **Docs** — 23+ of the §188 set in `docs/`, grounded in a verified 9-agent
  survey of the sibling estate rather than the brief's assumptions.
- **ADRs** — 13 records in `docs/adr/` (§189). New convention for the estate.
- **`.claude/`** — `CLAUDE.md`, `MEMORY.md`, standing directives and tasks.
- **CI** — plan-immutability gate, SHA-only action pins (negative-tested),
  4-tier Dependabot, issue/PR templates.
- **GitHub** — 44 labels, 13 milestones, 53 issues, Project #15, branch
  protection on `main` and `release-candidate`.
- **Cross-LLM review (§249)** — R-001 done: 14 findings, 12 confirmed and fixed.

## NEXT

1. Land the last docs (`DEPENDENCIES`, `DIRECT_DISTRIBUTION`), commit, **push**.
2. Act on Codex review R-002 of the ADR set (running).
3. Wiki decision (issue open), then XcodeGen skeleton and MockProvider.

## Blocked — awaiting the owner

OG-1 Sparkle feed URL · OG-2 intAppsAPI sequencing · OG-3 tier-3 schema ·
OG-4 PKG/installer cert · OG-5 **Bunkr scope + ToS** · OG-6 App Group id ·
OG-7 **Apple Team ID** · OG-8 SDK licence · OG-9 pricing.
All are GitHub issues labelled `needs-owner-decision`. **Never guess these.**

## Decisions

Proprietary licence, SDK deferred · protect `main`+`release-candidate` only ·
Integration SDK lives here not in MeedyaSuite-core (§207 over §16) ·
protocol-first endpoints + OAuth layer · XcodeGen (SwiftPM cannot build
app-extension targets) · macOS 15 floor · sandboxed File Provider, rclone only
in the Direct-build service · ADRs at `docs/adr/NNNN-slug.md`.

## Watch out

- Pass `branch=working/<name>` to **every** dev-team skill or §195 is violated.
- §44 File Provider has **zero precedent** in the estate — highest risk item.
- Never describe unbuilt things as built. There is no product code yet.
