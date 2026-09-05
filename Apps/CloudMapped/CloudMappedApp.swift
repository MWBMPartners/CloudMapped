// =============================================================================
// CloudMapped — CloudMappedApp.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   The desktop application's entry point. Right now it shows a window that
//   says the product is not built yet, because it is not.
//
// DETAILED:
//   §4 and ADR-0013: this application is ONE CONSUMER of the CloudMapped
//   platform, not the platform. It links CloudMappedCore; the platform knows
//   nothing about it. If that direction ever inverts, the `swift` CI workflow
//   stops compiling, which is the point.
//
//   Deliberately minimal. §232 requires the documentation baseline before deep
//   implementation and §259 puts provider work last, so this exists to prove
//   the target graph builds — not to be a user interface.
// =============================================================================

import SwiftUI
import CloudMappedCore

@main
struct CloudMappedApp: App {
    var body: some Scene {
        WindowGroup("CloudMapped") {
            FoundationStatusView()
        }
        .defaultSize(width: 520, height: 300)
    }
}

/// Says plainly that nothing is built yet.
///
/// §11 of `.claude/CLAUDE.md`: never describe unbuilt things as built. That
/// applies to the user interface as much as to the documentation.
struct FoundationStatusView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("CloudMapped")
                .font(.largeTitle.weight(.semibold))
            Text("Cloud storage as a native drive.")
                .foregroundStyle(.secondary)
            Divider()
            Text("Foundation stage — no storage functionality is implemented yet.")
                .font(.callout)
            Text("Runtime \(CloudMappedVersion.runtime.description) · integration protocol v\(CloudMappedVersion.integrationProtocol)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
