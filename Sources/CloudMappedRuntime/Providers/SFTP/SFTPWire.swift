// =============================================================================
// CloudMapped — SFTPWire.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   Reading and writing the exact bytes SFTP sends down the wire.
//
// THE SHAPE OF EVERY MESSAGE
//   A four-byte length, then a one-byte kind, then the message. Inside, numbers
//   are big-endian — most significant byte first — and text is a four-byte
//   length followed by that many bytes.
//
//   That is the whole format. The care is in what happens when the bytes are
//   wrong.
//
// EVERY BYTE HERE COMES FROM SOMEWHERE ELSE
//   A length says how many bytes follow. Believing one without checking there
//   are actually that many bytes is how a reader walks off the end of a buffer,
//   or is persuaded to allocate four gigabytes because a length arrived as
//   0xFFFFFFFF. §160 says treat remote input as untrusted, and a message parser
//   is where that rule earns its keep.
//
//   So every read checks first, and returns nothing rather than trapping. A
//   parser that can be crashed by its input is not a parser; it is a way for a
//   server to stop the application.
//
// WHY IT IS SEPARATE FROM EVERYTHING ELSE
//   It is pure. Bytes in, values out. No network, no state, no clock — so it can
//   be tested exhaustively against known byte sequences, which is exactly what
//   a format nobody can renegotiate deserves.
// =============================================================================

import Foundation

/// Builds the bytes of a message.
public struct SFTPWriter: Sendable {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    public mutating func writeByte(_ value: UInt8) { bytes.append(value) }

    public mutating func writeUInt32(_ value: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    public mutating func writeUInt64(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }

    /// A run of bytes, preceded by how many there are.
    public mutating func writeBytes(_ value: [UInt8]) {
        writeUInt32(UInt32(value.count))
        bytes.append(contentsOf: value)
    }

    public mutating func writeString(_ value: String) { writeBytes(Array(value.utf8)) }

    public mutating func writeFilename(_ value: SFTPFilename) { writeBytes(value.bytes) }

    /// Raw bytes with no length in front, for a payload whose length is already
    /// known from elsewhere.
    public mutating func writeRaw(_ value: [UInt8]) { bytes.append(contentsOf: value) }

    /// Wraps everything written so far as a complete message.
    public func framed(as kind: UInt8) -> [UInt8] {
        var out: [UInt8] = []
        // The length covers the kind byte and everything after it, but not
        // itself. Getting that off by one desynchronises the whole connection
        // and every message after it reads as nonsense.
        let length = UInt32(bytes.count + 1)
        out.append(UInt8(truncatingIfNeeded: length >> 24))
        out.append(UInt8(truncatingIfNeeded: length >> 16))
        out.append(UInt8(truncatingIfNeeded: length >> 8))
        out.append(UInt8(truncatingIfNeeded: length))
        out.append(kind)
        out.append(contentsOf: bytes)
        return out
    }
}

/// Reads the bytes of a message, refusing anything that does not add up.
public struct SFTPReader: Sendable {

    /// The largest single message we will accept.
    ///
    /// A server saying a message is four gigabytes long is either broken or
    /// trying to exhaust memory, and there is no legitimate SFTP message
    /// anywhere near this size — the largest is a block of file content, and the
    /// amount asked for is ours to choose.
    public static let mostBytesInOneMessage = 34_000_000     // a little over 32 MiB

    private let bytes: [UInt8]
    private var position: Int

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
        self.position = 0
    }

    public var bytesRemaining: Int { bytes.count - position }
    public var isFinished: Bool { position >= bytes.count }

    public mutating func readByte() -> UInt8? {
        guard position < bytes.count else { return nil }
        defer { position += 1 }
        return bytes[position]
    }

    public mutating func readUInt32() -> UInt32? {
        guard position + 4 <= bytes.count else { return nil }
        defer { position += 4 }
        return (UInt32(bytes[position]) << 24)
            | (UInt32(bytes[position + 1]) << 16)
            | (UInt32(bytes[position + 2]) << 8)
            | UInt32(bytes[position + 3])
    }

    public mutating func readUInt64() -> UInt64? {
        guard position + 8 <= bytes.count else { return nil }
        var value: UInt64 = 0
        for offset in 0..<8 { value = (value << 8) | UInt64(bytes[position + offset]) }
        position += 8
        return value
    }

    /// A run of bytes, whose length is read first.
    ///
    /// THE LENGTH IS CHECKED AGAINST WHAT IS ACTUALLY THERE before a single byte
    /// is taken. Trusting it is how a reader walks off the end of a buffer, or
    /// is talked into reserving four gigabytes.
    public mutating func readBytes() -> [UInt8]? {
        guard let length = readUInt32() else { return nil }
        guard length <= UInt32(Self.mostBytesInOneMessage) else {
            position = bytes.count      // this message cannot be trusted at all
            return nil
        }
        let count = Int(length)
        guard position + count <= bytes.count else {
            position = bytes.count
            return nil
        }
        defer { position += count }
        return Array(bytes[position..<(position + count)])
    }

    public mutating func readFilename() -> SFTPFilename? {
        readBytes().map { SFTPFilename(bytes: $0) }
    }

    /// Text, where the format genuinely promises readable text — an error
    /// message, a version string, the name of an extension.
    ///
    /// **Never for a filename.** A filename is bytes, and turning it into text
    /// loses the ones that will not convert.
    public mutating func readText() -> String? {
        guard let raw = readBytes() else { return nil }
        // Anything unreadable is replaced here on purpose: this is only ever a
        // message meant for a person, so a mangled character is a cosmetic
        // problem rather than a data one.
        return String(decoding: raw, as: UTF8.self)
    }

    /// Everything left, unread.
    public mutating func readRemainder() -> [UInt8] {
        defer { position = bytes.count }
        return Array(bytes[position...])
    }
}

/// Splits a stream of bytes into complete messages.
///
/// A connection hands over whatever arrived, which is rarely one whole message:
/// it can be half of one, or three and a bit. This holds the leftovers until
/// there is enough to make sense of.
public struct SFTPFramer: Sendable {
    private var waiting: [UInt8] = []
    /// How far into `waiting` the next message starts.
    ///
    /// AN INDEX RATHER THAN REMOVING FROM THE FRONT. Removing shifts every
    /// remaining byte along, so a batch of many small messages costs time
    /// proportional to the SQUARE of how many there are — a megabyte of the
    /// smallest legal messages would shift tens of gigabytes of bytes about.
    /// A server can send exactly that without breaking any rule.
    /// Cross-review R-010.
    private var start = 0

    public init() {}

    /// Adds what just arrived and hands back every complete message in it.
    ///
    /// Returns `nil` if the stream can no longer be trusted — a length so large
    /// it cannot be a real message. At that point there is no way to find where
    /// the next message starts, so the connection is finished rather than
    /// guessed at.
    public mutating func accept(_ arrived: [UInt8]) -> [(kind: UInt8, body: [UInt8])]? {
        waiting.append(contentsOf: arrived)
        var found: [(kind: UInt8, body: [UInt8])] = []

        while waiting.count - start >= 4 {
            let length = (UInt32(waiting[start]) << 24) | (UInt32(waiting[start + 1]) << 16)
                | (UInt32(waiting[start + 2]) << 8) | UInt32(waiting[start + 3])
            guard length >= 1, length <= UInt32(SFTPReader.mostBytesInOneMessage) else {
                // Either a message with no kind byte, or one absurdly large.
                // Nothing after this can be located, so the stream is done.
                return nil
            }
            let total = 4 + Int(length)
            guard waiting.count - start >= total else { break }     // not all here yet

            let kind = waiting[start + 4]
            let body = Array(waiting[(start + 5)..<(start + total)])
            found.append((kind, body))
            start += total
        }

        // Tidied up once at the end rather than after every message, and only
        // when there is something worth tidying — so the cost is proportional to
        // the bytes, not to the square of the number of messages.
        if start > 0 {
            if start == waiting.count {
                waiting.removeAll(keepingCapacity: true)
            } else if start > 65536 {
                waiting.removeFirst(start)
            } else {
                return found        // a small leftover; leave it where it is
            }
            start = 0
        }
        return found
    }

    /// How many bytes are held waiting for the rest of their message.
    public var bytesHeld: Int { waiting.count - start }
}
