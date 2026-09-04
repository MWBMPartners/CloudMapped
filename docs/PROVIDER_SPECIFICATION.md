# CloudMapped Provider Specification

This document is the versioned contract that every CloudMapped provider implementation must satisfy: the provider types the platform recognises, the fields a `ProviderManifest` must declare, the capability names a provider may claim, the limits it must publish, the behaviour the central rate limiter imposes on it, the honesty rules governing how its upstream API is described, the support states and health states it may occupy, and the lifecycle by which it is eventually retired. No CloudMapped provider exists yet and no provider protocol has been written; everything below is normative specification in the future voice. It uses the type vocabulary fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) §8 and redefines none of it.

---

## 1. Status, versioning and scope (§153)

### 1.1 This specification carries its own version number

§13 and §153 require the provider contract to be versioned **separately from every product and runtime version**. It is the fourth of the four independent version axes named in [`ARCHITECTURE.md`](ARCHITECTURE.md) §3.4, and it moves on its own schedule.

| | |
| --- | --- |
| **Specification version** | `0.1.0` |
| **Status** | Draft. No provider protocol, no provider implementation and no conformance suite exist. |
| **Type that carries it** | `ProviderSpecificationVersion` |
| **Declared by** | Every `ProviderManifest`, in the field `providerSpecificationVersion`. |

`1.0.0` is cut when, and only when, `MockProvider` passes the full conformance suite defined in [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) and a second independent provider has been written against the same contract. A specification with exactly one implementation has not been shown to be a specification.

### 1.2 Version semantics

Semantic versioning, applied to the contract rather than to code:

| Change | Bump | Example |
| --- | --- | --- |
| A provider that conformed to the previous version may no longer conform. | **MAJOR** | Renaming a capability; adding a required manifest field; changing the meaning of an existing limit. |
| Additive only — every previously conforming provider still conforms. | **MINOR** | A new optional capability name; a new optional manifest field; a new health state. |
| Wording, examples, clarification with no behavioural change. | **PATCH** | Rewriting a rationale paragraph. |

Compatibility rules the Runtime must enforce at provider-load time:

- A provider declaring a **MAJOR** version the Runtime does not implement must be **refused**, surfaced as health `API Incompatible`, and reported with the two version numbers in the message. It must never be loaded "best effort".
- A provider declaring a **lower MINOR** version than the Runtime implements must be **accepted**. Capability names and manifest fields added since are treated as absent, not as false — see §5.3 on the three-valued declaration rule.
- A provider declaring a **higher MINOR** version than the Runtime implements must be **accepted with unknown fields ignored**, and the Runtime must record that it did so in diagnostics. It must not guess at the meaning of a capability name it does not recognise.

### 1.3 What is in scope, and what is not

**In scope for version 1:** built-in, first-party provider implementations compiled into the CloudMapped Runtime, plus the `MockProvider` family used for testing (§152, §231).

**Explicitly not in scope for version 1 (§153):** arbitrary third-party executable plugins. CloudMapped will not load, execute or supervise a provider supplied as an external binary, script, bundle or dynamically loaded module authored outside this repository. This is a deliberate exclusion, and it is worth stating why rather than leaving it as an omission:

- A provider handles credentials and moves user data. An executable plugin surface would put both behind a trust boundary CloudMapped cannot audit.
- The subprocess constraints recorded in D-007 apply to a third-party provider binary exactly as they apply to rclone. Sandbox inheritance transfers only the parent's *static* entitlements, so every piece of dynamic access a child needs — a security-scoped bookmark, a user-selected file grant — has to be handed over explicitly, by file descriptor or by a bookmark the child resolves; that is deliberate engineering per binary, not a free consequence of inheriting. And each foreign executable would have to be signed, and any entitlement exception it needs justified against what that binary actually loads into itself — neither of which CloudMapped can do for code it did not author.
- §153 sequences built-in providers first, and there is no evidence of demand for a plugin surface.

`RcloneExecutor` is **not** a counter-example to this rule. It is a `TransferExecutor`, not a provider: it performs an operation the Runtime has already planned against a CloudMapped-owned `ProviderManifest`, it runs only in the Background Transfer Service in Direct-distribution builds (D-007), and no consumer may observe that it ran (§27). Nothing about it constitutes a third-party provider extension point.

If a plugin surface is ever added, it is a **MAJOR** bump of this specification and a separate security review, not an incremental feature.

---

## 2. What a provider is

A provider is the component that translates CloudMapped's `Endpoint`, `RemoteItem` and `TransferOperation` vocabulary into one remote storage system's native vocabulary, and translates the answers back. It is defined by a protocol in `CloudMappedCore/Providers/`; its transports live in the Runtime.

A conforming provider **must**:

1. Publish a complete, accurate `ProviderManifest` (section 4).
2. Declare only capabilities it actually implements, and fail cleanly and predictably on those it does not (section 5).
3. Publish its limits, and never silently exceed a limit it published (section 6).
4. Route every outbound request through the central rate limiter and honour its verdicts (section 7).
5. Describe its upstream API provenance honestly, including instability (section 8).
6. Report health as an observed fact, not as an aspiration (section 10).
7. Pass the conformance suite in [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) at the level its declared support state requires (section 12).

A conforming provider **must not**:

1. Hold, copy or persist secret material. Credentials are reached through a `CredentialReference` and never through a copied secret (§24, §117).
2. Own a database, a scheduler, a retry loop, a bandwidth budget or a concurrency budget of its own. Those are Runtime responsibilities and centralising them is the point of §39.
3. Report success without positive evidence from the remote system. A response the provider did not understand is not a success.
4. Present a synthesised structure as though it were provider-native — for example, fabricating nested folders on a provider that has none (§40).
5. Leak provider-specific concepts upward into Core, the endpoint model or the type vocabulary (§3).

---

## 3. Provider types (§31)

`providerType` is a closed enumeration in the manifest. It is a coarse classification that drives default expectations, terminology and preflight; it is never a substitute for the capability set, which is always authoritative.

| Type | What it covers | Notes |
| --- | --- | --- |
| `bunkr` | The Bunkr service (§40, §41). | The first intended provider. Its scope and terms-of-service position are unassessed — **OG-5**. |
| `s3Compatible` | Amazon S3 and S3-API-compatible object stores. | Bucket is the container. Multipart, ranges and provider-side copy are typically available. |
| `webDAV` | WebDAV servers. | New work for CloudMapped. The verified survey — a read-only survey of specific repositories at specific revisions — found no WebDAV implementation in any surveyed repository, so nothing supports §6's claim that a sibling application already advertises it, and there is nothing to reuse. |
| `ftp` | Plain FTP. | Unencrypted control and data channels. Must be surfaced as such in the UI. |
| `ftpsExplicit` | FTP with explicit TLS (`AUTH TLS`). | A distinct type, not a flag on `ftp`. |
| `ftpsImplicit` | FTP with implicit TLS. | A distinct type, not a flag on `ftpsExplicit`. |
| `sftp` | SFTP — the SSH File Transfer Protocol. | **SFTP is not FTP-over-SSH (§31).** They are different protocols with different wire formats, different capability profiles and different failure modes. No manifest, no code path, no UI string and no document may treat one as a variant of the other, and no provider may be registered as satisfying both. |
| `objectStorage` | Non-S3 object stores with flat keyspaces. | Containers exist; nested folders generally do not. |
| `cloudDrive` | Full consumer or business cloud drives. | Typically true hierarchy, trash, versions, share links and a delta feed. |
| `uploadOnly` | Services that accept writes but do not support enumeration or retrieval. | `download`, `deltaFeed` and often `containers` are absent. Sync is not possible; only one-way transfer is. |
| `readOnly` | Sources that can be enumerated and read but never written. | Declares no write capability at all. Must be refused as a destination at preflight, not at commit. |
| `future` | A registered type reserved for a provider not yet implemented. | Present so the enumeration can grow without a MAJOR bump. Never loadable. |
| `mock` | The test provider family (§152, §231). | Never available in a release build; see [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) section 4. |

The type list is where architectural pressure to be Bunkr-shaped is resisted (§3). `MockProvider` is built first precisely so that no part of the platform can accidentally acquire a dependency on Bunkr's behaviour (§231).

---

## 4. The provider manifest (§32)

`ProviderManifest` is the provider's static self-description. It is data, it is serialisable, it is inspectable by the user (§83), and it is the input to capability evaluation, preflight and the UI. Every field below is required unless marked optional.

| Field | Type | Rules |
| --- | --- | --- |
| `stableIdentifier` | String | Immutable for the life of the provider, including across rename and retirement. It is the key that persisted `AccountConnection`, `EndpointGrant`, `TransferReceipt` and journal rows join on, so changing it orphans user data. Lower-case reverse-DNS-free slug, for example `bunkr`, `s3`, `sftp`. Never derived from `displayName`. |
| `displayName` | String | The user-facing name. May change; nothing joins on it. Must not imply an endorsement or partnership that does not exist (§228). |
| `icon` | Asset reference | Optional. Where a provider's own mark is used, its trademark position must be cleared before shipping; a neutral generic mark is the default when it has not been. |
| `providerType` | Enum | One value from section 3. |
| `authentication` | Structure | The authentication methods the provider supports, each as a declared method (for example API key, OAuth authorisation-code flow, SSH key, username and password, signed request) plus the fields required to establish an `AccountConnection`. Carries field names, labels and validation rules — **never any secret value and never a default credential**. |
| `terminology` | Map | Provider-native vocabulary for CloudMapped concepts, so the interface can speak the provider's language. For example a top-level container is an *album* on Bunkr and a *bucket* on S3. Missing entries fall back to CloudMapped's neutral terms; the map must never be used to rename a CloudMapped concept into something it is not. |
| `capabilities` | Set | The declared `ProviderCapability` names from section 5. |
| `limits` | Structure | The published limits from section 6. |
| `retention` | Structure | What the provider does and does not guarantee about keeping data: retention window if any, inactivity or expiry policy, whether deletion is immediate or deferred, whether a trash exists and for how long. **Must not claim permanence the provider does not guarantee (§228).** Where the answer is unknown, the field says unknown; it does not default to "indefinite". |
| `supportURL` | URL | Where a user is sent for provider-side problems. |
| `implementationVersion` | SemVer | The version of *this provider implementation*. Independent of the product, runtime and specification versions. |
| `apiProvenance` | Structure | The provenance classification and its evidence — section 8. |
| `providerSpecificationVersion` | SemVer | The version of *this document* the implementation conforms to. Checked at load per section 1.2. |
| `health` | Enum | The current observed `ProviderHealth` — section 10. This is the one manifest field that is dynamic; it is observed and updated at runtime rather than authored. |
| `supportStatus` | Enum | The declared `ProviderSupportState` — section 9. |

### 4.1 Multiple accounts are a manifest-level assumption (§42)

No provider may model its account as a singleton. There is no `bunkrAccount`; there are zero or more `AccountConnection` values per provider, each with a connection UUID, the provider identifier, the remote account identity, a friendly name, a `CredentialReference`, per-connection settings and per-connection health. A provider whose implementation can only hold one account at a time does not conform, and this is checked in the conformance suite rather than left to review.

### 4.2 The manifest is not the effective answer

A capability appearing in `capabilities` means *this provider can do this*. It does not mean *this is allowed right now*. The user-facing answer is always `EffectiveCapability`, the intersection of `ProviderCapability`, `PlatformCapability`, `UserEntitlement` and `RemotePolicy` ([`ARCHITECTURE.md`](ARCHITECTURE.md) §5). Providers do not consult entitlement or policy, and must not attempt to.

---

## 5. Capabilities (§35)

### 5.1 The capability names

These twenty-four names are the complete `ProviderCapability` vocabulary at specification version `0.1.0`. Adding a name is a MINOR bump; renaming or removing one is MAJOR.

| Name | Means the provider can… | Notes |
| --- | --- | --- |
| `upload` | Write new item content. | Absence makes the provider a `readOnly` source. |
| `download` | Read item content back. | Absence makes the provider `uploadOnly`; sync is impossible without it. |
| `rename` | Change an item's name in place. | Distinct from `move`. Some providers have one and not the other. |
| `move` | Relocate an item between containers or paths. | Where absent, a move is a copy-then-delete and must be planned as one, with the delete gated on verification. |
| `delete` | Remove an item permanently. | |
| `trash` | Remove an item to a recoverable holding area. | A provider may have `trash` without `delete`, or the reverse. |
| `restore` | Return an item from trash. | Requires `trash`. |
| `containers` | Group items into top-level containers. | Buckets, albums, drives, shares. |
| `nestedFolders` | Nest containers arbitrarily. | **A provider without this must never synthesise fake hierarchy (§40).** Flat is presented as flat. |
| `versions` | Retain and address prior versions of an item. | |
| `shareLinks` | Mint a shareable URL for an item. | |
| `deltaFeed` | Return an incremental change feed from an anchor. | The efficient path for sync. Its absence forces enumeration. |
| `push` | Notify CloudMapped of remote change without polling. | Webhooks or equivalent. |
| `polling` | Be polled for change detection. | Almost universal; declared explicitly so that a provider offering neither `push` nor `polling` is visibly unsuited to sync. |
| `multipart` | Upload in independently addressed parts. | Not the same as resume, and not delta (§69). |
| `resumableUpload` | Resume an interrupted upload without restarting it. | |
| `resumableDownload` | Resume an interrupted download without restarting it. | |
| `ranges` | Serve byte ranges. | Prerequisite for `resumableDownload` in most implementations. |
| `providerSideCopy` | Copy within the provider without the bytes traversing CloudMapped. | The most preferred route (§85). |
| `providerSideIngest` | Fetch from a URL the caller supplies, server-side. | |
| `remoteChecksum` | Return a checksum computed by the provider over stored bytes. | The strongest verification evidence short of read-back (§70). |
| `chunkRepair` | Replace an individual damaged part without re-uploading the whole item. | Feeds the repair sequence (§71). |
| `quota` | Report space used and available. | |
| `retentionInformation` | Report retention or expiry state for a stored item. | Distinct from the static `retention` manifest field: this is per item, live. |

### 5.2 Naming discipline

`ProviderCapability` names are unqualified and belong to the provider. `RuntimeCapability` strings — the feature strings a runtime advertises to a consuming application, such as `provider.s3.upload` or `feature.remoteChecksum` (§15) — are a different type, derived from the effective capability set and never authored by a provider. A provider that emits a `RuntimeCapability`-shaped string is in the wrong layer.

### 5.3 Declaration is three-valued

Each capability name resolves to **supported**, **unsupported**, or **unknown**. Unknown is a real answer and must be representable:

- A capability the provider has never been able to test — because no account has exercised it, or because the upstream API documents it but the implementation has not proved it — is unknown, not supported.
- **Unknown never resolves to supported.** Preflight treats unknown as unavailable and says so. The user is told the capability is unproven rather than told it is missing, because those are different facts.
- A capability moving from unknown to unsupported after a failed real operation is a normal and expected transition, and it must be recorded in diagnostics with the evidence that caused it.

### 5.4 Undeclared capabilities must fail cleanly

Calling an undeclared capability is a programming error in the Runtime, not a runtime condition to paper over. The provider must fail immediately, with a distinguishable error, before any byte moves and before any remote state changes. It must never partially perform the operation, and it must never emulate it silently. Silent emulation is how a `move` on a provider without `move` becomes an unverified copy followed by a delete — precisely the data-loss shape §254 forbids.

---

## 6. Limits (§37)

A capability says *whether*. A limit says *how much*. Limits are carried in the manifest and resolved at runtime into `ProviderPolicy`.

| Limit | Unit | Notes |
| --- | --- | --- |
| `maximumFileSize` | Bytes | Preflight refuses an oversize item before transfer, never at commit (§40's preflight-oversize requirement). |
| `quota` | Bytes | Total and remaining where the provider reports them. Requires the `quota` capability to be live rather than static. |
| `bandwidthLimits` | Bytes per second | Provider-imposed ceilings, distinct from the user's own bandwidth policy. |
| `concurrentConnections` | Count | The maximum simultaneous connections the provider tolerates. Feeds the limiter's concurrency ceiling. |
| `apiRequestsPerSecond` | Count | Short-window request ceiling. |
| `apiRequestsPerMinute` | Count | Medium-window request ceiling. |
| `hourlyLimits`, `dailyLimits` | Count or bytes | Long-window ceilings, which behave differently from short ones: exceeding them is not recoverable by waiting seconds. |
| `transferQuotas` | Bytes per period | Egress or ingress volume ceilings. |
| `chunkLimits` | Bytes and count | Minimum part size, maximum part size, maximum part count. Determines whether a given item can be uploaded at all under `multipart`. |
| `pagination` | Count | Maximum and default page size for enumeration, and whether ordering is stable across pages. |
| `filenameLimitations` | Structure | Maximum length in bytes and in characters, forbidden characters, reserved names, case sensitivity, Unicode normalisation behaviour, and whether trailing dots or spaces survive. |
| `prohibitedTypes` | List | Content types or extensions the provider refuses. Preflight refuses them locally rather than discovering the refusal mid-transfer. |
| `retention` | Duration or policy | The per-provider retention or inactivity window, mirroring the manifest `retention` field. |
| `fairUse` | Prose plus structure | Where the provider states a fair-use position that is not expressible numerically, it is carried as text and surfaced to the user rather than silently ignored. |

### 6.1 Limit precedence (§38) — and where it is blocked

§38 gives the intended precedence:

```text
1.  live provider response          (a 429, a quota response, a Retry-After header)
2.  provider-advertised capability  (a limits endpoint the provider itself serves)
3.  remote compatibility override   (MWBM-intAppsAPI)
4.  built-in conservative fallback  (compiled into the provider)
```

Tiers 1, 2 and 4 are implementable today and this specification requires all three. **Tier 3 is open gate OG-3 and this document does not settle it.** The verified survey found that the intended backend exposes no typed numeric field for a limit override: no maximum file size, chunk size, concurrency, rate or timeout exists on its app-facing surface, and the only available vehicle is an unschematised, admin-authored metadata blob. The options, none of which is chosen here:

| Option | What it means |
| --- | --- |
| CloudMapped defines and enforces the override schema entirely client-side, over the metadata blob. | Workable, but CloudMapped owns validation with no server-side rejection of a malformed override, and the moment the blob is *interpreted* rather than *matched against a fixed schema* it becomes the command channel §147 forbids. |
| The backend grows typed limit-override fields first. | Clean, but sequenced behind **OG-2** — the relevant capabilities exist only on an unmerged branch that also moves the production hostname. |
| Version 1 ships with no tier 3 at all. | Precedence collapses to 1, 2, 4. Honest, and loses only the ability to correct a provider limit without shipping a build. |

What this specification requires regardless of the answer: **the limit-resolution seam is a single, explicit component**, so that whichever option is chosen plugs into one place, and a tier-3 value can never widen a limit beyond what tier 1 or tier 2 has actually observed.

---

## 7. Central rate limiting (§39)

### 7.1 The limiter is central, and providers do not have their own

There is exactly one rate limiter per Runtime, and every outbound provider request passes through it. It is keyed by **provider and by account connection**, because a per-provider budget shared across three accounts throttles all three when one is over its limit, and a per-account budget with no provider dimension misses a provider-wide ceiling.

A provider implementation must not contain a retry loop, a sleep, a backoff calculation or a concurrency semaphore. This is not a style preference: a provider-local retry loop cannot see the other jobs, cannot see the other accounts, cannot be paused by a circuit breaker and cannot survive a restart, so it is structurally incapable of avoiding a retry storm. The provider's only obligations are to route requests through the limiter and to translate its upstream's rate signals into the limiter's vocabulary.

### 7.2 Required behaviours

| Behaviour | Rule |
| --- | --- |
| **`Retry-After`** | Honoured absolutely, in both delta-seconds and HTTP-date forms. The limiter never retries earlier than the provider asked. Where `Retry-After` and computed backoff disagree, **the longer wait wins**. A `Retry-After` beyond a configured sanity ceiling escalates to a cooldown rather than being clamped down. |
| **Exponential backoff** | Applied per retryable failure, from a base delay to a maximum delay, with a bounded attempt count. Retryable and non-retryable classes are declared per provider and must be explicit — the house precedent is a sibling application that retries on `429`, `500`, `502`, `503` and `504` and fails fast on `401`, `403`, `404` and `409`, which is the right shape. |
| **Jitter** | **Mandatory, not optional.** Every computed delay is randomised across its full range. Deterministic backoff synchronises every waiting job onto the same instant and reconstructs the storm the backoff existed to prevent. |
| **Adaptive concurrency** | The in-flight ceiling per provider and account moves in response to observed behaviour: additive increase while requests succeed, multiplicative decrease on throttling or timeout, floored at one and capped by the manifest's `concurrentConnections`. It never exceeds a published limit, and it never rises during an open circuit. |
| **Circuit breaker** | Per provider and per account. **Closed** — normal. **Open** — a failure threshold was crossed; all requests fail fast locally without touching the network, with the reason attached. **Half-open** — after the open interval, a single probe request is admitted; success closes the circuit, failure reopens it with a longer interval. A half-open circuit admits exactly one probe, never a burst. |
| **Provider cooldown** | A provider-wide pause affecting every account on that provider, entered on a provider-wide signal such as maintenance, a global rate response, or an `API Incompatible` determination. |
| **Account cooldown** | A pause scoped to one `AccountConnection`, entered on a per-account signal such as a quota exhaustion or a per-account throttle. One account's cooldown must not stop the others. |

### 7.3 Avoiding retry storms is an explicit goal, not a side effect

§39 ends with "avoid retry storms" and this specification treats that as a requirement with testable consequences:

- **No independent retry loops anywhere.** Jobs, providers and executors do not retry; the limiter does. Every retry in the system is scheduled by one component that can see all of them.
- **Jitter is not removable.** A configuration that disables jitter is not offered.
- **Cooldowns persist across restart.** A cooldown held only in memory converts a service restart or a reboot into a synchronised burst from every queued job at once. Cooldown deadlines are journalled with the transfer state (§65).
- **Failure is coalesced.** When a provider is in cooldown or its circuit is open, queued jobs move to `waitingForPolicy` or `waitingForNetwork` and wait; they do not each independently discover the failure by making a request.
- **Startup is staggered.** After a restart, work resuming against the same provider is spread rather than released simultaneously.
- **The reason is always available.** §83 requires CloudMapped to answer "why did this happen?" for throttling and pauses specifically. Every limiter decision carries a reason — which signal, which scope, which deadline — through to the UI and to diagnostics.

The verified survey recorded a sibling application whose retry helper decrements a counter and re-runs **immediately**, with no jitter, no `Retry-After` handling and no circuit breaker. That code must not be lifted.

---

## 8. API provenance (§34)

### 8.1 The four classifications

Every provider declares how it obtained the behaviour it depends on. This classification is user-visible, not an internal note.

| Classification | Definition | Stability expectation |
| --- | --- | --- |
| `officialDocumentedAPI` | A published, versioned API the provider operator supports and documents. | Highest. Breaking changes are normally announced. |
| `officialUndocumentedAPI` | A real API endpoint the operator serves but does not document or commit to. | Moderate. May change without notice; no support recourse. |
| `reverseEngineeredWebBehaviour` | Behaviour derived from observing a web client or network traffic, with no API contract of any kind. | Low. May break at any time, including between two requests. |
| `externalExecutionEngine` | The integration is performed by an external engine such as rclone rather than by CloudMapped's own transport. | Inherits the engine's stability *and* adds the engine's own version surface. |

A provider may be mixed. Where different operations have different provenance, provenance is declared **per operation**, and the provider's headline classification is the **least stable** of them. A provider whose upload is documented and whose enumeration is reverse-engineered is a reverse-engineered provider.

### 8.2 Instability is never hidden (§34)

§34 states this in four words and it is the most consequential sentence in the section. Concretely:

- **The classification is surfaced in the interface**, wherever the provider is chosen, configured or diagnosed — not buried in an about box.
- **`reverseEngineeredWebBehaviour` and `officialUndocumentedAPI` carry a plain-language warning** at connection time stating that the integration may break without notice and that CloudMapped cannot guarantee continuity.
- **A provenance change is a user-visible event.** If an operation moves from documented to reverse-engineered, that is disclosed; it is not a silent implementation detail.
- **Provenance constrains the support state.** See section 9.2 — a reverse-engineered provider cannot be `Certified`.
- **Breakage is reported as breakage.** When a reverse-engineered path stops working, the provider enters health `API Incompatible` and says the upstream changed. It must not be reported as a network error, a user error or a transient failure.
- **Evidence is recorded.** Each provenance declaration carries source, date and a confidence level, matching the research-documentation discipline §41 requires for Bunkr specifically. A provenance claim with no evidence behind it is not a claim.

The failure mode this rule exists to prevent is a provider that appears as reliable as any other in the interface until the day it silently stops working, leaving the user to conclude that CloudMapped is broken.

---

## 9. Support states (§33)

### 9.1 The states

`supportStatus` is an **editorial, declared** classification: what MWBM commits to for this provider. It changes when a person decides it changes. It is not observed, and it is not the same thing as health.

| State | Meaning | Consequences |
| --- | --- | --- |
| `Supported` | Implemented, maintained, conformance-passing. The normal state. | Available to all users subject to entitlement and policy. |
| `Certified` | Supported, plus verified against a real provider account across a full conformance run, with results recorded. | The only state that may be presented as verified. Requires `officialDocumentedAPI` — see 9.2. |
| `Beta` | Feature-complete and conformance-passing, but with limited real-world exposure. | Surfaced as Beta at connection time. Eligible for general use with the label shown. |
| `Experimental` | Incomplete or unproven. Known gaps. | Off by default. Requires explicit opt-in. Never the default destination for anything. |
| `Community/Future` | Declared in the type enumeration but not implemented. | Not loadable. Exists so the roadmap is visible without pretending the provider exists. |
| `Degraded` | Implemented and maintained, but a known defect or upstream problem materially reduces reliability. | Warned at connection and in the transfer UI, with the specific limitation named. |
| `Temporarily Disabled` | Deliberately switched off — by MWBM policy, by an upstream outage, or pending a fix. | Existing connections are preserved; new operations are refused with a reason and an expected-return statement where one is known. |
| `Deprecated` | Still functional; will be withdrawn. | Warned, with a date where one exists and migration guidance (section 11). |
| `Read-only` | Writes are withdrawn; reads remain so data can be retrieved. | Refused as a destination at preflight. Explicitly reachable as a source. |
| `Retired` | No longer available. | Not loadable. Historical `TransferReceipt` and journal rows referencing it must remain readable (section 11.2). |

### 9.2 Rules binding support state to provenance

- **`Certified` requires `officialDocumentedAPI`.** A provider whose behaviour is undocumented or reverse-engineered cannot be certified, because there is no contract against which certification would mean anything. This ceiling is enforced at manifest-validation time, not by convention.
- **`externalExecutionEngine` caps at `Supported`.** The engine's behaviour is outside CloudMapped's change control.
- **`reverseEngineeredWebBehaviour` starts at `Experimental`** and may reach `Beta` or `Supported` on evidence, never `Certified`.

### 9.3 Support state is not health, and neither is the retirement lifecycle

Three vocabularies in this document share words — `Degraded`, `Deprecated`, `Read-only`, `Retired` all appear in more than one list — and the brief does not reconcile them. This specification reconciles them explicitly rather than leaving the ambiguity in the type system:

| Axis | Type | Nature | Who changes it |
| --- | --- | --- | --- |
| Support state (§33) | `ProviderSupportState` | Declared, editorial, slow. | A maintainer, deliberately. |
| Health (§149) | `ProviderHealth` | Observed, factual, fast. | The Runtime, from evidence, continuously. |
| Retirement stage (§178) | `ProviderRetirementStage` | An ordered progression through a subset of the support states. | A maintainer, one step at a time. |

They are three separate fields. A provider can be `supportStatus: Supported` and `health: Rate Limited` simultaneously, and that combination is normal. Collapsing any two of them into one field is forbidden.

---

## 10. Provider health (§149)

`ProviderHealth` is the **observed** state, derived from evidence and updated continuously. It is per provider, and it has a per-`AccountConnection` counterpart with the same states, because an authentication failure on one account says nothing about another.

| State | Entered when | Recovery |
| --- | --- | --- |
| `Healthy` | Operations are succeeding within expected latency and error rates. | — |
| `Degraded` | Elevated error rates, elevated latency, or partial capability failure, without total loss. | Automatic, on sustained success. |
| `Rate Limited` | The central limiter is throttling, in cooldown, or holding an open circuit for this provider or account. | Automatic, on cooldown expiry and a successful half-open probe. |
| `Authentication Required` | Credentials are missing, rejected, expired, or a token refresh failed. | User action. This state must be distinguishable from `Disabled Remotely` in the interface — one is the user's to fix, the other is not (§146). |
| `Maintenance` | The provider has announced or signalled planned unavailability. | Automatic, on the announced window ending or on success. |
| `API Incompatible` | The upstream API changed in a way this implementation cannot handle, or the manifest declares a specification MAJOR the Runtime does not implement (section 1.2). | A CloudMapped update. The message must say so, and must not be presented as a transient error. |
| `Disabled Remotely` | `RemotePolicy` has switched the provider off. | An MWBM operator action. |
| `Deprecated` | Mirrors a support state of `Deprecated` so that health-driven UI can show it without consulting two fields. | — |
| `Retired` | Mirrors a support state of `Retired`. | — |

### 10.1 Health must be evidence-based

- Health is derived from **observed** operations and explicit provider signals only. It is never inferred from an absence of activity, and never optimistically reset by a timer.
- Every transition records what caused it: the operation, the signal, the response class, the timestamp. §83 requires an answer to "why did this happen?" and an unexplained health transition cannot supply one.
- Health never silently widens capability. A provider returning to `Healthy` does not restore a capability that a real failure moved to unsupported; that requires a successful operation of that capability.

### 10.2 `Disabled Remotely` depends on an unsettled input

The `Disabled Remotely` state is sourced from `RemotePolicy`, and the verified survey found that the intended backend can carry, at best, one boolean and a short notice string per feature — it cannot express nine health states, and the richer capabilities exist only on an unmerged branch that also moves the production hostname. That is **open gate OG-2** and this document does not settle it. What this specification requires either way: `Disabled Remotely` must be **representable and testable with no server present**, sourced through the same seam as every other policy answer, and an MWBM infrastructure outage must never place a provider into it.

---

## 11. Retirement lifecycle (§178)

### 11.1 The ordered stages

Retirement is a one-way progression. A provider may pause at any stage, and may in principle be returned to `Supported` if the reason for withdrawal disappears, but stages are never skipped in the withdrawal direction.

```text
   Supported
       │   a decision to withdraw is taken; a date is set where possible
       ▼
   Deprecated              still fully functional · warned · migration guidance published
       │
       ▼
   Read-only               writes withdrawn · refused as a destination at preflight
       │                   · reads and downloads fully available
       ▼
   No New Connections      existing AccountConnections keep working
       │                   · no new AccountConnection may be created
       ▼
   Retired                 not loadable · historical records remain readable
```

`No New Connections` is a stage, not a support state — §33's list does not contain it. It is carried in `ProviderRetirementStage` and it narrows the effective capability set without changing `supportStatus` from `Read-only`.

### 11.2 Obligations at each stage

| Stage | CloudMapped must | CloudMapped must not |
| --- | --- | --- |
| `Deprecated` | Warn at connection and in the transfer UI. Publish migration guidance naming concrete destinations. State the date if one is set, or say plainly that none is set. | Degrade behaviour early to encourage migration. |
| `Read-only` | Refuse the provider as a destination during **preflight**, with the reason. Keep every read path working. Keep verification of already-stored data working. | Fail at commit time. Hide the reason behind a generic error. |
| `No New Connections` | Keep existing connections fully working at their current stage. Explain why a new connection cannot be created. | Break, expire or silently revoke existing connections. |
| `Retired` | Keep every `TransferReceipt`, journal row and history entry referencing the provider readable, with the provider shown by its `stableIdentifier` and last-known `displayName`. Tell the user what happened when they encounter such a record. | Delete user-visible history. Reuse the `stableIdentifier` for anything else, ever. |

### 11.3 Migration guidance is a deliverable, not a courtesy

§178 requires migration guidance and §179 anticipates a storage migration wizard covering shapes such as WebDAV to S3, one SFTP host to another, one Bunkr account to another, and unencrypted to encrypted. Deprecating a provider without naming where its users should go, and without stating which capabilities they will gain or lose in the move, does not satisfy §178. Guidance must state honestly where a destination cannot preserve something — share links, versions, or a retention window — rather than presenting the migration as lossless.

---

## 12. Conformance and legal obligations

### 12.1 Conformance gates the support state

A provider's support state is earned by evidence from the conformance suite, not asserted. The full suite, the required test cases and the test-provider family are specified in [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md); the binding rule here is that `Certified`, `Supported` and `Beta` each require a recorded, passing conformance run at the level that document defines, and that a provider whose conformance run has not been re-recorded after a breaking upstream change is not in the state its manifest claims.

### 12.2 Legal and honesty obligations (§228)

Binding on every provider's manifest text, warnings, documentation and interface strings:

- **Never imply permanent storage** where the provider does not guarantee it. Where retention is unknown, it is stated as unknown.
- **Never imply guaranteed third-party uptime.** CloudMapped does not control any provider's availability and must not present availability as though it did.
- **Never imply provider endorsement, partnership or affiliation** through naming, iconography or wording.
- **The provider's own terms remain controlling.** CloudMapped's interface must not contradict them or appear to override them.
- **Never circumvent a provider's protections.** §40 forbids bypassing CAPTCHA, circumventing Cloudflare, evading rate limits and evading inactivity policy. This applies to every provider, not only to Bunkr, and it is a hard constraint on how a `reverseEngineeredWebBehaviour` integration may be built. A provider implementation that requires such circumvention to function is not implemented.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Where do remote numeric limit overrides live, and who owns and validates their schema? The only vehicle available on the intended backend is an unschematised metadata blob, and interpreting it as instructions is the exact vector §147 forbids. Options are set out in section 6.1; none is chosen. | **OG-3** | Tier 3 of the limit-precedence model. Tiers 1, 2 and 4 are fully specified and unaffected. |
| 2 | Can `RemotePolicy` be sourced at all for version 1, and can it carry more than one boolean and a short notice string per provider? Nine health states cannot be transported over one bit. | **OG-2** | The `Disabled Remotely` health state and any policy-driven narrowing of a provider's capability set. The seam is specified; its backing is not. |
| 3 | Is Bunkr genuinely in scope for version 1, and has its terms-of-service and legal position been assessed against §40's prohibitions and §228's obligations? | **OG-5** | Whether the `bunkr` provider type in section 3 is ever populated, and what its `apiProvenance` classification turns out to be — most likely `reverseEngineeredWebBehaviour`, which under section 9.2 caps it below `Certified`. |
| 4 | Is `0.1.0` the right starting specification version, or should the contract remain unnumbered until the first provider protocol compiles? This document assumes the former so that the manifest field has a value to carry from the first commit. | — | Nothing structural. Recorded so the choice is visible rather than assumed. |
| 5 | Should `providerType` distinguish `s3Compatible` from Amazon S3 proper? Compatible implementations differ materially in multipart, checksum and copy behaviour, and a single type may prove too coarse for preflight. This cannot be settled without a second S3-compatible target to compare against. | — | Only the granularity of section 3; the capability set already carries the real differences. |
| 6 | What are the concrete numeric defaults for the limiter — base delay, maximum delay, attempt ceiling, circuit-breaker threshold, open interval, cooldown ceiling? This document fixes the required behaviours and deliberately does not fix the numbers, which must be derived from measured provider behaviour rather than guessed. | — | Nothing in the contract. The values are configuration within the specified shape. |
