# CloudMapped — handoff

**Updated:** 2026-09-05 · **Branch:** `working/foundation` (tracks `origin/alpha`, pushed, CI green)

**Goal:** Foundation stage (§233) — governance, documentation, ADRs, CI and
GitHub state, before any product code. §259 puts deep provider work last.

**Status:** Foundation complete. Phase 1 well under way. **577 tests, 0
failures**, all four CI workflows green.

S3 is a complete provider passing the shared conformance suite. The transfer
engine survives being interrupted at any point — write-ahead record, four honest
answers to "what happened?", and deletion deliberately absent from the list
except where proven. A startup sweep resolves what was unfinished. One owner at
a time per job. Rules for trying again, and for easing off a service having a
bad time. Downloads carry on from where they stopped — but only when the result
can be proven afterwards. Uncertainty has somewhere to go other than a guess.

**SFTP is now a complete provider too**, passing the same shared suite, and it
is the only one driven against a real server — Apple's own, on this machine, over
a pipe. Written natively in Swift on `swift-nio-ssh`, the project's first and
only outside dependency, pinned exactly (D-011, D-012).

That real server earned its keep. Cross-model review R-011 used it to show that
a shortcut part way along a path escaped the folder the user chose: the old check
read the TEXT of the path, and text is not where an operation lands. Eighteen
findings, all accepted. Two cannot be closed inside version 3 of the protocol and
are recorded as known limits (#71, #72) rather than described as fixed.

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
- **#54 S3 is done** — a complete provider passing §151's conformance suite
  (11 demonstrated, 1 correctly refused, 0 failures), plus a pretend S3 that
  speaks the real protocol so the whole thing runs offline on every commit.
  Reviewed as R-006: fifteen defects found, all fixed. **Never run against a
  real bucket.**
- **§155, first three tables** — accounts, files and folders, and a register of
  transfers. File identities now survive the app closing, which is what stops a
  rename looking like a delete plus a fresh upload.

## NEXT

1. **#72 sweep up part-finished uploads.** R-011's fix stopped an unknown
   outcome deleting a finished temporary file — right, and it means `.part`
   files now accumulate on purpose. They need the same reconciliation the
   transfer engine already does, not a tidier that deletes by age.
2. **#74 run both providers against a real service over a real network.**
   Neither ever has. S3 has never touched a real bucket; SFTP has only ever
   spoken to a server on this machine down a pipe. Until this exists, no claim
   that either "works" should be made without that qualification.
3. **#73 keepalive**, so a long transfer over a quiet connection is not dropped
   — every avoidable drop turns into a reconciliation rather than a retry.
2. **#59** — multipart, resume and move as callable operations. SFTP resumes by
   byte offset and S3 by part number, so an API shaped around one will fit the
   other badly; design it with both in the room.
3. **#63** — checksums on multi-part uploads, so a large file gets the same
   end-to-end verification a small one now has. This also unlocks resuming a
   download from S3, which today requires a fingerprint that S3 rarely supplies.
4. Multipart session adoption on recovery, so an interrupted large upload
   continues rather than starting again.

**Needs one manual action from the owner:** create any page once at
<https://github.com/MWBMPartners/CloudMapped/wiki>, then
`scripts/publish-wiki.sh` publishes the four authored pages. GitHub has no API
for a wiki's first page (#17).

## Blocked — awaiting the owner

OG-1 Sparkle feed URL · OG-2 intAppsAPI sequencing · OG-3 tier-3 schema ·
OG-4 Service deployment model · OG-5 **Bunkr scope + ToS** · OG-6 App Group id ·
OG-8 SDK licence · OG-9 pricing.

**Closed 2026-09-05:** ~~OG-7~~ (the Apple Team ID is in the repository's secrets
and CI confirms it by name — see #70; only an app-specific password for
notarisation is missing), ~~OG-10~~ (D-011, SFTP ships without RSA) and ~~OG-11~~
(D-012, `swift-nio-ssh` accepted as the first outside dependency).

The rest are GitHub issues labelled `needs-owner-decision`. **Never guess these.**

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

## Native project migration — 22 October 2026

Isolated branch working/native-xcode, based on 3a0ff16. Original checkout and
uncommitted guidance preserved. See docs/NATIVE_XCODE_MIGRATION.md for actual
checks, limits and next steps. Local commits only; no push, PR, merge or cloud
build authorised. Owner declined sending source to Claude: cross-provider
review remains pending. Existing product handoff above is historical.

CloudMapped native local validation is complete within unsigned scope: clean
Release and Debug builds passed; package regression suite 577/577 passed;
secret scan clean; separate Codex review found no actionable issues. CI now
uses tracked inputs. Claude review, remote CI/discovery and signed release
rerun remain pending. The installed runtime profile needs its old
--include-generated option removed when this branch is adopted, with separate
review of that operational-config change. No original checkout was altered.
