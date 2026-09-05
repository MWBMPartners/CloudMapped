// =============================================================================
// CloudMapped — InMemoryS3.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A pretend S3 that lives in memory and speaks the same language as the real
//   one: the same URLs, the same XML, the same error codes, the same odd
//   corners. `S3Provider` cannot tell the difference, because it is only ever
//   handed replies through the same small sending interface the real network
//   uses.
//
// WHY BOTHER
//   §151 requires every provider to pass one shared suite of checks. Running
//   that suite needs a destination. Using a real bucket would mean the checks
//   only run when someone has an account, an internet connection and a spare
//   few pounds — which in practice means they stop being run.
//
//   With this, the whole of `S3Provider` is exercised on every commit: the
//   signing, the URLs, the XML, the multi-part dance, the error handling. What
//   is NOT proven is that Amazon behaves the way this thinks it does. That
//   check needs a real bucket and is a separate, deliberate step.
//
// IT IS DELIBERATELY UNFRIENDLY
//   It rejects unsigned requests, refuses continuation tokens it did not issue,
//   returns pages of two so pagination is actually exercised, and can be told to
//   answer "200 OK" while carrying an error — the trap that would otherwise
//   report a failed upload as a finished one.
//
//   It lives in the test target, not in the shipped library, so there is no
//   route by which a real build could end up talking to it.
// =============================================================================

import Foundation
import CryptoKit
@testable import CloudMappedRuntime
import CloudMappedCore

/// A stand-in S3 service holding everything in memory.
actor InMemoryS3: HTTPSending {

    /// A stored object.
    struct Object {
        var bytes: Data
        var etag: String
        var lastModified: String
    }

    /// A multi-part upload in progress.
    private struct PendingUpload {
        var key: String
        var parts: [Int: Data] = [:]
    }

    /// Ways of behaving badly on purpose, so the awkward paths can be tested.
    struct Faults: Sendable {
        /// Answer the "finish this upload" call with 200 and an error inside.
        var completeReturnsSuccessCarryingAnError = false
        /// Refuse the copy step of a rename.
        var copyFails = false
        /// Refuse the delete that follows a successful copy, which leaves two
        /// copies of the file — the outcome §254 prefers to losing one.
        var deleteAfterCopyFails = false
        /// Fail every part upload, so the abandon-the-leftovers path runs.
        var partUploadFails = false
        init() {}
    }

    private let bucket: String
    private let pageSize: Int
    private var objects: [String: Object] = [:]
    private var uploads: [String: PendingUpload] = [:]
    private var nextUploadNumber = 1
    var faults = Faults()

    /// What was asked of it, for tests that care about the requests themselves
    /// rather than the answers.
    private(set) var requestLog: [(method: String, key: String, query: [String: String])] = []

    init(bucket: String, pageSize: Int = 2) {
        self.bucket = bucket
        self.pageSize = pageSize
    }

    func setFaults(_ faults: Faults) { self.faults = faults }
    func keys() -> [String] { objects.keys.sorted() }
    func object(_ key: String) -> Object? { objects[key] }
    func abandonedUploadCount() -> Int { uploads.count }
    func put(_ key: String, _ bytes: Data) { objects[key] = Self.store(bytes) }

    // MARK: - The front door

    func send(_ request: S3Request, body: Data) async throws -> HTTPReply {
        // Every real request is signed, so an unsigned one is a bug worth
        // catching here rather than discovering against a real bucket as an
        // unexplained 403.
        guard request.headers["Authorization"]?.hasPrefix("AWS4-HMAC-SHA256") == true,
              request.signedHeadersArePresent else {
            return Self.failure(403, "SignatureDoesNotMatch")
        }
        guard let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false) else {
            return Self.failure(400, "InvalidURI")
        }

        var query: [String: String] = [:]
        for pair in (components.percentEncodedQuery ?? "").split(separator: "&") {
            let halves = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(halves[0]).removingPercentEncoding ?? String(halves[0])
            let value = halves.count > 1
                ? (String(halves[1]).removingPercentEncoding ?? String(halves[1])) : ""
            query[name] = value
        }

        var key = request.url.path(percentEncoded: false)
        key = String(key.dropFirst())                       // the leading "/"
        if key.hasPrefix(bucket + "/") { key = String(key.dropFirst(bucket.count + 1)) }
        else if key == bucket { key = "" }

        requestLog.append((request.method, key, query))

        switch request.method {
        case "GET" where key.isEmpty:
            return list(query: query)
        case "GET":
            return get(key: key, range: request.headers["Range"])
        case "POST" where query["uploads"] != nil:
            return beginMultipart(key: key)
        case "POST" where query["uploadId"] != nil:
            return completeMultipart(uploadID: query["uploadId"]!, body: body)
        case "PUT" where query["uploadId"] != nil:
            return uploadPart(uploadID: query["uploadId"]!,
                              number: Int(query["partNumber"] ?? "") ?? 0, body: body)
        case "PUT" where request.headers["x-amz-copy-source"] != nil:
            return copy(from: request.headers["x-amz-copy-source"]!, to: key)
        case "PUT":
            objects[key] = Self.store(body)
            return HTTPReply(status: 200, headers: ["ETag": "\"\(objects[key]!.etag)\"",
                                                    "Date": objects[key]!.lastModified])
        case "DELETE" where query["uploadId"] != nil:
            uploads.removeValue(forKey: query["uploadId"]!)
            return HTTPReply(status: 204)
        case "DELETE":
            if faults.deleteAfterCopyFails { return Self.failure(500, "InternalError") }
            // S3 does not complain about deleting something that is not there.
            objects.removeValue(forKey: key)
            return HTTPReply(status: 204)
        default:
            return Self.failure(405, "MethodNotAllowed")
        }
    }

    // MARK: - Listing

    private func list(query: [String: String]) -> HTTPReply {
        let prefix = query["prefix"] ?? ""
        let delimiter = query["delimiter"] ?? ""

        var files: [String] = []
        var folders: Set<String> = []
        for key in objects.keys.sorted() where key.hasPrefix(prefix) {
            let rest = String(key.dropFirst(prefix.count))
            if !delimiter.isEmpty, let slash = rest.firstIndex(of: "/"),
               rest.index(after: slash) != rest.endIndex {
                folders.insert(prefix + rest[rest.startIndex...slash])
            } else {
                files.append(key)
            }
        }

        // Contents and common prefixes share one page budget, as they do in the
        // real thing — a detail that matters, because a listing which paginated
        // them separately would drop entries.
        var entries: [(key: String, isFolder: Bool)] =
            files.map { ($0, false) } + folders.sorted().map { ($0, true) }
        entries.sort { $0.key < $1.key }

        if let token = query["continuation-token"] {
            guard let after = Self.decodeToken(token) else {
                // Rejecting rather than restarting. A listing that silently
                // started over would re-report every object as new.
                return Self.failure(400, "InvalidArgument")
            }
            entries = entries.filter { $0.key > after }
        }

        let page = Array(entries.prefix(pageSize))
        let truncated = entries.count > pageSize

        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ListBucketResult>"
        xml += "<Name>\(bucket)</Name><Prefix>\(S3XML.escape(prefix))</Prefix>"
        xml += "<KeyCount>\(page.count)</KeyCount><MaxKeys>\(pageSize)</MaxKeys>"
        xml += "<IsTruncated>\(truncated)</IsTruncated>"
        for entry in page {
            if entry.isFolder {
                xml += "<CommonPrefixes><Prefix>\(S3XML.escape(entry.key))</Prefix></CommonPrefixes>"
            } else if let object = objects[entry.key] {
                xml += "<Contents><Key>\(S3XML.escape(entry.key))</Key>"
                xml += "<Size>\(object.bytes.count)</Size>"
                xml += "<ETag>&quot;\(object.etag)&quot;</ETag>"
                xml += "<LastModified>\(object.lastModified)</LastModified></Contents>"
            }
        }
        if truncated, let last = page.last {
            xml += "<NextContinuationToken>\(Self.encodeToken(last.key))</NextContinuationToken>"
        }
        xml += "</ListBucketResult>"
        return HTTPReply(status: 200, body: Data(xml.utf8))
    }

    // MARK: - Objects

    private func get(key: String, range: String?) -> HTTPReply {
        guard let object = objects[key] else { return Self.failure(404, "NoSuchKey") }
        guard let range else {
            return HTTPReply(status: 200,
                             headers: ["ETag": "\"\(object.etag)\"",
                                       "Content-Length": "\(object.bytes.count)"],
                             body: object.bytes)
        }
        // "bytes=2-5", counting the last byte in.
        let text = range.replacingOccurrences(of: "bytes=", with: "")
        let ends = text.split(separator: "-", maxSplits: 1)
        guard ends.count == 2, let low = Int(ends[0]), let high = Int(ends[1]),
              low <= high, low < object.bytes.count else {
            return Self.failure(416, "InvalidRange")
        }
        let last = min(high, object.bytes.count - 1)
        let slice = object.bytes.subdata(in: low..<(last + 1))
        return HTTPReply(
            status: 206,
            headers: ["ETag": "\"\(object.etag)\"",
                      "Content-Length": "\(slice.count)",
                      "Content-Range": "bytes \(low)-\(last)/\(object.bytes.count)"],
            body: slice)
    }

    private func copy(from source: String, to key: String) -> HTTPReply {
        if faults.copyFails { return Self.failure(403, "AccessDenied") }
        var from = source.removingPercentEncoding ?? source
        if from.hasPrefix("/") { from.removeFirst() }
        if from.hasPrefix(bucket + "/") { from = String(from.dropFirst(bucket.count + 1)) }
        guard let object = objects[from] else { return Self.failure(404, "NoSuchKey") }
        objects[key] = object
        let xml = "<CopyObjectResult><ETag>&quot;\(object.etag)&quot;</ETag>"
            + "<LastModified>\(Self.timestamp(offsetBy: 1))</LastModified></CopyObjectResult>"
        return HTTPReply(status: 200, body: Data(xml.utf8))
    }

    // MARK: - Multi-part

    private func beginMultipart(key: String) -> HTTPReply {
        let id = "upload-\(nextUploadNumber)"
        nextUploadNumber += 1
        uploads[id] = PendingUpload(key: key)
        let xml = "<InitiateMultipartUploadResult><Bucket>\(bucket)</Bucket>"
            + "<Key>\(S3XML.escape(key))</Key><UploadId>\(id)</UploadId>"
            + "</InitiateMultipartUploadResult>"
        return HTTPReply(status: 200, body: Data(xml.utf8))
    }

    private func uploadPart(uploadID: String, number: Int, body: Data) -> HTTPReply {
        if faults.partUploadFails { return Self.failure(500, "InternalError") }
        guard uploads[uploadID] != nil else { return Self.failure(404, "NoSuchUpload") }
        guard number >= 1 else { return Self.failure(400, "InvalidPart") }
        uploads[uploadID]!.parts[number] = body
        return HTTPReply(status: 200, headers: ["ETag": "\"\(Self.md5(body))\""])
    }

    private func completeMultipart(uploadID: String, body: Data) -> HTTPReply {
        guard let upload = uploads[uploadID] else { return Self.failure(404, "NoSuchUpload") }
        if faults.completeReturnsSuccessCarryingAnError {
            // The real thing does this, and it is the single most dangerous
            // reply in the whole protocol.
            uploads.removeValue(forKey: uploadID)
            return HTTPReply(status: 200, body: Data(
                "<Error><Code>InternalError</Code><Message>failed</Message></Error>".utf8))
        }
        // Assembled in the order the client listed the parts, which is what the
        // real service does — and why sending them out of order corrupts a file.
        guard let listed = S3XML.parse(body)?.all("Part"), !listed.isEmpty else {
            return Self.failure(400, "MalformedXML")
        }
        var assembled = Data()
        var fingerprints = Data()
        for part in listed {
            guard let number = part.integer("PartNumber"),
                  let piece = upload.parts[Int(number)] else {
                return Self.failure(400, "InvalidPart")
            }
            assembled.append(piece)
            fingerprints.append(Data(Insecure.MD5.hash(data: piece)))
        }
        uploads.removeValue(forKey: uploadID)
        let etag = "\(Self.md5(fingerprints))-\(listed.count)"
        objects[upload.key] = Object(
            bytes: assembled, etag: etag, lastModified: Self.timestamp())
        let xml = "<CompleteMultipartUploadResult><Bucket>\(bucket)</Bucket>"
            + "<Key>\(S3XML.escape(upload.key))</Key><ETag>&quot;\(etag)&quot;</ETag>"
            + "</CompleteMultipartUploadResult>"
        return HTTPReply(status: 200, body: Data(xml.utf8))
    }

    // MARK: - Odds and ends

    private static func store(_ bytes: Data) -> Object {
        Object(bytes: bytes, etag: md5(bytes), lastModified: timestamp())
    }

    private static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A fixed clock. Tests must not depend on the wall clock, and a listing
    /// whose timestamps changed between runs would make failures unreproducible.
    private static func timestamp(offsetBy seconds: Int = 0) -> String {
        "2026-09-05T12:00:\(String(format: "%02d", seconds))Z"
    }

    private static func encodeToken(_ key: String) -> String {
        "cm~" + Data(key.utf8).base64EncodedString()
    }

    private static func decodeToken(_ token: String) -> String? {
        guard token.hasPrefix("cm~"),
              let data = Data(base64Encoded: String(token.dropFirst(3))),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private static func failure(_ status: Int, _ code: String) -> HTTPReply {
        HTTPReply(status: status, body: Data(
            "<?xml version=\"1.0\"?><Error><Code>\(code)</Code><Message>\(code)</Message></Error>".utf8))
    }
}
