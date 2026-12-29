# 14. S3 and SFTP ship before Bunkr

- **Status:** Accepted
- **Date:** 2026-09-05
- **Decision ID:** D-009
- **Brief:** §31, §40, §41, §202, §228, §234, §237, §259

## Context

§40 names Bunkr the first provider, and §234 puts "Bunkr auth, accounts, albums,
files" in the macOS Core Alpha. Taken literally, that makes Bunkr the provider
against which the entire provider abstraction, the transfer engine, the
verification model and the File Provider extension are first proven.

A verified survey of the MWBM estate, and the state of `docs/BUNKR_API.md`,
make that ordering the riskiest available choice:

| | Bunkr | S3 and SFTP |
| --- | --- | --- |
| Precedent in the estate | **None.** Zero occurrences in any surveyed repository — no client, no notes, no partial implementation, no prior research. | MeedyaConverter ships roughly 7,356 lines of working cloud transfer code, including a hand-written AWS SigV4 signer, real S3 multipart with abort-on-failure, and SFTP. |
| API documentation | **None verified.** `docs/BUNKR_API.md` is deliberately an empty register: no endpoint, method, parameter, response shape, pagination rule or rate limit has been observed or attributed. | Public, stable, widely implemented specifications. |
| Legal position | **Unassessed — OG-5.** §228 assigns provider legal responsibility and §40 sets hard prohibitions around CAPTCHA, Cloudflare and inactivity policies. | Ordinary commercial and protocol usage. |
| Reference behaviour to test against | None. Correctness would be judged against a service nobody has characterised. | §28 already *requires* parity tests against MeedyaConverter's implementation, so the oracle exists and has to be built anyway. |
| Failure mode if it goes wrong | The prohibitions in §40 are absolute. If an operation turns out to require passing a Cloudflare challenge, CloudMapped does not implement that operation — potentially after the abstraction has been shaped around it. | Bounded and technical. |

The asymmetry that decides it: **an unknown-shaped provider cannot serve as the
oracle for a first implementation.** When the transfer engine, the verification
evidence chain and the File Provider extension are all new at once, at least one
of them needs a destination whose correct behaviour is already known. Otherwise
a failure has too many candidate causes, and §253's "evidence, not claims" has
nothing to measure against.

There is a real argument the other way, and it is not dismissed. A
poorly-behaved provider stress-tests a provider abstraction far harder than a
well-behaved one, and designing against S3 first risks quietly baking S3's
assumptions — strong consistency, rich metadata, multipart, server-side copy —
into a model that then fits an upload-only service badly. §31 explicitly
requires the architecture to accommodate upload-only and read-only providers.

That risk is real but it is *mitigable*, and the Bunkr-first risk is not. The
mitigation is §231's `MockProvider` and §152's deliberately hostile test
providers — `SlowProvider`, `RateLimitedProvider`, `FlakyProvider`,
`CorruptingProvider`, `EventuallyConsistentProvider`, `DuplicateNameProvider`,
`ChangingAPIProvider`. Those exist precisely to exercise the awkward shapes
without depending on any real service, and they are already required by §151 and
§231 regardless of provider order.

## Decision

**S3-compatible and SFTP are the first real providers. Bunkr follows.**

- The macOS Core Alpha (§234) proves the stack against S3 and SFTP.
- Bunkr moves to the Providers stage (§237), and remains blocked by **OG-5**
  until its scope and terms-of-service position are assessed.
- §231's `MockProvider` and §152's hostile providers are built **before** either,
  and remain the primary defence against S3-shaped assumptions leaking into the
  abstraction. A provider capability that only S3 has must be expressed through
  §35's capability set and §36's intersection — never assumed.
- `docs/BUNKR_API.md` stays an empty register. Nothing is written into it until
  OG-5 clears and §41's research procedure has actually been followed, with
  source, date and confidence recorded per entry.

This is a **§202 change** — a major provider roadmap change — and was taken with
the owner's explicit approval on 2026-09-05, not on the project's own authority.

## Consequences

- **§40 and §234 are departed from deliberately.** The brief is authoritative
  about intent; this changes sequencing, not scope. Bunkr remains in the product.
  Anyone reading §40 alone will find this ADR contradicting it, which is why the
  reasoning is recorded here rather than only in a commit message.
- **OG-5 leaves the critical path.** It no longer blocks the Core Alpha. It still
  blocks Bunkr, and the assessment still has to happen — deferring a legal
  question is not answering it.
- **A real risk is accepted:** S3-shaped assumptions could leak into the endpoint
  and capability model before an upload-only provider ever exercises it. The
  mitigation is explicit — `MockProvider` must model an upload-only, no-rename,
  no-delete, no-checksum provider from the outset, and the conformance suite
  (§151) must be run against those shapes, not only against S3.
- **Parity testing arrives earlier and is more valuable.** §28 requires parity
  against MeedyaConverter's existing S3 and SFTP behaviour before any migration;
  doing that work in the Core Alpha means the §240 integration is de-risked
  sooner rather than later.
- **The first provider now has a reference implementation to disagree with.**
  That is a genuine benefit for the verification model specifically: §70's
  evidence chain and §71's repair can be judged against a destination whose
  correct behaviour is documented, rather than inferred.
- **Milestone content changes**, so the roadmap issues and their milestone
  assignments must be restructured to match. A roadmap that says one thing while
  the issues say another is worse than either.
- **WebDAV remains new work.** It has no estate precedent either, and §6 mentions
  it only in a conditional example. It is not promoted alongside S3 and SFTP.

## Open questions

- **OG-5** is unchanged in substance: Bunkr's scope and terms-of-service position
  still need assessing before any Bunkr implementation, and §41's licence checks
  still apply to the reference clients before they are read.
- Which S3-compatible endpoints are in scope for the Core Alpha — AWS S3 only, or
  S3-compatible services such as Backblaze B2, MinIO and Cloudflare R2? They
  differ in multipart behaviour, checksum support and consistency guarantees, and
  §35's capability set must express those differences rather than assume AWS.
- Whether SFTP is implemented natively or, as MeedyaConverter does, by shelling
  out to `scp`. D-007 confines subprocesses to the Background Transfer Service,
  so a native implementation is strongly preferred — but that is a larger piece
  of work and is not settled here.
