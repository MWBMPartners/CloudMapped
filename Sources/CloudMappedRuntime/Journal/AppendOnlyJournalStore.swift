// =============================================================================
// CloudMapped — AppendOnlyJournalStore.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Writes journal records to a file, one line each, so that a crash halfway
//   through a write can only ever damage the LAST line — and that line can be
//   thrown away without losing anything else.
//
// DETAILED:
//   §65 rule 3: crash-consistent writes. Records are appended atomically and
//   durably, and a torn trailing record must be discardable without
//   invalidating any earlier record. The journal is never left in a state where
//   reading it requires guessing.
//
//   Length-prefixed JSON lines are used rather than a binary format because the
//   recovery property depends on being able to tell a COMPLETE record from a
//   truncated one, and a self-describing line boundary makes that decidable
//   without a schema. §162's diagnostics benefit too: a support engineer can
//   read the file.
//
//   Where the file physically lives is NOT decided here. On macOS the agent,
//   the service and the sandboxed File Provider extension must all reach one
//   consistent view, which means an App Group container whose identifier is
//   **OG-6** and is not yet agreed. This type takes a URL and says nothing
//   about which.
// =============================================================================

import Foundation
import CloudMappedCore

/// Reads and writes a job's journal as append-only, length-prefixed JSON lines.
public struct AppendOnlyJournalStore: Sendable {

    public enum StoreError: Error, Sendable, Hashable, CustomStringConvertible {
        case notAFile(URL)
        case unreadable(String)
        case recordTooLarge(Int)

        public var description: String {
            switch self {
            case let .notAFile(url): "journal path is not a file: \(url.path)"
            case let .unreadable(why): "journal could not be read: \(why)"
            case let .recordTooLarge(n): "refusing to read a \(n)-byte record; the file is probably corrupt"
            }
        }
    }

    /// A ceiling on any single record, so a corrupt length prefix cannot make
    /// recovery try to allocate an absurd buffer. §156: corruption must not
    /// produce a destructive — or in this case a fatal — outcome.
    public static let maximumRecordBytes = 1 << 20

    public let url: URL
    public init(url: URL) { self.url = url }

    // MARK: - Writing

    /// Appends one record, flushing to disk before returning.
    ///
    /// The `fsync` is the point. §65's write-ahead discipline is worthless if
    /// the intent record is still sitting in a buffer when the power fails —
    /// recovery would then find a job that had touched the provider with no
    /// record saying so, which is the one state the design must never produce.
    /// Serialises appends within this process.
    ///
    /// Two writers could otherwise seek to the same offset and overwrite each
    /// other's records, and the exists-then-create sequence raced (R-005).
    /// §65 rule 4's lease is what prevents two PROCESSES executing one job;
    /// this covers concurrency inside one.
    private static let appendLock = NSLock()

    public func append(_ entry: JournalEntry) throws {
        let payload = try JSONEncoder().encode(CodableEntry(entry))
        guard payload.count <= Self.maximumRecordBytes else {
            throw StoreError.recordTooLarge(payload.count)
        }

        var line = Data("\(payload.count) ".utf8)
        line.append(payload)
        line.append(0x0A)   // newline

        Self.appendLock.lock()
        defer { Self.appendLock.unlock() }

        // A damaged suffix is discarded LOGICALLY by `read()` but remains on
        // disk. Appending after it would place the new record beyond damage
        // that stops every future read — so the new record would be written,
        // fsynced, and never seen again. Truncate to the last validated
        // boundary first. Cross-review R-005.
        let validBytes = try validPrefixLength()
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(validBytes))
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        // Durability, not merely ordering.
        try handle.synchronize()
    }

    /// The byte length of the longest prefix consisting only of complete,
    /// well-formed records.
    public func validPrefixLength() throws -> Int {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        let data = try Data(contentsOf: url)
        var offset = data.startIndex
        var lastGood = 0
        while offset < data.endIndex {
            guard let space = data[offset...].firstIndex(of: 0x20),
                  let length = Int(String(decoding: data[offset..<space], as: UTF8.self)),
                  length >= 0, length <= Self.maximumRecordBytes else { break }
            let start = data.index(after: space)
            guard let end = data.index(start, offsetBy: length, limitedBy: data.endIndex),
                  end < data.endIndex, data[end] == 0x0A,
                  let decoded = try? JSONDecoder().decode(CodableEntry.self, from: data[start..<end]),
                  (try? decoded.makeEntry()) != nil else { break }
            offset = data.index(after: end)
            lastGood = offset - data.startIndex
        }
        return lastGood
    }

    // MARK: - Reading

    /// Reads every COMPLETE record, discarding a torn trailing one.
    ///
    /// Returns the entries and whether a partial record was dropped. The caller
    /// is told rather than left to infer it, because a dropped record is
    /// precisely the one that would have resolved an outstanding intent — so
    /// recovery must expect an ambiguity rather than treat the journal as tidy.
    public func read() throws -> (entries: [JournalEntry], discardedTornRecord: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], false) }
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw StoreError.unreadable("\(error)") }

        var entries: [JournalEntry] = []
        var offset = data.startIndex
        var torn = false

        while offset < data.endIndex {
            // Parse "<length> " then exactly that many bytes then a newline.
            guard let space = data[offset...].firstIndex(of: 0x20) else { torn = true; break }
            guard let length = Int(String(decoding: data[offset..<space], as: UTF8.self)),
                  length >= 0, length <= Self.maximumRecordBytes else {
                // A corrupt prefix is indistinguishable from a torn write here,
                // and both mean the same thing: everything from this point on is
                // untrustworthy. Stop rather than skip — skipping would silently
                // drop records that ARE intact and change the recovered state.
                torn = true
                break
            }
            let start = data.index(after: space)
            guard let end = data.index(start, offsetBy: length, limitedBy: data.endIndex),
                  end < data.endIndex, data[end] == 0x0A else {
                torn = true
                break
            }
            do {
                let decoded = try JSONDecoder().decode(CodableEntry.self, from: data[start..<end])
                entries.append(try decoded.makeEntry())
            } catch {
                // A record that decodes as JSON but is not a valid event is
                // corruption, not a torn write — but both mean the same thing
                // to a caller: stop here and treat the rest as untrustworthy.
                torn = true
                break
            }
            offset = data.index(after: end)
        }
        return (entries, torn)
    }

    /// Reads, validates and replays in one step.
    ///
    /// Returns `nil` for the recovered job when the journal is unusable, along
    /// with the problems found. §156: a journal that fails validation is
    /// quarantined and reconciled against the provider, never replayed into a
    /// destructive guess.
    public func recover() throws -> (job: RecoveredJob?, problems: [String], discardedTornRecord: Bool) {
        let (entries, torn) = try read()
        guard !entries.isEmpty else { return (nil, ["empty journal"], torn) }
        let problems = JournalReplay.validate(entries)
        guard problems.isEmpty else { return (nil, problems, torn) }
        return (JournalReplay.replay(entries), [], torn)
    }
}

// MARK: - Wire format

/// The on-disk shape. Kept separate from `JournalEntry` so the domain type is
/// not constrained by serialisation, and so a format change is visible here
/// rather than diffused through Core.
private struct CodableEntry: Codable {
    let sequence: Int
    let job: UUID
    let recordedAt: Date
    let process: String
    let executor: String?
    let attempt: Int
    let kind: String
    let operationID: String?
    let operation: String?
    let result: String?
    let detail: String?
    let from: String?
    let to: String?
    let reason: String?

    init(_ e: JournalEntry) {
        sequence = e.sequence
        job = e.job
        recordedAt = e.recordedAt
        process = e.process.rawValue
        executor = e.executor?.rawValue
        attempt = e.attempt
        switch e.event {
        case let .intent(id, operation):
            kind = "intent"; operationID = id; self.operation = operation
            result = nil; detail = nil; from = nil; to = nil; reason = nil
        case let .outcome(id, result, detail):
            kind = "outcome"; operationID = id; operation = nil
            self.result = result.rawValue; self.detail = detail
            from = nil; to = nil; reason = nil
        case let .transition(from, to, reason):
            kind = "transition"; operationID = nil; operation = nil
            result = nil; detail = nil
            self.from = from.rawValue; self.to = to.rawValue; self.reason = reason
        case let .recovery(from, to, reason):
            // A distinct word on the line, so somebody reading the file after an
            // incident can see at a glance where recovery stepped in.
            kind = "recovery"; operationID = nil; operation = nil
            result = nil; detail = nil
            self.from = from.rawValue; self.to = to.rawValue; self.reason = reason
        }
    }

    struct Malformed: Error, CustomStringConvertible {
        let description: String
    }

    /// Converts to the domain type, THROWING on anything unrecognised.
    ///
    /// An earlier version coerced instead: an unknown `kind` became a
    /// transition, an unrecognised state became `.queued`, and an unknown
    /// process became `.backgroundService`. A corrupt record could therefore
    /// pass replay validation as a perfectly legitimate transition — corruption
    /// turned into invented history, which is precisely the destructive guess
    /// §156 forbids. Cross-review R-005.
    func makeEntry() throws -> JournalEntry {
        guard let identity = ProcessIdentity(rawValue: process) else {
            throw Malformed(description: "unknown process identity '\(process)'")
        }
        if let executor, TransferExecutorKind(rawValue: executor) == nil {
            throw Malformed(description: "unknown executor '\(executor)'")
        }

        let event: JournalEvent
        switch kind {
        case "intent":
            guard let operationID, !operationID.isEmpty, let operation, !operation.isEmpty else {
                throw Malformed(description: "an intent record is missing its id or operation")
            }
            event = .intent(id: operationID, operation: operation)
        case "outcome":
            guard let operationID, !operationID.isEmpty else {
                throw Malformed(description: "an outcome record is missing its id")
            }
            guard let raw = result, let parsed = OperationResult(rawValue: raw) else {
                throw Malformed(description: "unknown outcome result '\(result ?? "nil")'")
            }
            event = .outcome(id: operationID, result: parsed, detail: detail)
        case "transition":
            guard let rawFrom = from, let parsedFrom = TransferState(rawValue: rawFrom),
                  let rawTo = to, let parsedTo = TransferState(rawValue: rawTo) else {
                throw Malformed(description: "unknown transition states '\(from ?? "nil")' -> '\(to ?? "nil")'")
            }
            event = .transition(from: parsedFrom, to: parsedTo, reason: reason ?? "")
        case "recovery":
            guard let rawFrom = from, let parsedFrom = TransferState(rawValue: rawFrom),
                  let rawTo = to, let parsedTo = TransferState(rawValue: rawTo) else {
                throw Malformed(description: "unknown recovery states '\(from ?? "nil")' -> '\(to ?? "nil")'")
            }
            event = .recovery(from: parsedFrom, to: parsedTo, reason: reason ?? "")
        default:
            throw Malformed(description: "unknown record kind '\(kind)'")
        }

        return JournalEntry(
            sequence: sequence, job: job, recordedAt: recordedAt,
            process: identity,
            executor: executor.flatMap(TransferExecutorKind.init(rawValue:)),
            attempt: attempt, event: event)
    }
}
