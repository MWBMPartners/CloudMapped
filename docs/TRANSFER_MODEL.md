# CloudMapped Transfer Model

This document governs the durable transfer engine: what must be proven before any bytes move, the journal that makes a `TransferJob` survive crashes and reboots, the idempotency and reconciliation rules that stop an uncertain operation being blindly repeated, the capability-driven upload methods and the download path, the deliberate separation of multipart from resume from true changed-block delta, the verification levels and the evidence that satisfies them, the automatic repair sequence, the concurrency and priority model, and what happens to a partial file found after a restart. It refines section 4 of [`ARCHITECTURE.md`](ARCHITECTURE.md) and uses that document's type vocabulary without redefining it. No CloudMapped code exists yet; every statement below is normative specification in the future voice and none of it describes something that has been built.

---

## 1. Scope and the one rule everything else serves

The transfer engine exists to make one promise credible:

> **A `TransferJob` reports success only when CloudMapped holds evidence that the bytes arrived intact, and no downstream effect — no local delete, no sync-state advance, no receipt — happens before that evidence exists (§254).**

Everything in this document is machinery for keeping that promise across process death, machine restart, network loss, ambiguous provider responses and providers whose capabilities differ wildly.

**The gap this closes is a measured one, not a hypothetical.** The verified survey of MeedyaConverter — the most mature Apple codebase in the estate and the reference integration under §209 — found roughly 7,356 lines of working cloud transfer code, including a hand-written SigV4 signer and real S3 multipart, and found that **every `UploadResult` is constructed `verified: false`, at all five construction sites in `CloudUploadExecutor.swift`, and that the Cloud module contains no checksum code at all**. That codebase is honest about it: its documented contract is never to report success without a genuine 2xx. But a 2xx is a statement that a request was accepted, not evidence that the stored object matches the source. Section 7 of this document is the answer to exactly that gap, and it is also why "delete local after verified transfer" cannot be exposed anywhere until verification is real.

The same survey found that §19's durable handoff has no foundation in any surveyed repository either: uploads there are an in-process Swift `Task`, with no job store, no job identifier handed back and no agent. Sections 3 and 4 are therefore new construction, not a port.

---

## 2. Preflight (§64)

Preflight runs in the `validating` journal state, before a single byte moves, and produces a `PreflightReport` — a value, inspectable, serialisable, and the same object a dry-run (§81) renders. Preflight is not advisory: a job cannot leave `validating` for `transferring` without a report whose blocking checks all pass.

| # | Check | What it must establish | Failure disposition |
| --- | --- | --- | --- |
| 1 | **Source stability** | The source has reached `UPLOADABLE` under the §47 model — see [`SYNC_MODEL.md`](SYNC_MODEL.md) section 5. A fixed delay is explicitly not acceptable. | `waitingForSourceStability`; terminal only if the source is provably gone. |
| 2 | **Authentication** | The `AccountConnection` is live and its `CredentialReference` resolves. Token expiry is anticipated, not discovered mid-transfer. | `retryableFailure` if refreshable; `waitingForPolicy` if it needs the user. |
| 3 | **Entitlement** | `UserEntitlement` permits this operation, resolved offline-tolerantly from last-known state (§144). | `waitingForPolicy`, with a licence-shaped message, never a policy-shaped one (§146). |
| 4 | **Policy** | `RemotePolicy` does not currently deny the capability. Unknown resolves to last-known-good then compiled defaults, never to a hard stop a network outage can trigger (§148). | `waitingForPolicy`, carrying the policy's notice string. |
| 5 | **Provider status** | The `ProviderManifest` health and support state permit the operation, and the provider is reachable. | `waitingForNetwork` or `waitingForPolicy` per cause. |
| 6 | **File size** | The item is within the resolved `ProviderPolicy` maximum, and an upload method exists that can carry it (section 5). | Terminal, with the limit and its source named. |
| 7 | **Filename** | The name survives the destination's filesystem semantics (§74) — Unicode form, case rules, reserved names, invalid characters, path length, trailing whitespace. Any mapping applied is recorded so it is reversible. | Terminal, or mapped with the mapping shown in the plan. |
| 8 | **Quota** | Destination space accounting permits the write, where the provider exposes it. Where it does not, the report says *unknown*, not *fine*. | `waitingForPolicy`; never a silent attempt-and-fail where quota was knowable. |
| 9 | **Destination** | The destination container exists, is writable under the `EndpointGrant`, and the duplicate policy has an answer for what is already there. | Terminal, or resolved by the duplicate policy. |
| 10 | **Duplicate policy** | What happens if the name is taken: skip, overwrite, keep both, or fail. Resolved before the run, never improvised at the moment of collision. | Terminal if unresolvable. |
| 11 | **Encryption key** | Where a transform (§93, §98) requires a key, the key resolves *now*. A key that resolves at commit time but not at transfer time produces an unrecoverable object. | Terminal. |
| 12 | **Local temporary space** | Staging, chunk buffers, download temp files and any read-back verification fit in the available space, with headroom (§167). Disk is never silently exhausted. | `retryableFailure` or terminal per severity. |

Three rules bind the report itself:

- **An unknown is recorded as unknown.** A check that cannot be performed against a given provider must say so and say why. A preflight that quietly converts *cannot determine* into *passed* is worse than no preflight, because it launders an unknown into a guarantee.
- **Preflight is re-run, not remembered, after any wait.** A job that sat in `waitingForNetwork` for six hours re-enters `validating`. Quota, tokens, policy, source stability and free space all decay.
- **Preflight is the same code as dry-run.** §81 requires the real planner; the same requirement applies here. There is no simulation-only preflight path to drift out of sync with the real one.

---

## 3. The durable transfer journal (§65)

### 3.1 What the journal is

The journal is the Runtime-owned durable record of every `TransferJob` and every `TransferOperation` within it. Core defines the state machine; the Runtime owns the store (`ARCHITECTURE.md` section 2.2). It is the single source of truth for what CloudMapped believes has happened, and it is what makes §19's handoff possible: a host application submits a job, receives an identifier, and may exit.

### 3.2 The states

All fourteen states from §65, in full. No other state names are permitted anywhere in code, logs, UI or documentation.

| State | Meaning | Ordinary successors | Is a provider effect possibly outstanding? |
| --- | --- | --- | --- |
| `queued` | Accepted, persisted, addressable by identifier. Nothing attempted. | `validating`, `paused`, `cancelled` | No |
| `validating` | Preflight (§64) running. | `transferring`, `waitingForPolicy`, `waitingForNetwork`, `waitingForSourceStability`, `retryableFailure`, `terminalFailure`, `cancelled` | No |
| `waitingForPolicy` | Blocked on an `EffectiveCapability` input: entitlement, `RemotePolicy`, provider health, a schedule window (§58), or a user decision. | `validating`, `paused`, `terminalFailure`, `cancelled` | No |
| `waitingForNetwork` | Blocked on reachability or on network policy — metered, constrained, expensive, Low Data Mode, hotspot, VPN state (§59). | `validating`, `cancelled` | No |
| `waitingForSourceStability` | The source has not reached `UPLOADABLE` (§47). | `validating`, `terminalFailure`, `cancelled` | No |
| `transferring` | Bytes moving. Parts, ranges and offsets are journalled as they are accepted. | `finalising`, `paused`, `retryableFailure`, `cancelled` | **Yes** |
| `finalising` | The provider-side completion step: complete a multipart upload, commit a resumable session, issue a server compose, rename from a staging name. | `verifying`, `retryableFailure` | **Yes — and this is the dangerous one.** |
| `verifying` | Gathering evidence to the requested `VerificationLevel` (section 7). | `committing`, `retryableFailure` | No new effect; a read-back may cost egress. |
| `committing` | Making the result durable and visible: writing the `TransferReceipt`, advancing sync state, releasing staging space, releasing the job lease. | `committed`, `retryableFailure` | Locally, yes. |
| `committed` | Terminal success. A receipt exists (§20). | — | No |
| `paused` | Suspended by the user, a schedule, a resource condition or destructive-change protection (§79). Network resources released; resumable state retained. | `validating`, `transferring`, `cancelled` | No |
| `retryableFailure` | Failed with a classification permitting another attempt within a bounded budget. Carries the attempt count and the classification. | `validating`, `terminalFailure`, `cancelled` | Possibly — resolved by reconciliation (section 4). |
| `terminalFailure` | No further automatic attempt. Carries an explainable cause (§83). | — | Reconciliation must have completed first. |
| `cancelled` | Terminal, by user or client. | — | Reconciliation must have completed first. |

Two states deserve emphasis:

- **`finalising` is where ambiguity lives.** A completion call that times out has an unknown outcome: the object may exist, may not, or may exist partially assembled. Every recovery path out of `finalising` begins by asking the destination what it holds, never by re-issuing the call. Section 4 is written for this state above all others.
- **`terminalFailure` and `cancelled` are not exits from responsibility.** A job may not enter either until any outstanding provider-side effect — an open multipart session, a staging object, a partial local file — has been reconciled or explicitly quarantined (section 9). "Give up" must not mean "leave litter at the provider and a half file on disk".

### 3.3 Durability rules

The journal must survive **UI crash, service restart, worker restart, reboot and network loss** (§65). Five rules make that true rather than aspirational.

1. **Write-ahead intent, then record outcome.** The journal records *what is about to be attempted* before the attempt, and *what the attempt returned* before the next state transition. The consequence is the property recovery depends on: after any crash, at most one operation per job has an unknown outcome, and that operation is always identifiable by name.
2. **Every entry is self-describing.** A monotonic sequence number, wall-clock time, the process identity that wrote it (Agent, Service, File Provider extension, CLI, or an embedded runtime inside a named `ClientApplication`), the `TransferExecutor` in use, the attempt number, and the reason for the transition. Provenance is a §113 requirement and an §83 explainability requirement at once.
3. **Crash-consistent writes.** Records are appended atomically and durably; a torn trailing record must be discardable without invalidating any earlier record. The journal is never left in a state where reading it requires guessing.
4. **One owner at a time, by lease.** A job is executed by exactly one process holding a lease with an expiry. A process that dies leaves an expired lease; another may then claim the job — but claiming it means entering recovery (section 9), never resuming blind. This is what prevents the Agent, the Service and an embedded runtime in a host application from executing the same job twice.
5. **The journal is separate from the receipt.** A `TransferReceipt` (§20) is durable evidence of a completed job that a consuming application may store. The journal is CloudMapped's own operational record. Compaction, retention and privacy rules differ, and conflating them would either bloat the receipt or lose the audit trail.

### 3.4 Recovery leaves its own kind of record

An ordinary transfer never jumps from "failed" to "finished". Recovery legitimately does — a job that failed halfway can turn out to have completed after all, once the destination is asked. Section 3.2's table of allowed changes does not list that jump, and it should not: widening it would mean nobody could tell a normal transfer from a repaired one.

So a recovery change is a **different kind of record**, with its own word on the line. Somebody reading a journal after an incident sees at a glance where recovery stepped in, and a reason saying what was found that justified the jump.

The validator accepts the jump but refuses one specific dishonesty: **an ending cannot be recorded while something is still unanswered.** Declaring a job finished, failed for good, or cancelled while nobody has established what the destination did closes the record on a question that was never asked. That is the exact mistake the whole write-ahead discipline exists to prevent, so the record itself refuses it.

### 3.5 What each failure mode requires on recovery

| Failure | What is lost | What must survive | Recovery obligation |
| --- | --- | --- | --- |
| **UI crash** | Nothing about the job. Only the presentation. | Everything; the job is not owned by the UI. | Re-attach and render current state. A job must never be cancelled because a window closed. |
| **Service restart** | In-memory queues, leases, open connections, in-flight buffers. | The full journal, every job, every part list, every session handle. | Reclaim leases, run recovery per job, re-derive queues from the journal. |
| **Worker restart** | One job's in-flight operation. | The journal to the last recorded outcome. | Reconcile the single ambiguous operation, then resume or retry per section 9. |
| **Reboot** | All process state; possibly staging files in volatile temporary locations. | Journal, and staging files in a durable staging area CloudMapped controls. | Full recovery pass over every non-terminal job before any new work is admitted. |
| **Network loss** | Connections, signed URLs, sessions the provider may expire. | Everything durable. | `waitingForNetwork`, then re-preflight; expired sessions are reconciled as ambiguous, not assumed dead. |

Staging must therefore not live anywhere the operating system may clear between boots. Where the journal database physically lives is constrained by **OG-6**: the Agent, the Service and the sandboxed File Provider extension must all reach one consistent view, and on macOS that is an App Group container whose identifier is not yet agreed. This document does not settle it.

**OG-4** touches recovery too. Whether the Background Transfer Service is a per-user launchd agent or a system LaunchDaemon decides whether reboot recovery begins at boot or waits for an interactive login. The daemon answer needs no installer package to reach: on the macOS 15 deployment floor, `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the application, with user approval and no PKG. The gate is a choice of deployment model, and it remains open. The journal is correct either way; the *latency* of recovery is not settled, and the UI must not promise the faster answer before the gate closes.

---

## 4. Idempotency and reconciliation (§66)

> **Every retry-sensitive operation must carry a reconciliation strategy, and no uncertain operation is ever blindly repeated.**

This is the single rule §66 states, and it is the difference between a transfer engine and a retry loop. A retry begins by asking the destination what it currently holds; it does not begin by re-sending.

### 4.1 You cannot follow this rule without a way to ask

Reconciliation begins by asking the destination what it holds. That requires the destination to be *askable*, so every provider must answer one question: **what do you hold at this location?**

This is part of the provider contract rather than an optional capability, because the rule above is not optional. A provider that genuinely cannot answer — an upload-only service, which §31 requires the design to accommodate — must say so outright rather than answering "nothing". "I cannot tell you" and "there is nothing there" are completely different, and acting on the second when the first was true is exactly how a file gets uploaded twice or deleted once too often. Saying so makes the consequence visible: a job interrupted against such a provider is set aside for a person rather than resolved automatically.

**Knowing where to ask is itself a problem.** After an interrupted upload, the identifier the service assigned is often precisely what never arrived — it was in the reply that was lost. So reconciliation works two ways:

- Where the service addresses files by a name CloudMapped chose, it asks about that name directly.
- Where the service hands out its own identifiers, it looks in the folder for something by the name that was asked for. Three answers fall out: nothing there means it is safe to send again; exactly one thing means judge it on size or fingerprint; **more than one means an earlier attempt already sent it twice**, and which copy to keep is a person's decision — not something an automatic retry should make worse by adding a third.

A service that hands out its own identifiers *and* cannot list a folder leaves no way to find out at all. That is reported honestly and the job waits.

### 4.2 The three questions

Before any repeat, the engine answers, in order:

1. **Is this operation naturally idempotent?** Writing part 7 of a multipart upload is idempotent by addressing — part 7 is part 7. Appending is not.
2. **Can the outcome be observed?** Can the destination be asked whether the effect landed — by `stat`, by listing sessions, by comparing a `ContentVersion`?
3. **Can the operation be made idempotent?** A provider-supported idempotency token, a conditional write on a version or generation, a deterministic staging name CloudMapped owns, or a precondition header.

If the answer to all three is no, the operation is not retried automatically. It becomes a `terminalFailure` with an explainable cause and, where a partial artefact exists, a quarantine (section 9). Choosing to stop is a correct outcome.

### 4.3 Strategy by operation class

| Operation | Hazard if blindly repeated | Reconciliation strategy |
| --- | --- | --- |
| **Whole-object write (FULL)** | A duplicate object, or a truncated object overwriting a good one. | Write to a deterministic staging name CloudMapped owns, then promote by rename or conditional copy. On recovery, `stat` the staging name and the live name and compare against the recorded `ContentVersion` before deciding anything. |
| **Initiate multipart / resumable session** | Orphaned sessions accumulating and consuming provider quota. | Record the session handle in the journal before it can be used. On recovery, list in-progress sessions where the provider supports it and adopt or abort by CloudMapped's own recorded handle — never by heuristic name matching. |
| **Upload part / write range** | Usually safe; a duplicate part replaces itself. | Re-send by part number or byte range. Before completing, compare the provider's part list and per-part validators against the journal. A part list that disagrees with the journal is a repair case (section 7), not a completion case. |
| **Complete multipart / commit session** | The classic ambiguity. Re-issuing may succeed, may fail as already-complete, or may fail as no-such-session after it in fact succeeded. | **Never re-issue first.** `stat` the target, compare size and every available validator against the journal, and only then decide: accept and verify, or restart the object. |
| **Server-side copy / compose** | A duplicate object at cost. | Probe the destination before repeating. Where the provider offers a conditional or tokenised copy, use it. |
| **Rename / move** | Repeating after success moves the wrong thing, or fails confusingly. | Probe both the old and the new name before repeating. Two absences means something else happened and it is a repair case. |
| **Delete** | Deleting a newer object that arrived between the attempt and the retry. | Conditional delete on version or generation where supported; otherwise `stat`-and-compare against the recorded identity, and treat a mismatch as a stop. Deletion additionally passes through the safe-delete ladder in [`SYNC_MODEL.md`](SYNC_MODEL.md) section 8. |
| **Signed URL refresh** | None; nothing durable changes. | Freely repeatable. Refresh must not restart a byte stream that is still valid (section 5.3). |
| **Local staging cleanup** | Deleting a partial that a recovering job still needs. | Governed entirely by §168 — section 9 below. Delete only on proof. |

### 4.4 Failure classification drives retry, not the reverse

Retries are budgeted per classification, not applied uniformly. The estate already contains a workable shape to build on: MeedyaConverter retries with bounded backoff on 429, 500, 502, 503 and 504 while failing fast on 401, 403, 404 and 409, and a sibling Rust codebase buckets errors into authentication, network, codec, input/output, timeout and DNS categories by substring match — deliberately, because that classification survived several upstream message-format rewrites — and pairs each bucket with plain-English remediation. CloudMapped adopts the shape and adds what neither has: a classification is only permitted to trigger a retry once reconciliation has established what the destination holds.

A retry budget is bounded, jittered, and honours `Retry-After` where the provider supplies it. Exhausting the budget is `terminalFailure`, not an infinite loop — and the estate's other cautionary precedent applies: a sibling retry path that decrements a counter and immediately re-runs, with no jitter, no `Retry-After` and no circuit breaker, is precisely what CloudMapped must not reproduce.

### 4.5 What of this exists in code today

Being specific, because a design document that reads as a description of working software is worse than no document at all.

**Built and tested:** the journal and its write-ahead discipline; the at-most-one-unanswered-operation rule, enforced rather than hoped for; the fourteen states and their allowed changes; the recovery record described in section 3.4; preflight; reconciliation in both the known-identifier and search-the-folder forms; the register that answers "what was I in the middle of?" after a crash; and an engine that carries an upload from preflight to completion, records every step, and refuses to repeat anything whose outcome it does not know.

**Also built:** leases (section 3.3 rule 4), so one job has one owner at a time, with a claim number that catches a merely *slow* process which lost the job while it was busy. Verification against the level the job asked for, on the ordinary path and the recovery path alike. And the startup sweep: read everything unfinished, take each job, ask the destination what happened, and finish it, ready it for another attempt, or hand it to a person — reporting on **every** job it looked at, because a sweep that silently skipped the awkward ones would leave a user believing their files were stored when some are not.

**Also built:** the rules for trying again (section 4.4) — separate budgets by what actually went wrong, waits that double and are spread out so clients that failed together do not all come back at the same instant, the service's own guidance used in preference to our guess and capped so a service cannot park a transfer for a week, and an unknown outcome refused a retry before any classification is even considered.

**Also built:** easing off a whole service that is having a bad time. The retry rules work one job at a time, which is right for one job and wrong for two hundred: if a service is down, two hundred jobs each patiently backing off is still two hundred streams of requests arriving at something that cannot answer. Enough failures in a row and the service is left alone; when the cooling-off ends, exactly ONE job goes through to see whether things have improved, because letting the whole queue through at once is how a service that has just come back is knocked over again. Only failures suggesting the *service* is struggling count — a refused password or a rejected filename is about one request, and an unknown outcome is a question to answer rather than evidence about anybody's health.

**Also built:** setting a job aside as a durable state. §168's ladder is carry on if safe, try again if safe, set aside if uncertain, remove only what is proven obsolete — and the third rung previously had nowhere to live, so recovery reached the same conclusion every startup and reported it again for ever, while the list of files CloudMapped had given up on was not visible anywhere. It now is, with a plain account of what was found and what was deliberately not done to it. Being unable to *reach* a service is deliberately not treated this way: that is usually a five-minute outage, and writing the job off would turn it into a pile of manual work.

**Also built:** downloads, including carrying on from where a previous attempt stopped. A download's failure mode is not an upload's: an interrupted upload leaves uncertainty at the far end, while an interrupted download leaves a part-finished file here, and we know exactly how much of it we have. So it is continued rather than reconciled — with one hard check first. Carrying on is only safe if the file at the far end is still the same file; if somebody replaced it, asking for "everything after byte 900,000" splices the end of a new version onto the start of an old one and produces something the right length, never corrupted in transit, and complete nonsense. The content marker is compared before continuing, and a part-finished copy of a version that no longer exists is discarded — the one case where discarding is justified, because those bytes can never be finished into anything (§168's "proven obsolete"). Bytes go to a holding place, never over the user's own file, and the whole result is checked against a fingerprint at the end — which is also what covers the gap where an operating system records a file as longer before the bytes have reached the disk.

**Not built:** resume of a part-completed UPLOAD, as opposed to a download. Multipart session adoption on recovery. And the last gap in the lease: a process can confirm it holds a job, be suspended, lose the claim, and then send the request it was about to send — the check narrows that window from minutes to microseconds but does not close it, and closing it needs the destination to refuse a request carrying an old claim number, which almost no storage service offers.

**Never run against a real service.** Everything above is exercised against a pretend one.

---

## 5. Upload methods and downloads

### 5.1 Upload methods are capability-driven (§67)

The six methods §67 names are selected by the `RoutePlanner` from `EffectiveCapability` and the resolved `ProviderPolicy`. A consuming application never names a method (§27); it states a `TransferIntent`.

| Method | What it does | Requires from the provider | Restart behaviour |
| --- | --- | --- | --- |
| `FULL` | One request carries the whole object. | Nothing beyond a write. | None. An interruption means starting again from zero. |
| `RESUMABLE_FULL` | A session with a committed byte offset; the client asks where the provider got to and continues. | A session endpoint and an authoritative committed-offset query. | Resume from the provider-reported offset — never from a locally assumed one. |
| `MULTIPART` | The object is split into independently addressed parts, assembled by a completion call. | Part addressing, a part list, and a completion operation. | Resume by re-uploading only the parts the provider does not confirm. |
| `DELTA` | Only a described difference is sent, at whatever granularity the provider's own difference protocol expresses. | A provider-defined difference protocol. | Provider-defined; must be journalled explicitly. |
| `BLOCK_DELTA` | True changed-block transfer: a block signature map over the existing remote content identifies which blocks changed, and only those are sent. | Block-level addressing or a signature exchange, plus a way to assemble. | Resume at block granularity. |
| `SERVER_COMPOSE` | The destination assembles a new object from objects already held at the provider. No client bytes cross the network. | A compose or concatenate operation. | Reconciled by probing the composed target. |

Selection rules:

- **The method is recorded in the journal and in the `TransferReceipt` before it is used.** Recovery that does not know which method was in flight cannot reconcile.
- **A method is never inferred from file size alone.** Size is one input; provider limits, link quality, whether the content already exists remotely, cost (§173) and the requested `VerificationLevel` are others. MeedyaConverter's existing S3 uploader chooses multipart above a size threshold with a fixed part size, which is a reasonable *default* and an insufficient *rule*.
- **Downgrading is explicit.** If `BLOCK_DELTA` is unavailable, the plan says so and shows the resulting byte count, because the difference between a delta and a full re-upload of a 4 GB file is the difference between a plan the user accepts and one they do not.

### 5.2 Bounded memory is a computed guarantee (§67)

Memory use must be a number the engine can state before it runs, not an emergent property.

- **The ceiling is `part size × parts in flight × files in flight`, per dimension, computed from the resolved concurrency budget (section 8) and enforced by admission control.** A job is not admitted if its ceiling does not fit; it waits.
- **A whole file is never read into memory.** Sources stream. Destinations stream. Transforms (§98) stream or operate on bounded windows.
- **The one honest exception is declared, not hidden.** Some providers require a content digest in the request that carries the bytes, which forces either a second pass over the source or a bounded buffer for one part. Where a provider forces this, the `ProviderManifest` declares it, the memory ceiling accounts for it, and the plan shows it. It is never discovered at runtime by watching memory climb.
- **Verification has its own bound.** A read-back at `maximum` (section 7) streams and digests; it does not materialise the object.

### 5.3 Downloads (§68)

Downloads are the same journal, the same idempotency discipline and the same verification model, with four specifics.

| Requirement | What it means |
| --- | --- |
| **Streaming** | Bytes go from the network to a staging file; nothing accumulates in memory beyond a bounded window. |
| **Secure temporary files** | Staging is created with restrictive permissions in a location CloudMapped controls, on the same volume as the final destination wherever possible so that commit is an atomic rename rather than a copy. Staging survives reboot; it is not placed anywhere the system may clear. |
| **Range and resume** | A resumed range must be provably against the same content generation. The engine records the validator the provider gave at the start — `ContentVersion`, ETag, generation, or an equivalent — and sends it as a precondition on the resumed request. A provider that cannot supply a validator cannot support safe resume, and the manifest says so; the fallback is to restart, not to hope. |
| **Cancellation** | Cancellation is a journal transition, not a thread kill. Staging is reconciled per section 9 before the job reaches `cancelled`. |
| **Signed URL refresh** | A signed URL expiring mid-transfer refreshes the URL and continues the same byte range against the same validator. It does not restart the transfer, and it does not silently accept a different object because the refreshed URL resolved elsewhere. |
| **Progress** | Progress is reported from bytes durably accepted, not bytes handed to a socket. Over-reporting progress is a correctness problem, not a cosmetic one, because it is what users judge safety by. |
| **Retries** | As section 4.3, with the same classification and the same reconciliation-before-repeat rule. |

The estate's counter-example is instructive: a sibling downloader performs a single streaming GET with no `Range` header, no partial detection, no resume, no retry loop and no bandwidth cap, so a dropped connection restarts from zero. That is the behaviour this section exists to prevent.

---

## 6. Multipart, resume and delta are three different things (§69)

§69 is a terminology instruction and this document treats it as binding on code, logs, receipts, UI strings and every other document in this set.

| | **Multipart** | **Resume** | **True changed-block delta** |
| --- | --- | --- | --- |
| **Problem it solves** | A single request cannot carry the object, and one connection cannot saturate the link. | An interrupted transfer should not re-send bytes the destination already accepted. | A changed file should not re-send the bytes that did not change. |
| **Bytes sent for an unchanged 4 GB file** | 4 GB | 4 GB, less whatever survived the interruption. | 0 — nothing changed. |
| **Bytes sent for a 4 GB file with one byte changed** | 4 GB | 4 GB — a changed file is a new content generation and resumes nothing. | One block. |
| **What it does NOT give you** | Restart survival. A multipart upload survives a restart only because the session and part list were journalled — multipart itself provides nothing. | Any reduction for changed content. | Anything at all without provider support for block addressing or signature exchange. |
| **Composes with** | Resume, when parts are journalled. | Multipart and block delta. | Multipart, for assembling the result. |

The three are orthogonal. A transfer may be multipart and resumable and delta at once, or multipart and neither. Calling a resumed multipart upload "delta" — or describing multipart as "resume support" — misrepresents both what the user is paying in bandwidth and what CloudMapped will do after a crash. The `TransferReceipt` records the method by its §67 name, and no synonym is permitted.

---

## 7. Verification (§70) and automatic repair (§71)

### 7.1 The levels

`VerificationLevel` is requested per job, defaulted per provider from the `ProviderManifest`, and constrained by `EffectiveCapability` — a level the provider cannot support is reported as unachievable before the run, never silently downgraded during it.

| Level | What it proves | Typical evidence | Cost |
| --- | --- | --- | --- |
| **Automatic / provider recommended** | The strongest claim the provider can support cheaply, chosen from its manifest. | Whatever the manifest declares as its best cheap evidence. | Provider-dependent; the plan states which level this resolved to. |
| **Basic** | An object exists at the expected path with the expected size. | Size, existence. | Negligible. |
| **Standard** | A digest the provider computed over what it stored matches a digest CloudMapped computed over what it sent. | Provider checksum, MD5, CRC, or a meaningful ETag. | One extra metadata request; local digest computed in-stream. |
| **Strong** | A digest computed by the provider *independently of the upload path*, or a remote hash operation, matches the source digest — plus metadata agreement. | Remote hash, SHA-family provider checksum, per-part digests reconciled against the whole. | An extra provider operation; sometimes a paid one. |
| **Maximum** | The stored object, read back, is byte-for-byte what was sent. | Read-back, digested in-stream. | Full egress. Never a silent default — egress is chargeable and §173 makes cost a routing input. |

### 7.2 Evidence, and what each piece is actually worth

| Evidence | Worth |
| --- | --- |
| **Size** | Decisive for *inequality*. Never proof of equality. |
| **ETag** | Evidence **only** where the `ProviderManifest` declares how it is constructed. A multipart ETag is commonly a digest of part digests and is not comparable to a whole-file MD5; comparing them produces false mismatches, and treating an opaque ETag as a content digest produces false matches. Where construction is undeclared, an ETag is a change hint, not verification. |
| **MD5** | Adequate for accidental corruption. Not a defence against deliberate substitution. |
| **SHA family** | The preferred digest where the provider supports it. |
| **CRC** | Cheap; catches transmission corruption; weak against anything else. Acceptable evidence at `standard` where it is what the provider offers, and the level reported must say so. |
| **Provider checksum** | Strong when the provider computes it over stored bytes rather than echoing what the client asserted. The manifest must state which, because an echoed checksum verifies nothing. |
| **Remote hash** | A provider operation that digests the stored object on demand. The best evidence short of read-back. |
| **Read-back** | The only evidence that depends on no provider claim at all. Reserved for `maximum` because it costs a full download. |

**Rules.** Verification is a journal state (`verifying`), not a step inside the executor, so that its outcome is durable and its failure is a repair case. Evidence is recorded in the `TransferReceipt`: which level was requested, which was achieved, which evidence was gathered, and which checks were unavailable. A level that could not be achieved is reported as such and the job does not reach `committed` claiming a strength it does not have.

### 7.3 The repair sequence (§71)

When verification fails, the engine runs §71's seven steps in order. Each has a defined behaviour when it cannot be performed.

| Step | What it does | If it cannot be done |
| --- | --- | --- |
| 1. **Ensure the source is unchanged** | Re-establish the source's `ContentVersion` against what the job recorded. A source that changed mid-transfer is not a corruption event — it is a new content generation, and repairing towards the old one would write stale data. | Re-plan the job against the current source. Never repair towards an unverifiable source. |
| 2. **Identify the affected segment** | Use per-part or per-block validators to locate the damage. | Treat the whole object as affected and go to step 4. |
| 3. **Partial repair** | Re-send only the affected parts or blocks, then re-assemble. | Go to step 4. |
| 4. **Safe full retry** | A complete re-transfer to a staging name CloudMapped owns, promoted only after verification. The existing destination object is never destroyed before the replacement is verified. | If staging is impossible at this provider, the plan must have said so at preflight; the job fails terminally rather than overwriting good data with an unverified stream. |
| 5. **Verify** | Re-run verification at the requested level. | Report the achieved level honestly. |
| 6. **Bounded retries** | The whole sequence runs within a bounded budget with backoff and jitter. | — |
| 7. **Terminal failure** | Explainable cause (§83), receipt written recording the failure, artefacts reconciled or quarantined (section 9). No downstream effect fires. | — |

A repair loop is never permitted to become a destructive loop. Steps 4 and 7 are the guard rails: the destination's existing content is not removed on speculation, and giving up leaves a diagnosable state rather than a hole.

---

## 8. Concurrency, priority and fairness (§61–§63)

### 8.1 Effective concurrency is an intersection (§61)

Users may select `Automatic`, a power of two, `Custom` — which may be very high — or `Unlimited`. What the engine actually runs is never the user's number alone:

```text
      User Limit
    ∩ Provider Limit
    ∩ Remote Policy
    ∩ Safe System Resources
    ──────────────────────────
    = Effective Concurrency
```

This mirrors `EffectiveCapability` (`ARCHITECTURE.md` section 5) and follows the same rules: **computed per dimension, never stored as the primary record, invalidated by a change to any input.** `Unlimited` means *the user imposes no ceiling*; it does not mean the other three stop applying. Resource awareness (§60) — Low Power Mode, battery, CPU pressure, memory pressure, thermal state, disk-space pressure — feeds the fourth term continuously, so effective concurrency falls under load rather than the machine falling over.

The third term is constrained by **OG-3**: numeric limits have no typed field on the current policy backend and would have to ride in an unschematised metadata blob that CloudMapped alone interprets, which is the exact vector §147 forbids. This document does not settle it. It requires only that the limit-resolution seam is one place, so that whichever answer the gate takes plugs in without touching the scheduler.

### 8.2 The dimensions are distinct (§62)

A single number for "concurrency" is wrong because the resources being protected are different. Each dimension is budgeted separately and counted at its own scope.

| Dimension | Protects | Counted at |
| --- | --- | --- |
| **Files** | Progress legibility, memory ceilings, staging space. | Job, and globally. |
| **Uploads** | Upstream bandwidth, provider write limits. | Provider, account, globally. |
| **Downloads** | Downstream bandwidth, egress cost. | Provider, account, globally. |
| **HTTP requests** | Provider rate limits and 429 avoidance. | Provider, and per API operation class where the provider rate-limits that way. |
| **FTP connections** | Server connection ceilings, which are commonly small and enforced by disconnection. | Endpoint. |
| **SFTP sessions** | Server session limits and per-session channel limits; sessions are expensive to establish. | Endpoint, account. |
| **Chunks** | Memory (section 5.2) and per-object provider limits. | File, and globally. |
| **Verification** | CPU for digesting, and egress for read-back. | Globally, separately from transfer — otherwise verification starves behind transfers and the safety property becomes the thing that gets dropped under load. |

Upload and download bandwidth are independently governed (§57) at global, provider, account and job scope, and are separate from these counts: a concurrency budget limits how many things happen at once, a bandwidth budget limits how fast.

### 8.3 Priority classes and the interactive rule (§63)

| Class | For | Guarantee |
| --- | --- | --- |
| **Interactive** | A user is waiting: a save through the File Provider, an explicit "upload now", a hydration on open. | Reserved capacity in every dimension it needs, so it starts promptly regardless of queue depth. |
| **Normal** | Ordinary user-initiated sync and transfers. | Fair share. |
| **Background** | Large scheduled jobs, bulk migrations, first-party application handoffs (§19). | Whatever remains, subject to fairness. |
| **Maintenance** | Verification sweeps, repair, journal compaction, cache trimming, integrity audits. | Lowest, but never starved to zero — maintenance that never runs is a safety regression. |

> **An interactive save must never queue behind a large background job.** This is §63's stated requirement and it is the load-bearing rule of the scheduler.

Four mechanisms deliver it, and strict priority alone is not one of them, because strict priority starves the lower classes:

1. **Reserved capacity, not just precedence.** Each dimension holds capacity that only `Interactive` may use. A full background queue cannot consume it.
2. **Preemption at safe points only.** A background job yields at a chunk, part or range boundary — never mid-`finalising` and never mid-`committing`, because preempting there manufactures exactly the ambiguity section 4 exists to avoid. A yielded job returns to the journal in a resumable state, not a failed one.
3. **Admission control.** A job that would breach a memory or staging ceiling waits in `queued` rather than being started and then thrashing.
4. **Fairness by round-robin over keyed queues.** Fairness is required across providers, accounts and jobs (§63), so the scheduler cycles across per-key queues rather than serving one global FIFO. One account with ten thousand files does not lock out another account's single file, and one provider's rate-limit backoff does not stall unrelated providers.

Every scheduling decision must be explainable (§83): a user asking why a transfer is waiting gets the dimension, the scope and the term of the intersection that bound it — not "queued".

---

## 9. Partial file recovery after restart (§168)

Recovery runs over every non-terminal job before new work is admitted. For each partial artefact — a local staging file, an open provider session, a staging object at the destination — exactly one of §168's four dispositions is chosen, and the test each must pass is strict.

| Disposition | Required proof | Action |
| --- | --- | --- |
| **Resume if safe** | All of: a journalled session, part list or byte offset; a source whose `ContentVersion` still matches what the job recorded; and a provider validator confirming the partial corresponds to that same generation. The offset comes from the provider, not from a local assumption. | Re-enter `validating`, re-run preflight, resume from the confirmed position. |
| **Retry if safe** | The interrupted attempt is provably reconcilable: the destination is untouched, or holds only a staging artefact CloudMapped owns and can address by its own recorded name. | Reconcile per section 4, discard the partial, retry within the remaining budget. |
| **Quarantine if uncertain** | The default. Any partial whose provenance, content generation or correspondence to a destination cannot be established. | Move to a quarantine area with a manifest recording the job identifier, source identity, recorded generation, byte count, timestamps and why it could not be classified. Surface it to the user. It is never silently discarded, and it never re-enters a transfer without a fresh identity check. |
| **Delete only if proven obsolete** | One of: the owning job reached `committed` and its verification evidence is on record; or the job was `cancelled` or reached `terminalFailure` **and** reconciliation completed; or the partial's recorded content generation is provably superseded by a newer verified one. | Delete, and journal the deletion with the proof that authorised it. |

Three rules govern the table:

- **Uncertainty resolves to quarantine, never to deletion.** This is §254 in its most concrete form. Disk space is recoverable; a user's only copy is not.
- **Orphaned provider-side artefacts are recovered too.** Multipart sessions and staging objects consume quota and can be billable. Recovery lists what CloudMapped can identify as its own — by its own recorded handles, never by pattern-matching names that might belong to another tool — and aborts or adopts each one. What cannot be identified as CloudMapped's is left alone and reported.
- **Recovery is testable and must be tested.** §169 requires killing processes during upload, download, sync, verification, encryption and provider-side copy and reconciling the resulting state, and §170 requires injecting DNS failures, 429, 500, 503, timeouts, token expiry, quota exhaustion, disk-full, worker crash, database lock, checksum mismatch, source changes and clock skew. Recovery correctness is not provable by inspection; it is provable by killing the process at each journal state and asserting the disposition.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Where does the journal database physically live, so that the Agent, the Background Transfer Service, the sandboxed File Provider extension and any embedded runtime share one consistent view? On macOS this is an App Group container whose identifier is case-sensitive at codesign time and not yet agreed with MeedyaConverter. | **OG-6** | Section 3.3's durability rules are correct wherever the store lands, but the store cannot be created. |
| 2 | Where do numeric limits — concurrency ceilings per dimension, part sizes, maximum file size, request rates, timeouts — come from when they are remotely overridden? The only available vehicle is an unschematised metadata blob CloudMapped alone would interpret, which is the vector §147 forbids. | **OG-3** | The third term of the effective-concurrency intersection in section 8.1, and the `ProviderPolicy` half of preflight checks 6, 8 and 12. |
| 3 | Can `waitingForPolicy` be driven by a real policy source at version 1, and does §148's "validated" mean symmetric HMAC or an asymmetric signature over a versioned envelope? The intended backend supports two of §145's ten capabilities on its released branch, and its signing authenticates the channel rather than the policy author. | **OG-2** | Not the state machine, which is complete either way; only whether the state is ever entered for a remote reason in version 1. |
| 4 | Does reboot recovery begin at boot or at interactive login? That depends on whether the Background Transfer Service is a per-user launchd agent or a system LaunchDaemon, and a LaunchDaemon does not itself imply a PKG — `SMAppService.daemon(plistName:)` registers one bundled inside the application on the macOS 15 floor, with user approval and no installer package, while a PKG and the Developer ID Installer certificate that no surveyed repository was found to hold are needed only for a managed or MDM rollout or for provisioning before first launch. The gate is a deployment-model choice and stays open on provisioning work nobody has done. | **OG-4** | The recovery latency promised in section 3.4, and therefore what the UI may honestly claim about unattended continuation. |
| 5 | What can Bunkr actually support — multipart, resumable sessions, server-side copy, any content digest, any conditional write? Its scope and terms-of-service position are unassessed, and no occurrence of it was found in any surveyed repository. | **OG-5** | Which upload methods in section 5.1 and which verification levels in section 7.1 are achievable for the first provider. `MockProvider` must therefore exercise every method and level independently of Bunkr (§231). |
| 6 | What are the default retry budgets, backoff parameters, jitter and circuit-breaker thresholds per failure classification? | — | Deliberately not chosen here. Numbers invented in a design document become constants nobody revisits; these belong in `ProviderPolicy` with defaults justified against measured provider behaviour. |
| 7 | What part-sizing policy applies, and is it fixed, adaptive to link quality, or provider-declared? | — | Section 5.2's memory ceiling is computed from part size, so the ceiling formula is settled but its inputs are not. |
| 8 | Is a read-back at `maximum` ever an appropriate default for any provider, given that it costs full egress and §173 makes cost a routing input? | — | The default column of section 7.1. Currently: no provider defaults to `maximum`, but the reasoning is cost, not safety, and that trade-off has not been put to the owner. |
| 9 | What mechanism implements the single-writer job lease across the Agent, the Service, the extension and embedded runtimes in separate host applications? No IPC, client-registration or scope model was found in any surveyed repository; history beyond those repositories is unknown, and there is nothing found to reuse. | — | Rule 4 of section 3.3. Named as a design task, not solved here. Partly downstream of **OG-6**. |
| 10 | How long are `TransferOperation`-level journal rows retained, and what compaction preserves enough history for §82 activity history and §83 explainability without unbounded growth? | — | Nothing structural; the state machine and durability rules are unaffected by the retention answer. |
