// =============================================================================
// CloudMapped — SFTPPaths.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   Turning a name the user chose into a path on the server, and refusing every
//   name that would take the transfer somewhere else.
//
// WHY IT IS ITS OWN FILE
//   Because this is where a hostile or merely broken server gets to redirect a
//   transfer, and that deserves to be short enough to read in one go.
//
//   §160 says a remote filename is untrusted input. The specific danger is
//   ordinary: a server returns `..` in a listing, or a name with a separator in
//   it, and "put this in the folder the user chose" quietly becomes "put this
//   wherever I say" — possibly over the user's own SSH keys, since a great many
//   SFTP accounts land in a home directory.
//
// THE RULE, AND THE THING IT DOES NOT COVER
//   Everything stays under one folder, checked by looking at the resulting path
//   rather than by trusting the pieces that made it. A check on the pieces can
//   be got round by combining innocent-looking ones.
//
//   **Checking the text of a path is not the same as confinement.** If any part
//   of the path is a shortcut to somewhere else, the path reads as inside and
//   the server goes outside. Cross-review R-011 demonstrated it against Apple's
//   own server: `/etc` on macOS is a shortcut to `/private/etc`, and asking
//   about `/etc/hosts` succeeds — the "do not follow shortcuts" form of the
//   question only declines to follow the LAST part, never the ones before it.
//
//   So the text check here is a first filter, not the answer. The answer is to
//   ask the server to resolve the path and check where it actually landed, which
//   is what `SFTPProvider` does before touching anything.
// =============================================================================

import Foundation

/// Builds and checks paths under one folder.
public struct SFTPPathSpace: Sendable {

    /// Everything lives under here. Ends without a trailing separator.
    public let root: SFTPFilename

    public init(root: SFTPFilename) {
        var bytes = root.bytes
        while bytes.count > 1, bytes.last == 0x2F { bytes.removeLast() }
        self.root = SFTPFilename(bytes: bytes.isEmpty ? [0x2F] : bytes)
    }

    /// Whether two paths name the same place, allowing for trailing separators.
    ///
    /// Compared this way because `/chosen` and `/chosen/` are the same folder,
    /// and treating them as different let a delete aimed at the second remove
    /// the root itself. Cross-review R-011.
    public func isTheSamePlace(_ one: SFTPFilename, as other: SFTPFilename) -> Bool {
        Self.tidied(one.bytes) == Self.tidied(other.bytes)
    }

    static func tidied(_ bytes: [UInt8]) -> [UInt8] {
        var out = bytes
        while out.count > 1, out.last == 0x2F { out.removeLast() }
        return out.isEmpty ? [0x2F] : out
    }

    /// The path for a name inside a folder.
    ///
    /// Returns `nil` for anything that would leave the folder. The name is
    /// checked before it is joined AND the result is checked afterwards,
    /// because a check on the pieces alone can be got round by combining
    /// innocent-looking ones.
    public func path(for name: SFTPFilename, inside container: SFTPFilename?) -> SFTPFilename? {
        guard name.isSafeAsASingleName else { return nil }
        let base = container ?? root
        guard isInside(base) else { return nil }

        var bytes = base.bytes
        if bytes.last != 0x2F { bytes.append(0x2F) }
        bytes.append(contentsOf: name.bytes)
        let joined = SFTPFilename(bytes: bytes)
        return isInside(joined) ? joined : nil
    }

    /// The path for a folder inside a folder. Same rules.
    public func container(named name: SFTPFilename, inside parent: SFTPFilename?) -> SFTPFilename? {
        path(for: name, inside: parent)
    }

    /// Whether a path is the root or somewhere under it.
    ///
    /// Compared as BYTES, and the separator matters: without checking for it,
    /// `/home/me-other` counts as inside `/home/me`, which is a different
    /// person's folder.
    public func isInside(_ path: SFTPFilename) -> Bool {
        let inside = Self.tidied(path.bytes)
        let base = Self.tidied(root.bytes)
        if inside == base { return true }

        // A root of "/" is the whole filesystem, and everything after it follows
        // the separator that IS the root — so there is no second separator to
        // look for. Treated separately, because the general rule below rejected
        // every path under it and made such a root unusable. Cross-review R-011.
        if base == [0x2F] {
            return inside.first == 0x2F && !stepsBackUp(inside)
        }

        guard inside.count > base.count else { return false }
        guard Array(inside.prefix(base.count)) == base else { return false }
        // The next byte must be the separator, or this is a sibling whose name
        // merely starts the same way.
        guard inside[base.count] == 0x2F else { return false }
        // And nothing anywhere in it may step back up.
        return !stepsBackUp(inside)
    }

    /// Whether a path contains a step back up to the folder above.
    ///
    /// Checked on the whole path rather than on the name, because a path
    /// assembled from innocent pieces can still contain one — and because a
    /// server can return one directly.
    private func stepsBackUp(_ bytes: [UInt8]) -> Bool {
        var component: [UInt8] = []
        for byte in bytes + [0x2F] {
            if byte == 0x2F {
                if component == [0x2E, 0x2E] { return true }        // ".."
                component.removeAll(keepingCapacity: true)
            } else {
                component.append(byte)
            }
        }
        return false
    }

    /// The name on its own, from a full path.
    public func lastComponent(of path: SFTPFilename) -> SFTPFilename {
        var bytes = path.bytes
        while bytes.count > 1, bytes.last == 0x2F { bytes.removeLast() }
        guard let separator = bytes.lastIndex(of: 0x2F) else { return SFTPFilename(bytes: bytes) }
        return SFTPFilename(bytes: Array(bytes[(separator + 1)...]))
    }

    /// The folder a path is in, or `nil` when it is the root itself.
    public func parent(of path: SFTPFilename) -> SFTPFilename? {
        var bytes = path.bytes
        while bytes.count > 1, bytes.last == 0x2F { bytes.removeLast() }
        guard bytes != root.bytes else { return nil }
        guard let separator = bytes.lastIndex(of: 0x2F), separator > 0 else { return root }
        return SFTPFilename(bytes: Array(bytes[..<separator]))
    }
}
