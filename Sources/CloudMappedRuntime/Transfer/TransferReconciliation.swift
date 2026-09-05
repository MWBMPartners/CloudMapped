// =============================================================================
// CloudMapped — TransferReconciliation.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   What to do about a transfer that was interrupted and left a loose end.
//
//   The situation: the app sent a file, the laptop lid closed, and nobody knows
//   whether the file arrived. There are only four honest answers, and this
//   works out which one applies by ASKING THE DESTINATION rather than guessing.
//
//     it is already there   — nothing more to do
//     it is not there       — safe to send again
//     something is there but it is not what we sent — leave it alone and get help
//     the destination cannot tell us — leave it alone and get help
//
//   Notice what is missing from that list: "delete it and start again". §168 is
//   explicit that uncertainty must never resolve to deletion. Resume if safe,
//   retry if safe, set aside if uncertain, and delete only when it is PROVEN
//   that the thing is obsolete. None of the uncertain cases here prove that.
//
// WHY "SOMETHING ELSE IS THERE" IS NOT A REASON TO OVERWRITE
//   A partly-written file and somebody else's newer file look exactly the same
//   from here: a thing of unexpected size at the expected place. Overwriting the
//   first is tidy; overwriting the second destroys work. Since they cannot be
//   told apart, neither is overwritten (§254).
// =============================================================================

import Foundation
import CloudMappedCore

/// What recovery has decided to do about an interrupted transfer.
public enum RecoveryDecision: Sendable, Hashable, CustomStringConvertible {
    /// The file is at the destination and matches what was sent. Finished.
    case alreadyFinished(RemoteItemID)
    /// Nothing is at the destination, so sending it again cannot duplicate it.
    case safeToSendAgain(String)
    /// Something is there that we cannot account for, or the destination cannot
    /// tell us. Left exactly as it is, for a person to look at.
    case setAsideForAPerson(String)
    /// There was no loose end. Carry on normally.
    case nothingWasOutstanding

    public var description: String {
        switch self {
        case let .alreadyFinished(id): "already finished: \(id) is there and matches"
        case let .safeToSendAgain(why): "safe to send again: \(why)"
        case let .setAsideForAPerson(why): "set aside: \(why)"
        case .nothingWasOutstanding: "nothing was outstanding"
        }
    }

    /// Whether a person has to look at this before anything else happens.
    public var needsAPerson: Bool {
        if case .setAsideForAPerson = self { return true }
        return false
    }
}

/// Where the file was supposed to end up, as far as we can say.
///
/// THIS IS SUBTLER THAN IT LOOKS, and getting it wrong was a real defect.
///
/// After an interrupted upload, what do we actually know? We know the folder and
/// the name we asked for. We do NOT necessarily know the identifier the service
/// gave the file — because the reply carrying it is exactly the thing that never
/// came back.
///
/// Some services address a file by a name we chose, so the identifier is
/// knowable. Others hand out their own, and for those the only way to find out
/// whether the file arrived is to look in the folder for something by that name.
public enum ExpectedDestination: Sendable {
    /// The service addresses files by a name we chose, so we know exactly what
    /// to ask about. Object storage works this way.
    case knownIdentifier(RemoteItemID)
    /// The service hands out its own identifier, and the reply carrying it never
    /// arrived. All we have is the folder and the name we asked for.
    case nameInFolder(name: String, folder: RemoteItemID?)
}

/// Works out what happened to an interrupted transfer, by asking.
public enum TransferReconciliation {

    /// Asks the destination what it holds, and decides.
    ///
    /// - Parameters:
    ///   - expected: where the file was supposed to end up.
    ///   - expectedSizeBytes: how big it should be, when that is known. Without
    ///     it, a partly-written file cannot be told from a complete one — so
    ///     when it is absent, a file that IS there is set aside rather than
    ///     accepted. That is deliberately cautious: accepting a half-written
    ///     file as finished is how a user ends up with a corrupted backup they
    ///     believe is good.
    ///   - expectedChecksum: a fingerprint of the content, when one is known and
    ///     the provider reports one. Stronger evidence than size, and used in
    ///     preference to it.
    public static func decide(
        expected: ExpectedDestination,
        expectedSizeBytes: Int64?,
        expectedChecksum: String? = nil,
        asking provider: any StorageProvider
    ) async -> RecoveryDecision {
        switch expected {
        case let .knownIdentifier(id):
            return await decideAboutKnownLocation(
                id, expectedSizeBytes: expectedSizeBytes,
                expectedChecksum: expectedChecksum, asking: provider)
        case let .nameInFolder(name, folder):
            return await decideBySearchingFolder(
                name: name, folder: folder, expectedSizeBytes: expectedSizeBytes,
                expectedChecksum: expectedChecksum, asking: provider)
        }
    }

    private static func decideAboutKnownLocation(
        _ expected: RemoteItemID,
        expectedSizeBytes: Int64?,
        expectedChecksum: String?,
        asking provider: any StorageProvider
    ) async -> RecoveryDecision {
        let found: RemoteItem?
        do {
            found = try await provider.describe(expected)
        } catch let failure as ProviderError where failure.requiresReconciliation {
            return .setAsideForAPerson(
                "the destination could not say whether \(expected) is there (\(failure)). "
                + "Sending it again might create a second copy, and removing anything would "
                + "be a guess.")
        } catch {
            return .setAsideForAPerson(
                "asking the destination about \(expected) failed with \(error), so what "
                + "happened is still unknown")
        }

        guard let found else {
            return .safeToSendAgain("the destination says there is nothing at \(expected)")
        }
        return judge(found, at: expected,
                     expectedSizeBytes: expectedSizeBytes, expectedChecksum: expectedChecksum)
    }

    /// When the service hands out its own identifiers, the only way to find out
    /// is to look in the folder for something by that name.
    ///
    /// The three-way answer matters. Nothing there means it is safe to send
    /// again. Exactly one thing means judge it on size or fingerprint. MORE than
    /// one thing means a duplicate already exists — almost certainly created by
    /// an earlier attempt that sent the file twice — and that is a mess for a
    /// person to sort out, not for an automatic retry to make worse.
    private static func decideBySearchingFolder(
        name: String,
        folder: RemoteItemID?,
        expectedSizeBytes: Int64?,
        expectedChecksum: String?,
        asking provider: any StorageProvider
    ) async -> RecoveryDecision {
        guard provider.manifest.supports(.containers) else {
            return .setAsideForAPerson(
                "this service gives files its own identifiers and will not list a folder, so "
                + "there is no way to find out whether \"\(name)\" arrived. Sending it again "
                + "could create a second copy, so nothing is sent (§66).")
        }

        var matches: [RemoteItem] = []
        var pageToken: String? = nil
        var pagesRead = 0
        // A bound, so a service that keeps handing back pages cannot spin here
        // for ever. Running out of pages is reported honestly rather than
        // treated as "not found", because "I stopped looking" and "it is not
        // there" are very different things.
        let pageLimit = 1000
        repeat {
            do {
                let page = try await provider.listContainer(folder, pageToken: pageToken)
                matches.append(contentsOf: page.items.filter { $0.name == name })
                pageToken = page.nextPageToken
            } catch {
                return .setAsideForAPerson(
                    "could not look in the folder to see whether \"\(name)\" arrived: \(error)")
            }
            pagesRead += 1
        } while pageToken != nil && pagesRead < pageLimit

        if pageToken != nil {
            return .setAsideForAPerson(
                "gave up looking for \"\(name)\" after \(pagesRead) pages of the folder. "
                + "Not finding it here does not mean it is not there.")
        }

        switch matches.count {
        case 0:
            return .safeToSendAgain("nothing called \"\(name)\" is in the folder")
        case 1:
            return judge(matches[0], at: matches[0].remoteID,
                         expectedSizeBytes: expectedSizeBytes, expectedChecksum: expectedChecksum)
        default:
            return .setAsideForAPerson(
                "there are already \(matches.count) files called \"\(name)\" in that folder. "
                + "An earlier attempt probably sent it more than once. Which to keep is a "
                + "decision for a person, and nothing here will remove any of them (§168).")
        }
    }

    /// Judges one found file against what was sent.
    private static func judge(
        _ found: RemoteItem, at where_: RemoteItemID,
        expectedSizeBytes: Int64?, expectedChecksum: String?
    ) -> RecoveryDecision {
        // A fingerprint, when both sides have one, settles it outright.
        if let expectedChecksum, let actual = found.remoteChecksum {
            guard actual == expectedChecksum else {
                return .setAsideForAPerson(
                    "something is at \(where_) but its content does not match what was sent. "
                    + "It could be a half-written copy, or it could be somebody else's newer "
                    + "file — those look identical from here, so neither is overwritten (§254).")
            }
            return .alreadyFinished(where_)
        }

        // Otherwise the size is the only evidence available.
        guard let expectedSizeBytes else {
            return .setAsideForAPerson(
                "something is at \(where_), but we do not know how big the file should have "
                + "been, so there is no way to tell a complete copy from a half-written one")
        }
        guard let actualSize = found.sizeInBytes else {
            return .setAsideForAPerson(
                "something is at \(where_), but the destination will not say how big it is, "
                + "so there is no way to tell a complete copy from a half-written one")
        }
        guard actualSize == expectedSizeBytes else {
            return .setAsideForAPerson(
                "\(where_) is \(actualSize) bytes but should be \(expectedSizeBytes). "
                + "That is either a half-written copy or a different file, and those cannot "
                + "be told apart from here, so it is left exactly as it is.")
        }
        return .alreadyFinished(where_)
    }
}
