// =============================================================================
// CloudMapped — SFTPWireTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// A wire format nobody can renegotiate deserves exhaustive testing, and this one
// is pure — bytes in, values out — so there is no excuse for anything less.
//
// The tests that matter most are the ones where the bytes are WRONG. Every byte
// here comes from a server, and a parser that can be crashed or misled by its
// input is a way for a server to stop the application or, worse, make it act on
// something that was never sent.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime

final class SFTPWireTests: XCTestCase {

    // MARK: - The shape of a message

    /// A message is a four-byte length, then a one-byte kind, then the message.
    /// The length covers the kind and everything after it, and NOT itself —
    /// getting that off by one desynchronises the connection and every message
    /// after it reads as nonsense.
    func testAMessageIsLengthThenKindThenTheRest() {
        var writer = SFTPWriter()
        writer.writeUInt32(0x01020304)
        let framed = writer.framed(as: 42)

        XCTAssertEqual(framed, [0, 0, 0, 5, 42, 1, 2, 3, 4])
        let statedLength = (UInt32(framed[0]) << 24) | (UInt32(framed[1]) << 16)
            | (UInt32(framed[2]) << 8) | UInt32(framed[3])
        XCTAssertEqual(Int(statedLength), framed.count - 4,
                       "the stated length must cover everything after itself")
    }

    func testNumbersAreWrittenMostSignificantByteFirst() {
        var writer = SFTPWriter()
        writer.writeUInt32(0xDEADBEEF)
        writer.writeUInt64(0x0102030405060708)
        XCTAssertEqual(writer.bytes,
                       [0xDE, 0xAD, 0xBE, 0xEF, 1, 2, 3, 4, 5, 6, 7, 8])
    }

    func testEveryNumberSurvivesAWriteAndRead() {
        for value: UInt32 in [0, 1, 255, 256, 65535, 0x7FFF_FFFF, 0xFFFF_FFFF] {
            var writer = SFTPWriter()
            writer.writeUInt32(value)
            var reader = SFTPReader(writer.bytes)
            XCTAssertEqual(reader.readUInt32(), value)
        }
        for value: UInt64 in [0, 1, 0xFFFF_FFFF, 0x1_0000_0000, UInt64.max] {
            var writer = SFTPWriter()
            writer.writeUInt64(value)
            var reader = SFTPReader(writer.bytes)
            XCTAssertEqual(reader.readUInt64(), value)
        }
    }

    // MARK: - When the bytes are wrong

    /// A length says how many bytes follow. Believing one without checking is
    /// how a reader walks off the end of a buffer.
    func testALengthLongerThanWhatIsThereIsRefused() {
        // Claims eight bytes and provides two.
        var reader = SFTPReader([0, 0, 0, 8, 1, 2])
        XCTAssertNil(reader.readBytes(), "a length longer than the message was believed")
    }

    /// A server saying a message is four gigabytes long is either broken or
    /// trying to exhaust memory. There is no legitimate SFTP message near it.
    func testAnAbsurdLengthIsRefusedRatherThanReserved() {
        var reader = SFTPReader([0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3])
        XCTAssertNil(reader.readBytes())
    }

    func testReadingPastTheEndReturnsNothingRatherThanCrashing() {
        var reader = SFTPReader([1, 2, 3])
        XCTAssertNil(reader.readUInt32(), "only three bytes; a four-byte number was produced")
        XCTAssertNil(reader.readUInt64())

        var empty = SFTPReader([])
        XCTAssertNil(empty.readByte())
        XCTAssertNil(empty.readUInt32())
        XCTAssertNil(empty.readBytes())
        XCTAssertTrue(empty.isFinished)
    }

    /// The nastiest input is the one that is ALMOST right. Every prefix of a
    /// valid message must be refused rather than half-read.
    func testEveryTruncationOfAValidMessageIsRefused() {
        var writer = SFTPWriter()
        writer.writeUInt32(7)
        writer.writeBytes(Array("hello".utf8))
        writer.writeUInt64(99)
        let complete = writer.bytes

        for cut in 0..<complete.count {
            var reader = SFTPReader(Array(complete.prefix(cut)))
            // Whatever it manages to read, it must not crash and must not
            // invent the parts that are missing.
            let first = reader.readUInt32()
            let second = reader.readBytes()
            let third = reader.readUInt64()
            if cut < 4 { XCTAssertNil(first, "cut at \(cut)") }
            if cut < 13 { XCTAssertNil(second, "cut at \(cut)") }
            if cut < 21 { XCTAssertNil(third, "cut at \(cut)") }
        }
    }

    // MARK: - Splitting a stream into messages

    /// A connection hands over whatever arrived, which is rarely one whole
    /// message.
    func testMessagesAreFoundHoweverTheBytesArrive() {
        var first = SFTPWriter(); first.writeUInt32(1)
        var second = SFTPWriter(); second.writeUInt32(2)
        let stream = first.framed(as: 10) + second.framed(as: 20)

        // All at once.
        var framer = SFTPFramer()
        let allAtOnce = framer.accept(stream)
        XCTAssertEqual(allAtOnce?.count, 2)
        XCTAssertEqual(allAtOnce?[0].kind, 10)
        XCTAssertEqual(allAtOnce?[1].kind, 20)

        // One byte at a time — the worst case a real connection produces.
        var slow = SFTPFramer()
        var found: [(kind: UInt8, body: [UInt8])] = []
        for byte in stream {
            guard let more = slow.accept([byte]) else { return XCTFail("the stream was refused") }
            found.append(contentsOf: more)
        }
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.map(\.kind), [10, 20])
        XCTAssertEqual(slow.bytesHeld, 0, "bytes were left over after two complete messages")
    }

    /// A length that cannot be real means there is no way to find where the next
    /// message starts. Guessing would produce nonsense that looks like data.
    func testAnUnbelievableLengthEndsTheStreamRatherThanGuessing() {
        var framer = SFTPFramer()
        XCTAssertNil(framer.accept([0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3]))
    }

    /// A length of zero leaves no room for the kind byte, so it cannot be a
    /// real message.
    func testALengthOfZeroIsRefused() {
        var framer = SFTPFramer()
        XCTAssertNil(framer.accept([0, 0, 0, 0]))
    }

    func testPartOfAMessageIsHeldUntilTheRestArrives() {
        var writer = SFTPWriter(); writer.writeUInt32(1)
        let message = writer.framed(as: 5)

        var framer = SFTPFramer()
        XCTAssertEqual(framer.accept(Array(message.dropLast(2)))?.count, 0)
        XCTAssertGreaterThan(framer.bytesHeld, 0)
        XCTAssertEqual(framer.accept(Array(message.suffix(2)))?.count, 1)
    }

    // MARK: - Filenames are bytes

    /// SFTP version 3 says nothing about how filenames are encoded, and servers
    /// took full advantage. A name that is not readable text must survive
    /// exactly, because the name is also the address.
    func testAFilenameThatIsNotReadableTextSurvivesExactly() {
        // Valid as a filename on a Unix machine, not valid as readable text.
        let awkward: [UInt8] = [0xFF, 0xFE, 0x41, 0x80, 0x42]
        let name = SFTPFilename(bytes: awkward)

        XCTAssertFalse(name.isOrdinaryText)
        var writer = SFTPWriter()
        writer.writeFilename(name)
        var reader = SFTPReader(writer.bytes)
        XCTAssertEqual(reader.readFilename()?.bytes, awkward,
                       "a filename was mangled by being written and read back")
    }

    /// Two different unreadable names must look different. The usual replacement
    /// symbol makes them identical — so one file disappears from a listing, and
    /// an instruction meant for one could be carried out on the other.
    func testTwoDifferentUnreadableNamesDoNotCollide() {
        let first = SFTPFilename(bytes: [0xFF, 0x01])
        let second = SFTPFilename(bytes: [0xFF, 0x02])
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first.displayName, second.displayName)
        XCTAssertNotEqual(first.addressableForm, second.addressableForm)
    }

    /// CloudMapped identifies a file by a string, so a name that is not readable
    /// text still has to travel through one without losing a byte.
    func testAnyNameSurvivesTheRoundTripThroughAString() {
        let names: [[UInt8]] = [
            Array("ordinary.txt".utf8),
            Array("café-\u{0301}.txt".utf8),
            Array("日本語 🗂️.txt".utf8),
            [0xFF, 0xFE, 0x00, 0x41],
            [0x80],
            Array("a b+c&d=e.txt".utf8),
            [],
        ]
        for bytes in names {
            let original = SFTPFilename(bytes: bytes)
            let carried = original.addressableForm
            let back = SFTPFilename(addressableForm: carried)
            XCTAssertEqual(back?.bytes, bytes, "lost bytes carrying \(original.displayName)")
        }
    }

    /// Readable names must pass through untouched, so the common case stays
    /// legible in a database and in a log.
    func testOrdinaryNamesAreNotEscapedForNoReason() {
        XCTAssertEqual(SFTPFilename("holiday photo.jpg").addressableForm, "holiday photo.jpg")
        XCTAssertEqual(SFTPFilename("日本語.txt").addressableForm, "日本語.txt")
    }

    /// §160: a remote filename is untrusted. A server can return `..`, an
    /// absolute path, or a name with a separator in it — and any of those turns
    /// "put this where the user chose" into "put this wherever I say".
    func testANameThatWouldEscapeTheFolderIsRefused() {
        for dangerous in ["..", ".", "../etc/passwd", "a/b", "/absolute", ""] {
            XCTAssertFalse(SFTPFilename(dangerous).isSafeAsASingleName,
                           "\"\(dangerous)\" was accepted as an ordinary name")
        }
        XCTAssertFalse(SFTPFilename(bytes: [0x61, 0x00, 0x62]).isSafeAsASingleName,
                       "a name with a zero byte was accepted")
        for fine in ["report.txt", "café.txt", "a b.txt", "...", ".hidden"] {
            XCTAssertTrue(SFTPFilename(fine).isSafeAsASingleName,
                          "\"\(fine)\" is a perfectly ordinary name and was refused")
        }
    }
}
