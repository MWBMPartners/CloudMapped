// =============================================================================
// CloudMapped — ProviderOperation.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   The complete list of things a storage provider might be able to do. It is
//   closed on purpose: every provider is tested against the same list, so
//   adding to it is a specification change, not a provider's own decision.
//
// DETAILED:
//   §35's operation set, as enumerated in docs/CAPABILITY_MODEL.md §2.2.
//   Twenty-four operations in eight groups.
//
//   Adding a member is a ProviderSpecificationVersion change (§153) because
//   every provider's conformance suite (§151) is written against this list.
//   That is also why this is an `enum` while `CapabilityName` is a string
//   wrapper: the *operation set* is closed and versioned, whereas the *name
//   space* must stay open so a new provider is not a breaking change to Core.
// =============================================================================

/// One operation a provider may support (§35).
public enum ProviderOperation: String, Sendable, Hashable, CaseIterable, Comparable {
    // Content operations
    case upload, download, rename, move, delete, trash, restore
    // Structure
    case containers, nestedFolders
    // History and sharing
    case versions, shareLinks
    // Change detection
    case deltaFeed, push, polling
    // Transfer mechanics
    case multipart, resumableUpload, resumableDownload, ranges
    // Provider-side work
    case providerSideCopy, providerSideIngest
    // Integrity
    case remoteChecksum, chunkRepair
    // Accounting
    case quota, retentionInformation

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

public extension ProviderOperation {

    /// The eight groups of docs/CAPABILITY_MODEL.md §2.2.
    enum Group: String, Sendable, Hashable, CaseIterable {
        case content, structure, historyAndSharing, changeDetection
        case transferMechanics, providerSideWork, integrity, accounting
    }

    var group: Group {
        switch self {
        case .upload, .download, .rename, .move, .delete, .trash, .restore: .content
        case .containers, .nestedFolders: .structure
        case .versions, .shareLinks: .historyAndSharing
        case .deltaFeed, .push, .polling: .changeDetection
        case .multipart, .resumableUpload, .resumableDownload, .ranges: .transferMechanics
        case .providerSideCopy, .providerSideIngest: .providerSideWork
        case .remoteChecksum, .chunkRepair: .integrity
        case .quota, .retentionInformation: .accounting
        }
    }

    /// The capability name for this operation against a given provider.
    ///
    /// The `provider.<providerId>.<operation>` grammar is taken verbatim from
    /// §15's examples rather than invented (docs/CAPABILITY_MODEL.md §2.1).
    func capabilityName(for provider: ProviderIdentifier) -> CapabilityName {
        CapabilityName("provider.\(provider.rawValue).\(rawValue)")
    }
}

/// A provider's stable identifier (§32).
///
/// Stable is the operative word: it appears in capability names, in persisted
/// connection records and in receipts, so renaming one is a migration, not a
/// cosmetic change.
public struct ProviderIdentifier: Sendable, Hashable, RawRepresentable, CustomStringConvertible, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension ProviderIdentifier: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.rawValue = value }
}
