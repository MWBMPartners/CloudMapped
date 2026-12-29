# Standing tasks — the §197 checklist

Run after **every logical task**, not at the end of a session. §197 lists these
in order; the notes say what each actually means here. The owner's rules for
*how* the work is run are in `standing-directives.md`. Steps may be reordered or
bundled when that is more efficient (directive 8).

**Throughout the task, not only at the end:** keep `HANDOFF.md` current
(directive 2) and post a progress table of queued tasks and their status
(directive 10).

## 1. Verify

- [ ] **Tests** — run them, paste the output. Not "tests pass".
- [ ] **Static analysis** — build warnings are defects until triaged.
- [ ] **Security checks** — `bash .github/scripts/check-action-pins.sh` if any
      workflow changed; check no secret entered the tree.
- [ ] **Requirement verification** — does this actually satisfy the `§N` it claims to?
- [ ] **Plan integrity** — `shasum -a 256 -c .claude/PROJECT_PLAN_ORIGINAL.sha256`
      (CI does this too, but catching it locally is cheaper).

## 2. Independent review (§249–§251)

- [ ] `codex review --base alpha`, or `codex exec` with steering.
- [ ] Validate each finding against real code — **never apply blind** (§251).
- [ ] Fix every real finding, then **review again. Repeat until a review finds
      nothing** (directive 5).
- [ ] Record findings *and rejections with reasons* in `.openai/REVIEW_LOG.md`.
- [ ] If the work was done by a stand-in AI while the main one was unavailable,
      a **full** review is owed once the main one is back (directive 12).
- [ ] If Codex is genuinely unavailable, §252 applies: record the pending review
      honestly. Unavailability is not a standing excuse.

## 3. Reconcile project state

- [ ] **Issues** — update **each** related issue individually for this task;
      close what is done, referencing the commit; open what was discovered.
- [ ] **Project** — board reflects reality.
- [ ] **Milestone** — correct milestone assigned.
- [ ] **Docs** — updated in the *same* change, not later: every affected `.md`,
      in-app help and guides, and OpenAPI/Swagger if an API exists (directive 7).
- [ ] **ADR** — new decision written, or existing one superseded (never rewritten).
- [ ] **Wiki** — if in use.
- [ ] **`.claude/`** — Claude's memory and context (`CLAUDE.md`, `MEMORY.md`);
      must not contradict the code (§199).
- [ ] **`.openai/` and `AGENTS.md`** — Codex's memory and context, kept in step
      with `.claude/`.
- [ ] **`HANDOFF.md`** — regenerate; overwrite, never append. Written so a fresh
      session with no chat history can carry on from it alone.

## 4. Land it

- [ ] Commit — Conventional Commits, scope, body explaining *why*, issue refs.
- [ ] Push to the working branch (`working/foundation`). The plugin's
      auto-commit is **local only** and never pushes.
- [ ] **No new pull request.** One pull request to `alpha`, created later
      (directive 11).
- [ ] Monitor CI; inspect failures; fix; repush. Repeat until green or genuinely
      blocked by something external — and say which.

## Before stopping

- [ ] No open decision gate was silently resolved.
- [ ] Nothing unbuilt is described as built (§11 of `CLAUDE.md`).
- [ ] Working tree clean, or everything left uncommitted is explained in the handoff.
