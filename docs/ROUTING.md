# CloudMapped Route Planning

This document governs how CloudMapped decides *how* bytes travel between two endpoints: the contract that keeps route selection entirely inside the platform and out of every consuming application, the inputs the `RoutePlanner` reads and the `RoutePlan` it produces, the six routes in their preference order and the factors that reorder or veto them, the user's route preferences, the mapping from a route to a `TransferExecutor`, the protocol-specific rules for FTP/FTPS, FXP, SFTP and SFTP server-to-server, the roadmap position of device-to-device routing, and the cost and data-residency inputs. No CloudMapped code exists yet; everything below is normative specification written in the future voice, and nothing in it describes something that has been built.

It is written against `docs/ARCHITECTURE.md` and uses that document's type vocabulary without redefining it. Provider capability names are those fixed by `docs/PROVIDER_SPECIFICATION.md`; endpoint types are those fixed by `docs/ENDPOINTS.md`.

---

## 1. The rule that governs everything else (§27)

A consuming application asks for an outcome. It never asks for a mechanism.

> **A host application requests *transfer this item to endpoint X*. It never requests *run rclone with these flags*. CloudMapped owns backend selection (§27).**

| A consumer may express | A consumer may never express |
| --- | --- |
| A `TransferIntent`: this source, this destination, this duplicate policy, this verification strength, this encryption requirement. | A route. A `TransferExecutor`. A command line. A flag. A chunk size. A connection count. A remote name. |
| A *preference* — the user's route preference (§86) and security profile (§175), carried as declared intent. | A *directive* that the planner must obey against its own capability and safety analysis. |
| A query of `RuntimeCapability` strings to shape its own interface (§15). | An assumption that a given capability implies a given implementation. |

This is not a stylistic preference. §27 states the three things it buys, and each is a real, expected future event:

- **rclone can be replaced** — with a native implementation, a different tool, or nothing at all — without touching a consuming application.
- **A native provider implementation can supersede a generic one** without a coordinated multi-repository release.
- **Server-side transfer improvements land centrally.** The day a provider ships a server-side copy API, every consumer gets it, and none of them changes a line.

Two mechanical consequences bind the implementation:

- **The route and the executor are outputs, not inputs.** They appear in the `TransferReceipt` as provenance (§20), in the activity history (§82) and in the explainability surface (§83). They never appear in the request path.
- **No `ClientScope` grants route or executor selection.** §22's scope list — `endpoint.list`, `endpoint.use`, `transfer.submit`, `transfer.read`, `transfer.cancel`, `share.create`, `provider.metadata.read` — contains no such scope, and none may be added. A consumer that could pin an executor could pin CloudMapped to a backend it is trying to retire.

Where a consumer genuinely needs different behaviour — lower local bandwidth use, cheaper egress, stronger verification — it expresses that as a property of the intent, and the planner decides what that implies.

---

## 2. Where the planner sits

The `RoutePlanner` is the fifth stage of the transfer pipeline defined in `docs/ARCHITECTURE.md` §4. It runs after capability and policy evaluation and before any executor is selected or any byte moves.

```text
  TRANSFER / SYNC INTENT
        ↓
  CAPABILITY + POLICY EVALUATION      EffectiveCapability for both endpoints
        ↓
  ROUTE PLANNER   ← this document     produces a RoutePlan
        ↓
  EXECUTION BACKEND                   the RoutePlan names the TransferExecutor
```

### 2.1 Inputs

The planner is a pure function of declared inputs. It performs no I/O of its own; the Runtime gathers the inputs and supplies them. This is what makes dry-run honest (§81) and route selection testable.

| Input | Source | Role |
| --- | --- | --- |
| `TransferIntent` | The consumer or the sync engine. | Source, destination, item set, duplicate policy, requested verification strength (§70), encryption requirement (§93). |
| Source and destination `Endpoint` | The endpoint model. | Which of the five endpoint types each end is, and therefore which routes are conceivable at all. |
| `EffectiveCapability` for each end | The intersection of `ProviderCapability`, `PlatformCapability`, `UserEntitlement` and `RemotePolicy` (§36). | The only authority on what a provider can actually do *right now*. A manifest claim that policy or entitlement has withdrawn is not available to the planner. |
| `ProviderPolicy` limits | The limit-precedence model (§37–§39). | Maximum file size, chunk limits, concurrency and rate ceilings — which can make a route unusable for a particular item even where the capability exists. |
| Route preference | The user (§86), per job or as a default. | Reorders the candidate set. Never overrides a veto. |
| Security profile | The user or organisation (§175). | Can veto routes. |
| Network state | Network awareness (§59) and proxy configuration (§165). | Metered, constrained, expensive, Low Data Mode, hotspot, VPN, restrictive corporate network, proxy reachability. |
| Bandwidth policy | §57, at global, provider, account and job scope. | Whether local bandwidth is a scarce resource for this job. |
| Residency constraints | §174 and future Business policy. | Can veto routes and relays outright. |
| Cost information | Provider cost data where known (§173), with its age. | Reorders. Never fabricates certainty. |
| Local resources | Free temporary space, resource awareness (§60, §167). | A local relay that will not fit is not a candidate. |

### 2.2 Output — the `RoutePlan`

`RoutePlan` is the planner's output, already named in `docs/ARCHITECTURE.md` §8. This document fixes what it must carry:

| Field | Contents |
| --- | --- |
| Chosen route | One of the six routes in section 4, named. |
| Chosen `TransferExecutor` | The engine that will perform it (§101). |
| Ordered fallbacks | The routes the planner would try next, with the conditions under which falling back is permitted (section 11). |
| Rejections, with reasons | **Every** route considered and not chosen, with the factor that rejected it and whether that factor was a veto or a weight. This is the raw material for §83's "why did this happen?". |
| Verification plan | The verification strength this route can actually achieve, and the evidence it will use (§70). |
| Estimates | Bytes to move, local bytes to move, temporary space required, and — where cost data exists — an explicitly labelled cost estimate with its as-of time (section 9). |
| Residency statement | Every region the bytes will touch, including relay hops, and which of those are unknown (section 10). |

**Dry-run uses the real planner (§81).** A preview that runs a simplified model is worse than no preview, because it teaches the user to trust a prediction the executor will not honour. The `RoutePlan` shown in dry-run is the same object the executor receives.

---

## 3. Endpoint-to-endpoint transfers (§84)

CloudMapped is not a download-then-upload tool with a progress bar. §84's examples are all first-class:

| Example | Endpoint types | Typical best route |
| --- | --- | --- |
| S3 → S3, same account and region | `ProviderEndpoint` → `ProviderEndpoint` | Provider-native copy. |
| S3 → S3, different accounts or providers | `ProviderEndpoint` → `ProviderEndpoint` | Provider remote ingest if the destination can fetch; otherwise relay. |
| Bunkr → SFTP | `ProviderEndpoint` → `RemoteServerEndpoint` | Unassessed — Bunkr's capability set is **OG-5**. |
| SFTP → S3 | `RemoteServerEndpoint` → `ProviderEndpoint` | Provider remote ingest if the destination accepts a signed source URL; otherwise relay. |
| WebDAV → S3 | `RemoteServerEndpoint` → `ProviderEndpoint` | As above. |
| FTP → FTP | `RemoteServerEndpoint` → `RemoteServerEndpoint` | FXP where and only where section 7.2's conditions all hold; otherwise relay. |
| Device → Device | `CloudMappedDeviceEndpoint` → `CloudMappedDeviceEndpoint` | LAN direct or authenticated peer-to-peer. Roadmap only (§91) — section 8. |

### 3.1 The rule, and what "unnecessarily" means

§84's rule is one line: **do not relay through the local machine unnecessarily.** That word carries the whole design, so this document defines it rather than leaving it to judgement.

A local relay is **necessary**, and therefore correct, when any of the following holds:

1. **No higher route is in the effective capability set.** The source cannot serve the bytes to the destination and the destination cannot fetch them.
2. **A transform must run that only CloudMapped can perform.** Client-side encryption (§93), compression, chunk re-framing or filename mapping all require the bytes to pass through the transform pipeline (§98). A route that never gives CloudMapped the plaintext cannot encrypt it.
3. **The requested verification strength is unobtainable any other way** (section 5.3).
4. **Policy requires it.** A security profile or residency rule has vetoed everything above it.
5. **One end is genuinely local.** A `LocalFilesystemEndpoint` source is not a relay; it is the source.

A local relay is **unnecessary**, and therefore a defect, when a higher route was available and the `RoutePlan` cannot articulate why it was rejected. "The planner did not consider it" is the failure mode this rule exists to catch, and the rejection list in section 2.2 is how a reviewer detects it.

### 3.2 Why it matters

The costs of an unnecessary local relay are concrete, and they compound:

- **Bandwidth.** Every byte is paid for twice, on a link the user may be paying for by the gigabyte (§59).
- **Time.** A machine on a domestic connection between two data centres is the slowest possible path.
- **Privacy.** Bytes that need never have left the provider now exist, in plaintext, on a user device and in a temporary file.
- **Residency.** A relay hop through the user's machine is a jurisdiction the transfer did not have to enter (section 10).
- **Local disk.** A relay needs temporary space proportional to the working set, and §167 requires that to be checked before, not discovered during.

---

## 4. The preference order (§85)

§85 gives six routes in order of preference. This document names them so that plans, receipts and logs can refer to them precisely. **These six names are added by this document**; they are not part of §230's type list.

| # | Route | What it is | Requires | Bytes touch the local machine |
| --- | --- | --- | --- | --- |
| 1 | `Route.providerNativeCopy` | The provider copies the object within itself. CloudMapped issues an instruction and polls for completion. | The `providerSideCopy` capability, and both ends inside the same provider and the same account or a provider-supported cross-account grant. | No |
| 2 | `Route.providerRemoteIngest` | The destination provider fetches the bytes from a URL CloudMapped supplies. | The `providerSideIngest` capability at the destination, and a source that can mint a URL the destination can reach and is authorised to use. | No |
| 3 | `Route.directServerToServer` | Two servers exchange bytes directly under CloudMapped's control channel. FXP is the canonical case (section 7.2); authorised remote execution over SSH is the SFTP case (section 7.4). | Both ends support it, security permits it, and the network permits it (§88). | No |
| 4 | `Route.directPeerToPeer` | Two CloudMapped devices exchange bytes directly, over LAN or an authenticated peer connection. | Device identity and registration on both sides (§92); reachability. Roadmap (§91). | No — but one end *is* a local machine |
| 5 | `Route.encryptedRelay` | Bytes pass through a relay that cannot read them. | A relay that exists, is reachable, and is permitted by residency and security policy. | No |
| 6 | `Route.localRelay` | CloudMapped downloads and uploads. | Nothing beyond `download` at the source and `upload` at the destination. | **Yes** |

### 4.1 The order is a default, not a law

The ordering expresses one idea: **prefer the route that moves the bytes the shortest distance and exposes them to the fewest parties.** It is the starting order of the candidate list. Every entry can be removed by a veto, and the surviving order can be changed by a weight.

### 4.2 The eight factors (§85)

§85 names eight considerations. They are not equivalent, and treating them as eight equal numbers in one score is the mistake this table exists to prevent.

| Factor | What the planner reads | Can it veto a route? | Can it reorder? |
| --- | --- | --- | --- |
| **Capability** | `EffectiveCapability` at both ends; `ProviderPolicy` limits against this item's size and shape; executor availability in this process (section 6.2). | **Yes.** A route the capability set does not permit is not a candidate at all. | No — it is binary. |
| **Security** | Transport security available on each leg; the active security profile (§175); the hard rules in §160. | **Yes.** A route that would require disabling TLS validation, downgrading TLS, or accepting a changed host key is never a candidate (sections 7.1–7.3). | No. |
| **Privacy** | Which parties see plaintext, filenames, directory structure or metadata (§94). | **Yes**, under a profile that forbids third-party exposure. | Yes, otherwise. |
| **Verification** | The strength requested (§70) against the evidence each route can actually produce. | **Yes** — see section 5.3. Verification is never silently downgraded to make a preferred route work. | Yes. |
| **Data residency** | Every region the bytes would touch, including relay hops (§174). | **Yes**, where a residency rule applies. | Yes, where a region is merely preferred. |
| **Speed** | Measured and historical throughput per route where known; item count and size distribution. | No. | Yes. |
| **Cost** | API cost, egress cost, destination cost, with age (§173). | No — cost never blocks a transfer the user asked for. | Yes. |
| **Bandwidth** | Local bandwidth policy (§57) and network state (§59). | No. | Yes, strongly — this is the factor `Minimise Local Bandwidth` amplifies. |

The discipline: **the five veto factors are evaluated first and produce a candidate set; the three weight factors then order that set.** A weight can never resurrect a vetoed route, and the plan records which stage rejected each route.

---

## 5. Three tensions the order does not resolve on its own

### 5.1 Encryption pulls against the top of the order

Client-side encryption (§93) requires CloudMapped to hold the plaintext. `Route.providerNativeCopy` and `Route.providerRemoteIngest` never give it the plaintext. So a transfer whose destination is encrypted and whose source is not cannot use the two most preferred routes, and must relay.

The exception matters and must be implemented: **copying already-encrypted bytes within one provider is still a server-side copy.** The ciphertext is opaque to the provider either way, so an encrypted-to-encrypted copy inside one provider takes route 1 and gains nothing from being relayed. The planner must distinguish *the destination requires encryption* from *the bytes are already encrypted to the right key*.

### 5.2 Verification pulls against the top of the order

The preference order optimises for the bytes not passing through CloudMapped. Verification optimises, in part, for exactly the opposite: CloudMapped can compute a hash over bytes it has seen and cannot compute one over bytes it has not.

| Route | Verification evidence available |
| --- | --- |
| `Route.providerNativeCopy` | Size, and a provider checksum where `remoteChecksum` is declared. Strong when the provider offers it; weak when it does not. |
| `Route.providerRemoteIngest` | Size at the destination, and `remoteChecksum` at the destination if declared. The source hash, if any, must have been obtained separately. |
| `Route.directServerToServer` | Size, and whatever each end reports. For FXP, typically **size alone** — which is the weakest useful evidence there is. |
| `Route.directPeerToPeer` | Both ends are CloudMapped, so both can hash. Potentially the strongest evidence of any route. |
| `Route.encryptedRelay` | The relay can hash the ciphertext in flight; the endpoints can hash the plaintext. |
| `Route.localRelay` | Everything, including read-back. This is the only route that can always satisfy Maximum. |

**The rule:** where the requested verification strength cannot be achieved by a route, that route is vetoed for that intent. The planner drops to a route that can satisfy it. It never runs the preferred route and then quietly reports a weaker verification than was asked for. §254's non-negotiable — never sacrifice user data to preserve the illusion of seamless sync — reaches route planning here, and this is where it bites.

Where the user asked for `Automatic / Provider Recommended` (§70), the planner may choose the strength appropriate to the best available route, and must record in the plan and the receipt what was actually achieved.

### 5.3 Where verification is unobtainable at all

If no route can produce the requested evidence — for example, Maximum read-back against an upload-only provider with no `download` capability — the planner does not choose a lesser route silently. It fails preflight with a distinguishable reason (§64), and the interface explains which capability is missing and at which end (§83).

---

## 6. Routes, executors and the process boundary

### 6.1 The executor set (§101)

`TransferExecutor` is the swappable engine that performs an operation. §101 names seven.

| Executor | Serves | Notes |
| --- | --- | --- |
| `NativeExecutor` | Routes 1, 2, 5 and 6, and the client half of 3 and 4. | **The default everywhere.** Pure Swift, no subprocess. The platform must be fully functional with every other executor compiled out (D-007). |
| `ProviderServerSideExecutor` | Routes 1 and 2. | Issues the provider's own copy or ingest instruction and tracks it to completion. Provider-side operations are long-running and asynchronous; this executor owns the polling, the timeout and the reconciliation if CloudMapped restarts mid-copy (§65, §169). |
| `FXPExecutor` | Route 3, FTP/FTPS only. | Section 7.2. |
| `RsyncExecutor` | Route 3, SFTP with authorised remote execution only. | Section 7.4. A subprocess, and §103 forbids bundling rsync without a current legal and security review. |
| `PeerToPeerExecutor` | Route 4. | Roadmap (§91). |
| `RelayExecutor` | Route 5. | Roadmap — no relay service exists (section 12). |
| `RcloneExecutor` | Routes 1, 2 and 6 for providers where it is the better implementation. | An optimisation, never a dependency. Permitted **only** in the Background Transfer Service, **only** in Direct-distribution builds. The CLI does not run it; it asks the Service to (D-007, corrected 2026-09-05). |

### 6.2 Executor availability is a capability input, not an afterthought

D-007 makes the executor set differ by process and by distribution channel. That is a `PlatformCapability` fact, and it feeds the capability veto in section 4.2 like any other.

| Process | Executors available |
| --- | --- |
| File Provider extension | `NativeExecutor`, `ProviderServerSideExecutor`. Never a subprocess. |
| User Session Agent | `NativeExecutor`, `ProviderServerSideExecutor`. Never a subprocess. |
| Background Transfer Service | Native and provider-side always; `RcloneExecutor`, `RsyncExecutor` and any other subprocess executor only in Direct-distribution builds. |
| CLI (Mode C) | All, where the build includes them. |
| Embedded runtime in a host application (Mode A) | Native and provider-side. A subprocess executor only if the host is unsandboxed and has opted in. |

Two rules follow:

- **A route whose only executor is unavailable in this process is not a candidate here.** It may still be a candidate for the same job submitted to the shared service, and the planner may say so: "this route is available if the job runs in the CloudMapped service." That is honest, actionable explanation (§83), and it is one of the real reasons Mode B exists.
- **Route selection precedes executor selection.** The planner picks the route on the merits, then picks the best available executor for it. It never picks a route *because* a particular executor is present. Inverting that is how a platform becomes a GUI wrapper around a tool (§3).

---

## 7. Protocol-specific routing rules

### 7.1 FTP and FTPS (§87)

| Requirement | What CloudMapped must do |
| --- | --- |
| Plain FTP | Supported, and **it must show a security warning** (§87). Credentials and data are in cleartext on the wire. The warning is shown when the endpoint is created and carried on the endpoint thereafter — not buried in a log. |
| Explicit FTPS (`AUTH TLS`) | Supported. The preferred FTP-family mode. |
| Implicit FTPS | Supported, on its own port, because real servers still require it. |
| Active and passive modes | Both, where needed. Passive is the default; active is offered for servers that require it, with the firewall consequences stated. |
| Server feature detection | `FEAT` and equivalent probing, so that behaviour follows what the server actually offers rather than what the protocol permits. Results feed the route decision. |
| Certificate validation | Always on. **TLS validation is never disabled** (§160). A user-pinned certificate for a known self-signed server is an explicit, recorded, per-endpoint decision — not a global "ignore errors" switch, which must not exist. |
| Configurable ports | Supported for both control and data. |

What can go wrong: FTP's data-channel model interacts badly with NAT and with corporate proxies (§165), and a plan that assumed passive mode will stall rather than fail cleanly. Feature detection and a bounded connection timeout at preflight are what turn that into a clear error instead of a hang.

### 7.2 FXP (§88)

FXP — instructing two FTP servers to transfer directly to each other — is `Route.directServerToServer` for the FTP family. It is genuinely valuable, and it is genuinely dangerous.

**All three of §88's conditions must hold before it is even a candidate:**

1. **Both servers support it.** Many disable it by default, precisely because of the bounce-attack history.
2. **Security permits it.** The security profile and the transfer's sensitivity allow a third-party server to be handed a connection instruction.
3. **The network permits it.** Both servers must be able to reach each other directly.

**The hard rule, stated as §88 states it:**

> **TLS is never downgraded to make FXP work.**

Some server pairs will negotiate FXP over plaintext but not over TLS, because the data channel's protection depends on both ends agreeing a mechanism. When that happens, the answer is not to fall back to plaintext. The answer is to reject FXP and choose the next viable route, and to say why (§83). A route optimisation that silently removes encryption is a security defect, not a performance feature.

Further requirements:

- **Verification is weak on this route** — typically size alone, because CloudMapped never sees the bytes. Section 5.2's rule applies: if the requested strength cannot be met, FXP is vetoed.
- **Credentials for both ends exist simultaneously** in one operation. Both are resolved through `CredentialReference` and neither is ever written to a command line or a log (§117, §255).
- **The control channel remains CloudMapped's.** The user never types a raw FTP command, and a remote filename is never interpolated into a command without validation (§160).

### 7.3 SFTP (§89)

SFTP is not FTP over SSH, and must not share an implementation with the FTP family (§31).

| Requirement | What CloudMapped must do |
| --- | --- |
| Password authentication | Supported, through a `CredentialReference`. Never on a command line (§117). |
| SSH key authentication | Supported, including passphrase-protected keys and keys held in an agent. The preferred mechanism. |
| Host-key verification | Mandatory. First contact records the key with the endpoint, and the fingerprint is shown to the user at that moment rather than accepted invisibly. |
| Configurable ports | Supported. |
| Keepalive | Supported, because long transfers over idle-timeout-enforcing middleboxes fail otherwise. |
| Resume | Supported where the server permits it. |

**The hard rule, from §89 and restated by §160:**

> **A host-key change is never silently accepted.**

A changed host key means one of three things: the server was rebuilt, the server was migrated, or the connection is being intercepted. CloudMapped cannot tell which, so it stops, shows both fingerprints, and requires an explicit human decision to trust the new key — recorded, with a timestamp, on the endpoint. Any running job against that endpoint pauses rather than failing terminally, because a legitimate server rebuild should not cost the user a queue. There is no configuration option that disables host-key checking, and none may be added.

### 7.4 SFTP server-to-server (§90)

> **SFTP has no generic FXP.** There is no protocol-level instruction that makes two SFTP servers transfer to each other.

The only server-to-server options are to run something *on* one of the servers — rsync or scp over SSH — and §90 is explicit that this **requires an explicitly authorised SSH execution capability**. Executing a command on a user's server is a categorically different act from reading and writing files on it, and CloudMapped treats it as one.

Every one of the following must hold before this route is a candidate:

| Precondition | Why |
| --- | --- |
| The user has explicitly enabled remote execution **for that specific endpoint**. | It is off by default and there is no global switch. Consent to file access is not consent to command execution. |
| The remote binary has been discovered and its version validated. | §104 — the first executable on `$PATH` is never trusted, at the far end any more than the near end. |
| The command is constructed from validated arguments, never assembled as a shell string. | §160 — arbitrary shell strings are never executed casually, and remote filenames are never trusted. |
| Host-key verification has already succeeded under section 7.3. | Remote execution on an unverified host is remote execution on an attacker's host. |
| The local side may spawn a subprocess, where the chosen executor needs one. | D-007 — `RsyncExecutor` is available only in the Background Transfer Service in Direct builds, and in the CLI. |
| §103's legal and security review of rsync has been completed if rsync is to be bundled. | §103 forbids bundling it automatically. |

Where these do not hold, SFTP-to-SFTP falls to `Route.localRelay`, and the plan says so and says why. That is an acceptable outcome; a silent unauthorised remote execution is not.

One grounded note on the estate: the verified survey found that MeedyaConverter's existing SFTP support is implemented by invoking `/usr/bin/scp` as a subprocess. That is evidence that the subprocess approach works in practice on macOS, and it is also exactly the shape D-007 confines to one process in one distribution channel. It informs the design; it is not a licence to copy the approach into the File Provider extension or the Agent.

---

## 8. Device-to-device (§91, §92) — roadmap, not present capability

§91 is on the roadmap, and `docs/ARCHITECTURE.md` §9 is explicit that it must not be architected as present-day capability. This section states what the planner must be able to accommodate, not what version 1 will do.

### 8.1 The intended shape

§91 names three pairings — Mac ↔ Windows, Mac ↔ Linux, Windows ↔ Linux — and its own preference order, which nests inside §85's:

| Preference | Route | Notes |
| --- | --- | --- |
| 1 | LAN direct | Both devices on one network segment. Fastest and cheapest, and the bytes never leave the premises. |
| 2 | Authenticated peer-to-peer | `Route.directPeerToPeer`. Requires reachability across networks and mutual authentication. |
| 3 | End-to-end encryption | Not a route but a **requirement on routes 1 and 2**: the payload is encrypted between the devices regardless of the transport. |
| 4 | Encrypted relay fallback | `Route.encryptedRelay`, where the relay cannot read the payload. |

### 8.2 Device identity (§92)

| Element | Rule |
| --- | --- |
| Random installation UUID | Randomly generated at installation. **Not derived from hardware**, not a serial number, not a MAC address — §164's privacy position and a hardware-derived identifier are incompatible. |
| Device name | Display only. A name is never an authorisation, and two devices may share one. |
| Operating system | Informational, and an input to capability: what one device can preserve of another's filesystem semantics is bounded by both (`docs/FILESYSTEM_SEMANTICS.md`). |
| Optional keypair | The actual basis of authentication where device-to-device is enabled. "Optional" means the feature can exist without it for LAN-only, low-trust cases; it does not mean an authenticated route may run without one. |
| Revocation | Must be effective and must be testable. A revoked device is refused, and any in-flight job to it stops. Revocation that only removes a row from a list is not revocation. |
| Registration state | Explicit — unregistered, pending, registered, revoked — and visible to the user. A device is never implicitly trusted because it was reachable. |

### 8.3 Rules the planner must hold now

- **A `CloudMappedDeviceEndpoint` that is not registered is not a route candidate.** Reachability is not identity (§21).
- **Discovery is not trust.** A device advertising itself on the LAN is a candidate for pairing, never an automatic peer.
- **The local machine is one end, not a relay.** Device-to-device is route 4, not route 6, and the "do not relay unnecessarily" rule does not apply to a device that is itself an endpoint.

---

## 9. Cost-aware routing (§173)

Where provider cost is known, route selection **may** consider API cost, egress cost and destination cost. §173 attaches one prohibition, and it is the important half:

> **Do not present stale estimates as guaranteed.**

| Requirement | What it means |
| --- | --- |
| Every cost figure carries provenance and an as-of time. | Where the number came from — a published rate table, a provider API, a user-entered figure — and when it was last true. |
| Estimates are labelled as estimates, always. | Never a bare currency figure in an interface. The word "estimated" and the as-of date travel with the number. |
| A stale figure degrades to *unknown*, not to a confident number. | Past a defined freshness horizon, the planner treats the cost as unknown. Unknown is a real answer and must be displayable. |
| Cost never vetoes. | It reorders candidates (section 4.2). A user who asked for a transfer gets the transfer; they may get a warning first. |
| `Cheapest` with no cost data says so. | If no candidate route has usable cost data, the `Cheapest` preference cannot be honoured. The plan states that it fell back to `Balanced`, rather than presenting an arbitrary choice as a cost optimisation. |
| Cost figures are never invented for a provider that does not publish them. | An absent rate table produces unknown, not a guess and not a competitor's number. |

The structural reason for the caution: cloud pricing changes without notice, varies by region, tier, commitment and request class, and CloudMapped has no view of a user's negotiated rates. Cost data is therefore a *hint for ordering*, and any interface that renders it as a bill is misrepresenting it.

---

## 10. Data residency (§174)

> **Preserve endpoint region where known** (§174).

| Rule | Detail |
| --- | --- |
| Region is a property of an endpoint, recorded where the provider exposes it. | Where the provider does not expose it, the region is **unknown** and is recorded as unknown. |
| Unknown is not compliant. | An unknown region must never be treated as satisfying a residency constraint. Under a residency rule, unknown is a veto. |
| Every hop is a residency event. | The plan enumerates every region the bytes pass through, including relay hops and including the user's own machine under `Route.localRelay`. A local relay moves data into the jurisdiction the user is physically in, which may be the very thing the rule forbids. |
| A route that cannot state its regions cannot satisfy a residency rule. | Silence is not assurance. |
| Residency vetoes, it does not merely reorder. | Where a rule is active, non-conforming routes leave the candidate set before weighting. |

§174 names three future Business-tier policies. They are recorded here as the shapes the model must accommodate, not as features being specified:

| Policy shape | What the planner would do |
| --- | --- |
| `EU only` | Veto every route with any hop outside the defined region set, including hops of unknown region. |
| `No third-party relay` | Veto `Route.encryptedRelay` where the relay is not operated by an approved party. Whether a first-party MWBM relay counts as third-party is a policy question, not a technical one, and it is not answered here. |
| `Approved endpoint list` | Veto any intent whose source or destination is not on the list, at preflight rather than at route selection. |

These are Business-tier policies. Their delivery channel is the `RemotePolicy` layer, which is **OG-2**, and the plan tier they belong to is **OG-9**. Neither is settled here. What the routing design must do now is keep residency a first-class, per-hop, veto-capable input, so that the policies plug into an existing seam rather than requiring the planner to be rewritten.

---

## 11. Failure, fallback and re-planning

A route can fail after it has been chosen: a provider-side copy times out, an FXP data channel is refused, a peer disappears.

| Rule | Detail |
| --- | --- |
| Re-planning is a journalled state transition, not a retry loop. | The job returns to a planning state, the new plan is recorded alongside the old, and the receipt carries both. |
| Fallback may only move **down** the preference order. | Never up, and never outside the candidate set the vetoes produced. |
| A fallback must not weaken a veto factor. | It must not reduce transport security, weaken verification below what was requested, enter a forbidden region or expose plaintext that policy protected. A fallback that would do any of these is not a fallback; it is a failure, and the job stops. |
| Fallback is bounded. | A fixed, small number of route changes per job, then terminal failure with an explanation (§71's bounded-retry shape applied to routes). |
| Partial work is reconciled before re-planning. | §66 — an uncertain operation is never blindly repeated. A provider-side copy whose outcome is unknown is *queried*, not reissued. §169 requires this to survive a process kill mid-copy. |
| Every route change is user-visible. | In activity history (§82) and answerable by §83. A transfer that quietly became four times slower and twice as expensive is a support ticket nobody can diagnose. |

---

## 12. What does not exist yet

Stated plainly, because these are easy to read as capabilities:

- **There is no relay service.** `Route.encryptedRelay` and `RelayExecutor` are specified positions in the model. No relay has been designed, built, sited or costed.
- **There is no peer-to-peer transport.** `Route.directPeerToPeer` and device-to-device are roadmap (§91).
- **There is no cost data source.** Section 9 specifies how cost data must behave if it exists.
- **No provider's server-side capabilities are known**, because no provider is implemented. Bunkr's are additionally gated by **OG-5**.
- **No executor exists.** The whole set in section 6.1 is specification.

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | Does Bunkr support any server-side route — copy, ingest, or a signed URL a third party can fetch — and does its terms-of-service position permit CloudMapped to use them? §84 uses `Bunkr → SFTP` as a worked example, and none of it can be planned until the provider is assessed. | **OG-5** | Every Bunkr route in section 3. |
| 2 | Can `RemotePolicy` disable a route, a relay or an executor, and if so under what schema? Route availability is exactly the kind of operational switch §145 implies, but the policy backend supports two of ten listed capabilities on its released branch and its signing authenticates the channel rather than the policy author. | **OG-2** | Whether the `RemotePolicy` term in section 2.1's capability input can carry route-level decisions at all. |
| 3 | Do numeric routing limits — concurrency ceilings per route, relay chunk sizes, provider-side copy timeouts — participate in the limit-precedence model, and where does a remote override live? The only vehicle is an unschematised metadata blob. | **OG-3** | Tier 3 of any routing limit. |
| 4 | Which Business-tier plan carries `EU only`, `No third-party relay` and `Approved endpoint list`, and does a first-party MWBM relay count as third-party? | **OG-9**, with **OG-2** | Section 10's policy shapes. The per-hop residency model is unaffected either way. |
| 5 | Does MWBM operate an encrypted relay at all? If so, where is it sited, who pays for its egress, what is its residency position, and what is its trust model — can it see ciphertext only, or also sizes, timings and endpoint identities? | — | `Route.encryptedRelay` and `RelayExecutor` entirely. Named as a design task, not solved here. |
| 6 | Is FXP in scope for version 1, or does it wait for the Routing stage (§238)? It carries real security history, is disabled on many servers, and produces the weakest verification of any route. | — | `FXPExecutor` and section 7.2. The prohibition on downgrading TLS holds whenever it ships. |
| 7 | Is rsync bundled, discovered externally, or not supported? §103 requires a current legal and security review before bundling, and that review has not been done. | — | `RsyncExecutor`, and therefore the only SFTP-to-SFTP direct route (section 7.4). |
| 8 | Is authorised remote SSH execution offered in version 1 at all? It is the sharpest privilege escalation in the product's surface — CloudMapped running commands on a user's server — and it may be right to defer it entirely. | — | Section 7.4. Deferring it costs only performance; SFTP-to-SFTP still works via `Route.localRelay`. |
| 9 | How are two devices paired, and what establishes the initial trust — a code shown on both screens, an account-mediated exchange, or a manual fingerprint comparison? §92 lists the identity elements but not the ceremony that binds them. | — | Device-to-device (§91) and section 8. |
| 10 | Where do measured throughput statistics live, and how are they aged? The speed factor in section 4.2 needs history to be useful, and history that is never invalidated is worse than none. | — | The speed weight only. Ordering degrades to a static heuristic without it. |
| 11 | Is a cost estimate ever shown to the user before a transfer, or only recorded in the plan? §173 forbids presenting stale estimates as guaranteed; it does not say whether estimates are a user-facing feature. | — | Section 9's interface obligations, not its data model. |
