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

/// What sending the file again might cost, if the answer we got was wrong.
///
/// "Nothing is there" is an answer from a service at a moment in time. It is not
/// a promise that the original request, which never answered, will not finish a
/// second later. So the question is not only "is it there?" but "what happens if
/// it turns up after we send it again?".
public enum ResendRisk: Sendable, Hashable {
    /// The file goes to a place we chose, so sending it again writes over the
    /// same place. If the original request lands late, it replaces the same
    /// content with the same content. Nothing is duplicated.
    case repeatingIsHarmless
    /// The service gives every upload its own identity. If the original request
    /// lands after we have sent it again, there are two files and the user did
    /// not ask for either of them twice.
    case couldLeaveTwoCopies
}

/// What recovery has decided to do about an interrupted transfer.
public enum RecoveryDecision: Sendable, Hashable, CustomStringConvertible {
    /// The file is at the destination and matches what was sent. Finished.
    case alreadyFinished(RemoteItemID)
    /// Nothing is at the destination.
    case safeToSendAgain(why: String, risk: ResendRisk)
    /// Something is there that we cannot account for, or the destination cannot
    /// tell us. Left exactly as it is, for a person to look at.
    case setAsideForAPerson(String)
    /// There was no loose end. Carry on normally.
    case nothingWasOutstanding

    public var description: String {
        switch self {
        case let .alreadyFinished(id): "already finished: \(id) is there and matches"
        case let .safeToSendAgain(why, risk):
            "nothing is there (\(why)); sending again "
            + (risk == .repeatingIsHarmless ? "replaces the same place" : "could leave two copies")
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
    /// - Parameter acceptableEvidence: how strong the evidence has to be before
    ///   a file found at the destination is accepted as the one we sent. This is
    ///   the job's own requested verification level, and it is NOT a detail.
    ///
    ///   Consider the sequence: the intention is written down, the machine dies
    ///   BEFORE the upload is even sent, and there was already an older file of
    ///   the same name and the same length at the destination. Judging by size
    ///   alone, recovery finds it, calls the job finished, and records a
    ///   transfer that never happened. The user's file is not backed up and
    ///   CloudMapped says it is — the worst outcome available. Cross-review
    ///   R-008 found exactly this.
    ///
    ///   So size on its own only settles it for a job that explicitly asked for
    ///   the weakest standard. Anything stronger needs a fingerprint or at least
    ///   the service's own marker for the content.
    public static func decide(
        expected: ExpectedDestination,
        expectedSizeBytes: Int64?,
        expectedChecksum: String? = nil,
        expectedContentMarker: Generation? = nil,
        acceptableEvidence: VerificationLevel = .standard,
        asking provider: any StorageProvider
    ) async -> RecoveryDecision {
        let wanted = Evidence(
            sizeBytes: expectedSizeBytes, checksum: expectedChecksum,
            contentMarker: expectedContentMarker, acceptable: acceptableEvidence)
        switch expected {
        case let .knownIdentifier(id):
            return await decideAboutKnownLocation(id, wanted: wanted, asking: provider)
        case let .nameInFolder(name, folder):
            return await decideBySearchingFolder(
                name: name, folder: folder, wanted: wanted, asking: provider)
        }
    }

    /// What we know about what was sent, and how sure we have to be.
    struct Evidence: Sendable {
        let sizeBytes: Int64?
        let checksum: String?
        let contentMarker: Generation?
        let acceptable: VerificationLevel
    }

    private static func decideAboutKnownLocation(
        _ expected: RemoteItemID, wanted: Evidence, asking provider: any StorageProvider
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
            // A place we chose, so sending it again writes over the same place.
            return .safeToSendAgain(
                why: "the destination says there is nothing at \(expected)",
                risk: .repeatingIsHarmless)
        }
        // The destination was asked about one thing and must answer about that
        // thing. A reply about something else is not an answer.
        guard found.remoteID == expected else {
            return .setAsideForAPerson(
                "asked the destination about \(expected) and it described \(found.remoteID) "
                + "instead, so nothing here can be relied on")
        }
        return judge(found, at: expected, wanted: wanted)
    }

    /// When the service hands out its own identifiers, the only way to find out
    /// is to look in the folder for something by that name.
    ///
    /// The three-way answer matters. Nothing there means it is safe to send
    /// again — though on this kind of service that carries a real risk, which is
    /// reported rather than hidden. Exactly one thing means judge it. MORE than
    /// one means a duplicate already exists, almost certainly from an earlier
    /// attempt, and that is a mess for a person to sort out rather than for an
    /// automatic retry to make worse.
    private static func decideBySearchingFolder(
        name: String, folder: RemoteItemID?, wanted: Evidence,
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
            return .safeToSendAgain(
                why: "nothing called \"\(name)\" is in the folder",
                // A listing is a snapshot. The request that never answered could
                // still be on its way, and on a service that gives every upload
                // its own identity, a late arrival means two files.
                risk: .couldLeaveTwoCopies)
        case 1:
            return judge(matches[0], at: matches[0].remoteID, wanted: wanted)
        default:
            return .setAsideForAPerson(
                "there are already \(matches.count) files called \"\(name)\" in that folder. "
                + "An earlier attempt probably sent it more than once. Which to keep is a "
                + "decision for a person, and nothing here will remove any of them (§168).")
        }
    }

    /// Judges one found file against what was sent, to the standard the job asked for.
    private static func judge(
        _ found: RemoteItem, at where_: RemoteItemID, wanted: Evidence
    ) -> RecoveryDecision {
        // Work out how strong the evidence actually is, strongest first.
        if let expected = wanted.checksum, let actual = found.remoteChecksum {
            guard actual == expected else {
                return .setAsideForAPerson(
                    "something is at \(where_) but its content does not match what was sent. "
                    + "It could be a half-written copy, or it could be somebody else's newer "
                    + "file — those look identical from here, so neither is overwritten (§254).")
            }
            return .alreadyFinished(where_)     // fingerprint: strong evidence
        }

        if let expected = wanted.contentMarker, let actual = found.contentGeneration {
            guard actual == expected else {
                return .setAsideForAPerson(
                    "something is at \(where_) but the service's own marker for its content "
                    + "does not match the one recorded for what was sent")
            }
            // The service's marker: middling evidence. Enough for a job that
            // asked for that standard, not for one that asked for a fingerprint.
            guard wanted.acceptable <= .standard || wanted.acceptable == .automatic else {
                return .setAsideForAPerson(
                    "\(where_) matches the service's own marker, but this job asked for the "
                    + "content to be checked against a fingerprint and none is available")
            }
            return .alreadyFinished(where_)
        }

        // Only the size is left, and it is weak evidence. Two different files of
        // the same length are indistinguishable by it.
        guard wanted.acceptable == .basic else {
            return .setAsideForAPerson(
                "something is at \(where_), but the only thing that can be compared is its "
                + "length — and two different files of the same length look identical by that "
                + "measure. It could be the file we sent, a half-written copy, or a file that "
                + "was already there before this job started. This job asked for a stronger "
                + "check than length, so nothing is assumed and nothing is touched (§254).")
        }
        guard let expectedSize = wanted.sizeBytes else {
            return .setAsideForAPerson(
                "something is at \(where_), but we do not know how big the file should have "
                + "been, so there is nothing to compare at all")
        }
        guard let actualSize = found.sizeInBytes else {
            return .setAsideForAPerson(
                "something is at \(where_), but the destination will not say how big it is")
        }
        guard actualSize == expectedSize else {
            return .setAsideForAPerson(
                "\(where_) is \(actualSize) bytes but should be \(expectedSize). That is "
                + "either a half-written copy or a different file, and those cannot be told "
                + "apart from here, so it is left exactly as it is.")
        }
        return .alreadyFinished(where_)
    }
}
