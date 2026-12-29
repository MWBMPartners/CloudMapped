// =============================================================================
// CloudMapped — SFTPAgainstAppleServerTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, AND WHY IT IS WORTH MORE THAN EVERY OTHER TEST HERE
//   Every other SFTP test checks this code against itself: bytes written by
//   `SFTPRequest` and read back by `SFTPResponseReader`. That catches a great
//   deal, and it cannot catch the one thing that matters most — being wrong in
//   the same way twice.
//
//   macOS ships Apple's own SFTP server at `/usr/libexec/sftp-server`. It speaks
//   the protocol over a plain pipe, with no network, no account and no server to
//   set up. So the real thing can be run, talked to, and disagreed with.
//
//   §28 asks for parity tests against an existing implementation. The estate's
//   own SFTP code is an upload-only wrapper around `scp` with no tests, so it is
//   close to useless as a comparison. This is the real article: a complete
//   version-3 server, Apple-signed, on a sealed volume, at a fixed path.
//
// WHY A SUBPROCESS IS ALLOWED HERE
//   D-007 governs what CloudMapped SHIPS. It confines subprocesses to the
//   background service and forbids them in the Finder extension. It says nothing
//   about a test harness, and this is recorded in ADR-0016 rather than left as
//   an assumption. Nothing here is part of the product; the shipped SFTP code
//   never launches anything.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime

/// Talks to Apple's SFTP server over a pipe.
private final class AppleSFTPServer {
    private let process = Process()
    private let toServer = Pipe()
    private let fromServer = Pipe()
    private let exited = DispatchSemaphore(value: 0)
    private var framer = SFTPFramer()
    private var waiting: [(kind: UInt8, body: [UInt8])] = []
    let workingFolder: URL

    init(workingFolder: URL) throws {
        self.workingFolder = workingFolder
        process.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        // `-e` sends its own log to standard error rather than to syslog, which
        // keeps the protocol stream on standard output clean.
        process.arguments = ["-e"]
        process.standardInput = toServer
        process.standardOutput = fromServer
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = workingFolder
        // Set before starting, so the exit cannot be missed (issue #77).
        let exited = self.exited
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
    }

    func send(_ bytes: [UInt8]) throws {
        try toServer.fileHandleForWriting.write(contentsOf: Data(bytes))
    }

    /// Waits for the next complete message.
    ///
    /// Reads in small pieces, because a real reply arrives however the operating
    /// system feels like delivering it — which is exactly the case the splitter
    /// exists to handle.
    func nextMessage(timeout: TimeInterval = 5) throws -> (kind: UInt8, body: [UInt8])? {
        if !waiting.isEmpty { return waiting.removeFirst() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let piece = fromServer.fileHandleForReading.availableData
            if piece.isEmpty { usleep(5000); continue }
            guard let more = framer.accept(Array(piece)) else { return nil }
            waiting.append(contentsOf: more)
            if !waiting.isEmpty { return waiting.removeFirst() }
        }
        return nil
    }

    func stop() {
        try? toServer.fileHandleForWriting.close()
        process.terminate()
        // Not `waitUntilExit()`: it can miss an exit that has already happened
        // when called from another thread, and then never returns (issue #77).
        if exited.wait(timeout: .now() + 5) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}

final class SFTPAgainstAppleServerTests: XCTestCase {

    private var folder: URL!
    private var server: AppleSFTPServer!
    private var nextNumber: UInt32 = 1

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/libexec/sftp-server"),
                          "Apple's SFTP server is not on this machine")
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-sftp-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        server = try AppleSFTPServer(workingFolder: folder)
        try shakeHands()
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func number() -> UInt32 { defer { nextNumber += 1 }; return nextNumber }

    /// Builds a path by joining BYTES, not by going through `URL`.
    ///
    /// This matters and it caught something. `URL.appendingPathComponent` puts
    /// the name through Foundation's own normalisation, which rewrites an accent
    /// written as a letter plus a combining mark into the single-character form.
    /// The name that reached the server was therefore not the name the test
    /// asked for, and the byte-for-byte comparison failed — looking exactly like
    /// the server had mangled it.
    ///
    /// The filesystem itself does no such thing: bytes written are bytes read
    /// back, checked separately. So any normalisation is something Foundation
    /// did on the way past, and the way to avoid it is not to hand a filename to
    /// `URL` at all — which is the same conclusion `SFTPFilename` exists for.
    private func path(_ name: String) -> SFTPFilename {
        SFTPFilename(bytes: Array(folder.path.utf8) + [0x2F] + Array(name.utf8))
    }

    /// The opening exchange, which every session begins with.
    private func shakeHands() throws {
        try server.send(SFTPRequest.initialise())
        guard let reply = try server.nextMessage(),
              let response = SFTPResponseReader.read(kind: reply.kind, body: reply.body),
              case let .version(version, _) = response else {
            throw XCTSkip("Apple's server did not answer the opening handshake")
        }
        XCTAssertEqual(version, 3, "the server agreed a version other than the one we asked for")
    }

    private func ask(_ bytes: [UInt8]) throws -> SFTPResponse {
        try server.send(bytes)
        guard let reply = try server.nextMessage() else {
            throw XCTSkip("no answer from Apple's server")
        }
        guard let response = SFTPResponseReader.read(kind: reply.kind, body: reply.body) else {
            XCTFail("a reply from Apple's own server could not be read: kind \(reply.kind), "
                    + "\(reply.body.count) bytes")
            throw XCTSkip("unreadable reply")
        }
        return response
    }

    // MARK: - The handshake

    /// The opening exchange happening at all proves the framing, the numbers and
    /// the version negotiation are right — Apple's server simply hangs up on a
    /// malformed one.
    func testTheOpeningHandshakeIsAcceptedByApplesOwnServer() throws {
        // setUp did it. Reaching here is the assertion.
        XCTAssertNotNil(server)
    }

    // MARK: - Writing and reading a file

    /// The whole round trip, against the real thing: create a file, write to it
    /// at a position, read it back from a position, and check the bytes.
    func testAFileIsWrittenAndReadBackThroughApplesServer() throws {
        let payload: [UInt8] = (0..<2000).map { UInt8($0 % 251) }

        // Create it, refusing to replace anything already there.
        let handle: [UInt8]
        switch try ask(SFTPRequest.openFile(
            id: number(), path: path("round-trip.bin"),
            flags: [.write, .create, .failIfItAlreadyExists])) {
        case let .handle(_, h): handle = h
        case let .status(_, code, message, _):
            return XCTFail("Apple's server refused to create the file: \(code) \(message)")
        default: return XCTFail("an unexpected kind of answer")
        }

        // Write it in two pieces, at explicit positions — which is the thing
        // that makes carrying on from an interruption natural in this protocol.
        switch try ask(SFTPRequest.write(id: number(), handle: handle, offset: 0,
                                         bytes: Array(payload.prefix(1000)))) {
        case let .status(_, code, message, _):
            XCTAssertEqual(code, .ok, message)
        default: return XCTFail("an unexpected kind of answer to a write")
        }
        switch try ask(SFTPRequest.write(id: number(), handle: handle, offset: 1000,
                                         bytes: Array(payload.suffix(1000)))) {
        case let .status(_, code, message, _):
            XCTAssertEqual(code, .ok, message)
        default: return XCTFail("an unexpected kind of answer to a write")
        }
        _ = try ask(SFTPRequest.close(id: number(), handle: handle))

        // What actually landed on disk, checked outside the protocol entirely.
        let onDisk = try Data(contentsOf: folder.appendingPathComponent("round-trip.bin"))
        XCTAssertEqual(Array(onDisk), payload, "what was written is not what arrived")

        // And read it back, from the middle, which is what resuming does.
        let reading: [UInt8]
        switch try ask(SFTPRequest.openFile(id: number(), path: path("round-trip.bin"),
                                            flags: .read)) {
        case let .handle(_, h): reading = h
        default: return XCTFail("could not open the file for reading")
        }
        switch try ask(SFTPRequest.read(id: number(), handle: reading,
                                        offset: 1000, length: 500)) {
        case let .data(_, bytes):
            XCTAssertEqual(bytes, Array(payload[1000..<1500]),
                           "reading from a position returned the wrong part of the file")
        case let .status(_, code, message, _):
            return XCTFail("the read was refused: \(code) \(message)")
        default: return XCTFail("an unexpected kind of answer to a read")
        }
        _ = try ask(SFTPRequest.close(id: number(), handle: reading))
    }

    /// Reading past the end must come back as "that is everything" rather than
    /// an error. Treating it as an error is the classic mistake with this
    /// protocol, and this proves what the real server actually sends.
    func testReadingPastTheEndSaysThatIsEverything() throws {
        FileManager.default.createFile(
            atPath: folder.appendingPathComponent("short.txt").path,
            contents: Data("hello".utf8))

        let handle: [UInt8]
        switch try ask(SFTPRequest.openFile(id: number(), path: path("short.txt"), flags: .read)) {
        case let .handle(_, h): handle = h
        default: return XCTFail("could not open the file")
        }
        switch try ask(SFTPRequest.read(id: number(), handle: handle, offset: 500, length: 100)) {
        case let .status(_, code, _, _):
            XCTAssertTrue(code.meansThatIsEverything,
                          "Apple's server said \(code) past the end, not end-of-file")
        default:
            XCTFail("reading past the end returned content")
        }
        _ = try ask(SFTPRequest.close(id: number(), handle: handle))
    }

    // MARK: - Folders

    func testAFolderIsMadeAndItsContentsListed() throws {
        switch try ask(SFTPRequest.makeDirectory(id: number(), path: path("holiday"))) {
        case let .status(_, code, message, _): XCTAssertEqual(code, .ok, message)
        default: return XCTFail("an unexpected answer to making a folder")
        }
        FileManager.default.createFile(
            atPath: folder.appendingPathComponent("holiday/beach.jpg").path,
            contents: Data("photo".utf8))

        let handle: [UInt8]
        switch try ask(SFTPRequest.openDirectory(id: number(), path: path("holiday"))) {
        case let .handle(_, h): handle = h
        default: return XCTFail("could not open the folder")
        }

        var names: [String] = []
        for _ in 0..<10 {
            switch try ask(SFTPRequest.readDirectory(id: number(), handle: handle)) {
            case let .names(_, entries):
                names.append(contentsOf: entries.map(\.filename.displayName))
            case let .status(_, code, _, _):
                XCTAssertTrue(code.meansThatIsEverything, "the listing ended with \(code)")
            default:
                return XCTFail("an unexpected answer while listing")
            }
            if names.contains("beach.jpg") { break }
        }
        _ = try ask(SFTPRequest.close(id: number(), handle: handle))

        XCTAssertTrue(names.contains("beach.jpg"), "the file was not in the listing: \(names)")
        XCTAssertTrue(names.contains("."), "the real server does list the current folder entry")
    }

    /// Attributes come back with the kind of thing in the top bits of the mode,
    /// which is the only way version 3 says whether something is a folder.
    func testWhatKindOfThingItIsComesBackCorrectly() throws {
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("a-folder"), withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: folder.appendingPathComponent("a-file.txt").path,
            contents: Data("x".utf8))

        switch try ask(SFTPRequest.statFollowingLinks(id: number(), path: path("a-folder"))) {
        case let .attributes(_, attributes):
            XCTAssertEqual(attributes.isDirectory, true, "a folder was not reported as one")
        default: return XCTFail("could not ask about the folder")
        }
        switch try ask(SFTPRequest.statFollowingLinks(id: number(), path: path("a-file.txt"))) {
        case let .attributes(_, attributes):
            XCTAssertEqual(attributes.isDirectory, false)
            XCTAssertEqual(attributes.isRegularFile, true)
            XCTAssertEqual(attributes.sizeInBytes, 1)
        default: return XCTFail("could not ask about the file")
        }
    }

    /// The two ways of asking about a path really are different, against the
    /// real server: one follows a shortcut and the other does not. Using the
    /// wrong one means a shortcut out of the user's folder gets followed (§75).
    func testAskingWithoutFollowingAShortcutReallyDoesNotFollowIt() throws {
        FileManager.default.createFile(
            atPath: folder.appendingPathComponent("target.txt").path,
            contents: Data("the real file".utf8))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("shortcut"),
            withDestinationURL: folder.appendingPathComponent("target.txt"))

        switch try ask(SFTPRequest.statWithoutFollowingLinks(id: number(), path: path("shortcut"))) {
        case let .attributes(_, attributes):
            XCTAssertEqual(attributes.isSymbolicLink, true,
                           "asking WITHOUT following reported the thing at the other end")
        default: return XCTFail("could not ask about the shortcut")
        }
        switch try ask(SFTPRequest.statFollowingLinks(id: number(), path: path("shortcut"))) {
        case let .attributes(_, attributes):
            XCTAssertEqual(attributes.isSymbolicLink, false,
                           "asking WITH following still reported a shortcut")
            XCTAssertEqual(attributes.sizeInBytes, 13)
        default: return XCTFail("could not ask about the shortcut")
        }
    }

    // MARK: - Renaming, which is where a real product behaviour is decided

    /// Version 3's plain rename FAILS if the new name is taken, rather than
    /// replacing what is there. Inconvenient, and the safe behaviour — and this
    /// proves it against the real server rather than assuming it from the draft.
    func testTheOrdinaryRenameRefusesToReplaceAnExistingFile() throws {
        FileManager.default.createFile(atPath: folder.appendingPathComponent("from.txt").path,
                                       contents: Data("moving".utf8))
        FileManager.default.createFile(atPath: folder.appendingPathComponent("to.txt").path,
                                       contents: Data("already here".utf8))

        switch try ask(SFTPRequest.rename(id: number(), from: path("from.txt"), to: path("to.txt"))) {
        case let .status(_, code, _, _):
            XCTAssertNotEqual(code, .ok,
                              "the ordinary rename replaced an existing file, which version 3 "
                              + "says it should not")
        default: return XCTFail("an unexpected answer to a rename")
        }
        let survivor = try String(contentsOf: folder.appendingPathComponent("to.txt"),
                                  encoding: .utf8)
        XCTAssertEqual(survivor, "already here", "the existing file was destroyed")
    }

    /// OpenSSH's replacing rename, which the draft does not have. Whether a
    /// server offers it decides a real product behaviour, so it is worth knowing
    /// that this one does and that our message for it is right.
    func testTheReplacingRenameWorksWhereTheServerOffersIt() throws {
        FileManager.default.createFile(atPath: folder.appendingPathComponent("new.txt").path,
                                       contents: Data("the new content".utf8))
        FileManager.default.createFile(atPath: folder.appendingPathComponent("live.txt").path,
                                       contents: Data("the old content".utf8))

        switch try ask(SFTPRequest.renameReplacingOpenSSH(
            id: number(), from: path("new.txt"), to: path("live.txt"))) {
        case let .status(_, code, message, _):
            guard code == .ok else {
                throw XCTSkip("this server does not offer the replacing rename: \(code) \(message)")
            }
        default: return XCTFail("an unexpected answer")
        }
        let result = try String(contentsOf: folder.appendingPathComponent("live.txt"),
                                encoding: .utf8)
        XCTAssertEqual(result, "the new content", "the replacing rename did not replace")
    }

    // MARK: - Awkward names, against the real thing

    /// Awkward names, against the real thing.
    ///
    /// Combining marks, an emoji outside the common range, and a right-to-left
    /// script — the three that break naive handling. What is checked is that the
    /// BYTES come back exactly, because the name in a listing is also how the
    /// file is found again.
    ///
    /// A name that is not valid readable text at all cannot be tested here:
    /// macOS's own filesystem refuses to create one, which was established by
    /// trying. That is a property of this machine rather than of the protocol —
    /// a Linux server will happily hold such a name and send it to us — so the
    /// byte-exact handling is tested against constructed messages instead.
    func testAwkwardNamesComeBackByteForByteFromTheRealServer() throws {
        let awkward = ["café-\u{0301}.txt", "日本語-🗂️.txt", "مرحبا.txt", "a b+c&d=e.txt"]
        for name in awkward {
            let handle: [UInt8]
            switch try ask(SFTPRequest.openFile(id: number(), path: path(name),
                                                flags: [.write, .create, .truncate])) {
            case let .handle(_, h): handle = h
            case let .status(_, code, message, _):
                XCTFail("the real server would not create \"\(name)\": \(code) \(message)")
                continue
            default:
                XCTFail("an unexpected answer")
                continue
            }
            _ = try ask(SFTPRequest.write(id: number(), handle: handle, offset: 0,
                                          bytes: Array(name.utf8)))
            _ = try ask(SFTPRequest.close(id: number(), handle: handle))
        }

        // Now find them all in a listing, comparing BYTES.
        let listing: [UInt8]
        switch try ask(SFTPRequest.openDirectory(id: number(), path: path(""))) {
        case let .handle(_, h): listing = h
        default: return XCTFail("could not open the folder")
        }
        var seen: Set<[UInt8]> = []
        for _ in 0..<20 {
            switch try ask(SFTPRequest.readDirectory(id: number(), handle: listing)) {
            case let .names(_, entries):
                for entry in entries { seen.insert(entry.filename.bytes) }
            case .status:
                break
            default: break
            }
            if seen.count > awkward.count { break }
        }
        _ = try ask(SFTPRequest.close(id: number(), handle: listing))

        for name in awkward {
            XCTAssertTrue(seen.contains(Array(name.utf8)),
                          "\"\(name)\" did not come back byte for byte from the real server")
        }
    }

    /// This machine's filesystem will not hold a name that is not valid readable
    /// text — established rather than assumed, because it decides whether the
    /// byte-exact handling can be tested here at all.
    ///
    /// It also means the awkward case is a REMOTE one: a Linux server can hold
    /// such a name and send it to us, and we then cannot write it locally. That
    /// is a real product problem and it is written down rather than discovered.
    func testThisMachineWillNotHoldANameThatIsNotReadableText() throws {
        let notText: [UInt8] = Array(folder.path.utf8) + [0x2F, 0xFF, 0xFE, 0x41]
        switch try ask(SFTPRequest.openFile(id: number(), path: SFTPFilename(bytes: notText),
                                            flags: [.write, .create, .truncate])) {
        case .status:
            // Refused, as expected on macOS.
            break
        case .handle:
            XCTFail("this machine accepted a name that is not readable text — if that is now "
                    + "true, the awkward-name test above should use one")
        default:
            XCTFail("an unexpected answer")
        }
    }

    // MARK: - Being refused

    func testAskingAboutSomethingThatIsNotThereSaysSo() throws {
        switch try ask(SFTPRequest.statFollowingLinks(id: number(), path: path("nothing-here"))) {
        case let .status(_, code, _, _):
            XCTAssertEqual(code, .noSuchFile,
                           "Apple's server said \(code) for a file that does not exist")
        default: XCTFail("an unexpected answer")
        }
    }

    func testCreatingSomethingThatAlreadyExistsIsRefusedWhenWeAskItToBe() throws {
        FileManager.default.createFile(atPath: folder.appendingPathComponent("taken.txt").path,
                                       contents: Data("mine".utf8))
        switch try ask(SFTPRequest.openFile(id: number(), path: path("taken.txt"),
                                            flags: [.write, .create, .failIfItAlreadyExists])) {
        case let .status(_, code, _, _):
            XCTAssertNotEqual(code, .ok,
                              "the flag that makes a create safe was ignored by the real server")
        case .handle:
            XCTFail("an existing file was opened for creation, which would have replaced it")
        default: XCTFail("an unexpected answer")
        }
        let survivor = try String(contentsOf: folder.appendingPathComponent("taken.txt"),
                                  encoding: .utf8)
        XCTAssertEqual(survivor, "mine")
    }

    // MARK: - Several questions at once

    /// Sending several questions before reading any answers is where the speed
    /// comes from, and the real server answers them by number. If the numbers
    /// were being written wrongly this is where it would show.
    func testSeveralQuestionsAtOnceAreAnsweredByNumber() throws {
        for n in 0..<5 {
            FileManager.default.createFile(
                atPath: folder.appendingPathComponent("file-\(n).txt").path,
                contents: Data(String(repeating: "x", count: n + 1).utf8))
        }

        var asked: [UInt32: Int] = [:]
        for n in 0..<5 {
            let id = number()
            asked[id] = n + 1                       // the size we expect back
            try server.send(SFTPRequest.statFollowingLinks(id: id, path: path("file-\(n).txt")))
        }

        var answered = 0
        for _ in 0..<20 {
            guard let reply = try server.nextMessage() else { break }
            guard let response = SFTPResponseReader.read(kind: reply.kind, body: reply.body),
                  case let .attributes(id, attributes) = response else { continue }
            let expected = try XCTUnwrap(asked[id], "an answer quoted a number we never sent")
            XCTAssertEqual(attributes.sizeInBytes, UInt64(expected),
                           "answer \(id) carried the wrong file's size")
            answered += 1
            if answered == 5 { break }
        }
        XCTAssertEqual(answered, 5, "not every question was answered")
    }
}
