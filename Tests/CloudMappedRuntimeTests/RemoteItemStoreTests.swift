// =============================================================================
// CloudMapped — RemoteItemStoreTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// These use a real database in a temporary folder rather than a stand-in,
// because the properties being checked — that the database itself refuses two
// files sharing one identity, that a rename survives the app closing — are
// properties OF the database. A stand-in would only be checking this file's
// own opinion of what SQLite does.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore

final class RemoteItemStoreTests: XCTestCase {

    private var folder: URL!
    private let account = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cloudmapped-items-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func openStore(named name: String = "store.sqlite") throws -> SQLiteStore {
        let store = try SQLiteStore(url: folder.appendingPathComponent(name))
        try CloudMappedSchema.bringUpToDate(store)
        return store
    }

    private func makeStore(named name: String = "store.sqlite") async throws -> RemoteItemStore {
        let items = RemoteItemStore(store: try openStore(named: name))
        try await items.rememberConnection(id: account, provider: "s3", label: "Test bucket")
        return items
    }

    private func file(_ key: String, identity: UUID, generation: String = "v1") -> RemoteItem {
        RemoteItem(
            id: identity, provider: "s3", connection: account, remoteID: RemoteItemID(key),
            parentRemoteID: key.contains("/")
                ? RemoteItemID(String(key[key.startIndex...key.lastIndex(of: "/")!])) : nil,
            kind: .file, name: key.split(separator: "/").last.map(String.init) ?? key,
            sizeInBytes: 42, contentGeneration: Generation(generation),
            metadataGeneration: Generation("m-\(key)"))
    }

    // MARK: - The schema

    func testTheSchemaBuildsAndReportsItsVersion() throws {
        let store = try openStore()
        XCTAssertEqual(try store.schemaVersion, CloudMappedSchema.currentVersion)
        XCTAssertEqual(try store.integrityProblems(), [])
    }

    /// Running it twice must do nothing the second time. A database that
    /// re-applied its own first step would fail on a table that already exists.
    func testBringingAnUpToDateDatabaseUpToDateChangesNothing() throws {
        let store = try openStore()
        let steps = try CloudMappedSchema.bringUpToDate(store)
        XCTAssertTrue(steps.isEmpty)
    }

    /// §155 names seventeen kinds of record. **Three** are built. Saying that
    /// out loud in a test stops the number drifting quietly upward in
    /// conversation while the code stays where it is.
    ///
    /// `ssh_known_hosts` is deliberately counted separately: it is not one of
    /// §155's seventeen at all. It records which SSH servers have been met
    /// before, which is a security matter rather than a description of the
    /// user's files, and lumping it in would make the count of §155 entities
    /// look like four when it is three.
    func testOnlyTheThreeEntitiesWithRealUsersExist() throws {
        let store = try openStore()
        let tables = try store.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name;"
        ) { $0.text(0) ?? "" }

        let fromTheSeventeen = tables.filter { $0 != "ssh_known_hosts" }
        XCTAssertEqual(fromTheSeventeen, ["provider_connections", "remote_items", "transfers"])
        XCTAssertTrue(tables.contains("ssh_known_hosts"))
    }

    // MARK: - Identity, which is the whole point

    func testAFileKeepsItsIdentityAcrossARename() async throws {
        let items = try await makeStore()
        let original = try await items.remember(file("holiday/beach.jpg", identity: UUID()))

        let moved = try await items.rename(
            connection: account, from: "holiday/beach.jpg", to: "holiday/seaside.jpg"
        ) { [account] previous in
            RemoteItem(
                id: previous?.id ?? UUID(), provider: "s3", connection: account,
                remoteID: "holiday/seaside.jpg", parentRemoteID: "holiday/",
                kind: .file, name: "seaside.jpg", sizeInBytes: previous?.sizeInBytes,
                contentGeneration: previous?.contentGeneration,
                metadataGeneration: Generation("m-renamed"))
        }

        XCTAssertEqual(moved.id, original.id, "a rename is not a replacement (§73)")
        XCTAssertEqual(moved.contentGeneration, original.contentGeneration,
                       "the bytes did not move, so this must not either (§72)")
        XCTAssertNotEqual(moved.metadataGeneration, original.metadataGeneration)

        let gone = try await items.item(connection: account, remoteID: "holiday/beach.jpg")
        XCTAssertNil(gone, "the old location was left behind")
        let found = try await items.item(connection: account, remoteID: "holiday/seaside.jpg")
        XCTAssertEqual(found?.id, original.id)
    }

    /// The whole reason for writing this down. Close the app, open it again, and
    /// the file must still be the same file — otherwise a rename made while the
    /// app was shut looks like a deletion and a fresh upload.
    func testIdentitiesSurviveTheAppBeingClosed() async throws {
        let identity: UUID
        do {
            let items = try await makeStore()
            identity = try await items.remember(file("keep.txt", identity: UUID())).id
        }
        // A brand-new store object over the same file on disk.
        let reopened = RemoteItemStore(store: try openStore())
        let found = try await reopened.item(connection: account, remoteID: "keep.txt")
        XCTAssertEqual(found?.id, identity)
        XCTAssertEqual(found?.name, "keep.txt")
        XCTAssertEqual(found?.sizeInBytes, 42)
    }

    /// Rename `a` to `b`, then create a new `a`. Both files are alive, so they
    /// must not end up claiming to be the same file. This is the defect
    /// cross-review R-006 found in the in-memory version; here the database is
    /// what makes it impossible.
    func testANewFileTakingAFreedNameCannotStealTheOldOnesIdentity() async throws {
        let items = try await makeStore()
        let shared = UUID()
        let first = try await items.remember(file("a.txt", identity: shared))
        let moved = try await items.rename(connection: account, from: "a.txt", to: "b.txt") { [account] previous in
            RemoteItem(id: previous?.id ?? UUID(), provider: "s3", connection: account,
                       remoteID: "b.txt", kind: .file, name: "b.txt",
                       contentGeneration: previous?.contentGeneration,
                       metadataGeneration: Generation("m-b"))
        }
        // The same identity is offered again, exactly as a derived one would be.
        let second = try await items.remember(file("a.txt", identity: shared))

        XCTAssertEqual(moved.id, first.id)
        XCTAssertNotEqual(second.id, moved.id, "two live files ended up sharing one identity")
        let liveFiles = try await items.count(in: account)
        XCTAssertEqual(liveFiles, 2)
    }

    /// A second sighting must not mint a new identity, or every listing would
    /// make every file look new.
    func testSeeingTheSameFileAgainKeepsTheIdentityAlreadyRecorded() async throws {
        let items = try await makeStore()
        let first = try await items.remember(file("stable.txt", identity: UUID()))
        let again = try await items.remember(file("stable.txt", identity: UUID(), generation: "v2"))
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(again.contentGeneration, Generation("v2"), "the newer facts should be kept")
        let stillOne = try await items.count(in: account)
        XCTAssertEqual(stillOne, 1)
        let onlyOne = try await items.count(in: account)
        XCTAssertEqual(onlyOne, 1)
    }

    /// §42: two accounts at the same provider are different scopes. The same key
    /// in each is two different files.
    func testTheSameKeyInTwoAccountsIsTwoDifferentFiles() async throws {
        let items = try await makeStore()
        let other = UUID()
        try await items.rememberConnection(id: other, provider: "s3", label: "Another bucket")

        let mine = try await items.remember(file("shared.txt", identity: UUID()))
        let theirs = try await items.remember(RemoteItem(
            id: UUID(), provider: "s3", connection: other, remoteID: "shared.txt",
            kind: .file, name: "shared.txt"))

        XCTAssertNotEqual(mine.id, theirs.id)
        let inMine = try await items.count(in: account)
        let inTheirs = try await items.count(in: other)
        XCTAssertEqual(inMine, 1)
        XCTAssertEqual(inTheirs, 1)
    }

    func testAFoldersContentsCanBeListedBack() async throws {
        let items = try await makeStore()
        _ = try await items.remember(file("holiday/beach.jpg", identity: UUID()))
        _ = try await items.remember(file("holiday/sunset.jpg", identity: UUID()))
        _ = try await items.remember(file("elsewhere.txt", identity: UUID()))

        let inside = try await items.children(of: "holiday/", in: account)
        XCTAssertEqual(inside.map(\.name), ["beach.jpg", "sunset.jpg"])
        let top = try await items.children(of: nil, in: account)
        XCTAssertEqual(top.map(\.name), ["elsewhere.txt"])
    }

    func testForgettingAFileRemovesIt() async throws {
        let items = try await makeStore()
        _ = try await items.remember(file("temporary.txt", identity: UUID()))
        try await items.forget(connection: account, remoteID: "temporary.txt")
        let vanished = try await items.item(connection: account, remoteID: "temporary.txt")
        let remaining = try await items.count(in: account)
        XCTAssertNil(vanished)
        XCTAssertEqual(remaining, 0)
    }

    // MARK: - Not being careless with what is stored

    /// A file name arrives from a remote server, and §160 says to treat that as
    /// untrusted. If names were glued into the text of a database instruction,
    /// a file called `'; DROP TABLE remote_items; --` would not be a badly-named
    /// file — it would be an instruction, and CloudMapped would carry it out.
    func testAFileNamedLikeADatabaseInstructionIsStoredAsAName() async throws {
        let items = try await makeStore()
        let nasty = "'; DROP TABLE remote_items; --"
        _ = try await items.remember(file(nasty, identity: UUID()))

        let found = try await items.item(connection: account, remoteID: RemoteItemID(nasty))
        let survivors = try await items.count(in: account)
        XCTAssertEqual(found?.name, nasty)
        XCTAssertEqual(survivors, 1, "the table is still there")
    }

    /// Ordinary names break naive code too — an apostrophe alone is enough.
    func testOrdinaryAwkwardNamesRoundTrip() async throws {
        let items = try await makeStore()
        for name in ["Tom's holiday.jpg", "café-\u{0301}.txt", "日本語-🗂️.txt", "50% off.pdf"] {
            _ = try await items.remember(file(name, identity: UUID()))
            let found = try await items.item(connection: account, remoteID: RemoteItemID(name))
            XCTAssertEqual(found?.name, name)
        }
        let stored = try await items.count(in: account)
        XCTAssertEqual(stored, 4)
    }

    /// An account cannot be removed while files still point at it. Those records
    /// ARE the identities: discard them and reconnecting the same account makes
    /// every file look new.
    func testAnAccountWithFilesCannotBeQuietlyRemoved() async throws {
        let store = try openStore()
        let items = RemoteItemStore(store: store)
        try await items.rememberConnection(id: account, provider: "s3", label: "Test bucket")
        _ = try await items.remember(file("mine.txt", identity: UUID()))

        XCTAssertThrowsError(
            try store.run("DELETE FROM provider_connections WHERE id = ?;",
                          [.text(account.uuidString)]))
        let untouched = try await items.count(in: account)
        XCTAssertEqual(untouched, 1)
    }

    /// The database refuses the wrong kind of value outright, rather than
    /// storing it and surprising somebody much later.
    func testAWordCannotBeStoredWhereANumberBelongs() throws {
        let store = try openStore()
        XCTAssertThrowsError(try store.run("""
            INSERT INTO provider_connections (id, provider, label, created_at)
            VALUES (?, ?, ?, ?);
            """, [.text("x"), .text("s3"), .text("label"), .text("later")]))
    }

    /// Giving the wrong number of values must be refused, not quietly accepted
    /// with one of them ignored — the row written would not be the row intended.
    ///
    /// The statement is a plain `SELECT` on purpose, and the message is checked
    /// rather than merely "something threw". An earlier version used an INSERT
    /// with values missing, which the database refused anyway because those
    /// columns cannot be empty — so the test passed whether the count was
    /// checked or not. Cross-review R-007 (finding 9).
    func testTheWrongNumberOfValuesIsRefused() throws {
        let store = try openStore()
        XCTAssertThrowsError(try store.run("SELECT ?, ?, ?;", [.text("only one")])) { error in
            let explanation = "\(error)"
            XCTAssertTrue(explanation.contains("takes 3 value(s) but 1 were given"),
                          "the refusal did not say what was actually wrong: \(explanation)")
        }
        // And the right number still works, so the check is not simply refusing
        // everything.
        XCTAssertNoThrow(try store.run("SELECT ?, ?, ?;",
                                       [.text("a"), .text("b"), .text("c")]))
    }

    // MARK: - R-007

    /// A rename must work on a file something else refers to.
    ///
    /// This was broken outright: the rename removed the old record and put back
    /// a new one, and the rule protecting a file from being deleted while a
    /// transfer refers to it refused the removal. So renaming a file that was
    /// being transferred failed. Changing where a file is was never a deletion.
    func testAFileCanBeRenamedWhileATransferRefersToIt() async throws {
        let store = try openStore()
        let items = RemoteItemStore(store: store)
        try await items.rememberConnection(id: account, provider: "s3", label: "Test bucket")
        let original = try await items.remember(file("busy.txt", identity: UUID()))

        try store.run("""
            INSERT INTO transfers (job, connection, item, state, journal_path, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """, [.text(UUID().uuidString), .text(account.uuidString), .text(original.id.uuidString),
                  .text("running"), .text("/tmp/journal"), .integer(0), .integer(0)])

        let moved = try await items.rename(
            connection: account, from: "busy.txt", to: "renamed.txt"
        ) { [account] previous in
            RemoteItem(id: previous?.id ?? UUID(), provider: "s3", connection: account,
                       remoteID: "renamed.txt", kind: .file, name: "renamed.txt",
                       contentGeneration: previous?.contentGeneration,
                       metadataGeneration: Generation("m-renamed"))
        }
        XCTAssertEqual(moved.id, original.id)
        XCTAssertEqual(moved.remoteID, "renamed.txt")

        // The transfer still points at the same file, which is the whole point.
        let stillLinked = try store.query(
            "SELECT item FROM transfers;") { $0.text(0) }.compactMap { $0 }
        XCTAssertEqual(stillLinked, [original.id.uuidString])
    }

    /// Describing a rename into the wrong account must be refused. Carrying it
    /// out would move another user's file record.
    func testARenameThatDescribesADifferentAccountIsRefused() async throws {
        let items = try await makeStore()
        let other = UUID()
        try await items.rememberConnection(id: other, provider: "s3", label: "Another bucket")
        _ = try await items.remember(file("mine.txt", identity: UUID()))

        do {
            _ = try await items.rename(connection: account, from: "mine.txt", to: "moved.txt") { _ in
                RemoteItem(id: UUID(), provider: "s3", connection: other,
                           remoteID: "moved.txt", kind: .file, name: "moved.txt")
            }
            XCTFail("a rename described against another account was accepted")
        } catch {}

        let untouched = try await items.item(connection: account, remoteID: "mine.txt")
        XCTAssertNotNil(untouched, "the original record was disturbed")
    }

    /// Renaming something that was never recorded must not be able to take over
    /// an existing file's identity — least of all one in another account.
    func testARenameOfSomethingUnknownCannotStealAnExistingIdentity() async throws {
        let items = try await makeStore()
        let other = UUID()
        try await items.rememberConnection(id: other, provider: "s3", label: "Another bucket")
        let theirs = try await items.remember(RemoteItem(
            id: UUID(), provider: "s3", connection: other, remoteID: "theirs.txt",
            kind: .file, name: "theirs.txt"))

        let mine = try await items.rename(
            connection: account, from: "never-seen.txt", to: "mine.txt"
        ) { [account] _ in
            // Deliberately offering somebody else's identity.
            RemoteItem(id: theirs.id, provider: "s3", connection: account,
                       remoteID: "mine.txt", kind: .file, name: "mine.txt")
        }

        XCTAssertNotEqual(mine.id, theirs.id, "one account's file took over another's identity")
        let stillTheirs = try await items.item(connection: other, remoteID: "theirs.txt")
        XCTAssertEqual(stillTheirs?.id, theirs.id)
        XCTAssertEqual(stillTheirs?.remoteID, "theirs.txt", "their record was moved")
    }

    /// Two spellings of the same accented letter are equal as far as Swift is
    /// concerned, and are two different files as far as a storage service is
    /// concerned. The storage service is right: they are different bytes.
    func testTwoSpellingsOfTheSameAccentAreTwoDifferentFiles() async throws {
        let items = try await makeStore()
        let precomposed = "caf\u{00E9}.txt"      // é as one character
        let decomposed  = "cafe\u{0301}.txt"     // e followed by an accent mark
        XCTAssertEqual(precomposed, decomposed, "Swift considers these equal, which is the trap")
        XCTAssertNotEqual(Array(precomposed.utf8), Array(decomposed.utf8))

        let first = try await items.remember(file(precomposed, identity: UUID()))
        let second = try await items.remember(file(decomposed, identity: UUID()))
        XCTAssertNotEqual(first.id, second.id, "two different files were merged into one")

        let stored = try await items.count(in: account)
        XCTAssertEqual(stored, 2)
        XCTAssertNotEqual(RemoteItemID(precomposed), RemoteItemID(decomposed))
        XCTAssertEqual(Set([RemoteItemID(precomposed), RemoteItemID(decomposed)]).count, 2)
    }

    /// A name with a zero byte in it must be stored as it is, not cut short.
    /// A shortened name is a DIFFERENT name, and could match a file already
    /// there and quietly take over its record.
    func testANameWithAZeroByteIsNotCutShort() async throws {
        let items = try await makeStore()
        _ = try await items.remember(file("report", identity: UUID()))
        let sneaky = "report\u{0000}backup"
        let second = try await items.remember(file(sneaky, identity: UUID()))

        let stored = try await items.count(in: account)
        XCTAssertEqual(stored, 2, "the longer name was cut short and took over the other record")
        let found = try await items.item(connection: account, remoteID: RemoteItemID(sneaky))
        XCTAssertEqual(found?.id, second.id)
        XCTAssertEqual(found?.remoteID.rawValue, sneaky)
    }
}

