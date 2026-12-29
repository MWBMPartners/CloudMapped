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
    private let exited = DispatchSemaphore(value: 0)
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
        // Set before starting, so the exit cannot be missed (issue #77).
        let exited = self.exited
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        // Everything the server says goes through the same splitter the real
        // connection uses, so the framing is exercised exactly as it would be.
        //
        // The splitter lives on THIS thread, the one and only reader, which is
        // the same arrangement the real connection has — there, it lives on the
        // event loop. Putting it anywhere that two things can reach at once is
        // what cross-review R-011 (finding 15) found in the real connection.
        let handle = fromServer.fileHandleForReading
        let sink = inbound
        let thread = Thread {
            var framer = SFTPFramer()
            while true {
                let piece = handle.availableData
                if piece.isEmpty { break }
                let done = DispatchSemaphore(value: 0)
                guard let messages = framer.accept(Array(piece)) else {
                    Task { await sink.theStreamIsUnreadable(); done.signal() }
                    done.wait()
                    break
                }
                guard !messages.isEmpty else { continue }
                Task { await sink.accept(messages: messages); done.signal() }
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
        // Not `waitUntilExit()`: it can miss an exit that has already happened
        // when called from another thread, and then never returns (issue #77).
        if exited.wait(timeout: .now() + 5) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}

final class SFTPProviderTests: XCTestCase {

    private var folder: URL!
    private var pipe: RealServerPipe!
    private var provider: SFTPProvider!
    /// Kept so a test can ask the server something directly, which is how the
    /// confinement tests prove the hole they close is real.
    private var talk: SFTPConversation!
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
        self.talk = talk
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
        talk = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func onDisk(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// The chosen folder as the SERVER sees it.
    ///
    /// On macOS the temporary directory sits under `/var`, and `/var` is itself
    /// a shortcut to `/private/var`. The provider resolves the chosen folder once
    /// and works in resolved terms from then on, so a test that builds paths from
    /// the unresolved spelling is refused for the wrong reason — it would pass
    /// with the confinement removed. Every test below that constructs a path by
    /// hand starts here instead.
    ///
    /// `realpath` is called directly rather than through Foundation's
    /// `resolvingSymlinksInPath`, because that method has a special case for
    /// `/private` and hands back `/var/...` — the very spelling being resolved
    /// away. This is the same call the server itself makes.
    private var resolvedFolder: String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(folder.path, &buffer) != nil else { return folder.path }
        return String(cString: buffer)
    }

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

        // NOT ENOUGH LOOKS MEANS "CANNOT TELL", NOT "PASSED" AND NOT "FAILED".
        //
        // "I never saw it part-written" from a watcher that barely ran looks
        // exactly like the right answer and means nothing, so it must not pass.
        // But it is not a defect in the code either — it is a busy machine. CI
        // hit this: four samples where an idle machine manages thousands.
        // Skipping says plainly that this run proved nothing, which is the
        // honest third option. The property is separately proved, without any
        // timing, by the two tests below: a failed upload leaves the destination
        // untouched, and the part-finished bytes live under a temporary name.
        try XCTSkipUnless(watcher.samplesTaken > 10,
                          "the watcher managed only \(watcher.samplesTaken) looks during the "
                          + "upload, so this run cannot tell either way")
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

        // THE SKIP ONLY GUARDS THE NEGATIVE ANSWER.
        //
        // Having SEEN the temporary name is proof, however few looks it took —
        // one sighting is enough. It is the other answer, "I never saw one",
        // that is worthless from a watcher that barely ran, because it looks
        // identical to the real defect. So the sample count is only consulted
        // when nothing was seen.
        if !seen.sawATemporaryName {
            try XCTSkipUnless(seen.samplesTaken > 10,
                              "the watcher managed only \(seen.samplesTaken) looks and saw "
                              + "nothing, so this run cannot tell either way")
            XCTFail("nothing temporary ever appeared in \(seen.samplesTaken) looks, so the "
                    + "upload may have been writing straight to the final name after all")
        }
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
        // And, without depending on any timing, the destination was never
        // created at all. This is the same property the watching test above
        // looks for while an upload runs — proved here at the moment that
        // actually matters, when the upload did not finish.
        XCTAssertFalse(FileManager.default.fileExists(atPath: onDisk("doomed.bin").path),
                       "the destination exists after an upload that failed, so an "
                       + "interruption leaves something that looks complete")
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
        let thread = Thread { [self] in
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
        }
        // Asked to be scheduled ahead of ordinary work. Without this the thread
        // is starved by the very upload it is watching on a busy machine with
        // few cores — which is what happened on CI: four samples in eight tenths
        // of a second, where the same loop manages thousands when idle.
        thread.qualityOfService = .userInteractive
        thread.start()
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
    private var samples = 0
    private var running = true

    init(folder: URL) { self.folder = folder }

    func start() {
        let thread = Thread { [self] in
            while true {
                lock.lock(); let carryOn = running; lock.unlock()
                if !carryOn { break }
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                lock.lock()
                samples += 1
                if names.contains(where: { $0.contains("cloudmapped") }) { sawTemporary = true }
                lock.unlock()
                usleep(200)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() { lock.lock(); running = false; lock.unlock() }
    var sawATemporaryName: Bool { lock.lock(); defer { lock.unlock() }; return sawTemporary }
    var samplesTaken: Int { lock.lock(); defer { lock.unlock() }; return samples }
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

// =============================================================================
// Tests for what cross-model review R-011 found.
//
// Each of these fails against the code as it was before that review. They are
// written against Apple's real SFTP server, so they show what a server actually
// does rather than what a stand-in was told to do — which matters here, because
// the escape below was originally found by asking the real server and would have
// been missed by any pretend one written from the same wrong assumption.
// =============================================================================
extension SFTPProviderTests {

    /// A shortcut PART WAY ALONG a path used to carry the whole operation
    /// outside the chosen folder.
    ///
    /// The old check read the text of the path — does it start with the chosen
    /// folder, does it ever step back up — and the text says `/chosen/link/x` is
    /// inside `/chosen`. It is not, if `link` points somewhere else.
    ///
    /// The test proves both halves. First it shows the server really will follow
    /// the shortcut, by asking it directly and getting the outside file's real
    /// size back — so this is not a theoretical hole. Then it shows the provider
    /// refuses the same question.
    func testAShortcutPartWayAlongAPathCannotReachOutsideTheChosenFolder() async throws {
        let outside = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-sftp-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }

        let secret = "this file is not in the folder the user chose"
        try secret.write(to: outside.appendingPathComponent("secret.txt"),
                         atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: onDisk("link"), withDestinationURL: outside)

        let reachedThroughTheLink = resolvedFolder + "/link/secret.txt"

        // THE CONTROL, FIRST. Without it this test could pass because the file
        // was never reachable, rather than because the provider refused —
        // and it would then go on passing with the confinement taken out again.
        //
        // Asked directly, in the very form the old code relied on: the one that
        // does NOT follow shortcuts. It still finds the outside file, because
        // that form only declines to follow the LAST part of a path. Every part
        // before it is followed as a matter of course.
        let asTheServerSeesIt = try await talk.askForAttributes {
            SFTPRequest.statWithoutFollowingLinks(
                id: $0, path: SFTPFilename(bytes: Array(reachedThroughTheLink.utf8)))
        }
        XCTAssertEqual(asTheServerSeesIt.sizeInBytes, UInt64(secret.utf8.count),
                       "the control failed: the server did not follow the shortcut, so this "
                       + "test would pass even with the confinement removed")

        // AND NOW THE PROVIDER, asked the same question.
        do {
            _ = try await provider.describe(RemoteItemID(reachedThroughTheLink))
            XCTFail("the provider reached a file outside the chosen folder")
        } catch ProviderError.permissionDenied {
            // Correct — refused, rather than reported as "nothing there". The
            // difference matters: a caller told "nothing there" may go on to
            // create something at that path, which would write outside the
            // folder the user chose.
        }
    }

    /// Naming the chosen folder with a trailing separator used to be treated as
    /// a different place, and deleting it removed the user's whole folder.
    func testTheChosenFolderCannotBeDeletedByNamingItWithATrailingSlash() async throws {
        for spelling in [resolvedFolder, resolvedFolder + "/", resolvedFolder + "//"] {
            do {
                try await provider.delete(RemoteItemID(spelling))
                XCTFail("deleting the chosen folder itself was allowed, spelled \(spelling)")
            } catch ProviderError.permissionDenied {
                // Correct.
            }
        }
        var isFolder: ObjCBool = false
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder),
            "the chosen folder was removed")
        XCTAssertTrue(isFolder.boolValue)
    }

    /// A source that produces fewer bytes than it promised must not be published.
    ///
    /// The old code wrote what it got, renamed it into place and reported
    /// success, so a file that was cut short looked complete. If the user had
    /// asked for their local copy to be removed afterwards, the short one was
    /// the only copy left (§254).
    func testASourceThatStopsShortIsNotPublished() async throws {
        let liar = ShortSource(claims: 5000, actuallyProduces: 12)
        do {
            _ = try await provider.upload(liar, name: "short.txt", to: nil,
                                          maximumChunkBytes: 4096)
            XCTFail("a source that produced 12 of its promised 5000 bytes was published")
        } catch ProviderError.integrityFailure {
            // Correct.
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: onDisk("short.txt").path),
                       "the destination must be untouched")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(leftovers.isEmpty,
                      "the half-written temporary file should have been cleared up, "
                      + "found: \(leftovers)")
    }

    /// A page token from one folder used to work on another, returning the first
    /// folder's contents labelled as the second's.
    func testAPageTokenIsRefusedWhenUsedOnADifferentFolder() async throws {
        let one = try await provider.createContainer(named: "one", in: nil)
        let two = try await provider.createContainer(named: "two", in: nil)
        for index in 0..<3 {
            _ = try await provider.upload(InMemoryPayload(Data("x".utf8)),
                                          name: "file-\(index).txt", to: one.remoteID,
                                          maximumChunkBytes: 4096)
        }
        let firstPage = try await provider.listContainer(one.remoteID, pageToken: nil)
        let token = try XCTUnwrap(firstPage.nextPageToken)

        do {
            _ = try await provider.listContainer(two.remoteID, pageToken: token)
            XCTFail("a token issued for one folder was accepted for another")
        } catch ProviderError.invalidPageToken {
            // Correct.
        }
    }

    /// A page token names a position the server is holding, and reading it moves
    /// that position. Using one twice used to skip a whole page silently.
    func testAPageTokenCannotBeUsedTwice() async throws {
        let folderItem = try await provider.createContainer(named: "pages", in: nil)
        for index in 0..<3 {
            _ = try await provider.upload(InMemoryPayload(Data("x".utf8)),
                                          name: "file-\(index).txt", to: folderItem.remoteID,
                                          maximumChunkBytes: 4096)
        }
        let first = try await provider.listContainer(folderItem.remoteID, pageToken: nil)
        let token = try XCTUnwrap(first.nextPageToken)
        _ = try await provider.listContainer(folderItem.remoteID, pageToken: token)

        do {
            _ = try await provider.listContainer(folderItem.remoteID, pageToken: token)
            XCTFail("the same page token was accepted a second time")
        } catch ProviderError.invalidPageToken {
            // Correct.
        }
    }

    /// Without a database behind it, a rename used to return the OLD path's
    /// identity while a later look-up returned the NEW path's — one file with
    /// two identities depending on how you asked.
    func testAnIdentitySurvivesARenameEvenWithNoDatabase() async throws {
        let made = try await provider.upload(InMemoryPayload(Data("hello".utf8)),
                                             name: "before.txt", to: nil,
                                             maximumChunkBytes: 4096)
        let renamed = try await provider.rename(made.remoteID, to: "after.txt")
        XCTAssertEqual(renamed.id, made.id, "the identity did not travel with the file")

        let lookedUpAgain = try await provider.describe(renamed.remoteID)
        XCTAssertEqual(lookedUpAgain?.id, made.id,
                       "asking again gave a different identity from the rename's answer")
    }

    /// Renaming a folder changes the address of everything inside it. Those
    /// records used to keep naming the old address, so every file under a
    /// renamed folder read as deleted-and-new and would be uploaded again.
    func testRenamingAFolderCarriesItsContentsIdentitiesWithIt() async throws {
        let made = try await provider.createContainer(named: "before", in: nil)
        let inside = try await provider.upload(InMemoryPayload(Data("hello".utf8)),
                                               name: "kept.txt", to: made.remoteID,
                                               maximumChunkBytes: 4096)
        _ = try await provider.rename(made.remoteID, to: "after")

        let movedTo = RemoteItemID(resolvedFolder + "/after/kept.txt")
        let found = try await provider.describe(movedTo)
        XCTAssertEqual(found?.id, inside.id,
                       "the file inside the renamed folder was given a new identity, "
                       + "which a sync would act on by uploading it all over again")
    }
}

extension SFTPProviderTests {

    /// A rename used to carry the OLD "has this changed?" marker across, on the
    /// reasoning that a rename does not move bytes. True of the rename, false of
    /// everything else: if the file was written to after it was last looked at,
    /// the carried-over marker says "unchanged" about content that did change,
    /// and the new bytes are never fetched.
    func testARenameReportsTheMarkerAsItIsNowNotAsItWas() async throws {
        let made = try await provider.upload(InMemoryPayload("hello"), name: "before.txt",
                                             to: nil, maximumChunkBytes: 64)

        // Something else changes the file — another program, another person,
        // anything at all. The size changes, so this is visible to the only
        // marker version 3 makes available.
        let handle = try FileHandle(forWritingTo: onDisk("before.txt"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" and then some more".utf8))
        try handle.close()

        let renamed = try await provider.rename(made.remoteID, to: "after.txt")
        XCTAssertEqual(renamed.id, made.id, "a rename is still not a replacement")
        XCTAssertNotEqual(
            renamed.contentGeneration, made.contentGeneration,
            "the rename reported the content as unchanged when it had changed, so nothing "
            + "downstream would ever fetch the new bytes")
    }

    /// Asking for more than the file holds used to be reported back as though
    /// all of it would be served. A caller resuming a transfer trusts that
    /// figure to decide where the next piece starts.
    func testARangeReachingPastTheEndReportsWhatWillActuallyBeServed() async throws {
        let made = try await provider.upload(InMemoryPayload("0123456789"), name: "ten.txt",
                                             to: nil, maximumChunkBytes: 64)
        let asked = try XCTUnwrap(ByteRange(lowerBound: 4, upperBound: 1000))
        let stream = try await provider.download(made.remoteID, range: asked)

        XCTAssertEqual(stream.servedRange?.upperBound, 10,
                       "the provider claimed it would serve up to byte 1000 of a 10-byte file")
        XCTAssertEqual(stream.servedRange?.lowerBound, 4)
        let bytes = try await stream.collect(limit: 4096)
        XCTAssertEqual(String(data: bytes, encoding: .utf8), "456789",
                       "and what actually arrived must match what was promised")
    }
}

/// A source that says one thing about its length and does another.
private struct ShortSource: PayloadSource {
    let claims: Int64
    let actuallyProduces: Int
    var totalBytes: Int64? { claims }
    func chunks(ofAtMost limit: Int) -> ByteChunks {
        let count = actuallyProduces
        return ByteChunks {
            let sent = SentOnce()
            return {
                guard await sent.notYet() else { return nil }
                return Data(repeating: 0x61, count: count)
            }
        }
    }
}

/// Says yes once and no afterwards.
private actor SentOnce {
    private var used = false
    func notYet() -> Bool {
        defer { used = true }
        return !used
    }
}
