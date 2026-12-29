// =============================================================================
// CloudMapped — S3RequestBuilderTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// Requests are built and inspected without a network. The credentials are AWS's
// documented example values; they are not secrets.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime

final class S3RequestBuilderTests: XCTestCase {

    private let credentials = AWSSignatureV4.Credentials(
        accessKeyID: "AKIAIOSFODNN7EXAMPLE",
        secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")

    /// 2013-05-24T00:00:00Z — the date AWS's published vectors use.
    private let vectorDate = Date(timeIntervalSince1970: 1_369_353_600)

    // MARK: - Timestamps

    /// SigV4 needs BASIC ISO 8601 with no separators. `ISO8601DateFormatter`
    /// emits separators by default and the mismatch presents as a 403, so the
    /// format is written out explicitly and pinned here.
    func testTimestampsUseBasicISO8601InUTC() {
        let (timestamp, dateStamp) = S3RequestBuilder.timestamps(for: vectorDate)
        XCTAssertEqual(timestamp, "20130524T000000Z")
        XCTAssertEqual(dateStamp, "20130524")
        XCTAssertFalse(timestamp.contains("-"))
        XCTAssertFalse(timestamp.contains(":"))
    }

    /// The formatter must be UTC regardless of the machine's timezone, or CI in
    /// one region signs differently from a laptop in another.
    func testTimestampsIgnoreTheLocalTimezone() {
        let (a, _) = S3RequestBuilder.timestamps(for: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(a, "19700101T000000Z")
    }

    // MARK: - Addressing (ADR-0014: S3-compatible is not S3)

    func testVirtualHostedAddressingPutsTheBucketInTheHost() {
        let e = S3Endpoint.aws(region: "us-east-1", bucket: "examplebucket")
        XCTAssertEqual(e.hostHeader, "examplebucket.s3.us-east-1.amazonaws.com")
        XCTAssertEqual(e.path(forKey: "test.txt"), "/test.txt")
    }

    /// Required by MinIO and by any bucket whose name is not DNS-safe.
    func testPathAddressingPutsTheBucketInThePath() {
        let e = S3Endpoint(host: "minio.internal", port: 9000, region: "us-east-1",
                           bucket: "my_bucket", addressing: .path, usesTLS: false)
        XCTAssertEqual(e.hostHeader, "minio.internal:9000")
        XCTAssertEqual(e.path(forKey: "a/b.txt"), "/my_bucket/a/b.txt")
    }

    /// R-005 finding 3. S3 keys are LITERAL: a key named "/a" is a different
    /// object from one named "a". An earlier version stripped the leading
    /// slash so both addressed `/a`, meaning a PUT could silently overwrite the
    /// wrong object — and the test here enforced that defect.
    func testKeysAreLiteralSoALeadingSlashIsPreserved() {
        let e = S3Endpoint.aws(region: "eu-west-2", bucket: "b")
        XCTAssertEqual(e.path(forKey: "a.txt"), "/a.txt")
        XCTAssertEqual(e.path(forKey: "/a.txt"), "//a.txt")
        XCTAssertNotEqual(e.path(forKey: "a.txt"), e.path(forKey: "/a.txt"),
                          "two distinct S3 keys must not address the same object")
    }

    /// R-005 finding 2. A caller-supplied header must never collide with one
    /// the builder owns. Supplying "Authorization" was worst: the caller's
    /// value was SIGNED and then replaced, so the returned request differed
    /// from what was signed.
    func testCallerSuppliedReservedHeadersCannotCorruptTheRequest() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        let request = builder.build(
            method: "GET", key: "k",
            extraHeaders: ["host": "evil.example.com",
                           "Authorization": "AWS4-HMAC-SHA256 forged",
                           "X-Amz-Date": "19990101T000000Z"],
            credentials: credentials, at: vectorDate)

        XCTAssertEqual(request.headers["Host"], "b.s3.us-east-1.amazonaws.com")
        XCTAssertNil(request.headers["host"], "a duplicate case variant survived")
        XCTAssertNil(request.headers["X-Amz-Date"], "a duplicate case variant survived")
        XCTAssertEqual(request.headers["x-amz-date"], "20130524T000000Z")
        XCTAssertFalse(request.headers["Authorization"]!.contains("forged"))
        XCTAssertTrue(request.signedHeadersArePresent)
    }

    /// R-005 finding 4. A port belongs in `URLComponents.port`, not glued to
    /// the hostname — and it is part of the Host header the signature covers.
    func testAPortIsModelledSeparatelyAndAppearsInTheSignedHost() {
        let e = S3Endpoint(host: "minio.internal", port: 9000, region: "us-east-1",
                           bucket: "my_bucket", addressing: .path, usesTLS: false)
        XCTAssertEqual(e.hostHeader, "minio.internal:9000")

        let request = S3RequestBuilder(endpoint: e).build(
            method: "GET", key: "k", credentials: credentials, at: vectorDate)
        XCTAssertEqual(request.url.absoluteString, "http://minio.internal:9000/my_bucket/k")
        XCTAssertEqual(request.headers["Host"], "minio.internal:9000")
        XCTAssertTrue(request.signedHeadersArePresent)
    }

    /// A default port is omitted, because the server does not see it in Host.
    func testADefaultPortIsNotAddedToTheHostHeader() {
        let https = S3Endpoint(host: "s3.example.com", port: 443, region: "r", bucket: "b")
        XCTAssertEqual(https.hostHeader, "b.s3.example.com")
    }

    // MARK: - Built requests

    func testAGetRequestIsFullyFormedAndSigned() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "examplebucket"))
        let request = builder.build(method: "GET", key: "test.txt",
                                    credentials: credentials, at: vectorDate)

        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.url.absoluteString,
                       "https://examplebucket.s3.us-east-1.amazonaws.com/test.txt")
        XCTAssertEqual(request.headers["x-amz-date"], "20130524T000000Z")
        XCTAssertEqual(request.headers["x-amz-content-sha256"], AWSSignatureV4.emptyPayloadHash)
        XCTAssertTrue(request.headers["Authorization"]!.hasPrefix("AWS4-HMAC-SHA256 Credential="))
    }

    /// Every header the signature claims to cover must actually be present.
    /// A mismatch is the commonest cause of an unexplained 403, so it is
    /// checkable rather than discovered against a live bucket.
    func testEverySignedHeaderIsActuallyPresent() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        for method in ["GET", "PUT", "DELETE", "HEAD"] {
            let request = builder.build(
                method: method, key: "k", payload: method == "PUT" ? Data("body".utf8) : Data(),
                extraHeaders: method == "PUT" ? ["Content-Type": "text/plain"] : [:],
                credentials: credentials, at: vectorDate)
            XCTAssertTrue(request.signedHeadersArePresent,
                          "\(method) signs a header it does not send: \(request.headers)")
        }
    }

    /// S3 requires the payload hash header on every signed request, and a PUT
    /// must hash its actual body — signing an empty-payload hash over a real
    /// body is a 403.
    func testAPayloadIsHashedRatherThanTreatedAsEmpty() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        let body = Data("hello world".utf8)
        let request = builder.build(method: "PUT", key: "k", payload: body,
                                    credentials: credentials, at: vectorDate)
        XCTAssertEqual(request.headers["x-amz-content-sha256"], AWSSignatureV4.sha256Hex(body))
        XCTAssertNotEqual(request.headers["x-amz-content-sha256"], AWSSignatureV4.emptyPayloadHash)
    }

    func testASessionTokenIsSentAndSignedWhenPresent() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        let temporary = AWSSignatureV4.Credentials(
            accessKeyID: "ASIAEXAMPLE", secretAccessKey: "secret", sessionToken: "token-value")
        let request = builder.build(method: "GET", key: "k", credentials: temporary, at: vectorDate)

        XCTAssertEqual(request.headers["x-amz-security-token"], "token-value")
        XCTAssertTrue(request.headers["Authorization"]!.contains("x-amz-security-token"),
                      "a session token must be SIGNED, not merely sent")
        XCTAssertTrue(request.signedHeadersArePresent)
    }

    func testQueryParametersAppearCanonicallyInTheURL() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        let request = builder.build(
            method: "GET", key: "",
            query: [("prefix", "photos/"), ("max-keys", "100")],
            credentials: credentials, at: vectorDate)
        XCTAssertEqual(request.url.query, "max-keys=100&prefix=photos%2F")
    }

    /// A key with characters that need encoding must survive into the URL the
    /// same way it was signed, or the two disagree.
    func testAwkwardKeysAreEncodedConsistentlyInPathAndSignature() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        let request = builder.build(method: "GET", key: "holiday photos/rome é.jpg",
                                    credentials: credentials, at: vectorDate)
        XCTAssertEqual(request.url.path, "/holiday photos/rome é.jpg",
                       "URL.path decodes, which is expected")
        XCTAssertTrue(request.url.absoluteString.contains("holiday%20photos"), request.url.absoluteString)
        XCTAssertTrue(request.url.absoluteString.contains("%C3%A9"), request.url.absoluteString)
        XCTAssertTrue(request.signedHeadersArePresent)
    }

    /// Changing anything the signature covers must change the signature. If it
    /// did not, the signature would not be protecting the request.
    func testTheSignatureCoversTheRequest() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        func signature(method: String = "GET", key: String = "k", payload: Data = Data()) -> String {
            builder.build(method: method, key: key, payload: payload,
                          credentials: credentials, at: vectorDate).headers["Authorization"]!
        }
        let base = signature()
        XCTAssertNotEqual(base, signature(method: "PUT"), "the method is not covered")
        XCTAssertNotEqual(base, signature(key: "other"), "the key is not covered")
        XCTAssertNotEqual(base, signature(payload: Data("x".utf8)), "the payload is not covered")
    }

    func testTheSecretNeverAppearsInTheBuiltRequest() {
        let builder = S3RequestBuilder(endpoint: .aws(region: "us-east-1", bucket: "b"))
        let request = builder.build(method: "PUT", key: "k", payload: Data("body".utf8),
                                    credentials: credentials, at: vectorDate)
        let everything = request.url.absoluteString + request.headers.map { "\($0)\($1)" }.joined()
        XCTAssertFalse(everything.contains(credentials.secretAccessKey))
    }
}
