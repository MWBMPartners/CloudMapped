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
import CryptoKit
import CloudMappedTestSupport

final class S3ProviderTests: XCTestCase {

    private let connectionID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let when = Date(timeIntervalSince1970: 1_369_353_600)

    private func make(
        _ service: InMemoryS3,
        planner: S3MultipartPlanner = S3MultipartPlanner(),
        identities: PathIdentityMap? = nil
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
                          identities: identities, clock: { [when] in when })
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
    ///
    /// The payload is deliberately larger than twice S3's five-megabyte minimum
    /// piece size, so it really is split into three. An earlier version of this
    /// test used thirty thousand bytes, which is under the minimum — so it sent
    /// exactly ONE piece, and deleting the loop that sends the full ones would
    /// not have failed it. Cross-review R-006 (finding 15).
    func testALargeFileGoesUpInSeveralPiecesAndComesBackWhole() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service, planner: S3MultipartPlanner(
            multipartThresholdBytes: 1024, partSizeBytes: 5 * 1024 * 1024))
        // 12 MiB: five, five, then two.
        let payload = Data((0..<(12 * 1024 * 1024)).map { UInt8($0 % 253) })

        let item = try await provider.upload(
            InMemoryPayload(payload), name: "big.bin", to: nil, maximumChunkBytes: 64 * 1024)
        XCTAssertEqual(item.sizeInBytes, Int64(payload.count))

        let back = try await provider.download(item.remoteID, range: nil)
            .collect(limit: 16 * 1024 * 1024)
        XCTAssertEqual(back, payload, "the pieces were reassembled in the wrong order or one was lost")

        let requests = await service.requestLog
        let pieces = requests.filter { $0.query["partNumber"] != nil }
        XCTAssertEqual(pieces.count, 3, "the file did not actually go up in pieces")
        XCTAssertEqual(pieces.compactMap { $0.query["partNumber"] }, ["1", "2", "3"])

        // A multi-piece object's marker is a fingerprint of the pieces'
        // fingerprints, not of the content. Reporting it as a checksum would
        // raise a false corruption alarm on every large file.
        XCTAssertNil(item.remoteChecksum)
        XCTAssertTrue(item.contentGeneration?.rawValue.contains("-3") == true,
                      "S3 marks a three-piece object with a trailing -3")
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
        let first = PathIdentityMap.derivedIdentity(connection: connectionID, key: "a/b.txt")
        let second = PathIdentityMap.derivedIdentity(connection: connectionID, key: "a/b.txt")
        XCTAssertEqual(first, second)
    }

    /// §42: two accounts on the same provider are different scopes. The same key
    /// in two accounts is two different files and must never be merged.
    func testTheSameKeyInADifferentAccountIsADifferentFile() {
        let mine = PathIdentityMap.derivedIdentity(connection: connectionID, key: "a/b.txt")
        let theirs = PathIdentityMap.derivedIdentity(connection: UUID(), key: "a/b.txt")
        XCTAssertNotEqual(mine, theirs)
    }

    // MARK: - R-006: not destroying what is already there

    /// Uploading is documented as creating a NEW item. Without a guard, a second
    /// upload of the same name silently replaces the first, and in a bucket
    /// without versioning the previous contents are simply gone.
    func testUploadingOverAnExistingFileIsRefusedRatherThanSilentlyReplacingIt() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        _ = try await provider.upload(
            InMemoryPayload("the original"), name: "report.txt", to: nil, maximumChunkBytes: 64)

        do {
            _ = try await provider.upload(
                InMemoryPayload("something else"), name: "report.txt", to: nil, maximumChunkBytes: 64)
            XCTFail("an existing file was silently replaced")
        } catch let error as ProviderError {
            // The refusal names the file, so a person can be told which one.
            XCTAssertEqual(error, .conflict(RemoteItemID("report.txt")))
            XCTAssertTrue(error.requiresUserAction)
        }

        let kept = try await service.object("report.txt")
        XCTAssertEqual(kept.map { String(data: $0.bytes, encoding: .utf8) }, "the original")
    }

    /// Renaming onto a name that is already taken must not destroy what is there.
    func testRenamingOntoAnExistingNameIsRefused() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let source = try await provider.upload(
            InMemoryPayload("moving"), name: "a.txt", to: nil, maximumChunkBytes: 64)
        _ = try await provider.upload(
            InMemoryPayload("already here"), name: "b.txt", to: nil, maximumChunkBytes: 64)

        do {
            _ = try await provider.rename(source.remoteID, to: "b.txt")
            XCTFail("a rename overwrote an existing file")
        } catch {}

        let kept = try await service.object("b.txt")
        XCTAssertEqual(kept.map { String(data: $0.bytes, encoding: .utf8) }, "already here")
        let keys = await service.keys()
        XCTAssertEqual(keys, ["a.txt", "b.txt"], "nothing should have moved")
    }

    /// The nastiest rename case. Somebody saves new content to the original
    /// while we are copying it. The copy holds the OLD content, so removing the
    /// original would destroy work that was never copied anywhere.
    func testARenameLeavesTheOriginalAloneIfSomebodyElseChangedItMeanwhile() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let item = try await provider.upload(
            InMemoryPayload("old content"), name: "shared.txt", to: nil, maximumChunkBytes: 64)

        var faults = InMemoryS3.Faults()
        faults.somebodyElseChangesTheSourceAfterACopy = true
        await service.setFaults(faults)

        do {
            _ = try await provider.rename(item.remoteID, to: "mine.txt")
            XCTFail("the rename should have stopped rather than deleting newer content")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .conflict(item.remoteID))
        }

        let survivor = try await service.object("shared.txt")
        XCTAssertEqual(survivor.map { String(data: $0.bytes, encoding: .utf8) },
                       "somebody else's newly saved work",
                       "somebody else's work was destroyed by a rename that never copied it")
    }

    /// Renaming a folder means moving everything under it. Doing the file
    /// version of that would move an empty marker, strand the entire contents,
    /// and report success.
    func testRenamingAFolderIsRefusedRatherThanStrandingItsContents() async throws {
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 50)
        let provider = make(service)
        let folder = try await provider.createContainer(named: "holiday", in: nil)
        _ = try await provider.upload(
            InMemoryPayload("beach"), name: "beach.jpg", to: folder.remoteID, maximumChunkBytes: 64)

        do {
            _ = try await provider.rename(folder.remoteID, to: "vacation")
            XCTFail("a folder rename must not silently strand its contents")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .conflict(folder.remoteID))
        }
        let keys = await service.keys()
        XCTAssertEqual(keys, ["holiday/", "holiday/beach.jpg"])
    }

    /// One copy request cannot move an object above five gigabytes. Saying so
    /// plainly beats an HTTP 400 that the error mapping would classify as worth
    /// retrying — which would retry for ever.
    func testAFileTooLargeToCopyIsRefusedClearly() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let item = try await provider.upload(
            InMemoryPayload("pretend this is enormous"), name: "huge.bin",
            to: nil, maximumChunkBytes: 64)

        var faults = InMemoryS3.Faults()
        faults.pretendEveryObjectIsHuge = true
        await service.setFaults(faults)

        do {
            _ = try await provider.rename(item.remoteID, to: "still-huge.bin")
            XCTFail("expected a clear refusal")
        } catch let error as ProviderError {
            guard case .itemTooLarge = error else {
                return XCTFail("expected itemTooLarge, got \(error)")
            }
            XCTAssertFalse(error.isRetryable, "retrying this can never work")
        }
    }

    // MARK: - R-006: not reporting a partial listing as a complete one

    /// If S3 says there is more but does not say where to continue, the listing
    /// is incomplete. Reporting it as finished would make every unlisted file
    /// look deleted — and a sync that propagates deletions would act on that.
    func testAListingThatCannotBeContinuedFailsRatherThanLookingFinished() async throws {
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 2)
        let provider = make(service)
        for name in ["a.txt", "b.txt", "c.txt", "d.txt"] {
            _ = try await provider.upload(
                InMemoryPayload(name), name: name, to: nil, maximumChunkBytes: 64)
        }

        var faults = InMemoryS3.Faults()
        faults.listingClaimsMoreButGivesNoToken = true
        await service.setFaults(faults)

        do {
            _ = try await provider.listContainer(nil, pageToken: nil)
            XCTFail("a listing that cannot be continued was reported as complete")
        } catch let error as ProviderError {
            XCTAssertTrue(error.isRetryable)
        }
    }

    func testAListingThatNeverSaysWhetherItIsCompleteIsRefused() async throws {
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 50)
        let provider = make(service)
        _ = try await provider.upload(
            InMemoryPayload("a"), name: "a.txt", to: nil, maximumChunkBytes: 64)

        var faults = InMemoryS3.Faults()
        faults.listingOmitsWhetherItIsComplete = true
        await service.setFaults(faults)

        do {
            _ = try await provider.listContainer(nil, pageToken: nil)
            XCTFail("a reply that never said whether it was complete was accepted")
        } catch let error as ProviderError {
            XCTAssertTrue(error.isRetryable)
        }
    }

    // MARK: - R-006: not confusing one file for another

    /// `" report.txt "` and `"report.txt"` are two different, valid S3 keys. An
    /// XML reader that tidied whitespace merged them into one — so deleting the
    /// item standing for the spaced name would have deleted the other file.
    func testKeysWithSurroundingSpacesStayDistinct() async throws {
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 50)
        let provider = make(service)
        await service.put(" report.txt ", Data("spaced".utf8))
        await service.put("report.txt", Data("plain".utf8))

        let page = try await provider.listContainer(nil, pageToken: nil)
        let keys = page.items.map(\.remoteID.rawValue).sorted()
        XCTAssertEqual(keys, [" report.txt ", "report.txt"])
        XCTAssertEqual(Set(page.items.map(\.id)).count, 2, "two different files shared one identity")

        let spaced = try XCTUnwrap(page.items.first { $0.remoteID.rawValue == " report.txt " })
        try await provider.delete(spaced.remoteID)
        let left = await service.keys()
        XCTAssertEqual(left, ["report.txt"], "deleting one file removed the other")
    }

    /// Rename `a` to `b`, then create a new `a`. Both files are alive, so they
    /// must not end up claiming to be the same file.
    func testANewFileTakingAFreedNameGetsItsOwnIdentity() async throws {
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 50)
        let provider = make(service)
        let first = try await provider.upload(
            InMemoryPayload("first"), name: "a.txt", to: nil, maximumChunkBytes: 64)
        let moved = try await provider.rename(first.remoteID, to: "b.txt")
        let second = try await provider.upload(
            InMemoryPayload("second"), name: "a.txt", to: nil, maximumChunkBytes: 64)

        XCTAssertEqual(moved.id, first.id, "the renamed file is still the same file")
        XCTAssertNotEqual(second.id, moved.id,
                          "two live files ended up sharing one identity")
    }

    // MARK: - R-006: not reporting a failure as a success

    /// A 200 with nothing useful in it is not proof the object was assembled.
    func testAFinishStepWithNoConfirmationIsTreatedAsUnknownRatherThanDone() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        var faults = InMemoryS3.Faults()
        faults.completeReturnsAnEmptyBody = true
        await service.setFaults(faults)
        let provider = make(service, planner: S3MultipartPlanner(multipartThresholdBytes: 1024))

        do {
            _ = try await provider.upload(
                InMemoryPayload(Data(repeating: 9, count: 20_000)),
                name: "unconfirmed.bin", to: nil, maximumChunkBytes: 4096)
            XCTFail("an unconfirmed upload was reported as finished")
        } catch let error as ProviderError {
            XCTAssertTrue(error.requiresReconciliation)
            XCTAssertFalse(error.isRetryable)
        }
    }

    // MARK: - R-006: untrusted replies

    /// A reply saying the last byte is the largest number a computer can hold
    /// must not crash the application while working out "the byte after that".
    func testAnAbsurdContentRangeIsRejectedRatherThanCrashing() {
        XCTAssertNil(S3Provider.servedRange(from: "bytes 0-9223372036854775807/*"))
        XCTAssertNil(S3Provider.servedRange(from: "nonsense"))
        XCTAssertNil(S3Provider.servedRange(from: "bytes 5-1/10"))
        XCTAssertEqual(S3Provider.servedRange(from: "bytes 2-5/11"),
                       ByteRange(lowerBound: 2, upperBound: 6))
    }

    // MARK: - R-006: only claiming a checksum we actually have

    /// A file sent in one piece gets a real end-to-end fingerprint, which S3
    /// checks and echoes back. That is the one checksum worth reporting.
    func testAOnePieceUploadCarriesAFingerprintS3Agreed() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let provider = make(service)
        let payload = Data("verify me".utf8)
        let item = try await provider.upload(
            InMemoryPayload(payload), name: "verified.txt", to: nil, maximumChunkBytes: 64)

        let expected = Data(SHA256.hash(data: payload)).base64EncodedString()
        XCTAssertEqual(item.remoteChecksum, expected)

        // A listing cannot report one, and must not invent one from the ETag —
        // an encrypted object's ETag has no dash either and is not a content
        // fingerprint at all.
        let page = try await provider.listContainer(nil, pageToken: nil)
        XCTAssertNil(page.items.first?.remoteChecksum)
    }

    // MARK: - Identities that outlive the app

    /// The gap the in-memory identity map documented, now closed.
    ///
    /// Upload a file, close everything, open it again, rename the file: it must
    /// still be the same file. Without a lasting record it would not be, and the
    /// rename would look like a deletion followed by a fresh upload — which for
    /// a large file means downloading it all over again for nothing.
    func testAFileIsStillTheSameFileAfterTheAppIsClosedAndReopened() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cloudmapped-s3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let databasePath = folder.appendingPathComponent("store.sqlite")

        // The pretend bucket outlives both runs, exactly as a real one would.
        let service = InMemoryS3(bucket: "examplebucket", pageSize: 50)

        func openTheApp() throws -> RemoteItemStore {
            let database = try SQLiteStore(url: databasePath)
            try CloudMappedSchema.bringUpToDate(database)
            return RemoteItemStore(store: database)
        }

        // --- First run ---
        let firstIdentity: UUID
        do {
            let items = try openTheApp()
            try await items.rememberConnection(id: connectionID, provider: "s3", label: "Test bucket")
            let provider = make(service, identities: PathIdentityMap(
                connection: connectionID, durable: items))
            firstIdentity = try await provider.upload(
                InMemoryPayload("my important file"), name: "notes.txt",
                to: nil, maximumChunkBytes: 64).id
        }

        // --- Second run, everything in memory thrown away ---
        let items = try openTheApp()
        let provider = make(service, identities: PathIdentityMap(
            connection: connectionID, durable: items))

        let listed = try await provider.listContainer(nil, pageToken: nil)
        let seen = try XCTUnwrap(listed.items.first { $0.name == "notes.txt" })
        XCTAssertEqual(seen.id, firstIdentity, "the file was not recognised after a restart")

        let renamed = try await provider.rename(seen.remoteID, to: "thoughts.txt")
        XCTAssertEqual(renamed.id, firstIdentity,
                       "a rename after a restart looked like a different file")

        // And the rename is written down too, so a THIRD run agrees.
        let afterwards = try await items.item(connection: connectionID, remoteID: "thoughts.txt")
        XCTAssertEqual(afterwards?.id, firstIdentity)
        let oldPlace = try await items.item(connection: connectionID, remoteID: "notes.txt")
        XCTAssertNil(oldPlace)
    }
}
