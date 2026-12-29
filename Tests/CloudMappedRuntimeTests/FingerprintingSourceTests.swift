// =============================================================================
// CloudMapped — FingerprintingSourceTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
import Foundation
import CryptoKit
@testable import CloudMappedRuntime
import CloudMappedCore
import CloudMappedTestSupport

final class FingerprintingSourceTests: XCTestCase {

    private func expected(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func drain(_ source: any PayloadSource, pieces: Int = 64) async throws -> Data {
        var out = Data()
        for try await piece in source.chunks(ofAtMost: pieces) { out.append(piece) }
        return out
    }

    func testTheBytesArriveUnchangedAndTheFingerprintIsRight() async throws {
        let payload = Data((0..<5000).map { UInt8($0 % 251) })
        let source = FingerprintingSource(InMemoryPayload(payload))

        let seen = try await drain(source, pieces: 512)
        XCTAssertEqual(seen, payload, "the wrapper changed the bytes going past")
        XCTAssertEqual(source.fingerprint, expected(payload))
        XCTAssertEqual(source.bytesSeen, 5000)
    }

    /// You cannot know a file's fingerprint until you have seen all of it.
    /// Offering one earlier would be a fingerprint of PART of a file presented
    /// as one of the whole — and something would compare it, and it would match
    /// nothing.
    func testThereIsNoFingerprintUntilEverythingHasBeenRead() async throws {
        let source = FingerprintingSource(InMemoryPayload(Data(repeating: 7, count: 1000)))
        XCTAssertNil(source.fingerprint, "a fingerprint was offered before anything was read")

        var iterator = source.chunks(ofAtMost: 100).makeAsyncIterator()
        _ = try await iterator.next()
        XCTAssertNil(source.fingerprint, "a fingerprint of part of a file was offered")

        while try await iterator.next() != nil {}
        XCTAssertNotNil(source.fingerprint)
    }

    /// A source that lies about its own size is caught, because what actually
    /// went past is counted separately from what was promised.
    func testWhatActuallyWentPastIsCountedSeparatelyFromWhatWasPromised() async throws {
        let source = FingerprintingSource(ShortSource(claimed: 1000, actual: 40))
        _ = try await drain(source)
        XCTAssertEqual(source.totalBytes, 1000, "the promise is passed through unchanged")
        XCTAssertEqual(source.bytesSeen, 40, "and what actually happened is recorded separately")
    }

    /// Reading it a second time must produce the second reading's fingerprint,
    /// not the first's.
    func testASecondReadingStartsAgainRatherThanCarryingOn() async throws {
        let payload = Data(repeating: 3, count: 500)
        let source = FingerprintingSource(InMemoryPayload(payload))
        _ = try await drain(source)
        let first = source.fingerprint
        _ = try await drain(source)
        XCTAssertEqual(source.fingerprint, first)
        XCTAssertEqual(source.fingerprint, expected(payload))
        XCTAssertEqual(source.bytesSeen, 500, "the second reading counted the first one's bytes too")
    }

    func testAnEmptySourceStillGetsAFingerprint() async throws {
        let source = FingerprintingSource(InMemoryPayload(Data()))
        _ = try await drain(source)
        XCTAssertEqual(source.fingerprint, expected(Data()))
        XCTAssertEqual(source.bytesSeen, 0)
    }

    /// Nothing extra is held. The pieces go past in whatever size the caller
    /// asked for, and the fingerprint is built up as they do.
    func testNothingIsHeldBeyondOnePiece() async throws {
        let big = Data((0..<200_000).map { UInt8($0 % 251) })
        let source = FingerprintingSource(InMemoryPayload(big))
        var largestPiece = 0
        for try await piece in source.chunks(ofAtMost: 4096) {
            largestPiece = max(largestPiece, piece.count)
        }
        XCTAssertLessThanOrEqual(largestPiece, 4096,
                                 "the wrapper gathered more than the caller asked for")
        XCTAssertEqual(source.fingerprint, expected(big))
    }

    /// The whole point: a file sent in several pieces gets a fingerprint of its
    /// CONTENT, which is exactly what object storage will not give you for one.
    func testAFileSentInPiecesStillGetsAFingerprintOfItsContent() async throws {
        let service = InMemoryS3(bucket: "examplebucket")
        let connection = S3Connection(
            id: UUID(), endpoint: .aws(region: "us-east-1", bucket: "examplebucket"),
            credentials: {
                AWSSignatureV4.Credentials(
                    accessKeyID: "AKIAIOSFODNN7EXAMPLE",
                    secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
            })
        let when = Date(timeIntervalSince1970: 1_369_353_600)
        let provider = S3Provider(
            connection: connection, sender: service,
            planner: S3MultipartPlanner(multipartThresholdBytes: 1024,
                                        partSizeBytes: 5 * 1024 * 1024),
            clock: { when })

        let payload = Data((0..<(12 * 1024 * 1024)).map { UInt8($0 % 253) })
        let source = FingerprintingSource(InMemoryPayload(payload))
        let item = try await provider.upload(source, name: "big.bin", to: nil,
                                             maximumChunkBytes: 64 * 1024)

        // The service reports nothing usable for a file sent in pieces...
        XCTAssertNil(item.remoteChecksum,
                     "object storage does not give a content fingerprint for a multi-piece file")
        // ...but we have one anyway, and it is a fingerprint of the content.
        XCTAssertEqual(source.fingerprint, expected(payload))
        XCTAssertEqual(source.bytesSeen, Int64(payload.count))
    }
}

/// Claims one length and delivers another.
private struct ShortSource: PayloadSource {
    let claimed: Int
    let actual: Int
    var totalBytes: Int64? { Int64(claimed) }
    func chunks(ofAtMost maxBytes: Int) -> ByteChunks {
        ByteChunks.of(Data(repeating: 1, count: actual), inPiecesOfAtMost: Swift.max(1, maxBytes))
    }
}
