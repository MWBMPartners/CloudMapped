# Cross-LLM Review Log

§249 makes independent cross-model review mandatory: Claude implements, Codex
reviews the **real code** rather than a summary. §251 forbids applying reviewer
output blind — every finding is validated against the actual repository first,
then fixed, tested and re-reviewed where it matters.

This file records each review, every finding, and its disposition. A finding
that was **rejected** is recorded with the reason, so a later reader can see the
judgement rather than guess at silence.

**How to run one:**

```bash
cd "<repo>"
codex review --base alpha                 # default review of the branch diff
codex exec "<tailored instructions>"      # when specific instructions are needed
```

`codex review` refuses a custom prompt alongside `--base`; use `codex exec` when
the review needs steering.

---

## R-001 — Foundation governance commits

| | |
|---|---|
| **Date** | 2026-09-04 |
| **Reviewer** | Codex CLI 0.153.2, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `working/foundation` vs `alpha` — `.dev-team/config.yml`, `.gitignore`, `PROJECT.md` |
| **Command** | `codex exec` with tailored instructions (config-correctness focus) |
| **Findings** | 14 raised, 12 accepted, 2 confirmed clean |

### Accepted and fixed

| # | Finding | Validation | Disposition |
|---|---|---|---|
| 3 | `ExportOptions.plist` ignored anywhere, hiding reusable non-secret CI export settings | `git check-ignore` confirmed `Config/ExportOptions.plist` ignored | Narrowed to `ExportOptions.local.plist` |
| 4 | Unanchored `logs/` and `diagnostics/` hide source at any depth | Confirmed: `Sources/diagnostics/Reporter.swift` **and** `Sources/Diagnostics/Reporter.swift` (case-insensitive FS) were both ignored | Root-anchored to `/logs/` and `/diagnostics/` |
| 5 | Signing keychains and non-`AuthKey_` `.p8` private keys unignored | Confirmed `signing/ci.keychain`, `signing/ci.keychain-db`, `Keys/SomeKey.p8` all tracked | Added `*.keychain`, `*.keychain-db`; broadened `AuthKey_*.p8` → `*.p8` |
| 6 | `.netrc` credentials unignored | Confirmed | Added `.netrc` |
| 7 | Six SQLite/DB sidecar classes unignored; journals and WALs contain row data | Confirmed all six | Added `*.sqlite-journal`, `*.sqlite3-{wal,shm,journal}`, `*.db-{wal,shm}` |
| 9 | Generated `.xcodeproj` not actually ignored despite D-005 claiming it is — line 26 was only a stock-template comment | Confirmed `CloudMapped.xcodeproj/project.pbxproj` tracked | Added active `*.xcodeproj/` rule |
| 10 | **"App Sandbox is incompatible with `Foundation.Process`" is false** | Correct: a bundled helper signed `com.apple.security.inherit` runs under the parent sandbox | **Reasoning rewritten; decision D-007 unchanged.** ⚠️ The replacement reasoning was *itself* partly wrong and was corrected again in **R-002 finding 10** — library validation does not govern *launching* an executable. See R-002 for the position that actually stands |
| 11 | GitHub does not *require* root for `SECURITY.md` (root, `docs/` and `.github/` all work) | Correct | Restated as a project convention chosen for discoverability |
| 12 | Sparkle `SUFeedURL` described as irreversible; Sparkle supports runtime feed override | Correct as stated | Reworded: changeable only *through the update path itself*, so the original URL must stay reachable indefinitely or installed copies strand. OG-1 stands |
| 13 | §6's WebDAV mention is a conditional example, not a claim of shipped functionality | Correct — §6 reads "*if* MeedyaConverter advertises" | Reframed: WebDAV, Bunkr and rclone are new work; S3 and SFTP are §28 replacement |
| 14 | Section count wrong | `grep -cE '^# [0-9]+\. '` → **263**; the 264th `# ` heading is the document title | Corrected to 263 |
| 8 | `LICENSING.md` / `THIRD_PARTY_NOTICES.md` referenced but absent at review time | Correct at the moment of review | Both authored in the same foundation stage; verify before the stage is closed |

### Confirmed clean

| # | Area | Result |
|---|---|---|
| 1 | `.dev-team/config.yml` against the plugin's line-anchored grep parser | No defects. Keys unique, `guard: on` matches exactly once, no comment or commented example matches the off-switch greps |
| 2 | `.gitignore` `!**/testdata/**/*` negations | Effective, not dead. Correctly noted they cannot override an excluded **parent** directory — `Tests/testdata/secrets/private.key` stays ignored via `secrets/`, which is the intended behaviour |

### Notes

Finding 10 was caught in flight: the false premise had already been written into
the documentation-authoring instructions, so the generated architecture, File
Provider and service documents must be swept for it before the stage closes.
That sweep is tracked as part of this stage's verification.

---

## R-002 — The ADR set and PROJECT.md

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI 0.153.2, model `gpt-6-astra`, read-only sandbox |
| **Scope** | 13 ADRs, `docs/adr/README.md`, `PROJECT.md` |
| **Command** | `codex exec` with tailored instructions (contradiction, platform error, gate leakage, missing cost, unsupported claim) |
| **Findings** | 23 raised, 23 accepted |

A much stronger review than R-001. Three findings were materially wrong in ways
that would have misled implementation, not merely imprecise prose.

### Platform and tooling errors — the ones that mattered

| # | Claim as written | Why it is wrong | Disposition |
|---|---|---|---|
| 10 | Shipping a third-party binary requires relaxing library validation, and prevents App Store bundling | **Library validation governs libraries and frameworks loaded *into* a process** — not whether a process may *launch* another executable. Third-party provenance alone needs no exception. A sibling's relaxed entitlements evidence its own configuration, not a general necessity | D-007's reasoning corrected a **second** time; decision unchanged. Exceptions must now be justified per-helper against what it actually loads |
| 11 | An inherited sandbox gives the child the parent's rights "exactly", including bookmark access | Inheritance transfers **static** entitlements. Dynamic access acquired at runtime — security-scoped bookmarks, user-selected grants — must be handed over explicitly | Rewritten. The child is not "blind"; giving it sight of the right files is real engineering that must be designed |
| 12 | A LaunchDaemon requires a PKG, and no Developer ID Installer certificate exists, so OG-4 blocks the Service | **`SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the app**, on the macOS 15 floor, with no installer at all | **OG-4 substantially narrowed.** It is now a choice of deployment model, not a blocker on daemons existing. A PKG is needed only for managed/MDM or pre-launch provisioning |
| 17 | Declaring Dependabot four times per `target-branch` solves security PRs reaching only the default branch | `target-branch` configures **version** updates. **Security** advisories still go only to the default branch; that needs a separate backport mechanism | `.github/dependabot.yml` rationale and `PROJECT.md` house style both corrected. The four-tier config is still right — for a different reason than stated |
| 14 | XcodeGen is *forced*, and §229's flat layout is unbuildable | Forced: SwiftPM has no app-extension target type, so an Xcode project is needed. Not forced: *XcodeGen specifically* — a hand-maintained `.xcodeproj` was the alternative. Directory layout does not determine target type | D-005 and ADR-0006 corrected. XcodeGen is the **chosen** solution, rejected alternative recorded |
| 13 | A dead Sparkle feed means an installed copy "can never be updated again" | A runtime feed override exists, a later signed release can change the default, and manual reinstallation always works | Narrowed to: loss of **automatic** updates where no fallback exists. OG-1 stands as an operational decision |
| 15 | Generated `objectVersion` tracks whichever Xcode is installed | XcodeGen exposes explicit `projectFormat` / `xcodeVersion` spec options with generator defaults | Corrected: pin the spec options; treat toolchain drift separately |
| 16 | Requiring a PR and resolved conversations prevents unattended merging | Auto-merge can still land a PR once its requirements are met | Corrected to "depends on repository configuration" |
| 18 | A required check context matches the job's YAML `name:` byte-for-byte | Names can be expression-expanded, and reusable workflows introduce caller/callee naming | Corrected: read the name a real check run emits; prefer one stable aggregate gate |
| 19 | A runtime→app dependency is "unrepresentable" under SwiftPM | `Package.swift` can declare a target whose `path` points into the app directories | Corrected to "not present in the current graph", with a validation check recorded as work to do |
| 5 | The deployment floor lives in `project.yml` and `PlatformCapability` | Standalone SwiftPM reads neither; a package's floor is declared in `Package.swift` | Corrected: declare in both, keep them consistent, and treat that as a real obligation |

### Internal contradictions

| # | Contradiction | Disposition |
|---|---|---|
| 1 | ADR-0008's component table permits rclone in the CLI and in unsandboxed hosts; the governing rule and ADR-0010 confine it to the Transfer Service | Resolved toward the governing rule: other consumers **delegate** to the Service |
| 2 | ADR-0008 left an authenticated rclone RC endpoint open; ADR-0010 prohibits the RC server entirely per §102 | ADR-0010 records that it settles this; ADR-0008 defers |
| 3 | ADR-0012 both clamps an out-of-bounds policy value and rejects it — different operational limits | One deterministic rule: a bad field invalidates the **whole snapshot**, failing closed to last-known-good then built-in defaults |
| 4 | ADR-0005 asserts "exactly one `AccountConnection` per endpoint" as an invariant while its own open questions call the cardinality unsettled | Marked **provisional**, with anonymous endpoints named as the open exception |
| 6 | ADR-0001 requires every Decision-log row to link to its ADR; none of D-001…D-008 did | All eight now link. ADR-0001 also clarifies that brief-derived ADRs carry no `D-` row and are indexed only in `docs/adr/README.md` |
| 7 | ADR-0001's "exhaustive" status list omitted `Rejected`, then permitted recording a rejected decision | `Rejected` added to the vocabulary |
| 8 | ADR-0003 described PRs at three promotion boundaries; only two branches are protected | Corrected to two. `beta` is deliberately writable |
| 20 | ADR-0005 cited §6 as evidence MeedyaConverter advertises WebDAV, which `PROJECT.md` had already corrected as conditional | Made consistent |
| 21 | ADR-0009 calls CloudMapped the *fourth* Swift codebase while listing four existing siblings | **Fifth.** Verified by counting `.swift` files across all four. The grounding survey itself was internally inconsistent here |

### Gate leakage

| # | Finding | Disposition |
|---|---|---|
| 9 | ADR-0012 stated unsigned last-known-good caching "is implemented now" and pre-empted part of OG-2 | Both wrong: there is **no product code at all**, and an ADR may not close a gate on the project's own authority (ADR-0001). Rewritten as a proposed, conditional design contingent on OG-2 |

### Unsupported claims

| # | Finding | Disposition |
|---|---|---|
| 22 | "Both consumers take `features = [\"full\"]`, so a new crate enters their graphs regardless" | Overstated — it also requires wiring into the facade crate and its `full` feature. Made conditional; the risk argument survives |
| 23 | "Nobody in the organisation has ever shipped a File Provider extension" / "nothing has ever executed rclone" / "headless has no precedent anywhere" | A source-tree search of specific repositories at specific revisions cannot establish organisational history. All scoped to "nothing found to reuse in the surveyed repositories". **The conclusions are unaffected** — there is still nothing internal to build on |

### Confirmed clean

- **Missing cost: none.** All 13 ADRs' Consequences sections contain concrete downsides.
- **No gate leakage** for OG-1 or OG-3 through OG-9.
- ADR numbering, Decision-ID mappings and `Accepted` statuses match `docs/adr/README.md`.
- The SHA-only GitHub Actions pinning requirement is sound.

### Note

Finding 10 is the second correction to the *same* decision's reasoning: R-001
established that "App Sandbox is incompatible with `Foundation.Process`" is
false, and R-002 established that the replacement justification leaned on
library validation in a way that is also wrong. **Decision D-007 has never
changed** — but it took two independent reviews to arrive at a defensible reason
for it. That is the argument for §249 in one example.

---

## R-003 — The Swift platform code

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI 0.153.2, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `Sources/CloudMappedCore/`, `Sources/CloudMappedTestSupport/`, `Tests/` — code only |
| **Findings** | 14 raised, 14 accepted |

The most valuable review so far, because it found defects in *executing code*
rather than in prose. **Five were confirmed empirically before being fixed** —
one by crashing the test process.

### Confirmed by probe, then fixed

| # | Defect | Probe result |
|---|---|---|
| 9 | `CapabilityDecision(verdicts: [])` reported **allowed**. `allSatisfy` over an empty array is `true` | `isAllowed = true` |
| 10 | A provider source asked about *another* provider's name abstained as `.allow`, silently removing the provider veto | `provider.s3.delete → allow` |
| 11 | `permitsReads` was never consulted, so a **retired** provider still authorised downloads | `retired → allow` |
| 3 | `paused` reported no outstanding provider effect, though `transferring → paused` is legal and a paused multipart still owns a session | `false` |
| 4 | `ProviderQuota(usedBytes: -1, totalBytes: .max)` **trapped on overflow** | process crash, signal 5 |

Finding 10 is the one worth dwelling on: **a test had blessed the wrong
behaviour.** The reasoning about `feature.*` neutrality was right and was
over-applied to other providers' names. The fix distinguishes the two — `feature.*`
stays neutral because a layer vetoing names it does not adjudicate would switch
off every runtime feature; a mismatched `provider.*` now fails closed.

### Also fixed

| # | Defect | Fix |
|---|---|---|
| 1 | Pagination: `"-1"` produced an invalid index; malformed tokens restarted silently at zero; `pageSize == 0` never advanced; `offset + pageSize` could overflow | Tokens validated and refused via a new `invalidPageToken`; page size validated at construction; slice computed from the remaining count |
| 2 | Uploading beneath a nonexistent parent succeeded; a **file** could serve as a parent; deleting a non-empty container orphaned its descendants while they still consumed quota | Parents must exist and be containers; non-empty container deletion refused rather than recursive — §80 prefers caution, and silent bulk destruction is what §79 guards against |
| 5 | **Actor reentrancy:** with latency enabled, two concurrent renames could both increment the call counter before either resumed and issue identical metadata generations, making `metadataDiffers` wrongly report `false` | `begin()` now returns the caller's own ticket, carried across the suspension |
| 6 | `try?` around `Task.sleep` swallowed cancellation, so a cancelled upload proceeded | Cancellation propagated |
| 7 | `%012d` formats a C `int` from a Swift `Int` — large sequences could truncate, produce negative text and trap, or repeat a UUID | `%012llu` over `UInt64` with an explicit exhaustion precondition; identifiers zero-padded so lexicographic order matches creation order |
| 8 | "Unknown never widens" was contractual only — a source could resolve its own unknown to `.allow` | Enforced centrally for `provider` and `platform`, whose rule §3.2 fixes as unconditional deny. Entitlement and policy keep their cached-allow fallback per §144/§148 |
| 11b | `.containers` covers both listing and creation, so the operation name alone could not gate writes | Call sites declare whether they mutate |
| 13 | Several tests could not fail | See below |

### Test-quality findings (13), all accepted

- `testNonTerminalStatesAllHaveSomewhereToGo` was **tautological** — it filtered
  on `isTerminal`, which is *defined* as having no successors. Replaced with an
  independently stated terminal set.
- `testVersionAxesAreIndependent` claimed to prove independence and did not; it
  would have passed with each axis derived from another. Independence cannot be
  asserted from outside — it is a design rule. The test now honestly pins the
  declared values instead.
- `testDeclaredCapabilitiesMatchActualBehaviour` probed only `upload`, against
  two manifests that both support it. Now probes every callable operation
  against both a capable and an upload-only provider.
- The pagination test's `XCTAssertLessThan` did not stop iteration, so a
  non-terminating provider would have **hung** the suite rather than failed it.
  Now a bounded loop.

### Deferred to issues, not silently dropped

| # | Finding | Why deferred |
|---|---|---|
| 12 | Faults can only fire *before* mutation, so `.indeterminate` always means "nothing was stored" — the dangerous reconciliation case (destination committed, caller timed out) cannot be exercised | Needs fault *phases*, a real API change. Issue #58 |
| 14 | The manifest advertises `.move`, `.multipart`, resumable transfers and ranges that the protocol exposes no operations for; whole-buffer `Data` also leaves no bounded-memory streaming contract (§67) | A foundational API change that should be made once, deliberately. Issue #59 |

### Confirmed clean

- **No data race, invalid `Sendable` conformance or incorrect `nonisolated`
  access.** `MockProvider.manifest` safely reads immutable Sendable
  configuration. The concurrency defects found were reentrancy and scheduling,
  not races.
- **Dictionary ordering is clean** — listings sort explicitly by remote ID and
  quota reduction is order-independent.
- Within `evaluate`, one denial denies and all four sources evaluate eagerly.
  Those two rules *were* enforced; completeness and unknown-resolution were not,
  and now are.

---

## Pending reviews

Queued for Codex under §249. §252's "record the pending review" fallback applies
only when Codex is genuinely unavailable — it is not a standing excuse to skip.

| ID | Scope | Raised |
|---|---|---|
| R-004 | The §188 documentation set (25 documents) | 2026-09-05 |
| R-005 | CI and security workflows | pending |
