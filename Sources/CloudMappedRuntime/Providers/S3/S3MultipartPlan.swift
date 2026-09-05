// =============================================================================
// CloudMapped — S3MultipartPlan.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Decides whether an upload should be sent in one piece or in numbered parts,
//   and works out exactly where each part starts and ends.
//
// DETAILED:
//   §67's upload methods. §69 insists that MULTIPART, RESUME and true
//   changed-block DELTA are three different things and must not be conflated —
//   this file is only the first. Multipart splits ONE upload of ONE version of
//   a file; resume continues an interrupted transfer of the same bytes; delta
//   sends only what changed between two versions. Calling multipart "resumable"
//   is the confusion §69 exists to prevent.
//
//   S3's constraints are hard limits, not guidance: parts must be at least
//   5 MiB except the last, there may be at most 10,000, and a single PUT is
//   capped at 5 GiB. Violating any of them fails at the provider — often after
//   the bytes have been sent, which is the expensive way to discover it. §64's
//   preflight exists to catch these before a single byte moves.
// =============================================================================

import Foundation
import CloudMappedCore

/// One part of a multipart upload.
public struct S3Part: Sendable, Hashable {
    /// S3 part numbers are 1-based, and using a 0-based number is a silent
    /// off-by-one that presents as a corrupted assembled object.
    public let number: Int
    public let offset: Int64
    public let size: Int64

    public var range: ByteRange? { ByteRange(lowerBound: offset, upperBound: offset + size) }
}

/// How an upload should be performed.
public enum S3UploadMethod: Sendable, Hashable {
    /// A single `PUT`.
    case single(size: Int64)
    /// A multipart upload, with the parts already computed.
    case multipart(parts: [S3Part])
}

/// Why an upload cannot be planned.
public enum S3PlanFailure: Error, Sendable, Hashable, CustomStringConvertible {
    case negativeSize(Int64)
    case tooLargeForS3(size: Int64, limit: Int64)
    case wouldExceedPartLimit(parts: Int, limit: Int)
    case partSizeBelowMinimum(requested: Int64, minimum: Int64)

    public var description: String {
        switch self {
        case let .negativeSize(n): "a payload cannot be \(n) bytes"
        case let .tooLargeForS3(size, limit):
            "\(size) bytes exceeds S3's \(limit)-byte object limit"
        case let .wouldExceedPartLimit(parts, limit):
            "would need \(parts) parts but S3 permits at most \(limit); use a larger part size"
        case let .partSizeBelowMinimum(requested, minimum):
            "a part size of \(requested) is below S3's \(minimum)-byte minimum"
        }
    }
}

/// Plans S3 uploads.
public struct S3MultipartPlanner: Sendable {

    /// S3's minimum part size, for every part except the last.
    public static let minimumPartBytes: Int64 = 5 * 1024 * 1024
    /// S3's maximum number of parts.
    public static let maximumParts = 10_000
    /// S3's maximum object size.
    public static let maximumObjectBytes: Int64 = 5 * 1024 * 1024 * 1024 * 1024   // 5 TiB
    /// S3's maximum for a single PUT.
    public static let maximumSinglePutBytes: Int64 = 5 * 1024 * 1024 * 1024        // 5 GiB

    /// Above this, multipart is used. Matches MeedyaConverter's shipping
    /// threshold so §28's parity tests compare like with like.
    public let multipartThresholdBytes: Int64
    /// The preferred part size. 8 MiB, also matching the existing implementation.
    public let partSizeBytes: Int64

    public init(
        multipartThresholdBytes: Int64 = 100 * 1024 * 1024,
        partSizeBytes: Int64 = 8 * 1024 * 1024
    ) {
        self.multipartThresholdBytes = multipartThresholdBytes
        self.partSizeBytes = partSizeBytes
    }

    /// Plans an upload of `size` bytes.
    public func plan(size: Int64) -> Result<S3UploadMethod, S3PlanFailure> {
        guard size >= 0 else { return .failure(.negativeSize(size)) }
        guard size <= Self.maximumObjectBytes else {
            return .failure(.tooLargeForS3(size: size, limit: Self.maximumObjectBytes))
        }
        guard partSizeBytes >= Self.minimumPartBytes else {
            return .failure(.partSizeBelowMinimum(
                requested: partSizeBytes, minimum: Self.minimumPartBytes))
        }

        // Small enough for a single PUT, and under S3's own PUT ceiling.
        if size < multipartThresholdBytes && size <= Self.maximumSinglePutBytes {
            return .success(.single(size: size))
        }

        // Grow the part size if the fixed one would need too many parts. S3's
        // 10,000-part limit binds long before its object-size limit does, and a
        // planner that ignored it would fail at part 10,001 — after nearly the
        // whole object had been uploaded.
        var effectivePartSize = partSizeBytes
        while (size + effectivePartSize - 1) / effectivePartSize > Int64(Self.maximumParts) {
            effectivePartSize *= 2
            if effectivePartSize > Self.maximumObjectBytes {
                let needed = Int((size + partSizeBytes - 1) / partSizeBytes)
                return .failure(.wouldExceedPartLimit(parts: needed, limit: Self.maximumParts))
            }
        }

        var parts: [S3Part] = []
        var offset: Int64 = 0
        var number = 1
        while offset < size {
            let thisSize = Swift.min(effectivePartSize, size - offset)
            parts.append(S3Part(number: number, offset: offset, size: thisSize))
            offset += thisSize
            number += 1
        }
        // A zero-byte object still needs one empty part rather than none, or the
        // completion call has nothing to assemble.
        if parts.isEmpty {
            parts.append(S3Part(number: 1, offset: 0, size: 0))
        }
        return .success(.multipart(parts: parts))
    }
}

public extension S3UploadMethod {
    var parts: [S3Part] {
        switch self {
        case .single(let size): [S3Part(number: 1, offset: 0, size: size)]
        case .multipart(let parts): parts
        }
    }

    var isMultipart: Bool {
        if case .multipart = self { return true } else { return false }
    }

    /// The total bytes the plan covers, which must equal the source size — the
    /// cheapest possible check that no byte was dropped or double-counted.
    var totalBytes: Int64 { parts.reduce(0) { $0 + $1.size } }
}
