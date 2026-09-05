// =============================================================================
// CloudMapped — S3ProviderTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// These run the whole of `S3Provider` — signing, URLs, XML, the multi-part
// dance, error handling — against a stand-in that speaks S3's protocol. That
// proves the code is self-consistent and handles the awkward cases. It does NOT
// prove Amazon agrees; that needs a real bucket and is a separate step.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore
import CloudMappedTestSupport

final class S3ProviderTests: XCTestCase {

    private let connectionID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let when = Date(timeIntervalSince1970: 1_369_353_600)

    private func make(
        _ service: InMemoryS3,
        planner: S3MultipartPlanner = S3MultipartPlanner()
    ) -> S3Provider {
        let connection = S3Connection(
            id: connectionID,
            endpoint: .aws(region: "us-east-1", bucket: "examplebucket"),
            credentials: {
                AWSSignatureV4.Credentials(
                    accessKeyID: "AKIAIOSFODNN7EXAMPLE",
                    secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
            })
        return S3Provider(connection: connection, sender: service, planner: planner,
                          clock: { [when] in when })
    }

    // MARK: - The whole suite, end to end

    /// §151's shared suite, run against S3. Every provider has to pass the same
    /// checks, which is the only way S3, SFTP and Bunkr end up held to one bar.
    func testS3PassesTheSharedProviderConformanceSuite() async throws {
        let provider = make(InMemoryS3(bucket: "examplebucket"))
        let report = await ConformanceSuite.run(against: provider)
        // Printed, not just asserted. §253 wants evidence rather than a claim,
        // and the summary reads as a capability matrix — so a CI log shows what
        // was actually demonstrated, not merely that nothing failed.
        print("§151 conformance —", report.summary)
        XCTAssertTrue(report.passed, report.summary)

        // A suite that only ever reports "not implemented" would also pass, so
        // check it genuinely demonstrated things.
        let proved = report.results.filter { if case .passed = $0.outcome { true } else { false } }
        XCTAssertGreaterThanOrEqual(proved.count, 8, report.summary)
    }

    // MARK: - Round trips

    func testAFileGoesUpAndComesBackUnchanged() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let payload = Data((0..<5000).map { UInt8($0 % 251) })

        let item = try await provider.upload(
            InMemoryPayload(payload), name: "photo.jpg", to: nil, maximumChunkBytes: 512)
        XCTAssertEqual(item.name, "photo.jpg")
        XCTAssertEqual(item.sizeInBytes, 5000)

        let back = try await provider.download(item.remoteID, range: nil).collect(limit: 1 << 20)
        XCTAssertEqual(back, payload)
    }

    /// A name with combining marks, an emoji and a right-to-left script. These
    /// break naive URL escaping, and the failure shows up as a 403 that looks
    /// like a credentials problem.
    func testAwkwardNamesSurviveTheRoundTrip() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        for name in ["café-\u{0301}.txt", "日本語-🗂️.txt", "مرحبا.txt", "a b+c&d=e.txt"] {
            let item = try await provider.upload(
                InMemoryPayload(name), name: name, to: nil, maximumChunkBytes: 64)
            XCTAssertEqual(item.name, name)
            let back = try await provider.download(item.remoteID, range: nil).collect(limit: 4096)
            XCTAssertEqual(String(data: back, encoding: .utf8), name)
        }
    }

    /// A name containing a slash would quietly put the file somewhere other than
    /// where the caller asked. §160: a filename is untrusted input.
    func testANameContainingASlashIsRefused() async throws {
        let provider = make(InMemoryS3(bucket: "examplebucket"))
        do {
            _ = try await provider.upload(
                InMemoryPayload("x"), name: "../../etc/passwd", to: nil, maximumChunkBytes: 64)
            XCTFail("a name that changes the destination must be refused")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .invalidName("../../etc/passwd"))
        }
    }

    // MARK: - Big files

    /// The path that matters for real data: too big for one request, so it goes
    /// up in numbered pieces and is assembled at the far end.
    func testALargeFileGoesUpInPiecesAndComesBackWhole() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        // A deliberately tiny threshold, so a test-sized file takes the
        // multi-part path. The real threshold is 100 MiB, which no test should
        // have to allocate.
        let provider = make(service, planner: S3MultipartPlanner(multipartThresholdBytes: 1024))
        let payload = Data((0..<30_000).map { UInt8($0 % 253) })

        let item = try await provider.upload(
            InMemoryPayload(payload), name: "big.bin", to: nil, maximumChunkBytes: 4096)
        XCTAssertEqual(item.sizeInBytes, 30_000)

        let back = try await provider.download(item.remoteID, range: nil).collect(limit: 1 << 20)
        XCTAssertEqual(back, payload, "the pieces were reassembled in the wrong order or one was lost")

        // A multi-part object's ETag is a fingerprint of the pieces' fingerprints,
        // not of the content. Reporting it as a checksum would raise a false
        // corruption alarm on every large file.
        XCTAssertNil(item.remoteChecksum)
        let requests = await service.requestLog
        XCTAssertTrue(requests.contains { $0.query["uploads"] != nil }, "multi-part never started")
        XCTAssertTrue(requests.contains { $0.query["partNumber"] != nil }, "no parts were sent")
    }

    /// If a piece fails to upload, the pieces already sent must be thrown away.
    /// S3 keeps them otherwise, invisibly, and charges for them forever.
    func testAFailedMultipartUploadDoesNotLeaveRubbishBehind() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        var faults = InMemoryS3.Faults()
        faults.partUploadFails = true
        await service.setFaults(faults)
        let provider = make(service, planner: S3MultipartPlanner(multipartThresholdBytes: 1024))

        do {
            _ = try await provider.upload(
                InMemoryPayload(Data(repeating: 7, count: 20_000)),
                name: "doomed.bin", to: nil, maximumChunkBytes: 4096)
            XCTFail("the upload should have failed")
        } catch {}

        let leftovers = await service.abandonedUploadCount()
        XCTAssertEqual(leftovers, 0, "the half-finished upload was left in the bucket")
    }

    /// The dangerous one. "Finish this upload" can answer 200 while carrying an
    /// error, and treating that as success records a file as safely stored when
    /// it is not.
    ///
    /// The second half matters just as much: the leftovers must NOT be thrown
    /// away here, because we do not know whether the upload completed. Deleting
    /// them would be destroying a file on a guess, which §254 forbids.
    func testASuccessCarryingAnErrorFailsTheUploadAndDoesNotDestroyTheEvidence() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        var faults = InMemoryS3.Faults()
        faults.completeReturnsSuccessCarryingAnError = true
        await service.setFaults(faults)
        let provider = make(service, planner: S3MultipartPlanner(multipartThresholdBytes: 1024))

        do {
            _ = try await provider.upload(
                InMemoryPayload(Data(repeating: 3, count: 20_000)),
                name: "looks-fine.bin", to: nil, maximumChunkBytes: 4096)
            XCTFail("an upload that failed must not be reported as finished")
        } catch let error as ProviderError {
            XCTAssertTrue(error.requiresReconciliation,
                          "the outcome is unknown, so it must be checked rather than repeated")
            XCTAssertFalse(error.isRetryable)
        }

        // No abort was sent: the transport reported an unknown outcome, and the
        // object may well be there.
        let requests = await service.requestLog
        XCTAssertFalse(requests.contains { $0.method == "DELETE" && $0.query["uploadId"] != nil },
                       "an upload of unknown outcome was thrown away on a guess")
    }

    // MARK: - Ranges

    func testARangedDownloadServesExactlyTheBytesAskedFor() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let item = try await provider.upload(
            InMemoryPayload("0123456789"), name: "digits.txt", to: nil, maximumChunkBytes: 64)

        let range = try XCTUnwrap(ByteRange(lowerBound: 3, upperBound: 7))
        let stream = try await provider.download(item.remoteID, range: range)
        let data = try await stream.collect(limit: 1024)

        XCTAssertEqual(String(data: data, encoding: .utf8), "3456")
        XCTAssertEqual(stream.servedRange, range, "S3 counts the last byte in; we stop before it")
        XCTAssertEqual(stream.totalBytes, 10)
    }

    /// Asking for nothing must return nothing. S3 cannot express an empty range,
    /// and sending one fetches the whole object — which would be written into a
    /// slot expecting no bytes at all.
    func testAnEmptyRangeReturnsNothingRatherThanEverything() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let item = try await provider.upload(
            InMemoryPayload("0123456789"), name: "digits.txt", to: nil, maximumChunkBytes: 64)

        let empty = try XCTUnwrap(ByteRange(lowerBound: 4, upperBound: 4))
        let data = try await provider.download(item.remoteID, range: empty).collect(limit: 1024)
        XCTAssertEqual(data.count, 0)
    }

    // MARK: - Rename

    /// The check that catches the expensive mistake: a rename must not look like
    /// a change of content, or a sync re-uploads the whole file.
    func testRenameKeepsTheIdentityAndTheContentMarker() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let before = try await provider.upload(
            InMemoryPayload("hello"), name: "before.txt", to: nil, maximumChunkBytes: 64)

        let after = try await provider.rename(before.remoteID, to: "after.txt")
        XCTAssertEqual(after.id, before.id, "a rename is not a replacement (§73)")
        XCTAssertEqual(after.name, "after.txt")
        XCTAssertEqual(after.contentGeneration, before.contentGeneration,
                       "the bytes did not move, so this must not either (§72)")
        XCTAssertNotEqual(after.metadataGeneration, before.metadataGeneration,
                          "otherwise nothing downstream can tell the rename happened")

        let keys = await service.keys()
        XCTAssertEqual(keys, ["after.txt"], "the original was left behind")
    }

    /// If the copy fails, nothing has happened and the original is untouched.
    /// That is why the copy goes first.
    func testAFailedCopyLeavesTheOriginalAlone() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let item = try await provider.upload(
            InMemoryPayload("hello"), name: "keepme.txt", to: nil, maximumChunkBytes: 64)

        var faults = InMemoryS3.Faults()
        faults.copyFails = true
        await service.setFaults(faults)

        do {
            _ = try await provider.rename(item.remoteID, to: "moved.txt")
            XCTFail("the rename should have failed")
        } catch {}

        let keys = await service.keys()
        XCTAssertEqual(keys, ["keepme.txt"], "a failed rename destroyed the original")
    }

    /// If the copy works and the tidy-up delete does not, there are two copies.
    /// That is annoying and completely recoverable. The other order risks none,
    /// which is not — §254.
    func testAFailedTidyUpLeavesTwoCopiesRatherThanNone() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let item = try await provider.upload(
            InMemoryPayload("hello"), name: "original.txt", to: nil, maximumChunkBytes: 64)

        var faults = InMemoryS3.Faults()
        faults.deleteAfterCopyFails = true
        await service.setFaults(faults)

        do {
            _ = try await provider.rename(item.remoteID, to: "copy.txt")
            XCTFail("a half-finished rename must be reported, not hidden")
        } catch let error as ProviderError {
            XCTAssertFalse(error.isRetryable)
        }

        let keys = await service.keys()
        XCTAssertEqual(keys, ["copy.txt", "original.txt"])
    }

    // MARK: - Listing

    func testListingWalksEveryPageWithoutLosingOrRepeatingAnything() async throws {
        // Pages of two, so twelve objects take six pages.
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 2)
        let provider = make(service)
        let names = (1...12).map { "file-\(String(format: "%02d", $0)).txt" }
        for name in names {
            _ = try await provider.upload(
                InMemoryPayload(name), name: name, to: nil, maximumChunkBytes: 64)
        }

        var seen: [String] = []
        var token: String? = nil
        var pages = 0
        repeat {
            let page = try await provider.listContainer(nil, pageToken: token)
            seen.append(contentsOf: page.items.map(\.remoteID.rawValue))
            token = page.nextPageToken
            pages += 1
        } while token != nil && pages < 20

        XCTAssertNil(token, "the listing never finished")
        XCTAssertEqual(seen.sorted(), names, "a page was lost or repeated")
        XCTAssertEqual(Set(seen).count, seen.count)
        XCTAssertEqual(pages, 6)
    }

    /// A token S3 will not accept must be reported as such. Quietly starting
    /// again from the first page would re-report every object as new, and a sync
    /// acting on that would re-transfer the lot.
    func testARejectedPageTokenIsReportedRatherThanRestarted() async throws {
        let provider = make(InMemoryS3(bucket: "examplebucket"))
        do {
            _ = try await provider.listContainer(nil, pageToken: "definitely-not-a-token")
            XCTFail("a token S3 rejected was silently accepted")
        } catch let error as ProviderError {
            guard case .invalidPageToken = error else {
                return XCTFail("expected invalidPageToken, got \(error)")
            }
        }
    }

    /// Folders in S3 are only a naming convention, so the provider has to turn
    /// prefixes back into something folder-shaped.
    func testFoldersAreNestedCorrectly() async throws {
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 50)
        let provider = make(service)

        let folder = try await provider.createContainer(named: "holiday", in: nil)
        XCTAssertEqual(folder.kind, .container)
        XCTAssertEqual(folder.remoteID.rawValue, "holiday/")

        _ = try await provider.upload(
            InMemoryPayload("beach"), name: "beach.jpg", to: folder.remoteID, maximumChunkBytes: 64)
        let nested = try await provider.createContainer(named: "day-two", in: folder.remoteID)
        XCTAssertEqual(nested.remoteID.rawValue, "holiday/day-two/")

        let inside = try await provider.listContainer(folder.remoteID, pageToken: nil)
        let names = inside.items.map(\.name).sorted()
        XCTAssertEqual(names, ["beach.jpg", "day-two"])
        XCTAssertEqual(inside.items.first { $0.name == "day-two" }?.kind, .container)
        XCTAssertEqual(inside.items.first { $0.name == "beach.jpg" }?.parentRemoteID?.rawValue,
                       "holiday/")
    }

    /// A prefix without a trailing slash matches sibling names too: "photo"
    /// would match "photos-old/" as well as "photo/". That is how a listing ends
    /// up showing another folder's contents.
    func testAFolderListingDoesNotBleedIntoASimilarlyNamedOne() async throws {
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 50)
        let provider = make(service)
        await service.put("photo/mine.jpg", Data("mine".utf8))
        await service.put("photos-old/theirs.jpg", Data("theirs".utf8))

        let page = try await provider.listContainer(RemoteItemID("photo"), pageToken: nil)
        XCTAssertEqual(page.items.map(\.remoteID.rawValue), ["photo/mine.jpg"])
    }

    // MARK: - What S3 cannot do

    /// S3 has no idea how much space is left, so the provider says so rather
    /// than inventing a figure.
    func testSpaceRemainingIsRefusedCleanlyRatherThanGuessed() async throws {
        let provider = make(InMemoryS3(bucket: "examplebucket"))
        XCTAssertFalse(provider.manifest.supports(.quota))
        do {
            _ = try await provider.quota()
            XCTFail("S3 cannot answer this")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unsupportedOperation(.quota))
        }
    }

    /// The manifest must not promise anything a caller cannot invoke (ADR-0015).
    func testTheManifestPromisesOnlyWhatCanBeCalled() async throws {
        let provider = make(InMemoryS3(bucket: "examplebucket"))
        for promised in provider.manifest.supportedOperations {
            XCTAssertTrue(
                [.upload, .download, .rename, .delete, .containers, .nestedFolders, .ranges]
                    .contains(promised),
                "\(promised.rawValue) is promised but there is no way to call it")
        }
    }

    // MARK: - Identity

    /// Two runs looking at the same unrenamed object must agree about what it
    /// is, or every restart looks like the whole bucket changed.
    func testTheSameObjectGetsTheSameIdentityOnEveryRun() {
        let first = S3IdentityMap.derivedIdentity(connection: connectionID, key: "a/b.txt")
        let second = S3IdentityMap.derivedIdentity(connection: connectionID, key: "a/b.txt")
        XCTAssertEqual(first, second)
    }

    /// §42: two accounts on the same provider are different scopes. The same key
    /// in two accounts is two different files and must never be merged.
    func testTheSameKeyInADifferentAccountIsADifferentFile() {
        let mine = S3IdentityMap.derivedIdentity(connection: connectionID, key: "a/b.txt")
        let theirs = S3IdentityMap.derivedIdentity(connection: UUID(), key: "a/b.txt")
        XCTAssertNotEqual(mine, theirs)
    }
}
