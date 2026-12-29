// =============================================================================
// CloudMapped — ByteChunksTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// `ByteChunks` is how every byte moves in and out of a provider, so the ways it
// can go wrong are the ways a file can go wrong.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedCore

final class ByteChunksTests: XCTestCase {

    private func collect(_ chunks: ByteChunks) async throws -> [Data] {
        var pieces: [Data] = []
        for try await piece in chunks { pieces.append(piece) }
        return pieces
    }

    func testABlockOfMemoryComesBackInThePiecesAskedFor() async throws {
        let data = Data([1, 2, 3, 4, 5])
        let pieces = try await collect(ByteChunks.of(data, inPiecesOfAtMost: 2))
        XCTAssertEqual(pieces, [Data([1, 2]), Data([3, 4]), Data([5])])
        XCTAssertEqual(pieces.reduce(Data(), +), data)
    }

    /// A `Data` can be a window onto a larger block — what you get from dropping
    /// the first few bytes of something else — and such a window keeps the
    /// original numbering. Counting from zero then asks for bytes that are not
    /// part of the window, and that does not return an error: it stops the whole
    /// application. Cross-review R-007 (finding 6).
    func testAWindowOntoALargerBlockIsReadCorrectlyRatherThanCrashing() async throws {
        let whole = Data([10, 20, 30, 40, 50])
        let window = whole.dropFirst(2)             // 30, 40, 50 — but numbered 2, 3, 4
        XCTAssertEqual(window.startIndex, 2, "this test is pointless if the window starts at zero")

        let pieces = try await collect(ByteChunks.of(window, inPiecesOfAtMost: 2))
        XCTAssertEqual(pieces.reduce(Data(), +), Data([30, 40, 50]))
    }

    func testAnEmptyBlockProducesNothing() async throws {
        let fromEmptyData = try await collect(ByteChunks.of(Data(), inPiecesOfAtMost: 4))
        let fromNothing = try await collect(.empty)
        XCTAssertEqual(fromEmptyData, [])
        XCTAssertEqual(fromNothing, [])
    }

    /// A piece size of zero is a caller's mistake, not something to quietly
    /// reinterpret as one byte.
    func testANonPositivePieceSizeIsRefused() async {
        do {
            _ = try await collect(ByteChunks.of(Data([1, 2, 3]), inPiecesOfAtMost: 0))
            XCTFail("a zero piece size should be refused")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .itemTooLarge(limitInBytes: 0))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    /// Each reading starts from the beginning and has its own position, so two
    /// readings of a block of memory do not interfere.
    func testTwoReadingsOfMemoryEachSeeTheWholeThing() async throws {
        let chunks = ByteChunks.of(Data([1, 2, 3, 4]), inPiecesOfAtMost: 3)
        let first = try await collect(chunks)
        let second = try await collect(chunks)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.reduce(Data(), +), Data([1, 2, 3, 4]))
    }

    /// Cancelling a transfer has to actually stop it. Without this, a cancelled
    /// task would read the whole payload and report success — the transfer would
    /// be recorded as finished after being told to stop. R-007 (finding 7).
    func testACancelledReadStopsRatherThanFinishing() async throws {
        let big = Data(repeating: 7, count: 1_000_000)
        let chunks = ByteChunks.of(big, inPiecesOfAtMost: 1024)

        let task = Task<Int, Error> {
            var total = 0
            for try await piece in chunks {
                total += piece.count
                if total >= 4096 { await Task.yield() }
            }
            return total
        }
        task.cancel()

        do {
            let read = try await task.value
            XCTAssertLessThan(read, big.count, "a cancelled read consumed the whole payload")
        } catch is CancellationError {
            // The expected outcome: it stopped and said so.
        }
    }

    /// Bounded memory is the promise. Reading a large payload in small pieces
    /// must never hold more than one piece at a time, which is only true if
    /// nothing is produced before it is asked for.
    func testNothingIsProducedBeforeItIsAskedFor() async throws {
        let produced = Counter()
        let chunks = ByteChunks {
            {
                let index = await produced.next()
                return index < 100 ? Data(repeating: UInt8(index % 251), count: 8) : nil
            }
        }

        var iterator = chunks.makeAsyncIterator()
        _ = try await iterator.next()
        let afterOne = await produced.count
        XCTAssertEqual(afterOne, 1, "reading one piece produced \(afterOne)")

        _ = try await iterator.next()
        let afterTwo = await produced.count
        XCTAssertEqual(afterTwo, 2)
    }

    private actor Counter {
        private(set) var count = 0
        func next() -> Int { defer { count += 1 }; return count }
    }
}
