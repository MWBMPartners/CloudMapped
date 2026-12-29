// =============================================================================
// CloudMapped — TransferRecoveryPassTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// The whole crash-recovery story, end to end: a real database, real journal
// files on disk, and a process that is killed part-way through.
// =============================================================================

import XCTest
import Foundation
import CryptoKit
@testable import CloudMappedRuntime
import CloudMappedCore
import CloudMappedTestSupport

final class TransferRecoveryPassTests: XCTestCase {

    private var folder: URL!
    private var store: SQLiteStore!
    private var register: TransferRegister!
    private let account = UUID()
    private let when = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteStore(url: folder.appendingPathComponent("store.sqlite"))
        try CloudMappedSchema.bringUpToDate(store)
        let items = RemoteItemStore(store: store)
        try await items.rememberConnection(id: account, provider: "mock", label: "Test")
        register = TransferRegister(store: store)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func journalURL(_ job: UUID) -> URL {
        folder.appendingPathComponent("\(job.uuidString).journal")
    }

    private func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func makePass(_ provider: any StorageProvider) -> TransferRecoveryPass {
        let instant = when
        return TransferRecoveryPass(
            register: register,
            leases: JobLeases(store: store, ownerKind: .backgroundService, clock: { instant }),
            engine: TransferEngine(process: .backgroundService, clock: { instant }),
            openJournal: { job, path in
                try JobJournal(job: job, store: AppendOnlyJournalStore(url: URL(fileURLWithPath: path)),
                               process: .backgroundService, clock: { instant })
            },
            providerFor: { _ in provider })
    }

    /// Sets up a job that was interrupted with its outcome unknown, exactly as a
    /// closing laptop lid would leave it, and writes it all to real files.
    private func interruptedJob(
        named name: String, contents: String, on provider: any StorageProvider,
        verification: VerificationLevel = .strong
    ) async throws -> UUID {
        let id = UUID()
        let path = journalURL(id)
        try await register.record(
            job: id, connection: account, state: .transferring,
            journalPath: path.path, at: when,
            targetName: name, sourceSizeBytes: Int64(contents.utf8.count),
            sourceChecksum: fingerprint(contents), verification: verification)

        let journal = try JobJournal(
            job: id, store: AppendOnlyJournalStore(url: path),
            process: .backgroundService, clock: { [when] in when })
        try await journal.transition(to: .validating, reason: "checking")
        try await journal.transition(to: .transferring, reason: "sending")
        do {
            _ = try await journal.attempting("upload \(name)") {
                _ = try await provider.upload(InMemoryPayload(contents), name: name,
                                              to: nil, maximumChunkBytes: 4096)
                throw ProviderError.indeterminate(detail: "no answer came back")
            }
        } catch {}
        await journal.close()      // the process dies
        return id
    }

    // MARK: - The whole story

    /// The file did arrive. The sweep asks, finds it, and marks the job
    /// finished — without sending anything again.
    func testTheSweepFinishesAJobWhoseFileDidArrive() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let job = try await interruptedJob(named: "arrived.txt", contents: "here", on: provider)

        let results = try await makePass(provider).run()
        XCTAssertEqual(results.count, 1)
        guard case .finished = results[0].outcome else {
            return XCTFail("got \(results[0].outcome)")
        }

        // Nothing was sent again.
        let count = await provider.itemCount()
        XCTAssertEqual(count, 1)

        // And the list agrees, so a second sweep finds nothing left to do.
        let stillUnfinished = try await register.unfinished()
        XCTAssertTrue(stillUnfinished.isEmpty, "the job was resolved but the list still says otherwise")
    }

    /// Nothing arrived. The sweep works that out but deliberately does NOT send
    /// it again — that is a decision for the transfer queue, with everything
    /// else it knows, not a side effect of tidying up at startup.
    func testTheSweepGetsAJobReadyToTryAgainWithoutSendingAnything() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let id = UUID()
        let path = journalURL(id)
        try await register.record(
            job: id, connection: account, state: .transferring, journalPath: path.path, at: when,
            targetName: "never-arrived.txt", sourceSizeBytes: 4,
            sourceChecksum: fingerprint("gone"), verification: .strong)

        let journal = try JobJournal(job: id, store: AppendOnlyJournalStore(url: path),
                                     process: .backgroundService, clock: { [when] in when })
        try await journal.transition(to: .validating, reason: "checking")
        try await journal.transition(to: .transferring, reason: "sending")
        do {
            _ = try await journal.attempting("upload never-arrived.txt") {
                throw ProviderError.indeterminate(detail: "no answer came back")
            }
        } catch {}
        await journal.close()

        let results = try await makePass(provider).run()
        XCTAssertEqual(results.count, 1)
        // Ready to try again, with the risk PASSED ON rather than acted on:
        // this service gives every upload its own identity, so whoever sends it
        // next needs to know that a late arrival would mean two copies.
        guard case let .readyToTryAgain(risk) = results[0].outcome else {
            return XCTFail("got \(results[0].outcome)")
        }
        XCTAssertEqual(risk, .couldLeaveTwoCopies)
        let count = await provider.itemCount()
        XCTAssertEqual(count, 0, "the sweep sent a file; it should only work out what happened")
    }

    /// Something is at the destination that cannot be accounted for. Nothing is
    /// touched, and a person is told.
    func testAnUnexplainedFileAtTheDestinationIsReportedAndLeftAlone() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        // Somebody else's file, same name, different content.
        _ = try await provider.upload(InMemoryPayload("not ours at all"), name: "clash.txt",
                                      to: nil, maximumChunkBytes: 64)

        let id = UUID()
        let path = journalURL(id)
        try await register.record(
            job: id, connection: account, state: .transferring, journalPath: path.path, at: when,
            targetName: "clash.txt", sourceSizeBytes: 4,
            sourceChecksum: fingerprint("ours"), verification: .strong)
        let journal = try JobJournal(job: id, store: AppendOnlyJournalStore(url: path),
                                     process: .backgroundService, clock: { [when] in when })
        try await journal.transition(to: .validating, reason: "checking")
        try await journal.transition(to: .transferring, reason: "sending")
        do {
            _ = try await journal.attempting("upload clash.txt") {
                throw ProviderError.indeterminate(detail: "no answer")
            }
        } catch {}
        await journal.close()

        let results = try await makePass(provider).run()
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].needsAttention, "got \(results[0].outcome)")

        // Untouched.
        let survivor = try await provider.describe("item-000000000000")
        XCTAssertNotNil(survivor)
        let count = await provider.itemCount()
        XCTAssertEqual(count, 1, "the unexplained file was removed or added to")
    }

    /// A job another part of the app already has must be left completely alone.
    func testAJobSomebodyElseIsDoingIsLeftAlone() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let job = try await interruptedJob(named: "busy.txt", contents: "here", on: provider)

        // Another part of the app takes it first.
        let instant = when
        let other = JobLeases(store: store, ownerKind: .sessionAgent, clock: { instant })
        _ = try await other.claim(job, for: 3600)

        let results = try await makePass(provider).run()
        XCTAssertEqual(results.count, 1)
        guard case .somebodyElseHasIt = results[0].outcome else {
            return XCTFail("got \(results[0].outcome)")
        }
    }

    /// A job whose written record is damaged is reported, not started again from
    /// scratch. Something was attempted, and repeating it blindly is exactly
    /// what the rules forbid.
    func testADamagedRecordIsReportedRatherThanStartedAgain() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let job = try await interruptedJob(named: "damaged.txt", contents: "here", on: provider)

        // Lose a record from the MIDDLE. A damaged last line is expected and
        // discardable; a hole in the middle is not, because everything after it
        // describes a job whose earlier history is missing.
        let path = journalURL(job)
        let text = try String(contentsOf: path, encoding: .utf8)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertGreaterThan(lines.count, 3, "the fixture did not write enough records")
        lines.remove(at: 1)
        try lines.joined(separator: "\n").write(to: path, atomically: true, encoding: .utf8)

        let results = try await makePass(provider).run()
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].needsAttention, "got \(results[0].outcome)")

        let count = await provider.itemCount()
        XCTAssertEqual(count, 1, "a damaged record led to something being sent")
    }

    /// The sweep must report on EVERY job it looked at. One that silently
    /// skipped the awkward ones would leave a user believing their files were
    /// stored when some of them are not.
    func testEveryUnfinishedJobIsAccountedFor() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        var jobs: [UUID] = []
        for n in 1...4 {
            jobs.append(try await interruptedJob(named: "file-\(n).txt", contents: "c\(n)",
                                                 on: provider))
        }

        let results = try await makePass(provider).run()
        XCTAssertEqual(Set(results.map(\.job)), Set(jobs))
        XCTAssertEqual(results.count, 4)
    }

    /// A job that finished cleanly is not in the list of unfinished work, so the
    /// sweep never looks at it.
    func testFinishedJobsAreNotSweptAgain() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        try await register.record(job: UUID(), connection: account, state: .committed,
                                  journalPath: "/nowhere", at: when)
        try await register.record(job: UUID(), connection: account, state: .cancelled,
                                  journalPath: "/nowhere", at: when)
        let results = try await makePass(provider).run()
        XCTAssertTrue(results.isEmpty, "a finished job was swept: \(results)")
    }

    // MARK: - Setting a job aside for a person

    /// A job handed to a person must be WRITTEN DOWN as such. Otherwise the next
    /// startup asks the destination the same question, reaches the same
    /// conclusion and reports it again, for ever.
    func testAJobHandedToAPersonIsWrittenDownAndNotSweptAgain() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        _ = try await provider.upload(InMemoryPayload("not ours at all"), name: "clash.txt",
                                      to: nil, maximumChunkBytes: 64)
        let id = UUID()
        let path = journalURL(id)
        try await register.record(
            job: id, connection: account, state: .transferring, journalPath: path.path, at: when,
            targetName: "clash.txt", sourceSizeBytes: 4,
            sourceChecksum: fingerprint("ours"), verification: .strong)
        let journal = try JobJournal(job: id, store: AppendOnlyJournalStore(url: path),
                                     process: .backgroundService, clock: { [when] in when })
        try await journal.transition(to: .validating, reason: "checking")
        try await journal.transition(to: .transferring, reason: "sending")
        do {
            _ = try await journal.attempting("upload clash.txt") {
                throw ProviderError.indeterminate(detail: "no answer")
            }
        } catch {}
        await journal.close()

        let first = try await makePass(provider).run()
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(first[0].needsAttention)

        // Written down, with an explanation somebody could actually act on.
        let waiting = try await register.setAside()
        XCTAssertEqual(waiting.map(\.job), [id])
        XCTAssertNotNil(waiting.first?.setAsideReason)
        XCTAssertFalse(waiting.first?.setAsideReason?.isEmpty ?? true)

        // And not swept again, so the report does not repeat for ever.
        let second = try await makePass(provider).run()
        XCTAssertTrue(second.isEmpty, "a job waiting for a person was swept again: \(second)")
    }

    /// The list of files CloudMapped has given up on has to be reachable. One
    /// that is not looks exactly like a file it was never asked about.
    func testTheListOfJobsWaitingForAPersonCanBeRead() async throws {
        try await register.record(job: UUID(), connection: account, state: .retryableFailure,
                                  journalPath: "/nowhere", at: when)
        let stuck = try await register.unfinished()
        XCTAssertEqual(stuck.count, 1)

        try await register.setAside(stuck[0].job, because: "something needs looking at", at: when)
        let waiting = try await register.setAside()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting[0].setAsideReason, "something needs looking at")
        XCTAssertTrue(waiting[0].isSetAside)

        // Once dealt with, it goes back into ordinary circulation.
        try await register.bringBack(stuck[0].job, at: when)
        let backInPlay = try await register.unfinished()
        XCTAssertEqual(backInPlay.count, 1)
        XCTAssertFalse(backInPlay[0].isSetAside)
        let stillWaiting = try await register.setAside()
        XCTAssertTrue(stillWaiting.isEmpty)
    }

    /// Being unable to reach a service is very likely temporary — no internet, a
    /// laptop just woken. Writing the job off for a person would turn a
    /// five-minute outage into a pile of manual work.
    func testAServiceThatCannotBeReachedDoesNotWriteTheJobOff() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let job = try await interruptedJob(named: "later.txt", contents: "here", on: provider)

        struct NoInternet: Error {}
        let instant = when
        let pass = TransferRecoveryPass(
            register: register,
            leases: JobLeases(store: store, ownerKind: .backgroundService, clock: { instant }),
            engine: TransferEngine(process: .backgroundService, clock: { instant }),
            openJournal: { id, path in
                try JobJournal(job: id, store: AppendOnlyJournalStore(url: URL(fileURLWithPath: path)),
                               process: .backgroundService, clock: { instant })
            },
            providerFor: { _ in throw NoInternet() })

        let results = try await pass.run()
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].needsAttention)

        let waiting = try await register.setAside()
        XCTAssertTrue(waiting.isEmpty, "a temporary outage wrote the job off for a person")

        // And once the service is reachable again, the ordinary sweep resolves it.
        let later = try await makePass(provider).run()
        XCTAssertEqual(later.count, 1)
        guard case .finished = later[0].outcome else {
            return XCTFail("got \(later[0].outcome)")
        }
        _ = job
    }

    // MARK: - R-009

    /// A download must NOT be resolved by asking the far end. The file there is
    /// untouched and matches perfectly, so the job would be recorded as finished
    /// while the local copy is half-written — and the list does not record where
    /// that local copy is, so there is nothing to check it against either.
    func testADownloadIsNotMarkedFinishedByLookingAtTheFarEnd() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let item = try await provider.upload(InMemoryPayload("the whole file"), name: "wanted.txt",
                                             to: nil, maximumChunkBytes: 64)
        let id = UUID()
        let path = journalURL(id)
        try await register.record(
            job: id, connection: account, state: .transferring, journalPath: path.path, at: when,
            operation: .download, targetIdentifier: item.remoteID,
            sourceSizeBytes: item.sizeInBytes, sourceChecksum: item.remoteChecksum,
            verification: .strong)

        let results = try await makePass(provider).run()
        XCTAssertEqual(results.count, 1)
        guard case .readyToTryAgain = results[0].outcome else {
            return XCTFail("a half-finished download was recorded as done: \(results[0].outcome)")
        }
    }

    /// A job taken over while the sweep was busy asking the far end must not
    /// have conclusions written about it by the process that lost it.
    func testAJobTakenOverWhileWeWereAskingIsLeftToItsNewOwner() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let job = try await interruptedJob(named: "contested.txt", contents: "here", on: provider)

        // A pass whose "reach the service" step is where the job gets taken.
        let instant = when
        let ourLeases = JobLeases(store: store, ownerKind: .backgroundService, clock: { instant })
        let store = self.store!
        let pass = TransferRecoveryPass(
            register: register, leases: ourLeases,
            engine: TransferEngine(process: .backgroundService, clock: { instant }),
            openJournal: { id, path in
                try JobJournal(job: id, store: AppendOnlyJournalStore(url: URL(fileURLWithPath: path)),
                               process: .backgroundService, clock: { instant })
            },
            providerFor: { _ in
                // Somebody else takes the job while we are reaching the service.
                let thief = JobLeases(store: store, ownerKind: .sessionAgent,
                                      clock: { instant.addingTimeInterval(1_000_000) })
                _ = try await thief.claim(job, for: 3600)
                return provider
            })

        let results = try await pass.run()
        XCTAssertEqual(results.count, 1)
        guard case .somebodyElseHasIt = results[0].outcome else {
            return XCTFail("we carried on with a job that had been taken from us: "
                           + "\(results[0].outcome)")
        }
    }
}
