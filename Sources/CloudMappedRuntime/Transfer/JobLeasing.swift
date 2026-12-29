// =============================================================================
// CloudMapped — JobLeasing.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A way for one part of the app to say "I am doing this job" so that no other
//   part starts doing it as well.
//
// WHY IT MATTERS
//   CloudMapped is not one program. There is the app the user sees, a
//   background service that keeps working when the app is closed, and a Finder
//   extension. After a restart they all look at the same list of unfinished
//   work. Without something stopping them, all three pick up the same job and
//   all three send the same file — so the user gets three copies, or three
//   attempts race each other's recovery and none of them can say what happened.
//
// THE HARD CASE IS NOT A PROCESS THAT DIED
//   A process that died is easy: its claim stops being renewed, expires, and
//   somebody else takes over. The awkward one is a process that is merely SLOW.
//   It is still alive, it has been stuck on something for two minutes, its claim
//   has quietly expired, and somebody else has taken the job — and it is about
//   to carry on working as though nothing happened.
//
//   The claim number is what catches that. Every claim gets a number one higher
//   than the last, and the holder keeps the number it was given. Before doing
//   anything that touches the far end, it checks that its number is still the
//   current one. A stale number means it lost the job while it was not looking,
//   and it stops.
//
// WHAT THIS DOES NOT SOLVE, STATED PLAINLY
//   There is still a gap between checking and acting. A process can confirm it
//   holds the job, be suspended, lose the claim, and then send the request it
//   was about to send. The check narrows that window from minutes to
//   microseconds; it does not close it.
//
//   Closing it entirely needs the far end to refuse a request carrying an old
//   number, and almost no storage service offers that. So the honest position
//   is: this makes two processes overlapping very unlikely, and the write-ahead
//   journal plus reconciliation are what make the overlap survivable if it
//   happens anyway. Both are needed. Neither alone is enough.
// =============================================================================

import Foundation
import CloudMappedCore

/// Proof that one process currently owns a job.
public struct JobClaim: Sendable, Hashable {
    public let job: UUID
    /// Which process holds it. Unique per RUN, not per kind of process — two
    /// runs of the same background service are two different holders.
    public let owner: UUID
    public let ownerKind: ProcessIdentity
    /// The claim's number. Counts up and never resets.
    public let number: Int64
    public let expiresAt: Date

    public func hasExpired(at moment: Date) -> Bool { moment >= expiresAt }
}

/// Why a job could not be claimed or kept.
public enum LeaseRefusal: Error, Sendable, CustomStringConvertible {
    case heldBySomebodyElse(until: Date)
    case notListed(UUID)
    case lostWhileWeWereNotLooking(held: Int64, current: Int64)

    public var description: String {
        switch self {
        case let .heldBySomebodyElse(until):
            "another part of the app is already doing this job, until \(until)"
        case let .notListed(job):
            "no transfer is listed under \(job), so it cannot be claimed"
        case let .lostWhileWeWereNotLooking(held, current):
            "this job was taken over while we were busy — we hold claim \(held) but the "
            + "current one is \(current). Carrying on would mean two parts of the app "
            + "sending the same file (§65)."
        }
    }
}

/// Hands out and checks claims on jobs.
public actor JobLeases {

    private let store: SQLiteStore
    /// This run's identity. A fresh value each time the process starts, so a
    /// restarted service does not mistake its previous self for itself.
    public let owner: UUID
    public let ownerKind: ProcessIdentity
    private let clock: @Sendable () -> Date

    public init(
        store: SQLiteStore,
        ownerKind: ProcessIdentity,
        owner: UUID = UUID(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.ownerKind = ownerKind
        self.owner = owner
        self.clock = clock
    }

    /// Takes a job, if nobody else currently holds it.
    ///
    /// The taking is done in ONE database instruction with its conditions built
    /// in, rather than by looking first and then writing. Looking first leaves a
    /// gap in which somebody else can take it, and both would then believe they
    /// had it — which is precisely the situation this exists to prevent.
    public func claim(_ job: UUID, for duration: TimeInterval = 120) throws -> JobClaim {
        let now = clock()
        let expiry = now.addingTimeInterval(duration)

        return try store.inTransaction {
            try self.store.run("""
                UPDATE transfers
                SET owner = ?, owner_expires_at = ?, claim_number = claim_number + 1
                WHERE job = ?
                  AND (owner IS NULL OR owner = ? OR owner_expires_at IS NULL OR owner_expires_at <= ?);
                """, [
                    .text(self.owner.uuidString),
                    .integer(Int64(expiry.timeIntervalSince1970)),
                    .text(job.uuidString),
                    // Renewing our own claim is allowed and does not count as
                    // taking it from anybody.
                    .text(self.owner.uuidString),
                    .integer(Int64(now.timeIntervalSince1970)),
                ])

            guard self.store.lastChangeCount == 1 else {
                // Nothing changed. Either the job is not listed, or somebody
                // else holds it and their claim has not run out.
                guard let current = try self.current(job) else {
                    throw LeaseRefusal.notListed(job)
                }
                throw LeaseRefusal.heldBySomebodyElse(until: current.expiresAt)
            }
            guard let taken = try self.current(job) else {
                throw LeaseRefusal.notListed(job)
            }
            return taken
        }
    }

    /// Confirms a claim is still ours, and pushes its expiry back.
    ///
    /// Called before anything that touches the far end. It is the check that
    /// catches a process which has been stuck long enough to lose the job.
    @discardableResult
    public func confirmStillOurs(_ claim: JobClaim, extendingBy duration: TimeInterval = 120) throws -> JobClaim {
        let now = clock()
        let expiry = now.addingTimeInterval(duration)

        return try store.inTransaction {
            guard let current = try self.current(claim.job) else {
                throw LeaseRefusal.notListed(claim.job)
            }
            // The NUMBER is what is checked, not the holder. Checking only the
            // holder would let a restarted process with a freshly generated
            // identity be caught, but would miss the case that actually matters:
            // this same process, having lost the job and had it handed back
            // again, with work from the earlier period still in flight.
            guard current.number == claim.number, current.owner == self.owner else {
                throw LeaseRefusal.lostWhileWeWereNotLooking(
                    held: claim.number, current: current.number)
            }
            try self.store.run(
                "UPDATE transfers SET owner_expires_at = ? WHERE job = ? AND owner = ?;",
                [.integer(Int64(expiry.timeIntervalSince1970)),
                 .text(claim.job.uuidString), .text(self.owner.uuidString)])
            return JobClaim(job: claim.job, owner: claim.owner, ownerKind: claim.ownerKind,
                            number: claim.number, expiresAt: expiry)
        }
    }

    /// Gives a job up, so somebody else can pick it up at once instead of
    /// waiting for the claim to run out.
    ///
    /// Deliberately does NOT increase the number. Letting go is not taking over,
    /// and bumping the number here would invalidate our own in-flight work for
    /// no reason.
    public func release(_ claim: JobClaim) throws {
        try store.run("""
            UPDATE transfers SET owner = NULL, owner_expires_at = NULL
            WHERE job = ? AND owner = ? AND claim_number = ?;
            """, [.text(claim.job.uuidString), .text(self.owner.uuidString),
                  .integer(claim.number)])
    }

    /// Who holds a job at the moment, if anybody.
    public func holder(of job: UUID) throws -> JobClaim? { try current(job) }

    private func current(_ job: UUID) throws -> JobClaim? {
        try store.query("""
            SELECT owner, owner_expires_at, claim_number FROM transfers WHERE job = ?;
            """, [.text(job.uuidString)]) { row -> JobClaim? in
            guard let owner = row.text(0).flatMap(UUID.init(uuidString:)) else { return nil }
            return JobClaim(
                job: job, owner: owner, ownerKind: self.ownerKind,
                number: row.integer(2) ?? 0,
                expiresAt: Date(timeIntervalSince1970: TimeInterval(row.integer(1) ?? 0)))
        }.compactMap { $0 }.first
    }
}
