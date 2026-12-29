# Document Map

Which document answers which question. All paths are in the repository; this
page only points at them.

## Governing documents

| Document | What it is | May it be edited? |
| --- | --- | --- |
| `.claude/PROJECT_PLAN_ORIGINAL.md` | The original brief exactly as supplied — 263 numbered sections. | **No.** Immutable history. CI fails the build if it changes. A revised brief is preserved *alongside* it, never over it. |
| `PROJECT.md` | The living plan: decisions, open gates, stage plan, current status. | Yes — this is where evolution is recorded. |
| `docs/adr/` | Why each significant decision was made, and what it costs. | Superseded, never rewritten or deleted. |
| `HANDOFF.md` | A short resume card, readable cold by any assistant. | Overwritten on every update. Derived, never a source of truth. |

Section references written `§N` throughout the repository refer to the original
brief.

## The `docs/` set

| If you want to know… | Read |
| --- | --- |
| How the whole thing fits together | `ARCHITECTURE.md` — the spine; every other document uses its vocabulary |
| What an endpoint is, and how accounts relate to it | `ENDPOINTS.md` |
| How CloudMapped decides what it is allowed to do | `CAPABILITY_MODEL.md` |
| What a provider must implement, and how it is tested | `PROVIDER_SPECIFICATION.md`, `PROVIDER_CONFORMANCE.md` |
| How a transfer survives a crash | `TRANSFER_MODEL.md` |
| How sync decides what to do, and what it refuses to do | `SYNC_MODEL.md` |
| How a route is chosen | `ROUTING.md` |
| Finder integration | `FILE_PROVIDER.md` |
| The awkward realities of filenames and filesystems | `FILESYSTEM_SEMANTICS.md` |
| The security model, and the threats it answers | `SECURITY.md`, `THREAT_MODEL.md` |
| Processes, privilege and IPC | `SERVICE_ARCHITECTURE.md` |
| How another MWBM app consumes CloudMapped | `INTEGRATION_SDK.md`, `FIRST_PARTY_INTEGRATION.md` |
| Storage, migrations and recovery | `DATABASE.md` |
| How this is tested | `TESTING.md` |
| Updates, channels and signing | `UPDATES.md`, `DIRECT_DISTRIBUTION.md` |
| Entitlements and plans | `LICENSING.md` (repo root `LICENSING.md` is the *legal* position — different document) |
| Third-party components | `DEPENDENCIES.md` |
| Bunkr research | `BUNKR_API.md` — **deliberately empty** until OG-5 clears |

## A note on `BUNKR_API.md`

It contains no endpoints, no parameters and no response shapes, and that is
correct. No research has been done, no source reviewed, no licence checked, and
Bunkr's terms-of-service position is unassessed. A register populated from
memory or from another project's code would aim a transfer engine that moves
user data at endpoints nobody has confirmed exist. An empty register is the safe
state.
