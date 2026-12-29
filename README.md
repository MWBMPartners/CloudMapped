# CloudMapped

**Cloud storage as a native drive.** (§3)

This README is the entry point to the CloudMapped repository. It states what CloudMapped is and what it is deliberately not, separates the technology platform from the desktop product, records the project's true status, maps the repository, describes the branch model, and points at the documents that actually govern the work. CloudMapped is at the Foundation stage: no product code has been written, deliberately, and nothing in this file describes shipped software.

---

## Status — Foundation

**Specification and governance only. There is no CloudMapped product code.**

| Item | State |
| --- | --- |
| Product code | None. Not started, deliberately — §232 requires the documentation baseline first and §259 puts deep provider work last. |
| Documentation baseline | The §188 / §232 set is written, together with thirteen ADRs in [`docs/adr/`](docs/adr/). |
| CI | A `governance` workflow enforces that the preserved brief (§185) cannot be edited, and that every GitHub Action is pinned to a full commit SHA. No build or test workflow yet — there is nothing to build. |
| Branch protection | `main` and `release-candidate` are protected server-side; `alpha` and `beta` are deliberately writable (ADR-0003). |§
| Project tracking | 13 milestones mapping §233–§245, and issues across all of them — including one per open decision gate. |
| Releases, tags, builds | None. Nothing has been compiled, signed, notarised or published. |
| Installable software | None. There is nothing to download and no install procedure to follow. |

The live record of what has actually landed is the **Current status** section of [`PROJECT.md`](PROJECT.md), which is overwritten on every update. This README does not track day-to-day progress and should not be read as if it did.

---

## What CloudMapped is (§3)

CloudMapped begins as a native remote-storage application, but its architecture is broader than that: it is intended to become a reusable **storage endpoint, transfer, synchronisation and orchestration platform**. The capability space §3 sets out includes provider storage exposed through native operating-system filesystem mechanisms; upload, download, copy and move; one-way sync, two-way sync, mirror and backup-style copy; provider-to-provider, server-to-server and device-to-device transfer and sync; scheduled jobs; bandwidth policies; concurrency controls; provider-aware rate limiting; integrity verification; automatic recovery; optional client-side destination encryption; unattended and headless execution; and reusable functionality for other MWBM applications.

Every one of those is a *planned* capability of a platform that has not been built. None of them exists today.

## What CloudMapped is deliberately not (§3)

§3 lists seven shapes the architecture must not take. They are review criteria, not strawmen — each is a plausible way this project could go wrong.

| Not this | Because |
| --- | --- |
| **BunkrDrive** | Bunkr is the first provider, not the model. No Bunkr concept may leak into Core, the endpoint model or the type vocabulary. |
| **A Bunkr-specific application** | A deterministic `MockProvider` is built first (§231) so nothing in the platform can accidentally depend on one provider's behaviour. |
| **A GUI wrapper around rclone** | Native Swift executors are the default everywhere. The platform must build and function with `RcloneExecutor` compiled out entirely (D-007). |
| **A GUI wrapper around rsync** | The same rule applies to `RsyncExecutor`, which additionally must not be bundled without a current legal and security review (§103). |
| **A macOS-only architecture** | Core carries no macOS assumption; platform specifics live in the Runtime and in the application targets (§206). |
| **An Electron or WebView shell** | The desktop product is native Swift and SwiftUI with AppKit interoperability where required (§43, §51). |
| **A set of provider-specific hacks** | Provider behaviour is declared in a `ProviderManifest` and validated by a conformance suite (§151), with API provenance documented honestly (§34). |

Windows, Linux and mobile clients (§48–§50), device-to-device sync (§91), the organisation and managed-deployment control plane (§180, §181) and headless server or NAS deployment (§118) are roadmap items. The architecture must not preclude them and must not pretend they exist.

---

## Platform and product (§4)

The **CloudMapped Technology Platform** is the reusable runtime — endpoint model, providers, transfer engine, sync engine, verification, routing, scheduling, bandwidth policies, concurrency, provider rate limiting, encryption transforms, credential abstractions, external executors, persistent transfer jobs and the integration protocol. **CloudMapped Desktop** is the first-party macOS end-user product and is one consumer of that platform — never the platform itself, and never a prerequisite for another first-party application's advertised storage feature (§6, §256).

## The two audiences (§261)

CloudMapped has to satisfy two very different users at once, and the design is judged against both:

- **An end user** should get a polished native storage application: native filesystem integration, a clean interface, simple setup, understandable progress, reliable transfer, background operation, secure credentials, safe sync, and powerful Expert configuration if they want it.
- **Another MWBM application** should be able to say *"securely ship this file to this remote destination and tell me when it has been verified"* without implementing FTP, FTPS, SFTP, WebDAV, S3, Bunkr, rate limiting, retries, routing, rclone, checksums, background transfer or credential plumbing for itself (§257).

## First shipping target (§43)

The first product is macOS: native Swift, SwiftUI, AppKit interoperability where required, Apple Silicon primary, Universal 2 if that stays low-cost and maintainable, and direct distribution. The deployment floor is macOS 15, with any newer design language adopted behind availability gates (**D-006**). The bundle identifier prefix is `ltd.mwbmpartners.cloudmapped`, with `.fileprovider`, `.agent` and `.service` extensions.

Bunkr is the first provider (§40–§41), and its scope and terms-of-service position have not been assessed — that is **open gate OG-5**.

---

## Repository map

This table describes what each path is *for*. It is not a progress report: which files have landed at any given moment is recorded in `PROJECT.md`, not here.

| Path | Purpose |
| --- | --- |
| `README.md` | This file. |
| `PROJECT.md` | The living plan (§186): goal, definition of done, constraints, decision log D-001…D-008, open decision gates OG-1…OG-9, stage plan, checkpoint log. |
| `LICENSE.md` | The formal proprietary licence notice. |
| `LICENSING.md` | The full licence position: CloudMapped's own terms, the third-party dependency table, and the trademark and naming position. |
| `THIRD_PARTY_NOTICES.md` | The §105 third-party register and attribution notices. Currently empty — no dependency has been adopted. |
| `SECURITY.md` | Vulnerability disclosure policy, kept at the repository root because that is where GitHub reads it. |
| `CONTRIBUTING.md` | How work is done here: the branch model, commit conventions, review requirements and the definition of done. |
| `CHANGELOG.md` | Keep a Changelog format. Nothing has been released, so it carries an `Unreleased` section only. |
| `docs/` | The engineering documentation set required by §188 and §232 — architecture, provider specification, transfer and sync models, endpoints, routing, capability model, security and threat model, integration SDK, service architecture, File Provider, testing, updates and the rest. |
| `docs/ARCHITECTURE.md` | **The spine.** Layers, dependency direction, consumption modes, the transfer pipeline, the capability model, process and privilege boundaries, source layout and the type vocabulary every other document must use. |
| `docs/adr/` | Architecture Decision Records, `NNNN-slug.md`, superseded never deleted (§189, **D-008**). CloudMapped establishes this convention. |
| `Sources/`, `Apps/`, `Tests/` | The source layout specified in `docs/ARCHITECTURE.md` §7.2. **These do not exist yet.** |
| `.claude/` | Agent context, and the immutable brief. |
| `.claude/PROJECT_PLAN_ORIGINAL.md` | The authoritative project brief, preserved verbatim per §184 — 263 numbered sections, never edited to track later decisions. |
| `.claude/PROJECT_PLAN_ORIGINAL.sha256` | The checksum proving that preservation. |
| `.openai/` | A byte-identical copy of the brief for Codex, and `REVIEW_LOG.md` for the cross-LLM review required by §249. |
| `.dev-team/config.yml` | Tooling configuration, pinned so that automated runs target `alpha` and never `main`. |

---

## Branch model (§194, §195)

```text
working/*  ──▶  alpha  ──▶  beta  ──▶  release-candidate  ──▶  main
```

| Rule | Detail |
| --- | --- |
| Four core branches, strictly in order | `alpha` → `beta` → `release-candidate` → `main` (§194). §120 names the fourth tier `Stable` and §194 names it `main`; they are the same tier, and `main` is the name used. |
| Exactly one working branch | `working/*` (§195). Work flows `working/* → alpha`. Do not create dozens of feature branches. |
| Never merge to `main` without asking | A standing rule of this project, not a suggestion. |
| Branch protection | `main` and `release-candidate` require a pull request and block force-push and deletion (**D-002**); `alpha` and `beta` stay writable during Foundation. Server-side protection is the real safeguard — any client-side guard is best-effort only. |

The `working/*` naming follows the brief and diverges from the naming used elsewhere in the estate. That is a recorded choice, not drift; `PROJECT.md` carries the reasoning.

---

## Authoritative documents

Read them in this order.

| Order | Document | Authority |
| --- | --- | --- |
| 1 | [`.claude/PROJECT_PLAN_ORIGINAL.md`](.claude/PROJECT_PLAN_ORIGINAL.md) | The original brief, preserved immutably (§184). It records what was originally asked. Section references written `§N` anywhere in this repository point here. |
| 2 | [`PROJECT.md`](PROJECT.md) | The living plan (§186). It records what was actually decided and why. **Where the two differ, `PROJECT.md` wins**, because a decision recorded with its reasoning beats an assumption written before the ground was surveyed. |
| 3 | [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | The architectural spine. Its layer boundaries, component names and type vocabulary are binding on every other document and on all later code. |
| 4 | [`CONTRIBUTING.md`](CONTRIBUTING.md) | How changes are made, reviewed and landed. |

Two conventions are worth knowing before reading anything else:

- **Open gates are not guesses.** Nine decisions (OG-1…OG-9 in `PROJECT.md`) are genuinely unsettled and are owned by the project owner. A document that meets one states the gate identifier, says what is blocked and lays out the options. It does not pick one.
- **British spelling throughout** — licence, behaviour, organisation, synchronisation, authorisation, initialise, catalogue.

---

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md). CloudMapped is proprietary and is not open to external contribution; that document exists to govern first-party work.

## Licence

**Proprietary.** Copyright © 2026 CloudMapped / MWBM Partners Ltd. All rights reserved. Proprietary and confidential. No licence is granted to use, copy, modify, distribute or create derivative works. See [`LICENSE.md`](LICENSE.md) for the notice and [`LICENSING.md`](LICENSING.md) for the full position, including third-party dependencies and trademarks.

The licence under which the CloudMapped Runtime and Integration SDK will be distributed is **deliberately deferred** — it is a commercial decision (**OG-8**, §258) and is not settled here.

---

## Open questions

| # | Question | Gate |
| --- | --- | --- |
| 1 | Under what licence are the CloudMapped Runtime and Integration SDK distributed? This determines whether the SDK is an internal module or a separately distributed artefact. | **OG-8** |
| 2 | Is Bunkr in scope for version 1, and has its terms-of-service position been assessed? The answer decides whether the first provider named in this README is the first provider actually built. | **OG-5** |
| 3 | What are the pricing tiers, plan names and billing provider? Nothing user-facing in this repository may state or imply a price. | **OG-9** |
| 4 | Which documents in the §188 set are in scope for Foundation, and which belong to later stages? §232 names a shorter list than §188 and the boundary between them has not been drawn. | — |
| 5 | Does this README acquire a public-facing form when something ships, or does it remain the internal engineering entry point? No product name, marketing copy or public URL has been decided, and §258 says not to invent a permanent marketing name unnecessarily. | — |

## Open and build the Apple app

Open `CloudMapped.xcodeproj`; no generator is needed. The shared `CloudMapped`
scheme builds the app with Debug or Release. Keep `Config/*.xcconfig` and
`Package.swift` separate: `swift test` runs the platform tests. The app scheme
has no native test bundle yet, so it does not claim app-test coverage.

The former XcodeGen specification is archived in `docs/build-history/`.
[ADR-0014](docs/adr/0014-track-native-xcode-project.md) supersedes the earlier
generation instructions. Do not regenerate the native project.
