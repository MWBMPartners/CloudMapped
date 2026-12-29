# CloudMapped

**Cloud storage as a native drive.**

CloudMapped is a native remote-storage, transfer, synchronisation and
orchestration platform for macOS, together with a reusable runtime that other
MWBM applications can embed without requiring CloudMapped Desktop to be
installed.

> ### Status: Foundation. Nothing ships yet.
>
> There is no installable software, no release, no build and nothing to
> download. The platform library builds and its tests pass; the desktop
> application does not exist. Nothing on this wiki describes shipped software.

---

## What this wiki is, and is not

This wiki is an **orientation layer**. It exists to help a human find the right
document quickly and understand how the pieces relate.

**It is not a source of truth.** Every authoritative statement lives in the
repository, under version control, reviewed in pull requests and covered by CI.
Where this wiki and the repository disagree, **the repository is right** and the
wiki is stale — please fix it.

| Question | Where the answer actually lives |
| --- | --- |
| What was originally asked for? | `.claude/PROJECT_PLAN_ORIGINAL.md` — immutable, CI-enforced |
| What was decided, and what is still open? | `PROJECT.md` |
| Why was it decided that way? | `docs/adr/` |
| How does the thing work? | `docs/` |
| What is happening right now? | `HANDOFF.md`, and the GitHub Project |

---

## Start here

- **[Document Map](Document-Map)** — which document answers which question.
- **[Decisions and Gates](Decisions-and-Gates)** — what has been settled, and
  what is deliberately still open.
- **[Working Practices](Working-Practices)** — the branch model, the review
  loop, and the rules that actually bite.

---

## The one distinction that matters

Two things are being built at once, and confusing them causes most of the
misunderstandings:

| CloudMapped Technology Platform | CloudMapped Desktop |
| --- | --- |
| The reusable runtime — endpoints, providers, transfer, sync, verification, routing, policy. | The macOS end-user application. |
| Embedded by other MWBM applications. | Used by people. |

**CloudMapped Desktop is one consumer of the platform. It is not the platform,
and it is never a prerequisite for another application's advertised storage
feature.**
