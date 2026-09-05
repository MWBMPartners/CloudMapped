// =============================================================================
// CloudMapped — HostileProviderTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// Each test proves the hostile provider is actually hostile in the specific way
// it claims. A "corrupting" provider that does not corrupt would let the
// verification model pass without ever being exercised.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedTestSupport
import CloudMappedCore

final class HostileProviderTests: XCTestCase {

    private let limit = 1 << 20

    /// §70 exists for exactly this. MeedyaConverter's shipping uploader reports
    /// success with `verified: false` and has no checksum code — this is what
    /// that costs, made testable.
    func testCorruptingProviderReturnsBytesThatDoNotMatch() async throws {
        let p = CorruptingProvider()
        let original = "the quick brown fox"
        let item = try await p.upload(InMemoryPayload(original), name: "f.txt", to: nil, maximumChunkBytes: 4096)

        let back = try await p.download(item.remoteID, range: nil).collect(limit: limit)
        XCTAssertNotEqual(back, Data(original.utf8), "the corrupting provider did not corrupt")
        XCTAssertEqual(back.count, original.utf8.count, "corruption should be subtle, not truncation")

        // A stored checksum would catch it — which is the whole point.
        XCTAssertNotNil(item.remoteChecksum)
    }

    func testCorruptingProviderCanBeConfiguredToCorruptIntermittently() async throws {
        let p = CorruptingProvider(corruptEvery: 2)
        let item = try await p.upload(InMemoryPayload("abcdef"), name: "f", to: nil, maximumChunkBytes: 4096)
        let first = try await p.download(item.remoteID, range: nil).collect(limit: limit)   // corrupted
        let second = try await p.download(item.remoteID, range: nil).collect(limit: limit)  // clean
        XCTAssertNotEqual(first, Data("abcdef".utf8))
        XCTAssertEqual(second, Data("abcdef".utf8), "every other read should be clean")
    }

    /// The assumption an S3-first design makes silently: that a just-written
    /// object can immediately be read. D-009 makes this worth testing now.
    func testEventuallyConsistentProviderHidesAFreshWrite() async throws {
        let p = EventuallyConsistentProvider(settleAfterReads: 1)
        let item = try await p.upload(InMemoryPayload("x"), name: "x", to: nil, maximumChunkBytes: 4096)

        do {
            _ = try await p.download(item.remoteID, range: nil)
            XCTFail("a fresh write should not be immediately readable on this provider")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .notFound(item.remoteID))
        }

        // It settles, and read-after-write then holds.
        let back = try await p.download(item.remoteID, range: nil).collect(limit: limit)
        XCTAssertEqual(back, Data("x".utf8))
    }

    func testEventuallyConsistentListingAlsoLagsBehind() async throws {
        let p = EventuallyConsistentProvider(settleAfterReads: 1)
        _ = try await p.upload(InMemoryPayload("a"), name: "a", to: nil, maximumChunkBytes: 4096)
        let immediately = try await p.listContainer(nil, pageToken: nil)
        XCTAssertTrue(immediately.items.isEmpty, "the listing should not show an unsettled write")
        let later = try await p.listContainer(nil, pageToken: nil)
        XCTAssertEqual(later.items.count, 1)
    }

    /// §73: a name is a label, not an identity. Code keying on name merges these.
    func testDuplicateNamesRemainDistinctItems() async throws {
        let p = DuplicateNameProvider.make()
        let first = try await p.upload(InMemoryPayload("one"), name: "same.txt", to: nil, maximumChunkBytes: 4096)
        let second = try await p.upload(InMemoryPayload("two"), name: "same.txt", to: nil, maximumChunkBytes: 4096)

        XCTAssertEqual(first.name, second.name)
        XCTAssertNotEqual(first.remoteID, second.remoteID, "two items sharing a name must stay distinct")
        XCTAssertNotEqual(first.id, second.id)

        let firstBytes = try await p.download(first.remoteID, range: nil).collect(limit: limit)
        let secondBytes = try await p.download(second.remoteID, range: nil).collect(limit: limit)
        XCTAssertEqual(firstBytes, Data("one".utf8))
        XCTAssertEqual(secondBytes, Data("two".utf8))

        let page = try await p.listContainer(nil, pageToken: nil)
        XCTAssertEqual(page.items.count, 2, "both must be listed; neither may be merged away")
    }

    /// §39 requires honouring `Retry-After` when given, and choosing sanely when
    /// not. Both shapes are modelled because a limiter tested only against the
    /// helpful case guesses badly against the unhelpful one.
    func testRateLimitedProviderReportsBothRetryAfterShapes() async throws {
        let withGuidance = RateLimitedProvider.make(failFirst: 1, retryAfter: .seconds(3))
        do {
            _ = try await withGuidance.upload(InMemoryPayload("x"), name: "x", to: nil, maximumChunkBytes: 4096)
            XCTFail("should have been rate limited")
        } catch let error as ProviderError {
            XCTAssertEqual(error.retryAfter, .seconds(3))
            XCTAssertTrue(error.isRetryable)
        }

        let without = RateLimitedProvider.make(failFirst: 1, retryAfter: nil)
        do {
            _ = try await without.upload(InMemoryPayload("x"), name: "x", to: nil, maximumChunkBytes: 4096)
            XCTFail("should have been rate limited")
        } catch let error as ProviderError {
            XCTAssertNil(error.retryAfter, "no guidance given; the limiter must choose")
            XCTAssertTrue(error.isRetryable)
        }
    }

    /// A bounded retry budget must eventually give up. This provider fails on a
    /// fixed, repeatable schedule so that can be asserted rather than hoped for.
    func testFlakyProviderFailsOnExactlyItsScheduledCalls() async throws {
        let p = FlakyProvider.make(failingCalls: [0, 2])
        var outcomes: [Bool] = []
        for i in 0..<4 {
            do {
                _ = try await p.upload(InMemoryPayload("\(i)"), name: "f\(i)", to: nil, maximumChunkBytes: 4096)
                outcomes.append(true)
            } catch {
                outcomes.append(false)
            }
        }
        XCTAssertEqual(outcomes, [false, true, false, true])
    }

    /// §34's provenance warning made concrete: a provider whose behaviour shifts
    /// under a running client. Degradation must be graceful, never corrupting.
    func testChangingAPIProviderWorksThenBreaks() async throws {
        let p = ChangingAPIProvider.make(breakingAfterCalls: 2)
        _ = try await p.upload(InMemoryPayload("1"), name: "1", to: nil, maximumChunkBytes: 4096)
        _ = try await p.upload(InMemoryPayload("2"), name: "2", to: nil, maximumChunkBytes: 4096)
        do {
            _ = try await p.upload(InMemoryPayload("3"), name: "3", to: nil, maximumChunkBytes: 4096)
            XCTFail("the provider should have started failing")
        } catch let error as ProviderError {
            XCTAssertTrue(error.isRetryable, "an API shift presents as transient; it is not corruption")
        }
        let count = await p.itemCount()
        XCTAssertEqual(count, 2, "the failed call must not have stored anything")
    }

    func testSlowProviderActuallyTakesLonger() async throws {
        let p = SlowProvider.make(latency: .milliseconds(60))
        let start = ContinuousClock.now
        _ = try await p.upload(InMemoryPayload("x"), name: "x", to: nil, maximumChunkBytes: 4096)
        XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(40))
    }

    /// Every hostile provider must still be a CONFORMING provider. Misbehaving
    /// in one specific way is the point; being broken in general is not, or a
    /// failure elsewhere could not be attributed.
    func testHostileProvidersStillConform() async {
        let report = await ConformanceSuite.run(against: DuplicateNameProvider.make())
        XCTAssertTrue(report.passed, report.summary)
    }

    // MARK: - R-004 #11 regressions

    /// Only READS advance the settling counter. Previously rename and delete
    /// attempts advanced it too, so an unrelated mutation could make an item
    /// visible early — a settling rule nobody could reason about.
    func testMutationAttemptsDoNotAdvanceVisibility() async throws {
        let p = EventuallyConsistentProvider(settleAfterReads: 1)
        let item = try await p.upload(InMemoryPayload("x"), name: "x", to: nil, maximumChunkBytes: 4096)

        // Two mutation attempts, both refused, must not settle the item.
        for _ in 0..<2 {
            do { _ = try await p.rename(item.remoteID, to: "y"); XCTFail("should not be visible yet") }
            catch let e as ProviderError { XCTAssertEqual(e, .notFound(item.remoteID)) }
        }

        // Still invisible to the first read.
        do { _ = try await p.download(item.remoteID, range: nil); XCTFail("should still be settling") }
        catch let e as ProviderError { XCTAssertEqual(e, .notFound(item.remoteID)) }

        // The read above advanced it; now it is visible.
        let back = try await p.download(item.remoteID, range: nil).collect(limit: 1 << 20)
        XCTAssertEqual(back, Data("x".utf8))
    }

    /// A container is a write like any other and must settle too. Previously it
    /// was immediately visible while the files inside it were not, which is an
    /// inconsistency nothing downstream could reason about.
    func testContainerCreationAlsoSettles() async throws {
        let p = EventuallyConsistentProvider(settleAfterReads: 1)
        _ = try await p.createContainer(named: "Folder", in: nil)
        let immediately = try await p.listContainer(nil, pageToken: nil)
        XCTAssertTrue(immediately.items.isEmpty, "a freshly created container should not be immediately visible")
        let later = try await p.listContainer(nil, pageToken: nil)
        XCTAssertEqual(later.items.count, 1)
    }

    /// R-004 #10. Determinism: the corrupting schedule must depend on
    /// invocation order, not on actor resumption order.
    func testCorruptionScheduleIsStableAcrossRuns() async throws {
        func run() async throws -> [Bool] {
            let p = CorruptingProvider(corruptEvery: 2)
            let item = try await p.upload(InMemoryPayload("abcdef"), name: "f", to: nil, maximumChunkBytes: 4096)
            var corrupted: [Bool] = []
            for _ in 0..<4 {
                let d = try await p.download(item.remoteID, range: nil).collect(limit: 1 << 20)
                corrupted.append(d != Data("abcdef".utf8))
            }
            return corrupted
        }
        let a = try await run()
        let b = try await run()
        XCTAssertEqual(a, b)
        XCTAssertEqual(a, [true, false, true, false])
    }
}
