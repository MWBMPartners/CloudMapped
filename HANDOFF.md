# CloudMapped — handoff

**Updated:** 2026-09-05 · **Branch:** `working/foundation` (tracks `origin/alpha`, pushed, CI green)

**Goal:** Foundation stage (§233) — governance, documentation, ADRs, CI and
GitHub state, before any product code. §259 puts deep provider work last.

**Status:** **Foundation complete** (22 issues closed). Phase 1 begun. CI green.

## Done

- **§184 preservation** — brief preserved byte-exact in `.claude/` and
  `.openai/`, sha256 recorded, and CI now *enforces* it cannot be edited (§185).
- **Governance** — `.gitignore` hardened (§204); `.dev-team/config.yml` pins the
  plugin's run base to `alpha`, which otherwise would have targeted `main`
  directly and bypassed §194.
- **`PROJECT.md`** — living plan (§186) with decisions D-001…D-008 and open
  gates OG-1…OG-9.
- **Docs** — all 25 of the §188 set in `docs/`, grounded in a verified 9-agent
  survey of the sibling estate rather than the brief's assumptions.
- **ADRs** — 13 records in `docs/adr/` (§189). New convention for the estate.
- **`.claude/`** — `CLAUDE.md`, `MEMORY.md`, standing directives and tasks.
- **CI** — plan-immutability gate, SHA-only action pins (negative-tested),
  4-tier Dependabot, issue/PR templates.
- **GitHub** — 44 labels, 13 milestones, 53 issues, Project #15, branch
  protection on `main` and `release-candidate`.
- **Cross-LLM review (§249)** — R-001 (14 findings, 12 fixed) and R-002 (23
  findings, all accepted) complete, with corrections swept through every
  affected document. See `.openai/REVIEW_LOG.md`.
- **Code** — `CloudMappedCore` builds and tests green in CI: §36 capability
  intersection, §65 fourteen-state journal, §13 version axes. 23 tests.
- **App** — `project.yml` generates and builds unsigned in CI; `minos 15.0`
  verified in the binary. No App Group (OG-6) and no Team ID (OG-7), by design.
- **D-009** — S3 and SFTP ship before Bunkr; roadmap restructured to match.

## NEXT

1. **#54 S3 transport** — URLSession layer, multipart execution, streaming
   download with ranges, then the §151 conformance run. Signing, request
   building, error mapping and multipart planning are done and tested offline.
2. **#55 SFTP** — decide native Swift versus `scp` first; D-007 confines
   subprocesses to the Transfer Service, so native is strongly preferred.
3. §155 entity tables on the SQLite store; wire the journal store to it.
4. Act on Codex review R-005 of the S3 and persistence code.

**Needs one manual action from the owner:** create any page once at
<https://github.com/MWBMPartners/CloudMapped/wiki>, then
`scripts/publish-wiki.sh` publishes the four authored pages. GitHub has no API
for a wiki's first page (#17).

## Blocked — awaiting the owner

OG-1 Sparkle feed URL · OG-2 intAppsAPI sequencing · OG-3 tier-3 schema ·
OG-4 Service deployment model · OG-5 **Bunkr scope + ToS** · OG-6 App Group id ·
OG-7 **Apple Team ID** · OG-8 SDK licence · OG-9 pricing.
All are GitHub issues labelled `needs-owner-decision`. **Never guess these.**

## Decisions

Proprietary licence, SDK deferred · protect `main`+`release-candidate` only ·
Integration SDK lives here not in MeedyaSuite-core (§207 over §16) ·
protocol-first endpoints + OAuth layer · XcodeGen chosen (SwiftPM has no
app-extension target type, so an Xcode project is required) · macOS 15 floor · sandboxed File Provider, rclone only
in the Direct-build service · ADRs at `docs/adr/NNNN-slug.md`.

## Watch out

- Pass `branch=working/<name>` to **every** dev-team skill or §195 is violated.
- §44 File Provider: **nothing found to reuse** in any surveyed repository —
  highest-risk item in the brief.
- Never describe unbuilt things as built. There is no product code yet.
