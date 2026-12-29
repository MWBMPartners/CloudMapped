# 15. Payloads stream in bounded chunks, and the manifest advertises only what is callable

- **Status:** Accepted
- **Date:** 2026-09-05
- **Decision ID:** D-010
- **Brief:** §32, §35, §64, §67, §68, §69, §93, §151, §153

## Context

Cross-model review R-003 found two related problems in the provider API, while
it still had no consumers.

**The manifest advertised capabilities the protocol could not express.**
`ProviderManifest` could declare `.move`, `.multipart`, `.resumableUpload`,
`.resumableDownload` and `.ranges`, but `StorageProvider` exposed no operations
or parameters for any of them. No caller could exercise those promises, and
§151's conformance suite could not verify them — so a provider could advertise a
capability that was structurally untestable. A manifest that promises what
cannot be called is a lie the type system does not catch.

**The payload API was whole-buffer.** `upload(_ data: Data …)` and
`download(…) -> Data` force an entire object into memory. §67 requires bounded
memory and names `MULTIPART`, `RESUMABLE_FULL`, `DELTA` and `BLOCK_DELTA` as
distinct upload methods; §68 requires downloads to stream and to support ranges,
resume and cancellation. A whole-buffer signature can express none of that, and
it gives a provider nowhere to report progress or resume from.

The timing is the whole argument. There are no consumers yet. Fixing it now
costs an afternoon. Fixing it after S3, SFTP and the File Provider extension are
written against it costs a migration — and **multipart is precisely where S3's
assumptions live**, so the wrong shape here would be inherited by every provider
that follows it. D-009 already sequenced S3 first, which makes this more urgent,
not less.

## Decision

**Payloads stream in caller-bounded chunks.**

- `PayloadSource` is a protocol, not a buffer, so a source may be a file, an
  encryption transform's output (§93) or a delta reconstruction without being
  materialised whole. `totalBytes` is optional, because a genuinely streaming
  source does not know its length — and §64's preflight must say so rather than
  assume zero.
- `chunks(ofAtMost:)` takes the bound from the **caller**. The transfer engine
  decides how much memory it will hold. That makes §67's guarantee a property of
  the system rather than a hope about each provider's good behaviour.
- `download` returns a `PayloadStream` carrying `totalBytes`, the range actually
  **served**, and the bytes. Served-versus-requested is tracked because a
  provider may legitimately return a different range, and silently assuming
  otherwise corrupts a resumed transfer.
- `PayloadStream.collect(limit:)` exists for tests and small objects, and its
  limit is **required rather than optional**, so using it in production is a
  visible decision about acceptable memory rather than an accident.
- `ByteRange` is failable. A negative or inverted range returns `nil` instead of
  trapping, because ranges arrive from provider responses and resumed jobs and
  are therefore untrusted input (§160).

**A provider that does not declare `.ranges` must refuse a ranged request**
rather than quietly returning the whole object. Silently ignoring a range turns
a resumed transfer into a corrupted file, which is exactly the class of failure
§254 forbids trading away.

**The manifest advertises only what is callable.** `.move`, `.multipart`,
`.resumableUpload` and `.resumableDownload` are removed from the mock's capable
manifest and return only when their operations do. A test asserts this, so the
lie cannot creep back.

## Consequences

- **The multipart, resumable and move operations are now visibly missing rather
  than invisibly unimplemented.** This is the intended trade: the capability set
  temporarily under-describes what a real provider like S3 can do, and issue #59
  tracks adding the operations. Under-promising is recoverable; over-promising
  is what produced the defect.
- **Every provider is written against a streaming API from the outset**, so none
  of them has to be migrated later. The cost is that the simplest possible
  provider is slightly more work to write than a `Data` in, `Data` out one.
- **MockProvider reads its source in bounded chunks like a real provider would.**
  It could have slurped the source internally and been simpler; it deliberately
  does not, because a mock that materialises everything lets a provider pass
  tests a streaming implementation then fails.
- **Chunk size becomes a tuning parameter** that will interact with §37's
  provider limits, §61's concurrency and §57's bandwidth budgets. It is a caller
  argument rather than provider state precisely so those systems can own it.
- **§69's distinction is now expressible.** Multipart, resume and true
  changed-block delta are three different things, and an API that only had
  `Data` could not have told them apart. It still does not implement them — but
  the shape no longer prevents it.
- **This changed a public API without an owner decision.** It is a §202-adjacent
  change, taken on the reasoning that the API has no consumers, the defect was
  found by mandated review, and deferring it raises the cost sharply. Had
  consumers existed, this would have gone to the owner first.

## Open questions

- The default chunk size is currently the caller's problem with no guidance.
  §37's limits and §61's concurrency model should eventually derive it, since a
  fixed constant will be wrong for both a 5 MiB S3 part and a small SFTP write.
- Upload does not yet report progress, which §68 requires for downloads and
  which the UI will need for both. Adding it changes the signature again, so it
  should be designed alongside the multipart operations in #59 rather than
  bolted on separately.
- Whether `PayloadSource` should be re-readable for retry, or whether the
  transfer engine is responsible for reconstructing one. §66's idempotency
  requirements probably force the latter, but it is not settled here.
