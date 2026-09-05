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
    public func append(_ entry: JournalEntry) throws {
        let payload = try JSONEncoder().encode(CodableEntry(entry))
        guard payload.count <= Self.maximumRecordBytes else {
            throw StoreError.recordTooLarge(payload.count)
        }

        var line = Data("\(payload.count) ".utf8)
        line.append(payload)
        line.append(0x0A)   // newline

        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        // Durability, not merely ordering.
        try handle.synchronize()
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
                entries.append(decoded.entry)
            } catch {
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
        }
    }

    var entry: JournalEntry {
        let event: JournalEvent
        switch kind {
        case "intent":
            event = .intent(id: operationID ?? "", operation: operation ?? "")
        case "outcome":
            event = .outcome(id: operationID ?? "",
                             result: OperationResult(rawValue: result ?? "") ?? .indeterminate,
                             detail: detail)
        default:
            event = .transition(from: TransferState(rawValue: from ?? "") ?? .queued,
                                to: TransferState(rawValue: to ?? "") ?? .queued,
                                reason: reason ?? "")
        }
        return JournalEntry(
            sequence: sequence, job: job, recordedAt: recordedAt,
            process: ProcessIdentity(rawValue: process) ?? .backgroundService,
            executor: executor.flatMap(TransferExecutorKind.init(rawValue:)),
            attempt: attempt, event: event)
    }
}
