// =============================================================================
// CloudMapped — AWSSignatureV4Tests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// Tested against AWS's OWN PUBLISHED VECTORS, not against itself. A signer that
// agrees with its own tests and disagrees with S3 is worthless — and the way it
// disagrees is a 403 with no indication of which canonicalisation rule was
// broken, which is close to undebuggable in production.
//
// The credentials below are AWS's documented example values, published in their
// signing documentation. They are not secrets and authenticate nothing.
// =============================================================================

import XCTest
@testable import CloudMappedRuntime

final class AWSSignatureV4Tests: XCTestCase {

    // AWS's documented example identity.
    private let accessKey = "AKIAIOSFODNN7EXAMPLE"
    private let secret = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
    private let signer = AWSSignatureV4(region: "us-east-1", service: "s3")

    // MARK: - AWS's published GET Object vector

    /// From AWS's "Examples of the complete Signature Version 4 signing
    /// process": GET a range of an object from `examplebucket`.
    func testMatchesTheAWSPublishedGetObjectVector() {
        let headers = [
            "Host": "examplebucket.s3.amazonaws.com",
            "Range": "bytes=0-9",
            "x-amz-content-sha256": AWSSignatureV4.emptyPayloadHash,
            "x-amz-date": "20130524T000000Z",
        ]
        let (canonical, signedHeaders) = signer.canonicalRequest(
            method: "GET", path: "/test.txt", query: [],
            headers: headers, payloadHash: AWSSignatureV4.emptyPayloadHash)

        XCTAssertEqual(signedHeaders, "host;range;x-amz-content-sha256;x-amz-date")

        // The canonical request AWS documents, verbatim.
        let expectedCanonical = """
        GET
        /test.txt

        host:examplebucket.s3.amazonaws.com
        range:bytes=0-9
        x-amz-content-sha256:\(AWSSignatureV4.emptyPayloadHash)
        x-amz-date:20130524T000000Z

        host;range;x-amz-content-sha256;x-amz-date
        \(AWSSignatureV4.emptyPayloadHash)
        """
        XCTAssertEqual(canonical, expectedCanonical)

        let signature = signer.signature(
            secret: secret, timestamp: "20130524T000000Z",
            dateStamp: "20130524", canonicalRequest: canonical)
        XCTAssertEqual(signature, "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    /// AWS's published PUT Object vector, which exercises a signed payload and
    /// additional headers.
    func testMatchesTheAWSPublishedPutObjectVector() {
        let payloadHash = "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072"
        let headers = [
            "Date": "Fri, 24 May 2013 00:00:00 GMT",
            "Host": "examplebucket.s3.amazonaws.com",
            "x-amz-content-sha256": payloadHash,
            "x-amz-date": "20130524T000000Z",
            "x-amz-storage-class": "REDUCED_REDUNDANCY",
        ]
        let (canonical, signedHeaders) = signer.canonicalRequest(
            method: "PUT", path: "/test$file.text", query: [],
            headers: headers, payloadHash: payloadHash)

        XCTAssertEqual(signedHeaders, "date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class")
        let signature = signer.signature(
            secret: secret, timestamp: "20130524T000000Z",
            dateStamp: "20130524", canonicalRequest: canonical)
        XCTAssertEqual(signature, "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd")
    }

    /// AWS's published "list objects with a prefix" vector, which exercises the
    /// query-string canonicalisation.
    func testMatchesTheAWSPublishedListObjectsVector() {
        let headers = [
            "Host": "examplebucket.s3.amazonaws.com",
            "x-amz-content-sha256": AWSSignatureV4.emptyPayloadHash,
            "x-amz-date": "20130524T000000Z",
        ]
        let (canonical, _) = signer.canonicalRequest(
            method: "GET", path: "/",
            query: [("max-keys", "2"), ("prefix", "J")],
            headers: headers, payloadHash: AWSSignatureV4.emptyPayloadHash)

        XCTAssertTrue(canonical.contains("max-keys=2&prefix=J"), canonical)
        let signature = signer.signature(
            secret: secret, timestamp: "20130524T000000Z",
            dateStamp: "20130524", canonicalRequest: canonical)
        XCTAssertEqual(signature, "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")
    }

    // MARK: - Canonicalisation rules

    /// AWS's unreserved set is `A-Za-z0-9-_.~`. `URLComponents` leaves several
    /// other characters alone, which produces a signature mismatch presenting
    /// as an unexplained 403.
    func testPercentEncodingFollowsAWSRulesNotURLComponents() {
        XCTAssertEqual(AWSSignatureV4.encode("a b"), "a%20b")
        XCTAssertEqual(AWSSignatureV4.encode("a+b"), "a%2Bb")
        XCTAssertEqual(AWSSignatureV4.encode("a/b"), "a%2Fb")
        XCTAssertEqual(AWSSignatureV4.encode("a/b", encodeSlash: false), "a/b")
        XCTAssertEqual(AWSSignatureV4.encode("~-._"), "~-._", "these are unreserved and must not be encoded")
        XCTAssertEqual(AWSSignatureV4.encode("*"), "%2A", "asterisk IS encoded, unlike in many URL encoders")
        XCTAssertEqual(AWSSignatureV4.encode("é"), "%C3%A9", "non-ASCII is encoded as UTF-8 bytes")
    }

    func testPathSegmentsAreEncodedButSeparatorsAreNot() {
        XCTAssertEqual(AWSSignatureV4.canonicalURI(path: "/a b/c+d"), "/a%20b/c%2Bd")
        XCTAssertEqual(AWSSignatureV4.canonicalURI(path: "/"), "/")
        XCTAssertEqual(AWSSignatureV4.canonicalURI(path: ""), "/")
    }

    /// Header values are trimmed and internal whitespace runs collapsed. A
    /// signer that skips this signs something the server does not.
    func testHeaderValuesAreTrimmedAndCollapsed() {
        let (canonical, signed) = AWSSignatureV4.canonicalHeaders([
            "X-Amz-Meta-Note": "  several   spaces  here  ",
            "Host": "example.com",
        ])
        XCTAssertEqual(signed, "host;x-amz-meta-note")
        XCTAssertTrue(canonical.contains("x-amz-meta-note:several spaces here\n"), canonical)
    }

    func testQueryParametersAreSortedByEncodedName() {
        let query = AWSSignatureV4.canonicalQuery([
            ("prefix", "J"), ("max-keys", "2"), ("delimiter", "/"),
        ])
        XCTAssertEqual(query, "delimiter=%2F&max-keys=2&prefix=J")
    }

    /// Two parameters sharing a name sort by value, and both survive.
    func testRepeatedQueryParametersSortByValue() {
        XCTAssertEqual(
            AWSSignatureV4.canonicalQuery([("k", "b"), ("k", "a")]),
            "k=a&k=b")
    }

    // MARK: - Signing key derivation

    /// A leaked signature is not a leaked secret: the key is scoped to one day,
    /// one region and one service, so changing any of them must change it.
    func testTheSigningKeyIsScopedToDateRegionAndService() {
        let canonical = "GET\n/\n\nhost:example.com\n\nhost\n\(AWSSignatureV4.emptyPayloadHash)"
        let base = signer.signature(secret: secret, timestamp: "20130524T000000Z",
                                    dateStamp: "20130524", canonicalRequest: canonical)

        let otherDay = signer.signature(secret: secret, timestamp: "20130525T000000Z",
                                        dateStamp: "20130525", canonicalRequest: canonical)
        let otherRegion = AWSSignatureV4(region: "eu-west-2", service: "s3")
            .signature(secret: secret, timestamp: "20130524T000000Z",
                       dateStamp: "20130524", canonicalRequest: canonical)
        let otherService = AWSSignatureV4(region: "us-east-1", service: "sqs")
            .signature(secret: secret, timestamp: "20130524T000000Z",
                       dateStamp: "20130524", canonicalRequest: canonical)

        XCTAssertNotEqual(base, otherDay)
        XCTAssertNotEqual(base, otherRegion)
        XCTAssertNotEqual(base, otherService)
    }

    func testTheAuthorizationHeaderHasTheExpectedShape() {
        let header = signer.authorizationHeader(
            credentials: .init(accessKeyID: accessKey, secretAccessKey: secret),
            method: "GET", path: "/test.txt",
            headers: ["Host": "examplebucket.s3.amazonaws.com",
                      "x-amz-content-sha256": AWSSignatureV4.emptyPayloadHash,
                      "x-amz-date": "20130524T000000Z"],
            payloadHash: AWSSignatureV4.emptyPayloadHash,
            timestamp: "20130524T000000Z", dateStamp: "20130524")

        XCTAssertTrue(header.hasPrefix("AWS4-HMAC-SHA256 Credential=\(accessKey)/20130524/us-east-1/s3/aws4_request"))
        XCTAssertTrue(header.contains("SignedHeaders=host;x-amz-content-sha256;x-amz-date"))
        XCTAssertTrue(header.contains("Signature="))
        XCTAssertFalse(header.contains(secret), "the secret must never appear in the header")
    }

    func testTheEmptyPayloadHashIsCorrect() {
        XCTAssertEqual(AWSSignatureV4.sha256Hex(Data()), AWSSignatureV4.emptyPayloadHash)
    }

    /// R-005 finding 1. Names differing only in case are ONE header. An earlier
    /// version emitted two `x-test:` lines and `SignedHeaders=x-test;x-test`,
    /// a signature S3 rejects with a 403 that explains nothing.
    func testHeaderNamesDifferingOnlyInCaseAreCombined() {
        let (canonical, signed) = AWSSignatureV4.canonicalHeaders(["X-Test": "a", "x-test": "b"])
        XCTAssertEqual(signed, "x-test", "the header was listed twice")
        XCTAssertEqual(canonical, "x-test:a,b\n", "values must be comma-joined")
    }

    /// The result must not depend on dictionary iteration order — a signature
    /// that varies run to run is unusable.
    func testCombinedHeaderValuesAreDeterministic() {
        var results = Set<String>()
        for _ in 0..<50 {
            results.insert(AWSSignatureV4.canonicalHeaders(["A-H": "2", "a-h": "1", "Host": "x"]).canonical)
        }
        XCTAssertEqual(results.count, 1, "canonical headers varied between runs: \(results)")
    }

    /// R-005 finding 15: the earlier scoping test changed the string-to-sign as
    /// well as the key, so it could pass even if derivation ignored its inputs.
    /// This compares the DERIVED KEY BYTES directly.
    func testTheDerivedSigningKeyItselfChangesWithDateRegionAndService() {
        func keyBytes(_ s: AWSSignatureV4, _ dateStamp: String) -> Data {
            s.signingKey(secret: secret, dateStamp: dateStamp).withUnsafeBytes { Data($0) }
        }
        let base = keyBytes(AWSSignatureV4(region: "us-east-1", service: "s3"), "20130524")
        XCTAssertNotEqual(base, keyBytes(AWSSignatureV4(region: "us-east-1", service: "s3"), "20130525"))
        XCTAssertNotEqual(base, keyBytes(AWSSignatureV4(region: "eu-west-2", service: "s3"), "20130524"))
        XCTAssertNotEqual(base, keyBytes(AWSSignatureV4(region: "us-east-1", service: "sqs"), "20130524"))
        XCTAssertEqual(base.count, 32, "HMAC-SHA256 produces 32 bytes")
    }
}
