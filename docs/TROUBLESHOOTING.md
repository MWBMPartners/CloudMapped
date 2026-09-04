# CloudMapped Troubleshooting

This document governs how a CloudMapped user or support engineer diagnoses a problem: what CloudMapped must be able to explain about its own behaviour (§83), what a diagnostics package contains and what it must never contain (§162), how time-limited verbose diagnostics are switched on and how they switch themselves off again (§163), and — organised as symptom, likely cause, what CloudMapped will show you, and what to do — the failure modes the design anticipates. It is written against the vocabulary fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) and does not redefine any of it.

**CloudMapped is pre-release and no product code exists yet.** Nothing below is a record of an observed field issue, because there is no field. This is the *intended structure* of the troubleshooting surface, seeded with the failure modes the design anticipates and stated in the future voice. Every "what CloudMapped will show you" entry is an obligation on the implementation, not a description of an existing screen. Where a symptom cannot yet be written honestly — anything provider-specific, because no provider is implemented — this document says so rather than inventing an answer.

---

## 1. The explainability contract (§83)

§83 requires CloudMapped to answer one question, in six situations:

> **Why did this happen?**

That is not a documentation aspiration. It is a design constraint that determines what the engine has to record while it is working, because an explanation cannot be reconstructed after the fact from an outcome alone. The six situations, and what CloudMapped owes in each:

| Situation (§83) | The answer CloudMapped must be able to give | Where it comes from |
| --- | --- | --- |
| **Throttling** | Which limiter is active, which scope it applies to — global, provider, account or job (§57) — which signal caused it, which precedence tier supplied the number, and when it is expected to lift. | The limiter decision record, carried through to the interface and diagnostics ([`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 7). |
| **Pauses** | What paused it: the user, a schedule window, a network condition, a resource condition, destructive-change protection, or a provider signal. A pause with no named cause is a defect. | The `TransferJob` journal state and the transition that entered it ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md)). |
| **Route selection** | Which route was chosen, which `TransferExecutor` ran, and — the part that is usually missing from products of this kind — **every route that was considered and rejected, with the factor that rejected it**, and whether that factor was a veto or a weight. | The `RoutePlan`, which is an inspectable output and appears in the `TransferReceipt` as provenance ([`ROUTING.md`](ROUTING.md)). |
| **Feature denial** | Which of the four capability layers denied it and why. A control that is unavailable carries the reason from the layer that denied it; it is never simply greyed out. | The `EffectiveCapability` evaluation, which retains every denying layer, presented in the fixed order `ProviderCapability` → `PlatformCapability` → `UserEntitlement` → `RemotePolicy` ([`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md) section 4.3). |
| **Provider errors** | What the provider actually said, translated into what it means, and classified honestly — retryable or terminal, the user's to fix or not. An upstream API change is reported as an upstream API change, never as a network error or a user error. | `ProviderHealth`, its transition record, and the error taxonomy ([`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 10). |
| **Destructive-change protection** | Which signal tripped — mass deletion, mass rename, suspicious extension change, mass rewrite, abnormal entropy change (§79) — what the threshold was, what the observed value was, and exactly what has been withheld. | The safety stop record and the dry-run preview of the withheld operations ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 7). |

Two rules make this real rather than decorative:

- **The explanation is recorded at the moment of the decision, not derived afterwards.** A limiter that throttles without recording why, or a planner that returns a route without its rejections, has destroyed the evidence. This is why §82's activity history records route, provider, endpoint, client application, retries, repairs and verifications alongside the transfer itself.
- **The explanation is available in three places at three depths**: in the interface as a plain sentence, in the activity history as a durable record, and in diagnostics as the full decision detail. A user should never have to enable verbose logging to find out why something was paused.

---

## 2. Where to look, in order

Work from the cheapest source to the most invasive. Most questions are answered before step 4.

| # | Source | Answers | Cost |
| --- | --- | --- | --- |
| 1 | **The job's own state and reason.** Every `TransferJob` carries a journal state and the transition that entered it. | Why a specific transfer is not moving. | Free, always present. |
| 2 | **Provider and account health.** `ProviderHealth` is per provider and has a per-`AccountConnection` counterpart, because an authentication failure on one account says nothing about another. | Whether the problem is one account, one provider, or everything. | Free, always present. |
| 3 | **Activity history (§82).** Durable record of transfers, renames, deletes, conflicts, retries, repairs, verifications, with client application, route, provider and endpoint. | What happened, when, and in what order. Essential for "it worked yesterday". | Free, retained subject to the history retention setting. |
| 4 | **Dry-run (§81).** The real planner with effects suppressed at the executor boundary — the same selective-sync evaluation, comparison ladder, `RoutePlanner`, preflight and destructive-change checks as a real run. | What CloudMapped *would* do, before it does it. The single most useful diagnostic in the product. | Free, safe, and never writes anything. |
| 5 | **Diagnostics package (§162).** Section 3. | Version, build, environment, provider and helper inventory, service status, recent redacted errors. | One click, assembled locally, nothing transmitted automatically. |
| 6 | **Time-limited verbose diagnostics (§163).** Section 4. | Detail that the default level deliberately omits, for one named provider, endpoint or job. | Expires by itself. Use last, not first. |

---

## 3. The diagnostics package (§162)

### 3.1 What it contains

| Item (§162) | Why it is there |
| --- | --- |
| Application and runtime version | These are **separate numbers** and both are needed. A host application embedding the runtime may be running a runtime version that no installed CloudMapped product corresponds to. |
| Build | Distinguishes two binaries carrying the same version string. |
| Commit SHA | Ties the running binary to an exact source revision. |
| Channel | Alpha, beta, release-candidate or stable. Changes which behaviour is expected. |
| Operating system | Version and build. |
| Architecture | Apple Silicon or Intel, and whether running under translation. |
| Providers | Which provider modules are compiled in, their implementation versions, their declared provider-specification versions, their provenance classification and their current health. |
| Helpers | Which bundled helpers and external executors are present, at which versions, and whether their integrity checks passed. |
| Service status | Whether a shared Service is installed, running, reachable, and which integration protocol version it negotiated. |
| Recent redacted errors | The recent error record, already redacted at the point of emission. |

Two additions that the design requires and §162 does not list, because a support case cannot be diagnosed without them: the **negotiated integration protocol version** for each connected client application, and the **four version axes** reported independently ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 3).

### 3.2 What it must never contain

| Never included | Why |
| --- | --- |
| Any credential, token, key, passphrase, signed URL or `Authorization` header. | Hard rules H-3 and H-4 in [`SECURITY.md`](SECURITY.md). Redaction happens **at the point of emission, not at the point of export** — a package that strips secrets at export time was written to disk with the secrets in it. |
| Any file content. | A diagnostics package is about CloudMapped, not about the user's data. |
| Any key material, including public key fingerprints that are themselves secret. | Section 5 of [`SECURITY.md`](SECURITY.md). |
| Another user's jobs, endpoints or errors on a shared machine. | Diagnostics are partitioned by owning user and never aggregate across users ([`SERVICE_ARCHITECTURE.md`](SERVICE_ARCHITECTURE.md) section 6.2). |

### 3.3 Rules that govern it

- **Assembled locally.** Nothing is transmitted automatically, ever. Generating a package and sending one are two separate acts, the second requiring a deliberate decision by the user.
- **Inspectable before it leaves the machine.** The user can see exactly what the package contains before deciding whether to share it.
- **User-identifying material is disclosed, not discovered.** If a package would contain remote names, account identifiers or endpoint hosts, the user is told that before they send it.
- **Never a precondition.** CloudMapped never requires a diagnostics package to be generated in order to use the product, and never withholds functionality until one is sent.
- **No behavioural analytics by default (§164).** CloudMapped does not collect usage data. Nothing in this document is a covert telemetry channel, and a diagnostics package is generated on demand, not on a schedule.

---

## 4. Time-limited verbose diagnostics (§163)

Verbose diagnostics exist because some problems — a provider returning something unexpected, a job failing at one specific stage — cannot be diagnosed from the default log level. §163 permits them and imposes two hard conditions: they **expire automatically**, and credentials remain redacted regardless.

| Property | Behaviour |
| --- | --- |
| **Scoped** | Enabled for a named provider, a named endpoint or a named job. Never globally, and never "verbose for everything until further notice". |
| **Time-limited by construction** | The enablement carries an expiry timestamp, and expiry is enforced on every emission — so a process that never restarts still stops logging on time. |
| **Durable across restart** | The expiry survives quit, crash, service restart and reboot. An expiry a crash could clear is not an expiry; it is a state the product can get stuck in. |
| **Visible** | The user can always see that verbose diagnostics are on, for what, and when they end — from the interface and from the CLI. |
| **Still redacted** | Verbose is a level, not an exemption. There is no level at which a secret becomes loggable. Values classified as secret are unrepresentable in a log record by construction, not filtered out afterwards. |
| **Separately retained and purged** | Verbose material is written where it can be identified and deleted as a unit, and it is purged at expiry rather than merged into the ordinary log ring. |
| **Off after everything** | Off is the default, including after an update, a migration or a crash-recovery path. |

**How to use it well:** reproduce the problem once at the default level first and note the time; enable verbose for the narrowest scope that covers it; reproduce once more; let it expire. A four-hour verbose capture of everything is harder to read than a two-minute capture of one job, and it is a larger privacy exposure for no diagnostic gain.

Structured log categories (§161) — `app`, `fileprovider`, `provider`, `transfer`, `sync`, `routing`, `database`, `auth`, `service`, `integration`, `policy`, `update` — are the axis along which verbose output is scoped and read. `auth` is the highest-risk category and is written defensively; it records authentication **events** and outcomes and never token material.

---

## 5. Symptom guide

Anticipated failure modes, not observed ones. Each table reads symptom, likely cause, what CloudMapped will show you, what to do.

### 5.1 A transfer is not starting or is not moving

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| Job sits at `queued` and never starts | A concurrency budget is full — global, per provider, per account or per job (§61, §62) — or a lower-priority job is waiting behind a higher-priority one (§63). | The job's state, the budget that is full, and the position in the queue. | Wait, raise the job's priority, or raise the relevant concurrency limit. Note that a per-provider limit exists to keep CloudMapped below the provider's ceiling and raising it is not free. |
| Job sits at `validating` | Preflight (§64) is still running, or it has produced a `PreflightReport` with a blocking check that has not passed. A job cannot leave `validating` until every blocking check passes. | The `PreflightReport` itself, with each check and its result: source stability, authentication, entitlement, policy, provider status, size, filename, quota, destination, duplicate policy, encryption key, local temporary space. | Fix the failing check. The report names it precisely; that is what it is for. |
| Job sits at `waitingForSourceStability` | The source file is still being written. On macOS a file must pass `ACTIVE → QUIESCING → STABLE → UPLOADABLE` using native coordination and version mechanisms before CloudMapped will read it (§47). | Which stage the source is at, and what CloudMapped is waiting on. | Close the application writing the file, or let it finish. This is deliberate: uploading a half-written file and calling it verified would be worse. A fixed delay is explicitly not how CloudMapped decides this. |
| Job sits at `waitingForNetwork` | No usable path, or the current network is excluded by the user's own network policy — metered, constrained, expensive, Low Data Mode, hotspot or VPN (§59). | Which condition matched and which policy excluded it. | Change network, or change the policy. The policy is the user's, so CloudMapped will name it rather than silently overriding it. |
| Job sits at `waitingForPolicy` | An entitlement or a `RemotePolicy` answer is required and has not resolved. | Which layer is being waited on. | See section 5.4. Note that a policy fetch failure must **not** produce an indefinite wait — CloudMapped falls back to last-known-good and then to compiled defaults, so a job stuck here for long is a defect worth reporting. |
| Transfer is much slower than the link | A bandwidth limit is in force at some scope, or the limiter is in a backoff, or the route chosen is not the fastest available one. | The active bandwidth scope and its value, and the `RoutePlan` showing why this route was selected. | Section 5.2 for throttling, section 5.7 for routes. |
| Everything pauses when the machine is busy or on battery | Resource awareness (§60) is reacting to Low Power Mode, battery level, CPU pressure, memory pressure, thermal state or disk-space pressure. | Which resource condition tripped and what it is waiting for. | Change the resource policy if this is not wanted. It is opt-in behaviour, not a fault. |
| Everything pauses at the same time each day | A schedule window (§58) is set to paused or throttled. | The schedule, the current window and the next change of state. | Adjust the schedule. Note that schedules must handle daylight-saving transitions, timezone changes and missed windows — a job that should have run in a missed window is a reportable defect, not expected behaviour. |

### 5.2 Throttling and rate limits

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| Transfer speed is capped below the link speed | A bandwidth limit at global, provider, account or job scope (§57), or `Automatic` mode reacting to conditions. | Which scope supplied the limit, its value, and whether it is `Automatic`, `Unlimited` or `Custom`. | Adjust the limit at the scope that is actually binding — the interface names it, so there is no need to guess. |
| Requests are being spaced out or delayed | The provider limiter is throttling, in a cooldown, or holding an open circuit for this provider or account. | Which signal caused it, which scope it applies to, which precedence tier supplied the ceiling, and when it is expected to lift. | Wait. **CloudMapped will never evade a rate limit** to make this go away — §40 forbids it, and the rule applies to every provider, not only to the first one. |
| Provider health reads `Rate Limited` | Sustained throttling or an open circuit. | The health state, the causing evidence, and the cooldown. Recovery is automatic on cooldown expiry and a successful half-open probe. | Reduce concurrency for that provider or account. Do not create a second account to double the throughput against the same ceiling; that is rate-limit evasion. |
| Throttling appears with no obvious cause | A limit resolved from a tier the user did not set — a provider default, or a remote compatibility override. | The resolved limit **and the tier that supplied it**. §83 requires that a throttle be traceable to the tier and the observation that caused it. | If the tier shown is a remote override, note that the mechanism for those is itself unsettled — see **OG-3** in section 8. |

### 5.3 Provider and account problems

CloudMapped's provider health states (§149) are the primary diagnostic here. Each is distinct and each implies a different action; the interface must never collapse them into "error".

| Health state | What it means | What to do |
| --- | --- | --- |
| `Healthy` | Operations are succeeding within expected latency and error rates. | Nothing. |
| `Degraded` | Elevated errors or latency, or partial capability failure, without total loss. | Usually wait. Recovery is automatic on sustained success. |
| `Rate Limited` | See section 5.2. | Wait, or reduce concurrency. |
| `Authentication Required` | Credentials are missing, rejected or expired, or a token refresh failed. | **This one is yours to fix.** Re-authenticate the affected `AccountConnection`. It is per account, so other accounts on the same provider are unaffected. |
| `Maintenance` | The provider has announced or signalled planned unavailability. | Wait for the window to end. |
| `API Incompatible` | The upstream changed in a way this implementation cannot handle, or the provider declares a specification version the runtime does not implement. | **This needs a CloudMapped update, not a user action.** CloudMapped must say so plainly and must never present it as a transient error or as your fault. |
| `Disabled Remotely` | MWBM has switched the provider off by policy. | Nothing you can do — and CloudMapped must make the difference from `Authentication Required` obvious, because one is yours to fix and the other is not (§146). |
| `Deprecated` | Mirrors an editorial support state of deprecated. | Plan a migration (§178, §179). |
| `Retired` | Mirrors an editorial support state of retired. | Migrate. |

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| One account fails, another on the same provider works | Per-account authentication failure. Health is tracked per `AccountConnection` precisely so this is visible. | `Authentication Required` on the one account only. | Re-authenticate that account. |
| A provider that worked has stopped working entirely, after no local change | The upstream API changed. This is expected over time for any integration classified `officialUndocumentedAPI` or `reverseEngineeredWebBehaviour` (§34). | `API Incompatible`, with the statement that the upstream changed, and the provider's provenance classification. | Update CloudMapped when a fix ships. The provenance classification is shown at connection time for exactly this reason — instability is disclosed up front, never hidden. |
| A provider-specific error is not explained well | Not yet diagnosable — **no provider is implemented**. | — | This section cannot be written honestly until a provider exists. For Bunkr specifically, scope and terms of service are unassessed (**OG-5**) and no API detail is verified; see [`BUNKR_API.md`](BUNKR_API.md). |

### 5.4 A feature is missing, refused or unavailable

Four independent layers decide whether an operation is permitted, and CloudMapped never collapses them into one boolean (§35, §36, §146). When something is unavailable, the layer that denied it is named.

| Denying layer | What it means | What to do |
| --- | --- | --- |
| `ProviderCapability` | This provider cannot do this at all, at its current API version. | Use a provider that can. The `ProviderManifest` declares capabilities honestly, including capabilities that moved to unsupported after a real failure. |
| `PlatformCapability` | This build, on this operating system, in this process cannot do it — distribution channel, sandbox status, deployment floor or compiled-in module set. | Often means a different distribution build or a different process. For example, external executors are available only in the background Service in Direct-distribution builds (D-007). |
| `UserEntitlement` | Your licence does not include it. | A purchase decision. Note the offline last-known state applies (§144) — a network outage must not revoke an entitlement you hold. |
| `RemotePolicy` | MWBM has switched it off operationally. | Nothing you can do locally. |

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| A control is missing rather than disabled | A consuming application shapes its interface from the runtime's real capability answers (§15), so an unavailable control may legitimately not be rendered. | The reason, from the denying layer, wherever the capability would have appeared. A control is never simply greyed out with no explanation. | Read the reason. If more than one layer denied, the primary message is the most permanent cause — provider, then platform, then entitlement, then policy — and diagnostics carry all four. |
| "Not available" but you believe you have paid for it | Entitlement and policy are being confused, or an entitlement refresh failed. | Which of the four layers denied, distinctly. Policy answers *is this operationally available*; licence answers *do you possess the entitlement*. These are different states with different messages. | If the denial is `RemotePolicy` and you hold the entitlement, that is a policy action, not a billing problem. |
| Capability answers change after an outage | `RemotePolicy` resolving from last-known-good or compiled defaults. | That a fallback answer is in use, and which one. | Nothing. An MWBM infrastructure outage must never break safe existing operations, and a set of keys is forced back on regardless so the product cannot be made both blind and un-patchable. Whether remote policy can be sourced at all for version one is **OG-2**. |

### 5.5 Sync did not do what you expected

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| Sync stopped and deletions were not propagated | Destructive-change protection tripped (§79): mass deletion, mass rename, suspicious extension change, mass rewrite or abnormal entropy change. | The signal that tripped, the threshold, the observed value, and **exactly which operations have been withheld**. | Review the withheld list. If the change was intentional — you really did delete those files — confirm it. If it was not, you have just been protected from ransomware, a bad script or a mis-mounted volume. This pause is the product working. |
| A file was deleted remotely and you want it back | Depends entirely on where the safe-delete ladder landed for that provider (§80): trash, provider version, quarantine, delayed delete, or immediate permanent removal. | Which rung was used, and where the item went if it went anywhere recoverable. | Recover from the named location. Where a provider offers no recoverable rung, CloudMapped must have said so before the deletion, not after. |
| Two copies of a file appeared with different names | Conflict handling produced Keep Both, which is the safe default (§78). | Both versions, when each changed, and which endpoint each came from. | Merge manually and delete the one you do not want. CloudMapped will not silently pick a winner on your behalf. |
| MIRROR removed files at the destination that you wanted to keep | That is MIRROR's definition: destination items that do not exist at source are removed, whether or not CloudMapped put them there. It is the most destructive semantics in the product. | A mandatory dry-run before the first execution, explicit confirmation, and destructive-change protection that cannot be reduced to nothing without a recorded acknowledgement. | Use a different sync type. Run a dry-run before every MIRROR execution, not just the first. |
| Files you expected to sync were skipped | A selective-sync rule excludes them (§77), or a filename could not be represented at the destination. | Which rule matched, or which filename limitation blocked it, with the specific character, length or reserved name at fault. | Adjust the rule, or rename. Filename limits are provider-specific and declared in the manifest — none are known for the first provider (**OG-5**). |
| A sync run did something surprising | Something in the plan differed from your mental model. | Dry-run renders the whole plan from the real planner: uploads, downloads, deletes, conflicts, bytes, temporary space, verification, encryption and provider status. | **Dry-run first.** It is the same code path with effects suppressed at the executor boundary, so it cannot drift from what a real run would do. |

### 5.6 The mounted drive in Finder

The File Provider extension has **no precedent anywhere in the MWBM estate** — it is the single highest-risk item in the brief — so this section is the most speculative in the document and will change once real behaviour is measured. See [`FILE_PROVIDER.md`](FILE_PROVIDER.md).

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| The domain does not appear in Finder | Domain registration failed, or the extension is not running. The system starts and stops the extension on its own schedule; it is not something CloudMapped controls. | Domain lifecycle state and the last registration outcome, in the `fileprovider` log category. | Check that the Agent is running. Collect diagnostics; a domain that will not register is a defect worth reporting. |
| A file will not materialise on open | The provider is unreachable, an item's remote identifier has changed, or the download failed. | The materialisation failure with its cause, and the provider's health. | Check provider health first (section 5.3). |
| Finder shows a stale listing | Change detection depends on the provider exposing content and metadata version tokens or a change feed. Where a provider offers none, comparison falls back to weaker signals. | Which comparison signals were available for that provider. | For the first provider none of this is known — **OG-5**. `MockProvider` (§231) is the only thing that can be relied on to behave deterministically at this stage. |
| An operation in Finder appears to succeed but does not | A capability the provider does not actually have was allowed to be attempted. | This is a defect. The correct behaviour is a clean failure with a reason (§83), never a silent no-op. | Report it with a diagnostics package. |
| A folder you created was not created remotely | Container creation may not be supported by the provider. | The denial with its reason. | For the first provider, whether container creation is supported at all is unverified (**OG-5**, expectation E-3 in [`BUNKR_API.md`](BUNKR_API.md)). |

### 5.7 Route selection was not what you expected

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| A transfer between two remote endpoints came through this machine | No server-side or direct route was permitted, so the planner fell back down the preference order (§85) to a relay. | The `RoutePlan` with the chosen route **and every rejected alternative**, each with the factor that rejected it and whether that factor was a veto or a weight. | Read the rejections. The usual reasons are a missing provider capability, a security or privacy constraint, a data-residency rule, or a route preference you set (§86). |
| A route you prefer is never chosen | A veto, not a weight. A vetoed route cannot be reached by adjusting preferences. | Which factor vetoed it. | If it is a capability veto, no preference will change it. If it is a preference of your own, change the preference. |
| The executor that ran is not the one you expected | Executor selection is CloudMapped's business alone (§27). Consuming applications request an outcome, never an engine. | The executor in the `TransferReceipt` as provenance. | Nothing to change from a host application. Native Swift executors are the default everywhere; external executors are available only in the background Service in Direct-distribution builds (D-007). |
| No server-side route is ever available | No provider server-side capability is known, because no provider is implemented. | — | Not diagnosable yet. For the first provider this is additionally gated on **OG-5**. |

### 5.8 Verification and repair

Verification is the point of the whole pipeline. Nothing downstream — no "delete local after transfer", no sync-state advance — may act on an unverified result.

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| A transfer completed but is not marked verified | Verification is still running, or it failed and the repair sequence has begun. | The `verifying` journal state, the verification level requested, and the evidence available at the destination. | Wait for the repair sequence. It confirms the source is unchanged, identifies the affected segment, attempts partial repair, otherwise performs a safe full retry, verifies, and bounds its retries (§71). |
| A repair loop keeps retrying | Repeated verification failure. The loop is bounded and must terminate at `terminalFailure` with an explainable cause. | The attempt count, the bound, and each failure. | If it terminates, collect diagnostics. A repair loop must never become a destructive loop: the destination's existing content is not removed on speculation, and giving up leaves a diagnosable state rather than a hole. |
| Verification level is lower than requested | The provider does not expose the evidence a stronger level needs — a checksum, a meaningful ETag, or a readable copy. | The level actually achieved and why the requested one was not available. | Choose a provider or route that supports stronger verification, or accept the lower level knowingly. CloudMapped must not report a level it did not achieve. |
| "Delete local after transfer" is unavailable | It is only safe where verification is genuinely achievable. | The reason, from the capability layer that denied it. | This is deliberate. The verified survey found a sibling application in the estate that constructs every upload result as unverified with no checksum code at all; that is exactly the shape CloudMapped must not repeat. |

### 5.9 Network, proxy, sleep and wake

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| Transfers fail on a corporate network | A proxy is required, a proxy needs authentication, or an outbound path is blocked (§165). | Which proxy configuration was used and what the connection failure was. | Configure the proxy. CloudMapped plans for HTTP and HTTPS proxies, authenticated proxies, PAC where practical, IPv6, VPN changes and restrictive corporate networks. |
| Transfers stop when the machine sleeps and do not resume | Sleep and wake handling, or a network transition that was not detected (§166). | The transition that was observed and what the job did in response. | Transfers must survive sleep, wake, Wi-Fi changes, Ethernet, hotspot, VPN reconnect and IP change. A job that does not resume after wake is a defect worth a diagnostics package. |
| Transfers stall on a VPN reconnect | The path changed under an in-flight connection. | The network transition record and the retry decision. | Should self-heal. If it does not, report it. |
| Slow or failing on IPv6-only or dual-stack networks | Address-family selection. | The connection strategy used. | Both families are attempted so that a broken path in one degrades latency rather than failing the transfer. A hard failure here is a defect. |
| The machine will not sleep during transfers | A power assertion held by the Service while genuinely transferring. | Why the assertion is held. It must be bounded, tied to actual in-flight work, and released the moment the work stops or pauses. | If the machine stays awake with nothing transferring, that is a defect. A user must always be able to find out why their machine stayed awake. |

### 5.10 Disk space, startup, the service and updates

| Symptom | Likely cause | What CloudMapped will show you | What to do |
| --- | --- | --- | --- |
| A transfer refuses to start citing space | Preflight checks temporary and local space before starting (§167). | The space required, the space available, and where the temporary space would be used. | Free space, or change the temporary location. CloudMapped must not silently exhaust a disk, so refusing early is correct behaviour. |
| Partial files are left after a crash or restart | Recovery is deliberately conservative (§168): resume if safe, retry if safe, quarantine if uncertain, and delete only if proven obsolete. | Which of those four outcomes each partial file received, and why. | Quarantined items are kept deliberately. Deleting something that might still be needed is the failure mode §168 exists to prevent. |
| Background transfers stop when the application is quit | No shared Service is present, so the transfer is running in-process in Mode A. | The interface must state this honestly: where no persistent agent is available, quitting stops the operation (§19). It must never imply background continuation it cannot deliver. | Install or start the Service if background continuation is wanted. Whether the Service is a per-user agent or a system daemon is **OG-4** and unsettled. |
| A host application says a background feature is unavailable | The installed Service is protocol-incompatible with the host's requirement. | Which protocol versions each side supports, and which enhanced background features are consequently missing. | The host must fall back to its bundled runtime and explain what is missing (§126). It must **not** fail the entire advertised feature — if it does, that is a defect. |
| CloudMapped cannot find its data after an update or a move | Database or configuration migration. | Migration state and the recovery path. Migrations, integrity checks and recovery are recorded in the `database` log category. | Do not hand-edit the store. Collect diagnostics. |
| The updater cannot check for updates | Not yet diagnosable — the update feed infrastructure does not exist. | — | **OG-1.** The appcast URL is baked into the signed binary and, while a runtime override exists, any installed copy that cannot reach its original feed can never be updated again. This is unsettled and this document does not settle it. |

---

## 6. Deliberate behaviours that are not faults

Support cases are frequently opened against these. Each is the product working as designed, and each has an explanation CloudMapped will give you.

| Behaviour | Why it is deliberate |
| --- | --- |
| Sync pauses instead of propagating a large batch of deletions | Destructive-change protection (§79). The alternative is propagating a ransomware event to your only remote copy. |
| A transfer will not start until the source file stops changing | Source stability (§47). Uploading a partially written file and marking it verified would be a data-integrity failure dressed as speed. |
| "Delete local after transfer" is unavailable for some destinations | It is offered only where verification is genuinely achievable (§254). |
| A rate limit is waited out rather than worked around | §40 forbids evading rate limits, and the prohibition applies to every provider. |
| A provider warns you at connection time that it may break without notice | §34 forbids hiding instability. A provider with reverse-engineered or undocumented provenance says so up front. |
| CloudMapped does not collect usage data | §164. No behavioural analytics by default, not even anonymous ones, and the product is fully functional for a user who never opts in to anything. |
| A capability disappears after a real failure | A capability that moved from unknown to unsupported because a genuine operation failed is recorded as such, with the evidence. Health returning to `Healthy` does not silently restore it; a successful operation of that capability does. |
| Verbose diagnostics switch themselves off | §163 requires automatic expiry. This prevents a support session from leaving a machine logging in detail indefinitely. |

---

## 7. Escalating

A support case that cannot state the four version axes cannot be diagnosed. Include:

| Include | Why |
| --- | --- |
| A diagnostics package (§162) | Carries the versions, build, SHA, channel, environment, provider and helper inventory, service status and recent redacted errors in one artefact. |
| The job identifier, or the activity-history entry | `TransferJob` identifiers are the join key across the journal, the receipts and the logs. |
| The reason CloudMapped gave | The §83 explanation is the fastest route to the cause. Quote it rather than paraphrasing it. |
| A dry-run output where the problem is a sync decision | It shows what CloudMapped intended to do, from the real planner. |
| What changed | Operating system update, CloudMapped update, network change, credential change, provider change. |
| Verbose diagnostics, only if asked | Narrowly scoped, and only after the default level has been reviewed. |

**Never send** a credential, a token, a signed URL, a private key or a passphrase. CloudMapped is designed so that these never appear in a log or a diagnostics package in the first place — if you ever find one in an exported artefact, that is a security defect and should be reported as one, through the disclosure process in the repository-root `SECURITY.md`, not attached to a support ticket.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | What do provider-specific failures actually look like? Every entry in section 5.3 beyond the health-state taxonomy is unwritable until a real provider exists, and the intended first provider's scope and terms-of-service position are unassessed with zero verified API detail. | **OG-5** | Provider-specific troubleshooting entirely, and every File Provider symptom in section 5.6 that depends on real provider behaviour. |
| 2 | Can the `Disabled Remotely` health state, remote feature denial and operator-set limits be sourced at all for version one? The intended backend supports two of §145's ten capabilities on its released branch, and the richer capabilities exist only on an unmerged branch that also moves the production hostname. | **OG-2** | Whether the `RemotePolicy` rows in sections 5.2, 5.3 and 5.4 describe a live mechanism or a compiled-default seam. The distinction matters to a user, because one of these states is nobody's to fix locally. |
| 3 | Which precedence tier supplies a numeric limit when the answer is a remote override, and what schema does it use? The only available vehicle is an unschematised metadata blob that CloudMapped alone would interpret. | **OG-3** | The last row of section 5.2 — a throttle whose tier cannot be named cannot satisfy §83. |
| 4 | Is the background Service a per-user agent or a system daemon, and what does its absence look like to a user? | **OG-4** | The background-continuation rows in section 5.10, and what "the Service is not running" means in practice. |
| 5 | What does an update failure look like, and what is the feed? | **OG-1** | The last row of section 5.10 in full. |
| 6 | What retention applies to the activity history and to logs, and can a user extend it? Section 2 depends on history still being there when a user comes to look; a ring that has already rolled over answers nothing. | — | The practical reach of steps 3 and 5 in section 2. Not settled here; it is a defaults decision with a privacy dimension. |
| 7 | Is there a machine-readable form of the §83 explanation, so that a consuming application or the CLI can render "why did this happen?" itself rather than only CloudMapped Desktop? §116 requires human and machine CLI modes, which implies there must be. | — | Whether this document's answers are reachable outside the desktop interface. Named as a design task. |
| 8 | Which of these anticipated symptoms are real? None has been observed, because nothing has shipped. This document will need rewriting against evidence once Foundation produces a running system, and the first rewrite should delete whatever never happens rather than accumulating both. | — | The honesty of the whole document over time. |
