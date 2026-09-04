# CloudMapped
<!-- dev-team-schema: 1.0 -->

Cloud storage as a native drive.

> **Authoritative source:** the immutable project brief at
> [`.claude/PROJECT_PLAN_ORIGINAL.md`](.claude/PROJECT_PLAN_ORIGINAL.md)
> (263 numbered sections, sha256 `8086e32f…70f7`, checksum recorded in
> `.claude/PROJECT_PLAN_ORIGINAL.sha256`, byte-identical copy for Codex at
> `.openai/PROJECT_PLAN_ORIGINAL.md`). That file is **immutable history** per §185
> — it is never edited to track later decisions. *This* document is the living
> plan (§186); where the two differ, this one records what was decided and why,
> and the brief records what was originally asked.
>
> Section references written as `§N` throughout refer to that brief.

---

## Goal

Build **CloudMapped**: a native remote-storage, transfer, synchronisation and
orchestration platform. Two things are being built at once and must not be
conflated (§4):

- **CloudMapped Technology Platform** — the reusable runtime: endpoint model,
  providers, transfer engine, sync engine, verification, routing, scheduling,
  policy, encryption transforms, credential abstractions, integration protocol.
- **CloudMapped Desktop** — the first-party macOS product. One consumer of the
  platform, not the platform itself.

The first shipping target is macOS, native Swift, with Bunkr as the first
provider. The architecture must not be Bunkr-shaped, macOS-shaped, or a GUI
wrapper around rclone (§3).

---

## Definition of done

Per §253, plus what this project adds. A change is done when:

1. It works, proven by evidence pasted from a real run — not asserted.
2. Tests exist and pass, including failure paths.
3. Data-safety semantics are designed, documented and tested (§254).
4. Credential and key handling is reviewed (§255).
5. Accessibility is satisfied where UI is involved (§135).
6. Documentation and ADRs are updated in the same change.
7. Independent review has happened, by someone/something that did not build it.
8. GitHub Issue / Project / Milestone state matches reality (§197).

**Non-negotiables that override convenience:** never sacrifice user data to
preserve the illusion of seamless sync; never sacrifice credential safety;
never require full CloudMapped Desktop for another first-party app's advertised
storage feature; never duplicate provider plumbing across MWBM products
(§254–§257).

---

## Constraints

### Grounded in verified reality, not assumption

A nine-agent read-only survey of the sibling estate ran on 2026-09-04. Findings
that **contradict the brief** and therefore bind this project:

- **MeedyaSuite-core contains zero storage or cloud code.** Its `providers`
  module is *metadata* providers (`search`/`lookup`); the trait cannot express a
  storage provider. Its Swift bindings are two placeholder READMEs. §16's
  `meedya-cloudmapped` crate would break three of that workspace's own written
  principles and reach no Swift app. → **Decision D-003.**
- **MeedyaConverter already ships ~7,356 lines of working cloud transfer code**
  (hand-written AWS SigV4, real S3 multipart, Dropbox/Drive/OneDrive chunked
  resumable, SFTP via `scp`). §6 names WebDAV only in a conditional example
  ("*if* MeedyaConverter advertises…"), and the observed inventory has **no
  WebDAV, no Bunkr and no rclone** — so those three are new work, while S3 and
  SFTP are a *replacement* exercise under §28 rather than gap-fill. Critically,
  **verification does not exist**: every `UploadResult` is
  built `verified: false` and the Cloud module contains no checksum code. Its
  "OAuth" is a hand-pasted access token.
- **MWBM-intAppsAPI supports 2 of §145's 10 listed capabilities on `main`.**
  Response signing, ETag/304 and rollout exist only on an unmerged 64-commit
  branch with no open PR, which also *moves the production hostname*. Signing is
  symmetric HMAC with a key that ships inside the binary — it authenticates the
  channel, not the policy author, so §148's "validated policy" is not currently
  satisfiable. → **open gate OG-2.**
- **§44 (File Provider) has zero precedent in the estate** and is the single
  highest-risk item in the brief. Everything else Apple-native is well-trodden:
  CloudMapped is the fourth Swift/SwiftUI macOS codebase and there is a proven
  Developer ID → hardened runtime → notarytool → stapler → DMG pipeline to lift.
- **SwiftPM cannot build app-extension targets.** §229's flat `App/` +
  `FileProviderExtension/` layout is therefore unbuildable as pure SwiftPM.
  → **Decision D-005.**
- **§189 (ADRs) has no house precedent** — zero ADR files across five sibling
  repos — and the dev-team plugin never writes them. CloudMapped sets the
  convention itself. → **Decision D-008.**
- **§120 vs §194 name the same tier twice**: `Stable` and `main`. Read as one.

### Binding process constraints

- **Branch model (§194–§196).** `alpha → beta → release-candidate → main`.
  Exactly one working branch, `working/*` (§195). Work flows `working/* → alpha`.
  **Never merge to main without asking.** Note `.dev-team/config.yml` pins
  `git.default-branch: alpha`, because the plugin's default would have targeted
  `main` directly and bypassed the whole chain.
- **dev-team plugin is enabled at project scope.** Its skills each cut their own
  `<mode>/<date>` branch and there is *no config key for branch naming* — so
  every invocation must pass `branch=working/<name>` explicitly to satisfy §195.
- **Verification is never routed to a cheaper model** (plugin Invariant 1), and
  whoever verifies is never whoever built.
- **Cross-LLM review (§249) is live and mandatory.** Claude implements, Codex
  independently reviews the real code. Codex CLI (`/opt/homebrew/bin/codex`,
  v0.153.2, model `gpt-6-astra`) is installed and authenticated on this machine,
  and `codex@openai-codex` is enabled for this repository to match iHymns. The
  review command is `codex review --base <branch>`, which reviews actual diffs
  rather than summaries as §249 requires. §252's "record the pending review"
  fallback applies only when Codex is genuinely unavailable (quota, outage) —
  it is not a standing excuse to skip the review.
- **Reviewer findings are validated, never applied blind** (§251). Each finding
  is checked against real code, fixed if valid, covered by a test, and
  re-reviewed where it matters.

---

## Skills in play

`dev-team-orchestrator` (lead), `dev-team-iterate`, `dev-team-security`,
`dev-team-review`, `dev-team-ship` (branch protection, CI), `dev-team-docs`.
Always invoked with `branch=working/<name>` to hold §195.

---

## House style

Observed across the estate and expected here:

- **British spelling** — licence, behaviour, organisation, synchronisation.
- **Copyright header on every source and config file:**
  `Copyright © 2026 MWBM Partners Ltd. All rights reserved. Proprietary and confidential.`
- **Explanatory headers** using the house `ELI5:` then `DETAILED:` pattern.
- **Conventional Commits** with a scope, and a body explaining *why* at length,
  referencing issue numbers. Trailer: `Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>`.
- **CHANGELOG** — Keep a Changelog 1.1.0 + SemVer preamble, `## [Unreleased]`
  first, released sections as `## [X.Y.Z] — YYYY-MM-DD (channel)` with an
  em-dash. Entries are long-form paragraphs, not terse one-liners.
- **GitHub Actions** — boxed banner carrying copyright, `PURPOSE`,
  `WHY THIS EXISTS` (citing issues) and `HISTORY`; explicit `permissions:` and
  `concurrency:`; **actions pinned by commit SHA**.
- **Dependabot** — each ecosystem declared four times, once per `target-branch`,
  because GitHub raises security PRs only against the default branch.

---

## Stage plan

Tracking §233–§245. Only Foundation is in flight.

| # | Stage | State |
|---|---|---|
| 1 | **Foundation** — governance, docs, ADRs, CI, security, Runtime/Core boundaries, MockProvider | **in progress** |
| 2 | macOS Core Alpha (§234) | not started |
| 3 | Reliability Alpha (§235) | not started |
| 4 | Sync Alpha (§236) | not started |
| 5 | Providers (§237) | not started |
| 6 | Routing (§238) | not started |
| 7 | First-Party Runtime (§239) | not started |
| 8 | MeedyaSuite Integration (§240) | not started |
| 9 | Device Sync (§241) | not started |
| 10 | Advanced Security (§242) | not started |
| 11 | Beta (§243) → Release Candidate (§244) → Stable (§245) | not started |

---

## Current status

*(overwritten on every update, never appended)*

**2026-09-04.** Foundation in progress on `working/foundation`. §259 steps 1–10
complete: repository inspected, brief preserved verbatim in `.claude/` and
`.openai/` with checksum, branches/Issues/Milestones/Wiki/CI all inspected (all
empty), agent directories established. `.gitignore` hardened per §204 and
`.dev-team/config.yml` committed to stop dev-team runs targeting `main`.
Grounding survey of nine sibling repos complete. Eight owner decisions taken
(D-001…D-008). Documentation set, ADRs, CI and GitHub project state are the
work in flight. No product code written yet, deliberately — §232 requires the
documentation baseline first and §259 puts deep provider work last.

---

## Decision log

| ID | Date | Decision | Options considered | Reason | Revisit if |
|---|---|---|---|---|---|
| **D-001** | 2026-09-04 | **Licence: proprietary.** © 2026 CloudMapped / MWBM Partners Ltd, all rights reserved. `LICENSING.md` carries the position and the third-party table (iHymns house shape); `LICENSE.md` and `THIRD_PARTY_NOTICES.md` also present per §183. | Permissive MIT throughout; proprietary product + MIT SDK now. | §140–§144 plan paid tiers, entitlements and Business seats; a permissive licence on the product contradicts that. The **Runtime/Integration SDK licence is deliberately deferred** — it is a commercial decision (§258). | The SDK is opened to third parties, or CloudMapped is spun out. |
| **D-002** | 2026-09-04 | **Branch protection on `main` and `release-candidate`** — require a PR, block force-push and deletion. `alpha` and `beta` stay writable. | All four branches; main only; none. | The plugin's Bash guard is self-described best-effort string matching; server-side protection is the real safeguard. Protecting alpha/beta too would put a PR in front of every step of the §197 loop during Foundation. | Foundation completes and the promotion cadence settles. |
| **D-003** | 2026-09-04 | **The Meedya connector lives in CloudMapped's own `IntegrationSDK/`**, not as a `meedya-cloudmapped` crate inside MeedyaSuite-core. | Pure-data type crate in core + SDK here; follow §16 literally. | This is what **§207** actually mandates — CloudMapped Technology ← Integration Contract ← MeedyaSuite-core Connector. §16's placement would break core's "results not side effects" and "no app-specific logic" principles, be the first crate named after a sibling product, enter both real consumers' graphs via `features = ["full"]`, and still reach no Swift app. | Core grows real Swift bindings and a release process, making it a viable distribution channel. |
| **D-004** | 2026-09-04 | **Endpoint model is protocol-first with an OAuth account layer on top.** | Protocol-first only; provider-first/OAuth-sync only. | The two integration targets speak different vocabularies — MeedyaConverter is protocol-first (S3 bucket, SFTP host) and is the only one actually shipping; MeedyaManager's UI is consumer-OAuth-sync. Covering both keeps §36's capability-intersection model intact and avoids making the shipping use case second-class. | A third consumer arrives whose model fits neither. |
| **D-005** | 2026-09-04 | **Build with XcodeGen** — `project.yml` in git, generated `.xcodeproj` gitignored. | Pure SwiftPM as MeedyaConverter uses. | **SwiftPM cannot build app-extension targets**, and §44 requires a File Provider extension. This is forced, not preferred. Precedent exists at `iHymns/appApple/project.yml` and `MAChiver/project.yml`. | Apple ships SwiftPM support for app-extension targets. |
| **D-006** | 2026-09-04 | **macOS 15 deployment floor.** Liquid Glass adopted behind `#available(macOS 26, *)`. | macOS 26 floor; macOS 14 floor. | Matches MeedyaConverter and MeedyaManager, the two apps CloudMapped integrates with (§6, §209), while giving a mature replicated File Provider surface. §52 warns against hard-coding today's design language, which availability-gating respects. | The File Provider capabilities needed prove to be macOS 26-only. |
| **D-007** | 2026-09-04 | **Sandboxed File Provider extension that never spawns a subprocess; native Swift executors as the default everywhere; rclone permitted only inside the background Transfer Service, in Direct-distribution builds.** | Two distribution targets (MAChiver-style); Direct-only; drop rclone entirely. | **Corrected after independent Codex review** — App Sandbox does *not* categorically forbid child processes: a bundled helper signed with `com.apple.security.inherit` runs under the parent's sandbox. The real constraints are narrower and still decisive. (a) An inherited-sandbox child gets **no broader file access than its parent**, so an rclone child could not reach arbitrary user paths anyway. (b) Library validation and unsigned-executable-memory restrictions bite for third-party binaries — precisely why MeedyaConverter's Direct entitlements relax `cs.disable-library-validation` and friends, and why its App Store variant cannot ship one at all. (c) A File Provider extension is an **app extension**: a tighter sandbox with a short, system-managed lifecycle that is a poor host for supervising a long-running transfer subprocess. §106 already splits the session agent from the background service, so the subprocess boundary lands on an existing seam. Preserves §128's sandbox preference *and* §100's rclone option, and §27 means host apps never learn which executor ran. | App Store distribution becomes a requirement, forcing the two-target split. |
| **D-008** | 2026-09-04 | **ADRs at `docs/adr/NNNN-slug.md`, superseded never deleted** (§189). CloudMapped sets this convention for the estate. | Decision-log-only, as every sibling does. | §189 mandates ADRs and §1 requires superseding them for significant decisions; no sibling has any and the plugin writes none, so the convention must be created here. The `## Decision log` above stays as the index; ADRs carry the reasoning. | The estate standardises on something else. |

### Deliberate divergences from house convention

- **Branch naming.** Siblings use `fix/`, `feat/`, `chore/`. §195 says `working/*`
  and the brief wins; recorded here so it reads as a choice, not drift.
- **`$PATH` trust.** MeedyaDL deliberately adopts PATH-discovered binaries as a
  product goal. §104 forbids it. CloudMapped moves user data, so the strict
  posture stands — meaning `dependency_manager.rs` cannot be reused unmodified.
- **`SECURITY.md` at the repository root**, not `docs/`. §188 and §183 disagree
  and root wins — but as a project convention, not a platform requirement:
  GitHub reads `SECURITY.md` from the root, `docs/` or `.github/`. Root is
  chosen because it is the most discoverable of the three. `docs/SECURITY.md`
  exists separately and carries the *engineering* security model rather than the
  disclosure policy.

---

## Open decision gates

Carrying §258's list plus gates the survey exposed. **Do not guess these.**

| ID | Gate | Why it is blocked | Blocks |
|---|---|---|---|
| **OG-1** | Sparkle appcast `SUFeedURL` | **Reworded after Codex review** — not literally irreversible (Sparkle supports a runtime feed override, and a later signed release can change the default), but it is only changeable *through the update path itself*. Any already-installed copy that cannot reach its original feed can never be updated again, so the first published URL must stay reachable effectively forever. `update.mwbm.io` is specified in MeedyaConverter's design but not stood up: no Worker, no Ed25519 keypair, no DNS. | Updater work (§119–§123) |
| **OG-2** | intAppsAPI sequencing | The capabilities §145–§148 need exist only on an unmerged 64-commit branch with no PR, which also moves the production hostname. Baking `api.mwbmpartners.ltd` bakes in a soon-dead host. | Remote policy (§145–§148) |
| **OG-3** | §38 tier-3 limit-override schema | The only vehicle is an unschema'd `metadata_json` blob. Interpreting it as instructions is precisely the command channel §147 forbids. | Limit precedence (§37–§39) |
| **OG-4** | PKG + Developer ID Installer certificate | No `APPLE_INSTALLER_*` secrets and no installer certificate exist org-wide; MeedyaConverter removed its `.pkg` path for this reason. Needed only if the Service installs a LaunchDaemon. | Service install (§106–§110) |
| **OG-5** | Bunkr scope and ToS position | Zero occurrences anywhere in the estate. §40 forbids CAPTCHA/Cloudflare circumvention and inactivity-policy evasion; the legal position needs assessing before implementation. | Bunkr provider (§40–§41) |
| **OG-6** | App Group identifier shared with MeedyaConverter | Case-sensitive at codesign time, and the estate already has two bundle IDs differing only by case. Must be agreed with that repo before either side signs. | Cross-app state (§23–§25) |
| **OG-7** | Apple Developer Team ID | Not yet supplied. Does not block scaffolding; blocks any real signing or notarisation. | Signing (§128) |
| **OG-8** | Runtime / Integration SDK licence | Deferred from D-001; commercial decision per §258. | SDK distribution (§17) |
| **OG-9** | Pricing, plan names, billing provider | §258 — undecided. RevenueCat is a candidate to be abstracted behind an adapter (§143). | Licensing (§140–§144) |

Settled inputs: bundle identifier prefix `ltd.mwbmpartners.cloudmapped`
(extensions `.fileprovider`, `.agent`, `.service`).

---

## Checkpoint log

| Date | Branch | Commit | What landed |
|---|---|---|---|
| 2026-09-04 | `working/foundation` | `0217407` | Original brief preserved verbatim per §184 with sha256, in `.claude/` and `.openai/`. |
| 2026-09-04 | `working/foundation` | `c041540` | `.gitignore` hardened per §204 — build products, secrets, signing material, runtime databases, diagnostics, partial transfer state. |
| 2026-09-04 | `working/foundation` | `ebdbb69` | `.dev-team/config.yml` — run base pinned to `alpha`, push guard forced on, every value cited to a brief section. |

---

## Feature Specs

None yet. Per the dev-team Feature Spec Gate, every net-new feature needs an
approved spec before it is built; specs are anchored here as `#spec-<gate-id>`.
Foundation work is governance, documentation and scaffolding, which the gate
does not cover.

---

## Backlog

Tracked as GitHub Issues against the §233–§245 milestones. This section carries
only items with no natural issue home yet.
