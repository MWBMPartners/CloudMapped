# CloudMapped Capability and Limit Model

This document governs how CloudMapped decides whether an operation is permitted and how much of it is permitted: the four independent capability layers of §36 and who owns each, the algebra by which they intersect into an `EffectiveCapability`, how that result is surfaced to a consuming application so it can shape its own interface honestly (§15) and explain a refusal (§83), the separate limits model of §37, and the four-tier limit-precedence order of §38 including the tier that cannot currently be built. No CloudMapped product code exists yet; everything below is normative specification in the future voice. It uses the vocabulary fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) section 8 and expands section 5 of that document without contradicting it.

---

## 1. Why four layers and not one boolean

Four different parties can each say no to the same operation, for four unrelated reasons, and a user who is told only "unavailable" cannot act on any of them. §36 therefore requires the four questions to be kept apart, and §146 makes the sharpest of the distinctions explicit: policy answers *is this operationally available*, licence answers *does this user possess the entitlement*. Collapsing them produces support tickets nobody can diagnose, and it produces the specific failure where a user pays for something that was switched off for everyone.

The four layers are also owned by different parties on different timescales, which is the practical reason they cannot share a record:

| Layer | Question | Owner | Source of truth | Timescale |
| --- | --- | --- | --- | --- |
| `ProviderCapability` | Can this provider, at this API version, do this at all? | The provider implementation and its `ProviderManifest` (§32, §35). | Compiled into the build; may be narrowed at runtime by the connection's authorised scope. | Changes when a provider implementation or its upstream API changes. |
| `PlatformCapability` | Can this build, on this operating system, in this process do this? | The CloudMapped build and the host process. | The compiled module set, the deployment floor, the distribution channel, the sandbox status of the current process. | Changes at build and at process start; never mid-process. |
| `UserEntitlement` | Does this user or application possess the licence entitlement? | The CloudMapped Licensing Service (§140–§144). | An entitlement snapshot, cached offline (§144). | Changes on purchase, plan change, expiry or a bundled first-party grant. |
| `RemotePolicy` | Is this operationally available right now, as a matter of MWBM policy? | MWBM operations, through the remote policy client (§145–§148). | Remote policy, cached last-known-good. | Changes whenever an operator toggles a flag; must be assumed to change at any moment. |

---

## 2. Capability names

### 2.1 One registry, two name forms

Capabilities are named strings, not enumeration cases scattered across layers, because all four layers must be able to answer about the *same* name and because §15 requires a consumer to query them over a wire protocol.

| Form | Meaning | Example |
| --- | --- | --- |
| `provider.<providerId>.<operation>` | An operation against a specific provider. | `provider.s3.upload`, `provider.bunkr.delete` |
| `feature.<featureName>` | A runtime feature not scoped to one provider. | `feature.remoteChecksum`, `feature.backgroundContinuation`, `feature.serverSideCopy`, `feature.encryptedDestination`, `feature.deltaTransfer` |

Both forms are drawn from §15's examples, which the platform adopts verbatim as the naming grammar rather than inventing a second one.

### 2.2 The provider operation set (§35)

A `ProviderManifest` declares its capabilities from this closed enumeration. Adding a member is a `ProviderSpecificationVersion` change (§153), not a provider-local decision, because every provider's conformance suite is written against it (§151).

| Group | Operations (§35) |
| --- | --- |
| Content operations | upload, download, rename, move, delete, trash, restore |
| Structure | containers, nested folders |
| History and sharing | versions, share links |
| Change detection | delta feed, push, polling |
| Transfer mechanics | multipart, resumable upload, resumable download, ranges |
| Provider-side work | provider-side copy, provider-side ingest |
| Integrity | remote checksum, chunk repair |
| Accounting | quota, retention information |

Twenty-four operations, and a provider that supports none of a group says so rather than leaving the group undeclared. An undeclared capability is a denial (section 3.2), so silence and refusal must not be distinguishable by accident — the manifest is expected to be complete.

### 2.3 Entitlement names are a separate registry that maps onto this one

§141's examples — `provider.bunkr`, `provider.s3`, `feature.multipleAccounts`, `feature.multipleProviders`, `feature.advancedTransfers`, `feature.deviceSync`, `feature.encryption`, `feature.businessSecurity` — share the naming grammar but are **not** the same registry. An entitlement is generally coarser than a capability: one entitlement gates many capability names.

The mapping is explicit, versioned data in the platform, not an inference from string prefixes:

| Capability name | Gated by entitlement |
| --- | --- |
| `provider.s3.upload`, `provider.s3.download`, … | `provider.s3` |
| `provider.bunkr.*` | `provider.bunkr` |
| `feature.encryptedDestination` | `feature.encryption` |
| `feature.deltaTransfer` | none — no entitlement gates it |

A capability with no entitlement mapping is unconditionally allowed by the `UserEntitlement` layer. Deriving the entitlement name by truncating the capability name is forbidden: it happens to work for the first two rows and breaks silently for the rest.

Which entitlements exist at all, and how they group into plans, is **OG-9** and is not settled. §140 forbids hard-coding prices and §142 states that commercial policy remains a decision gate. The model above works with any grouping, which is precisely why the mapping is data.

---

## 3. The intersection

### 3.1 The algebra

```text
      ProviderCapability
    ∩ PlatformCapability
    ∩ UserEntitlement
    ∩ RemotePolicy
    ─────────────────────
    = EffectiveCapability
```

Each layer answers **per capability name**, and each answer is one of three values: **allow**, **deny**, or **unknown**. The intersection is over allows.

| Rule | Statement |
| --- | --- |
| **Deny wins** | One denial denies, regardless of what the other three say. There is no override, no priority, no administrative bypass and no debug flag that turns a denial into an allow. |
| **Unknown never widens** | An unknown is resolved to a defined value by that layer's own resolution rule (section 3.2) before the intersection is computed. It never resolves to an unbounded allow. |
| **No short-circuit** | All four layers are evaluated even after the first denial, because the user-facing explanation needs to know which layers denied and why (§83). Short-circuiting produces messages that change depending on evaluation order. |
| **Computed, never stored** | `EffectiveCapability` is derived on demand from the four inputs. It may be cached for a single evaluation pass, but any change to any input invalidates the cache, and it is never the primary record of anything. |
| **Per capability name, never global** | There is no global "CloudMapped is enabled" answer. A provider may be denied while a feature is allowed, and one connection may be denied while another on the same provider is allowed. |

### 3.2 How each layer resolves an unknown

This table is the safety-critical part of the model, because it is where an outage decides what happens.

| Layer | Unknown resolves to | Why |
| --- | --- | --- |
| `ProviderCapability` | **Deny.** | The manifest is compiled in and complete by construction. An unlisted capability is one the provider does not offer, and attempting it would fail at the provider anyway — later, more expensively, and possibly half-way through a write. |
| `PlatformCapability` | **Deny.** | Knowable at build and process start with no I/O. A module that is not compiled in cannot be discovered at runtime; `RcloneExecutor` compiled out is denial, not uncertainty (D-007). |
| `UserEntitlement` | **Last-known-good snapshot, then the build's compiled default.** | §144: a temporary licensing outage must not make already-authorised storage inaccessible. The snapshot is validated and cached; if there is no snapshot at all, the compiled default for an unlicensed installation applies. |
| `RemotePolicy` | **Last-known-good sticky cache, then compiled defaults.** | §148: an MWBM infrastructure outage must not randomly break safe existing operations. Never an unbounded allow, and never a hard stop that a network failure can trigger. |

The `RemotePolicy` client's shape is fixed by house precedent that already exists and works: in-memory, then a sticky on-disk cache with a checksum companion written atomically, then compiled defaults — **with no time-to-live**, because an expiring cache turns a deliberate kill switch into a timer. It fails open on a missing key, fails silently on a fetch error, and applies a sanity floor that forces a small set of ungateable keys back on so that a hostile or corrupt payload cannot make the fleet simultaneously blind and un-patchable. CloudMapped adopts that design, and adopts none of that client's assumptions about what its server actually returns (section 6).

### 3.3 What `RemotePolicy` may and may not do (§147)

`RemotePolicy` is the only layer sourced from outside the machine, and §147 draws its boundary in terms of what it must never be able to cause: deleting local user data, extracting passwords, exporting encryption keys, or running arbitrary shell commands.

The architectural form of that rule:

> **Remote policy is data that is matched against a fixed schema. It is never instructions that are interpreted.**

Permitted: deny a capability name; narrow a numeric limit within a schema CloudMapped defines and bounds; carry a human-readable notice string; declare a minimum version. Forbidden without exception: anything that names a local path, anything that selects code to run, anything that supplies a URL CloudMapped will fetch and act on, anything whose effect depends on parsing free-form structure, and any field whose meaning is "do what this says". A payload that CloudMapped *interprets* rather than *matches* has become the command channel §147 forbids, whatever it is called in the schema. This is the crux of section 6.

---

## 4. Surfacing the result

### 4.1 Capability negotiation (§15)

Protocol compatibility alone is insufficient (§14, §15). Before a consumer builds its interface, it queries the runtime for `RuntimeCapability` strings and enables or disables its own user experience from the answers.

`RuntimeCapability` is the projection of `EffectiveCapability` onto the integration protocol. Three properties make it usable:

- **Answers are computed for the calling `ClientApplication`**, in its granted scopes, against the endpoints it can reach. Two applications on one machine can legitimately get different answers for the same name, and neither is wrong.
- **Absence means denial.** A consumer that does not recognise a name treats it as absent; a runtime that does not know a name answers absent. There is no third state on the wire, because a consumer cannot render "maybe".
- **Answers are re-queried, not cached across sessions.** The runtime signals when policy or entitlement inputs change, and a consumer that has cached an answer refreshes it. A consumer that ignores the signal is stale rather than broken, because the runtime enforces the real answer at submission time regardless.

The enforcement point is the runtime, always. A consumer's disabled control is a courtesy to the user, not a security boundary — preflight (§64) re-evaluates `EffectiveCapability` before any bytes move, and a job submitted for a capability the consumer thinks it has is refused there.

### 4.2 How a host application uses this

| Consumer situation | Correct behaviour |
| --- | --- |
| The capability is allowed. | Show the control and let it work. |
| The capability is denied by `ProviderCapability` or `PlatformCapability`. | Do not show the control for that provider or in that context at all. Offering "upload to a read-only provider" and then failing is worse than not offering it. |
| The capability is denied by `UserEntitlement`. | Show the control with an honest, actionable explanation of what would grant it. Never show it as a generic error. |
| The capability is denied by `RemotePolicy`. | Show it as temporarily unavailable, with the notice string if one was supplied. Never present a policy denial as a payment prompt. |
| The runtime is older than the consumer and does not know the name. | Treat as absent and degrade. §9 requires an incompatible or missing shared service to degrade the consumer to its bundled runtime rather than break it. |

The rule underneath all five rows is the one already stated in [`ARCHITECTURE.md`](ARCHITECTURE.md) section 5.2: a control the effective set does not permit is not shown disabled with a shrug — it carries the reason from the layer that denied it.

### 4.3 Explainability (§83)

§83 requires CloudMapped to answer *why did this happen?* for feature denial among other cases. The mechanism is that the evaluation retains, for each denied capability name, every layer that denied it and the reason each gave.

Presentation is deterministic: where more than one layer denies, the primary message is taken in the fixed order **`ProviderCapability` → `PlatformCapability` → `UserEntitlement` → `RemotePolicy`**, which runs from the most permanent cause to the most transient one. Every denial remains available in diagnostics, so a support case sees all four answers rather than only the first.

The one place this ordering is arguably wrong is a capability that is both unentitled and remotely disabled, where the user would be shown a purchase path for something currently switched off for everyone. That is a user-experience judgement rather than a model constraint, and it is named in the open questions rather than quietly decided here.

---

## 5. Limits (§37)

### 5.1 Capabilities and limits are different questions

A capability says **whether**; a limit says **how much**. They are modelled separately because they have different sources, different freshness, different failure modes and different owners. `ProviderPolicy` carries the limits for one provider, resolved through the precedence model in section 6.

§37's limit set:

| Group | Limits |
| --- | --- |
| Size and space | maximum file size, quota, chunk limits |
| Throughput | bandwidth limits, transfer quotas |
| Concurrency | concurrent connections |
| Request rate | API requests per second, API requests per minute, hourly and daily limits |
| Protocol shape | pagination |
| Content rules | filename limitations, prohibited types |
| Terms | retention, fair use |

### 5.2 Every limit value carries its provenance

A resolved limit is never a bare number. It carries which tier supplied it, when it was observed, and how long it may be trusted, because otherwise the precedence model cannot be reasoned about and §83 cannot explain a throttle.

| Attribute | Purpose |
| --- | --- |
| `value` | The number, or the rule for content limits. |
| `tier` | Which of section 6's four tiers supplied it. |
| `observedAt` | When it was learned. |
| `scope` | Provider-wide, per connection, or per endpoint. Rate limits and quotas are usually per connection; maximum file size is usually provider-wide. |
| `confidence` | Whether it was stated by the provider, inferred from an error, or assumed. |

Limits are scoped per `AccountConnection` wherever the provider scopes them per account. A model that keys limits by provider alone will throttle one account because a different account hit a ceiling — which is the same class of error as a singleton account model (see [`ENDPOINTS.md`](ENDPOINTS.md) section 3).

### 5.3 Limits feed the rate limiter (§39)

Resolved limits are the input to the central provider- and account-aware limiter, which owns `Retry-After` handling, exponential backoff, jitter, adaptive concurrency, the circuit breaker, and provider and account cooldowns, with the explicit goal of avoiding retry storms. The limiter is a consumer of this model, not a second copy of it: it never invents a ceiling of its own, and a ceiling it learns from a live response is fed back as a tier-1 observation rather than kept privately.

---

## 6. Limit precedence (§38)

### 6.1 The order

§38 gives four tiers, highest first:

| Tier | Source | Owner | Trust | Freshness | Failure mode |
| --- | --- | --- | --- | --- | --- |
| **1** | **Live provider response** — a `Retry-After` header, a quota response, an error that states the actual maximum, a capability document fetched now. | The provider, right now. | Highest. It is the authority on its own limits and it is answering about this account. | Expires. A live observation has a defined validity window after which the tier falls through. | Absent when offline, or when the provider simply does not say. |
| **2** | **Provider-advertised current capability** — the `ProviderManifest`'s declared limits and any limits endpoint the provider publishes. | The provider implementation in this build. | High, but static and possibly stale relative to the provider's real behaviour. | As fresh as the build, or as the provider's own published document. | Wrong when a provider changes limits without changing its documentation. |
| **3** | **MWBM-intAppsAPI compatibility override.** | MWBM operations. | The subject of **OG-3** — see section 6.3. | Whatever the policy cache holds; sticky, no time-to-live. | Not currently constructible. |
| **4** | **Built-in conservative fallback.** | CloudMapped, compiled in. | Lowest, but always present and always safe. | Never stale, because it never claims to be current. | Slower than necessary, which is the correct way to be wrong. |

### 6.2 Rules for resolving

- **Precedence is applied per limit field, not per source.** A live response that states only a retry delay does not displace the manifest's maximum file size. Each field is resolved independently, and a tier that is silent on a field is skipped for that field.
- **Every field always resolves.** Tier 4 is complete: there is a conservative fallback for every limit in §37, so resolution never returns "unknown" and no caller ever has to invent a number.
- **Falling through is normal, not an error.** Tier 1 being absent is the common case and produces no warning.
- **A resolved limit is explainable.** §83 requires that a throttle can be traced to the tier and observation that caused it.
- **Conservative means conservative.** Where two tiers of equal precedence disagree — for example two live observations within the validity window — the smaller ceiling wins. Data safety is not traded for throughput.

### 6.3 Tier 3 cannot currently be built — OPEN GATE OG-3

**This gate is not settled by this document and must not be settled by any implementation that cites it.**

**What tier 3 needs.** Typed, bounded numeric fields on the policy surface: maximum file size, chunk size, concurrency, request rate, timeout — per provider, versioned, and validated by the server that publishes them.

**What exists.** The verified survey of MWBM-intAppsAPI found that its released branch supports two of §145's ten listed capabilities, and that **no numeric limit field of any kind exists on the app-facing surface**. There is no maximum file size, no chunk size, no concurrency, no rate and no timeout field, no schema for one, no endpoint for one, and no storage for one. The only vehicle is `metadata_json`, an unschema'd, admin-authored blob attached to a feature flag, which the sibling Swift client models as a fully type-erased JSON value. Response signing, conditional polling and staged rollout exist only on an unmerged 64-commit branch with no open pull request, which also moves the production hostname; and even on that branch the signing is symmetric HMAC keyed with a secret that ships inside the binary, so it authenticates the channel and not the policy author.

**Why that is not merely inconvenient.** Building tier 3 on that blob means CloudMapped invents the entire schema, enforces it client-side, and receives no server-side rejection of a malformed override. More seriously: **the moment CloudMapped interprets that blob as instructions rather than matching it against a fixed schema, it becomes the command channel §147 forbids.** The distinction is not rhetorical. A blob whose fields are matched against a compiled schema with hard numeric bounds is data. A blob whose structure decides what CloudMapped does is a remote instruction set delivered over an unauthenticated-in-practice channel — which is the exact vector §147 exists to prevent, and it would arrive through the layer that is hardest to audit after the fact.

**The options, none of which is chosen here.**

| Option | What it means | What it costs |
| --- | --- | --- |
| **A. Ship without tier 3.** | Version one resolves limits from tiers 1, 2 and 4 only. The seam exists and returns "no override". | MWBM cannot correct a provider's limits remotely; a bad provider limit needs a client release. |
| **B. Strict client-side schema over the existing blob.** | A versioned envelope inside `metadata_json`, matched against a compiled schema with hard numeric bounds, rejected wholesale on any parse or bounds failure, permitted to **narrow only** and never to widen. | CloudMapped owns and enforces a schema its server does not know about; nothing stops a malformed override being published; it remains unauthenticated as to authorship. |
| **C. Add typed limit fields to MWBM-intAppsAPI first.** | Tier 3 waits for real columns, a real endpoint and real server-side validation. | Couples this gate to **OG-2** — the required capabilities live on an unmerged branch that also moves the production hostname — and to that repository's release timeline. |
| **D. Require an authenticated policy envelope.** | An asymmetric signature over a versioned limit envelope, so the policy author is verifiable, satisfying §148's word "validated". | Not currently satisfiable and not planned anywhere; symmetric HMAC with an in-binary key does not meet it. Also gated by **OG-2**. |

**What holds regardless of the answer.** The limit-resolution seam is a single, named component with one entry point, so that whichever option is taken plugs into one place and can be replaced without touching the rate limiter, the preflight check, the transfer engine or any consumer. Tier 3 returning "no override" must be a fully supported, tested, shipping state — not a stub.

### 6.4 The tension in §38's ordering, stated honestly

§38 places the compatibility override at tier 3, **below** the provider's own advertised capability. That ordering is safe, and it also means an override cannot correct a provider that advertises a wrong value — which is a large part of what a "compatibility override" would normally be for. The override can only fill a gap that tiers 1 and 2 leave.

This is a real tension in the brief rather than an error in it, and resolving it is part of OG-3 rather than a separate decision. Option B above names one way out — permitting tier 3 to narrow any tier while never widening any — which preserves the safety property that motivates §38's ordering while making the tier useful. That is described as an option, not adopted.

---

## 7. Provider health is not a capability

§149 defines nine provider health states: healthy, degraded, rate limited, authentication required, maintenance, API incompatible, disabled remotely, deprecated, retired. Health is an *observed condition of a connection*, recorded per `AccountConnection`; capability is a *statement about what is permitted*. They are related — a connection in `authenticationRequired` cannot satisfy any capability that needs authentication — but they are not the same record, they change on different timescales, and they produce different user-facing messages.

The one state that crosses the boundary is `disabledRemotely`, which is a `RemotePolicy` denial expressed as health. Carrying it faithfully is constrained by the same backend reality as OG-3: the survey found that a feature flag is one bit, and even on the unmerged branch the richest available answer is a boolean plus a notice string of bounded length. Nine states cannot be carried over one bit. This is an input to **OG-2** and is not resolved here; the model must be able to represent all nine locally whether or not the remote can currently express them.

Provider support states (§33) — supported, certified, beta, experimental, community, degraded, temporarily disabled, deprecated, read-only, retired — are a third, separate axis: they describe the maturity of a CloudMapped *implementation*, are declared in the `ProviderManifest`, and must be shown honestly alongside API provenance (§34) rather than hidden.

---

## 8. Worked example

A host application asks whether it may show a "Store encrypted copy in the archive" control for an S3 connection, on a directly distributed macOS build, for a user on an unknown licensing state, while MWBM has an active policy notice.

| Layer | Answer for `feature.encryptedDestination` | Reason |
| --- | --- | --- |
| `ProviderCapability` | Allow | Encryption is a transform in the pipeline (§93, §98), not a provider feature, so the provider does not constrain it. The provider is consulted for `provider.s3.upload`, which it allows. |
| `PlatformCapability` | Allow | The transforms module is compiled into this build and the process may perform it. |
| `UserEntitlement` | Unknown → last-known-good snapshot → allow | §144: a licensing outage must not make already-authorised storage inaccessible. The cached snapshot grants `feature.encryption`. |
| `RemotePolicy` | Allow, with a notice | The policy cache holds no denial for this name. The notice string is surfaced but does not deny. |
| **`EffectiveCapability`** | **Allow** | The control is shown and works. |

Change one input — the entitlement snapshot does not grant `feature.encryption` and no cached grant exists — and the result is a denial from `UserEntitlement` alone. The consumer shows the control with an explanation of what would grant it, and does not present it as an error or as a provider fault. Change a different input — MWBM disables the capability by policy — and the same control is shown as temporarily unavailable with the notice string, and never as a purchase prompt. The two states are distinguishable at every point in the stack, which is what §146 is for.

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | Where do numeric limit overrides live, who owns their schema, and is a client-enforced schema over an unschema'd blob acceptable given §147? Four options are set out in section 6.3 and none is chosen. | **OG-3** | Tier 3 of the limit-precedence model. Tiers 1, 2 and 4 are fully specified and can be built now. |
| 2 | Can the `RemotePolicy` layer be sourced at all for version one, and does §148's "validated" mean symmetric HMAC or an asymmetric signature over a versioned envelope that nobody has planned? The intended backend supports two of §145's ten capabilities on its released branch; the rest exist only on an unmerged branch that also moves the production hostname. | **OG-2** | One of the four layers, the fidelity of §149's health states in section 7, and options C and D of OG-3. The seam is specified; its implementation is not. |
| 3 | Which entitlements exist, and how do they group into plans? §140 forbids hard-coding prices; §142 states commercial policy remains a decision gate. | **OG-9** | The contents of section 2.3's mapping table, not its shape. The `UserEntitlement` layer is buildable against a placeholder registry. |
| 4 | When a capability is denied by both `UserEntitlement` and `RemotePolicy`, which message does the user see first? Section 4.3 orders by permanence, which shows a purchase path for something currently switched off for everyone. | — | A user-experience decision only. The model records all four answers regardless, so the ordering can change without a data change. |
| 5 | How long is a tier-1 live observation valid before it falls through to tier 2? Section 6.1 requires a validity window and does not set one, and the right answer is probably per limit kind — a `Retry-After` is authoritative for seconds, a quota response for hours. | — | The freshness half of tier 1. Needs measurement against real providers rather than a guess. |
| 6 | How long may a `UserEntitlement` last-known-good snapshot be honoured before it is treated as expired? §144 requires that a temporary outage not lock a user out, and does not define "temporary". | — | Section 3.2's resolution rule for the entitlement layer. Also a commercial question, so partly downstream of **OG-9**. |
| 7 | Who governs the capability-name registry, and how does adding a name interact with `ProviderSpecificationVersion` and the negotiated `IntegrationProtocolVersion`? A name that one side knows and the other does not must degrade predictably (§14, §153). | — | The process around section 2, not its content. Absence-means-denial (section 4.1) makes the runtime behaviour safe in the meantime. |
| 8 | Which capability names are ungateable — the set that a hostile or corrupt policy payload can never switch off? The house precedent forces a small set back on so the fleet cannot be made blind and un-patchable at once; CloudMapped's equivalent set is not chosen here, and it must be small enough to be defensible. | — | A safety property of the `RemotePolicy` client in section 3.2. Should be decided alongside **OG-2**. |
