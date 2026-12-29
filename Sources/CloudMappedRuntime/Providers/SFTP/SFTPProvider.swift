// =============================================================================
// CloudMapped — SFTPProvider.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The second real storage provider. Everything else in this folder is a piece
//   of the machine — the wire format, the messages, the identity check, the
//   sign-in. This assembles them into something that can answer CloudMapped's
//   questions: list a folder, upload a file, download it, rename it, delete it.
//
// THE AWKWARD TRUTHS ABOUT SFTP, WHICH THIS FILE HAS TO ABSORB
//
//   1. A WRITE GOES STRAIGHT TO THE FINAL NAME. There is no staging step. So an
//      interruption leaves a half-written file sitting where the finished one
//      should be, looking complete and being useless — and if the user had
//      asked to remove their local copy afterwards, that is the only copy.
//
//      The answer is to write to a temporary name and rename into place at the
//      end. A rename either happens or does not, so an interruption leaves the
//      original untouched and some rubbish to clear up. That is the trade §254
//      asks for, and it is only available to code we control — which is a large
//      part of why this was written rather than shelled out to.
//
//   2. THERE IS NO CHECKSUM. Version 3 offers a size and a time accurate to the
//      second, and nothing else. Two edits inside one second ending at the same
//      length are indistinguishable. So `remoteChecksum` is not claimed, and
//      the fingerprint a transfer needs has to be worked out on the way past.
//
//   3. THERE IS NO LASTING IDENTIFIER. A file is addressed by its path, and §73
//      forbids treating a path as an identity. Exactly as with S3, the identity
//      has to be CloudMapped's own.
//
//   4. RENAMING ONTO AN EXISTING NAME FAILS rather than replacing. Inconvenient,
//      and the safe behaviour — it is what stops an upload quietly destroying
//      somebody's file. Where the server offers the replacing form, that is used
//      only where replacing is genuinely what was asked for.
//
// WHAT HAS NOT HAPPENED
//   Everything below the provider — the wire format, the messages, the whole
//   conversation — is driven against Apple's own SFTP server on every test run.
//   The provider itself is tested the same way. What has NOT happened is a run
//   against a real server over a real network, because there is none here.
// =============================================================================

import Foundation
import CloudMappedCore

/// A storage provider speaking SFTP version 3.
public struct SFTPProvider: StorageProvider {

    public static let identifier: ProviderIdentifier = "sftp"

    public let manifest: ProviderManifest
    private let talk: SFTPConversation
    /// What keeps every operation inside the chosen folder. Not a text check —
    /// it asks the server where a path actually lands. See `SFTPConfinement`.
    private let confinement: SFTPConfinement
    private let connectionID: UUID
    /// Which stable identity belongs to which path.
    ///
    /// Shared with S3 rather than written again, because the rule about what a
    /// rename does to an identity must not exist in two places that can drift.
    /// With a database behind it, identities survive the app closing; without
    /// one they last as long as the session — but they are consistent either
    /// way, which they were not before. Cross-review R-011 (finding 6).
    private let identities: PathIdentityMap
    /// Whether the server offers the rename that replaces what is already there.
    private let canReplaceOnRename: Bool
    /// Somewhere to put a listing that is still being read.
    private let openListings = OpenListings()

    public init(
        conversation: SFTPConversation,
        root: SFTPFilename,
        connectionID: UUID,
        canReplaceOnRename: Bool = false,
        identities: RemoteItemStore? = nil,
        supportState: ProviderSupportState = .experimental
    ) {
        self.talk = conversation
        self.confinement = SFTPConfinement(talk: conversation, chosen: root)
        self.connectionID = connectionID
        self.canReplaceOnRename = canReplaceOnRename
        self.identities = PathIdentityMap(connection: connectionID, durable: identities)
        self.manifest = ProviderManifest(
            id: Self.identifier,
            displayName: "SFTP",
            // The same seven S3 declares, and for the same reasons. Only what a
            // caller can actually invoke through `StorageProvider`, per ADR-0015.
            //
            //   `quota`          — version 3 has no way to ask. A server may
            //                      offer an extension for it; most do not, and a
            //                      capability that holds against some servers and
            //                      not others is a trap.
            //   `remoteChecksum` — version 3 has none at all. A size and a
            //                      whole-second timestamp are not a fingerprint.
            supportedOperations: [
                .upload, .download, .rename, .delete, .containers, .nestedFolders, .ranges,
            ],
            apiProvenance: .officialDocumented,
            supportState: supportState)
    }

    /// The space of paths under the chosen folder, as the SERVER says it is.
    ///
    /// Worked out on first use and then kept, so this costs one extra exchange
    /// per session rather than one per operation.
    private func space() async throws -> SFTPPathSpace {
        try await confinement.space()
    }

    /// Turns an identifier from a caller into a path we have checked is inside
    /// the chosen folder.
    private func checked(_ item: RemoteItemID) async throws -> SFTPFilename {
        guard let path = SFTPFilename(addressableForm: item.rawValue) else {
            // A path we cannot even read is not "not found" — it is a question
            // we refuse to ask, because asking would reach outside the area the
            // user chose (§75).
            throw ProviderError.permissionDenied
        }
        return try await confinement.check(path)
    }

    // MARK: - What is actually there

    public func describe(_ item: RemoteItemID) async throws -> RemoteItem? {
        let path = try await checked(item)
        do {
            // WITHOUT following a shortcut, so a shortcut is reported as itself
            // rather than as whatever it points at.
            let attributes = try await talk.askForAttributes {
                SFTPRequest.statWithoutFollowingLinks(id: $0, path: path)
            }
            return try await record(path: path, attributes: attributes)
        } catch let problem as SFTPConversationError {
            if case let .theServerSaid(code, _) = problem, code == .noSuchFile { return nil }
            throw Self.translate(problem, item: item)
        }
    }

    // MARK: - Listing

    public func listContainer(_ container: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        // Carrying on from a page means carrying on from a position the SERVER
        // is holding, so the token has to name that. It is checked against what
        // we actually handed out — a token we did not issue is refused rather
        // than quietly restarting, because restarting would re-report every file
        // as new and a sync acting on that could re-transfer everything.
        let handle: [UInt8]
        if let pageToken {
            guard let known = await openListings.take(pageToken, ofFolder: container) else {
                throw ProviderError.invalidPageToken(pageToken)
            }
            handle = known
        } else {
            let folder: SFTPFilename
            if let container {
                folder = try await checked(container)
            } else {
                folder = try await space().root
            }
            do {
                handle = try await talk.askForAHandle {
                    SFTPRequest.openDirectory(id: $0, path: folder)
                }
            } catch let problem as SFTPConversationError {
                throw Self.translate(problem, item: container)
            }
        }

        let batch: [SFTPDirectoryEntry]?
        do {
            batch = try await talk.askForNames { SFTPRequest.readDirectory(id: $0, handle: handle) }
        } catch let problem as SFTPConversationError {
            await openListings.finished(with: handle, closing: talk)
            throw Self.translate(problem, item: container)
        }

        guard let batch, !batch.isEmpty else {
            // That is everything. The server's own position is let go of here —
            // a server keeps only so many open at once, and abandoning them is
            // how a long-running app stops being able to list anything.
            await openListings.finished(with: handle, closing: talk)
            return ItemPage(items: [], nextPageToken: nil)
        }

        let items = try await entries(batch, inFolder: container)
        let token = await openListings.remember(handle, of: container, closingOldWith: talk)
        return ItemPage(items: items, nextPageToken: token)
    }

    /// Turns one batch of directory entries into items.
    ///
    /// ONLY TWO ENTRIES ARE EVER DROPPED: the one for the current folder and the
    /// one for the folder above. They are not contents, and listing them would
    /// have a sync try to copy a folder into itself.
    ///
    /// Anything else that fails a check FAILS THE WHOLE LISTING. §160 says a name
    /// from a server is untrusted, and a name with a separator in it or one that
    /// steps back up is refused — but refusing it is not the same as pretending
    /// it was not there. Quietly leaving it out returns a listing that reads as
    /// complete and is short, and the caller then treats the missing file as
    /// deleted and removes the local copy. A listing that cannot be given in full
    /// is an error, not a shorter listing. Cross-review R-011 (finding 10).
    private func entries(
        _ batch: [SFTPDirectoryEntry], inFolder container: RemoteItemID?
    ) async throws -> [RemoteItem] {
        let paths = try await space()
        let folder: SFTPFilename
        if let container, let path = SFTPFilename(addressableForm: container.rawValue) {
            folder = path
        } else {
            folder = paths.root
        }

        var items: [RemoteItem] = []
        for entry in batch {
            let name = entry.filename.displayName
            if name == "." || name == ".." { continue }
            guard entry.filename.isSafeAsASingleName,
                  let full = paths.path(for: entry.filename, inside: folder) else {
                throw ProviderError.integrityFailure(
                    detail: "the server listed a name that cannot be used as one: "
                        + entry.filename.addressableForm)
            }
            items.append(try await record(path: full, attributes: entry.attributes))
        }
        return items
    }

    // MARK: - Upload

    public func upload(
        _ source: any PayloadSource,
        name: String,
        to container: RemoteItemID?,
        maximumChunkBytes: Int
    ) async throws -> RemoteItem {
        guard maximumChunkBytes > 0 else {
            throw ProviderError.itemTooLarge(limitInBytes: Int64(maximumChunkBytes))
        }
        let wanted = SFTPFilename(name)
        guard wanted.isSafeAsASingleName else { throw ProviderError.invalidName(name) }

        let paths = try await space()
        let folder: SFTPFilename?
        if let container {
            folder = try await checked(container)
        } else {
            folder = nil
        }
        guard let destination = paths.path(for: wanted, inside: folder) else {
            throw ProviderError.invalidName(name)
        }

        // WRITTEN SOMEWHERE ELSE FIRST, THEN MOVED INTO PLACE.
        //
        // An SFTP write goes straight to the final name, so an interruption
        // would leave a half-written file sitting where the finished one should
        // be — complete-looking and useless. A rename either happens or does
        // not, so this way an interruption leaves the destination untouched and
        // some rubbish to clear up (§254).
        let temporary = SFTPFilename(bytes: destination.bytes
            + Array(".cloudmapped-\(UUID().uuidString).part".utf8))

        let handle: [UInt8]
        do {
            handle = try await talk.askForAHandle {
                SFTPRequest.openFile(id: $0, path: temporary,
                                     flags: [.write, .create, .failIfItAlreadyExists])
            }
        } catch let problem as SFTPConversationError {
            throw Self.translate(problem, item: RemoteItemID(destination.addressableForm))
        }

        var written: UInt64 = 0
        do {
            for try await piece in source.chunks(ofAtMost: maximumChunkBytes) {
                try Task.checkCancellation()
                guard !piece.isEmpty else { continue }
                let at = written
                let bytes = Array(piece)
                try await talk.askExpectingSuccess {
                    SFTPRequest.write(id: $0, handle: handle, offset: at, bytes: bytes)
                }
                written += UInt64(bytes.count)
            }
            // AS MANY BYTES AS THE SOURCE SAID THERE WOULD BE, OR NOTHING.
            //
            // If the source knows its length, that length is checked before the
            // file is published. Without this, a source that stopped early — a
            // local file truncated while being read, a network read that ended
            // quietly — was written out, renamed into place and reported as a
            // successful upload. The result is a file that looks complete and is
            // not, and if the user asked for their local copy to be removed
            // afterwards, the short one is the only copy left. That is precisely
            // the trade §254 forbids. Cross-review R-011 (finding 5).
            if let expected = source.totalBytes, UInt64(expected) != written {
                throw ProviderError.integrityFailure(
                    detail: "the source said it held \(expected) bytes and produced "
                        + "\(written); nothing was published")
            }
            try await talk.askExpectingSuccess { SFTPRequest.close(id: $0, handle: handle) }
        } catch {
            // Tidy up what was half-written, since it is PROVEN useless: it is a
            // temporary name nothing else refers to, holding part of a file that
            // was never finished.
            try? await talk.askExpectingSuccess { SFTPRequest.close(id: $0, handle: handle) }
            try? await talk.askExpectingSuccess { SFTPRequest.remove(id: $0, path: temporary) }
            if let problem = error as? SFTPConversationError {
                throw Self.translate(problem, item: RemoteItemID(destination.addressableForm))
            }
            throw error
        }

        // The plain rename REFUSES if the destination is taken, which is exactly
        // what is wanted: `upload` creates a new item, and quietly replacing an
        // existing one is not what was asked for.
        do {
            try await talk.askExpectingSuccess {
                SFTPRequest.rename(id: $0, from: temporary, to: destination)
            }
        } catch {
            // WHETHER TO CLEAR UP DEPENDS ON WHETHER WE KNOW WHAT HAPPENED.
            //
            // The finished upload is sitting under the temporary name. Removing
            // it is right when the server plainly refused the rename, because
            // then nothing moved and the temporary file is rubbish. It is WRONG
            // when the connection died before the server answered: the rename
            // may well have succeeded, and even if it did not, those bytes are a
            // complete copy of the user's file that a later reconciliation can
            // finish the job with. Deleting on an unknown outcome throws away
            // the only evidence of what happened, which §66 and §168 both
            // forbid — uncertainty resolves to keeping, never to deleting. The
            // clearing-up pass for what this leaves behind is issue #72.
            //
            // This was a real hole: the old code deleted unconditionally.
            // Cross-review R-011 (finding 3).
            let outcomeIsKnown: Bool
            if let problem = error as? SFTPConversationError,
               case .theServerSaid = problem {
                outcomeIsKnown = true
            } else {
                outcomeIsKnown = false
            }
            if outcomeIsKnown {
                try? await talk.askExpectingSuccess { SFTPRequest.remove(id: $0, path: temporary) }
            }
            if let problem = error as? SFTPConversationError {
                if case let .theServerSaid(code, _) = problem,
                   code == .failure || code == .permissionDenied {
                    // Version 3 has no "already exists" code, so a plain failure
                    // on a rename most often means the name is taken. Reported as
                    // a conflict rather than a mystery, because that is the thing
                    // a person can act on.
                    throw ProviderError.conflict(RemoteItemID(destination.addressableForm))
                }
                throw Self.translate(problem, item: RemoteItemID(destination.addressableForm))
            }
            if !outcomeIsKnown {
                // Named, so whoever reconciles this later knows where to look
                // rather than having to guess from a pattern.
                throw ProviderError.indeterminate(
                    detail: "the connection ended before the server said whether the "
                        + "rename happened; a complete copy is at "
                        + "\(temporary.displayName) and must not be removed until "
                        + "\(destination.displayName) has been checked")
            }
            throw error
        }

        let attributes = try? await talk.askForAttributes {
            SFTPRequest.statWithoutFollowingLinks(id: $0, path: destination)
        }
        return try await record(
            path: destination,
            attributes: attributes ?? SFTPAttributes(sizeInBytes: written, permissions: 0o100644))
    }

    // MARK: - Download

    public func download(_ item: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        // Refused outright if it is a shortcut. Reading THROUGH one would move
        // bytes out of somewhere the user never chose, and checking where it
        // points and then reading is a race — the answer can change in between.
        let path = try await confinement.checkAndRefuseAShortcut(
            SFTPFilename(addressableForm: item.rawValue) ?? SFTPFilename(bytes: []))

        let attributes: SFTPAttributes
        do {
            attributes = try await talk.askForAttributes {
                SFTPRequest.statWithoutFollowingLinks(id: $0, path: path)
            }
        } catch let problem as SFTPConversationError {
            throw Self.translate(problem, item: item)
        }

        if let range, range.isEmpty {
            return PayloadStream(totalBytes: 0, servedRange: range, bytes: .empty)
        }

        let handle: [UInt8]
        do {
            handle = try await talk.askForAHandle {
                SFTPRequest.openFile(id: $0, path: path, flags: .read)
            }
        } catch let problem as SFTPConversationError {
            throw Self.translate(problem, item: item)
        }

        let talk = self.talk
        let start = range?.lowerBound ?? 0
        let stop = range?.upperBound

        // THE OPEN FILE IS LET GO OF WHEN THE READER IS, not only when the
        // reader reaches the end.
        //
        // A caller that stops part-way through a download — because the user
        // cancelled, or something failed further along — would otherwise leave
        // the server holding a file open with nothing to close it. A server
        // keeps only so many open at once, so enough abandoned downloads and a
        // long-running app can no longer read anything at all. Tying the closing
        // to the reader's own lifetime means it happens either way.
        let open = OpenFile(handle: handle, talk: talk)

        // WHAT WILL ACTUALLY BE SERVED, NOT WHAT WAS ASKED FOR.
        //
        // The requested range used to be reported back verbatim. Ask for bytes
        // 0–999 of a 500-byte file and it claimed 0–999 were being served, then
        // delivered 500 and stopped. A caller resuming a transfer trusts this
        // figure to decide where the next piece starts, so the wrong figure
        // leaves a hole in the middle of the file. Where the size is known, the
        // range is trimmed to it. Cross-review R-011 (finding 12).
        let known = attributes.sizeInBytes.flatMap { Int64(exactly: $0) }
        var served = range
        if let range, let known {
            served = ByteRange(lowerBound: range.lowerBound, upperBound: min(range.upperBound, known))
        }

        return PayloadStream(
            totalBytes: known,
            servedRange: served,
            bytes: ByteChunks {
                // A fresh position per reading, so two readings of the same
                // stream cannot advance each other's offset and interleave into
                // a jumbled file.
                let position = ReadPosition(offset: UInt64(start))
                return {
                    let from = try await position.begin()
                    if let stop, from >= UInt64(stop) {
                        await position.giveUp()
                        await open.finished()
                        return nil
                    }
                    // Never more than what was asked for. Reading past the end of
                    // a requested range would write bytes into a place expecting
                    // none, which no later check of the LENGTH would catch.
                    var want: UInt32 = 32768
                    if let stop { want = UInt32(min(UInt64(want), UInt64(stop) - from)) }

                    // A SHORT READ IS ALLOWED AND IS NOT THE END.
                    //
                    // The protocol lets a server return fewer bytes than asked
                    // for, and the end of a file is announced separately. An
                    // empty answer that is not the end is odd — but treating it
                    // as the end would silently truncate the file, so it is
                    // retried a few times and then reported rather than
                    // swallowed.
                    for attempt in 0..<4 {
                        let piece = try await talk.askForBytes {
                            SFTPRequest.read(id: $0, handle: open.handle,
                                             offset: from, length: want)
                        }
                        guard let piece else {
                            await position.giveUp()
                            await open.finished()       // the end, properly announced
                            return nil
                        }
                        // MORE THAN WAS ASKED FOR IS A FAULT, NOT A BONUS.
                        //
                        // The extra bytes belong at an offset nobody asked
                        // about, so accepting them writes them at the wrong
                        // place — and the file still comes out the right LENGTH,
                        // so nothing downstream notices. R-011 (finding 12).
                        guard piece.count <= Int(want) else {
                            await position.giveUp()
                            await open.finished()
                            throw ProviderError.integrityFailure(
                                detail: "asked the server for \(want) bytes and it sent "
                                    + "\(piece.count); refusing them rather than writing "
                                    + "bytes where they do not belong")
                        }
                        if !piece.isEmpty {
                            await position.finish(advancingBy: UInt64(piece.count))
                            return Data(piece)
                        }
                        if attempt == 3 {
                            await position.giveUp()
                            await open.finished()
                            throw ProviderError.integrityFailure(
                                detail: "the server kept returning nothing without saying the "
                                    + "file had ended; stopping rather than silently truncating")
                        }
                    }
                    await position.giveUp()
                    await open.finished()
                    return nil
                }
            })
    }

    // MARK: - Rename

    public func rename(_ item: RemoteItemID, to newName: String) async throws -> RemoteItem {
        // A shortcut is not renamed THROUGH. Renaming the shortcut itself is
        // fine and is what happens; what must not happen is the rename landing
        // on whatever it points at, outside the chosen folder.
        let from = try await confinement.check(
            SFTPFilename(addressableForm: item.rawValue) ?? SFTPFilename(bytes: []))
        let paths = try await space()
        let wanted = SFTPFilename(newName)
        guard wanted.isSafeAsASingleName else { throw ProviderError.invalidName(newName) }
        guard let to = paths.path(for: wanted, inside: paths.parent(of: from)) else {
            throw ProviderError.invalidName(newName)
        }

        let before = try? await talk.askForAttributes {
            SFTPRequest.statWithoutFollowingLinks(id: $0, path: from)
        }

        do {
            // The plain form, which refuses if the new name is taken. That is
            // the safe behaviour and it is what a rename should do — replacing
            // somebody else's file is a decision, not a rename.
            try await talk.askExpectingSuccess {
                SFTPRequest.rename(id: $0, from: from, to: to)
            }
        } catch let problem as SFTPConversationError {
            if case let .theServerSaid(code, _) = problem,
               code == .failure || code == .permissionDenied {
                throw ProviderError.conflict(RemoteItemID(to.addressableForm))
            }
            throw Self.translate(problem, item: item)
        }

        let after = try? await talk.askForAttributes {
            SFTPRequest.statWithoutFollowingLinks(id: $0, path: to)
        }

        // The identity travels with the file. §73: a rename is not a
        // replacement, and a sync that cannot tell the difference re-uploads
        // everything because somebody changed a name.
        //
        // THE MARKER IS TAKEN FROM A FRESH LOOK, NOT CARRIED OVER.
        //
        // It used to carry the old one over, reasoning that the bytes had not
        // moved so the marker should not change. That is true of the rename and
        // false of everything else: if the file was written between being
        // recorded and being renamed, carrying the old marker over says
        // "unchanged" about content that did change, and the new bytes are never
        // fetched. A rename does not alter the size or the modification time, so
        // a fresh look gives the same marker when nothing happened and the right
        // one when something did. Cross-review R-011 (finding 8).
        let connectionID = self.connectionID
        return try await identities.rename(
            from: from.addressableForm,
            to: to.addressableForm,
            // Renaming a folder changes the address of everything inside it.
            alsoMovingWhatIsInside: (after ?? before)?.isDirectory == true
        ) { previous in
            Self.describe(
                path: to, attributes: after ?? before ?? SFTPAttributes(),
                identity: previous?.id ?? StableIdentity.forLocation(
                    to.bytes, inAccount: connectionID),
                connection: connectionID, paths: paths,
                keepingContentMarker: nil)
        }
    }

    // MARK: - Delete

    public func delete(_ item: RemoteItemID) async throws {
        guard let path = SFTPFilename(addressableForm: item.rawValue),
              try await space().isInside(path),
              !(try await space().isTheSamePlace(path, as: space().root)) else {
            throw ProviderError.permissionDenied
        }
        let attributes = try? await talk.askForAttributes {
            SFTPRequest.statWithoutFollowingLinks(id: $0, path: path)
        }
        do {
            if attributes?.isDirectory == true {
                try await talk.askExpectingSuccess {
                    SFTPRequest.removeDirectory(id: $0, path: path)
                }
            } else {
                try await talk.askExpectingSuccess { SFTPRequest.remove(id: $0, path: path) }
            }
        } catch let problem as SFTPConversationError {
            throw Self.translate(problem, item: item)
        }
        try? await identities.forget(path.addressableForm)
    }

    // MARK: - Folders

    public func createContainer(named name: String, in parent: RemoteItemID?) async throws -> RemoteItem {
        let wanted = SFTPFilename(name)
        guard wanted.isSafeAsASingleName else { throw ProviderError.invalidName(name) }

        let paths = try await space()
        let inside: SFTPFilename?
        if let parent {
            inside = try await checked(parent)
        } else {
            inside = nil
        }
        guard let folder = paths.container(named: wanted, inside: inside) else {
            throw ProviderError.invalidName(name)
        }

        do {
            try await talk.askExpectingSuccess {
                SFTPRequest.makeDirectory(id: $0, path: folder)
            }
        } catch let problem as SFTPConversationError {
            throw Self.translate(problem, item: RemoteItemID(folder.addressableForm))
        }
        let attributes = try? await talk.askForAttributes {
            SFTPRequest.statWithoutFollowingLinks(id: $0, path: folder)
        }
        return try await record(path: folder,
                                attributes: attributes ?? SFTPAttributes(permissions: 0o040755))
    }

    // MARK: - Space

    public func quota() async throws -> ProviderQuota {
        // Version 3 has no way to ask. Some servers offer an extension for it;
        // most do not, and inventing a figure would make §38's conservative
        // fallback impossible to apply correctly.
        throw ProviderError.unsupportedOperation(.quota)
    }

    // MARK: - Turning what the server said into what CloudMapped knows

    private func record(path: SFTPFilename, attributes: SFTPAttributes) async throws -> RemoteItem {
        let observed = Self.describe(
            path: path, attributes: attributes,
            identity: StableIdentity.forLocation(path.bytes, inAccount: connectionID),
            connection: connectionID, paths: try await space(), keepingContentMarker: nil)
        return try await identities.remember(observed)
    }

    static func describe(
        path: SFTPFilename, attributes: SFTPAttributes, identity: UUID,
        connection: UUID, paths: SFTPPathSpace, keepingContentMarker: Generation?
    ) -> RemoteItem {
        let parent = paths.parent(of: path)
        return RemoteItem(
            id: identity, provider: identifier, connection: connection,
            remoteID: RemoteItemID(path.addressableForm),
            parentRemoteID: parent.map { RemoteItemID($0.addressableForm) },
            kind: attributes.isDirectory == true ? .container : .file,
            name: paths.lastComponent(of: path).displayName,
            // `Int64(someUInt64)` stops the whole program dead if the number is
            // too big to fit, and this number came from the server — so a server
            // reporting a nonsense size could end the app rather than be
            // disbelieved. `exactly:` gives back nothing instead, which reads as
            // "size unknown" and is handled everywhere. R-011 (finding 13).
            sizeInBytes: attributes.sizeInBytes.flatMap { Int64(exactly: $0) },
            contentGeneration: keepingContentMarker ?? contentMarker(for: attributes),
            metadataGeneration: Generation(
                "\(path.addressableForm)@\(attributes.lastModified ?? 0)"
                + "/\(attributes.permissions ?? 0)"),
            // NOT CLAIMED. Version 3 has no checksum at all, and a size with a
            // whole-second timestamp is not a fingerprint — two edits inside one
            // second ending at the same length are indistinguishable.
            remoteChecksum: nil)
    }

    /// The best "has this changed?" marker version 3 allows.
    ///
    /// A size and a time accurate to the SECOND. It is genuinely weak, and it is
    /// what there is — so it is offered as a marker rather than dressed up as a
    /// fingerprint, and anything needing certainty computes its own.
    static func contentMarker(for attributes: SFTPAttributes) -> Generation? {
        guard let size = attributes.sizeInBytes, let modified = attributes.lastModified else {
            return nil
        }
        return Generation("size:\(size)/at:\(modified)")
    }

    /// Turns what the server said into the vocabulary the rest of CloudMapped
    /// reasons about, so a refusal is told apart from a fault.
    static func translate(_ problem: SFTPConversationError, item: RemoteItemID?) -> ProviderError {
        switch problem {
        case let .theServerSaid(code, message):
            switch code {
            case .noSuchFile: return .notFound(item ?? RemoteItemID("unknown"))
            case .permissionDenied: return .permissionDenied
            case .operationUnsupported: return .unsupportedOperation(.upload)
            case .badMessage: return .integrityFailure(detail: message)
            case .noConnection, .connectionLost:
                // The request was sent and no answer came back, so we do not know
                // whether it took effect. §66 forbids repeating that blindly.
                return .indeterminate(
                    detail: "the connection ended before the server answered; "
                        + "check what is there before trying again")
            case .failure: return .transient(underlying: message.isEmpty ? "failure" : message)
            case .ok, .endOfFile: return .transient(underlying: "unexpected \(code)")
            }
        case .theConnectionEnded:
            return .indeterminate(
                detail: "the connection ended before the server answered; "
                    + "check what is there before trying again")
        case .theServerSaidSomethingUnreadable, .theServerAnsweredADifferentQuestion:
            return .integrityFailure(detail: problem.description)
        case .tooManyQuestionsAtOnce:
            return .rateLimited(retryAfter: .seconds(1))
        }
    }
}

/// An open file at the server, closed when nothing refers to it any more.
///
/// The closing has to happen even when a caller abandons a download part-way,
/// which is why it is tied to this object's lifetime rather than to reaching the
/// end of the file.
private final class OpenFile: @unchecked Sendable {
    let handle: [UInt8]
    private let talk: SFTPConversation
    private let lock = NSLock()
    private var alreadyClosed = false

    init(handle: [UInt8], talk: SFTPConversation) {
        self.handle = handle
        self.talk = talk
    }

    func finished() async {
        // The claiming is a separate, non-async step: a lock must not be held
        // across waiting, because the thread that took it may not be the one
        // that comes back — and Swift now refuses to compile that mistake.
        guard claimTheClosing() else { return }
        try? await talk.askExpectingSuccess { SFTPRequest.close(id: $0, handle: handle) }
    }

    /// Returns true for whoever gets to do the closing, and false for everybody
    /// after them. Closing twice would send a second close for a handle the
    /// server has already forgotten.
    private func claimTheClosing() -> Bool {
        lock.withLock {
            defer { alreadyClosed = true }
            return !alreadyClosed
        }
    }

    deinit {
        guard claimTheClosing() else { return }
        // The reader went away without finishing. Closing is still the right
        // thing, and it cannot wait for anybody.
        let handle = self.handle
        let talk = self.talk
        Task { try? await talk.askExpectingSuccess { SFTPRequest.close(id: $0, handle: handle) } }
    }
}

/// Where a download has got to.
/// Where a single reading of a file has got to.
///
/// Handing out the offset and moving it on used to be two separate steps, so two
/// calls that overlapped both got the SAME offset, both read the same bytes, and
/// the file was written with a chunk duplicated and a chunk missing — with no
/// error anywhere, because the total length still came out right. The two steps
/// are now one indivisible piece of work, and a second reading that starts
/// before the first has finished is refused rather than quietly interleaved.
/// Cross-review R-011 (finding 11).
private actor ReadPosition {
    private var offset: UInt64
    private var readingNow = false
    init(offset: UInt64) { self.offset = offset }

    /// The offset to read from next. Refuses if a read is already outstanding.
    func begin() throws -> UInt64 {
        guard !readingNow else {
            throw ProviderError.integrityFailure(
                detail: "two reads of one download overlapped; refusing rather than "
                    + "returning bytes in the wrong order")
        }
        readingNow = true
        return offset
    }

    /// Records how much actually arrived, and lets the next read start.
    func finish(advancingBy count: UInt64) {
        offset += count
        readingNow = false
    }

    /// Lets the next read start after one that did not deliver anything.
    func giveUp() { readingNow = false }
}

/// Listings still being read.
///
/// A server keeps only so many positions open at once, so one abandoned by a
/// caller that stopped part-way has to be let go of — otherwise a long-running
/// app eventually cannot list anything at all.
private actor OpenListings {
    /// A listing being read, and which folder it belongs to.
    private struct Held {
        let handle: [UInt8]
        /// Which folder this listing is OF.
        ///
        /// Kept because a token was previously accepted for any folder at all.
        /// Passing a token from listing folder A while asking for folder B
        /// returned A's contents reported as B's — so a sync would move every
        /// file in A into B. Cross-review R-011 (finding 9).
        let folder: RemoteItemID?
        let opened: Date
    }
    private var byToken: [String: Held] = [:]
    /// Deliberately modest. A caller reading several folders at once is normal;
    /// hundreds of half-read listings is a leak.
    private let mostAtOnce = 32

    func remember(
        _ handle: [UInt8], of folder: RemoteItemID?, closingOldWith talk: SFTPConversation
    ) async -> String {
        let token = "sftp-listing-" + UUID().uuidString
        byToken[token] = Held(handle: handle, folder: folder, opened: Date())
        await forgetTheOldestIfCrowded(closing: talk)
        return token
    }

    /// Takes a token, checks it belongs to the folder being asked about, and
    /// USES IT UP.
    ///
    /// Used up because a page token names a position the server is holding, and
    /// that position moves when it is read. Handing the same token back twice
    /// used to return the NEXT page both times, so a caller retrying a page it
    /// thought had failed skipped a whole page of files without any error —
    /// files that would then be treated as deleted. One use each, and a fresh
    /// token comes back with every page. Cross-review R-011 (finding 9).
    func take(_ token: String, ofFolder folder: RemoteItemID?) -> [UInt8]? {
        guard let held = byToken[token], held.folder == folder else { return nil }
        byToken.removeValue(forKey: token)
        return held.handle
    }

    func finished(with handle: [UInt8], closing talk: SFTPConversation) async {
        for (token, held) in byToken where held.handle == handle {
            byToken.removeValue(forKey: token)
        }
        try? await talk.askExpectingSuccess { SFTPRequest.close(id: $0, handle: handle) }
    }

    /// Lets go of the oldest listing when there are too many.
    ///
    /// **Closes it at the server**, rather than merely forgetting the token. An
    /// earlier version only forgot, which is worse than doing nothing: the app
    /// stops being able to close it AND the server goes on holding it, so the
    /// limit that this exists to respect is reached even sooner.
    private func forgetTheOldestIfCrowded(closing talk: SFTPConversation) async {
        while byToken.count > mostAtOnce {
            guard let token = byToken.min(by: { $0.value.opened < $1.value.opened })?.key,
                  let held = byToken.removeValue(forKey: token) else { return }
            try? await talk.askExpectingSuccess {
                SFTPRequest.close(id: $0, handle: held.handle)
            }
        }
    }
}
