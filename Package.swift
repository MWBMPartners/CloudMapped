// swift-tools-version: 6.0
// =============================================================================
// CloudMapped — Package.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// PURPOSE
//   The CloudMapped Technology Platform as a Swift package: Core, and later the
//   Runtime and Integration SDK. This manifest is what makes ADR-0013's
//   boundary real rather than aspirational.
//
// WHY THIS EXISTS
//   §4 separates the reusable platform from CloudMapped Desktop, and ADR-0013
//   requires that separation be enforced by build structure rather than by
//   convention. The test of that is concrete: this package must build and its
//   tests must pass with NO application target present. `swift build` here
//   compiles the platform alone.
//
//   The Desktop application, the File Provider extension, the Agent and the
//   Service are NOT declared here. SwiftPM has no app-extension target type
//   (ADR-0006), so those live in an Xcode project generated from project.yml.
//   The deployment floor is therefore declared in BOTH places and the two must
//   agree — a correction from review R-002, which pointed out that standalone
//   SwiftPM reads neither project.yml nor PlatformCapability.
//
// HISTORY
//   Created at the Foundation stage (§233) after the documentation baseline
//   §232 requires. No product behaviour exists yet.
// =============================================================================

import PackageDescription

let package = Package(
    name: "CloudMapped",

    // D-006: macOS 15 deployment floor. This value MUST match the
    // deploymentTarget in project.yml. See ADR-0007.
    platforms: [
        .macOS(.v15)
    ],

    products: [
        // The platform-neutral domain model and the algorithms over it.
        // Decides what should happen; performs no I/O. See ADR-0013.
        .library(name: "CloudMappedCore", targets: ["CloudMappedCore"]),

        // §152's deterministic test providers. A SEPARATE product so that
        // mocks, fault injection and latency simulation cannot be linked into
        // a shipping build by accident.
        .library(name: "CloudMappedTestSupport", targets: ["CloudMappedTestSupport"]),

        // The composition root that turns Core's decisions into effects
        // (ADR-0013). Owns persistence, credentials, scheduling and the
        // executor set. Knows nothing about any application.
        .library(name: "CloudMappedRuntime", targets: ["CloudMappedRuntime"])
    ],

    // THE PROJECT'S ONLY EXTERNAL DEPENDENCY (D-012, ADR-0016).
    //
    // Pinned to an exact version rather than a range. §105 asks for the choice
    // to be recorded; pinning is what makes "which version was that?" answerable
    // after an incident, and it is what stops a package that has broken source
    // compatibility once before doing so again during a build nobody was
    // watching.
    //
    // This carries the encryption and the user's credentials, which is why it
    // took an owner decision to accept at all. It deliberately does NOT do SFTP
    // — the file-transfer layer above it is CloudMapped's own — so the boundary
    // stays thin and replacing this later would move as little as possible.
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.0")
    ],

    targets: [
        .target(
            name: "CloudMappedCore",
            swiftSettings: [
                // §254 and §255 make data and credential safety non-negotiable,
                // and a transfer engine is inherently concurrent. Strict
                // concurrency is cheaper to adopt now than to retrofit.
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "CloudMappedRuntime",
            dependencies: [
                "CloudMappedCore",
                .product(name: "NIOSSH", package: "swift-nio-ssh")
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "CloudMappedTestSupport",
            dependencies: ["CloudMappedCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "CloudMappedCoreTests",
            dependencies: ["CloudMappedCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "CloudMappedTestSupportTests",
            dependencies: ["CloudMappedTestSupport", "CloudMappedCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "CloudMappedRuntimeTests",
            dependencies: ["CloudMappedRuntime", "CloudMappedCore", "CloudMappedTestSupport"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
