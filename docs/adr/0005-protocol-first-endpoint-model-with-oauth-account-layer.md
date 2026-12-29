# 5. Protocol-first endpoint model with an OAuth account layer

- **Status:** Accepted
- **Date:** 2026-09-04
- **Decision ID:** D-004
- **Brief:** §23, §24, §25, §30, §31, §35, §36, §42, §73

## Context

CloudMapped has two first-party integration targets, and they do not speak the
same language about storage.

**MeedyaConverter is protocol-first, and it is the only cloud code actually
shipping in the estate.** The verified survey found roughly 7,356 lines of
working transfer code: a hand-written AWS SigV4 signer, real S3 multipart, and
SFTP driven through `/usr/bin/scp`. Its destinations are addressed the way a
protocol addresses things — a bucket and a region, a host and a path — and are
resolved by profile UUID from two separate profile stores. It also uploads to
Dropbox, Google Drive and OneDrive with correct chunked-resumable sessions, so
the incumbent already reaches consumer drives; it simply has nowhere coherent to
put them. Their credential is a **hand-pasted access token**: the app opens the
provider's authorisation URL in a browser and the user pastes the result into a
text field. There is no redirect handler and no code-for-token exchange.

**MeedyaManager's `mm-cloud` is consumer-sync-first, and nothing depends on it.**
It defines `CloudProvider`, `CloudFile`, `ChangeSet`, `CloudCapabilities`
(`max_upload_bytes`, `supports_delta`, `supports_webhooks`) and
`ConflictResolution {LocalWins, RemoteWins, Newest, Ask}`, alongside `SyncConfig`
and a working in-memory `SyncManager` with a `SyncEvent` stream — 2,665 lines
with 117 tests, and five hard-coded consumer providers. But every
`authenticate`, `download_file` and `upload_file` returns
`CloudError::Unsupported`; `oauth2` is declared as a dependency and never
imported; no crate in that workspace depends on `mm-cloud`; and its three Cloud
UI tabs are hard-disabled. Its README, roadmap, FAQ and privacy policy all state
that cloud storage is not implemented — the privacy policy tells users plainly
"No cloud storage". **There is therefore no shipped promise to preserve on that
side**, only a vocabulary and a design intent. That distinction matters twice
over: the team reopened forty issues on 2026-09-03 that had been closed as
complete but were found to be scaffolding, and now operates a standing rule
against telling users cloud sync works.

So the two vocabularies are not symmetric in weight. One is load-bearing and
under CI; the other is an unexecuted sketch. That asymmetry decides which is the
base and which is the layer. It does not license discarding either.

**Why one model must cover both.** The requirement is not a compromise between
two consumers — it is already in the brief:

- **§30 lists five endpoint types in one breath**: `LocalFilesystemEndpoint`,
  `ProviderEndpoint`, `RemoteServerEndpoint`, `CloudMappedDeviceEndpoint`,
  `ServiceEndpoint`. The split between a *provider* and a *remote server* is the
  brief's own, not an invention of this ADR.
- **§31 mixes protocol families and product families in a single list** — S3 and
  S3-compatible, WebDAV, FTP, FTPS explicit, FTPS implicit, SFTP, sitting beside
  Bunkr, object storage, full cloud drives, upload-only services and read-only
  providers. Any model that can express only one half of that list fails §31 as
  written.
- **§36's capability intersection is the mechanism that makes one interface safe
  across wildly different backends.** `ProviderCapability ∩ PlatformCapability ∩
  UserEntitlement ∩ RemotePolicy = EffectiveCapability`, answered per capability
  name from §35's list. A single interface is only defensible because callers are
  never permitted to assume a capability is present; they ask.

The failure mode of picking one vocabulary is concrete and asymmetric. Forcing
consumer drives into a protocol-only model gives them no account identity, no
natural home for a delta cursor or a share link, and credentials modelled as a
host-and-password pair they do not have. Forcing plain SFTP into a
provider-first, OAuth-shaped model gives it a fabricated "account", an
authorisation flow it does not use, and nowhere to put a port, a private key or
a known-hosts policy. Either way one integration is permanently second-class —
and under a provider-first model it would be the one that ships today.

Two further sections settle the account question independently of any consumer.
**§42 requires multiple accounts per provider immediately** and names the
singleton it forbids: `bunkrAccount`. **§73 forbids identifying a file by path
alone** and puts *account* in the identity tuple beside provider, remote ID,
parent, content generation, metadata generation and checksum state. An endpoint
model with no first-class account concept cannot satisfy §73 at all.

Finally, §23–§25 constrain how accounts are held rather than whether they exist:
endpoints are app-private or CloudMapped-shared; sharing passes endpoint
identity, scoped access and a secure credential reference — never copied secret
material (§24); and importing an application's private connection is an explicit
user act, never a silent migration (§25).

## Decision

**The `Endpoint` abstraction is keyed on transport and capability. OAuth-backed
consumer drives are modelled as an account and credential layer above it, which
resolves to the same endpoint interface.**

Two layers, named in the type vocabulary:

1. **`Endpoint`** answers *what does this speak, and what can it do*. It is keyed
   on transport — S3-compatible, SFTP, WebDAV, FTP/FTPS, a provider's own HTTP
   API, a local volume, another CloudMapped device — and its abilities are
   declared by a `ProviderManifest` (§32) as named `ProviderCapability` values
   drawn from §35.
2. **`AccountConnection`** answers *whose relationship with the far side is
   this*. It carries §42's fields verbatim — connection UUID, provider, remote
   account, friendly name, secure credential reference, settings, health,
   mount/domain mapping, enabled state — and holds a `CredentialReference`, never
   secret material.

The rules that follow, and that reviews enforce:

- **A consumer drive is an `AccountConnection` that resolves to an `Endpoint`.**
  It is not a different kind of thing. Dropbox resolves to a `ProviderEndpoint`
  whose manifest declares a delta feed, share links and trash; an S3 bucket
  resolves to a `ProviderEndpoint` whose manifest declares multipart, ranges and
  provider-side copy; an SFTP host resolves to a `RemoteServerEndpoint`. Callers
  above the endpoint interface see one shape.
- **Provisional: every remote endpoint carries exactly one `AccountConnection`,
  including protocol endpoints.** This is the intended default, not a settled
  invariant. An SFTP host with a user, a port and a key reference *is* an
  account; refusing to call it one produces an optional field that every call
  site must branch on, and under the default `LocalFilesystemEndpoint` is the
  only accountless case. The unsettled exception is anonymous or
  credential-less endpoints — §31's upload-only and read-only providers and
  public share-link destinations — which may force the rule to admit an
  accountless remote endpoint as well. Open question 7 holds that exception, and
  until it is answered the exact cardinality rule is provisional: nothing should
  be written to depend on the one-to-one relationship being absolute.
- **Never a singleton.** Connections are keyed by UUID and enumerated per
  provider from the first line of schema, per §42. There is no `bunkrAccount`,
  no "the" Dropbox account, and no provider-name-keyed dictionary anywhere.
- **Capability answers come only from `EffectiveCapability`** (§36), computed per
  capability name, with a denial carrying the layer that denied it. No caller
  branches on a provider's brand to decide what is possible.
- **Item identity is §73's tuple**, never a path: CloudMapped item UUID,
  provider, account, remote ID, logical item, parent, content generation,
  metadata generation, checksum state. The account is part of the identity, which
  is the second reason it cannot be an afterthought.
- **Endpoints are shared by grant, not by copy.** App-private and shared
  endpoints both exist (§23); a client application receives an `EndpointGrant`
  plus a `CredentialReference` (§24); importing an application's private
  connection is an explicit, user-initiated act (§25).
- **No consumer selects a transport.** A host application names an endpoint and
  an intent; whether that resolved to SigV4 multipart or an OAuth-bearer chunked
  session is CloudMapped's business alone, exactly as §27 already requires of
  executors.

**Where this departs from the brief's literal text.** Three departures, stated so
they read as choices rather than drift:

- **The brief never names an account layer as a concept.** §42 lists a
  connection's fields and §32 lists "authentication" as one manifest field, but
  no section draws two layers. `AccountConnection` is an addition by this ADR,
  made because §73 requires the account inside item identity and §42 requires
  multiplicity from day one. The brief is authoritative about intent; this is the
  smallest model that satisfies both sections.
- **§6, §7 and §10 mention WebDAV, but none of them establishes an incumbent
  WebDAV implementation to preserve.** §6 in particular names WebDAV only inside
  a conditional example — "*if* MeedyaConverter advertises…" — which is an
  illustration, not an assertion about shipped functionality. That is worth
  stating plainly, because an earlier reading of this ADR cited §6 as evidence
  that the application advertises WebDAV support, and it does not. The survey
  found zero matches for WebDAV, Bunkr or rclone in the surveyed revision of
  that repository, so the observed inventory contains no WebDAV. WebDAV
  therefore enters this model as a §31 roadmap transport — new work rather than
  a migration — and the module set justified by MeedyaConverter's real, shipped
  capability is S3 and SFTP.
- **§6 lists MeedyaManager among applications that already advertise cloud
  upload; it advertises the opposite in four separate documents.** The
  consumer-drive half of this model is therefore designed against a vocabulary,
  not against a user-facing promise. CloudMapped documentation must not describe
  that application's cloud capability as existing.

## Consequences

- **Two conceptual layers cost more than one.** Every endpoint question splits in
  two — which endpoint, and which account — across the schema, the grant model,
  the management UI (§26), the journal and the tests. A single-layer model would
  be materially smaller. It would also be wrong under §73, so the cost is
  accepted rather than avoided.
- **The capability intersection must be computed and surfaced honestly, not
  optimistically.** The tempting shortcut is to advertise a uniform surface and
  let unsupported operations fail at execution — which moves the failure past
  preflight to a point where bytes have already moved, and is precisely what §254
  forbids. Every capability is answered per name, every denial carries its
  originating layer (§83), and consumers shape their own interfaces from the
  answers (§15). That is per-provider, per-consumer work that never finishes.
- **Two of the four intersection terms cannot be fully computed today.**
  `RemotePolicy` depends on a backend that supports two of §145's ten
  capabilities on its released branch — **OG-2**, which blocks the policy term
  and is not closed here. `UserEntitlement` depends on plan and entitlement names
  that do not exist — **OG-9**. Both terms ship as clean seams with compiled
  defaults that work with no server and no licence server at all.
- **OAuth token lifecycle becomes CloudMapped's problem, and it is genuine new
  work.** There is nothing to lift: MeedyaConverter's "OAuth" is a hand-pasted
  access token with no redirect handler and no code-for-token exchange, and
  `mm-cloud` declares `oauth2` without ever importing it. A real broker means
  redirect handling, an authorisation-code exchange, refresh scheduling,
  revocation, per-account expiry state, and re-authorisation surfaced to the user
  without losing queued jobs. It also has a placement constraint: the File
  Provider extension has a short, system-managed lifecycle and never spawns
  anything (D-007), so token refresh must be brokered by the Agent or the
  Background Transfer Service, never performed in the extension.
- **Credential storage multiplies with accounts.** §42's multiplicity means N
  secrets per provider, each behind a `CredentialReference`, each independently
  grantable and revocable per client application (§22, §24). The closest
  precedent is MeedyaConverter's split model — secrets in the Keychain with
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, redacted metadata in
  UserDefaults — and the §25 import path must read its two Keychain services and
  two UserDefaults blobs without disturbing that repository's in-flight
  plaintext-to-Keychain migration.
- **`mm-cloud`'s vocabulary is not adopted wholesale, and that will read as a
  rejection.** `CloudCapabilities`' three booleans become named
  `ProviderCapability` values; `max_upload_bytes` becomes a `ProviderPolicy`
  limit, because §37 keeps *how much* separate from *whether*;
  `ConflictResolution`'s four cases belong to sync policy (§78), not to endpoint
  shape. Replacing that crate is cheap in dependency terms — nothing imports it —
  but its three disabled Cloud tabs and five hard-coded providers are a design
  intent someone will expect to be honoured, and nobody has designed the mapping.
- **An account layer invites exactly the failure §3 names.** "A set of
  provider-specific hacks" is the natural end state of per-provider authorisation
  quirks leaking upward. The only defence is discipline: behaviour is declared in
  a `ProviderManifest` and proven by the conformance suite (§151), and a provider
  that needs a code path of its own has failed review. This is an ongoing tax,
  not a one-off.
- **Item identity gets heavier to store, index and journal** than a path would
  be. Accepted deliberately: path identity breaks on rename, on case-insensitive
  volumes, and on providers where one name addresses two objects, and it is one
  of the standard ways synchronisation engines destroy user data.
- **Users get two failure vocabularies to understand.** "This account needs
  re-authorisation" and "this host refused the connection" are different
  problems with different fixes, and the interface must say which one happened
  rather than collapsing both into "connection failed".
- **The model is validated against `MockProvider` first, not Bunkr** (§231),
  because Bunkr's scope and terms-of-service position are unassessed (**OG-5**).
  The first provider the endpoint model is exercised against is therefore a
  deterministic fake, which is slower to feel real but is the only way to prove
  that no Bunkr assumption has leaked into Core.

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | Which endpoint shape does Bunkr actually take — a provider API with an account, or something closer to an upload-only service? Its scope and terms-of-service position are unassessed and §40 forbids CAPTCHA and Cloudflare circumvention and inactivity-policy evasion. | **OG-5** | Whether the first real provider validates this model, or `MockProvider` carries it alone. |
| 2 | What is the App Group identifier shared with MeedyaConverter? It is case-sensitive at codesign time and the estate already carries two bundle identifiers differing only by case. | **OG-6** | The §25 import path for that application's app-private connections, and any shared endpoint state between the two products. |
| 3 | Can the `RemotePolicy` term of §36's intersection be sourced for version 1 at all? | **OG-2** | One of four capability layers. The seam is specified here; its implementation is not, and this ADR does not close the gate. |
| 4 | What are the entitlement names the `UserEntitlement` term intersects over? Plans, pricing and billing provider are undecided. | **OG-9** | A second of the four layers. Compiled defaults stand in until it is answered. |
| 5 | How does this model map onto MeedyaManager's three Cloud UI tabs and five hard-coded consumer providers? Those tabs are hard-disabled and that application documents cloud storage as not implemented, so this is a design-intent mapping rather than a compatibility obligation — but it has not been designed. | — | The `AccountConnection` layer's obligations to that consumer. Carried as open question 12 in `docs/ARCHITECTURE.md`. |
| 6 | Which OAuth redirect mechanism does the broker use, and can any provider on the list be registered as a public client? A distributed desktop binary cannot safely hold a client secret, so authorisation-code flow with PKCE is the presumption — but per-provider registration terms have not been checked, and some providers require a confidential client. | — | The broker's design, and possibly whether a given consumer drive can be supported at all. |
| 7 | Do §31's upload-only and read-only providers, and public share-link destinations, genuinely carry an `AccountConnection`, or is an anonymous endpoint a real case the model must admit? Making it optional reintroduces the branch this decision removed; forcing an empty account is dishonest. | — | The exact cardinality rule stated under Decision. Not settled. |
