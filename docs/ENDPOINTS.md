# CloudMapped Endpoint Model

This document governs how CloudMapped names, authenticates, authorises, stores and identifies the places bytes come from and go to: the protocol-first shape of the model and the OAuth account layer that sits above it (D-004), the endpoint types, the distinction between an application's private endpoints and CloudMapped's shared ones, the grant model by which one application is allowed to use another's endpoint, the absolute rule that raw credential material never moves between applications, the explicit and never-silent import path, the multi-account data shape that must be correct from the first line of code, and the identity of a file once it is inside the system. No CloudMapped product code exists yet; every statement below is normative specification in the future voice and describes nothing that has been built. It uses the vocabulary fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) section 8 and adds no competing terms.

---

## 1. The shape of the model (D-004)

### 1.1 The decision

Decision **D-004** fixes the endpoint model as **protocol-first, with an OAuth account layer on top**. Neither half is optional and neither is a special case of the other.

**Protocol-first** means the base way to address a remote location is by its protocol coordinates — an S3 bucket at a region and endpoint URL, an SFTP host and port and path, a WebDAV collection URL, an FTPS host — and that a credential for such an endpoint is a protocol credential: an access key pair, an SSH key, a username and password. Nothing in that path requires an authorisation server, a redirect, a browser or a token refresh.

**The OAuth account layer on top** means that where a provider authenticates by delegated authorisation rather than by a static secret, CloudMapped adds the account lifecycle — authorisation, redirect handling, token exchange, refresh, scope sets, re-consent and revocation — as an additional authentication method on the *same* connection record, not as a second parallel model.

### 1.2 Why both, and why neither alone

The two applications CloudMapped must serve speak different vocabularies, and the survey of the estate makes clear that choosing one would make the other second-class.

| | MeedyaConverter | MeedyaManager |
| --- | --- | --- |
| **Vocabulary** | Protocol-first. S3 buckets, SFTP hosts, profiles resolved by UUID from a cloud-storage profile store and an SFTP profile store, driven by post-encode upload actions. | Consumer-OAuth-sync. Cloud provider, cloud file, change set, delta cursors, conflict resolution, sync configuration, five named consumer drive services. |
| **Maturity** | Approximately 7,356 lines of working, tested, CI-green cloud transfer code: a hand-written AWS SigV4 signer, real S3 multipart, chunked resumable upload for three consumer drives, and SFTP. This is the only cloud code in the estate that actually ships. | Scaffolding. Every authenticate, upload and download entry point returns an unsupported error, no crate in that workspace depends on the cloud crate, and all three cloud interface tabs are hard-disabled. Its own user-facing documentation tells users there is no cloud storage. |
| **What CloudMapped inherits** | A real migration obligation under §28, and a working protocol vocabulary that must not be broken. | No shipped promise to preserve, but an existing interface vocabulary and a set of user-visible tabs that a design has to map onto eventually. |

A protocol-only model would have no home for the delegated-authorisation lifecycle the consumer drives require, and would leave MeedyaManager's entire vocabulary unrepresentable. A provider-and-OAuth-only model would make the only shipping integration in the estate — a bucket, a key pair, a host and a key — an awkward special case, and would import a five-hard-coded-providers assumption that §3 explicitly forbids. Serving both is also what keeps §36's capability intersection honest: capability is declared per provider from one enumeration regardless of how that provider authenticates.

It follows that no CloudMapped type may be named or shaped around delegated authorisation. There is no `OAuthAccount` type. There is one `AccountConnection`, and OAuth is one value of its authentication method.

### 1.3 The three layers

```text
  LAYER 3   EndpointGrant       Who may use this endpoint, with which scopes,
            (0..n per endpoint) granted by the user, inspectable and revocable.   §22–§24

  LAYER 2   AccountConnection   Which authenticated relationship this endpoint
            (1 per endpoint,    speaks through. Carries identity and state,
             shared by many)    never secret material. Multiple per provider.     §42

  LAYER 1   Endpoint            Where the bytes are, in protocol terms:
                                type, coordinates, container, path.               §30
```

Reading the layers:

- **An `Endpoint` is a location, not a relationship.** Two buckets reached through one set of credentials are two endpoints over one connection. Renaming an endpoint changes nothing about authentication.
- **An `AccountConnection` is a relationship, not a secret.** It records who CloudMapped is talking to and how, and holds a `CredentialReference` — an opaque handle — in place of the secret itself.
- **An `EndpointGrant` is an authorisation, not a copy.** It says that a named `ClientApplication` may use an endpoint within a set of scopes. It never conveys credential material, and it never conveys the ability to read credential material.
- **A `LocalFilesystemEndpoint` has no `AccountConnection`.** It is authorised by the operating system's own mechanisms, which on macOS means a security-scoped bookmark held by the process that was granted access.

---

## 2. Endpoint types (§30)

§30 names five endpoint types. They are a closed set for version one; a new type is a specification change, not a provider change.

| Type | Addresses | Authentication | Notes |
| --- | --- | --- | --- |
| `LocalFilesystemEndpoint` | A directory or file on this device. | Operating-system access, not a `CredentialReference`. | Sandbox status decides what is reachable; a security-scoped bookmark is the durable form of the grant. Path is still not identity — see section 9. |
| `ProviderEndpoint` | A container and path inside a provider that CloudMapped implements natively, resolved through an `AccountConnection`. | Whatever the `ProviderManifest` declares (§32) — key pair, bearer token, OAuth grant. | Bunkr, S3 and S3-compatible object storage, consumer drives, upload-only and read-only services, and `MockProvider` (§31). Bunkr's scope is **OG-5** and unassessed. |
| `RemoteServerEndpoint` | A host, port and path reached over a generic transport protocol. | Protocol credential — password, SSH key, client certificate — behind a `CredentialReference`. | FTP, explicit FTPS, implicit FTPS, SFTP, WebDAV (§87–§89). SFTP is not FTP over SSH and must not share its implementation (§31). Plain FTP must carry a security warning (§87), and a changed SSH host key is never silently accepted (§89, §160). |
| `CloudMappedDeviceEndpoint` | Another CloudMapped installation, addressed by its device identity (§92). | Device keypair and registration state, not a provider credential. | Roadmap only (§91). The model must not preclude it and must not pretend it exists. |
| `ServiceEndpoint` | A CloudMapped runtime or shared service that can accept a durable job (§19). | The integration protocol's own authenticated local IPC (§114). | This is the Mode B target, not a storage location. It is an endpoint so that a job can name where it was submitted. |

The line between `ProviderEndpoint` and `RemoteServerEndpoint` is that a provider has a `ProviderManifest` describing its own capabilities, limits, terminology, health and API provenance (§32, §34), whereas a remote server is described by the protocol plus runtime feature detection. An S3-compatible service is a `ProviderEndpoint` because there is a manifest for it; a bare WebDAV server is a `RemoteServerEndpoint` because there is not.

---

## 3. `AccountConnection` — multiple accounts from day one (§42)

### 3.1 The rule

§42 is unusually direct: the data model supports multiple accounts per provider **immediately**, and a singleton such as `bunkrAccount` is never designed. This is not a feature to be added later. A singleton is not a smaller version of a multi-account model; it is a different model, and every consumer of it — the endpoint table, the credential store, the sync journal, the File Provider domain map, the user interface, the receipts — encodes the assumption in a way that is expensive and dangerous to unwind afterwards.

Concretely, the following are forbidden at every layer, including in prototypes and mock implementations:

- A field, key, singleton, default or configuration entry naming one account for a provider.
- A credential-store key derived from the provider identifier alone.
- A File Provider domain identifier derived from the provider identifier alone.
- A user-interface path that can reach only one account per provider.
- Any assumption that two endpoints on the same provider share credentials, quota, limits or health.

There is house precedent for getting this right: the shipping sibling application already keys its cloud and SFTP credentials by profile UUID rather than by service name, which is the correct non-singleton shape even though that application does not present it as multi-account.

### 3.2 The record

| Field | Type | Notes |
| --- | --- | --- |
| `id` | Connection UUID | The identity. Stable for the life of the connection, never derived from the provider, the account name or anything a user can edit. |
| `provider` | Provider identifier | The stable identifier from the `ProviderManifest` (§32), or the protocol identifier for a `RemoteServerEndpoint` connection. |
| `remoteAccount` | Provider-shaped account identity | What the remote calls this relationship: an account or tenant identifier, an S3 access key identity and region, an `user@host`. Recorded for display, matching and duplicate detection — never as the primary key. |
| `friendlyName` | User-supplied string | User-facing, freely editable, **not unique**, and never load-bearing. Renaming re-keys nothing. |
| `authenticationMethod` | Enumeration | `anonymous`, `usernamePassword`, `apiKeyPair`, `sshKey`, `bearerToken`, `oauth2`. Only `oauth2` carries the delegated-authorisation lifecycle in section 4. |
| `credential` | `CredentialReference` | An opaque handle to a secret in the operating-system credential store. The record never contains the secret, and the record is never the place a secret is recovered from (§24, §255). |
| `settings` | Provider- and protocol-scoped configuration | Region, endpoint URL, path style, port, passive or active mode, keepalive, TLS mode, chunk preferences, transfer profile. Non-secret by construction; anything secret is a `CredentialReference`. |
| `health` | Connection health state | Drawn from §149's states: healthy, degraded, rate limited, authentication required, maintenance, API incompatible, disabled remotely, deprecated, retired. Per connection, never per provider — one account being rate limited says nothing about another. |
| `domainMapping` | Optional File Provider domain reference | §42's mount/domain mapping. Present only where this connection is surfaced as a drive; absent for connections used only for transfers. |
| `enabled` | Boolean | User-controlled. Distinct from `health` and distinct from a remote-policy denial: a user disabling a connection, a provider being down, and MWBM policy turning a provider off are three different states with three different messages (§83, §146). |
| `owner` | Ownership record | See section 5. Either a named `ClientApplication` (app-private) or CloudMapped itself (shared). |
| `provenance` | Origin record | How this connection came to exist: created here, or imported from a named application on a named date with the user's explicit consent (§25). |

### 3.3 Duplicate connections are permitted

Two connections may legitimately point at the same remote account — for example one scoped narrowly for an automated job and one for interactive use. CloudMapped must detect the overlap and tell the user, because it affects quota, rate limiting and account cooldown (§39), but it must not refuse the second connection or silently merge the two. Merging connections is a destructive operation on credentials and grants, and destructive operations are never implicit.

---

## 4. The OAuth account layer

Where `authenticationMethod` is `oauth2`, the connection additionally carries a lifecycle that no other method needs. This is the layer D-004 puts "on top"; it must never leak downward and make the protocol-first cases more complicated.

| Concern | Requirement |
| --- | --- |
| **Authorisation** | CloudMapped performs a real authorisation-code flow with a redirect handler and a code-for-token exchange. It does not ask the user to paste an access token into a text field. The shipping sibling application's current "OAuth" is exactly that paste, with no redirect handler and no exchange; replacing it is a genuine improvement and part of §28's migration, not a lateral swap. |
| **Refresh** | Token refresh is the runtime's responsibility and is invisible to every consumer. A consumer never sees a token, never refreshes one, and never fails because one expired. |
| **Scope** | The provider-side scope set requested at authorisation is recorded on the connection and is an input to `ProviderCapability` — a connection authorised for read-only scopes cannot advertise upload, whatever the provider is capable of in general. |
| **Re-consent** | Expiry, revocation at the provider, or a scope change puts the connection into `authenticationRequired` health with a user-facing reason (§83). It never silently degrades to a partial sync and never deletes local data. |
| **Revocation** | Removing a connection revokes at the provider where the provider supports it, and always destroys the local credential. Failure to revoke remotely is reported, not swallowed. |
| **Client secrets** | §160 forbids embedding production server secrets in the product. A public client with PKCE is therefore the only shape a desktop binary can honestly ship for providers that permit it. Providers that require a confidential client need a different answer, and that answer is not settled here — see the open questions. |

---

## 5. App-private and shared endpoints (§23)

§23 requires both, and ownership is an axis orthogonal to endpoint type: any of the five types may be private or shared.

| | App-private endpoint | Shared endpoint |
| --- | --- | --- |
| **Owner** | One named `ClientApplication`. | CloudMapped. |
| **Example (§23)** | MeedyaConverter → S3 Media Archive. | CloudMapped → SFTP Archive. |
| **Visible to** | Its owning application, and CloudMapped Desktop's management interface for the purpose of *inspection and consent*, never automatic use. | Any application holding a grant. |
| **Usable by** | Its owner, and anyone the user has explicitly granted (section 6). | Any application holding a grant with the necessary scopes. |
| **Created by** | The owning application, through the SDK, or by CloudMapped on that application's behalf. | The user, in CloudMapped Desktop or the CLI. |
| **Survives** | The owning application's uninstall only if the user chose to keep it; otherwise it is removed with its credential. | Independently of any one application. |

Two rules follow and both are load-bearing:

- **App-private is the default.** An endpoint an application creates is private to it until the user says otherwise. There is no configuration that makes new endpoints shared by default, because that would turn a user's silence into consent.
- **Shared does not mean usable.** A shared endpoint still requires a grant per consuming application. "Shared" describes ownership, not permission.

Where CloudMapped is not installed and a host application is running the bundled runtime in its own process (Mode A), every endpoint it holds is necessarily app-private and there is nothing to share it with. The model must produce the same records in both cases so that a later CloudMapped installation finds a coherent store rather than a special case.

---

## 6. Grants and scoped access (§22–§24)

### 6.1 `EndpointGrant`

An `EndpointGrant` is the only mechanism by which one application uses an endpoint it does not own. It is a first-class, persisted, inspectable record — never an implicit consequence of installation, co-location, App Group membership or code signature.

| Field | Notes |
| --- | --- |
| `id` | Grant UUID. |
| `endpoint` | The endpoint being granted. Never a provider, never a connection, never "all endpoints". |
| `grantee` | The `ClientApplication` identity (§21): client identifier, display name, publisher, version, protocol version. The ability to open a socket is not identity (§21, §114). |
| `scopes` | A subset of `ClientScope`, never the full set by default. |
| `pathRestriction` | Optional container or prefix restriction within the endpoint, so that "use this bucket" can be narrowed to "use this prefix". |
| `grantedBy` | The user, and the interface through which consent was given. |
| `grantedAt`, `expiresAt` | Expiry optional; where present, expiry is enforced by the runtime, not by the grantee. |
| `state` | Active, expired or revoked. Revoked grants are retained for audit, never deleted (§82). |
| `lastUsedAt` | So that the user can see which grants are dormant and revoke them with confidence. |

### 6.2 Scopes (§22)

| Scope | Permits |
| --- | --- |
| `endpoint.list` | Enumerating endpoints the caller is entitled to see. |
| `endpoint.use` | Naming an endpoint as the source or destination of an intent. |
| `transfer.submit` | Submitting a `TransferIntent`. |
| `transfer.read` | Reading the state and receipts of the caller's own jobs. |
| `transfer.cancel` | Cancelling the caller's own jobs. |
| `share.create` | Creating a provider share link, where the provider supports it. |
| `provider.metadata.read` | Reading manifests, capabilities and limits for interface construction. |

§22's prohibitions are restated here as invariants of the model, because they are the point of having scopes at all. **No combination of scopes ever permits a host application to** retrieve a provider password, read stored credentials, read another application's jobs, modify unrelated sync jobs, or delete arbitrary remote data. There is deliberately no credential-reading scope in the enumeration; adding one would be a specification change requiring an ADR and a security review, and the correct answer to any requirement that seems to need one is a narrower scope, not a wider grant.

`transfer.read` and `transfer.cancel` are scoped to the caller's own jobs. Reading or cancelling another application's jobs is a CloudMapped Desktop and CLI capability exercised by the user, not a capability an application can hold.

### 6.3 The user's three verbs (§24)

The user must be able to **grant**, **inspect** and **revoke**. Each has a concrete obligation:

- **Grant** is an affirmative act on a specific endpoint for a specific application with a specific scope set. It states plainly what the application will be able to do, and it defaults to the narrowest scope set that satisfies the request.
- **Inspect** means one place lists every grant: which application, which endpoint, which scopes, when granted, when last used. This is a product requirement of CloudMapped Desktop and a data requirement of the platform, and the platform must expose it whether or not the desktop product is installed.
- **Revoke** takes effect immediately. In-flight operations under a revoked grant are stopped at the next safe point rather than mid-write, because §254 does not permit sacrificing data integrity to make a revocation instantaneous. A revocation that must wait is shown as pending, and its completion is reported.

---

## 7. Credential material never moves (§24, §255)

This is the hardest rule in the document and it admits no exception for convenience.

> **Raw credentials are never copied between applications. What is shared is endpoint identity, scoped access and a secure credential reference (§24).**

| Concept | What it is | What it is not |
| --- | --- | --- |
| `CredentialReference` | An opaque handle naming a secret in an operating-system credential store, meaningful only to the runtime that can resolve it. Passed freely in records, jobs, receipts and logs. | A secret, an encoded secret, a wrapped secret, or anything from which a secret can be derived. |
| Resolution | Happens inside the runtime, at the moment of use, in the process performing the transfer, against the credential store the operating system guards. | Something a consumer requests, receives, caches, or can trigger for an endpoint it has no grant on. |
| Sharing | An `EndpointGrant` plus the endpoint's `CredentialReference`. The grantee can *cause* the credential to be used; it can never *see* it. | Writing the secret into a second application's Keychain, App Group container, configuration file, environment variable or IPC message. |

Supporting rules, each of which has to be true for the main rule to hold:

- **No plaintext secrets at rest, anywhere** (§160). Connection settings are non-secret by construction; anything that turns out to be secret becomes a `CredentialReference` rather than an encrypted field in the settings blob.
- **Never log a credential** (§160), and never log a value from which one can be reconstructed. Structured logs and diagnostics carry the `CredentialReference` identifier, which is safe precisely because it is meaningless outside the credential store.
- **The CLI is held to the same rule** (§117): secrets are never accepted as command-line arguments, never echoed, and never written to shell history or a job file.
- **A `TransferReceipt` records the reference, not the secret** (§20).
- **A shared runtime does not become a credential oracle.** Mode B's IPC surface has no operation that returns credential material, and adding one would defeat the entire scope model (§114).

---

## 8. Importing another application's connection (§25)

### 8.1 The rule

§25 permits CloudMapped Desktop to offer, after it is installed, either *"Import MeedyaConverter's S3 Archive into CloudMapped"* or *"Make this connection available to other MWBM applications"*. It then states the constraint that governs the whole feature: **this must be explicit; do not silently migrate credentials.**

Every one of the following must hold:

| Requirement | Meaning |
| --- | --- |
| **User-initiated** | Import is never a consequence of installation, first launch, update, or discovering that another application's store exists. Discovery may *offer*; it never *acts*. |
| **Per connection** | Consent is given for one named connection at a time. There is no "import all", and there is no remembered answer applied to connections the user has not seen. |
| **Fully disclosed** | Before consent, the user is told which application the connection comes from, what it addresses, which credential store will be read, and what CloudMapped will hold afterwards. |
| **Non-destructive by default** | The source application keeps working. Import copies the *connection record* and re-establishes CloudMapped's own credential holding; it does not delete the source application's configuration, and it does not disable that application's feature. Removing the original is a separate, later, explicit act. |
| **Provenance-recorded** | The resulting `AccountConnection` records that it was imported, from where, and when. This is what makes a later "remove the original" safe to reason about. |
| **Reversible** | An import can be undone, leaving the original application exactly as it was. |
| **Never a downgrade** | If the source stores a secret in a weaker form than CloudMapped requires, import stores it correctly; it never adopts the weaker form to preserve compatibility. |

The converse direction — publishing an app-private endpoint for other MWBM applications — is the same act seen from the other side, and carries the same requirements plus the grant model in section 6. Publishing an endpoint does not grant it to anyone; it makes it grantable.

### 8.2 The worked case, honestly stated

§25's example is the one integration that actually exists, and the verified survey shows it is harder than the sentence suggests. Importing that application's S3 archive means reading a store split across **two Keychain services** — one for API keys and one for SFTP, the latter keyed by profile UUID with device-only accessibility — **two user-defaults blobs** holding the cloud-storage and SFTP profiles, and **one JSON file** under that application's Application Support directory. It must do so **without disturbing an in-flight security migration** in that repository that moves plaintext SFTP secrets into the Keychain when a particular settings view is loaded.

Three consequences for the design:

- **Import is a provider-specific adapter, not a generic reader.** It belongs behind an interface with one implementation per source application, versioned against that application's storage layout, and it must tolerate a partially migrated store.
- **It is read-only against the source.** It never writes to, repairs, or "tidies" the source application's store, because doing so would collide with that application's own migration.
- **Whether it can read the source at all depends on an unsettled input.** Cross-process access to another application's Keychain items requires an agreed access group, and the App Group identifier shared with that application is **OG-6** — case-sensitive at codesign time, and the estate already carries two bundle identifiers differing only by case. Until OG-6 is settled, the fallback shape is a user-mediated export from the source application and import into CloudMapped, which satisfies §25's explicitness requirement at the cost of convenience. This document does not choose between them.

§28's nine-step migration procedure governs the code-level side of retiring the source application's own upload implementation afterwards, and its final step — remove duplicate code only after a validated replacement — is the one that must not be skipped.

---

## 9. Reusable endpoint-management interface components (§26)

§26 asks for reusable native components so that a host application can offer *Manage Destinations* without reimplementing every provider's settings interface, while keeping its own user experience native and not pushing users into a different full-screen product.

| Requirement | Consequence for this model |
| --- | --- |
| Components are driven by data, not by hard-coded provider lists. | They render from `ProviderManifest` (§32) — terminology, authentication method, settings schema, capabilities, limits, health, support state — so that adding a provider adds no interface code. |
| Components respect capability. | What they offer comes from `EffectiveCapability`, not from the provider's abstract abilities. See [`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md). |
| Components work in Mode A. | They function with the bundled runtime and no CloudMapped installation present, because §6 forbids requiring the desktop product for another application's advertised feature. |
| Components are embeddable, not a takeover. | They present as a panel, sheet or section within the host's own interface. Launching CloudMapped Desktop is an option the user may take, never a step the host forces. |
| Components never expose credentials. | Editing a credential means replacing it; there is no "reveal" affordance, and the components have no path to the secret (section 7). |
| Accessibility is part of the component contract. | §135 applies to reusable components exactly as it applies to the desktop product; a host application inherits accessibility rather than having to add it. |

Whether these components can be distributed beyond first-party applications depends on the Runtime and Integration SDK licence, which is **OG-8** and deferred as a commercial decision.

---

## 10. File identity (§73)

### 10.1 Never path alone

§73 is a one-line rule with wide consequences: **a path is not an identity.** Paths are renamed, moved, case-folded, normalised differently by different filesystems, reused after deletion, and duplicated across accounts. A model that keys on path will, given enough time, overwrite one file with another and call it a successful sync. §254 makes that outcome unacceptable, so the identity model has to carry the load instead.

### 10.2 The identity tuple

Every item CloudMapped tracks carries all of the following. None is optional, and none alone is sufficient.

| Element | Purpose |
| --- | --- |
| CloudMapped item UUID | The local, stable identity. Survives rename, move, re-parenting and provider-side identifier changes. |
| Provider | Which provider implementation this item lives in. |
| Connection UUID | **Which account.** This is what makes the same remote identifier under two accounts two different items, and it is the element a singleton account model destroys. |
| Remote identifier | The provider's own identifier for the item, where the provider has one. Where it does not, the model records that absence explicitly rather than substituting the path. |
| Logical item | The user-meaningful thing the item represents, which may map to several physical objects — a multipart upload, a chunked object, an encrypted container. |
| Parent | The containing item, as an identity rather than a path segment. |
| Content generation | `ContentVersion` — the identity of the bytes at a point in time (§44, §72). |
| Metadata generation | `MetadataVersion` — versioned independently, because metadata changes without content changing and the File Provider requires the two to be separable (§44). |
| Checksum state | What is known about the item's checksums and how it was learned: absent, provider-supplied, locally computed, verified against the remote. |

The path is a *derived, display-and-addressing* attribute of an item. It is recomputed from the parent chain, it is never the join key in the database, and a change of path is a metadata event rather than a new item.

### 10.3 What this enables

- **Change detection without unnecessary hashing** (§72): compare stable identifiers and versions first, then metadata version, size and timestamps, then a provider checksum, then a local checksum, then a chunk map. Hashing is the last resort, not the first move.
- **The File Provider contract** (§44): replicated File Provider extensions require stable item identifiers, separable content and metadata versions, and sync anchors. Path-keyed identity cannot supply any of them.
- **Safe rename and move**: a rename is one metadata event on one identity, not a delete and a create — which is what a path-keyed model would infer, and what would cause a mirror to delete the remote copy.
- **Honest conflict detection** (§78): two edits to one identity is a conflict; two files at one path is an identity question that must be answered before it can be called a conflict.

Remote filenames are never trusted (§160). A name arriving from a provider is treated as untrusted data at every point where it could become a path, a shell argument or a filesystem operation, and filename mapping is an explicit transform in the pipeline (§98) rather than an implicit normalisation.

---

## 11. Persistence entities this model requires (§155)

The endpoint model contributes the following to the entity set §155 lists. They are named here so that the schema work has one source, not so that a schema is being fixed now.

| Entity | Holds |
| --- | --- |
| `client_applications` | §21 identity: client identifier, display name, publisher, version, protocol version, first seen, last seen. |
| `account_connections` | Section 3.2's record. Never a secret. |
| `endpoints` | Type, coordinates, container, path, connection reference, ownership, enabled state. |
| `endpoint_grants` | Section 6.1's record, including revoked grants retained for audit. |
| `remote_items` | Section 10.2's identity tuple. |
| `content_versions`, `metadata_versions`, `sync_anchors` | Change detection and File Provider state. |

Credentials appear in none of them. They live in the operating-system credential store, and these tables carry only `CredentialReference` handles. Metadata corruption in any of these tables must lead to snapshot, recovery, rebuild and provider reconciliation — never to a destructive guess (§156).

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | What is the App Group identifier shared with MeedyaConverter? It is case-sensitive at codesign time, and the estate already carries two bundle identifiers differing only by case. | **OG-6** | Direct cross-process reading of that application's credential store in section 8.2, and therefore whether import is adapter-driven or user-mediated export. The §25 explicitness rule holds either way. |
| 2 | Is Bunkr genuinely in scope for version one, and has its terms-of-service position been assessed? | **OG-5** | Whether a Bunkr `ProviderEndpoint` and its authentication shape can be specified at all. Nothing else in this document depends on it. |
| 3 | Under what licence are the Runtime and Integration SDK distributed? | **OG-8** | Whether §26's reusable endpoint-management components are first-party-internal or a distributable surface, and therefore how hard their contract boundary must be. |
| 4 | For providers that require a confidential OAuth client, where does the client secret live? §160 forbids embedding production server secrets in the binary, so a public client with PKCE is the only shape a desktop application can honestly ship — and not every provider permits it. | — | Section 4's authorisation flow for those specific providers. Needs a per-provider assessment; no house precedent exists, because the shipping sibling application does not perform a token exchange at all. |
| 5 | Is an `AccountConnection` scoped to a device or to a CloudMapped account? §139 places provider connections beneath the CloudMapped account and its devices, which implies portability; the house credential pattern uses device-only Keychain accessibility, while a different sibling deliberately uses iCloud Keychain as a cross-device transport. These give opposite answers. | — | Whether device sync (§91) carries connections, and what "restore on a new Mac" means. Not settled here. |
| 6 | Does `endpoint.list` reveal shared endpoints an application has no grant on? Enumerating what exists and being permitted to use it are different permissions, and §22 does not separate them. | — | The exact semantics of one scope. A conservative reading — list only what is granted, plus what the user is actively choosing in a picker — is the safer default but is not chosen here. |
| 7 | How does D-004's model map onto MeedyaManager's existing consumer-OAuth-sync vocabulary and its three currently hard-disabled cloud tabs? That application has no shipped cloud promise to preserve, but it does have an existing interface contract. | — | The eventual integration design for that application. Carried forward from [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 12; not settled by this document either. |
| 8 | When a grant is revoked during an in-flight transfer, how long may the safe-stop take before the user is told it is still running? Section 6.3 requires a safe point rather than a mid-write abort, but does not put a number on it. | — | A user-facing timing guarantee only. The data-safety rule is unaffected. |
