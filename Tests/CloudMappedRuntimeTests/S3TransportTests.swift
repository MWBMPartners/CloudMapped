// =============================================================================
// CloudMapped — S3TransportTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// These tests use a stand-in sender instead of the real network. That lets them
// produce replies which are hard or impossible to arrange against a real S3
// bucket — a timeout, a rate limit with a wait time attached, and the awkward
// one where S3 says "200 OK" but puts an error inside the reply.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore

/// A stand-in for the network. It hands back whatever the test asked for, and
/// remembers what it was given so the test can check the request as well.
private final class FakeSender: HTTPSending, @unchecked Sendable {
    enum Behaviour: Sendable {
        case reply(HTTPReply)
        case failToConnect(Error)
    }
    private let behaviour: Behaviour
    private(set) var sentRequests: [S3Request] = []
    private(set) var sentBodies: [Data] = []

    init(_ behaviour: Behaviour) { self.behaviour = behaviour }

    func send(_ request: S3Request, body: Data) async throws -> HTTPReply {
        sentRequests.append(request)
        sentBodies.append(body)
        switch behaviour {
        case .reply(let reply): return reply
        case .failToConnect(let error): throw error
        }
    }
}

final class S3TransportTests: XCTestCase {

    private let credentials = AWSSignatureV4.Credentials(
        accessKeyID: "AKIAIOSFODNN7EXAMPLE",
        secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
    private let when = Date(timeIntervalSince1970: 1_369_353_600)
    private let endpoint = S3Endpoint.aws(region: "us-east-1", bucket: "examplebucket")

    private func transport(_ behaviour: FakeSender.Behaviour) -> (S3Transport, FakeSender) {
        let sender = FakeSender(behaviour)
        return (S3Transport(sender: sender, endpoint: endpoint), sender)
    }

    // MARK: - The happy path

    func testASuccessfulReplyComesBackUnchanged() async throws {
        let (transport, sender) = self.transport(
            .reply(HTTPReply(status: 200, headers: ["ETag": "\"abc\""], body: Data("hello".utf8))))

        let reply = try await transport.perform(
            method: "GET", key: "test.txt", credentials: credentials,
            operation: .download, at: when)

        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.body, Data("hello".utf8))
        XCTAssertEqual(sender.sentRequests.count, 1)
        XCTAssertEqual(sender.sentRequests[0].method, "GET")
    }

    /// The request that goes out must be properly signed. If it were not, every
    /// real call would come back refused with no explanation.
    func testTheRequestThatGoesOutIsSigned() async throws {
        let (transport, sender) = self.transport(.reply(HTTPReply(status: 200)))
        _ = try await transport.perform(
            method: "GET", key: "k", credentials: credentials, operation: .download, at: when)

        let sent = try XCTUnwrap(sender.sentRequests.first)
        XCTAssertTrue(sent.headers["Authorization"]?.hasPrefix("AWS4-HMAC-SHA256") == true)
        XCTAssertTrue(sent.signedHeadersArePresent)
        XCTAssertFalse(sent.headers.values.contains(credentials.secretAccessKey))
    }

    // MARK: - The dangerous case

    /// S3 can answer "200 OK" and still put an error inside the reply. The call
    /// that finishes a multi-part upload does exactly this.
    ///
    /// If this layer looked only at the number 200, a failed upload would be
    /// recorded as a finished one. The file would appear safe when it is not,
    /// and if the user had asked to delete their local copy afterwards, it would
    /// be gone. This is the single most damaging mistake this code could make.
    func testASuccessNumberWithAnErrorInsideIsNotTreatedAsSuccess() async throws {
        let body = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Error><Code>InternalError</Code><Message>We encountered an internal error.</Message></Error>
        """
        let (transport, _) = self.transport(
            .reply(HTTPReply(status: 200, body: Data(body.utf8))))

        do {
            _ = try await transport.perform(
                method: "POST", key: "big.bin", query: [("uploadId", "abc")],
                credentials: credentials, operation: .upload, at: when)
            XCTFail("a reply carrying an error must not be treated as success")
        } catch let error as ProviderError {
            XCTAssertTrue(error.requiresReconciliation,
                          "we do not know whether the upload finished, so it must be checked, not repeated")
            XCTAssertFalse(error.isRetryable)
        }
    }

    /// If the request went out and no answer came back, we genuinely do not know
    /// whether S3 acted on it. Sending it again could create a second copy of
    /// the file, so it must be checked against the destination first.
    func testNoAnswerMeansUnknownRatherThanFailed() async throws {
        let (transport, _) = self.transport(
            .failToConnect(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))

        do {
            _ = try await transport.perform(
                method: "PUT", key: "k", body: Data("x".utf8),
                credentials: credentials, operation: .upload, at: when)
            XCTFail("should have reported a problem")
        } catch let error as ProviderError {
            XCTAssertTrue(error.requiresReconciliation)
            XCTAssertFalse(error.isRetryable, "repeating an unknown outcome can create a duplicate")
        }
    }

    // MARK: - Reading S3's error replies

    func testTheErrorCodeIsReadOutOfTheReply() {
        let body = Data("""
        <?xml version="1.0"?><Error><Code>NoSuchKey</Code><Message>nope</Message></Error>
        """.utf8)
        XCTAssertEqual(S3Transport.errorCode(in: body), "NoSuchKey")
    }

    func testAReplyWithNoErrorCodeIsHandledCalmly() {
        XCTAssertNil(S3Transport.errorCode(in: Data()))
        XCTAssertNil(S3Transport.errorCode(in: Data("not xml at all".utf8)))
        XCTAssertNil(S3Transport.errorCode(in: Data("<Error><Code></Code></Error>".utf8)))
        // Half a reply, as happens when a connection drops part-way.
        XCTAssertNil(S3Transport.errorCode(in: Data("<Error><Code>Trunca".utf8)))
    }

    /// The wait time S3 sends must be passed on, rather than the app guessing
    /// its own. Guessing too short makes the problem worse for everyone.
    func testAWaitTimeFromS3IsPassedOn() async throws {
        let (transport, _) = self.transport(
            .reply(HTTPReply(status: 503, headers: ["Retry-After": "12"],
                             body: Data("<Error><Code>SlowDown</Code></Error>".utf8))))
        do {
            _ = try await transport.perform(
                method: "PUT", key: "k", credentials: credentials, operation: .upload, at: when)
            XCTFail("should have reported a problem")
        } catch let error as ProviderError {
            XCTAssertEqual(error.retryAfter, .seconds(12))
            XCTAssertTrue(error.isRetryable)
        }
    }

    /// Servers are inconsistent about the capitalisation of header names, so
    /// looking one up must ignore case. A case-sensitive lookup finds nothing
    /// and silently loses the wait time.
    func testHeaderLookupIgnoresCapitalisation() {
        let reply = HTTPReply(status: 200, headers: ["ETag": "\"x\"", "retry-after": "5"])
        XCTAssertEqual(reply.header("etag"), "\"x\"")
        XCTAssertEqual(reply.header("Retry-After"), "5")
        XCTAssertNil(reply.header("missing"))
    }

    func testAnOrdinaryFailureIsReportedWithItsMeaning() async throws {
        let (transport, _) = self.transport(
            .reply(HTTPReply(status: 403,
                             body: Data("<Error><Code>AccessDenied</Code></Error>".utf8))))
        do {
            _ = try await transport.perform(
                method: "GET", key: "k", credentials: credentials, operation: .download, at: when)
            XCTFail("should have reported a problem")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .permissionDenied,
                           "being refused permission is not the same as needing to sign in again")
            XCTAssertTrue(error.requiresUserAction)
        }
    }
}
