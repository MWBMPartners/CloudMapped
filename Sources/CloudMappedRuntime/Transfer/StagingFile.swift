// =============================================================================
// CloudMapped — StagingFile.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The part-finished local copy of a file being downloaded.
//
// WHY DOWNLOADS NEED A HOLDING PLACE AT ALL
//   Because the user's existing copy must not be touched until the new one is
//   known to be complete and correct. Writing straight over it means a download
//   interrupted at 90% has destroyed a good file and replaced it with an
//   unusable one — and the user asked for a copy, not for their file to be
//   damaged.
//
//   So bytes go somewhere else first. Only when the whole thing is there and
//   checks out does anything replace the original.
//
// WHY THE LENGTH IS ENOUGH TO RESUME FROM
//   Bytes are only ever added to the end, never written into the middle. So the
//   number of bytes already in the file is the number already fetched, and the
//   next request simply asks for everything after that.
//
//   There is a gap in that reasoning and it is worth being clear about it. An
//   operating system can record a file as longer before the bytes themselves
//   have reached the disk. A crash in that gap leaves a file that claims a
//   length it cannot honour, and resuming from that length would splice a hole
//   into the middle of the result.
//
//   That is not solved by being careful with the length. It is solved by
//   checking the finished file against a fingerprint of what it should be.
//   Resuming is an OPTIMISATION; the check at the end is the guarantee. If they
//   disagree, the download starts again — slow, and correct.
// =============================================================================

import Foundation
import CryptoKit
import CloudMappedCore

/// A part-finished download, on disk.
public struct StagingFile: Sendable {

    public enum StagingError: Error, Sendable, CustomStringConvertible {
        case cannotCreate(String)
        case cannotWrite(String)
        case cannotRead(String)

        public var description: String {
            switch self {
            case let .cannotCreate(m): "could not make a place to put the download: \(m)"
            case let .cannotWrite(m): "could not write to the part-finished download: \(m)"
            case let .cannotRead(m): "could not read the part-finished download: \(m)"
            }
        }
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    /// How many bytes are already here. Zero if nothing has been fetched yet.
    public func bytesAlreadyHere() throws -> Int64 {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return 0 }
        do {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            return (attributes[.size] as? NSNumber)?.int64Value ?? 0
        } catch {
            throw StagingError.cannotRead("\(error)")
        }
    }

    /// Adds bytes to the end.
    ///
    /// Only ever to the end. Writing into the middle would break the one thing
    /// that makes resuming possible: that the length is the amount fetched.
    public func append(_ chunks: ByteChunks, flushEvery bytes: Int64 = 8 * 1024 * 1024) async throws -> Int64 {
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            guard manager.createFile(atPath: url.path, contents: nil) else {
                throw StagingError.cannotCreate(url.path)
            }
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw StagingError.cannotWrite("\(error)")
        }
        defer { try? handle.close() }

        do {
            try handle.seekToEnd()
            var written: Int64 = 0
            var sinceFlush: Int64 = 0
            for try await chunk in chunks {
                try Task.checkCancellation()
                try handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
                sinceFlush += Int64(chunk.count)
                // Pushed to the disk periodically rather than on every piece.
                // Every piece would be correct and painfully slow; never would
                // mean a crash loses far more than it needs to. The check at the
                // end is what makes either choice safe.
                if sinceFlush >= bytes {
                    try handle.synchronize()
                    sinceFlush = 0
                }
            }
            try handle.synchronize()
            return written
        } catch let error as StagingError {
            throw error
        } catch {
            throw StagingError.cannotWrite("\(error)")
        }
    }

    /// A fingerprint of everything here, computed a piece at a time so a large
    /// file never has to be held in memory.
    public func fingerprint() throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw StagingError.cannotRead("\(error)")
        }
        defer { try? handle.close() }

        var hasher = SHA256Streaming()
        while true {
            let piece: Data?
            do {
                piece = try handle.read(upToCount: 1 << 20)
            } catch {
                throw StagingError.cannotRead("\(error)")
            }
            guard let piece, !piece.isEmpty else { break }
            hasher.add(piece)
        }
        return hasher.finish()
    }

    /// Throws away a part-finished download that can never be completed.
    ///
    /// **Only ever called when the thing is PROVEN useless** — the file at the
    /// far end has changed, so these bytes belong to a version that no longer
    /// exists and can never be finished into anything. §168 permits removing
    /// what is proven obsolete and nothing else; "probably stale" is not proof
    /// and does not qualify.
    public func discardBecauseItIsProvenUseless() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw StagingError.cannotWrite("\(error)")
        }
    }
}

/// A fingerprint built up a piece at a time.
///
/// Wrapped rather than used directly so the choice of fingerprint lives in one
/// place, and so this file does not depend on which one it is.
struct SHA256Streaming {
    private var hasher = SHA256()
    mutating func add(_ data: Data) { hasher.update(data: data) }
    mutating func finish() -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
