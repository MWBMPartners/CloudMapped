# CloudMapped Integration SDK

This document governs the reusable integration surface: what the CloudMapped Integration SDK is, which repository it lives in and why, the four independent version numbers it must keep apart, how a consumer negotiates a protocol version and then a capability set, how a consuming application proves who it is, what a consuming application is permitted to do once it has, what durable evidence a completed job produces, and how the SDK reaches consumers written in languages other than Swift. No SDK code exists yet, and everything below is normative specification in the future voice describing nothing that has been built. It is written against [`ARCHITECTURE.md`](ARCHITECTURE.md) and uses that document's type vocabulary without redefining it; where a rule about endpoints, grants or credentials is stated more fully in [`ENDPOINTS.md`](ENDPOINTS.md), or a rule about capability evaluation in [`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md), this document cites rather than restates. How a specific first-party application consumes all of this is [`FIRST_PARTY_INTEGRATION.md`](FIRST_PARTY_INTEGRATION.md).

---

## 1. What the SDK is

The CloudMapped Integration SDK is the stable, versioned surface a consuming application links against. Per [`ARCHITECTURE.md`](ARCHITECTURE.md) section 2.2 it may depend on Core, on the Runtime and on the integration protocol; it must contain no provider transport of its own, no credential material, and no behaviour that varies by resolution mode.

| The SDK **is** | The SDK **is not** |
| --- | --- |
| One logical API that resolves to either an in-process bundled Runtime (Mode A) or a shared service over authenticated IPC (Mode B), with the caller's business logic unable to tell which (§8). | A second implementation of the Runtime, a provider transport, a credential store, or a place where "if we are in Mode B" branches accumulate. |
| The versioned wire contract — `IntegrationProtocolVersion`, the message shapes, the capability grammar, the error taxonomy — plus the client that speaks it. | The transport itself. XPC, a Unix-domain socket or an in-process call are transports beneath one contract, not three contracts. |
| The home of the Meedya connector, per decision **D-003**. | A place where Core or Runtime may acquire knowledge of the Meedya product family. The arrow only points one way (§207, section 2). |
| The thing a host application ships in order to advertise a storage feature it can deliver alone (§6, §9). | A runtime dependency that must be found on the machine before the host application's advertised feature works. |

**Capability differences between modes are declared, never branched.** Mode B can offer background continuation that Mode A cannot (§7, §19). That difference reaches the consumer as a `RuntimeCapability` answer — `feature.backgroundContinuation` present or absent — and the consumer shapes its interface from the answer (§15). It must never reach the consumer as a second API, a mode enumeration the caller inspects, or a semantic difference in what a submitted `TransferIntent` means. The set of things a consumer can *do* narrows; the meaning of what it does never changes.

---

## 2. Where the SDK lives, and why (D-003, §207)

### 2.1 The decision

Decision **D-003** places the SDK, including the Meedya connector, in **this repository**, at `Sources/CloudMappedIntegrationSDK/` per [`ARCHITECTURE.md`](ARCHITECTURE.md) section 7.2 and §229's `IntegrationSDK/`. It is not a `meedya-cloudmapped` crate inside MeedyaSuite-core, which is what §16 proposed.

### 2.2 The dependency direction that forces it (§207)

§207 states the permitted direction and it is the whole argument:

```text
        Meedya Applications
                 │  depends on
                 ▼
      MeedyaSuite-core Connector
                 │  depends on
                 ▼
        Integration Contract          ← the SDK is this
                 │  depends on
                 ▼
       CloudMapped Technology
```

The Integration Contract sits *below* the connector and *above* CloudMapped Technology. A connector placed inside MeedyaSuite-core, where both real Meedya consumers already depend on that workspace, makes MeedyaSuite-core the shared dependency through which CloudMapped storage functionality is reached — which is the inversion §207 names explicitly and forbids for core storage functionality. Owning the contract in CloudMapped's own repository is the only placement in which the arrow points the way §207 requires.

The mechanical consequence, restated from [`ARCHITECTURE.md`](ARCHITECTURE.md) section 2.3 because it is this document's rule to enforce: no file under Core or Runtime may import, name, special-case or branch on anything from the Meedya product family. A grep of those two module trees for Meedya-family identifiers must return nothing, and that check belongs in CI. The connector knows about CloudMapped; CloudMapped does not know about the connector.

### 2.3 Why §16's placement was rejected

The reasons come from the verified survey of that repository, not from preference. Four are decisive on their own.

| Reason | Detail |
| --- | --- |
| **It breaks three of that workspace's own written principles.** | Principle 2 — *"results only, not side effects — crates return data; consumers handle I/O"* — is contradicted by every item on §16's responsibility list: service and runtime discovery, the integration protocol, job submission, job status, transfer receipts and endpoint selection are each an I/O side effect against a live service. Principle 4 — *"no app-specific logic"* in core crates — is contradicted by a crate whose entire subject is one sibling product. And that workspace's own "what NOT to assume" guidance, *"don't add features beyond what the task requires"*, is contradicted by adding a storage-integration surface to a media-metadata workspace. |
| **It would be the first crate named after a sibling product.** | All nine crates there follow `meedya-<capability-domain>`. `meedya-cloudmapped` would be the first named for a product rather than a domain, and the naming convention exists precisely to stop that. |
| **It enters both real consumers' dependency graphs whether used or not.** | Both consumers pin that workspace with `features = ["full"]`. A connector crate therefore arrives in both graphs by default, and every CloudMapped change requires manual revision bumps in two repositories that may not want it. |
| **It reaches no Swift application.** | The Swift bindings in that workspace are two placeholder READMEs, and its own API documentation states plainly that MeedyaConverter cannot currently consume the workspace. There is also no publishing or release process there — only branch snapshots. A connector placed there would be unreachable from the one first-party application that actually ships cloud upload today. |

### 2.4 What survives of §16

§16's *exclusion* half is correct, self-consistent, and retained without change: MeedyaSuite-core must not contain independent implementations of S3, FTP, SFTP, WebDAV, Bunkr, CloudMapped routing, CloudMapped rate limiting or CloudMapped verification. It is §16's *responsibility* list, not its exclusion list, that breaks the rules.

If MeedyaSuite-core is ever touched for CloudMapped's benefit, it is limited to **pure data types with no I/O**, added under that repository's documented new-crate procedure, with an issue opened there first. That is a narrow, reviewable exception and not a re-opening of D-003.

### 2.5 What D-003 does not settle

D-003 settles *which repository* the connector lives in. It does not settle *which language it is written in*, nor how a Rust consumer reaches a Swift-implemented Runtime. §16 assumed an idiomatic Rust API; [`ARCHITECTURE.md`](ARCHITECTURE.md) section 7.2 places `Connectors/Meedya/` inside a Swift module tree. Those two are not the same thing, and reconciling them is downstream of §17 (section 8 below) rather than of D-003. This document does not choose.

---

## 3. Four independent version numbers (§13)

### 3.1 The four axes

§13 requires four version concepts and states they should not be unnecessarily coupled. They are separate numbers with separate owners, separate cadences and separate compatibility rules.

| Axis | Type | Form | Answers | Bumped by | Read by |
| --- | --- | --- | --- | --- | --- |
| **CloudMapped Product Version** | — | SemVer | Which release of a shipping product this is, for example CloudMapped Desktop. | A product release. | Users, support, the updater. |
| **CloudMapped Runtime Version** | — | SemVer | Which build of the embedded or hosted runtime is executing. | A runtime release. | Diagnostics, receipts, compatibility testing (§127). |
| **Integration Protocol Version** | `IntegrationProtocolVersion` | A single monotonically increasing integer, `v1`, `v2`, `v3` … | Which wire contract a consumer and a runtime have agreed to speak. | A change to the wire contract. | The negotiation handshake (section 4). |
| **Provider Specification Version** | `ProviderSpecificationVersion` | SemVer | Which provider contract a `ProviderManifest` conforms to (§32, §153). | A change to the provider contract, governed by [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 1. | Provider load-time compatibility checking. |

§13's own worked example, which this document adopts as the illustration of the point:

```text
CloudMapped Desktop        2.4.0     ← product
Runtime                    2.6.1     ← runtime
Integration Protocol       v5        ← wire contract
Provider Specification     v3        ← provider contract
```

The protocol axis is deliberately **not** SemVer. §13 and §14 both write it as a bare version token, negotiation is over a range of integers, and there is no meaningful "patch" to a wire contract that two independent implementations must agree on byte for byte. A change that any conforming peer could observe is a new integer; a change no peer can observe is not a version change at all.

### 3.2 Why they must not be coupled

Coupling any two of these produces a specific, predictable failure. Each row below is a reason the separation is load-bearing rather than tidy.

| If coupled | The failure it causes |
| --- | --- |
| **Product ↔ Runtime** | CloudMapped Desktop could not ship a user-interface fix without asserting a new runtime, and the runtime could not ship a transfer correctness fix without a product release. Worse, a host application embedding the runtime (Mode A) would appear to be running "CloudMapped Desktop 2.4.0" when no desktop product is installed at all, which is a lie in every diagnostic and every support conversation. |
| **Runtime ↔ Protocol** | Every runtime release would break every consumer, because a new runtime version would imply a new protocol version. This is exactly what §14 forbids: *"do not require every MWBM application to release simultaneously whenever CloudMapped evolves."* Most runtime releases change nothing a consumer can observe and must therefore leave the protocol number untouched. |
| **Protocol ↔ Provider Specification** | Adding a provider capability name would force a wire-contract bump, so every consumer would have to be re-released to gain a provider it does not use. Conversely a protocol change would invalidate every provider manifest in the tree. The two contracts have different audiences — consumers and providers — and neither audience should be disturbed by the other's changes. |
| **Product ↔ Protocol** | A consumer would have to reason about which desktop product version is installed in order to know what it can say on the wire. §9 already forbids the shared service being a hard dependency; making the protocol answer depend on a product version reintroduces that dependency through the back door. |

### 3.3 Rules

- **Every axis is reported independently in diagnostics and in a `TransferReceipt`.** A support case that cannot state all four numbers cannot be diagnosed.
- **A consumer pins none of them.** It declares a *supported protocol range* (section 4) and queries capabilities (section 5). It never checks a runtime version number to decide what it may do; that is capability sniffing by proxy and it goes stale the moment a capability is backported or withdrawn by policy.
- **The runtime version may be *reported* but is never *negotiated*.** Negotiation happens on the protocol axis alone.
- **A protocol version, once published to a shipped consumer, is supported until deliberately retired**, and retirement is announced through the compatibility matrix in §127 before the floor moves.

---

## 4. Protocol negotiation (§14)

### 4.1 The model

Each side declares a contiguous inclusive range of protocol versions it can speak. The negotiated version is the **highest integer present in both ranges**. Highest rather than lowest, because the higher version is by construction the one both sides were built and tested most recently against; a floor-seeking rule would strand improvements indefinitely.

### 4.2 The worked example (§14)

§14's example, worked through in full:

```text
  Consumer  (MeedyaConverter)          supports protocol   3, 4, 5
  Runtime   (installed CloudMapped Agent)  supports        4, 5, 6

  Intersection                                             4, 5
  Negotiated                                               v5
```

The consumer proceeds on v5. It does not need to know that the runtime could also have spoken v6, and the runtime does not need to know that the consumer could also have spoken v3. Both sides then behave exactly as the v5 contract specifies — a runtime speaking v5 to an older consumer must not leak v6 message shapes, fields or error codes into the conversation, because a consumer that only knows v5 has no defined behaviour for them.

Two further cases must be specified, because they are the ones that actually happen in the field:

| Case | Ranges | Outcome |
| --- | --- | --- |
| **No overlap, runtime too old** | Consumer 4–6, runtime 1–2. | Negotiation fails cleanly with a typed refusal naming both ranges. The consumer then follows the §126 sequence — attempt a safe service update, otherwise use its bundled runtime, and explain which enhanced background features are unavailable. It must not fail the advertised feature. See [`FIRST_PARTY_INTEGRATION.md`](FIRST_PARTY_INTEGRATION.md) section 9. |
| **No overlap, consumer too old** | Consumer 1–2, runtime 4–6. | The same clean refusal. The runtime does not attempt to emulate a retired protocol version, and the consumer falls back to its bundled runtime. A very old consumer degrading to its own embedded runtime is the designed behaviour, not an error. |

### 4.3 Rules

- **Negotiation happens once, before anything else in the session**, and its result is fixed for the life of that connection. A version that could change mid-session would make every message's meaning ambiguous.
- **Negotiation and authentication are one exchange, and identity is settled first.** The opening message carries both the consumer's supported range and its `ClientApplication` claim (section 6). The runtime authenticates the claim before it answers with a negotiated version, so that an unauthenticated caller learns nothing about what the runtime can do. A caller whose identity cannot be established is refused without a version answer.
- **Failure is typed, not generic.** A refusal states which ranges were offered on both sides. "Could not connect" is not an acceptable outcome, because it is indistinguishable from a stopped service and the consumer's correct response differs between the two.
- **Ranges are contiguous.** A runtime that supports v4 and v6 but not v5 is not expressible, and must not be built; a gap in the middle of a range is a compatibility matrix nobody can test (§127).
- **Protocol compatibility is necessary and not sufficient.** A successfully negotiated v5 says the two sides can speak; it says nothing about what the runtime can *do*. That is section 5.

---

## 5. Capability negotiation (§15)

### 5.1 Why a second step exists

§15 is explicit: *"protocol compatibility alone is not enough."* Two runtimes speaking the same protocol version can differ in every way that matters to a consumer's interface — one may have the S3 module compiled in and the other may not (§10), one may be entitled to encryption and the other not (§140–§144), one may have a provider disabled by policy at this moment (§145–§148), and only a long-lived background service can offer continuation after the host exits (§7, §19).

So after negotiating a version, a consumer queries `RuntimeCapability` strings and enables or disables its own user experience from the answers.

### 5.2 The capability keys

§15's examples are adopted verbatim as the naming grammar rather than replaced with a second vocabulary:

```text
provider.s3.upload
provider.sftp.upload
feature.remoteChecksum
feature.backgroundContinuation
feature.serverSideCopy
feature.encryptedDestination
feature.deltaTransfer
```

The two name forms — `provider.<providerId>.<operation>` and `feature.<featureName>` — and the closed operation set behind the first form are specified in [`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md) section 2 and are not restated here. What belongs in this document is what happens on the wire.

### 5.3 Rules on the wire

| Rule | Consequence |
| --- | --- |
| **`RuntimeCapability` is the projection of `EffectiveCapability` onto the protocol.** | The answer is already the intersection of provider, platform, entitlement and policy ([`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md) section 3). The consumer never sees the four layers, only the result and — where denied — the reason from the layer that denied it (§83). |
| **Answers are computed for the calling `ClientApplication`**, in its granted scopes, against the endpoints it can reach. | Two applications on one machine can legitimately receive different answers for the same key. A consumer must never cache an answer on behalf of another application, and a runtime must never compute one globally. |
| **Absence means denial.** | A runtime that does not recognise a key answers absent. A consumer that does not recognise a key treats it as absent. There is no third state on the wire, because a consumer cannot render "maybe". |
| **A consumer asks for the keys it needs, and tolerates unknown keys in the answer.** | Forward compatibility within a protocol version comes from this rule alone. A consumer that fails on an unrecognised key cannot outlive one runtime release. |
| **Answers are re-queried on signal, not cached across sessions.** | The runtime signals when policy or entitlement inputs change. A consumer that ignores the signal is stale rather than broken, because of the next rule. |
| **The enforcement point is always the runtime.** | A consumer's hidden or disabled control is a courtesy to the user, not a security boundary. Preflight (§64) re-evaluates `EffectiveCapability` before any bytes move, and a job submitted for a capability the consumer believed it had is refused there with a typed reason. |

### 5.4 What a consumer does with the answers

The mapping from a denial to correct consumer behaviour is specified once, in [`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md) section 4.2, and this document does not fork it. The single rule worth repeating, because it is the one most often violated: a control the effective set does not permit is never shown disabled with no explanation. It is either not shown at all — where the denial is permanent, from `ProviderCapability` or `PlatformCapability` — or shown with the honest, actionable reason from the layer that denied it.

---

## 6. Client application identity (§21)

### 6.1 The rule that governs the whole section

> **Do not trust an arbitrary local process merely because it can open a socket (§21).**

Local IPC endpoints are reachable by anything running as the user, including software the user did not install deliberately. A shared runtime holds `EndpointGrant` records, resolves `CredentialReference` handles, and moves user data. Treating socket reachability as identity would make every one of those available to any process on the machine.

### 6.2 The identity record

`ClientApplication` carries §21's fields:

| Field | Meaning | Trust |
| --- | --- | --- |
| `clientIdentifier` | The stable identifier of the consuming application. | **Claimed**, then verified against platform attestation. |
| `displayName` | What the user is shown when granting, inspecting or revoking (§24). | Claimed; presented only after the identifier is verified, never as the thing that is trusted. |
| `publisher` | The signing identity the application is published under. | Verified, not claimed — see section 6.3. |
| `version` | The consuming application's product version. | Claimed. Used for diagnostics and compatibility reporting, never as an authorisation input. |
| `requestedScopes` | The `ClientScope` set the application asks to hold (section 7). | Claimed. What is *granted* is decided by the user and recorded, never by the request. |
| `protocolVersion` | The consumer's supported protocol range, resolved to the negotiated version (section 4). | Claimed range, negotiated result. |

§21's examples of client applications — CloudMapped Desktop, MeedyaConverter, MeedyaManager, CloudMapped CLI — are all first-party. First-party is not a trust class. Each is authenticated by the same mechanism, and being first-party earns no scope it has not been granted.

### 6.3 Attestation, honestly

**What may be relied on.** On macOS, the platform can tell the runtime what is on the other end of an authenticated local IPC connection independently of anything that connection claims: the peer's audit token, and from it the peer's code-signing identity — signing identifier, team identifier and certificate chain. Verification is against that, and the claimed `clientIdentifier` is accepted only if it matches. §114 requires authenticated local IPC precisely so this is possible.

**What must never be relied on.** A string in the connection's first message; a process name; a process identifier, which is reusable and racy; a path on disk, which the caller may control; the mere fact that a connection arrived on the expected socket; membership of an App Group; or physical co-location in the same directory. [`ENDPOINTS.md`](ENDPOINTS.md) section 6.1 already states that a grant is never an implicit consequence of installation, co-location, App Group membership or code signature — and the last of those is the subtle one. A verified signature answers *which application this is*; it does not answer *what this application may do*. That second question is answered only by a grant the user made.

**What is not settled.** Attestation on platforms other than macOS is not designed, because no non-Apple client exists (§48–§50, §118). The requirement that binds any future design is stated here and not weakened: the identity must be established by the operating system, not asserted by the caller.

### 6.4 Registration and revocation

- **Registration is persistent and inspectable.** The set of client applications known to a runtime is a first-class record the user can list, alongside what each holds (§24).
- **Registration is not authorisation.** A registered application with no `EndpointGrant` can enumerate nothing and transfer nothing. Registration establishes *who*; grants establish *what*.
- **An identity whose signing material no longer matches its registration is refused**, and the mismatch is reported to the user rather than silently re-trusted. An application that was legitimately re-signed re-registers; that is a deliberate act with a user-visible prompt, not a silent adoption.
- **Revoking an application's registration revokes its grants**, and in-flight work under those grants stops at the next safe point rather than mid-write ([`ENDPOINTS.md`](ENDPOINTS.md) section 6.3, §254).

---

## 7. Scoped least-privilege permissions (§22)

### 7.1 The scopes

The seven `ClientScope` values are defined once, in [`ENDPOINTS.md`](ENDPOINTS.md) section 6.2: `endpoint.list`, `endpoint.use`, `transfer.submit`, `transfer.read`, `transfer.cancel`, `share.create`, `provider.metadata.read`. This document adds the rules that govern how the SDK requests and holds them.

### 7.2 What a host application must never be able to do

§22 lists the prohibitions, and they are reproduced here as invariants of the SDK surface because they are the reason scopes exist at all. **No combination of scopes, no first-party status, and no protocol version ever permits a host application to:**

| Prohibited | Why it is absolute |
| --- | --- |
| **Retrieve provider passwords.** | Credential material never leaves the credential store. What is shared is an `EndpointGrant` plus a `CredentialReference` — the grantee can *cause* a credential to be used and can never *see* it (§24, [`ENDPOINTS.md`](ENDPOINTS.md) section 7). |
| **Read all stored credentials.** | There is deliberately no credential-reading scope in the enumeration. A shared runtime that answers "give me the secrets" has stopped being a security boundary and become a credential oracle. |
| **Modify unrelated sync jobs.** | `transfer.read` and `transfer.cancel` are scoped to the caller's own jobs. Reading, altering or cancelling another application's work is a CloudMapped Desktop and CLI capability exercised by the user, never a capability an application can hold. |
| **Delete arbitrary remote data.** | Destructive operations are bounded by the `EndpointGrant` — a specific endpoint, optionally a specific prefix within it — and by the provider's declared capability set. There is no scope that means "anywhere". |

Adding a scope that weakens any of these four is a specification change requiring an ADR (D-008) and a security review. The correct response to a requirement that appears to need one is a narrower scope, not a wider grant.

### 7.3 Least privilege as a mechanism, not an aspiration

| Rule | Detail |
| --- | --- |
| **Request the minimum.** | The SDK requests the narrowest scope set that satisfies the operation the host application actually performs. A consumer that only uploads to one destination needs `endpoint.use`, `transfer.submit` and `transfer.read` — not `endpoint.list`, not `share.create`, not `provider.metadata.read` unless it builds a provider-aware interface. |
| **Escalation is a new consent event.** | An application that later needs a broader scope asks for it at that point, with the user told what changed. Scopes are never silently widened by an update, and an update never inherits a scope set on the strength of the previous version's grant. |
| **Grants are per endpoint, never per provider and never global.** | [`ENDPOINTS.md`](ENDPOINTS.md) section 6.1: the `endpoint` field of a grant is one endpoint. "All S3 endpoints" and "all endpoints" are not expressible. |
| **Scope denial is a typed, distinguishable outcome.** | A refusal for a missing scope must not be reported as a transfer failure, a network error or a capability absence. The consumer's correct behaviour differs in each case, and a generic error makes all four indistinguishable in support. §210 requires an integration test for denied scope specifically. |
| **The runtime enforces at every call, not at registration.** | Scope is checked when the operation is attempted, against the grant state at that moment, so that a revocation takes effect without a reconnection. |

---

## 8. Transfer receipts (§20)

### 8.1 What a receipt is

A completed job produces a durable `TransferReceipt`: evidence of what happened, addressed to the consuming application, which may store it (§20). It is separate from CloudMapped's own transfer journal — [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3 states that separation and the differing retention and privacy rules that follow from it. The journal is CloudMapped's operational record; the receipt is the consumer's evidence.

### 8.2 The fields

§20's list in full, with the type each maps onto:

| Field | Type / form | Notes |
| --- | --- | --- |
| `jobIdentifier` | UUID | The `TransferJob` identifier returned at submission and used for the durable handoff in §19. |
| `clientApplication` | `ClientApplication` identity | Which application submitted the job — the verified identity from section 6, not a claimed name. |
| `sourceIdentity` | File identity tuple | The source as identified by [`ENDPOINTS.md`](ENDPOINTS.md) section 10, never by path alone. |
| `sourceContentGeneration` | `ContentVersion` | The identity of the source bytes at the moment they were read. This is what makes a receipt checkable later: it answers *which version of the file this receipt is about*. |
| `destinationEndpoint` | `Endpoint` reference | The endpoint the job wrote to. |
| `destinationRemoteIdentifier` | Provider-native identifier | The `RemoteItem` identity at the provider, as the provider names it. |
| `transferSize` | Bytes | The size actually transferred. |
| `selectedRoute` | `RoutePlan` summary | Which route the `RoutePlanner` chose from those the effective capability set permitted (§85). |
| `executor` | `TransferExecutor` name | Which engine performed the work. Provenance only — see section 8.4. |
| `verificationMethod` | Verification evidence | Which evidence was gathered: size, ETag, MD5, SHA, CRC, provider checksum, remote hash, read-back (§70). |
| `checksum` | Digest, where appropriate | Present where a meaningful digest was computed or obtained; absent, and explicitly absent, where it was not. |
| `startedAt` | Timestamp | |
| `completedAt` | Timestamp | |
| `result` | Outcome | Committed, or a terminal failure with its typed reason. Nothing is recorded as committed that did not reach the `committed` journal state (§65). |

Four further fields are required by rules already established in the sibling documents, and are listed here so that the receipt shape is complete rather than partial:

| Field | Required by |
| --- | --- |
| `verificationLevelRequested` and `verificationLevelAchieved` | [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 7 — a job must not reach `committed` claiming a verification strength it did not achieve, and the receipt must record both numbers plus which checks were unavailable. |
| `uploadMethod` | [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 6 — recorded by its §67 name, with no synonym permitted, so that "multipart", "resumable" and "delta" are never conflated. |
| `credentialReference` | [`ENDPOINTS.md`](ENDPOINTS.md) section 7 — the receipt records the reference, never the secret. |
| The four version numbers | Section 3.3 of this document — product, runtime, negotiated protocol and provider specification, so that a receipt is diagnosable years later. |

### 8.3 Rules

- **A receipt is written only at safe commit** (§29), and only for a job that reached `committed`. A failed job produces a typed failure record, not a receipt with a failure result — except where §20's `result` field is genuinely needed to record a terminal outcome the consumer asked to be told about, in which case it is unambiguously marked as such and carries no verification claim.
- **A receipt contains no secret material.** It carries a `CredentialReference`, which is meaningless outside the credential store, and never a credential, a token, a signed URL, or a query string that embeds one.
- **A receipt is durable independently of the consumer.** §20 says the consumer *may* store it; the runtime does store it, so that a consumer which crashed before receiving it can retrieve it by job identifier. This is what makes §19's durable handoff verifiable after the host application has exited and restarted.
- **A receipt is immutable once written.** Corrections are new records referencing the original, never edits.

### 8.4 The `executor` field and §27

The receipt names the executor that ran. This is the *only* place a consuming application legitimately learns anything about execution backends, and it is provenance after the fact — never an input.

§27 is the rule: a host application requests *transfer this item to endpoint X*; it never requests *run rclone with these flags*. Consequently no consumer may branch on the `executor` field to decide what to submit, and no `TransferIntent` field may name, select, hint at or exclude an executor. That is what permits rclone to be replaced, a native implementation to supersede it, or a provider-side copy to be introduced, without modifying a single consuming application (§27, D-007). A consumer found selecting on executor has taken a dependency the platform does not offer, and a code review must reject it.

---

## 9. Language bindings (§17)

### 9.1 The instruction

§17's closing line is the constraint, and it is a constraint on *this document* as much as on the code:

> **Do not prematurely lock the entire architecture to a single language ABI.**

MWBM applications are written in different languages — the estate today contains Swift applications and Rust applications, and §17 anticipates future Windows-native languages and CLI or script environments. The requirement is that none of them duplicates storage logic (§257).

### 9.2 The strategy: one contract, several ways to reach it

The way to satisfy §17 without choosing prematurely is to make the **versioned wire contract the portable artefact**, and every language binding a client of it rather than a re-specification of it.

```text
                    ┌───────────────────────────────────────┐
                    │   Integration Protocol  (the contract) │
                    │   messages · capability grammar ·      │
                    │   error taxonomy · IntegrationProtocol │
                    │   Version                              │
                    └───────────────────┬───────────────────┘
                                        │  every binding is a client of this
        ┌───────────────┬───────────────┼───────────────┬───────────────┐
        ▼               ▼               ▼               ▼               ▼
   Swift package    Rust crate      C ABI / FFI    CLI JSON protocol   future
   (Mode A or B)    (Mode B or C)   (where it      (Mode C)            binding
                                     is justified)
```

§17's candidate surfaces — a native package, a stable service protocol, a C ABI or FFI where appropriate, a Swift package, a Rust crate, a CLI JSON protocol — are not competing answers to one question. They are answers to two different questions, and separating them is what keeps the architecture unlocked:

| Question | Answer | Locks anything? |
| --- | --- | --- |
| **How does a consumer in language L reach a runtime in *another* process (Modes B and C)?** | The wire contract, spoken over authenticated local IPC, or the CLI's JSON protocol. A binding in language L is a convenience over a contract that is already language-neutral. | **No.** Adding a language means writing a client, not changing the platform. |
| **How does a consumer in language L embed the runtime in its *own* process (Mode A)?** | For Swift consumers, a Swift package — direct, no ABI question. For non-Swift consumers, some ABI must exist, and that is the decision §17 warns against taking early. | **Yes, and this is the live risk.** |

### 9.3 The concrete unresolved case, stated plainly

Mode A is the default for first-party applications (§7) and is what §6 requires — the host must be able to deliver its advertised feature with no CloudMapped installation present. For a Swift host, Mode A is a Swift package link and there is no ABI question at all. For a Rust host, Mode A means embedding a Swift-implemented runtime in a Rust process, which is materially harder on macOS and does not exist off it.

That is not a hypothetical. It is the shape of the estate: the one application that ships cloud upload today is Swift, and the other named integration targets are substantially Rust. Three ways out exist, they have different costs, and this document chooses none of them:

| Option | What it means | Cost |
| --- | --- | --- |
| **A C ABI over the Runtime.** | Expose a stable C surface the Rust crate binds to, giving Rust hosts true Mode A. | A hand-maintained ABI, a second compatibility surface to version, and exactly the "lock to one ABI" §17 warns about if it becomes the only way in. |
| **Rust hosts use Modes B and C only.** | The Rust connector speaks the wire contract to a shared service, or drives the CLI. | Simple and language-neutral, but it makes the shared service a *dependency* for those hosts — which §6 and §9 forbid for an advertised feature. |
| **A second runtime implementation for Rust hosts.** | A native Rust runtime alongside the Swift one. | Directly contradicts §257's prohibition on duplicating provider plumbing across MWBM products, and doubles the conformance surface. Recorded for completeness; it is the option with the strongest argument against it. |

This is [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 9 and it remains open. It is partly downstream of **OG-8**, because a runtime and SDK distributed under an undecided licence cannot have its distribution shape fixed: an internal-only artefact and a separately licensed artefact impose different hardness on the same contract boundary.

### 9.4 Rules that hold whatever is chosen

- **The wire contract is authored once and is language-neutral.** No binding may add a message, a field or an error the contract does not define.
- **No binding re-implements platform behaviour.** A binding marshals and unmarshals; it does not retry, verify, rate-limit, plan routes or resolve credentials. Every one of those lives in Core or the Runtime, and a binding that acquires one has become a second implementation (§257).
- **Every binding is generated from or checked against one machine-readable definition of the contract**, so that drift between bindings is a build failure rather than a field report.
- **A binding is not a trust boundary.** Identity, scope and capability are enforced by the runtime (sections 6, 7 and 5.3), never by the binding, because a binding runs inside the caller's process and the caller may replace it.

---

## 10. What the SDK must never contain

A short list, because each entry is a real temptation with a real consequence.

| Never in the SDK | Where it belongs | Why |
| --- | --- | --- |
| A provider transport. | `Sources/Providers/` and the Runtime. | An SDK that can talk to S3 itself is a second implementation, and §257 forbids duplicating provider plumbing across MWBM products. |
| Credential material, or any path that returns it. | The operating-system credential store, resolved inside the runtime at the moment of use. | Section 7.2, §24, §255. |
| Retry, backoff, rate-limit or route-selection logic. | The Runtime and Core. | Two independent retry policies produce retry storms and unaccounted provider load ([`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 7). |
| Verification. | The Runtime, as a journal state. | Verification that runs in the consumer's process is verification the platform cannot guarantee, and it is precisely the gap that makes the incumbent integration unsafe today ([`FIRST_PARTY_INTEGRATION.md`](FIRST_PARTY_INTEGRATION.md) section 2). |
| A branch on resolution mode. | Nowhere. Differences are declared as `RuntimeCapability` answers. | Section 1. |
| Any Meedya-family identifier reaching Core or Runtime. | The connector, which sits above the contract. | §207, section 2.2. |

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Which integration surface does the SDK expose to non-Swift consumers — a Swift package, a C ABI, the wire protocol alone, or the CLI JSON protocol (§17)? §206 warns against locking the architecture to one language ABI and §17 lists candidates without choosing. | — | Section 9. The contract-first strategy holds either way; the Mode A answer for a Rust host does not. |
| 2 | Can a Rust first-party host satisfy §6 at all without a C ABI? If Rust hosts are limited to Modes B and C, the shared service becomes a dependency for their advertised features, which §6 and §9 forbid. | — | Section 9.3, and the bundling floor in [`FIRST_PARTY_INTEGRATION.md`](FIRST_PARTY_INTEGRATION.md) section 5 for any non-Swift consumer. |
| 3 | Under what licence are the Runtime and Integration SDK distributed? Deferred from D-001 as a commercial decision (§258). | **OG-8** | Whether the SDK is an internal module or a separately distributed artefact, and therefore how hard the contract boundary in section 1 must be and how formally the bindings in section 9 must be versioned. |
| 4 | In which language is the Meedya connector written, and how does a Rust Meedya application reach a Swift Runtime? D-003 settles the repository; it does not settle the language or the linkage. | — | Section 2.5, and the population of `Sources/CloudMappedIntegrationSDK/Connectors/Meedya/`. Downstream of questions 1 and 2. |
| 5 | Does the shared-service IPC surface use XPC alone, or additionally a Unix-domain socket for the CLI and future non-Apple hosts (§114, §118)? | — | The transport beneath sections 4 and 6. The authentication requirement in section 6.3 holds either way; the attestation *mechanism* is Apple-specific and has no designed equivalent elsewhere. |
| 6 | What attests a client application's identity on a platform that is not macOS? Section 6.3 relies on the peer's audit token and code-signing identity, which is an Apple mechanism. | — | Section 6 for Windows, Linux and headless deployments (§48–§49, §118). Nothing in the first shipping target. |
| 7 | Is `feature.backgroundContinuation` a single capability key, or does the consumer additionally need to know *how long* continuation survives — a reboot, a logout, an update of the service itself? §15 gives one key; §19's guarantee is what the user is actually shown. | — | The honesty of the §19 user-experience rule in [`FIRST_PARTY_INTEGRATION.md`](FIRST_PARTY_INTEGRATION.md) section 11. Interacts with **OG-4**, because whether the service survives a logout depends on whether it is a per-user agent or a system daemon. |
| 8 | Does a `TransferReceipt` for a job submitted in Mode A, with no shared service present, have anywhere durable to live that survives the host application's uninstall? Section 8.3 requires the runtime to store it; in Mode A the runtime is inside the host's own bundle. | — | The durability half of section 8.3 for embedded deployments. Interacts with **OG-6**, since a shared container is one candidate location. |
