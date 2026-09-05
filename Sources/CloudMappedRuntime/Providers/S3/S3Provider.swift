// =============================================================================
// CloudMapped — S3Provider.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The first real storage provider. Everything else in this folder is a piece
//   of the machine — signing, building requests, sending them, reading replies,
//   planning big uploads. This assembles those pieces into something that can
//   answer CloudMapped's questions: list a folder, upload a file, download it,
//   rename it, delete it.
//
// THE AWKWARD TRUTHS ABOUT S3, WHICH THIS FILE HAS TO ABSORB
//
//   1. There are no folders. There are only keys with slashes in them, and a
//      convention that a key ending in "/" means "a folder". So creating a
//      folder means storing an empty object with a name ending in a slash.
//
//   2. There is no rename. There is copy-then-delete, in that order, and never
//      the other way round. If the machine dies between the two steps the result
//      is two copies of the file — which is annoying, and vastly better than
//      none. §254 says data safety outranks tidiness, and this is what that
//      looks like in practice.
//
//   3. There is no "how much space do I have left". S3 does not have that idea,
//      so this provider says so honestly rather than inventing an answer.
//
//   4. A single upload has to be held in memory, because the signature covers a
//      fingerprint of the whole body and you cannot fingerprint what you have
//      not read. That is why anything sizeable goes through the multi-part path
//      instead, where each piece is fingerprinted and sent on its own — that is
//      how a file larger than memory gets uploaded at all.
//
// WHAT HAS NOT HAPPENED
//   None of this has ever been run against a real S3 bucket. It is exercised
//   against a stand-in that speaks the same protocol, which proves the code is
//   self-consistent — not that Amazon agrees with it. Saying otherwise would
//   break the rule about not describing unbuilt things as built.
// =============================================================================

import Foundation
import CryptoKit
import CloudMappedCore

/// Everything needed to talk to one bucket as one account.
public struct S3Connection: Sendable {
    public let id: UUID
    public let endpoint: S3Endpoint
    /// Fetched rather than stored, because temporary credentials expire and
    /// §255 wants the secret materialised as briefly as possible.
    public let credentials: @Sendable () async throws -> AWSSignatureV4.Credentials

    public init(
        id: UUID,
        endpoint: S3Endpoint,
        credentials: @escaping @Sendable () async throws -> AWSSignatureV4.Credentials
    ) {
        self.id = id
        self.endpoint = endpoint
        self.credentials = credentials
    }
}

/// A storage provider backed by an S3-compatible service.
public struct S3Provider: StorageProvider {

    public static let identifier: ProviderIdentifier = "s3"

    public let manifest: ProviderManifest
    private let connection: S3Connection
    private let transport: S3Transport
    private let planner: S3MultipartPlanner
    private let identities: PathIdentityMap
    /// Where "now" comes from. Injected so a test signs against a fixed instant
    /// and gets the same bytes every run.
    private let clock: @Sendable () -> Date

    public init(
        connection: S3Connection,
        sender: any HTTPSending,
        planner: S3MultipartPlanner = S3MultipartPlanner(),
        identities: PathIdentityMap? = nil,
        supportState: ProviderSupportState = .experimental,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.connection = connection
        self.transport = S3Transport(sender: sender, endpoint: connection.endpoint)
        self.planner = planner
        self.identities = identities ?? PathIdentityMap(connection: connection.id)
        self.clock = clock
        self.manifest = ProviderManifest(
            id: Self.identifier,
            displayName: "S3-compatible storage",
            // Only what a caller can actually invoke through `StorageProvider`,
            // per ADR-0015. Three deliberate absences, each for a reason:
            //
            //   `quota`     — S3 has no such idea. Declaring it and returning
            //                 nothing would be a promise we cannot keep.
            //   `multipart` — used internally by `upload` for large files, but
            //                 there is no separate call for it, so §151's suite
            //                 cannot verify it. Advertising an untestable
            //                 capability is the exact defect ADR-0015 fixed.
            //   `remoteChecksum`
            //               — S3's ETag is a content fingerprint ONLY for
            //                 objects uploaded in one piece. For multi-part
            //                 objects it is a fingerprint of the fingerprints,
            //                 which does not match anything computed locally.
            //                 A capability that holds for some objects and not
            //                 others is not a capability; it is a trap. The
            //                 value is still reported when it is genuinely an
            //                 MD5, so nothing is lost by not claiming it.
            supportedOperations: [
                .upload, .download, .rename, .delete, .containers, .nestedFolders, .ranges,
            ],
            apiProvenance: .officialDocumented,
            supportState: supportState)
    }

    // MARK: - What is actually there

    /// Asks S3 what it holds at one key, using a request that fetches the
    /// headers and none of the content.
    ///
    /// This is what makes recovery from an interruption safe. If an upload was
    /// sent and no answer came back, repeating it could leave two copies or
    /// overwrite something newer; asking first turns a guess into a fact (§66).
    public func describe(_ item: RemoteItemID) async throws -> RemoteItem? {
        do {
            let reply = try await perform(
                method: "HEAD", key: item.rawValue, operation: .download, item: item)
            return try await record(
                key: item.rawValue,
                kind: item.rawValue.hasSuffix("/") ? .container : .file,
                size: reply.header("Content-Length").flatMap(Int64.init),
                etag: reply.header("ETag"),
                lastModified: reply.header("Last-Modified"),
                checksum: reply.header("x-amz-checksum-sha256"))
        } catch ProviderError.notFound {
            // Nothing there. That is an answer, not a failure.
            return nil
        }
    }

    // MARK: - Listing

    public func listContainer(_ container: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        let prefix = container.map { Self.containerPrefix(for: $0.rawValue) } ?? ""
        var query: [(name: String, value: String)] = [("list-type", "2")]
        if !prefix.isEmpty { query.append(("prefix", prefix)) }
        // The delimiter is what turns a flat list of keys into something that
        // looks like folders: S3 collapses everything below the next slash into
        // a single "common prefix" entry.
        query.append(("delimiter", "/"))
        if let pageToken { query.append(("continuation-token", pageToken)) }

        let reply: HTTPReply
        do {
            reply = try await perform(method: "GET", key: "", query: query, operation: .containers)
        } catch let error as ProviderError {
            // A token we issued should always be acceptable. If S3 rejects it,
            // the honest answer is "that token is no good" — NOT to quietly
            // start again from the first page, which would silently re-list
            // everything and could re-transfer it.
            if pageToken != nil, Self.looksLikeARejectedToken(error) {
                throw ProviderError.invalidPageToken(pageToken ?? "")
            }
            throw error
        }

        guard let root = S3XML.parse(reply.body), root.name == "ListBucketResult" else {
            throw ProviderError.transient(underlying: "the listing reply could not be read")
        }

        var items: [RemoteItem] = []
        for entry in root.all("Contents") {
            // An entry with no key is a malformed reply, not an entry to skip.
            // Skipping it makes a file that exists look absent, and a sync that
            // propagates deletions would act on that (R-006 finding 5).
            guard let key = entry.value("Key"), !key.isEmpty else {
                throw ProviderError.transient(underlying: "a listing entry arrived without a key")
            }
            // The marker object for a folder is not a file in that folder.
            if key == prefix { continue }
            items.append(try await record(
                key: key, kind: key.hasSuffix("/") ? .container : .file,
                size: entry.integer("Size"),
                etag: entry.value("ETag"),
                lastModified: entry.tidyValue("LastModified")))
        }
        for folder in root.all("CommonPrefixes") {
            guard let key = folder.value("Prefix"), !key.isEmpty else {
                throw ProviderError.transient(underlying: "a listing folder arrived without a name")
            }
            if key == prefix { continue }
            items.append(try await record(key: key, kind: .container, size: nil, etag: nil, lastModified: nil))
        }

        // WHETHER THERE IS MORE TO COME IS THE MOST DANGEROUS FIELD HERE.
        //
        // Getting it wrong in the "no more" direction makes a partial listing
        // look like a complete one. Everything not on the page then appears to
        // have been deleted, and a sync that propagates deletions would delete
        // it locally. So anything unclear is treated as a failure rather than as
        // an ending. Cross-review R-006 (finding 5).
        let next = root.value("NextContinuationToken")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch root.tidyValue("IsTruncated")?.lowercased() {
        case "true":
            guard let next, !next.isEmpty else {
                throw ProviderError.transient(
                    underlying: "S3 said there was more to list but did not say where to continue; "
                        + "treating this as a finished listing would make existing files look deleted")
            }
            return ItemPage(items: items, nextPageToken: next)
        case "false":
            return ItemPage(items: items, nextPageToken: nil)
        default:
            // Every real ListObjectsV2 reply carries this. Its absence means we
            // are not reading what we think we are reading.
            throw ProviderError.transient(
                underlying: "a listing reply did not say whether it was complete")
        }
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
        guard !name.isEmpty, !name.contains("/") else {
            // A name containing a slash would silently place the object
            // somewhere other than where the caller asked. §160: never trust a
            // filename to be well-behaved.
            throw ProviderError.invalidName(name)
        }
        let prefix = container.map { Self.containerPrefix(for: $0.rawValue) } ?? ""
        let key = prefix + name

        switch planned(for: source) {
        case .single:
            return try await uploadInOnePiece(source, key: key, maximumChunkBytes: maximumChunkBytes)
        case let .multipart(partBytes):
            return try await uploadInParts(
                source, key: key, maximumChunkBytes: maximumChunkBytes, partBytes: partBytes)
        }
    }

    private enum Approach { case single, multipart(partBytes: Int) }

    /// Whether this upload goes in one piece or many, and how big the pieces are.
    ///
    /// An unknown size always goes multi-part. A source that will not say how
    /// big it is could be any size at all, and the one-piece path has to hold
    /// the whole thing in memory — so guessing "probably small" is how a machine
    /// runs out of memory on someone else's file.
    ///
    /// The piece size comes from the planner when the size is known, because the
    /// planner is what knows S3 allows at most 10,000 pieces and grows them to
    /// suit. An earlier version threw that away and used a fixed 5 MiB floor, so
    /// a 60 GiB file uploaded 48 GiB and then failed at piece 10,001 — after
    /// nearly all the work was done. Cross-review R-006 (finding 12).
    private func planned(for source: any PayloadSource) -> Approach {
        let floor = Int(S3MultipartPlanner.minimumPartBytes)
        guard let total = source.totalBytes else {
            return .multipart(partBytes: max(Int(planner.partSizeBytes), floor))
        }
        switch planner.plan(size: total) {
        case .success(.single):
            return .single
        case let .success(.multipart(parts)):
            return .multipart(partBytes: max(Int(parts.first?.size ?? planner.partSizeBytes), floor))
        case .failure:
            // The planner cannot express this upload. Attempting it anyway would
            // fail at the provider after the bytes had been sent, so let the
            // largest piece size S3 allows have a go and fail early if not.
            return .multipart(partBytes: Int(S3MultipartPlanner.maximumPartBytes))
        }
    }

    /// The header that says "only write this if there is nothing there already".
    ///
    /// Without it, uploading a file called `report.txt` silently replaces any
    /// existing `report.txt`, and in a bucket without versioning the previous
    /// contents are simply gone. `StorageProvider.upload` is documented as
    /// creating a NEW item, so replacing one is not what was asked for.
    /// Cross-review R-006 (finding 1).
    private var refuseToOverwrite: [String: String] {
        connection.endpoint.honoursConditionalWrites ? ["If-None-Match": "*"] : [:]
    }

    private func uploadInOnePiece(
        _ source: any PayloadSource, key: String, maximumChunkBytes: Int
    ) async throws -> RemoteItem {
        var body = Data()
        let ceiling = planner.multipartThresholdBytes
        for try await chunk in source.chunks(ofAtMost: maximumChunkBytes) {
            // Checked before appending, not after. A source that lied about its
            // size must not be able to fill memory before the check notices.
            guard Int64(body.count + chunk.count) <= ceiling else {
                throw ProviderError.itemTooLarge(limitInBytes: ceiling)
            }
            body.append(chunk)
        }
        // Hand S3 a fingerprint of what we are sending, so it can refuse the
        // upload if the bytes were damaged on the way. This is free: the
        // signature already needs the same fingerprint. It also gives us the
        // one checksum we can honestly report, because S3 echoes it back only
        // if it agrees (§70).
        var headers = refuseToOverwrite
        let fingerprint = Data(SHA256.hash(data: body)).base64EncodedString()
        headers["x-amz-checksum-sha256"] = fingerprint

        let reply = try await perform(
            method: "PUT", key: key, body: body, extraHeaders: headers,
            operation: .upload, item: RemoteItemID(key))
        return try await record(
            key: key, kind: .file, size: Int64(body.count),
            etag: reply.header("ETag"), lastModified: reply.header("Date"),
            checksum: reply.header("x-amz-checksum-sha256"))
    }

    private func uploadInParts(
        _ source: any PayloadSource, key: String, maximumChunkBytes: Int, partBytes: Int
    ) async throws -> RemoteItem {
        let item = RemoteItemID(key)
        let start = try await perform(
            method: "POST", key: key, query: [("uploads", "")],
            extraHeaders: refuseToOverwrite, operation: .upload, item: item)
        guard let uploadID = S3XML.parse(start.body)?.tidyValue("UploadId"), !uploadID.isEmpty else {
            throw ProviderError.transient(underlying: "S3 did not return an upload identifier")
        }

        // S3 refuses any piece below 5 MiB except the last one, so that is a
        // floor the caller cannot go under. A caller that asked for smaller
        // pieces to protect memory deserves to know the real figure is 5 MiB,
        // which is why the floor is applied where the size is decided rather
        // than hidden here.
        let pieceBytes = max(partBytes, Int(S3MultipartPlanner.minimumPartBytes))

        var finished: [(number: Int, etag: String)] = []
        var pending = Data()
        var number = 1
        var total: Int64 = 0

        func sendOnePart(_ payload: Data) async throws {
            // Checked BEFORE sending, so a file that ends exactly on the
            // ten-thousandth piece is allowed. Checking afterwards rejected it,
            // having already done all the work (R-006 finding 12).
            guard finished.count < S3MultipartPlanner.maximumParts else {
                throw ProviderError.itemTooLarge(limitInBytes: nil)
            }
            let reply = try await perform(
                method: "PUT", key: key,
                query: [("partNumber", String(number)), ("uploadId", uploadID)],
                body: payload, operation: .upload, item: item)
            guard let etag = reply.header("ETag"), !etag.isEmpty else {
                throw ProviderError.integrityFailure(
                    detail: "S3 accepted piece \(number) without saying what it stored")
            }
            finished.append((number, etag))
            total += Int64(payload.count)
            number += 1
        }

        do {
            for try await chunk in source.chunks(ofAtMost: maximumChunkBytes) {
                try Task.checkCancellation()
                pending.append(chunk)
                while pending.count >= pieceBytes {
                    let piece = pending.prefix(pieceBytes)
                    pending.removeFirst(pieceBytes)
                    try await sendOnePart(Data(piece))
                }
            }
            // The remainder, and the empty-file case: a zero-byte object still
            // needs one piece, or there is nothing for S3 to assemble.
            if !pending.isEmpty || finished.isEmpty {
                try await sendOnePart(pending)
            }
        } catch {
            await abandon(uploadID: uploadID, key: key, because: error)
            throw error
        }

        var xml = "<CompleteMultipartUpload>"
        for part in finished {
            xml += "<Part><PartNumber>\(part.number)</PartNumber>"
            xml += "<ETag>\(S3XML.escape(part.etag))</ETag></Part>"
        }
        xml += "</CompleteMultipartUpload>"

        let done: HTTPReply
        do {
            done = try await perform(
                method: "POST", key: key, query: [("uploadId", uploadID)],
                body: Data(xml.utf8), operation: .upload, item: item)
        } catch {
            await abandon(uploadID: uploadID, key: key, because: error)
            throw error
        }

        // THE REPLY HAS TO SAY THE OBJECT EXISTS, not merely fail to say it does
        // not. A 200 with an empty body, unreadable XML, or a reply from
        // something that is not S3 at all would otherwise be accepted as a
        // finished upload — and the file would be recorded as safely stored
        // when nothing had been assembled. Cross-review R-006 (finding 6).
        guard let result = S3XML.parse(done.body), result.name == "CompleteMultipartUploadResult",
              let assembledETag = result.tidyValue("ETag"), !assembledETag.isEmpty else {
            throw ProviderError.indeterminate(
                detail: "S3 answered the finish step without confirming the object was assembled; "
                    + "check whether \(key) exists before uploading it again")
        }
        return try await record(
            key: key, kind: .file, size: total,
            etag: assembledETag, lastModified: done.header("Date"),
            // Deliberately none. A multi-part object's ETag is a fingerprint of
            // the pieces' fingerprints, which matches nothing computed locally.
            checksum: nil)
    }

    /// Tells S3 to throw away the pieces of an upload that failed.
    ///
    /// Worth doing: abandoned parts sit in the bucket and are charged for
    /// indefinitely, and nothing ever cleans them up on its own.
    ///
    /// **But not always.** If the failure was "we do not know what happened",
    /// the upload may well have completed, and abandoning it would delete a file
    /// that is actually there. §66 and §254 both point the same way: when the
    /// outcome is unknown, leave it alone and let reconciliation decide.
    private func abandon(uploadID: String, key: String, because failure: Error) async {
        if let provider = failure as? ProviderError, provider.requiresReconciliation { return }
        _ = try? await perform(
            method: "DELETE", key: key, query: [("uploadId", uploadID)],
            operation: .delete, item: RemoteItemID(key))
    }

    // MARK: - Download

    public func download(_ item: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        var headers: [String: String] = [:]
        if let range {
            guard !range.isEmpty else {
                // Asking for nothing is answered with nothing. S3 has no way to
                // express an empty range, and sending one produces a whole-object
                // download — which is the silent-corruption case §68 warns about.
                return PayloadStream(totalBytes: 0, servedRange: range, bytes: .empty)
            }
            // S3's ranges include the last byte; CloudMapped's stop before it.
            // Getting this wrong by one is a corrupted resumed transfer.
            headers["Range"] = "bytes=\(range.lowerBound)-\(range.upperBound - 1)"
        }

        let (reply, bytes) = try await performStreaming(
            method: "GET", key: item.rawValue, extraHeaders: headers,
            operation: range == nil ? .download : .ranges, item: item)

        let served = reply.header("Content-Range").flatMap(Self.servedRange(from:))
        if range != nil, served == nil, reply.status == 200 {
            // We asked for part of a file and S3 sent the whole thing. Passing
            // that on would write the entire object into a slot expecting a few
            // bytes. Refusing is the only safe answer.
            throw ProviderError.integrityFailure(
                detail: "a range was requested but the whole object was returned")
        }
        let total = Self.totalBytes(from: reply)
        return PayloadStream(totalBytes: total, servedRange: served, bytes: bytes)
    }

    // MARK: - Rename

    /// Renames a file.
    ///
    /// S3 has no rename. This is copy-then-delete, and the order is not a
    /// preference: a crash between the two steps leaves two copies of the file,
    /// whereas the other order can leave none. §254 says data safety outranks
    /// tidiness, and this is what that looks like.
    ///
    /// Three things guard against the ways this can go wrong, all found by
    /// cross-review R-006:
    ///
    ///   - The copy is conditional on the source being the exact version we
    ///     looked at, and on the destination being empty. So it cannot copy
    ///     content somebody else has just replaced, and cannot land on top of a
    ///     file that is already there.
    ///   - Before the original is removed, it is checked again. If it changed
    ///     while we were copying, it is LEFT ALONE — removing it would destroy
    ///     the new content, which was never copied anywhere.
    ///   - If the removal itself gives no answer, that is reported as an unknown
    ///     outcome rather than a plain failure, because the rename may well have
    ///     finished.
    public func rename(_ item: RemoteItemID, to newName: String) async throws -> RemoteItem {
        guard !newName.isEmpty, !newName.contains("/") else {
            throw ProviderError.invalidName(newName)
        }
        let oldKey = item.rawValue

        // A folder in S3 is a naming convention, not a thing. Renaming one means
        // copying every object underneath it — a long, interruptible operation
        // that is not what this method does. Doing the file version of it would
        // move the empty marker and silently strand the entire contents, while
        // reporting success. Refusing is the honest answer until the real
        // operation exists. R-006 (finding 9).
        guard !oldKey.hasSuffix("/") else {
            throw ProviderError.conflict(item)
        }

        let folder = oldKey.contains("/")
            ? String(oldKey[oldKey.startIndex...oldKey.lastIndex(of: "/")!])
            : ""
        let newKey = folder + newName
        guard newKey != oldKey else {
            return try await record(key: oldKey, kind: .file, size: nil, etag: nil,
                                lastModified: nil, checksum: nil)
        }

        // Look at the original first, so the copy can be tied to this exact
        // version of it.
        let before = try await perform(method: "HEAD", key: oldKey, operation: .rename, item: item)
        guard let sourceETag = before.header("ETag"), !sourceETag.isEmpty else {
            throw ProviderError.transient(
                underlying: "could not establish which version of \(oldKey) was being renamed")
        }
        if let size = before.header("Content-Length").flatMap(Int64.init),
           size > S3MultipartPlanner.maximumPartBytes {
            // One copy request cannot move an object this large; S3 requires the
            // piece-by-piece form, which this provider does not do yet. Saying so
            // plainly beats an HTTP 400 that the error mapping would classify as
            // worth retrying, which would retry for ever. R-006 (finding 11).
            throw ProviderError.itemTooLarge(limitInBytes: S3MultipartPlanner.maximumPartBytes)
        }

        var copyHeaders = refuseToOverwrite
        copyHeaders["x-amz-copy-source"] = Self.encodeCopySource(
            "/\(connection.endpoint.bucket)/\(oldKey)")
        copyHeaders["x-amz-copy-source-if-match"] = sourceETag

        let copied = try await perform(
            method: "PUT", key: newKey, extraHeaders: copyHeaders,
            operation: .rename, item: item)

        // A copy is another of S3's "200 OK with an error inside" calls. The
        // transport catches that, but the copy result is also the confirmation
        // that something was actually written, so its absence is not ignored.
        guard let result = S3XML.parse(copied.body), result.name == "CopyObjectResult" else {
            throw ProviderError.indeterminate(
                detail: "the copy step of a rename gave no confirmation; "
                    + "\(newKey) may or may not exist, so check before retrying")
        }

        // Look again before removing anything. The window between the copy and
        // this is small, but "small" is not "none", and what is at stake is
        // somebody else's newly saved work.
        let after = try await perform(method: "HEAD", key: oldKey, operation: .rename, item: item)
        guard after.header("ETag") == sourceETag else {
            throw ProviderError.conflict(item)
        }

        let renamed = try await identities.rename(from: oldKey, to: newKey) { previous in
            RemoteItem(
                id: previous?.id ?? PathIdentityMap.derivedIdentity(
                    connection: connection.id, key: newKey),
                provider: Self.identifier, connection: connection.id,
                remoteID: RemoteItemID(newKey),
                parentRemoteID: folder.isEmpty ? nil : RemoteItemID(folder),
                kind: .file, name: newName, sizeInBytes: previous?.sizeInBytes,
                // The DESTINATION's marker, not the original's.
                //
                // It is tempting to carry the old one forward, on the reasoning
                // that the bytes did not change — and for an ordinary file the
                // two are the same value anyway, because S3's marker is a
                // fingerprint of the content. But for a file that was uploaded
                // in pieces the marker is a fingerprint of the pieces, and
                // copying it produces a different one. Carrying the old value
                // forward would then disagree with the very next listing, and
                // the file would look changed a moment later instead of now.
                // Recording what is actually there is the lesser evil, and it
                // is the truth. R-006 (finding 10).
                contentGeneration: result.tidyValue("ETag")
                    .map { Generation($0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }
                    ?? previous?.contentGeneration,
                // The name and the key both changed, so this must, or nothing
                // downstream can tell the rename happened at all.
                metadataGeneration: Generation(
                    result.tidyValue("LastModified").map { "\(newKey)@\($0)" } ?? "\(newKey)@renamed"),
                remoteChecksum: previous?.remoteChecksum)
        }

        // Only now is the original removed.
        do {
            _ = try await perform(method: "DELETE", key: oldKey, operation: .delete, item: item)
        } catch let failure as ProviderError {
            // An unknown outcome must stay unknown. Turning it into a plain
            // conflict tells the caller a person needs to fix something, when in
            // fact the rename may have completed perfectly and only the
            // acknowledgement was lost. R-006 (finding 7).
            if failure.requiresReconciliation {
                throw ProviderError.indeterminate(
                    detail: "\(newKey) was written, but whether \(oldKey) was removed is unknown; "
                        + "check the destination rather than repeating the rename")
            }
            throw ProviderError.conflict(RemoteItemID(oldKey))
        }
        return renamed
    }

    // MARK: - Delete

    public func delete(_ item: RemoteItemID) async throws {
        _ = try await perform(method: "DELETE", key: item.rawValue, operation: .delete, item: item)
        try await identities.forget(item.rawValue)
    }

    // MARK: - Containers

    public func createContainer(named name: String, in parent: RemoteItemID?) async throws -> RemoteItem {
        guard !name.isEmpty, !name.contains("/") else { throw ProviderError.invalidName(name) }
        let prefix = parent.map { Self.containerPrefix(for: $0.rawValue) } ?? ""
        // The trailing slash IS the folder. Without it this is just a file.
        let key = prefix + name + "/"
        // Deliberately NOT guarded against overwriting, unlike a file upload.
        // The marker is an empty object whose only job is to exist, so writing
        // it again over an identical one destroys nothing — and making
        // "create this folder" fail because the folder is already there would
        // be a surprising answer to a harmless request.
        let reply = try await perform(
            method: "PUT", key: key, operation: .upload, item: RemoteItemID(key))
        return try await record(
            key: key, kind: .container, size: 0,
            etag: reply.header("ETag"), lastModified: reply.header("Date"), checksum: nil)
    }

    // MARK: - Quota

    public func quota() async throws -> ProviderQuota {
        // S3 genuinely has no concept of remaining space, and inventing a figure
        // would make §38's conservative fallback impossible to apply correctly.
        throw ProviderError.unsupportedOperation(.quota)
    }

    // MARK: - Plumbing

    private func perform(
        method: String,
        key: String,
        query: [(name: String, value: String)] = [],
        body: Data = Data(),
        extraHeaders: [String: String] = [:],
        operation: ProviderOperation,
        item: RemoteItemID? = nil
    ) async throws -> HTTPReply {
        try await transport.perform(
            method: method, key: key, query: query, body: body, extraHeaders: extraHeaders,
            credentials: try await connection.credentials(),
            operation: operation, item: item, at: clock())
    }

    private func performStreaming(
        method: String,
        key: String,
        extraHeaders: [String: String],
        operation: ProviderOperation,
        item: RemoteItemID?
    ) async throws -> (reply: HTTPReply, bytes: ByteChunks) {
        try await transport.performStreaming(
            method: method, key: key, extraHeaders: extraHeaders,
            credentials: try await connection.credentials(),
            operation: operation, item: item, at: clock())
    }

    /// Builds the record for a key, reusing whatever identity we already hold.
    private func record(
        key: String, kind: RemoteItemKind, size: Int64?, etag: String?,
        lastModified: String?, checksum: String? = nil
    ) async throws -> RemoteItem {
        let tag = etag.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        let parent = Self.parentKey(of: key)
        let observed = RemoteItem(
            id: PathIdentityMap.derivedIdentity(connection: connection.id, key: key),
            provider: Self.identifier, connection: connection.id,
            remoteID: RemoteItemID(key), parentRemoteID: parent.map { RemoteItemID($0) },
            kind: kind, name: Self.displayName(of: key), sizeInBytes: size,
            contentGeneration: tag.map(Generation.init),
            // The key is part of this deliberately. A rename changes where the
            // object is without changing a byte of it, and that has to be
            // visible as a metadata change or nothing downstream notices.
            metadataGeneration: Generation("\(key)@\(lastModified ?? tag ?? "unknown")"),
            // ONLY a checksum S3 stated outright.
            //
            // An earlier version treated the ETag as one whenever it had no
            // dash in it. That is wrong in a way that is easy to miss: a file
            // stored in a bucket with managed encryption also has an ETag with
            // no dash, and it is not a fingerprint of the content at all.
            // Comparing it against a locally computed one would report perfectly
            // good files as corrupted. R-006 (finding 13).
            remoteChecksum: checksum)
        return try await identities.remember(observed)
    }

    // MARK: - Small conversions

    /// The prefix that a container identifier stands for. Always ends in a
    /// slash, because a prefix without one matches sibling names too — "photo"
    /// would match "photos-old/" as well as "photo/".
    static func containerPrefix(for key: String) -> String {
        key.isEmpty || key.hasSuffix("/") ? key : key + "/"
    }

    /// The last path component, which is what a person sees.
    static func displayName(of key: String) -> String {
        let trimmed = key.hasSuffix("/") ? String(key.dropLast()) : key
        guard let slash = trimmed.lastIndex(of: "/") else { return trimmed }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    /// The containing folder's key, or `nil` at the top level.
    static func parentKey(of key: String) -> String? {
        let trimmed = key.hasSuffix("/") ? String(key.dropLast()) : key
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        return String(trimmed[trimmed.startIndex...slash])
    }

    /// Reads `Content-Range: bytes 2-5/11` into the range actually served.
    ///
    /// S3's form counts the last byte in; CloudMapped's stops before it, hence
    /// the `+ 1`. This is the same off-by-one as the request side and it is
    /// spelled out in both places on purpose.
    static func servedRange(from header: String) -> ByteRange? {
        let text = header.replacingOccurrences(of: "bytes ", with: "")
        guard let slash = text.firstIndex(of: "/") else { return nil }
        let span = text[text.startIndex..<slash]
        let ends = span.split(separator: "-", maxSplits: 1)
        guard ends.count == 2, let low = Int64(ends[0]), let high = Int64(ends[1]) else { return nil }
        // Checked arithmetic. A reply saying the last byte is the largest number
        // a computer can hold would otherwise crash the whole application while
        // working out "the byte after that" — and this value comes from a remote
        // server, which §160 says to treat as untrusted. R-006 (finding 14).
        let (endExclusive, overflowed) = high.addingReportingOverflow(1)
        guard !overflowed else { return nil }
        return ByteRange(lowerBound: low, upperBound: endExclusive)
    }

    /// How big the whole object is, whichever way the reply said it.
    static func totalBytes(from reply: HTTPReply) -> Int64? {
        if let range = reply.header("Content-Range"), let slash = range.lastIndex(of: "/") {
            let whole = range[range.index(after: slash)...]
            if whole != "*", let total = Int64(whole) { return total }
        }
        return reply.header("Content-Length").flatMap(Int64.init)
    }

    /// A copy source goes in a header, so its slashes have to survive while
    /// everything else in the key is escaped.
    static func encodeCopySource(_ source: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "/-._~")
        return source.addingPercentEncoding(withAllowedCharacters: allowed) ?? source
    }

    /// Whether a failure is S3 saying it did not like the continuation token.
    static func looksLikeARejectedToken(_ error: ProviderError) -> Bool {
        if case let .transient(underlying) = error {
            return underlying == "InvalidArgument" || underlying == "InvalidToken"
                || underlying == "BadRequest"
        }
        if case .invalidPageToken = error { return true }
        return false
    }
}
