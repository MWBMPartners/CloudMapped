// =============================================================================
// CloudMapped — CloudMappedSchema.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The shape of CloudMapped's database, and the list of steps that build it.
//   Every change to the shape is a numbered step that is applied once and never
//   edited afterwards, so any database can be brought up to date from whatever
//   state it is in.
//
// WHY THE STEPS ARE NEVER EDITED
//   Somebody's database out there has already run step 1. Changing what step 1
//   does now means their database and a fresh one end up different shapes while
//   both claim to be version 1 — and every bug that follows is unreproducible.
//   A change is always a NEW step.
//
// WHAT IS DELIBERATELY NOT HERE YET
//   §155 lists seventeen kinds of thing the database might eventually hold:
//   users, devices, client applications, endpoint grants, provider connections,
//   endpoints, remote items, sync anchors, content versions, metadata versions,
//   transfers, sync jobs, conflicts, profiles, policy, entitlement cache and
//   history.
//
//   Three of them are built here, because three of them have code that actually
//   uses them today. The other fourteen are not, and inventing tables nothing
//   reads would be building a shape before knowing what has to fit in it — then
//   discovering, once something does use them, that the shape is wrong and the
//   data already stored in it has to be migrated. An empty table is not
//   progress; it is a guess with a schema version attached.
// =============================================================================

import Foundation
import CloudMappedCore

/// CloudMapped's database shape, and how to build it.
public enum CloudMappedSchema {

    /// Every step, in order. **Append only. Never edit an existing entry.**
    public static let ledger = MigrationPlanner(migrations: [
        Migration(id: 1, name: "connections, remote items and transfers"),
        Migration(id: 2, name: "one owner at a time for each transfer"),
        Migration(id: 3, name: "enough about a transfer to pick it up again"),
        Migration(id: 4, name: "setting a transfer aside for a person"),
        Migration(id: 5, name: "what runs next, and when"),
        Migration(id: 6, name: "which SSH servers we have met before"),
    ])

    /// The version a fresh build produces.
    public static var currentVersion: Int { ledger.targetVersion }

    /// Brings a database up to date.
    ///
    /// Each step runs in its own transaction and moves the recorded version in
    /// the SAME transaction, so a machine that dies half-way leaves a database
    /// whose recorded version genuinely matches its shape.
    @discardableResult
    public static func bringUpToDate(
        _ store: SQLiteStore, destructiveStepsApproved: Bool = false
    ) throws -> [Migration] {
        try store.migrate(using: ledger, destructiveStepsApproved: destructiveStepsApproved) { step, db in
            switch step.id {
            case 1: try applyFirstStep(to: db)
            case 2: try applySecondStep(to: db)
            case 3: try applyThirdStep(to: db)
            case 4: try applyFourthStep(to: db)
            case 5: try applyFifthStep(to: db)
            case 6: try applySixthStep(to: db)
            default:
                // A step in the ledger with no code behind it would advance the
                // version and change nothing, so the database would claim a
                // shape it does not have. Failing here is the only safe answer.
                throw SQLiteStore.StoreError.sql(
                    "step \(step.id) (\(step.name)) is listed but has no instructions")
            }
        }
    }

    /// Step 6: which SSH servers we have met before.
    ///
    /// When you connect to an SSH server it proves who it is with a key. The
    /// first time, you have nothing to compare it against. Every time after, you
    /// do — and a key that has CHANGED means either the server was rebuilt, or
    /// something is standing in the middle pretending to be it. §160 says never
    /// silently accept that.
    ///
    /// You cannot notice a change without remembering what you saw. This is
    /// where it is remembered.
    ///
    /// **CloudMapped's own record, not the user's.** The estate's existing code
    /// lets the `ssh` command read and write `~/.ssh/known_hosts`, so the app
    /// silently edits a file shared with the user's own sessions and has no way
    /// to show them a fingerprint or explain a change. Keeping our own means we
    /// can do both, and means CloudMapped never alters something the user
    /// maintains by hand.
    private static func applySixthStep(to db: SQLiteStore) throws {
        try db.execute("""
            CREATE TABLE ssh_known_hosts (
                host          TEXT    NOT NULL,
                port          INTEGER NOT NULL,
                algorithm     TEXT    NOT NULL,
                public_key    TEXT    NOT NULL,
                fingerprint   TEXT    NOT NULL,
                first_seen_at INTEGER NOT NULL,
                last_seen_at  INTEGER NOT NULL,
                PRIMARY KEY (host, port, algorithm)
            ) STRICT;
            """)
    }

    /// Step 5: what runs next, and when.
    ///
    /// Until now nothing decided the order of anything. There was machinery to
    /// carry out one job safely once something had chosen it, and nothing to do
    /// the choosing — so a save the user is waiting for would have queued behind
    /// a housekeeping sweep purely because the sweep was created first.
    ///
    /// The "not before" time is what makes trying again durable. Without it, a
    /// job told to wait thirty seconds forgets that the moment the app closes,
    /// and comes back immediately on the next start — hammering a service that
    /// had just asked to be left alone.
    private static func applyFifthStep(to db: SQLiteStore) throws {
        try db.execute("ALTER TABLE transfers ADD COLUMN priority TEXT NOT NULL DEFAULT 'normal';")
        try db.execute("ALTER TABLE transfers ADD COLUMN not_before INTEGER;")
        try db.execute("ALTER TABLE transfers ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0;")
        // The queue's own question — "what should run next?" — asked constantly,
        // so it should not mean reading every transfer ever recorded.
        try db.execute("""
            CREATE INDEX transfers_runnable
                ON transfers (set_aside_at, state, not_before, priority, created_at);
            """)
    }

    /// Step 4: setting a transfer aside for a person.
    ///
    /// §168's ladder is: carry on if it is safe, try again if it is safe, SET IT
    /// ASIDE if it is uncertain, and remove something only when it is proven to
    /// be obsolete. The third rung had nowhere to live. Recovery could work out
    /// that a job needed a person, but nothing wrote that down — so the next
    /// startup asked the destination all over again, reached the same
    /// conclusion, and reported it again, for ever.
    ///
    /// Worse, nobody could see the list. A file that CloudMapped had quietly
    /// given up on looked exactly like a file it had never been asked about.
    private static func applyFourthStep(to db: SQLiteStore) throws {
        try db.execute("ALTER TABLE transfers ADD COLUMN set_aside_at INTEGER;")
        // Written for a PERSON to read, not for code to parse. If somebody has
        // to be asked what to do about their own file, they are owed a plain
        // account of what was found and what was deliberately not done to it.
        try db.execute("ALTER TABLE transfers ADD COLUMN set_aside_reason TEXT;")
        try db.execute("CREATE INDEX transfers_set_aside ON transfers (set_aside_at);")
    }

    /// Step 3: enough about a transfer to pick it up again after a crash.
    ///
    /// The list of transfers could say a job was unfinished, but not what it was
    /// doing — so nothing could actually resume it. Knowing "job 4 was
    /// interrupted" is useless without knowing what file was going where, how
    /// big it should be, and how carefully the result had to be checked.
    ///
    /// Recording the fingerprint here matters most. Without it, recovery cannot
    /// tell the file it sent from a file of the same name and length that was
    /// already there — and mistaking the second for the first records a transfer
    /// that never happened.
    private static func applyThirdStep(to db: SQLiteStore) throws {
        try db.execute("ALTER TABLE transfers ADD COLUMN operation TEXT NOT NULL DEFAULT 'upload';")
        // Where it was going. The name and folder are what we asked for; the
        // identifier is what the service called it, which for an interrupted
        // upload is often unknown — that is the whole reason both are kept.
        try db.execute("ALTER TABLE transfers ADD COLUMN target_name TEXT;")
        try db.execute("ALTER TABLE transfers ADD COLUMN target_container TEXT;")
        try db.execute("ALTER TABLE transfers ADD COLUMN target_identifier TEXT;")
        try db.execute("ALTER TABLE transfers ADD COLUMN source_size_bytes INTEGER;")
        try db.execute("ALTER TABLE transfers ADD COLUMN source_checksum TEXT;")
        try db.execute("ALTER TABLE transfers ADD COLUMN verification TEXT NOT NULL DEFAULT 'standard';")
    }

    /// Step 2: who currently owns each transfer.
    ///
    /// §65 rule 4: a job is carried out by exactly one process at a time. Without
    /// this, the app, a background service and a Finder extension could each
    /// pick up the same job after a restart and all send the same file — which
    /// is how a user ends up with three copies, or with three attempts racing
    /// each other's recovery and none of them able to say what happened.
    ///
    /// An ADDED step rather than a change to step 1, because somebody's database
    /// has already run step 1. Editing it now would mean their database and a
    /// fresh one end up different shapes while both claim to be version 1, and
    /// every bug after that is unreproducible.
    private static func applySecondStep(to db: SQLiteStore) throws {
        // Who holds it. Empty means nobody.
        try db.execute("ALTER TABLE transfers ADD COLUMN owner TEXT;")
        // When their claim runs out. A process that dies cannot release its own
        // claim, so a claim that is never renewed has to expire on its own or
        // the job would be stuck for ever.
        try db.execute("ALTER TABLE transfers ADD COLUMN owner_expires_at INTEGER;")
        // How many times this job has been claimed, counting up and never
        // resetting.
        //
        // This is the part that makes an expired claim safe to take over. The
        // awkward case is not a process that died — it is one that is merely
        // slow, still alive, and about to carry on working on a job somebody
        // else has now taken. The number lets the slow one find out: it holds
        // the number it was given, and anything it tries to do is checked
        // against the current one. A stale number means it lost the job while
        // it was not looking, and it stops.
        try db.execute("ALTER TABLE transfers ADD COLUMN claim_number INTEGER NOT NULL DEFAULT 0;")
        try db.execute("CREATE INDEX transfers_by_owner ON transfers (owner, owner_expires_at);")
    }

    /// Step 1: the three kinds of record that code actually uses today.
    private static func applyFirstStep(to db: SQLiteStore) throws {
        // WHY `STRICT`: without it SQLite will happily store the word "later" in
        // a column meant for a number, and the mistake surfaces much later as
        // something unrelated. With it, the wrong kind of value is refused at
        // the point it is written.

        // An account at a provider. Two accounts at the same provider are
        // different scopes and must never be merged (§42), which is why the
        // connection appears in every other table below.
        try db.execute("""
            CREATE TABLE provider_connections (
                id          TEXT    PRIMARY KEY NOT NULL,
                provider    TEXT    NOT NULL,
                label       TEXT    NOT NULL,
                created_at  INTEGER NOT NULL
            ) STRICT;
            """)

        // A file or folder as we last saw it.
        //
        // The `identity` column is the point of the whole table. §73 forbids
        // treating a file's location as its identity, and for a service like S3
        // the location is all the service itself offers — so the lasting
        // identity has to be ours, written down here, and carried across a
        // rename by updating `remote_id` while leaving `identity` alone.
        try db.execute("""
            CREATE TABLE remote_items (
                identity             TEXT    PRIMARY KEY NOT NULL,
                connection           TEXT    NOT NULL
                                     REFERENCES provider_connections(id) ON DELETE RESTRICT,
                provider             TEXT    NOT NULL,
                remote_id            TEXT    NOT NULL,
                parent_remote_id     TEXT,
                kind                 TEXT    NOT NULL,
                name                 TEXT    NOT NULL,
                size_bytes           INTEGER,
                content_generation   TEXT,
                metadata_generation  TEXT,
                remote_checksum      TEXT,
                last_seen_at         INTEGER NOT NULL
            ) STRICT;
            """)

        // ONE identity per location, enforced by the database rather than by
        // careful code. Cross-review R-006 found two live files sharing one
        // identity because the in-memory version had no such rule; a unique
        // index makes that impossible rather than merely unlikely.
        try db.execute("""
            CREATE UNIQUE INDEX remote_items_one_per_location
                ON remote_items (connection, remote_id);
            """)
        // Listing a folder's contents is the commonest question asked of this
        // table, so it is worth an index of its own.
        try db.execute("""
            CREATE INDEX remote_items_by_parent
                ON remote_items (connection, parent_remote_id);
            """)

        // A transfer that is under way, or was when the machine last stopped.
        //
        // The blow-by-blow record of what a transfer did lives in its own
        // append-only file (§65), because that file survives a crash mid-write
        // in a way a database row does not. What lives HERE is the register: one
        // row per job, saying it exists and where its file is. Without it,
        // finding unfinished work after a crash means guessing from a directory
        // listing.
        try db.execute("""
            CREATE TABLE transfers (
                job           TEXT    PRIMARY KEY NOT NULL,
                connection    TEXT    NOT NULL
                              REFERENCES provider_connections(id) ON DELETE RESTRICT,
                item          TEXT    REFERENCES remote_items(identity) ON DELETE RESTRICT,
                state         TEXT    NOT NULL,
                journal_path  TEXT    NOT NULL,
                created_at    INTEGER NOT NULL,
                updated_at    INTEGER NOT NULL
            ) STRICT;
            """)
        // "What was still running when we stopped?" is the question recovery
        // asks first, so it should not require reading every row ever written.
        try db.execute("CREATE INDEX transfers_by_state ON transfers (state);")
    }
}

// MARK: - Why deleting a connection is deliberately awkward

// The two `ON DELETE RESTRICT` rules above mean an account cannot be removed
// while records still point at it. The tempting alternative — remove the account
// and let everything belonging to it disappear with it — is a bad trade here.
//
// Those records ARE the identities. Throw them away and reconnecting the same
// account afterwards produces a fresh identity for every file, so everything
// looks new: re-downloaded, re-uploaded, or in the worst case treated as a
// deletion followed by a creation. Making the removal explicit means somebody
// has to decide what happens to the records, which is the decision §254 wants
// made deliberately rather than as a side effect.
