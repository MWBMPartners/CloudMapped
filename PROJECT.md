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
- **§44 (File Provider) has no precedent in any surveyed repository**, and is
  the single highest-risk item in the brief. (Scoped claim: the survey covered
  specific repositories at specific revisions. It cannot establish that nobody
  in the organisation has *ever* shipped one — only that nothing was found to
  reuse.) Everything else Apple-native is well-trodden: CloudMapped would be the
  **fifth** Swift/SwiftUI macOS codebase, after MeedyaConverter, `iHymns/appApple`,
  MAChiver and `MeedyaManager/macos`, and there is a proven Developer ID →
  hardened runtime → notarytool → stapler → DMG pipeline to lift.
- **SwiftPM has no app-extension target type**, so the File Provider extension
  §44 requires cannot be produced by SwiftPM alone. An Xcode project is needed;
  XcodeGen is the *chosen* way to produce one. → **Decision D-005.**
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
  so routine **version** updates reach `alpha`, `beta` and `release-candidate`
  and not only `main`. **This does not solve security advisories:** Dependabot
  raises *security* PRs only against the default branch, and `target-branch`
  does not change that. Getting a security fix onto the channel branches needs a
  separate **backport** mechanism. Corrected after Codex review conflated the two.

---

## Stage plan

Tracking §233–§245. Only Foundation is in flight.

| # | Stage | State |
|---|---|---|
| 1 | **Foundation** — governance, docs, ADRs, CI, security, Runtime/Core boundaries, MockProvider | **in progress** |
| 2 | macOS Core Alpha (§234) — **S3 and SFTP, not Bunkr** (D-009) | not started |
| 3 | Reliability Alpha (§235) | not started |
| 4 | Sync Alpha (§236) | not started |
| 5 | Providers (§237) — FTP/FTPS, WebDAV, **Bunkr** (D-009), rclone backend | not started |
| 6 | Routing (§238) | not started |
| 7 | First-Party Runtime (§239) | not started |
| 8 | MeedyaSuite Integration (§240) | not started |
| 9 | Device Sync (§241) | not started |
| 10 | Advanced Security (§242) | not started |
| 11 | Beta (§243) → Release Candidate (§244) → Stable (§245) | not started |

---

## Current status

*(overwritten on every update, never appended)*

**2026-09-05 (afternoon).** Foundation complete; **Phase 1 well under way**.

**577 tests, 0 failures.** All four CI workflows green on `macos-15`.

### What works now

**S3 is a complete provider** and passes §151's shared conformance suite — 13
checks demonstrated, 1 correctly refused, 0 failures. Listing with pagination
and folders, upload in one piece or in numbered parts, streaming download with
byte ranges, rename by copy-then-delete, delete, folder creation and nesting.
Awkward names round-trip: combining marks, emoji, right-to-left scripts, `&`,
`+`, `=`. **It has never talked to a real S3 bucket** — everything runs against
an in-memory stand-in that speaks the same protocol and is at least as strict as
the real one.

**SFTP is a complete provider** and passes the same suite — 13 checks
demonstrated, 1 correctly refused. Written natively in Swift rather than by
shelling out to `scp`, on `swift-nio-ssh`, the project's first and only outside
dependency (D-012), pinned to an exact version. It covers deciding whether the
server on the other end is really the server, reading OpenSSH private key files,
the version 3 message layer, and the provider itself. An upload is written under
a temporary name and renamed into place, because an SFTP write otherwise goes
straight to the final name and an interruption leaves something that looks
complete and is not.

Unlike S3, **SFTP is driven against a real server on every test run** — Apple's
own `/usr/libexec/sftp-server`, over a pipe, with no network and no account. That
matters more than it sounds: cross-model review R-011 found a way for a shortcut
part way along a path to reach outside the folder the user chose, and it found it
by asking that real server rather than by reasoning about the code. A check on
how a path READS is not a check on where it GOES. The provider now asks the
server where each path actually lands. **What has not happened is a run over a
real network.**

Two of R-011's eighteen findings cannot be closed inside version 3 of the
protocol — it offers no way to open a path without following shortcuts, and no
way to rename by an open handle. They are written down as known limits (#71,
#72), not called fixed.

**The transfer engine survives a laptop lid closing.** Write down what is about
to be attempted, attempt it, write down what happened — in that order, so a
crash leaves exactly one loose end saying what to go and ask about. It refuses
to repeat anything whose outcome it does not know. There are only four honest
answers to "what happened?", and deleting is not one of them.

**Recovery is real end to end.** A startup sweep reads everything that was
unfinished, takes each job so nothing else picks it up as well, asks the
destination what actually happened, and finishes it, readies it for another
attempt, or hands it to a person — reporting on **every** job it looked at.

**Identities survive the app closing.** Three of §155's seventeen entities are
built: accounts, files and folders, and a register of transfers. The database
itself enforces one identity per location, so a rename cannot look like a delete
plus a fresh upload.

**One owner at a time for each job**, with a claim number that catches a merely
*slow* process which lost its job while it was busy — the case that a plain
expiry misses.

**Rules for trying again** that differ by what actually went wrong, with waits
that double and are spread out, the service's own guidance preferred over our
guess, and an unknown outcome refused a retry before classification is even
considered.

### What is not built

The desktop application is a window saying the product is not built yet. No
Finder integration, no sync, no downloads through the engine, no quarantine as a
durable state, no circuit breaker, no resume of a part-completed transfer.
**SFTP is decided and starting.** Written natively in Swift on Apple's
`swift-nio-ssh`, with the message layer seeded from Citadel's MIT-licensed code.
Both gates it raised were answered by the owner on 2026-09-05 — see D-011 and
D-012, and [ADR-0016](docs/adr/0016-sftp-natively-in-swift.md).
Bunkr is blocked on **OG-5**. Nothing has been signed, notarised or released.

### Cross-model review is earning its keep

**Eight reviews** (§249) have raised 130 findings; every one validated against
the repository before being acted on (§251). The last three are worth calling
out:

- **R-006** found fifteen defects in the S3 provider, eight of them ways a user
  could have lost, duplicated or misidentified a file. Three existed because the
  pretend S3 used for testing was *politer than the real one*. Standing rule
  now: a stand-in must be at least as strict as the thing it stands in for.
- **R-007** *ran* the database schema rather than reading it, and produced a
  case where one account's file record was moved by an operation carried out on
  behalf of a different account — with SQLite reporting the database as
  perfectly healthy afterwards.
- **R-008** built a working model of the transfer journal's rules in Python and
  found three ways round a guard written the same afternoon, including a record
  consisting of nothing but a jump to "finished" that read as a delivered file.
  Standing rule now: if a rule can be modelled in twenty lines of Python, model
  it and try to break it.

Dispositions are in `.openai/REVIEW_LOG.md`. Nothing has been rejected as
incorrect in the last three reviews.

## Decision log

| ID | Date | Decision | Options considered | Reason | Revisit if |
|---|---|---|---|---|---|
| **[D-001](docs/adr/0002-proprietary-licence-with-sdk-licence-deferred.md)** | 2026-09-04 | **Licence: proprietary.** © 2026 CloudMapped / MWBM Partners Ltd, all rights reserved. `LICENSING.md` carries the position and the third-party table (iHymns house shape); `LICENSE.md` and `THIRD_PARTY_NOTICES.md` also present per §183. | Permissive MIT throughout; proprietary product + MIT SDK now. | §140–§144 plan paid tiers, entitlements and Business seats; a permissive licence on the product contradicts that. The **Runtime/Integration SDK licence is deliberately deferred** — it is a commercial decision (§258). | The SDK is opened to third parties, or CloudMapped is spun out. |
| **[D-002](docs/adr/0003-protect-main-and-release-candidate-only.md)** | 2026-09-04 | **Branch protection on `main` and `release-candidate`** — require a PR, block force-push and deletion. `alpha` and `beta` stay writable. | All four branches; main only; none. | The plugin's Bash guard is self-described best-effort string matching; server-side protection is the real safeguard. Protecting alpha/beta too would put a PR in front of every step of the §197 loop during Foundation. | Foundation completes and the promotion cadence settles. |
| **[D-003](docs/adr/0004-integration-sdk-lives-in-cloudmapped.md)** | 2026-09-04 | **The Meedya connector lives in CloudMapped's own `IntegrationSDK/`**, not as a `meedya-cloudmapped` crate inside MeedyaSuite-core. | Pure-data type crate in core + SDK here; follow §16 literally. | This is what **§207** actually mandates — CloudMapped Technology ← Integration Contract ← MeedyaSuite-core Connector. §16's placement would break core's "results not side effects" and "no app-specific logic" principles, be the first crate named after a sibling product, enter both real consumers' graphs via `features = ["full"]`, and still reach no Swift app. | Core grows real Swift bindings and a release process, making it a viable distribution channel. |
| **[D-004](docs/adr/0005-protocol-first-endpoint-model-with-oauth-account-layer.md)** | 2026-09-04 | **Endpoint model is protocol-first with an OAuth account layer on top.** | Protocol-first only; provider-first/OAuth-sync only. | The two integration targets speak different vocabularies — MeedyaConverter is protocol-first (S3 bucket, SFTP host) and is the only one actually shipping; MeedyaManager's UI is consumer-OAuth-sync. Covering both keeps §36's capability-intersection model intact and avoids making the shipping use case second-class. | A third consumer arrives whose model fits neither. |
| **[D-005](docs/adr/0006-generate-the-xcode-project-with-xcodegen.md)** | 2026-09-04 | **Build with XcodeGen** — `project.yml` in git, generated `.xcodeproj` gitignored. | Pure SwiftPM as MeedyaConverter uses; a hand-maintained `.xcodeproj`. | **Corrected after Codex review.** SwiftPM has no app-extension target type, so the §44 File Provider extension cannot come from SwiftPM alone — that part *is* forced. What is *chosen* is XcodeGen rather than a hand-maintained `.xcodeproj`: it moves merge conflicts from `.pbxproj` (notoriously unmergeable) to a reviewable YAML file, and keeps target, entitlement and signing configuration in one declarative place. Precedent at `iHymns/appApple/project.yml` and `MAChiver/project.yml`. Note directory layout does *not* determine target type — §229's flat layout is fine under an Xcode project. | Apple ships SwiftPM support for app-extension targets. |
| **[D-006](docs/adr/0007-macos-15-deployment-floor.md)** | 2026-09-04 | **macOS 15 deployment floor.** Liquid Glass adopted behind `#available(macOS 26, *)`. | macOS 26 floor; macOS 14 floor. | Matches MeedyaConverter and MeedyaManager, the two apps CloudMapped integrates with (§6, §209), while giving a mature replicated File Provider surface. §52 warns against hard-coding today's design language, which availability-gating respects. | The File Provider capabilities needed prove to be macOS 26-only. |
| **[D-007](docs/adr/0008-subprocess-boundary-and-sandboxing.md)** | 2026-09-04 | **Sandboxed File Provider extension that never spawns a subprocess; native Swift executors as the default everywhere; rclone permitted only inside the background Transfer Service, in Direct-distribution builds.** | Two distribution targets (MAChiver-style); Direct-only; drop rclone entirely. | **Corrected twice after independent Codex review; the decision held, the reasoning did not.** App Sandbox does *not* categorically forbid child processes — a bundled helper signed with `com.apple.security.inherit` runs under the parent's sandbox. Nor does library validation prohibit *launching* a third-party executable: it governs the libraries and frameworks loaded **into** a process, so third-party provenance alone requires no entitlement exception, and a sibling's relaxed entitlements evidence its configuration rather than a general necessity. What actually binds: (a) sandbox inheritance transfers the parent's **static** entitlements, *not* the dynamic access it acquired at runtime — security-scoped bookmarks and user-selected grants must be handed over explicitly, so giving a subprocess sight of the right files is real engineering, not a free consequence of inheriting; (b) any entitlement exception must be justified per-helper against what that helper actually loads, which is a recurring review burden on every executor upgrade; (c) a File Provider extension is an **app extension** — a tighter sandbox with a short, system-managed lifecycle, a poor host for supervising a long-running transfer subprocess; (d) App Store review separately restricts shipping and executing bundled executables. §106 already splits the session agent from the background service, so the boundary lands on an existing seam. Preserves §128's sandbox preference *and* §100's rclone option, and §27 means host apps never learn which executor ran. | App Store distribution becomes a requirement, forcing the two-target split. |
| **[D-008](docs/adr/0001-record-architecture-decisions-in-adrs.md)** | 2026-09-04 | **ADRs at `docs/adr/NNNN-slug.md`, superseded never deleted** (§189). CloudMapped sets this convention for the estate. | Decision-log-only, as every sibling does. | §189 mandates ADRs and §1 requires superseding them for significant decisions; no sibling has any and the plugin writes none, so the convention must be created here. The `## Decision log` above stays as the index; ADRs carry the reasoning. | The estate standardises on something else. |
| **[D-009](docs/adr/0014-s3-and-sftp-before-bunkr.md)** | 2026-09-05 | **S3-compatible and SFTP are the first real providers; Bunkr follows.** | Keep Bunkr first per §40; MockProvider only and defer the choice. | A **§202 major provider roadmap change**, taken with explicit owner approval. §40 puts the riskiest provider first: Bunkr has zero precedent in any surveyed repository, no verified API detail, an unassessed ToS (OG-5), and §40 prohibitions that could invalidate an operation late. S3 and SFTP have ~7,356 lines of working reference code in MeedyaConverter that §28 requires parity tests against anyway — so a first implementation has an oracle to be judged against. The counter-argument is real and recorded: an awkward provider stress-tests the abstraction harder. It is mitigated by building §231's MockProvider and §152's hostile providers first, and requiring MockProvider to model an upload-only, no-rename, no-delete, no-checksum shape so S3's assumptions cannot leak in unchallenged. | An upload-only provider proves the model does not fit, or OG-5 clears and Bunkr becomes strategically urgent. |
| **[D-011](docs/adr/0016-sftp-natively-in-swift.md)** | 2026-09-05 | **SFTP ships without RSA support.** A server presenting an RSA host key cannot be reached; a user whose only private key is RSA cannot sign in. | Adopt a library that supports RSA; write RSA support ourselves; delay SFTP until the affected population is known. | **The owner's decision, asked and answered (OG-10).** Apple's `swift-nio-ssh` supports Ed25519 and ECDSA only. The libraries that *do* support RSA all wrap libssh2, which has had no release since 2024-10-16 while ten CVEs accumulated against every downloadable version — two of them in `sftp_open()` and `sftp_symlink`, the exact code path a file-moving product lives in. Adopting it means becoming its distributor, permanently, for the layer carrying users' credentials. **Obliges:** the limitation is stated before a connection is added, not after one fails, and an RSA host key or key file produces a message naming RSA rather than a generic failure. | Evidence that a meaningful number of intended users connect to RSA-only servers. This was the one thing the research could not establish. |
| **[D-012](docs/adr/0016-sftp-natively-in-swift.md)** | 2026-09-05 | **`apple/swift-nio-ssh` is accepted as CloudMapped's first external dependency**, at 0.x, at the security-critical layer. | Refuse all external dependencies and write SSH here; wait for a 1.0 that has no announced date. | **The owner's decision, asked and answered (OG-11).** `Package.swift` declared zero dependencies before this. Licence is clean (Apache-2.0) so no legal question arises; the *maintenance* commitment is what was accepted. The deciding property is API shape rather than feature set: checking the server's identity is a **required parameter** that will not compile if omitted, whereas libssh2 puts that check in a separate object the session never consults — so forgetting it connects to anybody, silently, and none of libssh2's own SFTP examples check. §160 forbids silently accepting a changed host key, and only one of those two designs makes that rule enforceable. **Obliges:** pin an exact version, record it in `DEPENDENCIES.md` and `THIRD_PARTY_NOTICES.md` (§105), keep the boundary thin, and never let an accept-everything server check exist outside a test target. | The package going quiet — archived, or a lapse in security response comparable to libssh2's. |
| **[D-010](docs/adr/0015-bounded-memory-payload-contract.md)** | 2026-09-05 | **Payloads stream in caller-bounded chunks; the manifest advertises only callable capabilities.** | Keep the whole-buffer `Data` API and narrow the manifest only; defer both. | Cross-review R-003 found the manifest advertising `.move`, `.multipart` and resumable transfers the protocol exposed no operations for — untestable promises — and a whole-buffer API that cannot express §67's bounded memory or §68's ranges and resume. Fixed now because the API has **no consumers**: an afternoon today, a migration after S3, SFTP and the File Provider extension are written against it. D-009 put S3 first, and multipart is exactly where S3's assumptions live, so the wrong shape here would propagate to every later provider. | Progress reporting or re-readable sources force another signature change — design those together in #59. |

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
| **OG-1** | Sparkle appcast `SUFeedURL` | **Reworded twice after Codex review.** Not irreversible: Sparkle supports a runtime feed override, a later signed release can change the default, and manual reinstallation always remains possible. The accurate warning is narrower — an installed copy that has *no* working fallback or migration mechanism and whose original feed goes dark loses **automatic** updates, and reaching it again then depends on the user taking manual action. That is bad enough for a security-update path to be worth getting right first time. Ship a feed URL you are willing to keep serving, or a redirect for, indefinitely. `update.mwbm.io` is specified in MeedyaConverter's design but not stood up: no Worker, no Ed25519 keypair, no DNS. | Updater work (§119–§123) |
| **OG-2** | intAppsAPI sequencing | The capabilities §145–§148 need exist only on an unmerged 64-commit branch with no PR, which also moves the production hostname. Baking `api.mwbmpartners.ltd` bakes in a soon-dead host. | Remote policy (§145–§148) |
| **OG-3** | §38 tier-3 limit-override schema | The only vehicle is an unschema'd `metadata_json` blob. Interpreting it as instructions is precisely the command channel §147 forbids. | Limit precedence (§37–§39) |
| **OG-4** | Service deployment model — bundled registration vs signed installer | **Substantially narrowed after Codex review.** The earlier framing ("a LaunchDaemon requires a PKG") was wrong: on the macOS 15 floor, `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the app, with user approval and **no installer package at all**. A PKG and a Developer ID **Installer** certificate are needed only for deployment models that genuinely require one — managed/MDM rollout, or provisioning before the app is ever launched. So the gate is *which deployment model*, not *whether a daemon is possible*. It remains open because no `APPLE_INSTALLER_*` secrets and no installer certificate exist in the organisation, and MeedyaConverter removed its `.pkg` path for that reason — so choosing the installer path incurs real provisioning work. | Service install (§106–§110), only on the installer path |
| **OG-5** | Bunkr scope and ToS position | *Off the critical path since D-009.* Zero occurrences anywhere in the estate. §40 forbids CAPTCHA/Cloudflare circumvention and inactivity-policy evasion; the legal position needs assessing before implementation. | Bunkr provider (§40–§41) |
| **OG-6** | App Group identifier shared with MeedyaConverter | Case-sensitive at codesign time, and the estate already has two bundle IDs differing only by case. Must be agreed with that repo before either side signs. | Cross-app state (§23–§25) |
| ~~**OG-7**~~ | *Closed 2026-09-05.* Apple Developer Team ID | **It was already there.** CI was made to ask rather than assume, and answered: a Team ID reaches this repository and reaches the build settings intact. Asking also established that the signing certificate, its password, the signing identity and the Apple ID are all present too — **signing is not blocked**. Only an app-specific password for notarisation is absent ([#70](https://github.com/MWBMPartners/CloudMapped/issues/70)). | — |
| **OG-8** | Runtime / Integration SDK licence | Deferred from D-001; commercial decision per §258. | SDK distribution (§17) |
| **OG-9** | Pricing, plan names, billing provider | §258 — undecided. RevenueCat is a candidate to be abstracted behind an adapter (§143). | Licensing (§140–§144) |
| ~~**OG-10**~~ | *Closed 2026-09-05 — see D-011.* Must CloudMapped reach **RSA-only** SFTP servers? | Apple's `swift-nio-ssh` supports Ed25519 and ECDSA and **no RSA at all**, so a server presenting an RSA host key cannot be reached and a user whose only key is RSA cannot sign in. Nothing in the research could size that population — it depends entirely on who the product is for, which is a promise about the product rather than an engineering detail. The libraries that *do* support RSA are precisely the ones rejected on security grounds. [Issue #64](https://github.com/MWBMPartners/CloudMapped/issues/64), [ADR-0016](docs/adr/0016-sftp-natively-in-swift.md) | The SFTP provider (§31, #55) |
| ~~**OG-11**~~ | *Closed 2026-09-05 — see D-012.* Accept `swift-nio-ssh` as the **first external dependency**, at 0.x, at the security-critical layer | `Package.swift` declares **zero** dependencies today. This one would carry the encryption and the user's credentials, and has been at 0.x for seven years with no public long-term-support statement — though Apple fixed a reported flaw and released the fix the same day. The licence is clean (Apache-2.0) so no legal question arises; the **maintenance** commitment is what needs accepting, and rule 7 puts that with the owner. [Issue #65](https://github.com/MWBMPartners/CloudMapped/issues/65), [ADR-0016](docs/adr/0016-sftp-natively-in-swift.md) | The SFTP provider (§31, #55) |

Settled inputs: bundle identifier prefix `ltd.mwbmpartners.cloudmapped`
(extensions `.fileprovider`, `.agent`, `.service`). **Apple Developer Team ID**,
available to this repository as a secret and proven to reach the build — along
with the signing certificate, its password, the signing identity and the Apple
ID. The value is never read by anybody; CI reports each as present or absent by
name only.

**A note on how that was established, because the method matters more than the
answer.** A secret that does not reach a workflow expands to an empty string with
no error. A build configured with an empty Team ID succeeds and looks in the log
exactly like a signed one. So CI reads the build settings back and compares them
against what was supplied — without either side reaching a log. Asking a question
and checking the answer is not the same as asking it.

---

## Checkpoint log

| Date | Branch | Commit | What landed |
|---|---|---|---|
| 2026-09-04 | `working/foundation` | `0217407` | Original brief preserved verbatim per §184 with sha256, in `.claude/` and `.openai/`. |
| 2026-09-04 | `working/foundation` | `c041540` | `.gitignore` hardened per §204 — build products, secrets, signing material, runtime databases, diagnostics, partial transfer state. |
| 2026-09-04 | `working/foundation` | `ebdbb69` | `.dev-team/config.yml` — run base pinned to `alpha`, push guard forced on, every value cited to a brief section. |
| 2026-09-04 | `working/foundation` | `9955123` | `PROJECT.md` living plan with D-001…D-008 and OG-1…OG-9. |
| 2026-09-04 | `working/foundation` | `45119a9` | Codex review R-001 applied — 12 confirmed defects fixed. |
| 2026-09-04 | `working/foundation` | `792460d` | `governance` CI: §185 plan-immutability gate, SHA-only action pins. |
| 2026-09-05 | `working/foundation` | `18f13bc` | The §188 documentation set — 25 documents. |
| 2026-09-05 | `working/foundation` | `53199ed` | Thirteen ADRs (§189), a new convention for the estate. |
| 2026-09-05 | `working/foundation` | `aa7a2a4` | Codex review R-002 applied — 23 findings, three of them platform errors. |
| 2026-09-05 | `working/foundation` | `ee612cf` | R-002 corrections swept through the whole documentation set. |
| 2026-09-05 | `working/foundation` | `006f1f3` | §36 capability intersection + the ADR-0013 CI boundary gate. |
| 2026-09-05 | `working/foundation` | `8a54dc7` | §65 transfer journal state machine, 23 tests green. |
| 2026-09-05 | `working/foundation` | *(this)* | SFTP complete and passing §151 against Apple's own server; R-010 (11 findings) and R-011 (18) applied. R-011 proved a path escape against the real server; confinement now asks the server where a path lands. |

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

## D-014 and D-015

Recorded one per file in [`docs/decisions/`](docs/decisions/README.md): the
security contact, and local Apple builds.

## D-013 — Native Xcode project (owner decision, 2026-10-22)

Track CloudMapped.xcodeproj and its shared scheme. ADR-0014 supersedes D-005's
XcodeGen choice. Swift packages, source layout and signing remain unchanged.
The archived specification is historical. Validation and migration limits are
recorded in docs/NATIVE_XCODE_MIGRATION.md. Existing product decision gates stay open.
