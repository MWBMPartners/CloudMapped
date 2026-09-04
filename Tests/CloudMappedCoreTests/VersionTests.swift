// =============================================================================
// CloudMapped — VersionTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// NOTE ON THE TEST FRAMEWORK
//   XCTest, not swift-testing. The `Testing` module ships with Xcode, and this
//   package must build and test with the Command Line Tools toolchain alone —
//   which is what ADR-0013's "the runtime builds without the application"
//   requirement means in practice, and what CI will run. Revisit if Xcode
//   becomes a build prerequisite, which it currently is not.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class SemanticVersionTests: XCTestCase {

    func testOrdersByMajorThenMinorThenPatch() {
        XCTAssertLessThan(
            SemanticVersion(major: 0, minor: 0, patch: 1),
            SemanticVersion(major: 0, minor: 1, patch: 0)
        )
        XCTAssertLessThan(
            SemanticVersion(major: 0, minor: 9, patch: 9),
            SemanticVersion(major: 1, minor: 0, patch: 0)
        )
        XCTAssertEqual(
            SemanticVersion(major: 1, minor: 2, patch: 3),
            SemanticVersion(major: 1, minor: 2, patch: 3)
        )
    }

    func testRendersAsMajorMinorPatch() {
        XCTAssertEqual(SemanticVersion(major: 1, minor: 2, patch: 3).description, "1.2.3")
    }

    /// §13's four version axes must not be coupled. This test exists so that
    /// anyone tempted to derive one from another has to delete it deliberately.
    func testVersionAxesAreIndependent() {
        XCTAssertGreaterThanOrEqual(CloudMappedVersion.integrationProtocol, 1)
        XCTAssertGreaterThanOrEqual(CloudMappedVersion.providerSpecification, 1)
        XCTAssertEqual(CloudMappedVersion.runtime, SemanticVersion(major: 0, minor: 0, patch: 0))
    }
}
