# CloudMapped — handoff

**Updated:** 2026-09-23, about 21:30 UK time · **Branch:** `working/foundation`
(ahead of `alpha`, all pushed; latest code commit `3a0ff16` is green in
CI) · **Written by:** Claude Code, in a cloud session.

## How to resume in a fresh session

Paste this as the first message:

> Read `HANDOFF.md`, then `.claude/standing-directives.md` and
> `.claude/standing-tasks.md`, and carry on from "Next".

Then read `PROJECT.md` (the living plan) before anything substantial. The rules
in `.claude/CLAUDE.md` load automatically.

## 29 December 2026

- GitHub billing is fixed; `governance` and `security` pass.
- `swift` is now started by hand only. Build and test on the Mac:
  `workstation.py run cloudmapped-swift` and `cloudmapped-xcode`.
- The extra `CloudMapped-native-xcode` folder is gone; its work is in
  `working/foundation`. PR 75 is closed unmerged; the branch `working/native-xcode` is kept.
- PR 76 is merged. The intermittent SFTP test hang (#77) is fixed: 577 tests,
  0 failures, five runs in a row on the Mac.
- Check, test and build on the Mac with `scripts/check.sh`. The
  `cloudmapped-xcode` runtime profile passes again; its package cache was
  rebuilt and will block again if that cache is cleared.
- Decisions from D-014 are in `docs/decisions/`.

## Where things stand

**No product code has changed since 2026-09-05.** The last session (today) only
updated the owner's standing rules and this handoff — see "Done today".

- **Platform library:** builds; **577 tests, 0 failures** on the Mac and in CI.
  Transfer engine survives interruption at any point, sorts out unfinished work
  on startup, one owner per job, eases off a struggling service.
- **S3:** complete, passes the shared test suite every provider must pass.
  **Never run against a real S3 bucket** — only a strict pretend one.
- **SFTP:** complete, passes the same suite, and runs against Apple's own SFTP
  server on the Mac on every test run. **Never run over a real network.** Two
  known limits of the protocol are tracked, not claimed fixed (#71, #72).
- **Database:** keeps file identities between runs (3 of the 17 record kinds).
- **Desktop app:** only a window saying the product is not built yet.
- **Nothing signed, notarised or released.** Notarisation needs one
  app-specific password (#70).

## Next — in this order

1. **Codex review due at 00:08 (owner's timing).** Scope: everything since the
   last review, including today's rule changes. Fix real findings, review
   again, repeat until clean; record in `.openai/REVIEW_LOG.md`. Still pending
   from before: **R-004** (the 25 documents in `docs/`) and **R-012** (the
   transfer engine once it drives a real provider end to end).
2. **Full documentation sweep** (standing directive 7), queued not started:
   every `.md`, in-app help, `.claude/`, `.openai/`, wiki source. No API or
   web-based part exists yet, so no OpenAPI/Swagger work is due.
3. **#72** — sweep up part-finished SFTP uploads, using the same careful
   "what really happened?" logic the transfer engine already has. Never a
   tidier that deletes by age.
4. **#74** — run S3 and SFTP against a real service over a real network.
   Until then, never say either "works" without that caveat.
5. **#73** — keep a quiet SFTP connection alive during a long transfer.
6. **#63** — end-to-end checks on large S3 uploads; also unlocks resuming an
   S3 download.
7. Pick up an interrupted large upload where it stopped, not from scratch.

## Queue status

| Task | Status |
|---|---|
| Update standing rules and tasks (2026-09-23 list) | Done, pushed |
| Device-wide AI-fallback + plain-English rule | Written; **owner must run the installer on the Mac** (below) |
| Handoff for a clean restart | Done, pushed |
| Codex review (00:08) | Waiting |
| Full documentation sweep | Queued |
| #72, #74, #73, #63 | Queued, in that order |

## Done today (2026-09-23)

- `.claude/standing-directives.md` rewritten as the single home for the
  owner's rules: plain English with no jargon, handoff kept current as you go,
  Opus in sequence for deep analysis and planning, Sonnet/Haiku to build (Opus
  if complex), use the plugins, review until clean, one branch and no pile of
  pull requests, work on your own and ask early, progress tables, and hand over
  to another AI tool if one runs out. Nothing that was there before was removed.
- `.claude/standing-tasks.md`, `.claude/CLAUDE.md` and `AGENTS.md` point at
  those rules and were kept in step. New `.openai/README.md` so Codex finds
  them. `.claude/HANDOFF.md` points here.
- `scripts/device-rules/` holds the device-wide rule and an installer.

## Needs the owner

- **Run once on the Mac:** `bash scripts/device-rules/install.sh` — adds the
  AI-fallback and plain-English rules to `~/.claude/CLAUDE.md` and
  `~/.codex/AGENTS.md`. Safe to run again; keeps a backup.
- **Wiki (#17):** create any page once at
  <https://github.com/MWBMPartners/CloudMapped/wiki>, then run
  `scripts/publish-wiki.sh`. GitHub has no way to do the first page by script.
- **Open questions, never to be guessed:** OG-1 update feed address · OG-2
  intAppsAPI order · OG-3 tier-3 limits · OG-4 how the background Service is
  installed · OG-5 **Bunkr scope and terms** · OG-6 App Group name · OG-8 SDK
  licence · OG-9 pricing. Each is a GitHub issue labelled
  `needs-owner-decision`.

## Watch out

- **A cloud session cannot build, test or run Codex** — no Swift and no
  `codex` there. Code work, the tests and the Codex review belong on the Mac
  (Xcode at `/Applications/Xcode.app`; prefix commands with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`).
- Pass `branch=working/<name>` to **every** `dev-team` plugin run, or it
  makes its own branch (violates §195).
- §44 File Provider: **nothing found to reuse** in any surveyed repository —
  highest-risk item in the brief.
- Never merge to `main` without asking. No new pull requests — one to `alpha`,
  later.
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
rerun remain pending. The runtime-profile adaptation described below is now
complete; all unrelated configuration and historical records are preserved.

## Integrated into working/foundation — 22 October 2026

At the owner's request, working/foundation was fast-forwarded to f89fa14,
retaining both migration commits and their history. The existing uncommitted
hybrid-guidance additions in AGENTS.md and .claude/CLAUDE.md were saved and
restored as uncommitted additions. Their older instruction to preserve the
XcodeGen specification is superseded by D-013's approved native-project policy;
the other editor/package guidance remains. No push or cloud action occurred.
The isolated migration worktree and branch remain preserved; no cleanup was done.
Previously reported build/test results apply to the identical tracked project;
this integration did not rerun builds or package tests.

## Native workstation profile integration completed

The obsolete generated-project inclusion option was removed from the installed
cloudmapped-xcode profile. All other settings match the preserved prior copy.
The installed plan and unsigned Release run passed (20261022-221231-fb9c9c78),
and independent Codex comparison found no additional configuration change.
