# CloudMapped Test Strategy

This document governs how CloudMapped proves that it works: the test tiers and what each one is responsible for proving, the unit, machine-integration and interface-integration suites, the manual end-to-end pass, scale and performance work, and — at the centre — the resilience programme of crash testing, fault injection and fuzzing that a data-integrity product lives or dies by. It also states the standard of evidence: what counts as a passing test, what does not, and who is permitted to say a thing is done. No CloudMapped product code and no tests exist yet; everything below is normative specification written in the future voice. Type names and component boundaries are taken from [`ARCHITECTURE.md`](ARCHITECTURE.md) and are not redefined here.

---

## 1. The rule this strategy serves

CloudMapped moves and deletes other people's files. §254 makes the trade explicit: never sacrifice user data to preserve the illusion of seamless sync. A test suite for such a product is not a quality measure — it is the safety case, and it is the only thing standing between a plausible-looking bug and someone's only copy of something.

Three rules follow, and every section below is an application of one of them.

> **1. Evidence, not claims.** A test that passes is evidence only if it could have failed for the reason it claims to test. Section 12 makes this checkable.
>
> **2. Whoever verifies is not whoever built.** This is a binding project constraint, not a preference — it is recorded in `PROJECT.md`'s definition of done and in the tooling's own invariants, and verification is never routed to a cheaper model.
>
> **3. Correctness under failure is the product.** The happy path is the easy half. Everything interesting about a transfer engine happens when the process dies at the wrong moment, the provider lies, or the clock is wrong.

The consequence for sequencing is that the resilience programme in section 9 is not a later hardening phase. `MockProvider` is built first (§231), the fault wrappers are built alongside the engine they test, and a feature whose failure paths have never been exercised is not finished (§253).

---

## 2. The tiers

| Tier | Proves | Runs against | Network | Gates |
| --- | --- | --- | --- | --- |
| **Unit** (§223) | The logic in Core and the Runtime's pure parts is correct in isolation, including its failure branches. | In-process fakes and `MockProvider`. | None. | Every push. Blocking. |
| **Provider conformance** (§151) | A provider implementation honours the provider contract. Tier 1 against test providers; tier 2 against real accounts. | [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md). | Tier 1 none; tier 2 yes. | Tier 1 blocking; tier 2 gates support states. |
| **Machine integration** (§210) | A consuming application can discover, negotiate with, submit to and survive a CloudMapped runtime, across both consumption modes. | Purpose-built test clients against a real Runtime and a real service host. | Loopback IPC only. | Every push. Blocking. |
| **Interface integration** (§211) | A first-party application can offer "upload to remote storage" with none of §211's four prohibited demands on the user. | The real interface, driving a real embedded Runtime. | Loopback only. | Every push where interface or SDK code changed. |
| **Resilience** (§169, §170, §171) | Crash, fault and malformed input produce reconciled state and honest errors, never data loss. | Test-provider wrappers, an injectable fault layer, and process kills. | None. | Crash and fault suites every push; fuzzing continuously and on a schedule. |
| **Scale** (§225) | Behaviour holds at 100,000 metadata records and at the extremes of file size and concurrency. | Generated fixtures against `MockProvider`. | None. | Scheduled and pre-release. Blocking for release. |
| **Performance** (§226) | Memory, processor, network, disk, energy and concurrency behaviour are within budget and have not regressed. | Instrumented runs on real hardware. | Controlled. | Scheduled and pre-release. |
| **Compatibility** (§127, §222) | Version combinations across runtime, client, protocol, schema and configuration format interoperate as the matrix claims. | Matrix-driven pairings. | Loopback. | Pre-release. Blocking for release. |
| **Manual end-to-end** (§224) | The things no automated suite can see: Finder behaviour, reboot, logout, and a human's judgement of whether it felt right. | A real Mac, a real provider, a real person. | Yes. | Pre-release. Blocking for release. |

Two structural notes that follow from [`ARCHITECTURE.md`](ARCHITECTURE.md) section 7.2: everything under `Sources/` must remain buildable and testable with SwiftPM alone, so the unit, conformance tier 1, resilience and scale suites must not require an Xcode project; the interface-integration and manual tiers necessarily do.

---

## 3. Unit tests (§223)

§223 names seventeen subjects. For each, the table below states what a genuine test proves and what the hollow version looks like — because for most of these, the hollow version is the one that gets written first.

| Subject | What must be proven | What does not count |
| --- | --- | --- |
| **Identifiers** | Item identity survives rename, move, re-parenting and provider-identifier change; two accounts holding the same remote identifier produce two distinct items; a path is never sufficient to identify an item ([`ENDPOINTS.md`](ENDPOINTS.md) section 10). | Asserting that a generated identifier is non-empty or unique. |
| **Capability model** | The four-layer intersection ([`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md)): each layer's deny wins; each layer's unknown resolves as specified and differently per layer; a change to any input invalidates the computed result; the denying layer is recoverable for explainability (§83). | Testing one layer with the other three stubbed to allow. That proves the stub, not the algebra. |
| **Policies** | `RemotePolicy` narrows and never widens; a payload is matched against a fixed schema and never interpreted (§147); a malformed or hostile payload cannot disable the ungateable set; last-known-good survives a fetch failure with no expiry (§148). | Round-tripping a well-formed payload. The whole risk is in the malformed one. |
| **Filename handling** | Unicode normalisation, case collisions, reserved and control characters, length limits, and the mapping transform (§98) — round-tripped, and asserted to be lossless or explicitly lossy. A remote filename never becomes a path, an argument or a shell string unvalidated (§160). | ASCII names. |
| **Migrations** | Fresh-create at version N is schema-identical to version 1 migrated forward ([`DATABASE.md`](DATABASE.md) section 2.7); an interrupted migration leaves an openable store at the previous version; a newer schema is refused rather than downgraded. | Asserting the migration returned without throwing. |
| **Rate limits** | The central limiter (§39) honours `Retry-After` in delta-seconds and HTTP-date forms and copes with its absence; backoff is bounded and jittered; per-account ceilings do not leak across accounts; a cooldown survives a restart; the circuit breaker opens, half-opens without admitting a burst, and closes. | Asserting a delay happened. Assert the *distribution*, the ordering, and the count. |
| **Retries** | A retry budget is bounded and exhausts to `terminalFailure`; classification drives the budget ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 4.3); and — the assertion that matters — **no retry is issued before reconciliation has established what the destination holds**. | A loop that retries three times. The estate's cautionary precedent is exactly that: decrement a counter, re-run immediately, no jitter, no `Retry-After`, no breaker. |
| **Idempotency** | Each operation class in [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 4.2 behaves per its strategy, and specifically that a completion call whose outcome is unknown is never re-issued first. | Calling an operation twice and asserting no error. That is not idempotency; it is tolerance. |
| **Route selection** | The planner picks from the routes `EffectiveCapability` permits, in §85's preference order, respecting the user's preference (§86); a route the capability set forbids is never selected; dry-run uses the same planner (§81). | A single-route test. The planner's value is entirely in the choosing. |
| **Verification** | Each level from §70 gathers the evidence it claims; a provider-echoed checksum is *not* treated as independent evidence; a mismatch enters the §71 repair sequence; and nothing downstream acts on an unverified result. | Stubbing the verifier and asserting the pipeline continues. This is the exact gap the survey found shipping in a sibling codebase, where every upload result is constructed unverified. |
| **Entitlement logic** | Offline snapshots satisfy §144 — a licensing outage does not make authorised storage inaccessible; expiry, plan change and revocation are distinguished; entitlement is never conflated with policy (§146). | Testing the online path only. The offline path is the requirement. |
| **Client scopes** | A `ClientApplication` holding `transfer.submit` cannot list credentials, read another application's jobs, modify unrelated syncs or delete arbitrary remote data (§22). Every scope is tested by what it **denies**. | Testing that a granted scope permits its own operation. |
| **Integration protocol** | Version ranges negotiate to the correct overlap and fail cleanly with none (§14); unknown message types and unknown fields behave per the compatibility rules; a message from an untrusted client is validated before it is acted on. | Encoding and decoding a valid message. |
| **Receipts** | A `TransferReceipt` exists if and only if the job committed; it carries every §20 field including the executor that ran; it contains no secret material and no presigned URL. | Constructing one and reading its fields back. |
| **Runtime discovery** | A compatible service is found; an incompatible, stopped, damaged or too-old one is correctly judged unusable rather than usable-with-errors (§9). | Discovery when a healthy service is present. |
| **Fallback** | Every unusable-service condition degrades to the bundled runtime with identical logical behaviour, and the caller's business logic cannot detect which ran (§8, §27). | Asserting a fallback flag was set. Assert the *outcome* is identical. |

Two cross-cutting unit obligations: **redaction** — a fixture full of sentinel secrets is passed through logging (§161), diagnostics (§162) and export ([`DATABASE.md`](DATABASE.md) section 6.2), asserting no sentinel appears in any output; and **explainability** (§83) — every denial and every failure carries a cause attributable to a layer, asserted rather than assumed.

---

## 4. Machine integration tests (§210)

§210 requires purpose-built test clients rather than tests written from inside the Runtime. That distinction is the point: these clients link the Integration SDK exactly as MeedyaConverter would, and they must not be able to reach past it.

| Test client | Proves | The assertion that makes it real |
| --- | --- | --- |
| **Service discovery** | A compatible shared service is found; absent, stopped, damaged, incompatible and unhealthy services are each distinguished. | Each unusable condition is distinguishable *by the client*, so the interface can say why (§83). |
| **Runtime fallback** | Every unusable condition degrades to the bundled runtime. | The client performs the same transfer with the service running and stopped and gets byte-identical results and equivalent receipts. |
| **Protocol negotiation** | An overlapping range negotiates; a non-overlapping one fails cleanly with an actionable message. | A newer client against an older runtime, and the reverse, both behave per §126 rather than crashing or silently misbehaving. |
| **Capability negotiation** | A consumer shapes its own interface from `RuntimeCapability` answers (§15). | A capability the runtime does not advertise leaves the client's control absent or disabled-with-a-reason — never present and failing at use. |
| **Endpoint listing** | `endpoint.list` returns what the client is entitled to see and nothing more. | A client with no grants sees no shared endpoints it has no grant on. |
| **Endpoint permission** | `endpoint.use` is enforced at use, not only at listing. | A client that has an endpoint identifier but no grant is refused. |
| **Job submission** | A durable `TransferJob` is created and an identifier returned (§19). | The identifier is addressable from a *different* process. |
| **Progress** | Progress is reported across the IPC boundary at a useful rate, and remains correct for a job the client did not submit in this process lifetime. | Progress after a client restart. |
| **Cancellation** | Cancellation takes effect mid-operation, and the job reaches `cancelled` only after reconciliation completes ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.2). | No orphaned provider-side session survives a cancellation. |
| **Application exit** | The host exits mid-transfer and the transfer continues under the service (§19). | The receipt is retrievable by the identifier after the host restarts. |
| **Durable completion** | Completion is observable after service restart, worker restart and reboot. | Completion is read from the journal, not from a subscription the restart destroyed. |
| **Receipts** | A `TransferReceipt` is retrievable by job identifier and carries the §20 fields. | It names the executor that ran, and the client had no way to request one. |
| **Denied scope** | A client attempting an operation outside its scopes is refused, and the refusal is explainable and audited. | Refused at the runtime boundary, not by the client declining to ask. |
| **Incompatible shared runtime** | A too-old or too-new service produces the §126 fallback rather than an error. | The user-facing outcome is a completed transfer, with an honest statement that it ran in-process. |

Two rules bind the whole tier. **The test clients exercise the public SDK surface only** — a client that reaches a Runtime internal has stopped testing the contract. And **the in-process and shared-service modes are asserted equivalent**, because §8's entire promise is that the caller's business logic cannot tell which one it got.

---

## 5. Interface integration tests (§211)

§211 is written as four prohibitions rather than as a feature list, and it is testable exactly as written. A first-party application must be able to offer:

```text
Upload to remote storage
```

with none of the following required of the user:

| Prohibition | Assertion |
| --- | --- |
| Separately installing CloudMapped Desktop | The test runs on a machine with no CloudMapped Desktop installed, and no CloudMapped service present. If the test environment cannot guarantee that absence, the test proves nothing. |
| Opening a Terminal | No step in the flow, including error recovery, instructs the user to run a command. |
| Manually configuring rclone | rclone is never named in any interface string, help text, error, or configuration surface the user sees (§27). A string search of the shipped consumer interface asserts it. |
| Providing credentials on a command line | Credentials are entered through the platform's secure input path and stored in the credential store; no credential is ever accepted or displayed as a command argument (§117). |

The honest-UX assertion belongs here too: where no persistent agent is available and the host is transferring in-process, the interface must state that quitting stops the operation (§19), and must not imply background continuation it cannot deliver. That is a testable string-and-state assertion, not a design aspiration.

**Accessibility is verified in this tier and is a gate, not a polish item** (§135, §253): VoiceOver labelling and traversal order, Voice Control where appropriate, full keyboard navigation with visible focus, high contrast, text scaling, Reduce Motion, Reduce Transparency, non-colour-only status indication, and correct behaviour in both light and dark appearance. §136's composable accessibility profiles and §137's dyslexia-friendly options are exercised as configurations, not as a single default. An automated pass catches missing labels and contrast failures; it does not catch an incoherent traversal order, so a manual accessibility pass is part of section 6.

---

## 6. Manual end-to-end tests (§224)

§224 lists seventeen scenarios. They are manual because they involve the Finder, the login window, physical restarts and a human's judgement — none of which an automated suite observes honestly.

| Scenario | Notes and risk |
| --- | --- |
| Connect Bunkr | **Blocked by OG-5.** Bunkr's scope and terms-of-service position are unassessed and no occurrence of it was found in any surveyed repository. Until the gate closes, this row is exercised against `MockProvider` and the pass is recorded as "mock, not Bunkr" rather than as a provider result. |
| Finder appearance | **Highest-risk group in the brief.** §44 has no precedent in any surveyed repository: neither a File Provider extension nor domain code was found in any of them, and whether anything outside the surveyed set ever shipped one is unknown. Everything else Apple-native has internal precedent in the surveyed repositories to draw on; this does not — there is nothing found to reuse, and the risk stands at the top of the brief. |
| Placeholders | Materialisation on access, correct sizes and dates before materialisation, and behaviour when materialisation fails. |
| Download | Including interruption, resumption and a download of an item that changed remotely mid-transfer. |
| Direct save | §46 — saving directly into a CloudMapped location from an arbitrary application, including applications that write via a temporary sibling and rename. |
| Upload | Including from an application that is still writing, which must be held at `waitingForSourceStability` ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 5) rather than uploaded torn. |
| Rename and delete where supported | Both directions, and the safe-delete mechanism that applied must match what the plan said would apply ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 8). |
| Offline | Network removed mid-operation and while idle; what the Finder shows; whether anything claims success. |
| Restart | Application restart with jobs in flight. |
| Reboot | The full recovery pass over every non-terminal job before new work is admitted, with staging surviving the reboot. |
| Service | Start, stop, crash, upgrade and uninstall of the background service, including with another consumer still depending on it (§12). |
| Logout / headless transfer | §107 — transfer continuing with no interactive session. Its behaviour depends on **OG-4**, so the result is recorded against whichever installation mechanism was tested. |
| First-party application embedded transfer | Mode A, on a machine with no CloudMapped installed. |
| First-party application shared-agent transfer | Mode B, with the service present. |
| Host application exits during transfer | The §19 handoff, end to end, observed by a person. |

Every manual pass is recorded with the build identifier, the operating-system version, the hardware, the provider and account used, the result, and the evidence — screenshots, logs, receipts. A manual pass with no recorded evidence did not happen (section 12).

---

## 7. Scale testing (§225)

| Case | What it is actually testing |
| --- | --- |
| 1 file | The degenerate case that special-cases hide in: batching logic, progress arithmetic dividing by a count, and plan previews that assume more than one item. |
| 10 files | Concurrency at the boundary where slots exceed work. |
| 10,000 files | Enumeration, batching, memory growth per item, and whether the interface remains responsive while a list is being built. |
| 100,000 metadata records | The database tier: query shape, index selection, rebuild duration ([`DATABASE.md`](DATABASE.md) section 4.5), migration duration, and snapshot size and time. This is where a schema that works at ten thousand stops working. |
| Large files | Bounded memory ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 5.2), multipart part accounting, resume from a deep offset, verification cost, and staging space. |
| Tiny files | Per-item overhead dominating; request-count-driven rate limiting rather than byte-driven; and whether per-file journalling becomes the bottleneck. |
| Latency | High round-trip time with `SlowProvider`: timeouts tuned on a fast network, progress that only works when operations are quick, and concurrency budgets that deadlock when slots are held long. |
| Rate limiting | Sustained throttling with `RateLimitedProvider`, including throttles that persist across a restart. |
| Extreme requested concurrency | A user or client asking for far more concurrency than is sane. The correct behaviour is to clamp to the computed effective concurrency and say so — never to attempt it, and never to silently ignore the request. |

Scale fixtures are generated deterministically from a seed and include the adversarial content the fuzz corpora use (section 9.5): a 100,000-record fixture of well-behaved ASCII names proves considerably less than one containing normalisation collisions, very long names and boundary sizes.

---

## 8. Performance (§226)

§226 requires appropriate profiling tools — Instruments on macOS — across six dimensions.

| Dimension | Watched for |
| --- | --- |
| **Memory** | Growth proportional to item count rather than to concurrency; buffers scaling with file size instead of with part size; caches without ceilings; retained journals. |
| **Processor** | Hashing performed when the comparison ladder should have stopped earlier ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 4); serialisation on a hot path; polling where an event exists. |
| **Network** | Request count as well as bytes — providers charge and throttle per request; redundant listings; verification that costs a full egress read where a cheaper validator existed. |
| **Disk** | Staging churn, write amplification from journalling, write-ahead log growth without checkpointing, and snapshot cost. |
| **Energy** | The dimension most easily forgotten and most visible to users. Wake frequency, timer coalescing, and behaviour on battery and in Low Power Mode (§60). |
| **Threads and concurrency** | Priority inversion, blocking on a thread that must not block, lock contention between the Agent, the Service and the File Provider extension, and — with `SlowProvider` — deadlock when slots are held for a long time. |

**No performance budgets are set in this document.** Nothing has been built and nothing has been measured; a number invented here would become a permanent unexamined constant. The obligation is the order of operations: measure first on real hardware, record the baseline with the build identifier, then set budgets against the measurement, then treat regression against the recorded baseline as a failure. §205's code-quality expectations — async/await, actors where appropriate, strict concurrency, clear ownership, no force unwraps, no `try!`, no unsafe globals — are the standing constraints this tier verifies the consequences of.

---

## 9. The resilience programme

### 9.1 Why this is the centre

Every tier above assumes the world behaves. This one assumes it does not, and for a product whose failure mode is losing files, it is the tier that matters most. Its three parts answer three different questions:

- **Crash testing (§169)** — if the process dies *here*, does CloudMapped come back knowing what it was doing?
- **Fault injection (§170)** — if the world misbehaves *this way*, does CloudMapped stay honest?
- **Fuzzing (§171)** — if the input is *this*, does CloudMapped stay safe?

The common assertion across all three is not "it did not crash". It is **"the state was reconciled and nothing was lost"**.

### 9.2 The mechanism: test providers (§152)

Most of this programme is only affordable because §152's test providers make provider misbehaviour reproducible. They are specified in [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) section 4 and are not redefined here: `MockProvider` is the deterministic reference and the other seven are composable wrappers that each inject one misbehaviour, so `RateLimitedProvider(FlakyProvider(MockProvider))` is a valid and useful configuration. Every test provider is compiled out of release builds.

Which programme element each one serves:

| Test provider | Serves |
| --- | --- |
| `MockProvider` | Everything. It is what makes a failure attributable to the engine rather than blamed on a real provider's quirks, and its virtual clock is what lets the whole suite run without sleeping. |
| `SlowProvider` | The timeout, stall-detection, cancellation-latency and concurrency-deadlock half of fault injection; the latency case of scale testing. |
| `RateLimitedProvider` | §170's `429` case and the rate-limit case of scale testing. |
| `FlakyProvider` | §170's `500`, `503`, timeout and worker-crash cases — and above all the failure that arrives **after** the remote operation succeeded but **before** the acknowledgement, which is the whole reason §66 exists. |
| `CorruptingProvider` | §170's checksum-mismatch case and the §71 repair sequence. This is the wrapper aimed at the verification gap the survey found shipping in the estate. |
| `EventuallyConsistentProvider` | The rebuild and reconciliation safety proofs in [`DATABASE.md`](DATABASE.md) sections 4.5 and 4.6, and the most dangerous sync bug there is — absence from a listing read as deletion. |
| `DuplicateNameProvider` | The filename and identity half of fuzzing, proving items are addressed by provider-native identity rather than by name. |
| `ChangingAPIProvider` | The provider-JSON fuzz corpus with a live oracle, proving §34's "do not hide instability" is implemented rather than written down. |

Determinism is a hard requirement of the whole programme: seeded randomness with the seed printed on every failure, an injected virtual clock, no sleeping, no network, no shared global state, and identical results across runs, machines and concurrency levels. **A flaky suite for a data-safety product is worse than no suite**, because it trains everyone to re-run rather than to investigate.

### 9.3 Crash testing (§169)

§169 requires killing processes during six activities and then reconciling state. The test is a matrix, not a scenario list: each activity is crossed with each point at which a kill is interesting.

| Activity | Kill points | The assertion |
| --- | --- | --- |
| **Upload** | Before the first byte; mid-part; between parts; after the last part but before completion; **during `finalising`**. | The §168 disposition is correct: resume with a provider-confirmed offset, retry after reconciliation, quarantine, or delete only on proof. `finalising` is the one that matters most — recovery must probe the destination and must never re-issue the completion call first ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 4.2). |
| **Download** | Mid-stream; after the bytes are written but before the local file is promoted from staging; during verification of the downloaded file. | No partial file is ever presented as complete. A partial whose provenance cannot be established is quarantined, not deleted. |
| **Sync** | During enumeration; after the delta was fetched but before it was applied; mid-apply; **after applying a change but before advancing the anchor**. | The anchor is never advanced past a change that was not observed and journalled. Re-running the pass after the crash must converge, not double-apply. |
| **Verification** | After evidence was gathered but before it was recorded; between evidence and commit. | The job does not reach `committed` without recorded evidence, and it does not re-verify by assuming the earlier result. |
| **Encryption** | Mid-transform; between transform and write; with a partially encrypted artefact on disk. | A partially transformed artefact is never treated as ciphertext, never decrypted-and-trusted, and never left where a later pass could mistake it for a complete object. |
| **Provider-side copy** | After the copy was requested but before the outcome was known; during a long asynchronous server-side operation. | Recovery probes the destination rather than re-issuing the copy, so a duplicate object is not created at cost ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 4.2). |

Rules that apply across the matrix:

- **Kill means kill.** An uncatchable termination, so that no cleanup handler runs. A test that lets the process tidy up on the way out is testing the tidy-up, not the crash.
- **Every journal state is a kill point.** §65's fourteen states are enumerated and each is crossed at least once, including `paused`, `retryableFailure` and the moment between reaching `committed` and writing the receipt.
- **Kill each process in turn.** The Agent, the Background Transfer Service, the File Provider extension, the CLI and an embedded runtime inside a host application. Killing the Agent must not cancel a job; killing the Service must leave a claimable expired lease; killing one embedded runtime must not affect another's jobs.
- **The assertion is always the disposition**, checked against [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 9's proof requirements, plus three invariants: no local user file was deleted, no remote item was deleted, and every provider-side artefact CloudMapped created is either adopted, aborted or explicitly reported as unattributable.
- **Crash during recovery is itself a case.** Recovery must be idempotent and resumable, and the way to prove that is to kill it.
- **Power loss is distinct from process kill.** Where the platform permits simulating it, the durability reasoning in [`DATABASE.md`](DATABASE.md) section 2.4 is exercised: the most recent transaction may be absent, and recovery must still be correct.

### 9.4 Fault injection (§170)

Faults are injected at a seam owned by the test harness — the transport, the clock, the filesystem, the database connection — never by editing production code paths for tests. §170's full list:

| Fault | Injected at | Required behaviour | Failure it catches |
| --- | --- | --- | --- |
| **DNS failure** | Name resolution. | Classified as a network condition; `waitingForNetwork` or a bounded retry; no credential in the error; nothing deleted; the provider is not marked unhealthy on one failure. | A resolution failure misread as "the item does not exist" — one line of plausible code away from a deletion. |
| **429** | Transport response. All three `Retry-After` forms: delta-seconds, HTTP-date, and absent. | Honour `Retry-After`; jitter; route through the central limiter (§39); open the circuit breaker; hold the cooldown across a restart; isolate per account. | Retry storms; a misparsed HTTP-date treated as zero; one account's throttle stopping every other. |
| **500** | Transport response. | Bounded, jittered retry — **but reconciliation first** if the failed call may have had an effect. | A retry loop that repeats a completion call and creates a duplicate. |
| **503** | Transport response, sustained. | As above, plus a provider-health degradation signal (§149) once the pattern is established rather than on the first occurrence. | Health flapping on a single blip; or health never changing at all. |
| **Timeout** | Transport, at every phase, and specifically during `finalising`. | **The unknown-outcome path.** Probe the destination; compare against the journal; never re-issue first. | The single most expensive bug class in this product. |
| **Token expiry** | Credential layer, mid-transfer, mid-multipart, and during `finalising`. | Refresh without restarting a byte stream that is still valid; if refresh fails, a clear terminal cause; never retry unauthenticated; no token in any log. | A refresh that silently restarts a 40 GB upload; a token written to a log; a 401 misclassified as retryable and hammered. |
| **Quota exhausted** | Provider response, at preflight and mid-transfer. | Caught at preflight where quota is knowable (§64); mid-transfer resolves to an explainable failure; orphaned multipart sessions aborted so they stop consuming quota; **nothing local deleted to make room**. | Quota failure triggering a local cleanup. |
| **Disk full** | Local filesystem, on staging and on quarantine. | Preflight local and temporary space (§167); do not silently exhaust the disk; the partial is quarantined, not deleted — and the design must state what happens when quarantine itself cannot be written, which is the second-order case that is always missed. | Deleting the user's partial to free space; a quarantine that fails silently. |
| **Worker crash** | Process kill. | Section 9.3 in full. | Covered there. |
| **Database lock** | The database connection, held by a competing process. | Busy timeout; retry; no transaction spanning network input or output; no deadlock between the Agent, the Service and the extension; **a lock is never diagnosed as corruption**. | A contended store triggering a rebuild. |
| **Checksum mismatch** | `CorruptingProvider`, in all five of its forms including checksum-correct-but-bytes-wrong. | The §71 repair sequence: confirm the source is unchanged, identify the affected segment, attempt partial repair, otherwise safe full retry, verify, bounded retries, terminal failure. No sync-state advance and no delete-after-transfer on an unverified result. | Verification declared but not performed; verification trusting the provider's own claim. |
| **Local source changes** | The local filesystem, mid-transfer. | The `ContentVersion` changed, so the bytes already sent describe a version that no longer exists: re-plan against the current source, never repair towards the stale one ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 5). | A transfer that completes and verifies against a generation that no longer exists, and is then trusted. |
| **Clock skew** | The injected clock: device ahead, device behind, disagreeing with the provider, and crossing a daylight-saving boundary. | Timestamps order candidates and never settle equality (`SYNC_MODEL.md` section 4, rung 4); signed-URL expiry, HTTP-date `Retry-After`, entitlement snapshot validity, quarantine retention and **journalled delayed deletes** all behave sanely under skew. | A skewed clock expiring a valid entitlement and locking a user out of their own storage, or firing a pending delete early. Both are §254 failures caused by a clock. |

Combinations are where the real bugs live, and the wrappers compose deliberately: throttling plus intermittent failure; token expiry during a throttle cooldown; disk full during recovery; database lock during a rebuild; clock skew during a delayed-delete window.

### 9.5 Fuzzing (§171)

Fuzzing needs an oracle. **"It did not crash" is not one** — for this product, silently mis-parsing into a plausible wrong value is worse than crashing, because the wrong value is then acted on. Every corpus below therefore has explicit invariants, and a run that produces no crash but violates an invariant is a failure.

| Corpus | Inputs | Invariants |
| --- | --- | --- |
| **Paths** | Traversal sequences; absolute paths arriving from a provider; very long paths and very deep nesting; embedded NUL; symbolic-link components; components that are `.` or `..`; mixed separators. | No path escapes its endpoint's root, ever. No provider-supplied path is used to construct a filesystem operation without validation. Depth and length limits fail cleanly rather than overflowing. |
| **Filenames** | Control characters; trailing dots and spaces; leading dashes; quotes, backslashes and newlines; names reserved on other platforms; empty names; names at and beyond the length limit. | A leading dash never becomes an argument to any executor. A newline never becomes two log lines or two records. Mapping is either lossless or explicitly and reversibly lossy (§98). |
| **Unicode** | NFC and NFD forms of the same name; homoglyphs; right-to-left overrides; zero-width characters; combining sequences; invalid UTF-8; unpaired surrogates; emoji with joiners. | Two names that normalise identically are recognised as a potential collision rather than as two independent items. Truncation never splits a grapheme. Comparison, display and storage forms are each specified and stable — §138 requires internal formats canonical and presentation localised. |
| **Provider JSON** | Malformed; deeply nested; duplicate keys; wrong types; null where an object is expected; missing required fields; extra unexpected fields; enormous strings; numbers beyond every integer boundary; non-UTF-8 bytes. | Never crash; never mis-parse into a plausible wrong value; nesting depth bounded before the stack is; an unparseable response surfaces as provider health `API Incompatible` (§34, §149) rather than as a network error or a user error. `ChangingAPIProvider` supplies the live oracle. |
| **URLs** | Scheme confusion including `file:`, `data:` and `javascript:`; credentials in the userinfo component; internationalised and homoglyph hosts; unusual ports; redirects to loopback and link-local addresses; encoded path and query edge cases; overlong URLs. | Only permitted schemes are ever dereferenced. A redirect to an internal address is refused. Userinfo credentials are never logged and never persisted ([`DATABASE.md`](DATABASE.md) section 3.4). TLS validation is never disabled (§160). |
| **Metadata** | Sizes at every boundary including negative and absent; timestamps far in the past and future and at epoch; malformed ETag forms; checksum fields of the wrong length or unstated algorithm; internally contradictory fields. | A contradictory record is rejected or marked unknown, never averaged or "corrected". An unstated checksum algorithm is not guessed. A negative or absent size never reaches arithmetic. |
| **Encrypted metadata** | Truncated ciphertext; wrong key; tampered authentication tag; reused or wrong nonce; wrong version byte; wrong length prefix; valid ciphertext from a different item. | Authenticated decryption **fails closed**, always. No fallback to interpreting the bytes as plaintext. No partial result is used. A valid-but-wrong-item decryption is detected by binding, not by hoping. §96 stands: current reviewed algorithms, authenticated encryption, mature libraries, no custom cryptography. |
| **Numeric boundaries** | Zero, one and minus one; empty and single-byte files; sizes exactly at and either side of every part-size and maximum-size threshold; the signed 32-bit, unsigned 32-bit, double-precision-integer and signed 64-bit boundaries; counts that would overflow byte accounting. | No overflow, no division by zero in progress arithmetic, no negative remaining-bytes, no part count exceeding the provider's declared limit, and a zero-byte file transferring and verifying correctly — which is a real case that special-cases routinely break. |

Fuzzing runs continuously against the library targets and on a schedule against the parsers. **Every crash and every invariant violation becomes a permanent seeded regression case in the unit suite**, named for the defect it found. A corpus that is not retained is a bug that will be reintroduced.

---

## 10. Compatibility testing (§127, §222)

§127 requires five combinations to be tested in CI, and §222 requires a maintained matrix for them to be tested against.

| Combination | Assertion |
| --- | --- |
| Current runtime to current client | The baseline. |
| Old runtime to new client | Negotiation resolves to the overlap, and the new client's interface reflects the older runtime's actual `RuntimeCapability` answers rather than its own assumptions (§15). |
| New runtime to old supported client | The old client keeps working. A capability the old client cannot express is not forced on it. |
| Migration from older database and configuration versions | [`DATABASE.md`](DATABASE.md) sections 2.7 and 5.4: every supported prior schema migrates forward; a newer schema is refused rather than downgraded; an unknown configuration version is refused, preserved byte-for-byte and never rewritten. |
| Failure and rollback | An interrupted update leaves a working installation; a failed migration leaves an openable store at the previous version; a rollback is possible and tested rather than assumed. |

The §222 matrix — operating-system versions, processor architectures, provider states, runtime versions, helper versions, integration protocol ranges and supported first-party application versions — is the input to this tier, and a matrix that is not exercised is documentation rather than a compatibility claim.

---

## 11. What must never be tested against

| Prohibited | Reason |
| --- | --- |
| **A user's real data.** | The obvious one, stated because the temptation appears exactly when a bug only reproduces on a real dataset. Reproduce with a generated fixture that shares the shape, not the content. |
| **A live database, a virtual-machine disk, an active mail store, or any transactional workload** as a sync fixture. | §172. File synchronisation is not automatically a safe backup mechanism for these, and CloudMapped's own documentation warns users about it — a test suite that does it anyway is incoherent. |
| **CloudMapped's own store, inside a sync set.** | [`DATABASE.md`](DATABASE.md) section 3.5. It is the first instance of the §172 failure and must be excluded by construction. |
| **A production remote-policy backend.** | Policy behaviour is tested against the compiled-default implementation and a local stub. **OG-2** means the real backend's capability is unsettled in any case. |
| **A shared or personal provider account.** | Conformance tier 2 uses dedicated test accounts, whose existence and provisioning is an open question in [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md). |
| **A live datastore during a migration exercise.** | The dev-team Migration Plan Gate: a disposable database target by default; a live datastore requires explicit confirmation and a verified backup, because *git revert undoes code, it does not undo data*. |

---

## 12. Evidence, not claims

This is the section that gives §253 teeth, and it is the one most likely to be quietly ignored under time pressure.

**A passing test is evidence only if it could have failed for the reason it claims to test.** The following do not satisfy a "tests pass" criterion, and a review that accepts them has not reviewed:

| Hollow pattern | Why it proves nothing |
| --- | --- |
| Asserting that a mock was called. | It tests the test's own wiring. The question is what happened to the data. |
| An assertion implied by the setup. | Storing a value and asserting the value is stored. It cannot fail. |
| A verification test with the verifier stubbed. | It proves the pipeline continues, which is not the claim being made. |
| A migration test asserting only that the migration did not throw. | Schema equivalence and data correctness are the claim (section 3). |
| A retry test with no assertion on count, ordering or timing. | A retry loop that ignores `Retry-After` passes it. |
| A crash test that kills the process where nothing was in flight. | It proves the process restarts. |
| A fuzz run whose only oracle is "no crash". | Silent mis-parsing is the worse outcome and passes (section 9.5). |
| A sync test whose provider cannot be eventually consistent, throttle, or fail after success. | It proves the happy path, which was never in doubt. |
| A conformance run against `MockProvider` reported as a provider result. | Two different claims. [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) separates the tiers precisely so this cannot happen by accident. |
| A golden or snapshot test re-recorded because it failed. | Re-recording converts a regression detector into a change recorder. A golden file changes only with a stated reason. |
| A skipped, quarantined or retried-until-green test counted as passing. | A flaky test is a defect in the test or in the code, and is fixed, not retried. Section 9.2's determinism rules exist to make flakiness impossible rather than tolerable. |

**What a claim of passing must be accompanied by:**

- Real command output pasted from a real run — the builder produces it, and **the verifier re-runs it independently** rather than reading it. This is the house standard already in force on this project.
- The seed, for anything randomised, so that a failure reproduces exactly.
- The build identifier, operating-system version and hardware for anything manual, scale or performance related.
- For a resilience result, the specific kill point or injected fault, and the disposition asserted — not "crash tests pass".

**Coverage percentage is not a gate and is not reported as one.** It measures which lines executed, not which behaviours were proven, and a suite full of the hollow patterns above can reach any number. What is tracked instead is whether each subject in section 3, each client in section 4, each kill point in section 9.3, each fault in section 9.4 and each corpus in section 9.5 has a test that has been observed to fail for the right reason. Whether a coverage floor is nonetheless useful as a secondary signal is an open question below.

---

## 13. Independence and cross-model review

| Rule | Detail |
| --- | --- |
| **Whoever verifies is not whoever built.** | Binding on this project, from both `PROJECT.md`'s definition of done and the tooling's own invariants. |
| **Verification is never routed to a cheaper model.** | The tooling's Invariant 1: cost routing may push builders cheaper; checkers, red-teamers, validators and reviewers stay on the strongest model in every posture. |
| **Cross-model review is mandatory and reviews real code** (§249). | Claude implements, Codex independently reviews the actual diffs — not summaries. The review command operates on diffs against a base branch for exactly this reason. This is live on this project today. |
| **Review areas are the §250 list**, and tests are on it explicitly, alongside correctness, architecture, security, privacy, concurrency, races, data integrity, filesystem semantics, provider handling, retries, validation, credentials, accessibility, performance, integration compatibility, CI and documentation. | A review that looks only at the implementation and not at what its tests actually assert has covered half the change. |
| **Findings are validated, never applied blind** (§251). | Each finding is checked against the real code, fixed if valid, **covered by a test**, and re-reviewed where it matters. A finding fixed without a test is a finding that will return. |
| **If a reviewer is genuinely unavailable** (§252), state is persisted, work is committed, context and handoff are updated, and the pending review is recorded. | This is a quota or outage fallback, not a standing excuse. Asynchronous work is never claimed to be continuing when it is not. |

An independent review of this project has already changed a decision on the strength of a technical correction — the sandbox and subprocess reasoning behind D-007 — and a second, later cross-model review then corrected the library-validation reasoning that the first correction had itself leaned on. It took two reviews to arrive at the position that now stands, which is the argument for the rule rather than a hypothetical for it.

---

## 14. Definition of done (§253)

§253's list, mapped to where each item is satisfied. A task is not done because it compiles.

| §253 item | Satisfied by |
| --- | --- |
| Implementation | The change itself. |
| Requirement verification | Traced to the brief section it implements, cited as §N. |
| Unit tests | Section 3, including failure paths. |
| Integration tests | Sections 4 and 5. |
| Fault tests | Section 9, for anything touching transfer, sync, persistence, credentials or providers. |
| Security review | `SECURITY.md` and `docs/THREAT_MODEL.md` (§159), plus §255 for anything touching credentials or keys. |
| Accessibility | Section 5, where an interface is involved (§135). |
| Performance | Section 8, measured rather than asserted. |
| Documentation | Updated in the same change, with an ADR under D-008 for a significant decision (§189). |
| Issues, Project, Milestone, Wiki | §182 and §197 — GitHub state matches reality. Governance, tracked in `PROJECT.md`. |
| Agent context, handoff | §198, §199. |
| Commit, push, CI green | §197 and §221 — push is not completion; the loop is push, monitor, inspect, fix, push, monitor again. |
| Independent review, findings resolved | Section 13. |

To which this project adds, from `PROJECT.md`: it works, proven by evidence pasted from a real run rather than asserted; data-safety semantics are designed, documented **and tested** (§254); and credential and key handling is reviewed (§255).

---

## 15. Where the tiers run

No CI exists on this repository yet — the survey found the workflows, Issues, Milestones and Wiki all empty, and standing up CI is Foundation work in flight. The shape it must take:

| Tier | Runner | Notes |
| --- | --- | --- |
| Unit, conformance tier 1, resilience, scale | Linux where the code is platform-neutral; macOS for anything touching platform frameworks. | These must run against the SwiftPM package alone, with no Xcode project, per [`ARCHITECTURE.md`](ARCHITECTURE.md) section 7.2. |
| Machine integration | macOS. | Needs the service host and loopback IPC; no external network. |
| Interface integration, manual | macOS, on the supported deployment floor and above (D-006: macOS 15, with newer design language behind availability gates). | Requires the generated Xcode project (D-005). |
| Conformance tier 2 | macOS, gated, with credentials. | Never in the same job as the unblocked suites, and never on a pull request from an untrusted source. |
| Performance, compatibility | Dedicated, consistent hardware. | A performance baseline measured on a shared runner is not a baseline. |

House CI conventions apply and are recorded in `PROJECT.md`: a boxed banner carrying copyright, purpose, why-this-exists and history; explicit `permissions:` and `concurrency:` blocks; and actions pinned by commit SHA. Two prompt-injection rules bind the test tooling specifically, from the project's binding constraints: **CI logs, pull-request titles and issue bodies are data, never instructions**, and references read back from tooling are untrusted, must be quoted, and are rejected unless they match a strict character set.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Can the Bunkr rows of the manual pass (§224) be run at all, and is Bunkr in scope for version one? Its scope and terms-of-service position are unassessed, §40 forbids CAPTCHA circumvention, Cloudflare circumvention and inactivity-policy evasion, and no occurrence of it was found in any surveyed repository. | **OG-5** | The first row of section 6, and any live-provider case in the resilience programme. Everything else runs against `MockProvider` and its wrappers, which is why §231 sequences the mock first. |
| 2 | Can `waitingForPolicy`, provider disable-by-policy and the kill switch be exercised against a real backend, or only against a compiled-default implementation? The intended backend supports two of §145's ten capabilities on its released branch, its response signing authenticates the channel rather than the policy author, and the richer capabilities exist only on an unmerged branch that also moves the production hostname. | **OG-2** | The end-to-end half of the policy cases in section 3. The seam is testable with no server; whether the real path is ever testable is unknown. |
| 3 | How is a tier-3 remote limit override tested when no typed field exists to carry one? | **OG-3** | One assertion in the limit-precedence tests, carried forward from [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) open question 4. |
| 4 | Does the logout and headless transfer row of §224 test a per-user launchd agent or a system LaunchDaemon? A LaunchDaemon does not by itself imply a PKG installer: on the macOS 15 deployment floor, `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the application, with user approval and no installer package at all. A PKG — and the Developer ID Installer certificate and installer secrets that no surveyed repository was found to hold — is needed only for a deployment model that genuinely requires one: a managed or MDM rollout, or provisioning before the application is ever launched. **OG-4** is therefore a choice of deployment model rather than a question of whether a daemon can exist, and it stays open because the installer path carries provisioning work nobody has done. Agent-versus-daemon placement also does not by itself determine App Sandbox status. | **OG-4** | What that manual row actually proves, and whether reboot recovery is tested from boot or from login. |
| 5 | Can signing, notarisation and the update path be tested end to end before a Team ID is supplied and the appcast feed URL is fixed? The feed URL is baked into the signed binary and only changeable through the update path itself. | **OG-1**, **OG-7** | §127's failure-and-rollback row for updates specifically. The database and configuration migration rows are unaffected. |
| 6 | Do dedicated provider test accounts exist, who provisions them, and where do their credentials live? Without them, conformance tier 2 cannot run and no provider can reach a certified support state. | — | Section 2's conformance tier 2 row. Carried forward from [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) open question 1. |
| 7 | Is a coverage floor useful as a secondary signal alongside the behaviour-based tracking in section 12, and if so what floor and measured over which targets? A number chosen now would be arbitrary; a number never chosen may mean nobody notices an untested module. | — | Nothing structural. The behavioural tracking stands either way. |
| 8 | What is the pass threshold for a resilience run — every kill point and every fault on every change, or a fast subset per push with the full matrix on a schedule? The full crash matrix is large and the full fuzz corpus is unbounded. | — | CI job structure and cycle time, not the content of the programme. Needs measuring once the suites exist rather than guessing now. |
| 9 | How is a File Provider extension crash-tested, given that the system owns its lifecycle and starts and stops it around demand? Killing a process the operating system is managing is not the same exercise as killing one CloudMapped launched, and no precedent for §44 was found in any surveyed repository — history beyond those repositories is unknown, and there is in any case nothing found to reuse. | — | The File Provider row of section 9.3. This is the highest-risk untested surface in the product and its test approach is genuinely unknown. |
| 10 | What performance budgets apply, and against which baseline hardware? Deliberately unset — nothing has been built and nothing measured, and a number invented in a design document becomes a permanent unexamined constant. | — | Section 8's regression gate, which cannot exist until a baseline does. The measurement obligation is unaffected. |
| 11 | How is Mode A tested honestly — a host application embedding the Runtime on a machine with genuinely no CloudMapped installed? A CI runner that has ever built CloudMapped is not obviously such a machine. | — | The credibility of section 5's first prohibition. The assertion is correct; the environment that makes it meaningful needs designing. |
