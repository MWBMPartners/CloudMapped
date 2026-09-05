// =============================================================================
// CloudMapped — ConformanceSuite.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   One suite of checks that every storage provider must pass, so S3, SFTP and
//   Bunkr are all held to the same bar instead of each being tested ad hoc.
//
// DETAILED:
//   §151's formal conformance suite. Deliberately framework-agnostic: it returns
//   a `ConformanceReport` rather than calling XCTest assertions, so the same
//   suite can run from a test target, from the CLI (§115) against a real
//   account, or from a future provider-health probe (§150) — without dragging a
//   test framework into any of them.
//
//   THE INTERESTING PART IS CAPABILITY AWARENESS. The suite cannot simply assert
//   that rename works: an upload-only provider legitimately has no rename. For
//   every operation it asserts one of two things, decided by the manifest:
//
//     declared     -> the operation works correctly
//     not declared -> it is REFUSED CLEANLY with `unsupportedOperation`
//
//   §151's real purpose is that "refused cleanly" and "broke" are
//   distinguishable. A suite that only tested the happy path would check
//   neither, and a provider could pass while failing arbitrarily on everything
//   it does not support.
//
//   It also verifies the manifest does not lie in EITHER direction — performing
//   an operation it does not declare is as much a failure as refusing one it does.
// =============================================================================

import Foundation
import CloudMappedCore

/// The outcome of one conformance check.
public enum ConformanceOutcome: Sendable, Hashable {
    case passed
    case failed(String)
    /// The provider does not declare the capability and refused it correctly.
    /// This is a PASS for a provider that legitimately lacks the operation, and
    /// is reported separately so a capability matrix can be read off the report.
    case correctlyRefused
    /// Not yet expressible through `StorageProvider`. Reported rather than
    /// omitted, so the suite's coverage gaps are visible instead of implied.
    case notImplemented(String)
    /// The probe neither demonstrated the behaviour nor disproved it. Not a
    /// pass: a declared operation that only ever errors has not been shown to
    /// work.
    case inconclusive(String)

    public var isFailure: Bool { if case .failed = self { true } else { false } }
}

public struct ConformanceResult: Sendable, Hashable {
    public let check: String
    public let operation: ProviderOperation?
    public let outcome: ConformanceOutcome
}

public struct ConformanceReport: Sendable {
    public let provider: ProviderIdentifier
    public let results: [ConformanceResult]

    public var failures: [ConformanceResult] { results.filter(\.outcome.isFailure) }
    public var passed: Bool { failures.isEmpty }

    /// A short human-readable summary, for CLI output (§116) and failure messages.
    public var summary: String {
        let counts = results.reduce(into: [String: Int]()) { acc, r in
            switch r.outcome {
            case .passed: acc["passed", default: 0] += 1
            case .correctlyRefused: acc["refused", default: 0] += 1
            case .failed: acc["FAILED", default: 0] += 1
            case .notImplemented: acc["not-implemented", default: 0] += 1
            case .inconclusive: acc["inconclusive", default: 0] += 1
            }
        }
        let head = "\(provider): " + counts.sorted { $0.key < $1.key }
            .map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        guard !failures.isEmpty else { return head }
        return head + "\n" + failures.map { "  FAILED \($0.check): \(failureText($0))" }.joined(separator: "\n")
    }

    private func failureText(_ r: ConformanceResult) -> String {
        if case let .failed(reason) = r.outcome { return reason }
        return ""
    }
}

/// Runs §151's conformance checks against any provider.
public enum ConformanceSuite {

    public static func run(against provider: some StorageProvider) async -> ConformanceReport {
        let manifest = provider.manifest
        var results: [ConformanceResult] = []

        func record(_ check: String, _ operation: ProviderOperation?, _ outcome: ConformanceOutcome) {
            results.append(ConformanceResult(check: check, operation: operation, outcome: outcome))
        }

        /// Runs `body` and classifies the result against what the manifest declares.
        ///
        /// This is the heart of the suite: the same probe means different things
        /// depending on whether the capability was promised.
        func check(
            _ name: String,
            _ operation: ProviderOperation,
            _ body: () async throws -> Void
        ) async {
            do {
                try await body()
                if manifest.supports(operation) {
                    record(name, operation, .passed)
                } else {
                    record(name, operation, .failed(
                        "performed \(operation.rawValue) although the manifest does not declare it"))
                }
            } catch let failure as ConformanceFailure {
                // The suite's OWN assertions. These must always fail the check.
                //
                // Cross-review R-004 found these falling into the catch-all
                // below and being recorded as `.passed` for any declared
                // operation — so a corrupted download, a duplicated listing
                // entry, a rename that moved the content generation and an
                // ineffective delete ALL passed. The suite was decorative for
                // precisely the properties it existed to check.
                record(name, operation, .failed(failure.description))
            } catch ProviderError.unsupportedOperation(let refused) {
                if manifest.supports(operation) {
                    record(name, operation, .failed(
                        "refused \(operation.rawValue) with unsupportedOperation although the manifest declares it"))
                } else if refused == operation {
                    record(name, operation, .correctlyRefused)
                } else {
                    // Previously `.nestedFolders` was accepted for any probe,
                    // so an undeclared quota call refusing with nestedFolders
                    // counted as correct. A refusal must name the operation
                    // that was actually attempted.
                    record(name, operation, .failed(
                        "refused with unsupportedOperation(\(refused.rawValue)), expected \(operation.rawValue)"))
                }
            } catch {
                if manifest.supports(operation) {
                    // A declared operation failing for an operational reason —
                    // quota, a rejected name — is not a capability mismatch,
                    // but it is not a demonstration that the operation works
                    // either. Recording it as inconclusive keeps it visible;
                    // recording it as passed is how a broken provider slips
                    // through.
                    record(name, operation, .inconclusive(
                        "declared \(operation.rawValue) failed with \(error)"))
                } else {
                    record(name, operation, .failed(
                        "undeclared \(operation.rawValue) failed with \(error) instead of unsupportedOperation — "
                        + "refused-cleanly and broke must be distinguishable"))
                }
            }
        }

        // ---- upload ---------------------------------------------------------
        var uploaded: RemoteItem?
        /// The same item, as it stands after any rename. The probes that follow
        /// a rename have to address the item where it actually is.
        var current: RemoteItem?
        var uploadedIDs: [RemoteItemID] = []
        await check("upload accepts a small payload", .upload) {
            let item = try await provider.upload(
                InMemoryPayload("conformance"), name: "conformance.txt", to: nil, maximumChunkBytes: 4096)
            uploaded = item
            current = item
            uploadedIDs.append(item.remoteID)
        }

        // ---- Unicode (§74) --------------------------------------------------
        // Names that break naive implementations: combining marks, an emoji
        // outside the BMP, and a right-to-left script.
        for name in ["café-\u{0301}.txt", "日本語-🗂️.txt", "مرحبا.txt"] {
            await check("upload accepts the Unicode name \(name)", .upload) {
                let item = try await provider.upload(
                    InMemoryPayload("x"), name: name, to: nil, maximumChunkBytes: 4096)
                uploadedIDs.append(item.remoteID)
                guard item.name == name else {
                    throw ConformanceFailure("the provider altered the name to \(item.name)")
                }
            }
        }

        // ---- download round-trip -------------------------------------------
        if let item = uploaded {
            await check("download returns exactly what was uploaded", .download) {
                let back = try await provider.download(item.remoteID, range: nil)
                    .collect(limit: 1 << 20)
                guard back == Data("conformance".utf8) else {
                    throw ConformanceFailure("round-trip mismatch: \(back.count) bytes")
                }
            }
        }

        // ---- asking what is actually there ---------------------------------
        // Not tied to a declared capability, because it is not optional. §66
        // forbids repeating an operation whose outcome is unknown, and following
        // that rule requires a way to ask the destination what it holds.
        //
        // The check is deliberately about LYING rather than about knowing. A
        // provider may legitimately not see a just-written file yet, and may
        // legitimately be unable to answer at all. What it must never do is
        // claim something is there when it is not — a transfer engine acting on
        // that would skip an upload that never happened, and the file would be
        // lost while appearing safe.
        do {
            // BUILT FROM AN IDENTIFIER THE PROVIDER ITSELF ISSUED, where there is
            // one, rather than invented here.
            //
            // Providers do not agree on what an identifier looks like. For object
            // storage it is a key; for SFTP it is a full path, and a bare name is
            // not merely absent but malformed — so a made-up one tested the
            // wrong thing and a correct provider failed a check about not
            // inventing files. Taking one the provider gave us and pointing it at
            // a neighbour that was never created asks the intended question in a
            // way every provider understands.
            let neverWritten = uploaded.map {
                RemoteItemID($0.remoteID.rawValue + "-never-written-\(UUID().uuidString)")
            } ?? RemoteItemID("conformance-never-written-\(UUID().uuidString)")
            let found = try await provider.describe(neverWritten)
            if found == nil {
                record("describe does not invent something that was never there", nil, .passed)
            } else {
                record("describe does not invent something that was never there", nil, .failed(
                    "reported an item at a location nothing was ever written to; "
                    + "recovery acting on that would skip a transfer that never happened"))
            }
        } catch let failure as ProviderError where failure.requiresReconciliation {
            // "I cannot tell you" is an honest answer, and it is reported rather
            // than hidden, because it means recovery must quarantine instead of
            // deciding.
            record("describe does not invent something that was never there", nil,
                   .notImplemented("this provider cannot answer what it holds, so a job "
                                   + "interrupted against it can never be resolved automatically"))
        } catch {
            record("describe does not invent something that was never there", nil, .failed(
                "failed with \(error) instead of answering or saying it could not"))
        }

        if let item = uploaded {
            do {
                if let seen = try await provider.describe(item.remoteID) {
                    if seen.remoteID == item.remoteID {
                        record("describe finds an item that was just uploaded", nil, .passed)
                    } else {
                        record("describe finds an item that was just uploaded", nil, .failed(
                            "asked about \(item.remoteID) and was told about \(seen.remoteID)"))
                    }
                } else {
                    // Legitimate on a service where a write is not immediately
                    // visible. Recorded rather than passed, because the probe
                    // demonstrated nothing.
                    record("describe finds an item that was just uploaded", nil, .inconclusive(
                        "the item was not visible yet; this is normal on an eventually "
                        + "consistent service and means recovery must allow for it"))
                }
            } catch {
                record("describe finds an item that was just uploaded", nil, .failed(
                    "failed with \(error)"))
            }
        }

        // ---- listing and pagination ----------------------------------------
        // The fixtures uploaded above must all appear. An earlier version
        // asserted only "no duplicates", which an EMPTY listing satisfies
        // trivially — a provider that lists nothing passed a check named
        // "without loss" (R-004 finding 9).
        let expected = Set(uploadedIDs)
        await check("listing paginates without loss or duplication", .containers) {
            var seen: [RemoteItemID] = []
            var token: String? = nil
            // BOUNDED BY WORK DONE, NOT BY PAGES READ.
            //
            // A page is however much the service decides to hand back, so a
            // count of pages measures the service's choice rather than ours. S3
            // returns up to a thousand keys at a time; SFTP's directory read
            // returns about a hundred. A ceiling of 64 pages is therefore 64,000
            // items on one and 6,400 on the other — and a real home directory
            // can exceed the smaller figure, so a perfectly correct provider
            // would have been reported as broken. Found while working out how
            // SFTP would fit; see issue #67.
            let mostItemsWorthWalking = 250_000
            var pagesRead = 0
            while seen.count < mostItemsWorthWalking {
                let page = try await provider.listContainer(nil, pageToken: token)
                seen.append(contentsOf: page.items.map(\.remoteID))
                pagesRead += 1
                token = page.nextPageToken
                if token == nil { break }
                // A service handing back page after page with nothing in them is
                // not paginating, it is looping. Bounded separately, because the
                // item ceiling above would never be reached.
                if page.items.isEmpty && pagesRead > 100 {
                    throw ConformanceFailure(
                        "handed back \(pagesRead) pages with nothing in them; this is a loop, "
                        + "not a listing")
                }
            }
            guard token == nil else {
                throw ConformanceFailure(
                    "the listing had not finished after \(seen.count) items in \(pagesRead) "
                    + "pages, so this check gave up rather than walking for ever")
            }
            guard Set(seen).count == seen.count else { throw ConformanceFailure("an item was listed twice") }
            let missing = expected.subtracting(seen)
            guard missing.isEmpty else {
                throw ConformanceFailure("\(missing.count) uploaded item(s) never appeared in any page")
            }
        }

        await check("a malformed page token is refused, not silently restarted", .containers) {
            do {
                _ = try await provider.listContainer(nil, pageToken: "definitely-not-a-token")
                throw ConformanceFailure("a malformed token was accepted")
            } catch ProviderError.invalidPageToken {
                // Correct.
            }
        }

        // ---- ranges (§68) ---------------------------------------------------
        // ORDER MATTERS, and it was wrong. This ran after the rename and the
        // delete, by which point the fixture it asks for no longer exists — so
        // for any provider whose delete actually works, the probe could only
        // ever report "inconclusive". A check that cannot pass is not a check.
        // It now runs while the fixture is still there.
        if let item = uploaded, manifest.supports(.ranges) {
            await check("a ranged download serves only the requested bytes", .ranges) {
                guard let range = ByteRange(lowerBound: 2, upperBound: 6) else {
                    throw ConformanceFailure("could not construct a range")
                }
                let stream = try await provider.download(item.remoteID, range: range)
                let data = try await stream.collect(limit: 1 << 20)
                guard data.count == 4 else {
                    throw ConformanceFailure("asked for 4 bytes, received \(data.count)")
                }
                guard let served = stream.servedRange else {
                    throw ConformanceFailure("a ranged response did not report which range it served")
                }
                guard served.count == Int64(data.count) else {
                    throw ConformanceFailure("servedRange \(served) disagrees with the \(data.count) bytes returned")
                }
                guard served.lowerBound == range.lowerBound else {
                    throw ConformanceFailure(
                        "asked for \(range) but was served \(served); a resumed transfer built on that "
                        + "would write the wrong bytes into the right place")
                }
            }
        } else if uploaded != nil {
            record("a ranged download serves only the requested bytes", .ranges, .correctlyRefused)
        }

        // ---- rename ---------------------------------------------------------
        if let item = uploaded {
            await check("rename changes metadata but not content generation", .rename) {
                let renamed = try await provider.rename(item.remoteID, to: "renamed.txt")
                guard renamed.contentGeneration == item.contentGeneration else {
                    throw ConformanceFailure(
                        "rename moved the content generation, which would re-transfer the whole object (§72)")
                }
                guard renamed.name == "renamed.txt" else {
                    throw ConformanceFailure("rename did not change the name")
                }
                guard renamed.id == item.id else {
                    throw ConformanceFailure("rename changed the item identity — a rename is not a replacement (§73)")
                }
                // Remembered so the delete probe below acts on the item as it
                // now stands. It used to delete the PRE-rename identifier,
                // which for a working provider names something that no longer
                // exists — so "delete removes the item" passed without deleting
                // anything.
                current = renamed
                // The other half of §72, previously unchecked: metadata DID move.
                // A provider whose generations never change defeats change
                // detection entirely, and would have passed.
                if item.metadataGeneration != nil {
                    guard renamed.metadataGeneration != item.metadataGeneration else {
                        throw ConformanceFailure(
                            "rename left the metadata generation unchanged, so the change is undetectable (§72)")
                    }
                }
            }
        }

        // ---- quota ----------------------------------------------------------
        await check("quota reports without trapping", .quota) {
            let q = try await provider.quota()
            if let available = q.availableBytes, available < 0 {
                throw ConformanceFailure("negative available space")
            }
        }

        // ---- delete ---------------------------------------------------------
        if let item = current {
            await check("delete removes the item", .delete) {
                try await provider.delete(item.remoteID)
                do {
                    _ = try await provider.download(item.remoteID, range: nil)
                    throw ConformanceFailure("a deleted item was still downloadable")
                } catch ProviderError.notFound {
                    // Correct.
                } catch ProviderError.unsupportedOperation(.download) {
                    // A provider without download cannot prove this; acceptable.
                }
            }
        }

        // ---- container creation ---------------------------------------------
        await check("a container can be created and then listed", .containers) {
            let container = try await provider.createContainer(named: "conformance-folder", in: nil)
            guard container.kind == .container else {
                throw ConformanceFailure("createContainer returned an item of kind \(container.kind)")
            }
        }

        // ---- every declared capability is reported ---------------------------
        // So the report reads as a capability matrix rather than a subset, and a
        // capability nothing probes is visible as such.
        let probed = Set(results.compactMap(\.operation))
        for declared in manifest.supportedOperations.subtracting(probed).sorted() {
            record("declared capability \(declared.rawValue) is not probed by this suite",
                   declared, .notImplemented("no probe exists for \(declared.rawValue) yet"))
        }

        // ---- coverage gaps, declared rather than hidden ---------------------
        for (name, why) in [
            ("authentication and invalid authentication",
             "StorageProvider has no credential surface yet; needs the endpoint and credential model"),
            ("interruption and resume mid-transfer",
             "needs the durable transfer journal (#23) to observe partial state"),
            ("rate limiting and backoff",
             "needs RateLimitedProvider (#56) and the central limiter (§39)"),
            ("corruption detection",
             "needs CorruptingProvider (#56) and the verification model (§70)"),
            ("maximum item size",
             "expressible, but the limit belongs to the §37 limits model which is not built"),
        ] {
            record(name, nil, .notImplemented(why))
        }

        return ConformanceReport(provider: manifest.id, results: results)
    }
}

/// Raised inside a conformance probe to describe why a check failed.
public struct ConformanceFailure: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}
