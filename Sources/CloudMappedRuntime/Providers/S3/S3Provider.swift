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
    private let identities: S3IdentityMap
    /// Where "now" comes from. Injected so a test signs against a fixed instant
    /// and gets the same bytes every run.
    private let clock: @Sendable () -> Date

    public init(
        connection: S3Connection,
        sender: any HTTPSending,
        planner: S3MultipartPlanner = S3MultipartPlanner(),
        identities: S3IdentityMap = S3IdentityMap(),
        supportState: ProviderSupportState = .experimental,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.connection = connection
        self.transport = S3Transport(sender: sender, endpoint: connection.endpoint)
        self.planner = planner
        self.identities = identities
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
            guard let key = entry.value("Key"), !key.isEmpty else { continue }
            // The marker object for a folder is not a file in that folder.
            if key == prefix { continue }
            items.append(await record(
                key: key, kind: key.hasSuffix("/") ? .container : .file,
                size: entry.integer("Size"),
                etag: entry.value("ETag"),
                lastModified: entry.value("LastModified")))
        }
        for folder in root.all("CommonPrefixes") {
            guard let key = folder.value("Prefix"), !key.isEmpty, key != prefix else { continue }
            items.append(await record(key: key, kind: .container, size: nil, etag: nil, lastModified: nil))
        }

        // S3 sends a continuation token even on a complete listing sometimes;
        // `IsTruncated` is the authority on whether there is more.
        let truncated = root.value("IsTruncated")?.lowercased() == "true"
        let next = truncated ? root.value("NextContinuationToken") : nil
        return ItemPage(items: items, nextPageToken: next?.isEmpty == false ? next : nil)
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
        case .multipart:
            return try await uploadInParts(source, key: key, maximumChunkBytes: maximumChunkBytes)
        }
    }

    private enum Approach { case single, multipart }

    /// Whether this upload goes in one piece or many.
    ///
    /// An unknown size always goes multi-part. A source that will not say how
    /// big it is could be any size at all, and the one-piece path has to hold
    /// the whole thing in memory — so guessing "probably small" is how a machine
    /// runs out of memory on someone else's file.
    private func planned(for source: any PayloadSource) -> Approach {
        guard let total = source.totalBytes else { return .multipart }
        if case .success(.single) = planner.plan(size: total) { return .single }
        return .multipart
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
        let reply = try await perform(
            method: "PUT", key: key, body: body, operation: .upload, item: RemoteItemID(key))
        return await record(
            key: key, kind: .file, size: Int64(body.count),
            etag: reply.header("ETag"), lastModified: reply.header("Date"))
    }

    private func uploadInParts(
        _ source: any PayloadSource, key: String, maximumChunkBytes: Int
    ) async throws -> RemoteItem {
        let item = RemoteItemID(key)
        let start = try await perform(
            method: "POST", key: key, query: [("uploads", "")], operation: .upload, item: item)
        guard let uploadID = S3XML.parse(start.body)?.value("UploadId"), !uploadID.isEmpty else {
            throw ProviderError.transient(underlying: "S3 did not return an upload identifier")
        }

        // S3 refuses any part below 5 MiB except the last one. That is a floor
        // the caller cannot go under, so a caller asking for smaller pieces gets
        // the floor — stated here rather than silently substituted, because a
        // caller that set a small bound to protect memory deserves to know the
        // real figure is 5 MiB.
        let partBytes = Int(max(Int64(maximumChunkBytes), S3MultipartPlanner.minimumPartBytes))

        var finished: [(number: Int, etag: String)] = []
        var pending = Data()
        var number = 1
        var total: Int64 = 0

        func sendOnePart(_ payload: Data) async throws {
            let reply = try await perform(
                method: "PUT", key: key,
                query: [("partNumber", String(number)), ("uploadId", uploadID)],
                body: payload, operation: .upload, item: item)
            guard let etag = reply.header("ETag"), !etag.isEmpty else {
                throw ProviderError.integrityFailure(
                    detail: "S3 accepted part \(number) without saying what it stored")
            }
            finished.append((number, etag))
            total += Int64(payload.count)
            number += 1
        }

        do {
            for try await chunk in source.chunks(ofAtMost: maximumChunkBytes) {
                pending.append(chunk)
                while pending.count >= partBytes {
                    let piece = pending.prefix(partBytes)
                    pending.removeFirst(partBytes)
                    try await sendOnePart(Data(piece))
                }
                guard finished.count < S3MultipartPlanner.maximumParts else {
                    throw ProviderError.itemTooLarge(limitInBytes: nil)
                }
            }
            // The remainder, and the empty-file case: a zero-byte object still
            // needs one part, or there is nothing for S3 to assemble.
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
        return await record(
            key: key, kind: .file, size: total,
            etag: S3XML.parse(done.body)?.value("ETag") ?? done.header("ETag"),
            lastModified: done.header("Date"))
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
                return PayloadStream(
                    totalBytes: 0, servedRange: range,
                    bytes: AsyncThrowingStream { $0.finish() })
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

    public func rename(_ item: RemoteItemID, to newName: String) async throws -> RemoteItem {
        guard !newName.isEmpty, !newName.contains("/") else {
            throw ProviderError.invalidName(newName)
        }
        let oldKey = item.rawValue
        let folder = oldKey.contains("/")
            ? String(oldKey[oldKey.startIndex...oldKey.lastIndex(of: "/")!])
            : ""
        let newKey = folder + newName
        guard newKey != oldKey else {
            return await record(key: oldKey, kind: .file, size: nil, etag: nil, lastModified: nil)
        }

        // Copy first. If this fails, nothing has changed and the original is
        // untouched — which is the whole reason it goes first.
        let copySource = "/\(connection.endpoint.bucket)/\(oldKey)"
        let copied = try await perform(
            method: "PUT", key: newKey,
            extraHeaders: ["x-amz-copy-source": Self.encodeCopySource(copySource)],
            operation: .rename, item: item)

        // A copy is another of S3's "200 OK with an error inside" calls. The
        // transport catches that, but the copy result is also the confirmation
        // that something was actually written, so its absence is not ignored.
        guard let result = S3XML.parse(copied.body), result.name == "CopyObjectResult" else {
            throw ProviderError.indeterminate(
                detail: "the copy step of a rename gave no confirmation; "
                    + "\(newKey) may or may not exist, so check before retrying")
        }

        let known = await identities.item(forKey: oldKey)
        let renamed = await identities.rename(from: oldKey, to: newKey) { previous in
            RemoteItem(
                id: previous?.id ?? S3IdentityMap.derivedIdentity(
                    connection: connection.id, key: newKey),
                provider: Self.identifier, connection: connection.id,
                remoteID: RemoteItemID(newKey),
                parentRemoteID: folder.isEmpty ? nil : RemoteItemID(folder),
                kind: .file, name: newName, sizeInBytes: previous?.sizeInBytes,
                // The bytes did not move, so this must not either. §72: a sync
                // that cannot tell a rename from an edit re-uploads the file.
                contentGeneration: previous?.contentGeneration,
                // The name and the key both changed, so this must, or nothing
                // downstream can tell the rename happened at all.
                metadataGeneration: Generation(
                    result.value("LastModified").map { "\(newKey)@\($0)" } ?? "\(newKey)@renamed"),
                remoteChecksum: previous?.remoteChecksum)
        }
        _ = known

        // Only now is the original removed. If this fails there are two copies,
        // which is recoverable; the other order risks none, which is not.
        do {
            _ = try await perform(
                method: "DELETE", key: oldKey, operation: .delete, item: item)
        } catch {
            throw ProviderError.conflict(RemoteItemID(oldKey))
        }
        return renamed
    }

    // MARK: - Delete

    public func delete(_ item: RemoteItemID) async throws {
        _ = try await perform(method: "DELETE", key: item.rawValue, operation: .delete, item: item)
        await identities.forget(item.rawValue)
    }

    // MARK: - Containers

    public func createContainer(named name: String, in parent: RemoteItemID?) async throws -> RemoteItem {
        guard !name.isEmpty, !name.contains("/") else { throw ProviderError.invalidName(name) }
        let prefix = parent.map { Self.containerPrefix(for: $0.rawValue) } ?? ""
        // The trailing slash IS the folder. Without it this is just a file.
        let key = prefix + name + "/"
        let reply = try await perform(
            method: "PUT", key: key, operation: .upload, item: RemoteItemID(key))
        return await record(
            key: key, kind: .container, size: 0,
            etag: reply.header("ETag"), lastModified: reply.header("Date"))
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
    ) async throws -> (reply: HTTPReply, bytes: AsyncThrowingStream<Data, Error>) {
        try await transport.performStreaming(
            method: method, key: key, extraHeaders: extraHeaders,
            credentials: try await connection.credentials(),
            operation: operation, item: item, at: clock())
    }

    /// Builds the record for a key, reusing whatever identity we already hold.
    private func record(
        key: String, kind: RemoteItemKind, size: Int64?, etag: String?, lastModified: String?
    ) async -> RemoteItem {
        let tag = etag.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        let parent = Self.parentKey(of: key)
        let observed = RemoteItem(
            id: S3IdentityMap.derivedIdentity(connection: connection.id, key: key),
            provider: Self.identifier, connection: connection.id,
            remoteID: RemoteItemID(key), parentRemoteID: parent.map { RemoteItemID($0) },
            kind: kind, name: Self.displayName(of: key), sizeInBytes: size,
            contentGeneration: tag.map(Generation.init),
            // The key is part of this deliberately. A rename changes where the
            // object is without changing a byte of it, and that has to be
            // visible as a metadata change or nothing downstream notices.
            metadataGeneration: Generation("\(key)@\(lastModified ?? tag ?? "unknown")"),
            // Only when it is genuinely an MD5 of the content. S3's ETag for a
            // multi-part object ends in "-<number of parts>" and is a
            // fingerprint of fingerprints, which matches nothing computed
            // locally — reporting it as a checksum would cause a false
            // corruption alarm on every large file.
            remoteChecksum: tag.flatMap { $0.contains("-") ? nil : $0 })
        return await identities.remember(observed)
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
        return ByteRange(lowerBound: low, upperBound: high + 1)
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
