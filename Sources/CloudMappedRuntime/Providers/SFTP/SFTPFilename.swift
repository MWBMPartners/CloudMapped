// =============================================================================
// CloudMapped — SFTPFilename.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A filename as SFTP actually sends it: a run of bytes, with no promise about
//   what those bytes mean.
//
// WHY A PLAIN SWIFT STRING WILL NOT DO
//   SFTP version 3 — the version practically every server speaks — says nothing
//   about how filenames are encoded. Later versions say UTF-8; version 3 does
//   not, and servers took full advantage. A file created on a machine using an
//   older Western European encoding, or a Japanese one, arrives as bytes that
//   are not valid UTF-8 at all.
//
//   Converting those bytes to text the usual way replaces whatever it cannot
//   read with a question-mark symbol. That is not a display problem. It is a
//   DATA problem, because the name is also the address: converting it, then
//   sending it back to ask for the file, asks for a file that does not exist.
//   And two different files whose names both fail to convert would come back as
//   the same question-mark name — so one of them disappears from the listing,
//   and an instruction meant for one could be carried out on the other.
//
//   That is the same class of mistake as the XML reader trimming spaces off S3
//   object keys, which cross-review found earlier and which merged two genuinely
//   different files into one.
//
// SO THE BYTES ARE KEPT
//   The bytes are what is compared, what is sent back, and what identifies the
//   file. A readable version exists separately, for showing a person, and is
//   never used to address anything.
// =============================================================================

import Foundation

/// A filename exactly as the server sent it.
public struct SFTPFilename: Sendable, Hashable, CustomStringConvertible {

    /// What the server actually sent. This is the identity.
    public let bytes: [UInt8]

    public init(bytes: [UInt8]) { self.bytes = bytes }

    public init(_ text: String) { self.bytes = Array(text.utf8) }

    /// True when the bytes are ordinary readable text.
    ///
    /// Worth knowing, because the awkward case deserves different handling: a
    /// name that reads cleanly can be shown as it is, and one that does not
    /// needs a person to be told why it looks odd rather than being quietly
    /// mangled.
    public var isOrdinaryText: Bool { String(bytes: bytes, encoding: .utf8) != nil }

    /// A version to show a person.
    ///
    /// **Never use this to address a file.** Where the bytes are not readable
    /// text they are written out in a form that says plainly what they are,
    /// rather than being replaced with a symbol that would collide with every
    /// other unreadable name.
    public var displayName: String {
        if let text = String(bytes: bytes, encoding: .utf8) { return text }
        // Anything not readable is shown as its bytes, so two different
        // unreadable names look different — which the usual replacement symbol
        // does not manage.
        return "?" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    public var description: String { displayName }

    /// A form that survives a round trip through text and back.
    ///
    /// Needed because CloudMapped identifies a file by a string, and a name that
    /// is not readable text still has to be carried through that string without
    /// losing a byte.
    ///
    /// THE SUBTLE PART, AND IT WAS WRONG.
    ///
    /// Passing readable names through unchanged is not enough, because Swift
    /// compares two pieces of text by what they MEAN rather than by their bytes.
    /// An accent written as a single character and the same accent written as a
    /// letter followed by a combining mark are different bytes — two different
    /// files on a server — and Swift says the two strings are equal. So anything
    /// keyed by this form would merge them, and one of the two files would
    /// disappear.
    ///
    /// That is the exact defect this type exists to prevent, arriving through
    /// the one method that turns bytes back into text. Cross-review R-010.
    ///
    /// The rule is therefore narrower: a name passes through unchanged only when
    /// its bytes are the SINGLE canonical spelling of what it means. Every
    /// canonical-equivalence class has exactly one such spelling, so two names
    /// that pass through unchanged and compare equal really are the same name.
    /// Anything else — a different spelling of the same meaning, or bytes that
    /// are not readable text at all — is written out in full.
    public var addressableForm: String {
        guard let text = String(bytes: bytes, encoding: .utf8), !text.contains("\u{0000}"),
              Array(text.precomposedStringWithCanonicalMapping.utf8) == bytes else {
            return "\u{0000}sftp-raw:" + bytes.map { String(format: "%02x", $0) }.joined()
        }
        return text
    }

    /// Turns an addressable form back into the exact bytes.
    public init?(addressableForm: String) {
        let marker = "\u{0000}sftp-raw:"
        guard addressableForm.hasPrefix(marker) else {
            self.bytes = Array(addressableForm.utf8)
            return
        }
        let hex = addressableForm.dropFirst(marker.count)
        guard hex.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        self.bytes = out
    }

    /// Whether this name would take a transfer somewhere other than where it was
    /// asked to go.
    ///
    /// §160: a remote filename is untrusted input. A server — hostile, or merely
    /// misconfigured — can return `..`, an absolute path, or a name containing
    /// a separator, and any of those turns "put this in the folder the user
    /// chose" into "put this wherever I say".
    public var isSafeAsASingleName: Bool {
        guard !bytes.isEmpty else { return false }
        // A separator, in either of the two forms that matter on macOS.
        if bytes.contains(0x2F) { return false }              // "/"
        if bytes.contains(0x00) { return false }              // a zero byte
        let text = displayName
        if text == "." || text == ".." { return false }
        return true
    }
}
