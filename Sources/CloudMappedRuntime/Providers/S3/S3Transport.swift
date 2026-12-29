// =============================================================================
// CloudMapped — S3Transport.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   This is the piece that actually sends a request over the network and reads
//   the reply. Everything else in the S3 folder works out WHAT to send; this
//   does the sending.
//
// WHY IT IS A SEPARATE, SWAPPABLE PIECE
//   Sending real network requests in a test is slow, needs an internet
//   connection, needs a real account, and gives different answers on different
//   days. So the sending step is defined as a small interface that something
//   else provides. In the real app that something is Apple's networking code.
//   In tests it is a stand-in that returns whatever reply the test wants,
//   including failures that are hard to produce on purpose against a real
//   service — a timeout, a rate limit, a reply that says "fine" while carrying
//   an error inside it.
//
//   Without this split, the only way to test the failure handling would be to
//   break a real S3 bucket on purpose.
// =============================================================================

import Foundation
import CloudMappedCore

/// What came back from a request.
public struct HTTPReply: Sendable, Hashable {
    /// The numeric status, such as 200 for success or 404 for "not found".
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// Looks a header up without caring about upper or lower case, because
    /// servers are inconsistent about it and a case-sensitive lookup silently
    /// finds nothing.
    public func header(_ name: String) -> String? {
        let wanted = name.lowercased()
        return headers.first { $0.key.lowercased() == wanted }?.value
    }
}

/// Something that can send a request and give back the reply.
///
/// Deliberately tiny. The less this interface does, the easier it is to
/// substitute, and the more of the interesting behaviour stays in code that can
/// be tested without a network.
public protocol HTTPSending: Sendable {
    func send(_ request: S3Request, body: Data) async throws -> HTTPReply

    /// Sends a request and hands back the reply's headers immediately, with the
    /// body arriving in pieces afterwards.
    ///
    /// This exists for downloads. A download can be far larger than memory, so
    /// waiting for the whole thing before returning would defeat §67's promise
    /// that a large file never has to fit in memory. Everything else in S3 has
    /// small replies and uses ``send(_:body:)``.
    func stream(
        _ request: S3Request, body: Data
    ) async throws -> (reply: HTTPReply, bytes: ByteChunks)
}

public extension HTTPSending {
    /// The obvious fallback: fetch it all, then hand it over in one piece.
    ///
    /// Correct but not bounded, so it is only appropriate for a sender whose
    /// replies are known to be small — which is true of every test stand-in.
    /// The real sender overrides this.
    func stream(
        _ request: S3Request, body: Data
    ) async throws -> (reply: HTTPReply, bytes: ByteChunks) {
        let reply = try await send(request, body: body)
        return (reply, ByteChunks.of(reply.body, inPiecesOfAtMost: 64 * 1024))
    }
}

/// Reads S3's replies and turns them into either a result or a clear error.
public struct S3Transport: Sendable {
    private let sender: any HTTPSending
    private let builder: S3RequestBuilder

    public init(sender: any HTTPSending, endpoint: S3Endpoint) {
        self.sender = sender
        self.builder = S3RequestBuilder(endpoint: endpoint)
    }

    /// Sends a request and converts anything that went wrong into an error the
    /// rest of CloudMapped understands.
    ///
    /// The important part is the last step. S3 can reply "200 OK" and still put
    /// an error inside the reply — the "finish this multi-part upload" call does
    /// exactly that. Checking only the status number would record a failed
    /// upload as a successful one, which is the most damaging mistake this
    /// layer could make.
    public func perform(
        method: String,
        key: String,
        query: [(name: String, value: String)] = [],
        body: Data = Data(),
        extraHeaders: [String: String] = [:],
        credentials: AWSSignatureV4.Credentials,
        operation: ProviderOperation,
        item: RemoteItemID? = nil,
        at date: Date
    ) async throws -> HTTPReply {
        let request = builder.build(
            method: method, key: key, query: query, payload: body,
            extraHeaders: extraHeaders, credentials: credentials, at: date)

        let reply: HTTPReply
        do {
            reply = try await sender.send(request, body: body)
        } catch let error as ProviderError {
            throw error
        } catch {
            // The request went out and no answer came back. We do not know
            // whether S3 acted on it, so this must NOT be retried blindly — the
            // object may already be there, and sending it again would create a
            // second copy.
            throw S3ErrorMapping.transportError(error, requestWasSent: true)
        }

        try Self.rejectIfItWentWrong(reply, operation: operation, item: item)
        return reply
    }

    /// The same thing, but for downloads: the reply's headers come back at once
    /// and the body arrives in pieces.
    ///
    /// A failure still has to be classified, and the explanation for a failure
    /// lives in the body — so on anything other than a success the body IS
    /// collected first, bounded by ``S3XML/maximumBytes``. That is safe because
    /// an S3 error reply is a few hundred bytes; it is only the successful
    /// downloads that are large.
    public func performStreaming(
        method: String,
        key: String,
        query: [(name: String, value: String)] = [],
        extraHeaders: [String: String] = [:],
        credentials: AWSSignatureV4.Credentials,
        operation: ProviderOperation,
        item: RemoteItemID? = nil,
        at date: Date
    ) async throws -> (reply: HTTPReply, bytes: ByteChunks) {
        let request = builder.build(
            method: method, key: key, query: query, payload: Data(),
            extraHeaders: extraHeaders, credentials: credentials, at: date)

        let reply: HTTPReply
        let bytes: ByteChunks
        do {
            (reply, bytes) = try await sender.stream(request, body: Data())
        } catch let error as ProviderError {
            throw error
        } catch {
            // A download that never answered changed nothing at the provider,
            // but this method is shared, so the conservative reading applies.
            throw S3ErrorMapping.transportError(error, requestWasSent: true)
        }

        guard (200..<300).contains(reply.status) else {
            var explanation = Data()
            for try await chunk in bytes where explanation.count < S3XML.maximumBytes {
                explanation.append(chunk)
            }
            let carrying = HTTPReply(status: reply.status, headers: reply.headers, body: explanation)
            try Self.rejectIfItWentWrong(carrying, operation: operation, item: item)
            // Reaching here would mean a non-success status the mapping had no
            // opinion about, which should be impossible — but silently returning
            // it as a success is exactly the mistake this file exists to avoid.
            throw ProviderError.transient(underlying: "unclassified HTTP \(reply.status)")
        }
        return (reply, bytes)
    }

    /// Turns a reply into an error, when it is one.
    ///
    /// Shared by both paths on purpose. Two copies of this logic would drift,
    /// and the half that drifted would be the one that lets a failed upload look
    /// like a finished one.
    static func rejectIfItWentWrong(
        _ reply: HTTPReply, operation: ProviderOperation, item: RemoteItemID?
    ) throws {
        let code = errorCode(in: reply.body)
        let retryAfter = reply.header("Retry-After").flatMap(TimeInterval.init)
        if let problem = S3ErrorMapping.error(
            status: reply.status, errorCode: code, retryAfter: retryAfter,
            operation: operation, item: item
        ) {
            throw problem
        }
    }

    /// Pulls the `<Code>` value out of an S3 error reply.
    ///
    /// S3 answers in XML. Rather than pull in an XML parser for one value, this
    /// finds the tag directly. That is a deliberate trade: it is simpler and has
    /// no dependency, and if it fails to find a code the caller falls back to
    /// judging by the status number alone, which is safe.
    public static func errorCode(in body: Data) -> String? {
        guard !body.isEmpty,
              let text = String(data: body, encoding: .utf8),
              let start = text.range(of: "<Code>"),
              let end = text.range(of: "</Code>", range: start.upperBound..<text.endIndex)
        else { return nil }
        let code = String(text[start.upperBound..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? nil : code
    }
}

/// The real sender, using Apple's networking.
///
/// This is the only part of the S3 code that cannot be tested without a
/// network, which is why it is kept as small as it possibly can be.
public struct URLSessionSender: HTTPSending {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: S3Request, body: Data) async throws -> HTTPReply {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        if !body.isEmpty { urlRequest.httpBody = body }

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.transient(underlying: "the reply was not an HTTP response")
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let name = key as? String, let text = value as? String { headers[name] = text }
        }
        return HTTPReply(status: http.statusCode, headers: headers, body: data)
    }

    /// The genuinely streaming path, used for downloads.
    ///
    /// Apple hands bytes over one at a time; they are gathered into pieces of a
    /// fixed size before being passed on, because yielding a single byte at a
    /// time would be correct but painfully slow.
    ///
    /// Nothing is read until the caller asks for the next piece. An earlier
    /// version ran the reading on its own and queued whatever the caller had not
    /// taken yet, which for a slow reader meant the whole file ended up in
    /// memory — the exact thing §67 forbids. Cross-review R-006 (finding 8).
    public func stream(
        _ request: S3Request, body: Data
    ) async throws -> (reply: HTTPReply, bytes: ByteChunks) {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        if !body.isEmpty { urlRequest.httpBody = body }

        let (asyncBytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.transient(underlying: "the reply was not an HTTP response")
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let name = key as? String, let text = value as? String { headers[name] = text }
        }
        // The body is deliberately EMPTY here. It has not arrived yet, and
        // putting a partial one in would invite code to judge the reply on it.
        let reply = HTTPReply(status: http.statusCode, headers: headers, body: Data())

        // One reader, shared by every iteration, because a network body can only
        // be read once. A second iteration finds it already finished, which is
        // the truth rather than a silently empty answer.
        let reader = AsyncBytesReader(asyncBytes, pieceBytes: Self.pieceBytes)
        return (reply, ByteChunks { { try await reader.nextPiece() } })
    }

    /// How much is gathered before passing bytes on. 64 KiB is the usual
    /// compromise: small enough to keep memory flat, large enough that the
    /// per-piece overhead disappears.
    private static let pieceBytes = 64 * 1024
}

/// Gathers Apple's one-byte-at-a-time delivery into usable pieces, and only
/// when asked.
///
/// An actor because the reading position must not be shared by two callers at
/// once — two readers advancing the same connection would each get half a file
/// and neither would notice.
/// Gathers Apple's one-byte-at-a-time delivery into usable pieces, and only
/// when asked.
///
/// A network body can be read exactly once, by exactly one reader, and reading
/// the next byte is a mutating operation on a value that has to survive across
/// waiting. That combination does not fit an actor: Swift will not let a
/// mutating call be made on an actor's own storage across a suspension point,
/// because it cannot prove nobody else got in.
///
/// So this takes responsibility for it explicitly. A flag says whether somebody
/// is already reading, and a second reader is refused rather than allowed to
/// interleave — which would give each of them half a file and tell neither.
private final class AsyncBytesReader: @unchecked Sendable {
    private var iterator: URLSession.AsyncBytes.AsyncIterator
    private let pieceBytes: Int
    private let lock = NSLock()
    private var busy = false
    private var finished = false

    init(_ bytes: URLSession.AsyncBytes, pieceBytes: Int) {
        self.iterator = bytes.makeAsyncIterator()
        self.pieceBytes = pieceBytes
    }

    func nextPiece() async throws -> Data? {
        guard try claim() else { return nil }
        defer { release() }

        var piece = Data()
        piece.reserveCapacity(pieceBytes)
        while piece.count < pieceBytes {
            // Checked every byte-gathering round, so cancelling a download stops
            // reading promptly rather than at the end of the file — which is
            // what makes §68's "a download can be cancelled" true rather than a
            // claim.
            try Task.checkCancellation()
            guard let byte = try await iterator.next() else {
                markFinished()
                break
            }
            piece.append(byte)
        }
        return piece.isEmpty ? nil : piece
    }

    // The three little steps below are deliberately NOT async. A lock must not
    // be taken across waiting — the thread that took it may not be the thread
    // that comes back — and Swift now refuses to compile that mistake.

    /// Takes the reader, or says there is nothing left. Throws if somebody else
    /// already has it.
    private func claim() throws -> Bool {
        try lock.withLock {
            if busy {
                throw ProviderError.integrityFailure(
                    detail: "two readers tried to take from one download at the same time; "
                        + "each would have received part of the file and neither would know")
            }
            if finished { return false }
            busy = true
            return true
        }
    }

    private func release() { lock.withLock { busy = false } }
    private func markFinished() { lock.withLock { finished = true } }
}