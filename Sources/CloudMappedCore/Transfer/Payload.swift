// =============================================================================
// CloudMapped — Payload.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   How bytes move in and out of a provider, in pieces, so a large file never
//   has to fit in memory all at once.
//
// DETAILED:
//   §67 requires bounded memory, and names MULTIPART, RESUMABLE_FULL, DELTA and
//   BLOCK_DELTA as distinct upload methods. §68 requires downloads to stream and
//   to support ranges, resume and cancellation. A whole-buffer `Data` API can
//   express none of that: it forces the entire object into memory and gives a
//   provider nowhere to report progress or resume from.
//
//   Cross-review R-003 (finding 14) caught this while the API had no consumers.
//   Fixing it now costs one afternoon; fixing it after S3, SFTP and the File
//   Provider extension are written against it costs a migration — and multipart
//   is precisely where S3's assumptions live, so the wrong shape here would be
//   inherited by every provider that follows.
// =============================================================================

import Foundation

/// A half-open byte range, `lowerBound..<upperBound` (§68).
public struct ByteRange: Sendable, Hashable, CustomStringConvertible {
    public let lowerBound: Int64
    public let upperBound: Int64

    /// Returns `nil` for a negative or inverted range rather than trapping.
    /// Ranges can originate from a provider response or a resumed job, which
    /// makes them untrusted input (§160).
    public init?(lowerBound: Int64, upperBound: Int64) {
        guard lowerBound >= 0, upperBound >= lowerBound else { return nil }
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }

    public var count: Int64 { upperBound - lowerBound }
    public var isEmpty: Bool { count == 0 }
    public var description: String { "\(lowerBound)..<\(upperBound)" }
}

/// A sequence of byte pieces that produces each one only when asked.
///
/// WHY THIS EXISTS RATHER THAN THE OBVIOUS ALTERNATIVE
///   Swift's `AsyncThrowingStream` is the usual way to hand bytes over, and it
///   was used here first. It has a trap. The side producing the bytes runs on
///   its own and keeps going whether or not anybody is reading; anything not yet
///   collected piles up in an unlimited queue. For a download that is read more
///   slowly than it arrives — because it is being written to disk, or hashed, or
///   the consumer is paused — the queue grows to the size of the whole file.
///
///   That defeats §67 exactly. The promise is that a large file never has to fit
///   in memory, and a hidden unlimited queue quietly breaks it. Cross-review
///   R-006 (finding 8) caught it.
///
///   This type has no queue at all. Nothing is produced until the reader asks
///   for the next piece, so the memory in use is one piece, and the reader
///   chooses how big a piece is.
///
/// ITERATING TWICE
///   Whether that works depends on where the bytes come from. A block of memory
///   can be read again; a live network connection cannot, and a second reading
///   of one will find nothing left. Anything relying on re-reading must say so
///   about its own source.
public struct ByteChunks: AsyncSequence, Sendable {
    public typealias Element = Data

    /// Makes a fresh reader. Called once per iteration, so each reader has its
    /// own position rather than sharing one.
    private let makeReader: @Sendable () -> @Sendable () async throws -> Data?

    public init(_ makeReader: @escaping @Sendable () -> @Sendable () async throws -> Data?) {
        self.makeReader = makeReader
    }

    /// A sequence that produces nothing.
    public static let empty = ByteChunks { { nil } }

    /// Reads a block of memory in pieces of at most `maxBytes`.
    public static func of(_ data: Data, inPiecesOfAtMost maxBytes: Int) -> ByteChunks {
        ByteChunks {
            let position = Position()
            return {
                // A non-positive bound is a caller error, not something to
                // silently reinterpret as 1 — quietly changing it violates the
                // contract the parameter states (R-004 finding 15).
                guard maxBytes > 0 else {
                    throw ProviderError.itemTooLarge(limitInBytes: Int64(maxBytes))
                }
                return position.take(upTo: maxBytes, from: data)
            }
        }
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        let read: @Sendable () async throws -> Data?

        public mutating func next() async throws -> Data? {
            // Checked here rather than left to each source, so cancelling a
            // transfer actually stops it. Without this, a cancelled task reading
            // from memory would happily consume the whole payload and report
            // success — the transfer would be recorded as finished after being
            // told to stop. Cross-review R-007 (finding 7).
            try Task.checkCancellation()
            return try await read()
        }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(read: reader()) }

    /// A fresh reader, as a plain function that hands over the next piece.
    ///
    /// The same thing `makeAsyncIterator` uses. Exposed because something that
    /// wraps a sequence — to count the bytes going past, say, or work out their
    /// fingerprint — needs to hold the reader itself, and an iterator is a value
    /// that has to be mutated, which cannot be shared between tasks.
    public func reader() -> @Sendable () async throws -> Data? { makeReader() }

    /// Where one reader has got to. A small locked box rather than an actor,
    /// because taking the next slice of a block of memory is not worth an
    /// asynchronous hop.
    private final class Position: @unchecked Sendable {
        private let lock = NSLock()
        private var offset = 0

        func take(upTo maxBytes: Int, from data: Data) -> Data? {
            lock.lock(); defer { lock.unlock() }
            guard offset < data.count else { return nil }
            let end = Swift.min(offset + maxBytes, data.count)
            // Counted from where the data actually starts, not from zero.
            //
            // A `Data` can be a window onto a larger block — the result of
            // dropping the first few bytes of something else — and such a window
            // keeps the original numbering. Asking for bytes 0 to 2 of a window
            // that begins at byte 2 is out of bounds, and out of bounds here
            // does not return an error: it stops the whole application.
            // Cross-review R-007 (finding 6).
            let base = data.startIndex
            let piece = data.subdata(in: (base + offset)..<(base + end))
            offset = end
            return piece
        }
    }
}

/// A source of bytes that can be read in bounded pieces.
///
/// Deliberately a protocol rather than a buffer: a source may be a file on
/// disk, an encryption transform's output (§93), or a delta reconstruction —
/// none of which should be materialised whole.
public protocol PayloadSource: Sendable {
    /// Total size when known. `nil` is legitimate for a genuinely streaming
    /// source, and callers must cope — §64's preflight cannot check a size it
    /// does not have, and must say so rather than assume zero.
    var totalBytes: Int64? { get }

    /// Yields the payload in chunks no larger than `maxBytes`.
    ///
    /// The bound is the caller's, not the source's: the transfer engine decides
    /// how much memory it is prepared to hold, which is what makes §67's
    /// guarantee a property of the system rather than a hope about each provider.
    func chunks(ofAtMost maxBytes: Int) -> ByteChunks
}

/// Bytes arriving from a provider (§68).
public struct PayloadStream: Sendable {
    /// Total size when the provider reported one.
    public let totalBytes: Int64?
    /// The range actually served, when the request was a ranged one. A provider
    /// may legitimately return a different range from the one asked for, and
    /// silently assuming otherwise corrupts a resumed transfer.
    public let servedRange: ByteRange?
    public let bytes: ByteChunks

    public init(totalBytes: Int64?, servedRange: ByteRange? = nil, bytes: ByteChunks) {
        self.totalBytes = totalBytes
        self.servedRange = servedRange
        self.bytes = bytes
    }
}

public extension PayloadStream {
    /// Collects the whole stream into memory.
    ///
    /// **For tests and genuinely small payloads only.** `limit` is required, not
    /// optional, so that using this in production is a visible decision about
    /// how much memory is acceptable rather than an accident. Exceeding it
    /// throws instead of growing without bound.
    func collect(limit: Int) async throws -> Data {
        guard limit >= 0 else { throw ProviderError.itemTooLarge(limitInBytes: Int64(limit)) }
        var out = Data()
        for try await chunk in bytes {
            // Checked BEFORE appending. Appending first and checking after
            // means the limit is exceeded in memory before it is enforced —
            // which defeats the point of having one (R-004 finding 15).
            guard out.count + chunk.count <= limit else {
                throw ProviderError.itemTooLarge(limitInBytes: Int64(limit))
            }
            out.append(chunk)
        }
        return out
    }
}

/// A payload already held in memory. Test and small-object convenience.
public struct InMemoryPayload: PayloadSource {
    public let data: Data
    public var totalBytes: Int64? { Int64(data.count) }

    public init(_ data: Data) { self.data = data }
    public init(_ string: String) { self.data = Data(string.utf8) }

    public func chunks(ofAtMost maxBytes: Int) -> ByteChunks {
        ByteChunks.of(data, inPiecesOfAtMost: maxBytes)
    }
}
