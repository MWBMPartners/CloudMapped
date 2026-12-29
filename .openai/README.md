# `.openai/` — context for Codex (and any other non-Claude assistant)

Codex reads [`../AGENTS.md`](../AGENTS.md) automatically. This folder holds
what Codex needs beyond that. Kept in step with `.claude/` (§199): if one
changes, the other changes in the same commit.

| File | What it is |
|---|---|
| `PROJECT_PLAN_ORIGINAL.md` | Codex's copy of the original brief. Byte-identical to the one in `.claude/`. **Never edit** — CI checks it. |
| `REVIEW_LOG.md` | Every cross-model review (R-001…), what it found, what was fixed, what was rejected and why. Pending reviews are listed at the bottom. |

## Shared with Claude — read these, they apply to you too

| Path | Why |
|---|---|
| [`../HANDOFF.md`](../HANDOFF.md) | Where the work is right now and what comes next. **Start here after any restart or handover.** Keep it current as you go. |
| [`../.claude/standing-directives.md`](../.claude/standing-directives.md) | The owner's rules for how work is run, written for any assistant. |
| [`../.claude/standing-tasks.md`](../.claude/standing-tasks.md) | The checklist to run after every piece of work. |
| [`../.claude/MEMORY.md`](../.claude/MEMORY.md) | Hard-won facts that are not obvious from the code. |
| [`../PROJECT.md`](../PROJECT.md) | The living plan: decisions, open questions (OG-n), status. |

If you are standing in because Claude Code is unavailable, say so in each
commit message and in `HANDOFF.md`. Claude runs a full review of that work when
it is back (standing directive 12).
