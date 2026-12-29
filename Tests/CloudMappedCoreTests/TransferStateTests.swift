// =============================================================================
// CloudMapped — TransferStateTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// §65's journal is what survives a crash. These tests pin the properties
// recovery depends on, and several of them exist specifically to fail if
// somebody "tidies" the transition table later.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class TransferStateTests: XCTestCase {

    /// §65 lists fourteen states. If this count changes, the journal schema,
    /// the recovery paths and the UI vocabulary all change with it — so make
    /// that a deliberate act, not a side effect.
    func testThereAreExactlyFourteenStates() {
        XCTAssertEqual(TransferState.allCases.count, 14)
    }

    func testTerminalStatesHaveNoSuccessors() {
        for state in [TransferState.committed, .terminalFailure, .cancelled] {
            XCTAssertTrue(state.isTerminal, "\(state) should be terminal")
            XCTAssertTrue(state.ordinarySuccessors.isEmpty)
        }
    }

    /// Rewritten after cross-review R-003 pointed out the original was
    /// tautological: it filtered on `isTerminal`, which is *defined* as having
    /// no successors, so it could never fail. The terminal set is now stated
    /// independently, from docs/TRANSFER_MODEL.md §3.2, and the property is
    /// checked against that.
    func testExactlyTheExpectedStatesAreTerminal() {
        let expectedTerminal: Set<TransferState> = [.committed, .terminalFailure, .cancelled]
        let actualTerminal = Set(TransferState.allCases.filter { $0.ordinarySuccessors.isEmpty })
        XCTAssertEqual(actualTerminal, expectedTerminal)

        // And every other state must have somewhere to go, or a job strands.
        for state in TransferState.allCases where !expectedTerminal.contains(state) {
            XCTAssertFalse(
                state.ordinarySuccessors.isEmpty,
                "\(state) is not a terminal state but has no successors — a job would strand there"
            )
        }
    }

    func testNoStateTransitionsToItself() {
        for state in TransferState.allCases {
            XCTAssertFalse(
                state.canTransition(to: state),
                "\(state) may transition to itself, which would let a job spin without progress"
            )
        }
    }

    /// Every state must be reachable from `queued`, or it is dead vocabulary
    /// that will drift out of step with the code that claims to use it.
    func testEveryStateIsReachableFromQueued() {
        var reached: Set<TransferState> = [.queued]
        var frontier: [TransferState] = [.queued]
        while let current = frontier.popLast() {
            for next in current.ordinarySuccessors where !reached.contains(next) {
                reached.insert(next)
                frontier.append(next)
            }
        }
        let unreachable = Set(TransferState.allCases).subtracting(reached)
        XCTAssertTrue(unreachable.isEmpty, "unreachable states: \(unreachable.map(\.rawValue).sorted())")
    }

    /// Every non-terminal state must be able to reach a terminal one, or a job
    /// could become permanently unfinishable.
    func testEveryStateCanReachATerminalState() {
        for start in TransferState.allCases {
            var reached: Set<TransferState> = [start]
            var frontier: [TransferState] = [start]
            var foundTerminal = start.isTerminal
            while let current = frontier.popLast(), !foundTerminal {
                for next in current.ordinarySuccessors where !reached.contains(next) {
                    reached.insert(next)
                    frontier.append(next)
                    if next.isTerminal { foundTerminal = true }
                }
            }
            XCTAssertTrue(foundTerminal, "\(start) cannot reach any terminal state")
        }
    }

    // MARK: - The dangerous state

    /// `finalising` must NOT offer a direct route to `cancelled`. A completion
    /// call with an unknown outcome has to be reconciled against the
    /// destination first — cancelling straight out of it is how an orphaned
    /// multipart session or a half-assembled object gets left behind.
    func testFinalisingCannotBeCancelledDirectly() {
        XCTAssertFalse(TransferState.finalising.canTransition(to: .cancelled))
        XCTAssertFalse(TransferState.finalising.canTransition(to: .terminalFailure))
        XCTAssertEqual(TransferState.finalising.ordinarySuccessors, [.verifying, .retryableFailure])
    }

    func testStatesWithPossibleOutstandingEffectsAreFlagged() {
        XCTAssertTrue(TransferState.finalising.mayHaveOutstandingProviderEffect)
        XCTAssertTrue(TransferState.transferring.mayHaveOutstandingProviderEffect)
        XCTAssertTrue(TransferState.committing.mayHaveOutstandingProviderEffect)
        XCTAssertTrue(TransferState.retryableFailure.mayHaveOutstandingProviderEffect)

        XCTAssertFalse(TransferState.queued.mayHaveOutstandingProviderEffect)
        XCTAssertFalse(TransferState.validating.mayHaveOutstandingProviderEffect)
        XCTAssertFalse(TransferState.waitingForNetwork.mayHaveOutstandingProviderEffect)
        XCTAssertFalse(TransferState.committed.mayHaveOutstandingProviderEffect)
    }

    /// Giving up is not an exit from responsibility.
    func testTerminalFailureAndCancelledRequireReconciliationFirst() {
        XCTAssertTrue(TransferState.terminalFailure.requiresReconciliationBeforeEntry)
        XCTAssertTrue(TransferState.cancelled.requiresReconciliationBeforeEntry)
        XCTAssertFalse(TransferState.committed.requiresReconciliationBeforeEntry)
    }

    // MARK: - Success path

    func testTheHappyPathIsWalkable() {
        let path: [TransferState] = [
            .queued, .validating, .transferring, .finalising, .verifying, .committing, .committed
        ]
        for (from, to) in zip(path, path.dropFirst()) {
            XCTAssertTrue(from.canTransition(to: to), "\(from) -> \(to) should be legal")
        }
        XCTAssertTrue(path.last!.isTerminal)
    }

    /// Verification sits between finalising and committing and cannot be
    /// bypassed. §70 makes verification part of the pipeline, not an optional
    /// afterthought, and MeedyaConverter's existing uploader — which reports
    /// success with `verified: false` — is exactly what this prevents.
    func testCommitCannotBeReachedWithoutVerifying() {
        XCTAssertFalse(TransferState.finalising.canTransition(to: .committing))
        XCTAssertFalse(TransferState.finalising.canTransition(to: .committed))
        XCTAssertFalse(TransferState.transferring.canTransition(to: .committed))
        XCTAssertTrue(TransferState.verifying.canTransition(to: .committing))
    }
}
