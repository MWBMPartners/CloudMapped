// =============================================================================
// CloudMapped — RemoteItem.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   A file or folder living at a provider. It is identified by an opaque
//   identifier the provider gave us, never by its path — because paths change
//   when things are renamed or moved, and the file is still the same file.
//
// DETAILED:
//   §73: "Never use path alone." A path is a *location*, not an identity.
//   Treating it as identity is how a rename becomes a delete-plus-upload, how
//   two concurrent moves produce a duplicate, and how a case-insensitive
//   filesystem silently merges two distinct items.
//
//   Content and metadata generations are tracked SEPARATELY (§72, §73). Renaming
//   a file changes its metadata but not its bytes; a sync that cannot tell those
//   apart re-uploads gigabytes because someone edited a tag.
// =============================================================================

import Foundation

/// A provider-assigned opaque identifier for an item.
///
/// Opaque is the point: CloudMapped never parses it, infers structure from it,
/// or constructs one itself. Providers that only offer paths must synthesise a
/// stable identifier and say so in their manifest.
public struct RemoteItemID: Sendable, Hashable, RawRepresentable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    // TWO IDENTIFIERS ARE THE SAME ONLY IF THEIR BYTES ARE THE SAME.
    //
    // Swift normally treats two pieces of text as equal when they MEAN the same
    // thing, even if they are written differently. The commonest example is an
    // accented letter: "é" can be one character, or an "e" followed by an
    // invisible accent mark. Swift says those are equal. They are not the same
    // bytes, and a storage service comparing bytes says they are two different
    // files.
    //
    // Left alone, that meant two genuinely different files sharing one entry in
    // any list or lookup keyed by identifier — so one of them would be lost, and
    // an instruction meant for one could be carried out on the other. Cross-
    // review R-007 (finding 1).
    //
    // An identifier from a provider is a string of bytes we never interpret, so
    // comparing it as bytes is also the only honest reading of what it is.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        for byte in rawValue.utf8 { hasher.combine(byte) }
    }
}

extension RemoteItemID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.rawValue = value }
}

/// A monotonic marker for one dimension of an item's state.
///
/// Deliberately opaque and only equatable — **not** comparable. Providers use
/// wildly different forms (ETags, sequence numbers, hashes, timestamps), and
/// code that assumes ordering across providers will be wrong somewhere.
/// "Has this changed?" is answerable; "is this newer?" is not, and §72's
/// layered comparison exists precisely because it is not.
public struct Generation: Sendable, Hashable, CustomStringConvertible {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

/// What kind of thing an item is.
public enum RemoteItemKind: String, Sendable, Hashable, CaseIterable {
    case file
    /// A container: a folder, a bucket prefix, or an album, depending on the
    /// provider's own terminology (§32).
    case container
}

/// A file or container at a provider (§73).
public struct RemoteItem: Sendable, Hashable, Identifiable {
    /// CloudMapped's own stable identity, which survives the item moving,
    /// being renamed, or the provider reissuing its identifier.
    public let id: UUID
    public let provider: ProviderIdentifier
    /// The connection this item was seen through. Two accounts on the same
    /// provider are different scopes (§42) — never merge them.
    public let connection: UUID
    /// The provider's own opaque identifier.
    public let remoteID: RemoteItemID
    public let parentRemoteID: RemoteItemID?
    public let kind: RemoteItemKind
    /// The item's name as the provider reports it. **Display only** — never an
    /// identity, and never trusted (§160: remote filenames are untrusted input).
    public let name: String
    public let sizeInBytes: Int64?
    /// Changes when the bytes change.
    public let contentGeneration: Generation?
    /// Changes when the name, parent, tags or other metadata change — even if
    /// the bytes did not.
    public let metadataGeneration: Generation?
    /// A provider-supplied checksum, when the provider offers one (§35's
    /// `remoteChecksum`). Absent is normal, and is not a failure.
    public let remoteChecksum: String?

    public init(
        id: UUID,
        provider: ProviderIdentifier,
        connection: UUID,
        remoteID: RemoteItemID,
        parentRemoteID: RemoteItemID? = nil,
        kind: RemoteItemKind,
        name: String,
        sizeInBytes: Int64? = nil,
        contentGeneration: Generation? = nil,
        metadataGeneration: Generation? = nil,
        remoteChecksum: String? = nil
    ) {
        self.id = id
        self.provider = provider
        self.connection = connection
        self.remoteID = remoteID
        self.parentRemoteID = parentRemoteID
        self.kind = kind
        self.name = name
        self.sizeInBytes = sizeInBytes
        self.contentGeneration = contentGeneration
        self.metadataGeneration = metadataGeneration
        self.remoteChecksum = remoteChecksum
    }

    /// Whether the bytes differ from another observation of the same item.
    ///
    /// Returns `nil` when it cannot be known — either observation lacking a
    /// content generation makes the question unanswerable. §72 then requires
    /// falling through to a more expensive comparison rather than **guessing**,
    /// because guessing here either re-uploads everything or silently skips a
    /// changed file.
    public func contentDiffers(from other: RemoteItem) -> Bool? {
        guard let mine = contentGeneration, let theirs = other.contentGeneration else { return nil }
        return mine != theirs
    }

    /// Whether metadata differs, with the same "unanswerable is not false" rule.
    public func metadataDiffers(from other: RemoteItem) -> Bool? {
        guard let mine = metadataGeneration, let theirs = other.metadataGeneration else { return nil }
        return mine != theirs
    }
}
