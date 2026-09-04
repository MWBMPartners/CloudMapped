# CloudMapped Bunkr API Research Record

This document is the research record §41 requires for Bunkr: the register in which every Bunkr endpoint, method, authentication requirement, parameter, request shape, response shape, pagination rule, rate limit and error is written down together with its source, the date it was observed and how much confidence that observation carries. It governs *how that record is kept and what may be written into it* — it is not an implementation guide, and it does not describe a Bunkr integration, because none has been designed, researched or built. **At the time of writing the register is empty.** No research has been carried out, no source has been reviewed, no licence has been checked and no endpoint has been observed. Bunkr's scope and terms-of-service position are unassessed and blocked on **open gate OG-5**, and this document does not settle that gate.

---

## 1. Status

| Question | Answer today |
| --- | --- |
| Is any Bunkr API detail verified? | **No.** Zero entries. |
| Has any public source been reviewed? | **No.** |
| Have the licences of the candidate sources been checked? | **No.** |
| Is Bunkr's terms-of-service position assessed? | **No — OG-5.** |
| Does a `BunkrProvider` exist? | No. No CloudMapped product code exists at all. |
| Is Bunkr confirmed in scope for version one? | **No — OG-5.** §40 names it as the first provider; whether that survives the legal assessment is the owner's decision, not this document's. |

The verified survey of the MWBM estate found **zero occurrences of Bunkr in any sibling repository** — no client, no notes, no partial implementation, no prior research. There is nothing internal to draw on. Every fact in this register will have to be established from scratch, under the procedure in section 4.

> **The rule this document exists to enforce:** an empty register is correct and safe. A register populated from memory, inference, plausibility or another project's code would be **actively dangerous** — it would send a transfer engine that moves user data against endpoints nobody has confirmed exist, with limits nobody has measured, under a legal position nobody has assessed. Nothing is written below section 6 until it has been observed and attributed.

---

## 2. Prohibitions (§40)

These are recorded first because they constrain what research is even permitted, not only what implementation is permitted. They are absolute, they apply to research and to production code equally, and no schedule pressure relaxes them.

| Prohibition (§40) | What it forbids in practice |
| --- | --- |
| **Do not bypass CAPTCHA.** | No automated solving, no third-party solving service, no token replay, no headless-browser flow whose purpose is to get past a human-verification challenge. If an operation requires a CAPTCHA, CloudMapped either performs it with the user present and in control, or does not perform it. |
| **Do not circumvent Cloudflare.** | No challenge-solving, no fingerprint spoofing to defeat bot detection, no TLS or header impersonation intended to look like a browser CloudMapped is not, no proxy rotation to escape a block. A Cloudflare challenge is a signal that the operator does not want this traffic; the correct response is to stop, not to disguise it. |
| **Do not evade rate limits.** | No rotating addresses, no distributing a single account's load across connections to raise its effective ceiling, no ignoring `Retry-After`, no re-authenticating to reset a counter. CloudMapped's own limiter must sit *below* the provider's published or observed ceiling, not probe the edge of it. |
| **Do not artificially access data to evade an inactivity policy.** | No synthetic reads, keep-alive fetches, scheduled touches or background traffic whose only purpose is to persuade the provider that an account or album is active. If retention depends on activity, the user is **warned** (section 5); the policy is not defeated on their behalf. |

Two consequences follow that are easy to miss:

- **A prohibition that blocks an operation blocks the operation, not the prohibition.** If Bunkr enumeration turns out to require passing a Cloudflare challenge, then CloudMapped does not implement Bunkr enumeration. It does not implement a workaround and document it as a caveat.
- **These rules are not Bunkr-specific.** They are already recorded as a general constraint on every provider in [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 12. Bunkr is where they were written down first, because Bunkr is where the temptation is expected to be greatest.

---

## 3. Provider legal responsibility (§228) and OG-5

§228 places three limits on what CloudMapped may say about any provider, and they bind the Bunkr integration before a single request is designed:

| §228 requirement | What CloudMapped must not do |
| --- | --- |
| **Do not imply permanent storage where the provider does not guarantee it.** | No interface language, marketing copy, documentation or default setting that presents Bunkr as an archive, a backup destination or durable storage, unless Bunkr's own terms say so — which is unknown. Where a retention or inactivity policy exists, it is surfaced, not smoothed over. |
| **Do not imply guaranteed third-party uptime.** | No availability claim CloudMapped cannot keep. Provider health is observed and reported honestly (§149); it is never presented optimistically. |
| **Do not imply provider endorsement.** | CloudMapped is not affiliated with, endorsed by or partnered with Bunkr unless and until someone says so in writing. Naming, iconography and copy must not suggest otherwise. |
| **Provider terms remain controlling.** | Bunkr's terms of service govern the user's relationship with Bunkr. CloudMapped cannot grant a user a right the provider does not, and must not be built in a way that assumes it can. |

**OG-5 blocks everything in this document that is not procedure.** The gate is *Bunkr scope and terms-of-service position*. What it blocks and what it does not:

| Blocked while OG-5 is open | Not blocked |
| --- | --- |
| Populating the register in section 6 with real observations. | Fixing the register's format, columns and confidence vocabulary — this document. |
| Designing, writing or testing a `BunkrProvider`. | Building `MockProvider` first, which §231 requires anyway. |
| Provisioning a Bunkr test account, or running any conformance probe against Bunkr ([`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md)). | Building the conformance suite itself against `MockProvider`. |
| Declaring a `ProviderManifest` for `bunkr`, including its capabilities, limits and terminology. | Specifying what a manifest must contain, which is already done. |
| Any statement to a user about what Bunkr can do. | Stating plainly, as here, that it is unassessed. |

The options in front of the gate, stated without choosing between them, are: **(a)** assess the terms of service and proceed with Bunkr as §40's first provider; **(b)** assess and conclude that some operations are permissible and others are not, implementing only the permissible subset and declaring the rest unsupported in the manifest; **(c)** defer Bunkr and make a different provider first, with `MockProvider` and §237's roadmap set — FTP, FTPS, SFTP, WebDAV, S3-compatible, rclone backend — supplying the first real target instead; **(d)** drop Bunkr from scope entirely. This document does not pick one. The architecture already tolerates all four, because §231 requires `MockProvider` to be built first and §3 forbids the platform from being Bunkr-shaped.

---

## 4. Research procedure (§41)

### 4.1 Permitted sources

§41 names three public sources that may be reviewed *where useful*. They are recorded here as **candidates whose licences have not been checked**, and nothing else is known about them:

| Source | Named in | Licence | Reviewed | Notes |
| --- | --- | --- | --- | --- |
| `sn0w12/bunkr-client` | §41 | **Not checked** | **No** | Nothing is known about its content, currency or accuracy. |
| `debiplobi/bunkr-uploader` | §41 | **Not checked** | **No** | Nothing is known about its content, currency or accuracy. |
| Bunkr functionality within `cyberdrop-client` | §41 | **Not checked** | **No** | Only the Bunkr-related functionality is in scope; the rest of that project is not. |

Sources beyond these three are permissible where they are public, lawful to read and responsibly obtained — Bunkr's own published documentation first, if any exists. Sources that are **not** permissible: anything obtained by circumventing an access control, anything under an NDA, anything scraped from another user's account, and any observation of traffic that is not CloudMapped's own or a consenting test account's.

### 4.2 Licence check comes first (§41, §105)

> **Check the licence before reading the code, not after.** §41 says "check licences" and "do not copy incompatible code" in that order, and the order is the point. A reviewer who has read a copyleft implementation and then writes a CloudMapped implementation of the same behaviour has a provenance problem that cannot be undone by good intentions.

The sequence is fixed:

1. **Identify the licence** of the source, from its repository, before opening any source file. If there is no licence, treat it as **all rights reserved** — the absence of a licence is not permission.
2. **Record it** in the table in section 4.1 and, if any component is ever bundled, in `docs/DEPENDENCIES.md` and `THIRD_PARTY_NOTICES.md` with the fields §105 requires: component, purpose, version, licence, source, bundled or external, platforms, security-update path, replacement strategy.
3. **Decide compatibility against D-001.** CloudMapped is a proprietary product. A permissive licence is generally compatible for *reference*; a strong copyleft licence is not compatible with copying into a proprietary codebase, and a licence that is unclear is treated as incompatible until it is clear. The Runtime and Integration SDK licence is separately undecided (**OG-8**), which can only make this stricter, never looser.
4. **Only then read**, and only for the purpose the next subsection allows.

### 4.3 What may be taken from a source, and what may not

| May be taken | May not be taken |
| --- | --- |
| **Factual observations about the remote service**: that an endpoint exists, what method it takes, what a field is called, what a status code means. Facts about a third party's public interface are not the source project's property. | **Code.** No copying, no transliteration from one language to another, no "inspired by" reproduction of a distinctive implementation, from any source whose licence is incompatible or unchecked. |
| **A pointer to what to verify.** A source is a hypothesis generator. Every claim it makes enters the register at the lowest confidence level until CloudMapped observes it independently. | **A source's own abstractions** — its class structure, its retry policy, its naming, its error taxonomy. Those are the author's creative work, not facts about Bunkr. |
| **The knowledge that something is worth measuring** — a size threshold, a pagination style, a rate ceiling. | **A source's assertion as a verified fact.** An observation copied from a third-party README has confidence `Reported`, never `Confirmed`, no matter how confident the README sounds. |

### 4.4 Observation discipline

- **Use a dedicated account.** §150 forbids testing against customer content, and the same rule applies to research: observations come from an account provisioned for the purpose. While OG-5 is open, no such account may be provisioned.
- **Stay inside the prohibitions in section 2 at all times**, including during research. Research is not an exemption from §40.
- **Be conservative with traffic.** Research probes are low-rate, sequential and stop at the first sign that the operator does not want them. A rate limit encountered during research is a finding to record, not an obstacle to work around.
- **Record what actually happened**, including the failures. An endpoint that returned an error is a real observation and belongs in the register.
- **Never record a credential.** H-3 and H-4 in [`SECURITY.md`](SECURITY.md) apply to this document as much as to a log line: no tokens, no cookies, no signed URLs, no session identifiers, no request captures containing any of them. A captured request pasted into this file with an `Authorization` header intact is a security incident, not documentation.

---

## 5. Expectations to verify (§40) — none of these are facts

§40 states a set of expected semantics. They are **expectations, not observations**, and the brief itself frames them as "expected semantics currently include". They are reproduced here as the hypothesis list that section 4's procedure exists to test. **Every row is unverified.** No row may be relied on by any design decision, manifest field or user-facing statement until it has been observed and recorded in section 6.

| # | §40 expectation | Status | Why it matters if true | Why it matters if false |
| --- | --- | --- | --- | --- |
| **E-1** | Albums are top-level folders. | **UNVERIFIED** | The `ProviderManifest` terminology map would render a CloudMapped container as an *album* in the interface, as S3 renders one as a *bucket*. | If albums are not folder-like — for example if an item can belong to several, or to none — the container model in [`ENDPOINTS.md`](ENDPOINTS.md) does not map cleanly and the manifest must say so. |
| **E-2** | Files are the contents of albums. | **UNVERIFIED** | A two-level hierarchy is simple to enumerate and simple to present in Finder. | If there is any deeper structure, or none, the File Provider enumeration design changes. |
| **E-3** | Album creation happens through root directory creation, **if supported**. | **UNVERIFIED** — and the brief's own "if supported" is doing real work. | A user creating a folder at the root of a mounted Bunkr domain would create an album, which is the natural gesture. | If creation is not supported through that path, or not supported at all, `container.create` is declared unsupported in the manifest and the Finder gesture must fail cleanly and explain why (§83) rather than appearing to work. |
| **E-4** | **No fake nested folders.** | **UNVERIFIED** as a constraint that can be honoured, but **binding as a rule**. | This is not an expectation about Bunkr — it is an instruction to CloudMapped. If Bunkr is flat, CloudMapped presents it as flat. It does not synthesise a directory tree out of filename prefixes and present the illusion as structure. | An emulated hierarchy would be a lie that every rename, move and sync operation would then have to maintain, and that no other client would agree with. [`FILESYSTEM_SEMANTICS.md`](FILESYSTEM_SEMANTICS.md) governs how a flat namespace is presented honestly. |
| **E-5** | Current file-size restrictions **must be verified**. | **UNVERIFIED** — the brief explicitly demands verification rather than assuming a number. | Populates the `maxFileSize` limit in `ProviderPolicy`, which preflight (§64) checks before any bytes move. | A wrong number is worse than no number: too high and every large upload fails late, after the user has waited; too low and CloudMapped refuses work the provider would have accepted. No number is guessed. |
| **E-6** | Oversize uploads are caught in **preflight**. | **UNVERIFIED** as to the threshold; **binding as behaviour**. | Preflight rejects an oversize file before transfer starts, with a message naming the limit and its source (§83). | Discovering a size limit by failing at 99 percent of a large upload wastes the user's time and bandwidth and is precisely what §64 exists to prevent. |
| **E-7** | Retention and inactivity policy warnings are shown. | **UNVERIFIED** — whether such a policy exists, and on what terms, is unknown. | If a retention or inactivity policy exists, the user is told: at connection time, in the provider's manifest-declared retention field, and before any operation whose safety depends on the data still being there. §228 forbids implying permanence the provider does not guarantee. | If CloudMapped stays silent about a policy that exists, a user may treat Bunkr as a backup and lose data. **This is the single highest-consequence unknown in this document.** Note also §40's fourth prohibition: the answer to an inactivity policy is a warning, never synthetic activity. |

---

## 6. The endpoint register

### 6.1 Required fields (§41)

Every entry carries all thirteen fields. An entry missing any of them is incomplete and is marked so rather than published as fact.

| Field | Definition | Rule |
| --- | --- | --- |
| **Endpoint** | The path or URL template of the operation. | Recorded exactly as observed. Never reconstructed from a pattern seen elsewhere. |
| **Method** | The HTTP method, or the transport verb where the operation is not HTTP. | — |
| **Authentication** | What the request must carry to be accepted: scheme, where it is carried, how it is obtained, how it expires, how it refreshes. | **The mechanism is described; no credential value is ever recorded.** |
| **Parameters** | Every path, query, header and body parameter, with type, whether it is required, and its observed constraints. | Parameters not observed are absent, not assumed. |
| **Request** | The shape of the request body, with a redacted example where one is genuinely useful. | Examples are synthetic and contain no real account data and no credentials. |
| **Response** | The shape of the success response, with field names and types. | The shape as observed on a real response, not as described by a third-party client. |
| **Pagination** | How a listing continues: cursor, page number, offset, link header, or none. Includes what happens at the end and whether ordering is stable. | "Unknown" is a valid and expected value for a long time. |
| **Rate limits** | Observed or published ceilings, the window, the scope they apply to, the response on exceeding them, and whether `Retry-After` or an equivalent is supplied. | Discovered by reading published documentation and by observing responses at safe rates — **never by probing for the ceiling**, which is rate-limit evasion research and is forbidden by section 2. |
| **Errors** | Status codes and error bodies, and what each actually means in practice — in particular which are retryable and which are terminal. | This column drives the retry policy in [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md); an error misclassified as retryable becomes a loop against a provider that has already said no. |
| **Source** | Where the claim came from: a URL, a repository and commit, or "direct observation" naming the test account context. | Every claim is attributable. An unattributed claim is deleted, not kept. |
| **Date** | The date the observation was made or the source was read, in ISO form. | Provenance ages. An observation with no date cannot be aged out. |
| **Confidence** | One of the levels in section 6.2. | Set honestly. Confidence is lowered when contradicting evidence appears, and re-verification resets the date. |

### 6.2 Confidence vocabulary

§41 requires a confidence column but does not define its values. This document fixes them, and they are the same values [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 8.2 refers to when it requires provenance evidence to carry source, date and confidence.

| Level | Means | May be relied on for |
| --- | --- | --- |
| `Unverified` | Written down as a hypothesis. Nobody has seen it work. | Nothing. It exists to be tested. |
| `Reported` | A third-party source claims it. No CloudMapped observation exists. | Deciding what to test next. Never for implementation, never for a user-facing statement. |
| `Observed` | CloudMapped has seen it work once, in one context, on one account, on the recorded date. | An implementation attempt behind a conformance test. Not for a `ProviderManifest` limit or a capability declaration. |
| `Corroborated` | Observed repeatedly, across more than one account or context, with consistent results. | Implementation, and manifest capability declarations. |
| `Confirmed` | Corroborated **and** supported by the provider's own published documentation. | Everything, including limits, user-facing statements, and a support state above the reverse-engineering cap in section 8. |

**A level is never raised by argument, only by evidence.** A claim ages: an entry whose date is old enough that the upstream may have changed is re-verified or demoted, and a provider's health moves to `API Incompatible` when a previously working path stops working, rather than being reported as a transient error (§34, §149).

### 6.3 Entry template

Each researched operation is recorded as one block in this form. No block exists yet.

```text
### <operation name>

| Field           | Value                                     |
| Endpoint        |                                           |
| Method          |                                           |
| Authentication  |                                           |
| Parameters      |                                           |
| Request         |                                           |
| Response        |                                           |
| Pagination      |                                           |
| Rate limits     |                                           |
| Errors          |                                           |
| Source          |                                           |
| Date            |                                           |
| Confidence      |                                           |
```

### 6.4 Register

**Empty. No Bunkr operation has been researched.**

The rows below are the operations that *would* need entries if Bunkr is implemented, derived from CloudMapped's own capability vocabulary (§35) rather than from any knowledge of Bunkr. They are a checklist of what must be researched, not a claim that any of these operations exists at Bunkr, is reachable, or is permitted.

| Operation to research | Endpoint | Method | Auth | Params | Request | Response | Pagination | Rate limits | Errors | Source | Date | Confidence |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Authenticate / establish a session | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| List albums (top-level containers) | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Create an album | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| List the files in an album | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Read a file's metadata | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Upload a file | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Upload a large file, if a chunked or resumable path exists | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Download a file | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Rename a file or album | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Move a file between albums | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Delete a file or album | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Obtain any content digest the service exposes | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Obtain quota or usage | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |
| Create or read a share link | NOT YET RESEARCHED | — | — | — | — | — | — | — | — | — | — | `Unverified` |

---

## 7. Cross-cutting unknowns

These are not per-endpoint facts, and each of them independently determines whether large parts of the platform can function against Bunkr at all. All are unknown.

| Unknown | What depends on it | Where the dependency is specified |
| --- | --- | --- |
| **Does Bunkr expose any content digest?** MD5, SHA, CRC, a meaningful ETag, or nothing. | The verification level that is achievable. With no digest and no read-back, verification cannot rise above the weakest levels, and §254's "never sacrifice user data" rule then constrains what CloudMapped may offer — in particular any "delete local after transfer" behaviour. | [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 7 |
| **Are remote identifiers stable across rename and move?** | File identity, change detection, and whether a Finder domain can be driven at all. An unstable identifier makes a file look deleted and recreated on every rename. | [`FILE_PROVIDER.md`](FILE_PROVIDER.md), §73 |
| **Is there any content or metadata version token?** | `ContentVersion` and `MetadataVersion`, and therefore File Provider change reporting and sync reconciliation. Without one, comparison collapses to size and timestamp. | [`SYNC_MODEL.md`](SYNC_MODEL.md), §72 |
| **Is there any enumeration-of-changes mechanism?** A delta cursor, a change feed, or only full re-enumeration. | Whether sync is incremental or must repeatedly list everything, which determines both cost and whether the provider is usable for a large account. | [`SYNC_MODEL.md`](SYNC_MODEL.md) |
| **Does deletion go anywhere recoverable?** Trash, a retention window, versions, or immediate and permanent. | Which rung of the safe-delete ladder (§80) is reachable. If deletion is immediate and permanent, destructive-change protection (§79) is the only safety net there is. | [`SYNC_MODEL.md`](SYNC_MODEL.md) section 8 |
| **Is there any server-side copy, remote ingest or signed-URL fetch?** | Whether any route above a local relay is available for Bunkr, and therefore whether §84's `Bunkr → SFTP` example is achievable at all. | [`ROUTING.md`](ROUTING.md) |
| **What is the authentication lifetime and refresh behaviour?** | Whether a long transfer can outlive its own credential, and what the background Service must do about it. | [`SECURITY.md`](SECURITY.md) section 3 |
| **What filename rules apply?** Length in bytes and in characters, forbidden characters, reserved names, case behaviour, normalisation, trailing dots and spaces. | Every preflight filename check, and the mapping transform that makes a local name safe remotely and reversible on the way back. | [`FILESYSTEM_SEMANTICS.md`](FILESYSTEM_SEMANTICS.md) section 3 |
| **Is there a published rate limit?** | The limiter configuration. In its absence CloudMapped configures conservatively and adapts to observed signals — it does not discover the ceiling by reaching it. | [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 7 |
| **Does any operation involve a CAPTCHA or a Cloudflare challenge?** | Whether that operation can be implemented at all under section 2. This is a scope question, not an engineering one. | Section 2 of this document; §40 |

---

## 8. Consequences for the rest of the platform

Three things are already determinable without any Bunkr research, and they should be stated now so that nobody is surprised later.

**8.1 Bunkr's provenance is very unlikely to be `officialDocumentedAPI`.** §41's research procedure — read third-party clients, observe behaviour, record confidence — is the procedure for an integration with no published contract. If that turns out to be the case, Bunkr is classified `reverseEngineeredWebBehaviour` under [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 8, which carries a plain-language warning at connection time, is surfaced in the interface rather than buried, and **caps the provider's support state below `Certified`**. If Bunkr does publish a documented API, the classification improves accordingly — that is exactly the kind of thing research settles. Either way the classification is declared honestly and per operation, and the headline classification is the least stable of them (§34).

**8.2 Nothing in the platform may wait for Bunkr.** §231 requires a deterministic `MockProvider` — files, folders, upload, download, rename, delete, quota, rate limits, latency, failures, checksums, pagination — before anything relies on a real provider, and §3 forbids the architecture from being Bunkr-shaped. The practical test is that every engine, every conformance test and every acceptance run in Foundation must pass with `Sources/Providers/BunkrProvider/` absent from the build entirely. If any of them cannot, the platform has acquired a dependency on an unassessed provider, which is the failure §231 exists to prevent.

**8.3 The register is a living document with an ageing problem.** A reverse-engineered integration's facts decay. This document therefore carries dates on every claim so that a stale entry is visible as stale, and the conformance suite ([`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md)) is the mechanism by which decay is detected rather than discovered by a user. When a previously working path breaks, the provider enters health `API Incompatible` and the register entry is demoted with the date of the failure — it is not quietly edited to match the new behaviour without recording that the old behaviour existed.

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | Is Bunkr genuinely in scope for version one, and what is its terms-of-service and legal position? Nothing in this document beyond procedure can proceed until someone assesses it. The options are recorded in section 3 and are not chosen here. | **OG-5** | The entire register in section 6, any `BunkrProvider` work, any Bunkr test account, and every §40 expectation in section 5. |
| 2 | If the assessment permits only some operations, who decides the permissible subset, and is a partial Bunkr integration — for example upload and download but no enumeration — worth shipping at all? A provider that cannot enumerate cannot drive a Finder domain. | **OG-5** | The shape of a Bunkr `ProviderManifest`, and whether Bunkr can be a File Provider domain or only a transfer destination. |
| 3 | What are the licences of `sn0w12/bunkr-client`, `debiplobi/bunkr-uploader` and the Bunkr functionality in `cyberdrop-client`? None has been checked, and section 4.2 forbids reading any of them until it has been. | — | Step one of the research procedure. Independent of OG-5 in principle, but pointless to perform before OG-5 resolves. |
| 4 | Does Bunkr publish any documentation or terms that CloudMapped may rely on? If it does, confidence level `Confirmed` becomes reachable and the provenance classification improves; if it does not, section 8.1's cap applies. | — | The achievable confidence ceiling for every entry, and the provider's maximum support state. |
| 5 | Does a Bunkr retention or inactivity policy exist, and on what terms? §40 requires warnings and forbids evasion, and §228 forbids implying permanence the provider does not guarantee — but the warning cannot be written until the policy is known. | **OG-5** | E-7 in section 5, the manifest's retention field, and any honest statement to a user about whether their data will still be there. |
| 6 | Who provisions and owns a dedicated Bunkr research account, and under whose name? §150 forbids testing against customer content, so research needs an account that exists for the purpose — which is itself a decision with a legal dimension while OG-5 is open. | **OG-5** | Any move from confidence `Reported` to `Observed`. |
| 7 | If Bunkr is deferred or dropped, which provider from §237's roadmap — FTP, FTPS, SFTP, WebDAV, S3-compatible, or an rclone backend — becomes the first real provider, and does that change the Foundation acceptance criteria? | — | Stage 5 sequencing in the plan. Not settled here, and deliberately not pre-empted. |
