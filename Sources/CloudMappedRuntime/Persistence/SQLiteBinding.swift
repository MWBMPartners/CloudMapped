// =============================================================================
// CloudMapped — SQLiteBinding.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A way to run a database statement with values in it, WITHOUT gluing those
//   values into the text of the statement.
//
// WHY IT MATTERS HERE MORE THAN USUAL
//   The values this database stores are filenames and object keys, and those
//   come from remote servers. §160 is explicit that a remote filename is
//   untrusted input. Building SQL by joining strings together means a file
//   called `'; DROP TABLE remote_items; --` is not a badly-named file, it is an
//   instruction — and CloudMapped would carry it out.
//
//   Placeholders remove the whole category. The database is told the shape of
//   the statement first and the values afterwards, so a value can never be read
//   as part of the statement no matter what is in it.
//
//   There is a second, quieter reason. Gluing values in also breaks on ordinary
//   names: an apostrophe in "Tom's holiday.jpg" produces invalid SQL. That
//   failure is at least loud. The first one is not.
// =============================================================================

import Foundation
import SQLite3
import CloudMappedCore

/// SQLite copies the value rather than borrowing our memory.
///
/// The alternative, `SQLITE_STATIC`, tells SQLite the bytes will still be there
/// later — which is not true for a Swift string that goes out of scope at the
/// end of the call. Getting this wrong stores whatever happens to be in that
/// memory afterwards, which is both a bug and a way to leak unrelated data.
let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A value going into, or coming out of, the database.
public enum SQLValue: Sendable, Hashable {
    case text(String)
    case integer(Int64)
    case blob(Data)
    case null

    /// Convenience for the very common "this might not be there" case.
    public static func text(_ value: String?) -> SQLValue { value.map { .text($0) } ?? .null }
    public static func integer(_ value: Int64?) -> SQLValue { value.map { .integer($0) } ?? .null }
}

/// One row of a result, read by column position.
public struct SQLRow: Sendable {
    private let values: [SQLValue]

    init(values: [SQLValue]) { self.values = values }

    public func text(_ index: Int) -> String? {
        guard index < values.count, case let .text(value) = values[index] else { return nil }
        return value
    }

    public func integer(_ index: Int) -> Int64? {
        guard index < values.count else { return nil }
        switch values[index] {
        case let .integer(value): return value
        // SQLite is relaxed about types, so a number written as text still
        // reads back as a number. Refusing it would turn a harmless storage
        // detail into a data-loss-shaped bug.
        case let .text(value): return Int64(value)
        default: return nil
        }
    }

    public func blob(_ index: Int) -> Data? {
        guard index < values.count, case let .blob(value) = values[index] else { return nil }
        return value
    }

    public func isNull(_ index: Int) -> Bool {
        guard index < values.count else { return true }
        if case .null = values[index] { return true }
        return false
    }
}

public extension SQLiteStore {

    /// Runs a statement that returns nothing.
    func run(_ sql: String, _ values: [SQLValue] = []) throws {
        _ = try query(sql, values) { _ in () }
    }

    /// Runs a statement and reads every row it returns.
    ///
    /// The whole result is gathered before returning, deliberately: holding a
    /// half-read statement open across a caller's own work is how a database
    /// ends up locked against itself for an unbounded time.
    func query<T>(_ sql: String, _ values: [SQLValue] = [], read: (SQLRow) throws -> T) throws -> [T] {
        try withStatement(sql, values) { statement, columnCount in
            var rows: [T] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_ROW {
                    var columns: [SQLValue] = []
                    columns.reserveCapacity(columnCount)
                    for column in 0..<Int32(columnCount) {
                        columns.append(Self.readValue(statement, column))
                    }
                    rows.append(try read(SQLRow(values: columns)))
                } else if step == SQLITE_DONE {
                    return rows
                } else {
                    // Anything else is a real error. Returning the rows gathered
                    // so far would hand back a partial answer that looks
                    // complete — the mistake that made a failed integrity check
                    // read as clean (R-005).
                    throw StoreError.sql("step returned \(step): \(self.lastErrorMessage())")
                }
            }
        }
    }

    /// How many rows the last statement changed.
    ///
    /// Needed because "delete this row" succeeding and "delete this row"
    /// actually deleting something are different facts, and code that confuses
    /// them reports work as done that never happened.
    var lastChangeCount: Int { Int(sqlite3_changes(rawHandle)) }

    private static func readValue(_ statement: OpaquePointer?, _ column: Int32) -> SQLValue {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, column))
        case SQLITE_TEXT:
            // Read by LENGTH, not up to the first zero byte.
            //
            // `String(cString:)` stops at a zero byte, so a stored name
            // containing one would come back shortened — a different name from
            // the one stored, silently. The writing side has the same care taken
            // over it. Cross-review R-007 (finding 2).
            let length = Int(sqlite3_column_bytes(statement, column))
            guard length > 0, let text = sqlite3_column_text(statement, column) else {
                return .text("")
            }
            let buffer = UnsafeBufferPointer(start: text, count: length)
            return .text(String(decoding: buffer, as: UTF8.self))
        case SQLITE_BLOB:
            let length = Int(sqlite3_column_bytes(statement, column))
            guard length > 0, let pointer = sqlite3_column_blob(statement, column) else {
                return .blob(Data())
            }
            return .blob(Data(bytes: pointer, count: length))
        default:
            return .null
        }
    }
}
