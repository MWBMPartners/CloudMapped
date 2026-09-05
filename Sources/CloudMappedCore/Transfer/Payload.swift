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
    func chunks(ofAtMost maxBytes: Int) -> AsyncThrowingStream<Data, Error>
}

/// Bytes arriving from a provider (§68).
public struct PayloadStream: Sendable {
    /// Total size when the provider reported one.
    public let totalBytes: Int64?
    /// The range actually served, when the request was a ranged one. A provider
    /// may legitimately return a different range from the one asked for, and
    /// silently assuming otherwise corrupts a resumed transfer.
    public let servedRange: ByteRange?
    public let bytes: AsyncThrowingStream<Data, Error>

    public init(totalBytes: Int64?, servedRange: ByteRange? = nil, bytes: AsyncThrowingStream<Data, Error>) {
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

    public func chunks(ofAtMost maxBytes: Int) -> AsyncThrowingStream<Data, Error> {
        let payload = data
        return AsyncThrowingStream { continuation in
            // A non-positive bound is a caller error, not something to silently
            // reinterpret as 1 — quietly changing it violates the contract the
            // parameter states (R-004 finding 15).
            guard maxBytes > 0 else {
                continuation.finish(throwing: ProviderError.itemTooLarge(limitInBytes: Int64(maxBytes)))
                return
            }
            var offset = 0
            while offset < payload.count {
                let end = Swift.min(offset + maxBytes, payload.count)
                continuation.yield(payload.subdata(in: offset..<end))
                offset = end
            }
            continuation.finish()
        }
    }
}
