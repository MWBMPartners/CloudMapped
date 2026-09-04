# Standing tasks — the §197 checklist

Run after **every logical task**, not at the end of a session. §197 lists these
in order; the notes say what each actually means here.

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
- [ ] Record findings *and rejections with reasons* in `.openai/REVIEW_LOG.md`.
- [ ] If Codex is genuinely unavailable, §252 applies: record the pending review
      honestly. Unavailability is not a standing excuse.

## 3. Reconcile project state

- [ ] **Issues** — close what is done, referencing the commit; open what was discovered.
- [ ] **Project** — board reflects reality.
- [ ] **Milestone** — correct milestone assigned.
- [ ] **Docs** — updated in the *same* change, not later.
- [ ] **ADR** — new decision written, or existing one superseded (never rewritten).
- [ ] **Wiki** — if in use.
- [ ] **`.claude/` and `.openai/`** — context must not contradict the code (§199).
- [ ] **`HANDOFF.md`** — regenerate; overwrite, never append; keep under ~40 lines.

## 4. Land it

- [ ] Commit — Conventional Commits, scope, body explaining *why*, issue refs.
- [ ] Push. The plugin's auto-commit is **local only** and never pushes.
- [ ] Monitor CI; inspect failures; fix; repush. Repeat until green or genuinely
      blocked by something external — and say which.

## Before stopping

- [ ] No open decision gate was silently resolved.
- [ ] Nothing unbuilt is described as built (§11 of `CLAUDE.md`).
- [ ] Working tree clean, or everything left uncommitted is explained in the handoff.
