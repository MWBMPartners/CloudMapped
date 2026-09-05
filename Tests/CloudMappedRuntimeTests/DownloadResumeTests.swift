// =============================================================================
// CloudMapped — DownloadResumeTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// The one that matters here is the splice: carrying on from byte 900,000 when
// somebody has replaced the file produces something the right length, never
// corrupted in transit, and complete nonsense.
// =============================================================================

import XCTest
import Foundation
import CryptoKit
@testable import CloudMappedRuntime
import CloudMappedCore
import CloudMappedTestSupport

final class DownloadResumeTests: XCTestCase {

    private var folder: URL!
    private let when = Date(timeIntervalSince1970: 1_700_000_000)
    private var opened: [JobJournal] = []

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-download-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for journal in opened { await journal.close() }
        opened = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func engine() -> TransferEngine {
        TransferEngine(process: .backgroundService, clock: { [when] in when })
    }

    private func job(_ verification: VerificationLevel = .strong) -> TransferJob {
        TransferJob(id: UUID(), operation: .download, source: UUID(), destination: UUID(),
                    priority: .normal, requestedVerification: verification, createdAt: when)
    }

    private func journal(_ id: UUID = UUID()) throws -> JobJournal {
        for open in opened { Task { await open.close() } }
        let store = AppendOnlyJournalStore(url: folder.appendingPathComponent("\(id).journal"))
        let made = try JobJournal(job: id, store: store, process: .backgroundService,
                                  clock: { [when] in when })
        opened.append(made)
        return made
    }

    private func staging(_ name: String = "partial.bin") -> StagingFile {
        StagingFile(url: folder.appendingPathComponent(name))
    }

    private func allowed() -> TransferPrecondition {
        TransferPrecondition(
            capability: CapabilityDecision(
                name: "provider.mock.download",
                verdicts: CapabilityLayer.allCases.map {
                    LayerVerdict(layer: $0, raw: .allow, resolved: .allow)
                }),
            sourceIsStable: true, sourceSizeBytes: nil)
    }

    private func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - The ordinary case

    func testAFileIsFetchedAndChecked() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let payload = Data((0..<4000).map { UInt8($0 % 251) })
        let item = try await provider.upload(InMemoryPayload(payload), name: "big.bin",
                                             to: nil, maximumChunkBytes: 512)
        let place = staging()

        let outcome = try await engine().download(
            item.remoteID, into: place, using: provider,
            job: job(), journal: try journal(), precondition: allowed())

        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(try Data(contentsOf: place.url), payload)
    }

    /// The user's existing file must not be touched. The bytes go somewhere else
    /// and this says where — a download interrupted at ninety per cent must
    /// never have destroyed a good file.
    func testTheBytesGoSomewhereElseAndNotOverTheUsersFile() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let item = try await provider.upload(InMemoryPayload("new contents"), name: "doc.txt",
                                             to: nil, maximumChunkBytes: 64)

        let theirs = folder.appendingPathComponent("doc.txt")
        try Data("the user's own file".utf8).write(to: theirs)

        _ = try await engine().download(
            item.remoteID, into: staging("doc.txt.part"), using: provider,
            job: job(), journal: try journal(), precondition: allowed())

        XCTAssertEqual(try Data(contentsOf: theirs), Data("the user's own file".utf8),
                       "the download wrote over the user's file")
    }

    // MARK: - Carrying on

    func testAPartFinishedDownloadCarriesOnFromWhereItStopped() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let payload = Data((0..<4000).map { UInt8($0 % 251) })
        let item = try await provider.upload(InMemoryPayload(payload), name: "big.bin",
                                             to: nil, maximumChunkBytes: 512)
        let place = staging()

        // As if an earlier attempt had fetched the first 1,500 bytes.
        try payload.prefix(1500).write(to: place.url)
        XCTAssertEqual(try place.bytesAlreadyHere(), 1500)

        let outcome = try await engine().download(
            item.remoteID, into: place, using: provider,
            job: job(), journal: try journal(), precondition: allowed(),
            expectedContentMarker: item.contentGeneration)

        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(try Data(contentsOf: place.url), payload,
                       "carrying on produced a different file")
    }

    /// THE SPLICE. Somebody replaced the file while we were away. Carrying on
    /// from byte 1,500 would put the end of a NEW version onto the start of an
    /// OLD one — right length, never corrupted in transit, complete nonsense.
    func testAFileThatChangedWhileWeWereAwayIsFetchedAgainRatherThanSpliced() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let oldVersion = Data(repeating: 0xAA, count: 4000)
        let item = try await provider.upload(InMemoryPayload(oldVersion), name: "changing.bin",
                                             to: nil, maximumChunkBytes: 512)
        let markerWeSaw = item.contentGeneration

        // Half of the OLD version already fetched.
        let place = staging()
        try oldVersion.prefix(2000).write(to: place.url)

        // Somebody replaces the file at the far end.
        try await provider.delete(item.remoteID)
        let newVersion = Data(repeating: 0xBB, count: 4000)
        let replaced = try await provider.upload(InMemoryPayload(newVersion), name: "changing.bin",
                                                 to: nil, maximumChunkBytes: 512)
        XCTAssertNotEqual(replaced.contentGeneration, markerWeSaw)

        let outcome = try await engine().download(
            replaced.remoteID, into: place, using: provider,
            job: job(), journal: try journal(), precondition: allowed(),
            expectedContentMarker: markerWeSaw)

        XCTAssertTrue(outcome.succeeded)
        let result = try Data(contentsOf: place.url)
        XCTAssertEqual(result, newVersion,
                       "two versions were spliced together into a file that is the right length "
                       + "and complete nonsense")
        XCTAssertFalse(result.contains(0xAA), "part of the old version survived")
    }

    /// A file already fully fetched is not fetched again — only checked.
    func testAnAlreadyCompleteDownloadIsOnlyChecked() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let payload = Data((0..<500).map { UInt8($0 % 251) })
        let item = try await provider.upload(InMemoryPayload(payload), name: "done.bin",
                                             to: nil, maximumChunkBytes: 64)
        let place = staging()
        try payload.write(to: place.url)

        let outcome = try await engine().download(
            item.remoteID, into: place, using: provider,
            job: job(), journal: try journal(), precondition: allowed(),
            expectedContentMarker: item.contentGeneration)
        XCTAssertTrue(outcome.succeeded)
    }

    // MARK: - Checking what arrived

    /// Carrying on from a length has a gap: an operating system can record a
    /// file as longer before the bytes reach the disk. Nothing about the lengths
    /// would catch that. Comparing the whole file against a fingerprint does.
    func testAPartFinishedFileWithAHoleInItIsCaught() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let payload = Data((0..<3000).map { UInt8($0 % 251) })
        let item = try await provider.upload(InMemoryPayload(payload), name: "holed.bin",
                                             to: nil, maximumChunkBytes: 512)

        // A file that CLAIMS 1,500 bytes but whose contents are wrong — exactly
        // what a crash between the length being recorded and the bytes landing
        // would leave.
        let place = staging()
        try Data(repeating: 0, count: 1500).write(to: place.url)

        do {
            _ = try await engine().download(
                item.remoteID, into: place, using: provider,
                job: job(), journal: try journal(), precondition: allowed(),
                expectedContentMarker: item.contentGeneration)
            XCTFail("a file with a hole in it was accepted")
        } catch let failure as TransferFailure {
            guard case .whatArrivedIsNotWhatWasSent = failure else {
                return XCTFail("wrong failure: \(failure)")
            }
        }
    }

    /// A service that cannot send part of a file has to send all of it. Wasteful,
    /// and correct — the alternative is a file with a hole in it.
    func testAServiceThatCannotSendPartOfAFileStartsAgain() async throws {
        var manifest = MockProvider.fullyCapableManifest(id: "noranges")
        manifest = ProviderManifest(
            id: manifest.id, displayName: manifest.displayName,
            supportedOperations: manifest.supportedOperations.subtracting([.ranges]),
            apiProvenance: manifest.apiProvenance, supportState: manifest.supportState)
        let provider = MockProvider(manifest: manifest)
        let payload = Data((0..<2000).map { UInt8($0 % 251) })
        let item = try await provider.upload(InMemoryPayload(payload), name: "whole.bin",
                                             to: nil, maximumChunkBytes: 512)

        let place = staging()
        try payload.prefix(800).write(to: place.url)

        let outcome = try await engine().download(
            item.remoteID, into: place, using: provider,
            job: job(), journal: try journal(), precondition: allowed(),
            expectedContentMarker: item.contentGeneration)

        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(try Data(contentsOf: place.url), payload,
                       "the part already held was left in place and written past")
    }

    /// A service that sends a different part of the file from the one asked for
    /// must be refused. Writing those bytes onto the end anyway puts the wrong
    /// bytes in the right place, which no check of the LENGTH would catch.
    func testAServiceThatSendsTheWrongPartIsRefused() async throws {
        let provider = WrongRangeProvider()
        let place = staging()
        try Data(repeating: 1, count: 100).write(to: place.url)

        do {
            _ = try await engine().download(
                "anything", into: place, using: provider,
                job: job(.basic), journal: try journal(), precondition: allowed(),
                expectedContentMarker: Generation("v1"))
            XCTFail("the wrong part of the file was accepted")
        } catch {}
    }

    // MARK: - Staging on its own

    func testTheHoldingPlaceReportsWhatItHolds() throws {
        let place = staging("counting.bin")
        XCTAssertEqual(try place.bytesAlreadyHere(), 0, "a file that does not exist holds nothing")
        try Data(repeating: 7, count: 42).write(to: place.url)
        XCTAssertEqual(try place.bytesAlreadyHere(), 42)
    }

    func testTheHoldingPlaceOnlyEverAddsToTheEnd() async throws {
        let place = staging("appending.bin")
        _ = try await place.append(ByteChunks.of(Data([1, 2, 3]), inPiecesOfAtMost: 2))
        _ = try await place.append(ByteChunks.of(Data([4, 5]), inPiecesOfAtMost: 2))
        XCTAssertEqual(try Data(contentsOf: place.url), Data([1, 2, 3, 4, 5]))
    }

    func testThrowingAwayAThingThatIsNotThereIsNotAnError() throws {
        XCTAssertNoThrow(try staging("never-existed.bin").discardBecauseItIsProvenUseless())
    }
}

/// Sends a different part of the file from the one asked for.
private struct WrongRangeProvider: StorageProvider {
    let manifest = MockProvider.fullyCapableManifest(id: "wrongrange")

    func describe(_ i: RemoteItemID) async throws -> RemoteItem? {
        RemoteItem(id: UUID(), provider: "wrongrange", connection: UUID(), remoteID: i,
                   kind: .file, name: "x", sizeInBytes: 1000,
                   contentGeneration: Generation("v1"))
    }
    func download(_ i: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        // Asked for bytes from 100; sends them from 0.
        PayloadStream(
            totalBytes: 1000,
            servedRange: ByteRange(lowerBound: 0, upperBound: 900),
            bytes: ByteChunks.of(Data(repeating: 9, count: 900), inPiecesOfAtMost: 64))
    }
    func listContainer(_ c: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        ItemPage(items: [])
    }
    func upload(_ s: any PayloadSource, name: String, to c: RemoteItemID?,
                maximumChunkBytes: Int) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.upload)
    }
    func rename(_ i: RemoteItemID, to n: String) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.rename)
    }
    func delete(_ i: RemoteItemID) async throws { throw ProviderError.unsupportedOperation(.delete) }
    func createContainer(named n: String, in p: RemoteItemID?) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.containers)
    }
    func quota() async throws -> ProviderQuota { throw ProviderError.unsupportedOperation(.quota) }
}
