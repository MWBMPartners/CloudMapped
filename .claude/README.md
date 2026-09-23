# `.claude/` — agent context for CloudMapped

This directory is **tracked in git deliberately**, matching house practice
across the MWBM estate: the project's operating rules are part of the project,
not part of one person's machine. Only `settings.local.json` is ignored.

§199 requires that this context never contradicts the actual code. If you change
how the project works, change these files in the same commit.

| File | Auto-loaded | What it is |
|---|---|---|
| `CLAUDE.md` | **Yes** | Standing rules every session must follow. Start here. |
| `PROJECT_PLAN_ORIGINAL.md` | No | The immutable original brief (§184). **Never edit** — CI enforces this. |
| `PROJECT_PLAN_ORIGINAL.sha256` | No | Checksums proving the above is unaltered. `shasum -a 256 -c` it. |
| `standing-directives.md` | No | The owner's operating rules for how work is run here. |
| `standing-tasks.md` | No | The after-every-task checklist (§197), in runnable form. |
| `MEMORY.md` | No | Durable facts that were expensive to learn and are not obvious from the code. |
| `settings.json` | — | Enables the `dev-team` and `codex` plugins for this repository. |
| `HANDOFF.md` | No | Pointer to the real handoff at the repo root, and why it lives there. |

## Related context elsewhere

| Path | Why it is there |
|---|---|
| `../PROJECT.md` | The living plan (§186) — decisions, open gates, status. **Repo root**, because the dev-team plugin owns it. |
| `../HANDOFF.md` | Resume card. **Repo root** deliberately: it is written to be read cold by *any* assistant, including Codex, so it must not hide inside a Claude-specific directory. |
| `../.openai/` | Codex's copy of the brief, `REVIEW_LOG.md` recording the mandatory cross-model reviews (§249), and a `README.md` index for Codex. |
| `../AGENTS.md` | Codex's equivalent of `CLAUDE.md`. Keep the two in step. |
| `../scripts/device-rules/` | The owner's device-wide rules (AI-tool fallback, plain English) and a script that installs them into `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md` on the Mac. |
| `../docs/adr/` | Why decisions were made, and what they cost (§189). |
| `../.dev-team/config.yml` | Plugin behaviour, with every value cited to a brief section. |
