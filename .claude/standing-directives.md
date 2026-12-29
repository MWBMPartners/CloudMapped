# Standing directives

How the owner wants work run here. These sit above convenience and below the
brief's non-negotiables (§254–§257). **This file is the single home for these
rules.** `CLAUDE.md` and `AGENTS.md` point here, so Claude, Codex or any other
assistant reads the same list.

Last revised: 2026-09-23, at the owner's request.

## 1. Plain English, no jargon

When reporting back or explaining anything, do not use technical jargon. It can
confuse even technically skilled people. Explain in easy, plain English.

When a technical word really is needed (a file name, a function, a standard),
use it and then say in ordinary words what it means and why it matters. More
words are fine if they make the meaning clearer. This does not lower the
standard of the work — only how it is explained.

## 2. Keep the handoff up to date as you go

Update `HANDOFF.md` (repo root — see `.claude/HANDOFF.md` for why it lives
there) **during** the work, not just at the end. At any moment a new session
with no chat history must be able to read it and carry on. This matters even
more because of rule 11 (switching between AI tools).

## 3. Think hard, plan carefully, spend wisely

- Think deeply about the work before starting it, and use workflows (several
  AI helpers organised by a script) to plan and do the work.
- **Deep analysis and deep planning:** use Opus helpers, one after another
  rather than all at once, so each builds on the last. (At the time of writing
  the latest Opus is cheaper than, and at least as good as, the latest Fable.)
- **Building:** use Sonnet or Haiku, whichever fits the job. If the building
  work is complex, use Opus.
- The aim is to use tokens and usage credits efficiently while still producing
  correct, top-quality code. **GIRFT — get it right first time.**

## 4. Use the plugins

Use the `dev-team` plugin freely for any of this work, and for suggesting fixes,
tweaks, improvements and new features. Use it (and the `codex` plugin) to have a
*different* AI check the work: plan and build with Claude, check with Codex — or
the other way round. Remember `CLAUDE.md` §4: pass `branch=working/<name>` on
every `dev-team` run.

## 5. Every piece of code is reviewed until clean

All code goes through Codex review. Findings are fixed automatically, then Codex
reviews again, and this repeats **until the review finds nothing**.

"Fixed automatically" still means each finding is checked against the real code
first (§251). A finding that turns out to be wrong is not applied — it is
written down with the reason in `.openai/REVIEW_LOG.md`, and that counts as
dealt with.

## 6. After every piece of work

See `standing-tasks.md` for the full checklist. In short:

- Commit and push to the working branch (the one that will later go to `alpha`).
- Update the related GitHub issue(s), each one individually, for that task.
- Update Claude's memory and context in `.claude/`.
- Update Codex's memory and context in `.openai/` (and `AGENTS.md`).
- Update the handoff.

## 7. Thorough documentation

Keep **all** documentation up to date: every `.md` file, the in-app help and
guides, and everything in `.claude/` and `.openai/`.

- If the project offers an API (a way for other programs to talk to it), keep
  its OpenAPI/Swagger description (a standard, machine-readable description of
  that API) up to date.
- If the project has web-based parts and no Swagger UI (a web page for browsing
  that API description), add one, set up so it also works on ordinary shared web
  hosting with no Docker.
- **Today CloudMapped has neither an API nor any web-based part**, so the last
  two points do not apply yet. They apply the moment one is added (for example,
  the Service in `docs/SERVICE_ARCHITECTURE.md`, if it grows a network API).

## 8. Order the work sensibly

Feel free to reorder these steps or bundle some together when that is more
efficient. The outcome matters, not the order.

## 9. Work on your own; ask early, and only when you must

- Keep moving. Do not stop after each block to ask whether to continue.
- Only stop when you need an **explicit** decision or approval from the owner.
  Then say simply what you need and why.
- **Raise questions up front**, before you need the answers, batched together —
  not one at a time as you bump into them. The answer can then arrive while
  other work carries on.
- After asking, carry on with everything that does not depend on the answer.
- If you hit an open gate (OG-n) mid-task, do everything that does not depend on
  it, then ask. Never guess it.
- If usage limits are reached, pause and resume where you left off rather than
  cutting corners to finish faster.

## 10. Frequent progress updates

Report progress often, as a table listing each queued task and its status.

## 11. One working branch, no pile of pull requests

Do not create several pull requests. Stacked pull requests can trip over each
other when merged. Commit everything to the one working branch
(`working/foundation`), which will go to `alpha` through a single pull request
created later.

## 12. If an AI tool runs out, hand over — then come back

If one AI service (Claude Code, Codex or any other) or its helpers becomes
unavailable or runs out of usage credits, hand the work to another suitable one
— **as long as it can pick up without losing context or progress**. That is
what an up-to-the-minute `HANDOFF.md` is for.

- Do not tie this to particular tools; use whatever suitable one is available.
- Switch back to the main one for the project (Claude Code here) as often as
  possible.
- This is reasonably safe because work is already cross-checked by a different
  AI (rule 5), which should catch differences in approach. Even so, when the
  main one is back, run a **full** review of what was done while it was away.
- Say in the handoff and the commit which tool did the work.

## 13. Prefer being right to being fast

GIRFT — get it right first time (§2, §260). Understand before implementing;
check the actual current APIs rather than recalling them; design the failure
behaviour and the tests before the happy path.

This does not mean avoiding iteration. It means not shipping a guess.

## 14. Verify, do not assert

Run the command and paste the output. Test the negative case, not just the
positive one — a check that never fails is worse than no check, because it
reports success. When a reviewer disagrees with you, check the code before
deciding who is right; when they are right, fix it and record it.

## 15. Do not invent facts about the estate

Claims about sibling repositories must come from something actually read. The
brief itself contains several premises the survey contradicted — it is
authoritative about *intent*, not about the current state of other codebases.

## 16. Say what is not done

Report what was skipped, what is blocked and what is uncertain. Scaling work
down is the owner's call. A confident summary that hides a gap costs far more
than the gap did.

Never describe unbuilt things as built.
