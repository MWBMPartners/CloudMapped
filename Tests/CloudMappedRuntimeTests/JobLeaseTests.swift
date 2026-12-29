// =============================================================================
// CloudMapped — JobLeaseTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// Uses a real database, because what is being checked is that the DATABASE
// refuses two owners at once. A stand-in would only check this file's opinion
// of what SQLite does.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore

final class JobLeaseTests: XCTestCase {

    private var folder: URL!
    private var store: SQLiteStore!
    private var register: TransferRegister!
    private let account = UUID()
    private let job = UUID()
    private var now = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-lease-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteStore(url: folder.appendingPathComponent("store.sqlite"))
        try CloudMappedSchema.bringUpToDate(store)

        let items = RemoteItemStore(store: store)
        try await items.rememberConnection(id: account, provider: "s3", label: "Test")
        register = TransferRegister(store: store)
        try await register.record(job: job, connection: account, state: .queued,
                                  journalPath: "/tmp/journal", at: now)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func leases(_ kind: ProcessIdentity = .backgroundService,
                        at moment: Date? = nil) -> JobLeases {
        let instant = moment ?? now
        return JobLeases(store: store, ownerKind: kind, clock: { instant })
    }

    // MARK: - The schema

    /// Compared against the current version rather than a number written here,
    /// so adding a step does not break a test about ownership.
    func testTheOwnershipColumnsExistAndTheDatabaseIsUpToDate() throws {
        XCTAssertEqual(try store.schemaVersion, CloudMappedSchema.currentVersion)
        XCTAssertEqual(try store.integrityProblems(), [])
        let columns = try store.query("SELECT name FROM pragma_table_info('transfers');") {
            $0.text(0) ?? ""
        }
        XCTAssertTrue(columns.contains("owner"))
        XCTAssertTrue(columns.contains("claim_number"))
    }

    /// A step already applied must not be applied again. This is what makes the
    /// list of steps safe to append to.
    func testTheStepsAreOnlyEverAppliedOnce() throws {
        XCTAssertTrue(try CloudMappedSchema.bringUpToDate(store).isEmpty)
    }

    // MARK: - One owner at a time

    func testTwoPartsOfTheAppCannotBothTakeTheSameJob() async throws {
        let first = leases(.backgroundService)
        let second = leases(.sessionAgent)

        let claim = try await first.claim(job)
        XCTAssertEqual(claim.number, 1)

        do {
            _ = try await second.claim(job)
            XCTFail("two parts of the app both took the same job")
        } catch let refusal as LeaseRefusal {
            guard case .heldBySomebodyElse = refusal else {
                return XCTFail("wrong refusal: \(refusal)")
            }
        }
    }

    /// A process that dies cannot let go of its own claim, so an unrenewed claim
    /// has to run out on its own — otherwise the job is stuck for ever.
    func testAClaimThatIsNeverRenewedRunsOutSoTheJobIsNotStuckForEver() async throws {
        let died = leases(.backgroundService, at: now)
        _ = try await died.claim(job, for: 60)

        // Two minutes later, with the first process gone.
        let later = now.addingTimeInterval(120)
        let next = leases(.sessionAgent, at: later)
        let claim = try await next.claim(job)
        XCTAssertEqual(claim.number, 2, "taking over must count as a new claim")
    }

    /// The case that actually matters. A process is not dead, only slow. Its
    /// claim ran out, somebody else took the job, and now it wakes up and tries
    /// to carry on. It must find out and stop.
    func testASlowProcessFindsOutItLostTheJobRatherThanCarryingOn() async throws {
        let slow = leases(.backgroundService, at: now)
        let claim = try await slow.claim(job, for: 60)

        let later = now.addingTimeInterval(120)
        let other = leases(.sessionAgent, at: later)
        _ = try await other.claim(job)

        // The slow one wakes up and checks before touching the far end.
        let wokeUp = leases(.backgroundService, at: later.addingTimeInterval(1))
        do {
            _ = try await wokeUp.confirmStillOurs(claim)
            XCTFail("a process carried on with a job that had been taken from it")
        } catch let refusal as LeaseRefusal {
            guard case let .lostWhileWeWereNotLooking(held, current) = refusal else {
                return XCTFail("wrong refusal: \(refusal)")
            }
            XCTAssertEqual(held, 1)
            XCTAssertEqual(current, 2)
        }
    }

    /// Renewing our own claim must not count as taking it from anybody, and must
    /// not invalidate work we already have in flight.
    func testRenewingOurOwnClaimKeepsTheSameNumber() async throws {
        let instant = now
        let mine = JobLeases(store: store, ownerKind: .backgroundService, clock: { instant })
        let claim = try await mine.claim(job, for: 60)
        let renewed = try await mine.confirmStillOurs(claim, extendingBy: 300)
        XCTAssertEqual(renewed.number, claim.number, "renewing invalidated our own work")
        XCTAssertGreaterThan(renewed.expiresAt, claim.expiresAt)
    }

    func testLettingGoAllowsSomebodyElseToStartAtOnce() async throws {
        let first = leases(.backgroundService)
        let claim = try await first.claim(job, for: 3600)
        try await first.release(claim)

        let second = leases(.sessionAgent)
        let taken = try await second.claim(job)
        XCTAssertEqual(taken.number, 2)
    }

    /// Letting go must not bump the number. Letting go is not taking over, and
    /// bumping it would invalidate our own in-flight work for no reason.
    func testLettingGoDoesNotCountAsATakeover() async throws {
        let mine = leases(.backgroundService)
        let claim = try await mine.claim(job, for: 3600)
        try await mine.release(claim)
        let holder = try await mine.holder(of: job)
        XCTAssertNil(holder, "the job was not actually let go")

        let again = try await mine.claim(job)
        XCTAssertEqual(again.number, 2, "the number must still count up on a fresh claim")
    }

    func testAJobNobodyListedCannotBeClaimed() async throws {
        do {
            _ = try await leases().claim(UUID())
            XCTFail("a job that does not exist was claimed")
        } catch let refusal as LeaseRefusal {
            guard case .notListed = refusal else { return XCTFail("wrong refusal: \(refusal)") }
        }
    }

    /// Several parts of the app going for the same job at the same moment: one
    /// must win and the rest must be told no. Not "usually one" — exactly one.
    func testWhenEverybodyGrabsAtOnceExactlyOneWins() throws {
        let attempts = 12
        let group = DispatchGroup()
        let tally = Tally()
        let instant = now

        for _ in 0..<attempts {
            DispatchQueue.global().async(group: group) { [store, job] in
                let leases = JobLeases(store: store!, ownerKind: .backgroundService,
                                       clock: { instant })
                let semaphore = DispatchSemaphore(value: 0)
                Task {
                    var won = false
                    do {
                        _ = try await leases.claim(job, for: 600)
                        won = true
                    } catch {
                        won = false
                    }
                    tally.note(won)
                    semaphore.signal()
                }
                semaphore.wait()
            }
        }
        group.wait()

        XCTAssertEqual(tally.won, 1, "\(tally.won) parts of the app all believed they had the job")
        XCTAssertEqual(tally.lost, attempts - 1)
        let number = try store.query("SELECT claim_number FROM transfers WHERE job = ?;",
                                     [.text(job.uuidString)]) { $0.integer(0) ?? 0 }.first
        XCTAssertEqual(number, 1, "the job was claimed more than once")
    }
}

/// Counts wins and losses from several threads at once.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var wins = 0
    private var losses = 0
    func note(_ won: Bool) { lock.lock(); if won { wins += 1 } else { losses += 1 }; lock.unlock() }
    var won: Int { lock.lock(); defer { lock.unlock() }; return wins }
    var lost: Int { lock.lock(); defer { lock.unlock() }; return losses }
}
