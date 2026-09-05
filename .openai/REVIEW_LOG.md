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

## R-004 — The Swift platform and test-support code

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI 0.153.2, model `gpt-6-astra`, read-only sandbox |
| **Scope** | Endpoint, ClientApplication, Payload, TransferReceipt, TransferJournal, ConformanceSuite, HostileProviders, MockProvider, and their tests |
| **Findings** | 17 raised, 17 accepted |

The harshest and most valuable review so far. Codex opened with *"the review is
not clean in any of the six requested categories"*, and it was right. **Six
findings were confirmed by probe before being fixed — one of them crashed the
test process.**

Two defects silently defeated the exact guarantee their component existed to
provide, which is the worst category of bug in this project: the thing looked
like it was working.

### Confirmed by probe, then fixed

| # | Defect | Probe result |
|---|---|---|
| 1 | **The journal lost ambiguity.** `intent(A), intent(B), outcome(B)` reported no unresolved operation while A was still outstanding — and validation reported no problem | `ambiguous = nil`, `validate = []` |
| 2 | **A partial journal looked complete.** One entry at sequence 50 recording `committing → committed` validated clean and replayed as finished, needing no reconciliation | `validate = []`, `state = committed`, `needsReconciliation = false` |
| 3 | **The corruption detector crashed on corruption.** `last.sequence - first.sequence` trapped on `Int.min`/`Int.max` | process crash |
| 4 | **A timeout was recorded as a failure and cleared the ambiguity.** Outcomes were boolean, so "we don't know" had nowhere to go | `ambiguous = nil` |
| 5 | **`isSafeToDeleteSource` returned `true` on empty evidence** — empty checksum string, no source identity, no generation, no destination id | `true` |
| 6 | **`Mirror` and `dump()` leaked the credential key**, bypassing the custom description | key printed in full |

### The two that mattered most

**The journal (1, 2, 3, 4).** In production, finding 1 is a successful upload
being repeated and a duplicate appearing at the provider — precisely the failure
§66 exists to prevent, produced by the component built to prevent it. Fixed by
tracking *every* unresolved intent rather than the most recent; giving each
invocation an **id** so a stale outcome cannot clear a newer attempt; making
`OperationResult` three-valued so `.indeterminate` resolves nothing; requiring
the journal to begin at sequence 0 with a first transition out of `queued`; and
checking sequence adjacency pairwise so corrupt input cannot trap the detector.

**The conformance suite (7).** `ConformanceFailure` — the suite's *own*
assertions — fell into the generic catch and became `.passed` for any declared
operation. A corrupted download, a duplicated listing, a rename that moved the
content generation and an ineffective delete **all passed**. The suite was
decorative for exactly the properties it existed to check. Two negative controls
now prove otherwise: `CorruptingProvider` must fail conformance, and a provider
refusing with the wrong operation name must fail.

### Also fixed

| # | Defect | Fix |
|---|---|---|
| 8 | A refusal naming *any* operation counted as correct, so an undeclared quota call refusing with `nestedFolders` passed | The refusal must name the operation attempted |
| 10 | `CorruptingProvider` took its ticket *after* an await, so which call got corrupted depended on actor resumption order rather than invocation order | Ticket reserved before the first await |
| 12 | Cancellation can end an `AsyncThrowingStream` **without throwing**, so a cancelled upload committed the truncated prefix as if complete | Cancellation checked during consumption and before mutation; a short read against a known length is now `.indeterminate` |
| 13 | `createContainer` discarded its ticket, so an ambiguously-successful container creation could not be simulated | Post-mutation hook invoked |
| 14 | `Configuration` is a mutable struct, so `pageSize = 0` bypassed the initialiser's guard and produced an endlessly repeating continuation token | Revalidated where it cannot be bypassed |
| 15 | `collect` appended *then* checked the limit, exceeding it in memory before enforcing it; a non-positive chunk bound was silently reinterpreted as 1 | Checked before appending; invalid bounds rejected |
| 16 | `requiresCredentials` was derived from `kind`, making anonymous provider endpoints — a real §31 case — unrepresentable | Stored, defaulted from `kind` |
| 17 | Several tests asserted less than their names claimed | Strengthened alongside the fixes |

### Still open, tracked rather than dropped

Finding **9** — the conformance suite's remaining weaknesses: an empty listing
passes "without loss"; rename does not assert the metadata generation changed;
failed uploads silently remove download, rename and delete coverage; ranges,
nested folders and container creation are not individually reported. Finding
**11** — `EventuallyConsistentProvider` visibility can regress across actor
reentrancy, and the shared counter advances on rename/delete while container
creation never starts a delay.

### Confirmed clean

- No `Sendable` or `nonisolated` misuse in the actors. Mutating `readsSinceWrite`
  inside a synchronous `filter` is actor-isolated and not a race.
- `ClientApplication` scope membership and protocol-range negotiation.
- MockProvider's retained call tickets and post-stream quota/parent checks avoid
  the obvious reentrancy errors.

---

## R-005 — The S3 provider and runtime persistence

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI 0.153.2, model `gpt-6-astra`, read-only sandbox |
| **Scope** | SigV4, S3 request builder, S3 error mapping, multipart planner, SQLite store, migration planner, append-only journal store, and their tests |
| **Findings** | 15 raised, 15 accepted (10 HIGH) |

**Seven confirmed by probe before being fixed — one crashed the test process.**
Three could have caused data loss in production.

### The three that could destroy data

| # | Defect | Probe |
|---|---|---|
| 3 | **Two different S3 keys addressed the same object.** `path(forKey:)` stripped a leading slash, so the literal key `"/a"` and the key `"a"` both resolved to `/a`. S3 keys are literal — a PUT could silently overwrite the wrong object. **A test enforced the defect.** | `"a" → /a`, `"/a" → /a` |
| 5 | **A failed integrity check read as clean.** Every `sqlite3_step` result other than `ROW` was treated as "done", so `SQLITE_BUSY`, a runtime error and outright corruption all became an empty result — and `integrityProblems()` accepts empty as healthy. A failed schema-version read likewise became version 0 | a stepping error returned `nil` |
| 13 | **HTTP 200 carrying an error body was reported as success.** `CompleteMultipartUpload` explicitly may do this, so an upload that failed would be recorded as committed — the worst lie a transfer engine can tell | `200 + InternalError → nil` |

### Also confirmed and fixed

| # | Defect | Probe / fix |
|---|---|---|
| 10 | Ceiling division `size + partSize - 1` **trapped** on a large configured part size — the planner crashing on its own public input | crash; now division without overflow, and the part size is bounds-checked |
| 11 | A 6 GiB part size produced 6 GiB parts, which S3 refuses **after the bytes are sent** | `largest part = 6 GiB`; growth now capped at S3's 5 GiB per-part maximum |
| 1 | Header names differing only in case produced `SignedHeaders=x-test;x-test` — a signature S3 rejects with an unexplained 403 | `signed = x-test;x-test`; now combined case-insensitively with values comma-joined and deterministically ordered |
| 9 | A malformed journal record was **coerced into a valid event**: unknown `kind` became a transition, unknown state became `.queued`, unknown process became `.backgroundService`. Corruption became invented history that passed replay validation | unknown kind became `transition(queued → validating)`; conversion now throws |
| 2 | Caller-supplied reserved headers survived alongside generated ones; supplying `Authorization` was worse — the caller's value was **signed** and then replaced, so the request differed from what was signed | builder-owned headers are now stripped in every case variant |
| 4 | `"minio.internal:9000"` was assigned whole to `URLComponents.host`, which does not populate `port` | host and port modelled separately; the port is part of the signed `Host` |
| 8 | A damaged suffix was discarded logically but left on disk, so a later append landed **beyond** the damage — written, fsynced, and never readable again | appends now truncate to the last validated boundary first |
| 6 | `@unchecked Sendable` gave no transaction isolation: caller B's insert could execute inside caller A's transaction and vanish on rollback. SQLite's serialized mode protects each C call, not a Swift closure | a recursive lock now serialises whole operations |
| 7 | Concurrent appends could seek to the same offset and overwrite each other | serialised |
| 12 | A hard-coded 5 TiB was labelled "AWS's maximum" — both wrong and stale | derived from 10,000 × 5 GiB |
| 14 | A ledger containing migration id 0 validated clean and then silently omitted that step | ids below 1 rejected; contiguity walked rather than enumerated |
| 15 | Six tests asserted less than their names claimed | strengthened — see below |

### Test-quality findings, all accepted

The scoping test for the signing key **changed the string-to-sign as well as
the key**, so it could have passed even if derivation ignored its inputs; it now
compares derived key bytes. Corruption tests compared only file *length*, which
same-length damage would pass; they compare bytes. The error-mapping test merely
evaluated three Booleans, so any wrong classification passed; it now asserts a
table. The WAL test never checked `synchronous` despite naming it. The journal
round-trip omitted timestamp, attempt and transition fields.

### Confirmed clean

Codex verified independently and found correct: SigV4's UTF-8 percent encoding,
uppercase escapes, empty path, trailing slash and consecutive slashes; query
sorting and empty values; the signing-key chain; that assigning the once-encoded
canonical URI to `percentEncodedPath` is right for raw S3 keys, including
`%2F` → `%252F`; SQLite statement finalisation on every path; that a failed
`BEGIN` cannot roll back an outer transaction; and that the journal parser
cannot loop forever on any input.

---

## R-006 — The S3 storage provider

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `S3Provider`, `S3Transport`, `S3XML`, `S3Identity`, the in-memory S3 stand-in, and both S3 test files |
| **Findings** | 15 — 8 high severity, 7 medium |
| **Disposition** | **All 15 accepted and fixed.** Nothing rejected. |
| **Evidence** | 284 tests, 0 failures; §151 conformance still 11 passed, 1 refused, 0 failures |

This was the most productive review so far, and the most uncomfortable. Eight of
the fifteen were ways a user could lose, duplicate or misidentify a file. Three
of them existed **because the pretend S3 used for testing was politer than the
real one** — it accepted requests Amazon would reject, so the tests agreed with
code that would have failed in production.

### The eight that could have cost somebody a file

| # | What was wrong | What it does now |
|---|---|---|
| 1 | Uploading a file called `report.txt` silently replaced any existing `report.txt`. In a bucket without versioning, the previous contents were simply gone. `StorageProvider.upload` is documented as creating a NEW item, so replacing one was never what was asked for | uploads carry "only write this if nothing is there" and refuse with a conflict naming the file. Whether the service honours that is now a per-endpoint fact rather than an assumption, because some S3-compatible services ignore it |
| 2 | A rename copied the file and then deleted **whatever was at the old name by then** — which, if somebody had saved new work there meanwhile, was content that had never been copied anywhere | the copy is tied to the exact version examined, and the original is checked again before it is removed. If it changed, it is left alone |
| 3 | The XML reader tidied whitespace off every value, including object keys. `" report.txt "` and `"report.txt"` are two different, valid S3 keys; they became one, so deleting the item standing for one would delete the other. A whitespace-only key vanished from listings entirely | text is preserved exactly. Tidying is available where whitespace is only formatting — flags, numbers, timestamps — and used nowhere near a key |
| 4 | Rename `a` to `b`, then create a new `a`: both live files ended up with the same identity, because the identity was derived from the name and the renamed file had taken its old one with it | the map now knows which name holds each identity and mints a fresh one rather than handing out a duplicate |
| 5 | A listing that said "there is more" but gave nothing to continue from was reported as **finished**. Every unlisted file would then look deleted, and a sync propagating deletions would act on it | an uncontinuable or unclear listing fails. A missing entry key fails too, rather than being skipped |
| 6 | The "finish this upload" step accepted a 200 with an empty or unreadable body as proof the object had been assembled | the reply must actually confirm it, or the outcome is unknown and must be reconciled |
| 7 | Every failure of the rename's final delete became a plain conflict — including "no answer came back". So a rename that had in fact completed was reported as needing a person to fix it | an unknown outcome stays unknown |
| 8 | Downloads used a queue with no limit. The side producing bytes ran ahead of the side consuming them, so a slow reader — writing to disk, hashing, paused — left the whole file in memory. That is precisely what §67 forbids | the byte streams are now demand-driven throughout: nothing is produced until somebody asks for the next piece. This changed a Core type (`ByteChunks`) and applies to uploads as well as downloads |

### The seven that were wrong rather than dangerous

| # | What was wrong | What it does now |
|---|---|---|
| 9 | Renaming a folder moved its empty marker, stranded every file underneath, reported success, and returned the result as a file | refused with a clear conflict until the real operation exists |
| 10 | A rename carried the old content marker forward. For a file uploaded in pieces the copy genuinely produces a different one, so the very next listing disagreed and the file looked changed a moment later | the destination's real marker is recorded. The pretend S3 now models this faithfully, which is what had hidden it |
| 11 | A file above five gigabytes could be uploaded but not renamed, and the resulting error was classified as worth retrying — so it would retry for ever | refused clearly as too large, with the real operation left as future work |
| 12 | The planner's part sizes were thrown away and a flat five-megabyte floor used instead. A sixty-gigabyte file would upload roughly forty-nine of them and then fail at piece 10,001. A file ending exactly on the ten-thousandth piece was also rejected | the planner's sizes are used, and the piece-count check runs before the work rather than after |
| 13 | An ETag with no dash in it was reported as a content checksum. A file in a bucket with managed encryption also has one, and it is not a fingerprint of the content — so comparing it locally would report perfectly good files as corrupted | only a checksum the service states outright is reported. One-piece uploads now send a SHA-256 fingerprint, which S3 verifies and echoes back, so there is a real end-to-end check where there was none |
| 14 | A reply saying the last byte was the largest number a computer can hold crashed the application while working out "the byte after that" — from an untrusted header | checked arithmetic |
| 15 | The "large file" test used thirty thousand bytes, which is under S3's five-megabyte minimum piece size, so it sent exactly **one** piece. Deleting the loop that sends the full ones would not have failed it. The pretend S3 also accepted wrong fingerprints, out-of-order pieces and undersized ones | the test sends twelve megabytes in three pieces and asserts as much; the stand-in enforces all three rules |

### What this says about testing against a stand-in

Findings 1, 10 and 15 all came from the same root: a pretend service that was
easier to satisfy than the real one. A stand-in is only worth having if it is at
least as strict as the thing it stands in for, and every rule added here was one
Amazon already enforces. That is now the standing rule for it.

None of this changes the honest position: **nothing here has ever talked to a
real S3 bucket.**

---

## R-007 — The persistence layer and the byte streams

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `CloudMappedSchema`, `RemoteItemStore`, `SQLiteBinding`, `SQLiteStore`, `S3Identity`, Core's `Payload`, and the store's tests |
| **Findings** | 9 — 5 high severity, 3 medium, 1 hollow test |
| **Disposition** | **All 9 accepted and fixed.** Nothing rejected. |
| **Evidence** | 313 tests, 0 failures |

The reviewer **ran the schema against a real in-memory database** rather than
reading it, and two of the findings come with the output that proves them:

```text
rename deletion: FOREIGN KEY constraint failed
missing-source rename, offered identity I in B: [('I', 'A', 'b')]
integrity: [('ok',)]
```

The second line is the alarming one. It is one account's file record being moved
by an operation carried out on behalf of a different account — and SQLite
reports the database as perfectly healthy afterwards.

### The five that could have corrupted identity or broken a core operation

| # | What was wrong | What it does now |
|---|---|---|
| 1 | The in-memory identity cache compared names the way Swift does, which treats two spellings of the same accented letter as equal. A storage service compares bytes and says they are two different files. So two genuinely different files shared one entry, and an instruction meant for one could be carried out on the other | identifiers compare byte for byte, and the cache is keyed by identifier rather than by text. An identifier from a provider is a string of bytes we never interpret, so comparing it as bytes is also the only honest reading of what it is |
| 2 | Text was handed to the database without saying how long it was, so it was cut short at the first zero byte — and read back the same way. A shortened name is a DIFFERENT name, which could match a file already there and quietly take over its record | the length is given on the way in and used on the way out |
| 3 | Renaming something that had never been recorded accepted whatever identity the caller offered, without checking who owned it. Offering another account's identity moved that account's file record — while returning a result claiming to be this account's. The destination was never checked against what the caller described either | the identity is settled against both the account and the name, and a description that names a different place or account is refused outright |
| 4 | A rename removed the old record and inserted a replacement. The rule protecting a file from deletion while a transfer refers to it then refused the removal — so renaming a file that was being transferred failed outright. Changing where a file is was never a deletion | the record is updated in place, and a test renames a file with a live transfer pointing at it |
| 5 | Two identity maps could share one lasting record. One renamed a file; the other went on handing out the old answer from its own cache, so a file created at the freed name inherited the moved file's identity | with somewhere lasting to look, nothing is cached at all. A local database file is cheap to ask, and a stale answer here costs a user their file's history |

### The three that were wrong rather than dangerous, and the hollow test

| # | What was wrong | What it does now |
|---|---|---|
| 6 | The new demand-driven byte reader counted from zero. A block of memory can be a *window* onto a larger one — what you get from dropping the first few bytes of something else — and such a window keeps the original numbering. Counting from zero asked for bytes outside the window, which does not return an error: it stops the whole application | counted from where the data actually starts, with a test that builds exactly such a window |
| 7 | Nothing checked for cancellation, so a cancelled transfer reading from memory would consume the whole payload and report success — recorded as finished after being told to stop | checked on every piece |
| 8 | Working out which migration steps were needed happened outside the lock that protects running them. Two callers could both read "version 0" and both decide step 1 was needed | the lock is held across both. **Verified by removing it again**: the step ran five times and four callers failed with "table already exists" |
| 9 | The test named "the wrong number of values is refused" supplied two values for four placeholders — which the database refuses anyway because those columns cannot be empty. It passed whether the count was checked or not | it uses a plain `SELECT`, checks the message says what was actually wrong, and also checks the right number still works |

### What this review did that the others did not

It **executed** the schema. Findings 3 and 4 were not arguments about what the
code might do; they were output from a database doing it. That is worth
repeating for future reviews: a schema can be run in a few lines of Python
against SQLite's in-memory mode, and two of the nastiest defects found so far
fell straight out of doing so.

---

## R-008 — The transfer engine

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `TransferEngine`, `JobJournal`, `TransferReconciliation`, `TransferRegister`, and the engine's tests |
| **Findings** | 10 — 7 high severity, 1 medium, 2 hollow tests |
| **Disposition** | **All 10 accepted and fixed.** Nothing rejected. |
| **Evidence** | 349 tests, 0 failures |

The riskiest code in the project so far, and the review found it. Seven of the
ten were ways a crash at the wrong moment produced a lost file, a duplicate
file, or a transfer recorded as finished that never happened.

The reviewer **built a working model of the journal's validation rules in
Python** and ran unsafe histories through it. Three ways round a guard I had
written the same afternoon fell straight out:

```text
invented success:                     problems=[]; state=committed; unresolved=[]
ordinary cancellation with open upload: problems=[]; state=cancelled; unresolved=['upload']
recovery bypass via committing:        problems=[]; state=committed; unresolved=['upload']
direct recovery ending (control):      problems=['unanswered ending']
```

The first line is a record consisting of nothing but a jump to "finished". No
file was ever sent, and it read as a delivered file.

### The seven that could have cost somebody a file

| # | What was wrong | What it does now |
|---|---|---|
| 1 | "Nothing is there" was treated as proof that sending again was safe. It is an answer at a moment in time, not a promise the request that never answered will not land a second later. On a service that gives every upload its own identity, a late arrival means two files | the decision now carries what sending again would risk. Where the file goes to a place we chose, a repeat rewrites the same place and is harmless. Where the service assigns identities, the engine refuses to send again unless somebody has explicitly accepted the risk at the call site. And a refusal on the resend *because the file is already there* is now read as good news — the original arrived after all |
| 2 | A file of the same name and length was accepted as the one we sent. The sequence: the intention is written down, the machine dies **before the upload is even sent**, and an older file of that name and length was already there. Recovery called the job finished and recorded a transfer that never happened — the user's file not backed up, and CloudMapped saying it was | evidence is now judged against the standard the job asked for. Length alone settles it only for a job that explicitly asked for the weakest standard; anything more needs a fingerprint or at least the service's own content marker. The destination is also now required to answer about the thing it was asked about |
| 3 | A failure to WRITE the success record was caught by the same handler as a failure of the upload, and written down as "the upload failed". The file was at the destination; recovery would have sent it again | the two are separated. Once the destination has acted, nothing that goes wrong afterwards can be recorded as the upload failing. If the record cannot be written, the loose end simply stands — which says exactly the true thing: something was attempted and we do not know what happened |
| 3b | A write could fail after partly landing, leaving the next entry number unknown. A later attempt could then write a second entry with the same number, making the whole file unreadable | a failed write poisons the record. Nothing further is written or attempted, because we cannot tell what reached the disk |
| 4 | Two records of the same job could be open at once. Both read the same file, both work out the same next entry number, both write there — and neither sees the other's unfinished work, so both could send the same file | refused within a process. Across processes that is the lease's job, and both now exist |
| 5 | Recovery could settle an operation that was **still running**, decide the destination had done nothing, and send the file again while the first request was still in flight. Two concurrent recoveries could also settle each other's attempts, because settling named nothing | settling must name which loose end it is tying off, and is refused while anything is in flight. An attempt finishing late can no longer clear a newer attempt's loose end |
| 6 | The engine never consulted the verification level the job asked for. A job asking for the content to be checked against a fingerprint committed having compared nothing. The resend path was worse — it walked straight through to finished with no check at all | both paths go through one check, which compares what it can and refuses to record a job as finished on weaker evidence than was asked for |
| 7 | The writer never refused an ending while something was unanswered, and the reader's guard covered only the recovery route — so the three histories above all read as valid | the rule applies to every route, in the writer and in the reader. Reaching "finished" additionally requires that something was actually reported as having worked |

### The two that were medium, and the two hollow tests

| # | What was wrong | What it does now |
|---|---|---|
| 8 | A machine dying between recording an upload's outcome and walking the job forward left it stuck for ever. Recovery returned the state and changed nothing; starting again was refused as an impossible change of state | a job that stopped part-way with nothing unanswered is now carried on — after asking the destination, because the record saying the upload worked does not mean the file is still there |
| 9 | The write-ahead test compared two journal entries after the fact. Moving the intent write to just **after** the upload would still have passed | the record is now inspected from **inside** the provider call, before anything has been changed. A second test proves the destination is never touched at all when the intention cannot be written |
| 10 | The test named "an ending cannot be recorded" required the unsafe record to be written successfully and then checked that reading it back complained. Fixing the writer would have made the test fail | it now asserts immediate refusal, an unchanged record, an unchanged state and a surviving loose end |

### What this review did that the others did not

It built an executable model of the rules rather than arguing about them. Three
guards written the same day were shown to be bypassable in seconds. That is now
the expected standard for anything in this project with a validator in it: if a
rule can be modelled in twenty lines of Python, model it and try to break it.

---

## R-009 — Downloads, the queue's neighbours, and the rules for trying again

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `StagingFile`, `ProviderBreaker`, `RetryPolicy`, `TransferRecoveryPass`, `TransferRegister`, the engine's download path, and four test files |
| **Findings** | 15 — 8 high severity, 5 medium, 2 hollow tests |
| **Disposition** | **All 15 accepted and fixed.** Nothing rejected. |
| **Evidence** | 419 tests, 0 failures |

### The eight that could have cost somebody a file

| # | What was wrong | What it does now |
|---|---|---|
| 1 | A staging path could be a shortcut to the user's document, or the SAME file under a second name, or a folder. Writing followed the shortcut and wrote into the document; throwing away a folder would have taken everything inside it. Nothing established that the thing being written to belonged to this download | all three are refused outright, with a check that is also available to a caller before it commits to a download |
| 2 | The "has the file changed?" check ran only when BOTH markers existed. With either missing, a part-finished copy of one version had the end of another appended to it | see below — one rule replaced all of these |
| 3 | Even matching markers did not protect the request that followed: the file could be replaced between asking and fetching, and a same-length replacement produced an old-start/new-end file that passed every check | " |
| 4 | A part-finished file with a hole in it — what a crash between the length being recorded and the bytes landing leaves — was resumed on its apparent length, and passed verification whenever no fingerprint happened to be available | " |
| 9 | A service that would not say how big a file is meant no range could be worked out, so the WHOLE file was appended to what was already held, duplicating it | " |
| 5 | Two downloads writing to one staging path each moved to the end and then both wrote from there, so one silently overwrote the other and the result was the right length and a mixture of two files | refused within a process, the same way two records of one job are |
| 6 | The startup sweep sent downloads through the same reconciliation as uploads. The file at the far end is untouched and matches perfectly, so a download interrupted at ten per cent was recorded as **finished** | downloads are left ready for the ordinary entry point, which resumes correctly, and the sweep claims nothing about them |
| 7 | A connection dropping mid-download was wrapped as a disk error, so it never reached the handler that knows what to do about an interrupted transfer. The job was left in a state the ordinary entry point could not resume from at all — a second attempt failed on an impossible change of state | the transfer's own errors pass through unchanged, and the entry point picks a job up from wherever it stopped |

**Findings 2, 3, 4 and 9 all had one answer: carry on only when the result can be
proven afterwards.** Each of them produces a file of the right length that
nothing about the transfer would question, and comparing lengths catches none of
them. Comparing the finished file against a fingerprint catches all four. So
resuming now requires a known size, a matching content marker, *and* a
fingerprint that will be available at the end. Without all three the part
already held is discarded and the file fetched afresh — slower, and correct.

### The rest

| # | What was wrong | What it does now |
|---|---|---|
| 8 | A detected corruption left the staging file at full length, so every retry took the "already fully fetched" path, checked the same wrong bytes and failed identically — a retry that could never repair anything | a result proven wrong is thrown away, so the next attempt starts clean. This is a justified removal: it is proven not to be the file being fetched |
| 10 | One badly-named file during a breaker's trial attempt locked a service away **permanently**. The early returns for failures that say nothing about a service's health never gave the trial slot back | any reported outcome ends the trial, whatever it was. An unused trial can also be handed back |
| 11 | The trial was a flag, not an identity, so an unrelated older job's failure cleared somebody else's trial slot — leaving one job running while a second was let through as though it were alone | the trial is a token that must come back with the result |
| 12 | A service asking to be left alone for 9,999 seconds was asked again after 120. That is not a compromise, it is ignoring the instruction — and the repeated refusals used up the attempt budget, so the transfer gave up before the service had said it was ready | guidance is obeyed in full. Waiting is durable now, so a long wait costs nothing. Beyond a day it is reported instead, because a service asking for that is not asking us to wait — it is saying it cannot help |
| A | Ownership was not re-checked after the network wait, so two processes could write competing conclusions into one job's record | confirmed again before anything is written down |
| B | The lease was released before the journal was closed, in an unawaited task. Another sweep could take the lease, fail to open the still-open record, and permanently set aside a perfectly recoverable job | closed first, released second |
| C | `try?` hid failed writes. A job could be reported as needing a person while the durable record still had it queued for automatic recovery — so nobody would ever be told | a write that fails is reported as the two records having drifted apart |

### The two hollow tests

`testAnAlreadyCompleteDownloadIsOnlyChecked` asserted success and nothing else,
so fetching the whole file again would have passed it — it now counts the
fetches. And `testTheWaitNeverGrowsPastTheCeiling` used a budget whose largest
wait was 64 seconds, so removing the 120-second cap entirely would still have
passed; it now uses a budget generous enough that the doubling actually reaches
the ceiling, and asserts that it did.

### What this review did that the others did not

It attacked the **filesystem**, which none of the previous eight had. Three of
the four worst findings — the shortcut, the second name for the same file, and
two writers at one path — are not about protocols or state machines at all. They
are about the fact that a path is not a file, and that the thing at the end of it
may be something the user cares about.

---

## R-010 — The SFTP protocol layer and SSH credential handling

| | |
|---|---|
| **Date** | 2026-09-05 |
| **Reviewer** | Codex CLI, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `SFTPWire`, `SFTPMessages`, `SFTPFilename`, `SFTPConversation`, `SSHHostKeys`, `SSHServerIdentityCheck`, `SSHPrivateKeyFile`, `SFTPSignIn` and their tests |
| **Findings** | 11 — 2 high severity, 8 medium, 3 hollow tests (counted within the eleven) |
| **Disposition** | **All 11 accepted and fixed.** Nothing rejected. |
| **Evidence** | 549 tests, 0 failures |

### The two that were serious

**Two spellings of one accent merged into a single file.** `SFTPFilename` stores
bytes and compares by bytes, exactly so that two different files on a server stay
two different files. But the method that turns those bytes back into the string
CloudMapped uses as an identity passed readable names through unchanged — and
Swift compares strings by what they MEAN, not by their bytes. An accent written
as one character and the same accent written as a letter plus a combining mark
are different bytes and equal strings. Anything keyed by that form merged them,
and one of the two files would have disappeared. **The exact defect the type
exists to prevent, arriving through its own conversion method.**

The rule is now narrower: a name passes through unchanged only when its bytes are
the single canonical spelling of what it means. Every equivalence class has
exactly one such spelling, so two names that pass through and compare equal
really are the same name.

**A changed host key was swallowed and the connection accepted.** Working out the
verdict and acting on it are two steps, and between them another part of the app
can record a replacement key. The "unchanged" branch then called `remember`,
which correctly threw — and a `try?` discarded it, and the connection was
accepted with the superseded key. Noting a server was seen again now re-checks
the record in one instruction and refuses if it has moved.

### The rest

| # | What was wrong | What it does now |
|---|---|---|
| 3 | A valid PREFIX was accepted as a valid message. A status reply with a malformed message field was read as a **successful operation**; a listing carrying more entries than it promised silently dropped the extras; a version reply that ran out mid-extension returned the ones before it | absent and malformed are now different things, and bytes left over after a reply mean it was misread |
| 4 | An attribute flag we do not recognise was ignored. Every flag says "and then this many more bytes follow", so an unknown one means everything after it is read at the wrong offset — and inside a listing those bytes become the next filename | refused, as the draft requires |
| 5 | Cancelling left the caller suspended for ever AND its number occupied. Enough of those and every number is taken and nothing can be asked at all. A caller cancelled before asking could still send a delete | a cancellation handler releases both, and cancellation is checked before anything is sent |
| 6 | The file holds the public half three times and only two were compared, so altering the third went unnoticed. Key material of any length at least 32 was accepted and the first 32 used | all three compared, and the length must be exact |
| 7 | An ECDSA private value encoded as a negative number was read as though positive, and a file whose stated kind contradicted its curve was accepted, returning a key of a different size from the one it claimed | both refused |
| 8 | No size limit before reading a chosen file into memory several times over. The file is picked by a person, who can pick anything | checked before reading |
| 9 | Extended attribute values were read as text, so an unreadable byte became a replacement character — writing them back sent something different from what arrived, and two different values became one | kept as bytes |
| 10 | Splitting a run of messages removed from the front of a buffer each time, so a batch cost time proportional to the SQUARE of how many there were. A megabyte of the smallest legal messages means tens of gigabytes of shifting, and a server can send exactly that | an index, tidied once at the end |

### The three hollow tests

Allocating the first two hundred request numbers never approaches wraparound, so
removing the skip-what-is-in-use check would still have passed — the counter is
now driven all the way round with one number held. The padding test accepted a
successful parse without checking anything, so removing padding validation
entirely would have passed — it now requires that a file which parses produces
the same key, and that one whose bytes really changed was refused. And every
"truncation" removed the end marker, exercising only the envelope check — a
line is now dropped from the middle instead.

### What the review confirmed as correct

Every message number, the framing lengths, the field order in every builder,
LSTAT as 7 and STAT as 17, and the argument order of OpenSSH's replacing rename.
The escape scheme preserves individual byte sequences including invalid UTF-8.
No traversal defect from backslashes, trailing dots, reserved names or
separator-looking Unicode. No double completion of a promise, and no path where
a credential reaches a command line.

---

## R-011 — the SFTP provider

**Reviewed:** 2026-09-05 · **By:** Codex (`codex exec`) · **Scope:**
`SFTPProvider`, `SFTPPaths`, `SFTPConnection` and their tests.

**Findings: 18. Accepted: 18. Rejected: 0.** Thirteen were rated most serious.
Two of the eighteen cannot be fully closed inside version 3 of the protocol and
are recorded as known limits (#71, #72) rather than described as fixed.

This was the most valuable review so far, and the reason is worth stating: it
did not read the code and reason about it. It ran the code against Apple's own
SFTP server and modelled the path rules in Python. The most serious finding was
**demonstrated, not argued**.

### The one that mattered most

**A shortcut part way along a path escaped the folder the user chose.** The
check asked whether the path READ as being inside — does it start with the
chosen folder, does it ever step back up. It does not follow that the operation
lands inside. If any part of the path is a shortcut to somewhere else, the text
says inside and the server goes elsewhere.

The provider did look for shortcuts, using the form of the question that does
not follow them. That form only declines to follow the LAST part of a path.
Every part before it is followed as a matter of course — which the review proved
by asking the real server about `/etc/hosts` on macOS, where `/etc` is a
shortcut to `/private/etc`, and getting an answer.

The fix asks the server where a path actually lands and checks that. The test
for it asks the server directly first, as a control, so it cannot pass merely
because the file was unreachable — and it was verified to fail with the fix
removed.

### All eighteen

| # | What it was | What was done |
|---|---|---|
| 1 | A shortcut part way along a path escaped the chosen folder | the server is asked where the path lands; the answer is checked, not the text |
| 2 | The shortcut check at the end of a path had a gap between checking and using | a shortcut is never acted THROUGH at all; the remaining gap is inherent to the protocol (#71) |
| 3 | A failed rename deleted the finished temporary file **unconditionally**, including when the outcome was unknown | removed only when the server actually said no; otherwise left, and the error names where it is |
| 4 | The rename that publishes an upload names the temporary file by path after letting go of its handle | not closable — version 3 has no rename-by-handle (#71) |
| 5 | A source that stopped short was published as a complete file | the promised length is checked against what arrived; nothing is published if they differ |
| 6 | Without a database, a rename returned the OLD path's identity while a later look-up returned the NEW path's | the identity map S3 already had is now shared by both |
| 7 | Renaming a folder left everything inside it named at the old address, so a whole folder would be re-uploaded | the rename carries the contents' records with it |
| 8 | A rename carried the old "has this changed?" marker across, hiding a change made in between | the marker is taken from a fresh look |
| 9 | A listing token worked on any folder, and worked more than once | bound to its folder, and used up |
| 10 | An entry that failed a check silently vanished, so a listing read as complete and was short | the listing fails instead |
| 11 | Handing out a read offset and moving it on were two steps, so overlapping reads got the same offset | one indivisible step, and an overlapping read is refused |
| 12 | A reply longer than asked for was accepted, and the served range was reported as the range requested | over-long replies refused; the range is trimmed to the size |
| 13 | A size from the server was converted in a way that STOPS THE PROGRAM if it does not fit | converted in the way that gives back nothing instead |
| 14 | The SSH channel was created from off its own event loop, touching unlocked state from two threads | created on the loop that owns it |
| 15 | Each arriving piece of the stream was handed on in its own task, and nothing kept them in order | the stream is split in the network handler, which runs in order |
| 16 | A root of `/` rejected everything under it; a trailing separator let a delete remove the chosen folder | both handled |
| 17 | Part-finished uploads and server handles were not always let go of | handles fixed earlier; the leftover files now need a sweep (#72) |
| 18 | The upload-visibility test could pass without observing the upload | already fixed before this review landed — a control plus a sample count |

### What the review confirmed as correct

The temp-then-rename shape itself, the refusal to claim a checksum, the message
numbers, and the identity derivation. It found no defect in the host-key
handling or the private key reader, both of which R-010 had already been
through.

### On finding 18, and one of my own

Finding 18 was already fixed when the review landed, because R-010's fixes
overlapped it. It is recorded as accepted rather than quietly dropped.

Separately, three tests written FOR these fixes were themselves wrong on the
first attempt: they built paths from the unresolved temporary directory, so two
of them would have passed with the confinement removed. macOS reports its
temporary directory under `/var`, which is itself a shortcut to `/private/var`,
and Foundation's own `resolvingSymlinksInPath` collapses `/private` back out
again. Calling `realpath` directly fixed it. Worth recording because it is the
same mistake the code made — trusting how a path reads.

---

## Pending reviews

Queued for Codex under §249. §252's "record the pending review" fallback applies
only when Codex is genuinely unavailable — it is not a standing excuse to skip.

| ID | Scope | Raised |
|---|---|---|
| R-004 | The §188 documentation set (25 documents) | 2026-09-05 |
| R-005 | CI and security workflows | complete |
| R-012 | The transfer engine once it drives a real provider end to end | pending |
