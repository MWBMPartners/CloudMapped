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
    private let paths: SFTPPathSpace
    private let connectionID: UUID
    /// Where identities live between runs. Without one they are worked out from
    /// the path, which is right until something is renamed.
    private let identities: RemoteItemStore?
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
        self.paths = SFTPPathSpace(root: root)
        self.connectionID = connectionID
        self.canReplaceOnRename = canReplaceOnRename
        self.identities = identities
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

    // MARK: - What is actually there

    public func describe(_ item: RemoteItemID) async throws -> RemoteItem? {
        guard let path = SFTPFilename(addressableForm: item.rawValue),
              paths.isInside(path) else {
            // A path outside the folder is not "not found" — it is a question we
            // refuse to ask, because asking would reach outside the area the
            // user chose (§75).
            throw ProviderError.permissionDenied
        }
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
            guard let known = await openListings.handle(for: pageToken) else {
                throw ProviderError.invalidPageToken(pageToken)
            }
            handle = known
        } else {
            let folder: SFTPFilename
            if let container {
                guard let path = SFTPFilename(addressableForm: container.rawValue),
                      paths.isInside(path) else { throw ProviderError.permissionDenied }
                folder = path
            } else {
                folder = paths.root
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
        let token = await openListings.remember(handle, closingOldWith: talk)
        return ItemPage(items: items, nextPageToken: token)
    }

    /// Turns one batch of directory entries into items.
    ///
    /// Two things are dropped on purpose. The entries for the current folder and
    /// the one above are not contents — listing them would have a sync try to
    /// copy a folder into itself. And §160: a name from a server is untrusted,
    /// so one with a separator in it, or one that steps back up, is left out
    /// rather than turned into a path that reaches outside the folder.
    private func entries(
        _ batch: [SFTPDirectoryEntry], inFolder container: RemoteItemID?
    ) async throws -> [RemoteItem] {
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
            guard entry.filename.isSafeAsASingleName else { continue }
            guard let full = paths.path(for: entry.filename, inside: folder) else { continue }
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

        let folder: SFTPFilename?
        if let container {
            guard let path = SFTPFilename(addressableForm: container.rawValue),
                  paths.isInside(path) else { throw ProviderError.permissionDenied }
            folder = path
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
            try? await talk.askExpectingSuccess { SFTPRequest.remove(id: $0, path: temporary) }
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
        guard let path = SFTPFilename(addressableForm: item.rawValue),
              paths.isInside(path) else { throw ProviderError.permissionDenied }

        let attributes: SFTPAttributes
        do {
            attributes = try await talk.askForAttributes {
                SFTPRequest.statWithoutFollowingLinks(id: $0, path: path)
            }
        } catch let problem as SFTPConversationError {
            throw Self.translate(problem, item: item)
        }

        // A SHORTCUT IS NOT FOLLOWED WITHOUT CHECKING WHERE IT GOES.
        //
        // §75: following one out of the area the user asked about is exactly
        // what must not happen. The path it resolves to is checked against the
        // folder before a byte is read.
        if attributes.isSymbolicLink == true {
            let resolved: SFTPDirectoryEntry?
            do {
                let answer = try await talk.ask { SFTPRequest.resolvePath(id: $0, path: path) }
                if case let .names(_, entries) = answer { resolved = entries.first } else { resolved = nil }
            } catch { resolved = nil }
            guard let resolved, paths.isInside(resolved.filename) else {
                throw ProviderError.permissionDenied
            }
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

        return PayloadStream(
            totalBytes: attributes.sizeInBytes.map(Int64.init),
            servedRange: range,
            bytes: ByteChunks {
                // A fresh position per reading, so two readings of the same
                // stream cannot advance each other's offset and interleave into
                // a jumbled file.
                let position = ReadPosition(offset: UInt64(start))
                return {
                    let from = await position.next()
                    if let stop, from >= UInt64(stop) {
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
                            await open.finished()       // the end, properly announced
                            return nil
                        }
                        if !piece.isEmpty {
                            await position.advance(by: UInt64(piece.count))
                            return Data(piece)
                        }
                        if attempt == 3 {
                            await open.finished()
                            throw ProviderError.integrityFailure(
                                detail: "the server kept returning nothing without saying the "
                                    + "file had ended; stopping rather than silently truncating")
                        }
                    }
                    await open.finished()
                    return nil
                }
            })
    }

    // MARK: - Rename

    public func rename(_ item: RemoteItemID, to newName: String) async throws -> RemoteItem {
        guard let from = SFTPFilename(addressableForm: item.rawValue),
              paths.isInside(from) else { throw ProviderError.permissionDenied }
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
        if let identities {
            return try await identities.rename(
                connection: connectionID,
                from: RemoteItemID(from.addressableForm),
                to: RemoteItemID(to.addressableForm)
            ) { previous in
                Self.describe(
                    path: to, attributes: after ?? before ?? SFTPAttributes(),
                    identity: previous?.id ?? StableIdentity.forLocation(
                        to.bytes, inAccount: connectionID),
                    connection: connectionID, paths: paths,
                    // The bytes did not move, so this must not either.
                    keepingContentMarker: previous?.contentGeneration)
            }
        }
        return Self.describe(
            path: to, attributes: after ?? before ?? SFTPAttributes(),
            identity: StableIdentity.forLocation(from.bytes, inAccount: connectionID),
            connection: connectionID, paths: paths,
            keepingContentMarker: before.flatMap { Self.contentMarker(for: $0) })
    }

    // MARK: - Delete

    public func delete(_ item: RemoteItemID) async throws {
        guard let path = SFTPFilename(addressableForm: item.rawValue),
              paths.isInside(path), path.bytes != paths.root.bytes else {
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
        try? await identities?.forget(connection: connectionID, remoteID: item)
    }

    // MARK: - Folders

    public func createContainer(named name: String, in parent: RemoteItemID?) async throws -> RemoteItem {
        let wanted = SFTPFilename(name)
        guard wanted.isSafeAsASingleName else { throw ProviderError.invalidName(name) }

        let inside: SFTPFilename?
        if let parent {
            guard let path = SFTPFilename(addressableForm: parent.rawValue),
                  paths.isInside(path) else { throw ProviderError.permissionDenied }
            inside = path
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
            connection: connectionID, paths: paths, keepingContentMarker: nil)
        guard let identities else { return observed }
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
            sizeInBytes: attributes.sizeInBytes.map(Int64.init),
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
private actor ReadPosition {
    private var offset: UInt64
    init(offset: UInt64) { self.offset = offset }
    func next() -> UInt64 { offset }
    func advance(by count: UInt64) { offset += count }
}

/// Listings still being read.
///
/// A server keeps only so many positions open at once, so one abandoned by a
/// caller that stopped part-way has to be let go of — otherwise a long-running
/// app eventually cannot list anything at all.
private actor OpenListings {
    private var byToken: [String: [UInt8]] = [:]
    private var opened: [String: Date] = [:]
    /// Deliberately modest. A caller reading several folders at once is normal;
    /// hundreds of half-read listings is a leak.
    private let mostAtOnce = 32

    func remember(_ handle: [UInt8], closingOldWith talk: SFTPConversation) async -> String {
        let token = "sftp-listing-" + UUID().uuidString
        byToken[token] = handle
        opened[token] = Date()
        await forgetTheOldestIfCrowded(closing: talk)
        return token
    }

    func handle(for token: String) -> [UInt8]? { byToken[token] }

    func finished(with handle: [UInt8], closing talk: SFTPConversation) async {
        for (token, held) in byToken where held == handle {
            byToken.removeValue(forKey: token)
            opened.removeValue(forKey: token)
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
            guard let token = opened.min(by: { $0.value < $1.value })?.key,
                  let handle = byToken.removeValue(forKey: token) else { return }
            opened.removeValue(forKey: token)
            try? await talk.askExpectingSuccess { SFTPRequest.close(id: $0, handle: handle) }
        }
    }
}
