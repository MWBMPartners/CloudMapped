// =============================================================================
// CloudMapped — SFTPProviderTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT MAKES THESE DIFFERENT FROM THE S3 ONES
//   S3 is tested against a pretend S3 written here. It is a good stand-in and
//   it was still politer than the real thing three times over, which review
//   caught.
//
//   SFTP is tested against APPLE'S OWN SERVER — the one macOS ships at
//   /usr/libexec/sftp-server — driven over a pipe. So the shared conformance
//   suite, the one every provider must pass, runs against a real implementation
//   rather than against a description of one.
//
//   What that still does not prove: anything about SSH, about a network, or
//   about a server on somebody else's machine. The protocol is real; the
//   connection is not.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore
import CloudMappedTestSupport

/// Wires a conversation to Apple's SFTP server over a pipe.
private final class RealServerPipe: @unchecked Sendable {
    private let process = Process()
    private let toServer = Pipe()
    private let fromServer = Pipe()
    let folder: URL
    private let inbound: InboundBytes
    private var reader: Thread?

    init(folder: URL, inbound: InboundBytes) throws {
        self.folder = folder
        self.inbound = inbound
        process.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        process.arguments = ["-e"]
        process.standardInput = toServer
        process.standardOutput = fromServer
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = folder
        try process.run()

        // Everything the server says goes to the same splitter the real
        // connection uses, so the framing is exercised exactly as it would be.
        let handle = fromServer.fileHandleForReading
        let sink = inbound
        let thread = Thread {
            while true {
                let piece = handle.availableData
                if piece.isEmpty { break }
                let bytes = Array(piece)
                let done = DispatchSemaphore(value: 0)
                Task { await sink.accept(bytes); done.signal() }
                done.wait()
            }
            Task { await sink.connectionEnded("the server stopped") }
        }
        thread.start()
        self.reader = thread
    }

    func send(_ bytes: [UInt8]) throws {
        try toServer.fileHandleForWriting.write(contentsOf: Data(bytes))
    }

    func stop() {
        try? toServer.fileHandleForWriting.close()
        process.terminate()
        process.waitUntilExit()
    }
}

final class SFTPProviderTests: XCTestCase {

    private var folder: URL!
    private var pipe: RealServerPipe!
    private var provider: SFTPProvider!
    private let account = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    override func setUp() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/libexec/sftp-server"),
                          "Apple's SFTP server is not on this machine")
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-sftp-provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let inbound = InboundBytes()
        let pipe = try RealServerPipe(folder: folder, inbound: inbound)
        self.pipe = pipe

        let talk = SFTPConversation(send: { bytes in try pipe.send(bytes) })
        await inbound.deliverTo(talk)

        // The opening handshake, exactly as a real connection does it.
        try pipe.send(SFTPRequest.initialise())
        guard let hello = await inbound.waitForTheOpeningReply(within: 10),
              case let .version(version, extensions) = hello, version == 3 else {
            throw XCTSkip("Apple's server did not agree version 3")
        }

        provider = SFTPProvider(
            conversation: talk,
            root: SFTPFilename(bytes: Array(folder.path.utf8)),
            connectionID: account,
            canReplaceOnRename: extensions.contains { $0.name == "posix-rename@openssh.com" })
    }

    override func tearDownWithError() throws {
        pipe?.stop()
        pipe = nil
        provider = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func onDisk(_ name: String) -> URL { folder.appendingPathComponent(name) }

    // MARK: - The shared suite, against a real server

    /// §151's conformance suite — the one every provider must pass — run against
    /// Apple's own SFTP server rather than against a stand-in.
    func testSFTPPassesTheSharedProviderConformanceSuite() async throws {
        let report = await ConformanceSuite.run(against: provider)
        print("§151 conformance —", report.summary)
        XCTAssertTrue(report.passed, report.summary)

        let proved = report.results.filter { if case .passed = $0.outcome { true } else { false } }
        XCTAssertGreaterThanOrEqual(proved.count, 8, report.summary)
    }

    // MARK: - Round trips

    func testAFileGoesUpAndComesBackUnchanged() async throws {
        let payload = Data((0..<5000).map { UInt8($0 % 251) })
        let item = try await provider.upload(
            InMemoryPayload(payload), name: "photo.jpg", to: nil, maximumChunkBytes: 512)

        XCTAssertEqual(item.name, "photo.jpg")
        XCTAssertEqual(item.sizeInBytes, 5000)
        XCTAssertEqual(try Data(contentsOf: onDisk("photo.jpg")), payload,
                       "what landed on disk is not what was sent")

        let back = try await provider.download(item.remoteID, range: nil).collect(limit: 1 << 20)
        XCTAssertEqual(back, payload)
    }

    func testAwkwardNamesSurviveTheRoundTrip() async throws {
        for name in ["café-\u{0301}.txt", "日本語-🗂️.txt", "مرحبا.txt", "a b+c&d=e.txt"] {
            let item = try await provider.upload(
                InMemoryPayload(name), name: name, to: nil, maximumChunkBytes: 64)
            XCTAssertEqual(item.name, name)
            let back = try await provider.download(item.remoteID, range: nil).collect(limit: 4096)
            XCTAssertEqual(String(data: back, encoding: .utf8), name)
        }
    }

    func testARangedDownloadServesExactlyTheBytesAskedFor() async throws {
        let item = try await provider.upload(
            InMemoryPayload("0123456789"), name: "digits.txt", to: nil, maximumChunkBytes: 64)
        let range = try XCTUnwrap(ByteRange(lowerBound: 3, upperBound: 7))
        let data = try await provider.download(item.remoteID, range: range).collect(limit: 1024)
        XCTAssertEqual(String(data: data, encoding: .utf8), "3456")
    }

    // MARK: - The interruption that SFTP makes dangerous

    /// An SFTP write goes STRAIGHT TO THE FINAL NAME. So an upload has to write
    /// somewhere else and move it into place, or an interruption leaves a
    /// half-written file sitting where the finished one should be — looking
    /// complete and being useless.
    ///
    /// Proved by watching what actually appears on disk during the upload — and
    /// the watcher is CHECKED FIRST against a direct write, because a watcher
    /// that never sees anything passes this test whether the code is right or
    /// wrong. That control is the difference between a test and a decoration.
    func testAnUploadIsNeverVisibleAtItsFinalNameUntilItIsComplete() async throws {
        let payload = Data(repeating: 0x41, count: 400_000)

        // ---- the control: does the watcher actually see a part-written file? ----
        let control = onDisk("control.bin")
        let controlWatcher = Watcher(path: control.path, complete: 400_000)
        controlWatcher.start()
        FileManager.default.createFile(atPath: control.path, contents: nil)
        let handle = try FileHandle(forWritingTo: control)
        for _ in 0..<50 {
            try handle.write(contentsOf: Data(repeating: 0x41, count: 8000))
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try handle.close()
        controlWatcher.stop()
        try XCTSkipUnless(controlWatcher.sawItPartWritten,
                          "the watcher cannot see a part-written file on this machine, so this "
                          + "test could not prove anything either way")
        XCTAssertGreaterThan(controlWatcher.samplesTaken, 10,
                             "the watcher barely ran, so it proves nothing")

        // ---- the real thing ----
        let watcher = Watcher(path: onDisk("big.bin").path, complete: 400_000)
        watcher.start()
        _ = try await provider.upload(
            InMemoryPayload(payload), name: "big.bin", to: nil, maximumChunkBytes: 8192)
        watcher.stop()

        XCTAssertEqual(try Data(contentsOf: onDisk("big.bin")).count, 400_000)
        XCTAssertGreaterThan(watcher.samplesTaken, 10,
                             "the watcher barely ran during the upload, so it proves nothing")
        XCTAssertFalse(watcher.sawItPartWritten,
                       "the destination existed part-written during the upload, so an "
                       + "interruption would have left something that looks complete")
    }

    /// And while it is being written, the part-finished file IS somewhere —
    /// under a temporary name, which is what makes the interruption survivable
    /// rather than merely invisible.
    func testThePartFinishedUploadExistsUnderATemporaryName() async throws {
        let seen = NameWatcher(folder: folder)
        seen.start()
        _ = try await provider.upload(
            InMemoryPayload(Data(repeating: 0x42, count: 300_000)),
            name: "watched.bin", to: nil, maximumChunkBytes: 8192)
        seen.stop()

        XCTAssertTrue(seen.sawATemporaryName,
                      "nothing temporary ever appeared, so the upload may have been writing "
                      + "straight to the final name after all")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(left, ["watched.bin"], "the temporary name was left behind: \(left)")
    }

    /// And the temporary file is cleared up, so a failed upload does not leave
    /// rubbish behind for ever.
    func testAFailedUploadDoesNotLeaveRubbishBehind() async throws {
        do {
            _ = try await provider.upload(
                TruncatedSource(claiming: 1000), name: "doomed.bin", to: nil,
                maximumChunkBytes: 64)
        } catch {}

        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(left.filter { $0.contains("cloudmapped") }.isEmpty,
                      "a half-finished upload was left behind: \(left)")
    }

    /// Uploading over an existing file must be refused. `upload` creates a NEW
    /// item, and quietly replacing one is not what was asked for.
    func testUploadingOverAnExistingFileIsRefused() async throws {
        _ = try await provider.upload(
            InMemoryPayload("the original"), name: "report.txt", to: nil, maximumChunkBytes: 64)
        do {
            _ = try await provider.upload(
                InMemoryPayload("something else"), name: "report.txt", to: nil,
                maximumChunkBytes: 64)
            XCTFail("an existing file was replaced")
        } catch let error as ProviderError {
            guard case .conflict = error else { return XCTFail("wrong refusal: \(error)") }
        }
        XCTAssertEqual(try String(contentsOf: onDisk("report.txt"), encoding: .utf8),
                       "the original")
    }

    // MARK: - Renaming

    func testRenameKeepsTheIdentityAndTheContentMarker() async throws {
        let before = try await provider.upload(
            InMemoryPayload("hello"), name: "before.txt", to: nil, maximumChunkBytes: 64)
        let after = try await provider.rename(before.remoteID, to: "after.txt")

        XCTAssertEqual(after.id, before.id, "a rename is not a replacement (§73)")
        XCTAssertEqual(after.name, "after.txt")
        XCTAssertEqual(after.contentGeneration, before.contentGeneration,
                       "the bytes did not move, so this must not either (§72)")
        XCTAssertNotEqual(after.metadataGeneration, before.metadataGeneration)
        XCTAssertFalse(FileManager.default.fileExists(atPath: onDisk("before.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: onDisk("after.txt").path))
    }

    func testRenamingOntoAnExistingNameIsRefused() async throws {
        let source = try await provider.upload(
            InMemoryPayload("moving"), name: "a.txt", to: nil, maximumChunkBytes: 64)
        _ = try await provider.upload(
            InMemoryPayload("already here"), name: "b.txt", to: nil, maximumChunkBytes: 64)

        do {
            _ = try await provider.rename(source.remoteID, to: "b.txt")
            XCTFail("a rename destroyed an existing file")
        } catch {}
        XCTAssertEqual(try String(contentsOf: onDisk("b.txt"), encoding: .utf8), "already here")
    }

    // MARK: - Folders

    func testFoldersAreMadeAndListed() async throws {
        let folderItem = try await provider.createContainer(named: "holiday", in: nil)
        XCTAssertEqual(folderItem.kind, .container)

        _ = try await provider.upload(
            InMemoryPayload("beach"), name: "beach.jpg", to: folderItem.remoteID,
            maximumChunkBytes: 64)
        let nested = try await provider.createContainer(named: "day-two", in: folderItem.remoteID)
        XCTAssertEqual(nested.kind, .container)

        var names: [String] = []
        var token: String? = nil
        repeat {
            let page = try await provider.listContainer(folderItem.remoteID, pageToken: token)
            names.append(contentsOf: page.items.map(\.name))
            token = page.nextPageToken
        } while token != nil

        XCTAssertEqual(names.sorted(), ["beach.jpg", "day-two"])
    }

    /// The current folder and the one above are not contents, and must not
    /// appear as items — a sync would try to copy the whole folder into itself.
    func testTheCurrentAndParentFolderEntriesAreNotListedAsItems() async throws {
        _ = try await provider.upload(
            InMemoryPayload("x"), name: "only.txt", to: nil, maximumChunkBytes: 64)

        var names: [String] = []
        var token: String? = nil
        repeat {
            let page = try await provider.listContainer(nil, pageToken: token)
            names.append(contentsOf: page.items.map(\.name))
            token = page.nextPageToken
        } while token != nil

        XCTAssertEqual(names, ["only.txt"])
        XCTAssertFalse(names.contains("."))
        XCTAssertFalse(names.contains(".."))
    }

    /// A token we did not issue must be refused rather than quietly restarting.
    /// Restarting would re-report every file as new, and a sync acting on that
    /// could re-transfer everything.
    func testAPageTokenWeDidNotIssueIsRefused() async throws {
        do {
            _ = try await provider.listContainer(nil, pageToken: "definitely-not-a-token")
            XCTFail("a made-up token was accepted")
        } catch let error as ProviderError {
            guard case .invalidPageToken = error else {
                return XCTFail("wrong refusal: \(error)")
            }
        }
    }

    // MARK: - Staying inside the folder

    /// §160: a name from outside is untrusted, and §75 says a transfer must not
    /// be led out of the area the user chose.
    func testANameThatWouldLeaveTheFolderIsRefused() async throws {
        for dangerous in ["../escape.txt", "..", "/absolute.txt", "sub/dir.txt"] {
            do {
                _ = try await provider.upload(
                    InMemoryPayload("x"), name: dangerous, to: nil, maximumChunkBytes: 64)
                XCTFail("\"\(dangerous)\" was accepted as a name")
            } catch let error as ProviderError {
                guard case .invalidName = error else {
                    return XCTFail("\"\(dangerous)\" gave the wrong refusal: \(error)")
                }
            }
        }
        // And nothing escaped.
        let above = folder.deletingLastPathComponent().appendingPathComponent("escape.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: above.path))
    }

    /// Asking about something outside the folder is refused rather than
    /// answered, even when the path is perfectly valid on the server.
    func testAskingAboutSomethingOutsideTheFolderIsRefused() async throws {
        let outside = folder.deletingLastPathComponent().appendingPathComponent("elsewhere.txt")
        FileManager.default.createFile(atPath: outside.path, contents: Data("not yours".utf8))
        defer { try? FileManager.default.removeItem(at: outside) }

        do {
            _ = try await provider.describe(RemoteItemID(outside.path))
            XCTFail("a file outside the folder was described")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .permissionDenied)
        }
    }

    /// A sibling folder whose name merely starts the same way is NOT inside.
    func testAFolderWhoseNameMerelyStartsTheSameWayIsOutside() async throws {
        let sibling = folder.deletingLastPathComponent()
            .appendingPathComponent(folder.lastPathComponent + "-other")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sibling) }
        FileManager.default.createFile(atPath: sibling.appendingPathComponent("x.txt").path,
                                       contents: Data("theirs".utf8))

        do {
            _ = try await provider.describe(
                RemoteItemID(sibling.appendingPathComponent("x.txt").path))
            XCTFail("a sibling folder was treated as inside")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .permissionDenied)
        }
    }

    // MARK: - What SFTP cannot do

    func testSpaceRemainingIsRefusedCleanlyRatherThanGuessed() async throws {
        XCTAssertFalse(provider.manifest.supports(.quota))
        do {
            _ = try await provider.quota()
            XCTFail("SFTP version 3 cannot answer this")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unsupportedOperation(.quota))
        }
    }

    /// Version 3 has no checksum at all. A size and a whole-second timestamp are
    /// not a fingerprint, and claiming one would cause a false corruption alarm.
    func testNoChecksumIsClaimedBecauseThereIsNoneToClaim() async throws {
        XCTAssertFalse(provider.manifest.supports(.remoteChecksum))
        let item = try await provider.upload(
            InMemoryPayload("hello"), name: "hello.txt", to: nil, maximumChunkBytes: 64)
        XCTAssertNil(item.remoteChecksum)
        XCTAssertNotNil(item.contentGeneration, "there is still a marker, just not a fingerprint")
    }

    /// The manifest must not promise anything a caller cannot invoke (ADR-0015).
    func testTheManifestPromisesOnlyWhatCanBeCalled() {
        for promised in provider.manifest.supportedOperations {
            XCTAssertTrue(
                [.upload, .download, .rename, .delete, .containers, .nestedFolders, .ranges]
                    .contains(promised),
                "\(promised.rawValue) is promised but there is no way to call it")
        }
    }
}

/// Watches a path and notes whether it ever existed part-written.
///
/// Counts its own samples as well, because a watcher that barely ran would
/// report "never saw it part-written" for a file that was written straight to
/// its final name — and that answer looks identical to the right one.
private final class Watcher: @unchecked Sendable {
    private let path: String
    private let complete: Int
    private let lock = NSLock()
    private var partWritten = false
    private var samples = 0
    private var running = true

    init(path: String, complete: Int) {
        self.path = path
        self.complete = complete
    }

    func start() {
        Thread { [self] in
            while true {
                lock.lock(); let carryOn = running; lock.unlock()
                if !carryOn { break }
                let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size]
                let bytes = (size as? NSNumber)?.intValue
                lock.lock()
                samples += 1
                if let bytes, bytes > 0, bytes < complete { partWritten = true }
                lock.unlock()
                usleep(200)
            }
        }.start()
    }

    func stop() { lock.lock(); running = false; lock.unlock() }
    var sawItPartWritten: Bool { lock.lock(); defer { lock.unlock() }; return partWritten }
    var samplesTaken: Int { lock.lock(); defer { lock.unlock() }; return samples }
}

/// Watches a folder and notes whether anything temporary ever appeared.
private final class NameWatcher: @unchecked Sendable {
    private let folder: URL
    private let lock = NSLock()
    private var sawTemporary = false
    private var running = true

    init(folder: URL) { self.folder = folder }

    func start() {
        Thread { [self] in
            while true {
                lock.lock(); let carryOn = running; lock.unlock()
                if !carryOn { break }
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                if names.contains(where: { $0.contains("cloudmapped") }) {
                    lock.lock(); sawTemporary = true; lock.unlock()
                }
                usleep(200)
            }
        }.start()
    }

    func stop() { lock.lock(); running = false; lock.unlock() }
    var sawATemporaryName: Bool { lock.lock(); defer { lock.unlock() }; return sawTemporary }
}

/// Claims one length and delivers less, so the failure path can be exercised.
private struct TruncatedSource: PayloadSource {
    let claiming: Int
    var totalBytes: Int64? { Int64(claiming) }
    func chunks(ofAtMost maxBytes: Int) -> ByteChunks {
        ByteChunks {
            let box = OneShot()
            return {
                guard box.take() else {
                    struct TheSourceStopped: Error {}
                    throw TheSourceStopped()
                }
                return Data(repeating: 1, count: 32)
            }
        }
    }
}

private final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var given = false
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if given { return false }
        given = true
        return true
    }
}
