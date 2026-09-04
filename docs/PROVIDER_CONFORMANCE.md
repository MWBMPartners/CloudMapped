# CloudMapped Provider Conformance

This document governs how a CloudMapped provider is proved to work: the formal conformance suite every provider implementation must pass (§151), the deterministic test providers the suite runs against (§152, §231), the rule that `MockProvider` exists before anything depends on a real provider, and the conditions under which compatibility probes may touch a live provider account (§150). It is the evidence half of the contract defined in [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md); it does not restate that contract, and it uses the type vocabulary fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) §8. No conformance suite, no test provider and no provider implementation exists yet — everything below is normative specification written in the future voice.

---

## 1. What conformance is for

Conformance answers one question: **does this provider behave the way its `ProviderManifest` says it does?** It is not a test of whether the provider is useful, fast or popular. It is a test of whether its declarations are true.

Three rules follow, and they are the reason the suite exists at all.

| Rule | Consequence |
| --- | --- |
| **A support state is earned by recorded evidence, never asserted.** | `Certified`, `Supported` and `Beta` each require a passing conformance run at the level defined in section 6. A manifest claiming a state with no recorded run is wrong, and manifest validation must treat it as wrong. |
| **The suite tests declarations, not a fixed feature set.** | A provider that does not declare `versions` is not failed for lacking versions. It *is* failed if `versions` is absent from the manifest but the implementation half-answers a versions call, or if `versions` is declared and does not work. |
| **A provider is re-proved after every upstream change.** | A provider whose conformance run predates a breaking upstream change is not in the state its manifest claims. Re-running the suite is part of responding to breakage, not an optional follow-up. |

The failure mode all of this exists to prevent is the one the verified survey of the sibling estate actually found: a working, tested, CI-green cloud upload implementation in which **every upload result is constructed unverified and the cloud module contains no checksum code at all**. Nothing in that codebase was lying; there was simply no test that would have noticed. A conformance suite that only exercises the happy path reproduces exactly that outcome.

---

## 2. How the suite is structured

### 2.1 Two tiers

| Tier | Runs against | When | Mandatory |
| --- | --- | --- | --- |
| **Tier 1 — deterministic conformance** | The test providers in section 4. No network, no real account, no wall clock. | Every commit, in CI, on every provider implementation. | Yes, for every provider without exception. |
| **Tier 2 — live compatibility probes** | A dedicated provider test account, never a customer account (§150, section 5). | Scheduled, and on demand before a support-state change. | Only for `Certified`; recommended for `Supported`. |

Tier 1 is where correctness is established. Tier 2 establishes only that the real provider still behaves as the manifest and the test providers assume — it is a drift detector, not a substitute for tier 1.

### 2.2 Declared-capability gating, and the negative half

For each of the twenty-four capability names in [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 5.1, the suite runs one of two paths:

- **Declared as supported** → the positive cases for that capability run, and must pass.
- **Declared as unsupported, or unknown** → the **negative** case runs: calling the capability must fail immediately, with a distinguishable error, before any byte moves and before any remote state changes.

The negative half is not optional and is not a formality. It is what catches silent emulation — a `move` quietly implemented as copy-then-delete on a provider that declared no `move`, which converts an unverified copy into a real deletion and is precisely the data-loss shape §254 forbids.

### 2.3 Every case is written failure-first

A conformance case that only asserts "the operation returned success" proves nothing. Each case below specifies the assertion that would fail if the behaviour were absent, and the suite is reviewed against that standard rather than against test count.

---

## 3. The conformance suite (§151)

§151 names thirteen required areas. Each is expanded below into what it proves, what it must assert, and the specific failure mode it exists to catch.

### 3.1 Auth

**Proves:** a valid credential establishes a usable `AccountConnection`, and the credential itself is never copied out of the operating-system credential store.

**Must assert:** an `AccountConnection` is established from a `CredentialReference` alone; every declared authentication method in the manifest is exercised; token refresh occurs before expiry and the refreshed token is written back to the credential store, not held in memory only; **multiple simultaneous connections to the same provider work independently** (§42) — the suite explicitly constructs three connections to one provider and drives them concurrently; no secret value appears in any log, diagnostic bundle, error message or `TransferReceipt`.

**Catches:** a provider modelled as a singleton account, which the brief names as a forbidden design (§42) and which is difficult to unwind once persisted state assumes it. Also catches credential material leaking into diagnostics, which the survey found to be a live concern in the estate.

### 3.2 Invalid auth

**Proves:** authentication failures are classified correctly, fail fast, and are distinguishable from every other failure.

**Must assert:** a rejected credential produces health `Authentication Required` and never `Degraded` or `Rate Limited`; the failure is **not retried** — authentication errors are in the fail-fast class, not the backoff class; an expired token that cannot be refreshed is distinguished from a credential that was never valid; a provider disabled by policy produces `Disabled Remotely`, **not** `Authentication Required` (§146 — one is the user's to fix, the other is not); revoking a credential mid-transfer stops the transfer cleanly, with the partial state recorded in the journal rather than lost.

**Catches:** the support-ticket-generating conflation of "you are not signed in" with "we turned this off", and retry loops that hammer a provider with a credential that will never work — a documented cause of account lockout.

### 3.3 Pagination

**Proves:** enumeration is complete and stable, at boundaries and under change.

**Must assert:** a listing of exactly one page, exactly one page plus one item, and many pages each returns every item exactly once; the empty container returns an empty list and not an error; a page token that has expired or been invalidated produces a clean restart rather than a truncated listing silently treated as complete; items added or removed **during** enumeration do not cause an item present throughout to be missed; the maximum and default page sizes declared in `limits.pagination` are the ones actually used.

**Catches:** the single most dangerous enumeration bug in a sync engine — a truncated listing being interpreted as "these files no longer exist", which converts a pagination defect into deletion of the user's data.

### 3.4 Upload

**Proves:** every upload method the provider declares works, and produces a `RemoteItem` with provider-native identity.

**Must assert:** the zero-byte file; the one-byte file; a file at exactly the multipart threshold, one byte below it, and one byte above it; a file at exactly the minimum and maximum declared part sizes; a file requiring the maximum declared part count; where `multipart` is declared, a failed part aborts the whole upload rather than leaving orphaned parts at the provider; where `resumableUpload` is declared, an interrupted upload resumes from its offset and does not restart from zero; memory use is bounded and does not scale with file size (§67); the resulting `TransferReceipt` records the source identity, content generation, destination identifier, route, executor and verification method (§20).

**Catches:** the three concepts §69 forbids conflating — multipart, resume and delta — being implemented as one, and unbounded memory growth on large files.

### 3.5 Download

**Proves:** bytes come back identical, and the read path is as robust as the write path.

**Must assert:** downloaded bytes match the source byte for byte, verified by checksum and not by size; streaming works without materialising the whole file; temporary files are created securely and removed on both success and failure; where `ranges` is declared, a range request returns exactly the requested bytes; where `resumableDownload` is declared, an interrupted download resumes; cancellation mid-download stops promptly and leaves no partial file where a complete one is expected; a signed URL that expires mid-download is refreshed rather than producing a corrupt result (§68).

**Catches:** partial downloads presented as complete, and expired-URL truncation — which produces a file of plausible size containing the wrong bytes, and which nothing but a checksum will detect.

### 3.6 Rename

**Proves:** rename targets the intended item and nothing else.

**Must assert:** rename is performed by provider-native identity, never by name; renaming to a name that already exists behaves according to the declared duplicate policy and never silently overwrites; a case-only rename works where the provider is case-sensitive and is handled explicitly where it is not; a rename that changes only Unicode normalisation form is handled deliberately; where `rename` is declared but `move` is not, a rename that would change container is refused rather than emulated; `ContentVersion` is unchanged by a rename, while `MetadataVersion` advances (§72).

**Catches:** the name-as-identity assumption, which is the root of most wrong-file operations and which the `DuplicateNameProvider` exists to expose systematically.

### 3.7 Delete

**Proves:** deletion removes exactly what was asked for, and destructive operations are never speculative.

**Must assert:** deleting a non-existent item is idempotent and does not error the job; where `trash` is declared, delete-to-trash and permanent delete are separately reachable and separately tested, and `restore` returns the item intact; deleting a container with contents behaves as declared and never partially succeeds without reporting which items remain; a delete whose outcome is **uncertain** — a timeout, a dropped connection — is reconciled by re-reading state and never blindly repeated (§66); no delete is issued on the basis of an unverified transfer result (§254).

**Catches:** the "delete local after transfer" hazard. The survey found a sibling application that constructs every upload result unverified; exposing a delete-after-transfer feature on top of such a result is a data-loss bug waiting for a bad network day.

### 3.8 Interruption

**Proves:** the durable journal is genuinely durable, at every state.

**Must assert:** an interruption is injected at **each** of the states in §65 — queued, validating, waitingForPolicy, waitingForNetwork, waitingForSourceStability, transferring, finalising, verifying, committing — and in each case the job resumes correctly or fails safely, never silently completing and never double-committing; the four interruption classes are each exercised: process kill, service restart, simulated reboot, and network loss; interruption **between** the remote commit and CloudMapped recording it is reconciled by re-reading remote state, not by re-issuing the operation; limiter cooldowns and circuit-breaker state survive restart (§39), so that a restart does not release every queued job at once.

**Catches:** the retry storm on restart, and the double-upload produced when an operation succeeded remotely but the acknowledgement was lost.

### 3.9 Quota

**Proves:** space exhaustion is a predicted, explained condition rather than a mid-transfer surprise.

**Must assert:** where `quota` is declared, used and available space are read and are used by preflight (§64); a transfer that would exceed quota is refused **before** any byte moves, with the numbers in the message; quota exhausted mid-transfer produces a clean, resumable failure and never a partially written item presented as complete; quota exhaustion enters an **account** cooldown and not a provider-wide one, so other accounts on the same provider continue; where `quota` is not declared, the absence is surfaced honestly rather than shown as unlimited.

**Catches:** unknown quota being rendered as unlimited, and one account's exhaustion stopping every account on the provider.

### 3.10 Unicode

**Proves:** names survive the round trip, and where they cannot, the user is told before the transfer rather than after.

**Must assert:** a corpus covering non-ASCII scripts, combining marks, both NFC and NFD forms of the same name, emoji including sequences with zero-width joiners, right-to-left text and bidirectional overrides, names at the declared byte limit versus the declared character limit — these differ and both must be tested — leading and trailing spaces and dots, and every character listed in `limits.filenameLimitations`; a name that cannot be represented is refused at preflight with the reason and the proposed mapping, never silently mangled; a filename mapping applied on write is exactly reversed on read; two names differing only by normalisation form are handled per the provider's declared behaviour and never assumed to be distinct or assumed to be the same.

**Catches:** the round trip that silently changes a user's filename, and the byte-versus-character limit confusion that makes a name pass validation locally and fail remotely.

### 3.11 Max size

**Proves:** the declared maximum file size is real, and enforced early.

**Must assert:** an item one byte over `limits.maximumFileSize` is refused during **preflight**, with the limit and the actual size stated (§40's preflight-oversize requirement); an item exactly at the limit succeeds; where the limit is unknown, the conservative built-in fallback applies and the provider says the limit is unproven rather than unlimited; the limit-precedence order is exercised — a live provider response overrides an advertised limit, which overrides the built-in fallback; a limit discovered at runtime to be lower than declared updates `ProviderPolicy` and is recorded.

**Catches:** the oversize failure discovered after ninety per cent of a large file has been uploaded, and an unknown limit being treated as no limit.

### 3.12 Rate limits

**Proves:** the central limiter behaves as [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 7 requires, under real throttling shapes.

**Must assert:** `Retry-After` is honoured in both delta-seconds and HTTP-date forms, and the longer of `Retry-After` and computed backoff always wins; **jitter is present** — the suite runs many concurrent jobs into a throttle and asserts that the retry timestamps are spread rather than clustered, which is the only assertion that actually catches a missing jitter term; the circuit breaker opens on the threshold, fails fast while open, admits **exactly one** probe when half-open, and closes only on that probe succeeding; provider cooldown pauses every account and account cooldown pauses one; cooldowns survive a restart; no provider-local retry loop exists — the suite asserts the total request count against the throttle, which a hidden second retry loop would inflate; long-window limits (hourly, daily) produce a cooldown rather than seconds of backoff.

**Catches:** the retry storm §39 explicitly names. The survey recorded a sibling retry helper that decrements a counter and re-runs **immediately** — no jitter, no `Retry-After`, no circuit breaker. This case set exists so that shape cannot reach CloudMapped unnoticed.

### 3.13 Corruption

**Proves:** verification is actually performed, actually independent, and actually blocking.

**Must assert:** bytes altered in transit are **detected** at every declared verification strength (§70) and never reported as success; a truncated upload is detected; a single corrupted part within a multipart upload is detected and, where `chunkRepair` is declared, repaired without re-uploading the whole item; a provider returning a **correct-looking checksum for wrong content** is not trusted — verification evidence must be independent of the claim being verified; verification failure enters §71's repair sequence in order, confirming the source is unchanged before doing anything else; a job that fails verification **never** reaches `committed`, and nothing downstream — no delete-after-transfer, no sync-state advance, no `TransferReceipt` marked verified — acts on it.

**Catches:** verification that exists as a field rather than as a behaviour. This is the single most important case set in the suite, because the survey found a real, shipping, tested implementation in this estate where it is missing entirely.

### 3.14 Additional required cases

These are additions by this document, not part of §151's list. They are required because the specification makes claims that would otherwise go unproven.

| Case | Asserts |
| --- | --- |
| **Manifest validation** | Every required field is present and well-formed; `stableIdentifier` matches the persisted identifier; a `Certified` support status with a provenance other than `officialDocumentedAPI` is rejected ([`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 9.2). |
| **Specification version negotiation** | A manifest declaring an unimplemented MAJOR is refused and surfaced as `API Incompatible`; a lower MINOR loads with newer names absent; a higher MINOR loads with unknown fields ignored and the fact recorded. |
| **Undeclared capability** | Every undeclared capability fails immediately and distinguishably, with no remote state change (section 2.2). |
| **Health transitions** | Every `ProviderHealth` state is reachable, carries the evidence that caused it, and never widens capability on recovery without a successful operation of that capability. |
| **Retirement stages** | `Read-only` refuses the provider as a destination at **preflight**; `No New Connections` blocks creation while leaving existing connections working; `Retired` keeps historical receipts readable. |

---

## 4. Test providers (§152)

### 4.1 They are composable wrappers, not eight codebases

§152 names eight test providers. Implementing them as eight independent providers would produce eight divergent notions of correct behaviour and eight places for a bug to hide. Instead, `MockProvider` is the single deterministic reference implementation, and the other seven are **wrappers** that intercept its operations and inject one specific misbehaviour each. Wrappers compose, so `RateLimitedProvider(FlakyProvider(MockProvider))` is a valid and useful configuration — and the combinations are where the interesting bugs live, because a retry path that is correct under throttling alone is often wrong under throttling plus intermittent failure.

Every test provider is compiled out of release builds. A release build that can instantiate one does not ship.

### 4.2 The family

| Test provider | Simulates | Exists to catch |
| --- | --- | --- |
| **`MockProvider`** | A well-behaved, fully deterministic provider with a complete capability set — see section 4.3. | Everything, first. It is the reference against which every wrapper's misbehaviour is defined, and it makes engine bugs attributable to the engine rather than blamed on a real provider's quirks. |
| **`SlowProvider`** | Controllable latency at every point: slow connection establishment, slow first byte, slow inter-chunk gaps, a stall of arbitrary duration mid-stream, and a slow response to cancellation. | Timeouts tuned to a fast network; progress reporting that only functions when operations are quick; cancellation that does not take effect mid-operation; stall detection that either never fires or fires during a legitimately quiet phase; concurrency budgets that deadlock when slots are held for a long time; blocking work on a thread that must not block. |
| **`RateLimitedProvider`** | Throttling in every shape a real provider uses: `429` with delta-seconds `Retry-After`, with HTTP-date `Retry-After`, and with none at all; per-account and per-provider ceilings; short-window and long-window (hourly, daily) limits; and a throttle that persists across a restart. | Retry storms; `Retry-After` ignored, shortened or misparsed; missing jitter; a circuit breaker that never opens, never closes, or admits a burst when half-open; cooldowns held only in memory; one account's throttle stopping every other account; a hidden second retry loop inside the provider. |
| **`FlakyProvider`** | Seeded, reproducible intermittent failure: connection resets at chosen byte offsets, `5xx` responses, timeouts, truncated responses, and — critically — failure **after** the remote operation succeeded but **before** the acknowledgement arrives. | Missing idempotency and reconciliation strategies (§66); uncertain operations being blindly repeated; resume that silently restarts from zero; orphaned multipart parts left at the provider; double-uploads; journal states that do not survive the failure they were designed for. |
| **`CorruptingProvider`** | Data that is not what was written: flipped bits, truncation, a single corrupted part within a multipart upload, bytes correct but checksum wrong, and **checksum correct but bytes wrong**. | Verification that is declared but not performed; verification that trusts the provider's own claim rather than independent evidence; a repair sequence that cannot identify the affected segment; any downstream action — delete-after-transfer, sync-state advance — taken on an unverified result. This is the wrapper aimed directly at the gap the survey found in the estate. |
| **`EventuallyConsistentProvider`** | Delayed visibility: a just-written item absent from the next listing; a just-deleted item still present; metadata lagging content; read-after-write returning a stale version; and a delta feed that omits a change it will report later. | The most dangerous sync bug there is — **absence from a listing interpreted as deletion**, which mirrors a stale view back over the user's data. Also catches verification performed before the write is visible, delta anchors advanced past changes not yet observed, and duplicate uploads issued because the first upload was not yet visible. |
| **`DuplicateNameProvider`** | A container holding two or more items with the same name and distinct provider identities, plus case-only collisions and Unicode-normalisation collisions. | Every place a name is used as an identity: sync selecting the wrong file, rename hitting the wrong item, delete removing the wrong item, and conflict resolution comparing the wrong pair. A provider that passes here has proved it addresses items by provider-native identity throughout. |
| **`ChangingAPIProvider`** | An upstream that changes underneath a running system: response field names and shapes change, the error format changes, pagination token format changes, and a previously working capability starts refusing. | Parsers that crash or, far worse, silently mis-parse into plausible-looking wrong values; upstream breakage misreported as a network error, a user error or a transient failure instead of health `API Incompatible`; provenance and health not updating when the assumptions behind them stop holding; a vanished capability not being reflected in the effective capability set. This is the wrapper that proves §34's "do not hide instability" is implemented rather than merely written down. |

### 4.3 `MockProvider` comes first, and is deterministic (§231)

§231 is a sequencing requirement, not a suggestion: **a deterministic `MockProvider` is built before anything relies on a real provider.** Bunkr is the intended first real provider (§40) and its scope and terms-of-service position are unassessed (**OG-5**), so the platform must be buildable and testable without it. `MockProvider` is also the mechanism by which §3's "not a Bunkr-specific application" is enforced mechanically rather than by review: an engine developed against a mock cannot quietly acquire a dependency on one real provider's behaviour.

`MockProvider` must support all twelve behaviours §231 names:

| Behaviour | Requirement |
| --- | --- |
| **Files** | Items with content, size, timestamps, provider-native identity, `ContentVersion` and `MetadataVersion`. |
| **Folders** | Containers, and nested folders, each independently switchable so that flat and hierarchical providers can both be simulated. |
| **Upload** | Full, multipart and resumable, with configurable thresholds and part-size limits. |
| **Download** | Streaming, ranged and resumable. |
| **Rename** | By provider identity, with configurable case sensitivity and normalisation behaviour. |
| **Delete** | Permanent and to-trash, with restore. |
| **Quota** | Configurable total and used, with the ability to exhaust mid-transfer. |
| **Rate limits** | Configurable request and volume ceilings, and the ability to emit each `Retry-After` form. |
| **Latency** | Configurable per operation and per phase, driven by a virtual clock rather than by sleeping. |
| **Failures** | Injectable by operation, by attempt number and by byte offset. |
| **Checksums** | Real checksums computed over stored bytes, so that verification can be genuinely proved rather than stubbed. |
| **Pagination** | Configurable page size with stable ordering, plus expirable page tokens. |

**Determinism is a hard requirement**, because a flaky test suite for a data-safety product is worse than no suite — it trains everyone to re-run rather than to investigate:

- All randomness comes from an explicit seed. The seed is printed on every failure so that any failure reproduces exactly.
- Time comes from an injected virtual clock. No test sleeps, and no behaviour depends on wall-clock duration.
- No network, no real filesystem outside a test-scoped temporary directory, and no shared global state between cases.
- Identical results across runs, across machines and across concurrency levels. Enumeration ordering is stable and specified.
- A test that passes only sometimes is a defect in the test provider, and is fixed rather than retried.

---

## 5. Live compatibility probes (§150)

### 5.1 The prohibition comes first

**Compatibility probes never run against customer content.** §150 states this without qualification and it is the governing rule of this section. Every requirement below is a mechanism for making that rule structurally true rather than a matter of care.

| Rule | Detail |
| --- | --- |
| **Dedicated test accounts only** | A probe runs only against an account provisioned for the purpose. §150 describes these as future; none exists, and none can exist for Bunkr while **OG-5** is open. |
| **Never a customer's credentials** | A probe never uses a `CredentialReference` belonging to a user's `AccountConnection`, and probe credentials live in a separate store that the probe runner alone can reach. |
| **Never on a customer's machine** | Probes run in MWBM-controlled infrastructure. A user's installation never runs one, and no remote-policy value may cause it to (§147 — policy is data, never instructions). |
| **Scoped to a dedicated container** | Writes go only into a container created by the probe run and identified as such. A probe never enumerates, reads, writes or deletes outside it. |
| **Synthetic content only** | Probe payloads are generated. No customer file, and no file derived from one, is ever uploaded by a probe. |
| **Cleans up, and reports when it cannot** | Every artefact is removed at the end of the run. A failed cleanup is reported as a probe failure, not swallowed. |
| **Rate-limited like everything else** | Probes pass through the central limiter under a probe-scoped budget and can never consume the budget that real user work depends on. |
| **A probe failure never damages a user** | A failed probe may update recorded health, provenance evidence and diagnostics. It must never revoke a user's connection, pause a user's transfer or narrow a user's capability set on its own. |

### 5.2 What probes are, and are not, allowed to change

A probe run is evidence. It may:

- update `ProviderHealth` for the provider as observed by MWBM;
- update the recorded provenance evidence — source, date and confidence — for each operation ([`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 8.2);
- record that a declared limit differs from the observed one, feeding the limit-precedence model;
- raise an alert that an upstream change has broken a reverse-engineered path.

It may **not** change a `supportStatus`, promote or demote a provider, or alter a published manifest. Those remain deliberate human decisions, because a support state is a commitment MWBM makes to users and an automated probe is not in a position to make or withdraw one.

---

## 6. Recording results and gating support states

Each conformance run produces a durable record carrying: the provider `stableIdentifier` and `implementationVersion`; the `providerSpecificationVersion` under test; the tier; every case with its outcome; the seed for every test provider used; the timestamp; and, for tier 2, which dedicated test account was used and what it wrote and removed.

Results gate the support states defined in [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 9:

| Support state | Required evidence |
| --- | --- |
| `Certified` | Full tier 1 pass, plus a tier 2 pass against a dedicated test account, both recorded, plus `officialDocumentedAPI` provenance. |
| `Supported` | Full tier 1 pass, recorded. Tier 2 recommended. |
| `Beta` | Full tier 1 pass, recorded. The Beta label reflects limited real-world exposure, not a reduced test bar. |
| `Experimental` | Tier 1 pass for every capability the provider declares. Declaring fewer capabilities is the legitimate way to reach this state; skipping cases is not. |
| `Degraded`, `Temporarily Disabled` | The failing case set is recorded and named in the user-facing limitation, so the warning says what specifically is wrong. |
| `Read-only`, `No New Connections`, `Retired` | The retirement-stage cases in section 3.14 pass, proving that reads still work and that historical records remain readable. |

This is the mechanical form of §253's definition of done: it works, proven by evidence from a real run, with failure paths tested — not asserted.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Do dedicated provider test accounts exist, who provisions them, and where do their credentials live? §150 describes them as future and none exists. Without them, tier 2 cannot run and no provider can reach `Certified`. | — | Section 5 entirely, and the `Certified` support state. Tier 1 is unaffected and remains mandatory. |
| 2 | Is Bunkr in scope for version 1, and has its terms-of-service position been assessed? A dedicated Bunkr test account cannot be provisioned, and probes against Bunkr cannot be designed, while this is unresolved — and §40 forbids CAPTCHA circumvention, Cloudflare circumvention and rate-limit evasion, which constrains what a probe may even attempt. | **OG-5** | Any tier 2 activity for the intended first real provider. |
| 3 | Can the `Disabled Remotely` health-transition case be exercised end to end, or only against a compiled-default policy implementation? The intended backend can carry at best one boolean and a short notice string per feature, and the richer capabilities exist only on an unmerged branch. | **OG-2** | Part of the health-transition case in section 3.14. The case can be written against the policy seam with no server; whether it can ever be run against the real backend is unknown. |
| 4 | How is a tier-3 remote limit override tested when no typed field exists to carry one? The max-size case in section 3.11 exercises precedence tiers 1, 2 and 4; tier 3 has no schema to test against. | **OG-3** | One assertion within section 3.11. The rest of the limit-precedence testing is unaffected. |
| 5 | What is the pass threshold for a conformance run — is it strictly every case, or is there a documented set of accepted, recorded exceptions with expiry dates? Strictness is the safer default and is assumed here, but a real provider with a genuine upstream defect may make it unworkable in practice. | — | The gating table in section 6. The suite itself is unaffected. |
| 6 | Does the conformance suite live in `Tests/` as a SwiftPM-runnable target, or in `IntegrationTests/`? [`ARCHITECTURE.md`](ARCHITECTURE.md) section 7.2 requires everything under `Sources/` to remain buildable and testable with SwiftPM alone so that CI can run the library suite without an Xcode project, which argues for `Tests/` — but tier 2 needs credentials and network and cannot run in the same job. | — | Test layout and CI job structure only. Neither the suite's content nor its requirements depend on the answer. |
