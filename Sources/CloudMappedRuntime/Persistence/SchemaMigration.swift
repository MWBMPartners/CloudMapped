// =============================================================================
// CloudMapped — SchemaMigration.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   How the database changes shape between versions, and the rules that stop a
//   change from losing anyone's data.
//
// DETAILED:
//   §154's migrations and §157's schema versioning. Deliberately storage-engine
//   agnostic: this is the migration LEDGER and its invariants, not SQL. SQLite
//   is a reasonable default (§154) but the rules below hold whatever backs it,
//   and keeping them separate means the engine can be replaced without
//   relitigating them.
//
//   §156 is the rule that shapes everything here: **metadata corruption must
//   never lead to destructive guesses.** A migration that cannot be applied
//   cleanly stops; it does not improvise. A database from a FUTURE version is
//   refused outright rather than opened optimistically, because an older build
//   silently writing to a newer schema is how data is destroyed by a downgrade.
// =============================================================================

import Foundation

/// A single forward step in the schema's history.
public struct Migration: Sendable, Hashable, Identifiable {
    /// The version this migration produces. Versions are contiguous from 1.
    public let id: Int
    public let name: String
    /// Whether applying this step can lose information that a previous version
    /// could represent.
    ///
    /// §202 requires owner approval before a destructive migration, and the
    /// dev-team migration gate requires a verified backup — "git revert undoes
    /// code, it does not undo data". Marking it here is what lets the runtime
    /// refuse to run one unattended.
    public let isDestructive: Bool

    public init(id: Int, name: String, isDestructive: Bool = false) {
        self.id = id
        self.name = name
        self.isDestructive = isDestructive
    }
}

/// Why a migration plan was refused.
public enum MigrationRefusal: Error, Sendable, Hashable, CustomStringConvertible {
    /// The database was written by a NEWER build.
    ///
    /// Refused rather than opened. §157 requires unknown incompatible versions
    /// to fail safely, and an older build writing to a newer schema is how a
    /// downgrade destroys data it does not understand.
    case databaseIsNewerThanThisBuild(found: Int, supported: Int)
    /// The migration ledger has a hole, so the path cannot be walked.
    case missingMigration(version: Int)
    /// Two migrations claim the same version.
    case duplicateMigration(version: Int)
    /// A destructive step was reached without explicit authorisation.
    case destructiveStepRequiresApproval(version: Int, name: String)
    /// The recorded version is not a version this schema ever had.
    case impossibleVersion(Int)

    public var description: String {
        switch self {
        case let .databaseIsNewerThanThisBuild(found, supported):
            "the database is at schema \(found) but this build understands only \(supported); "
            + "refusing to open it, because writing an older schema over a newer one destroys data"
        case let .missingMigration(v): "no migration produces schema version \(v) — the ledger has a hole"
        case let .duplicateMigration(v): "two migrations both claim to produce version \(v)"
        case let .destructiveStepRequiresApproval(v, n):
            "migration \(v) (\(n)) is destructive and needs explicit approval and a verified backup"
        case let .impossibleVersion(v): "schema version \(v) is not a version this database ever had"
        }
    }
}

/// Plans the path from a database's current version to the build's target.
public struct MigrationPlanner: Sendable {
    public let migrations: [Migration]

    public init(migrations: [Migration]) {
        self.migrations = migrations.sorted { $0.id < $1.id }
    }

    /// The schema version this build understands. Zero when there are none.
    public var targetVersion: Int { migrations.last?.id ?? 0 }

    /// Structural problems with the ledger itself, independent of any database.
    ///
    /// Checked separately so a malformed ledger is a build-time bug rather than
    /// something discovered mid-migration on a user's data.
    public func ledgerProblems() -> [MigrationRefusal] {
        var problems: [MigrationRefusal] = []
        var seen = Set<Int>()
        for m in migrations where !seen.insert(m.id).inserted {
            problems.append(.duplicateMigration(version: m.id))
        }
        // Version 0 means "no migrations applied", so it cannot BE a migration.
        // A ledger containing id 0 previously validated clean and then silently
        // omitted that step when planning from a fresh database (R-005).
        for m in migrations where m.id < 1 {
            problems.append(.impossibleVersion(m.id))
        }
        // Contiguity by walking the sorted ledger rather than enumerating up to
        // the largest id, which mishandles negative entries.
        if let first = migrations.first, first.id > 1 {
            problems.append(.missingMigration(version: 1))
        }
        for (a, b) in zip(migrations, migrations.dropFirst()) where b.id > a.id + 1 {
            problems.append(.missingMigration(version: a.id + 1))
        }
        return problems
    }

    /// The steps needed to bring `currentVersion` up to `targetVersion`.
    ///
    /// - Parameter destructiveStepsApproved: whether the owner has authorised
    ///   destructive steps for this run. Defaults to `false`, so an unattended
    ///   run cannot perform one by omission (§202).
    public func plan(
        from currentVersion: Int,
        destructiveStepsApproved: Bool = false
    ) -> Result<[Migration], MigrationRefusal> {
        if currentVersion < 0 { return .failure(.impossibleVersion(currentVersion)) }
        if let problem = ledgerProblems().first { return .failure(problem) }

        if currentVersion > targetVersion {
            return .failure(.databaseIsNewerThanThisBuild(
                found: currentVersion, supported: targetVersion))
        }

        let steps = migrations.filter { $0.id > currentVersion }
        if !destructiveStepsApproved, let destructive = steps.first(where: \.isDestructive) {
            return .failure(.destructiveStepRequiresApproval(
                version: destructive.id, name: destructive.name))
        }
        return .success(steps)
    }
}
