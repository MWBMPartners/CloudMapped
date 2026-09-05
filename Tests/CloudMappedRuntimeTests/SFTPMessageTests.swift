// =============================================================================
// CloudMapped — SFTPMessageTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// The messages themselves. Again, the interesting cases are the ones where a
// server sends something wrong — because that is the case a real server will
// eventually produce, and the one nobody writes a test for.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime

final class SFTPMessageTests: XCTestCase {

    /// Builds a reply the way a server would, so the reader is tested against
    /// bytes rather than against another copy of itself.
    private func serverReply(kind: SFTPMessageKind, _ build: (inout SFTPWriter) -> Void) -> (UInt8, [UInt8]) {
        var writer = SFTPWriter()
        build(&writer)
        return (kind.rawValue, writer.bytes)
    }

    // MARK: - The handshake

    func testTheOpeningHandshakeAsksForVersionThree() {
        let bytes = SFTPRequest.initialise()
        XCTAssertEqual(bytes, [0, 0, 0, 5, 1, 0, 0, 0, 3])
    }

    func testTheServersVersionAndItsExtensionsAreRead() {
        let (kind, body) = serverReply(kind: .version) { writer in
            writer.writeUInt32(3)
            writer.writeString("posix-rename@openssh.com")
            writer.writeString("1")
            writer.writeString("hardlink@openssh.com")
            writer.writeString("1")
        }
        guard case let .version(version, extensions)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("the version reply could not be read")
        }
        XCTAssertEqual(version, 3)
        XCTAssertEqual(extensions.map(\.name),
                       ["posix-rename@openssh.com", "hardlink@openssh.com"])
    }

    // MARK: - Status replies

    /// "That is everything" is not a failure. Treating it as one turns every
    /// complete listing into a failed one, and every finished file read into an
    /// error.
    func testEndOfFileIsNotAFailure() {
        let (kind, body) = serverReply(kind: .status) { writer in
            writer.writeUInt32(7)
            writer.writeUInt32(SFTPStatusCode.endOfFile.rawValue)
            writer.writeString("")
            writer.writeString("")
        }
        guard case let .status(id, code, _, _)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("could not read the reply")
        }
        XCTAssertEqual(id, 7)
        XCTAssertTrue(code.meansThatIsEverything)
        XCTAssertFalse(code.isSuccess, "it is an ending, not a success")
    }

    /// Version 3 says the message and language always follow a status. Plenty of
    /// servers omit them, and that is not a malformed reply.
    func testAStatusWithoutItsMessageIsStillUnderstood() {
        let (kind, body) = serverReply(kind: .status) { writer in
            writer.writeUInt32(9)
            writer.writeUInt32(SFTPStatusCode.noSuchFile.rawValue)
        }
        guard case let .status(id, code, message, _)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("a status without its message was refused")
        }
        XCTAssertEqual(id, 9)
        XCTAssertEqual(code, .noSuchFile)
        XCTAssertEqual(message, "")
    }

    /// A server inventing a status code is far more likely than a corrupt
    /// message, and discarding an answer we do have would be worse than reading
    /// it as the draft's catch-all.
    func testAnUnrecognisedStatusCodeIsReadAsAPlainFailure() {
        let (kind, body) = serverReply(kind: .status) { writer in
            writer.writeUInt32(11)
            writer.writeUInt32(9999)
            writer.writeString("something the draft never mentioned")
            writer.writeString("en")
        }
        guard case let .status(_, code, message, _)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("an unrecognised code threw the whole reply away")
        }
        XCTAssertEqual(code, .failure)
        XCTAssertEqual(message, "something the draft never mentioned")
    }

    // MARK: - Attributes

    /// Every field is optional, and a flags word says which are present. Absence
    /// is not zero: reading a missing size as zero says a file is empty when
    /// nobody said so.
    func testAbsentAttributesAreAbsentRatherThanZero() {
        let (kind, body) = serverReply(kind: .attributes) { writer in
            writer.writeUInt32(3)
            SFTPAttributes(sizeInBytes: 4096).write(into: &writer)
        }
        guard case let .attributes(_, attributes)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("could not read the attributes")
        }
        XCTAssertEqual(attributes.sizeInBytes, 4096)
        XCTAssertNil(attributes.permissions, "a missing mode was read as zero")
        XCTAssertNil(attributes.lastModified)
        XCTAssertNil(attributes.isDirectory, "not knowing is different from 'no'")
    }

    func testEveryAttributeSurvivesAWriteAndRead() {
        let original = SFTPAttributes(
            sizeInBytes: 123_456_789_012, ownerID: 501, groupID: 20,
            permissions: 0o100644, lastAccessed: 1_700_000_000, lastModified: 1_700_000_001,
            extended: [(name: "x", value: "y")])
        var writer = SFTPWriter()
        original.write(into: &writer)
        var reader = SFTPReader(writer.bytes)
        XCTAssertEqual(SFTPAttributes.read(from: &reader), original)
    }

    /// The only way version 3 tells you what KIND of thing something is, is the
    /// top bits of the POSIX mode.
    func testWhatKindOfThingItIsComesFromTheMode() {
        XCTAssertEqual(SFTPAttributes(permissions: 0o040755).isDirectory, true)
        XCTAssertEqual(SFTPAttributes(permissions: 0o100644).isDirectory, false)
        XCTAssertEqual(SFTPAttributes(permissions: 0o100644).isRegularFile, true)
        XCTAssertEqual(SFTPAttributes(permissions: 0o120777).isSymbolicLink, true)
        XCTAssertEqual(SFTPAttributes(permissions: 0o100755).isExecutableByOwner, true)
        XCTAssertEqual(SFTPAttributes(permissions: 0o100644).isExecutableByOwner, false)
        // And not knowing stays not knowing.
        XCTAssertNil(SFTPAttributes().isDirectory)
        XCTAssertNil(SFTPAttributes().isSymbolicLink)
    }

    /// The owner-and-group pair and the two times each arrive together or not at
    /// all. A message claiming a pair and then stopping is malformed, and
    /// reading it as "the first value and then whatever comes next" is how a
    /// parser starts producing plausible nonsense.
    func testAttributesThatPromiseAPairAndDeliverOneAreRefused() {
        var writer = SFTPWriter()
        writer.writeUInt32(0x0000_0002)      // promises an owner and a group
        writer.writeUInt32(501)              // delivers only the owner
        var reader = SFTPReader(writer.bytes)
        XCTAssertNil(SFTPAttributes.read(from: &reader))

        var times = SFTPWriter()
        times.writeUInt32(0x0000_0008)       // promises two times
        times.writeUInt32(1_700_000_000)     // delivers one
        var timesReader = SFTPReader(times.bytes)
        XCTAssertNil(SFTPAttributes.read(from: &timesReader))
    }

    /// A count is a promise about what follows, and a server can promise
    /// anything.
    func testAnAbsurdNumberOfExtraAttributesIsRefusedRatherThanLoopedOver() {
        var writer = SFTPWriter()
        writer.writeUInt32(0x8000_0000)
        writer.writeUInt32(0xFFFF_FFFF)      // four billion pairs, allegedly
        var reader = SFTPReader(writer.bytes)
        XCTAssertNil(SFTPAttributes.read(from: &reader))
    }

    // MARK: - Directory listings

    func testADirectoryListingIsReadInOrder() {
        let (kind, body) = serverReply(kind: .names) { writer in
            writer.writeUInt32(5)
            writer.writeUInt32(2)
            writer.writeFilename(SFTPFilename("report.txt"))
            writer.writeString("-rw-r--r-- 1 me me 42 Jan 1 12:00 report.txt")
            SFTPAttributes(sizeInBytes: 42, permissions: 0o100644).write(into: &writer)
            writer.writeFilename(SFTPFilename("holiday"))
            writer.writeString("drwxr-xr-x 2 me me 64 Jan 1 12:00 holiday")
            SFTPAttributes(permissions: 0o040755).write(into: &writer)
        }
        guard case let .names(id, entries)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("the listing could not be read")
        }
        XCTAssertEqual(id, 5)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].filename.displayName, "report.txt")
        XCTAssertEqual(entries[0].attributes.sizeInBytes, 42)
        XCTAssertEqual(entries[1].attributes.isDirectory, true)
    }

    /// A listing that ran out part-way is NOT a shorter listing. Returning what
    /// was read would silently hide the rest, and a sync acting on that could
    /// decide files had been deleted.
    func testAListingThatRunsOutPartWayIsRefusedRatherThanShortened() {
        var writer = SFTPWriter()
        writer.writeUInt32(5)
        writer.writeUInt32(3)                // promises three
        writer.writeFilename(SFTPFilename("first.txt"))
        writer.writeString("first")
        SFTPAttributes(sizeInBytes: 1).write(into: &writer)
        // and then stops

        XCTAssertNil(SFTPResponseReader.read(kind: SFTPMessageKind.names.rawValue,
                                             body: writer.bytes),
                     "a listing that stopped part-way was accepted as complete")
    }

    func testAnAbsurdNumberOfEntriesIsRefused() {
        var writer = SFTPWriter()
        writer.writeUInt32(5)
        writer.writeUInt32(0xFFFF_FFFF)
        XCTAssertNil(SFTPResponseReader.read(kind: SFTPMessageKind.names.rawValue,
                                             body: writer.bytes))
    }

    /// A filename in a listing that is not readable text must survive exactly,
    /// because the listing is also how the file is found again.
    func testAnUnreadableFilenameSurvivesAListing() {
        let awkward: [UInt8] = [0xFF, 0xFE, 0x41]
        let (kind, body) = serverReply(kind: .names) { writer in
            writer.writeUInt32(1)
            writer.writeUInt32(1)
            writer.writeFilename(SFTPFilename(bytes: awkward))
            writer.writeString("?")
            SFTPAttributes(sizeInBytes: 7).write(into: &writer)
        }
        guard case let .names(_, entries)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("could not read the listing")
        }
        XCTAssertEqual(entries.first?.filename.bytes, awkward)
    }

    // MARK: - Reading and writing file content

    func testReadingAsksFromAPosition() {
        let bytes = SFTPRequest.read(id: 3, handle: [0xAA, 0xBB], offset: 1_000_000, length: 32768)
        var reader = SFTPReader(Array(bytes.dropFirst(5)))
        XCTAssertEqual(reader.readUInt32(), 3)
        XCTAssertEqual(reader.readBytes(), [0xAA, 0xBB])
        XCTAssertEqual(reader.readUInt64(), 1_000_000)
        XCTAssertEqual(reader.readUInt32(), 32768)
        XCTAssertEqual(bytes[4], SFTPMessageKind.read.rawValue)
    }

    /// Writing at a position is what makes carrying on from where a transfer
    /// stopped natural here, rather than something bolted on.
    func testWritingGoesToAPosition() {
        let payload: [UInt8] = [1, 2, 3, 4]
        let bytes = SFTPRequest.write(id: 4, handle: [0xCC], offset: 4096, bytes: payload)
        var reader = SFTPReader(Array(bytes.dropFirst(5)))
        XCTAssertEqual(reader.readUInt32(), 4)
        XCTAssertEqual(reader.readBytes(), [0xCC])
        XCTAssertEqual(reader.readUInt64(), 4096)
        XCTAssertEqual(reader.readBytes(), payload)
    }

    func testContentComesBackExactly() {
        let payload: [UInt8] = (0..<255).map { UInt8($0) }
        let (kind, body) = serverReply(kind: .data) { writer in
            writer.writeUInt32(8)
            writer.writeBytes(payload)
        }
        guard case let .data(id, bytes)? =
                SFTPResponseReader.read(kind: kind, body: body) else {
            return XCTFail("could not read the content")
        }
        XCTAssertEqual(id, 8)
        XCTAssertEqual(bytes, payload)
    }

    // MARK: - Opening files

    /// Creating a file without saying "fail if it is already there" quietly
    /// replaces whatever was there. That flag is what makes a create safe.
    func testTheFlagThatMakesACreateSafeIsDistinct() {
        let careless: SFTPOpenFlags = [.write, .create, .truncate]
        let careful: SFTPOpenFlags = [.write, .create, .failIfItAlreadyExists]
        XCTAssertFalse(careless.contains(.failIfItAlreadyExists))
        XCTAssertTrue(careful.contains(.failIfItAlreadyExists))
        XCTAssertNotEqual(careless.rawValue, careful.rawValue)
    }

    func testOpeningAFileCarriesItsFlagsAndAttributes() {
        let bytes = SFTPRequest.openFile(
            id: 2, path: SFTPFilename("/home/me/report.txt"),
            flags: [.write, .create, .failIfItAlreadyExists],
            attributes: SFTPAttributes(permissions: 0o644))
        var reader = SFTPReader(Array(bytes.dropFirst(5)))
        XCTAssertEqual(reader.readUInt32(), 2)
        XCTAssertEqual(reader.readFilename()?.displayName, "/home/me/report.txt")
        XCTAssertEqual(reader.readUInt32(), SFTPOpenFlags([.write, .create,
                                                           .failIfItAlreadyExists]).rawValue)
        XCTAssertEqual(SFTPAttributes.read(from: &reader)?.permissions, 0o644)
    }

    // MARK: - Renaming

    /// The two ways of asking a server to rename something are different
    /// messages, and which one is available decides a real product behaviour.
    func testTheTwoWaysOfRenamingAreDifferentMessages() {
        let plain = SFTPRequest.rename(id: 1, from: SFTPFilename("a"), to: SFTPFilename("b"))
        let replacing = SFTPRequest.renameReplacingOpenSSH(
            id: 1, from: SFTPFilename("a"), to: SFTPFilename("b"))

        XCTAssertEqual(plain[4], SFTPMessageKind.rename.rawValue)
        XCTAssertEqual(replacing[4], SFTPMessageKind.extended.rawValue)

        var reader = SFTPReader(Array(replacing.dropFirst(5)))
        XCTAssertEqual(reader.readUInt32(), 1)
        XCTAssertEqual(reader.readText(), "posix-rename@openssh.com",
                       "the extended rename must name the extension it is using")
    }

    /// Asking about a path without following a shortcut is a different message
    /// from asking and following. Using the wrong one means a shortcut is
    /// reported as whatever it points at — and following one out of the area the
    /// user asked about is exactly what §75 forbids.
    func testAskingWithoutFollowingAShortcutIsADifferentMessage() {
        let following = SFTPRequest.statFollowingLinks(id: 1, path: SFTPFilename("x"))
        let notFollowing = SFTPRequest.statWithoutFollowingLinks(id: 1, path: SFTPFilename("x"))
        XCTAssertEqual(following[4], SFTPMessageKind.statByPath.rawValue)
        XCTAssertEqual(notFollowing[4], SFTPMessageKind.statByPathFollowingLinks.rawValue)
        XCTAssertNotEqual(following[4], notFollowing[4])
    }

    // MARK: - Rubbish in

    /// A request kind arriving from a server, or something not in the draft at
    /// all, must be refused rather than half-understood.
    func testAMessageKindThatMakesNoSenseIsRefused() {
        XCTAssertNil(SFTPResponseReader.read(kind: 250, body: [1, 2, 3]))
        XCTAssertNil(SFTPResponseReader.read(kind: SFTPMessageKind.read.rawValue, body: [1, 2, 3]))
        XCTAssertNil(SFTPResponseReader.read(kind: SFTPMessageKind.status.rawValue, body: []))
    }

    /// Every truncation of every reply, refused rather than half-read. This is
    /// the case a real connection produces and nobody writes a test for.
    func testEveryTruncationOfEveryReplyIsRefusedRatherThanHalfRead() {
        var listing = SFTPWriter()
        listing.writeUInt32(1)
        listing.writeUInt32(1)
        listing.writeFilename(SFTPFilename("a.txt"))
        listing.writeString("a")
        SFTPAttributes(sizeInBytes: 1, permissions: 0o100644).write(into: &listing)

        let replies: [(SFTPMessageKind, [UInt8])] = [
            (.names, listing.bytes),
            (.handle, { var w = SFTPWriter(); w.writeUInt32(1); w.writeBytes([1, 2, 3]); return w.bytes }()),
            (.data, { var w = SFTPWriter(); w.writeUInt32(1); w.writeBytes([9, 9]); return w.bytes }()),
            (.attributes, { var w = SFTPWriter(); w.writeUInt32(1)
                            SFTPAttributes(sizeInBytes: 5, permissions: 0o644).write(into: &w)
                            return w.bytes }()),
        ]

        for (kind, complete) in replies {
            for cut in 0..<complete.count {
                // Must not crash, and must not invent the missing part.
                let partial = SFTPResponseReader.read(kind: kind.rawValue,
                                                      body: Array(complete.prefix(cut)))
                XCTAssertNil(partial, "\(kind) cut at \(cut) produced a value anyway")
            }
            XCTAssertNotNil(SFTPResponseReader.read(kind: kind.rawValue, body: complete),
                            "\(kind) could not be read even when complete")
        }
    }
}
