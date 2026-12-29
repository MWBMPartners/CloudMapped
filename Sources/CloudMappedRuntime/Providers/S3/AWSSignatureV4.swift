// =============================================================================
// CloudMapped — AWSSignatureV4.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Proves to S3 that a request came from us and was not altered on the way,
//   by hashing the request together with a key derived from the secret.
//
// DETAILED:
//   AWS Signature Version 4. Written rather than taken from an SDK because §99's
//   order is OS-native first, then a mature dependency, then custom — and the
//   AWS SDK for Swift pulls a very large dependency graph for one signing
//   algorithm, with §219 supply-chain surface and a licence review to match.
//   MeedyaConverter reached the same conclusion independently and hand-wrote
//   its own (AWSV4Signer.swift, 548 lines), so this is also the shape §28's
//   parity tests will compare against.
//
//   The algorithm is unforgiving in a specific way: every canonicalisation rule
//   exists because a mismatch produces an opaque 403 with no indication of
//   WHICH rule was broken. That is why this file is tested against AWS's own
//   published vectors rather than against itself — a signer that agrees with
//   its own tests and not with S3 is worthless.
// =============================================================================

import Foundation
import CryptoKit

/// Signs requests with AWS Signature Version 4.
public struct AWSSignatureV4: Sendable {

    public struct Credentials: Sendable {
        public let accessKeyID: String
        /// Held as a reference in production (§24); the value is only ever
        /// materialised inside the signing call.
        public let secretAccessKey: String
        public let sessionToken: String?

        public init(accessKeyID: String, secretAccessKey: String, sessionToken: String? = nil) {
            self.accessKeyID = accessKeyID
            self.secretAccessKey = secretAccessKey
            self.sessionToken = sessionToken
        }
    }

    public let region: String
    public let service: String

    public init(region: String, service: String = "s3") {
        self.region = region
        self.service = service
    }

    // MARK: - Canonicalisation

    /// Percent-encodes per AWS's rules, which are NOT `URLComponents`' rules.
    ///
    /// Unreserved characters are `A-Za-z0-9-_.~` and everything else is encoded,
    /// including `/` unless this is a path segment. `URLComponents` leaves
    /// several of these alone, which produces a signature mismatch that presents
    /// as a 403 with no clue attached.
    public static func encode(_ string: String, encodeSlash: Bool = true) -> String {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        var out = ""
        for byte in Array(string.utf8) {
            let scalar = Character(UnicodeScalar(byte))
            if unreserved.contains(scalar) {
                out.append(scalar)
            } else if byte == UInt8(ascii: "/") && !encodeSlash {
                out.append("/")
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// The canonical URI: each path segment encoded, empty path becoming "/".
    public static func canonicalURI(path: String) -> String {
        guard !path.isEmpty, path != "/" else { return "/" }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        return segments.map { encode(String($0)) }.joined(separator: "/")
    }

    /// The canonical query string: sorted by encoded name, then encoded value.
    public static func canonicalQuery(_ items: [(name: String, value: String)]) -> String {
        var encoded: [(String, String)] = []
        encoded.reserveCapacity(items.count)
        for item in items {
            encoded.append((encode(item.name), encode(item.value)))
        }
        encoded.sort { lhs, rhs in
            lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
        }
        var parts: [String] = []
        parts.reserveCapacity(encoded.count)
        for pair in encoded {
            parts.append(pair.0 + "=" + pair.1)
        }
        return parts.joined(separator: "&")
    }

    /// Canonical headers and the signed-header list.
    ///
    /// Names lowercased, values trimmed and internal runs of whitespace
    /// collapsed, sorted by name, one per line with a trailing newline.
    public static func canonicalHeaders(
        _ headers: [String: String]
    ) -> (canonical: String, signed: String) {
        // Names that differ ONLY in case are the same header. `["X-Test": "a",
        // "x-test": "b"]` are two distinct dictionary keys but one HTTP header,
        // and an earlier version emitted two `x-test:` lines and
        // `SignedHeaders=x-test;x-test` — a signature S3 rejects, with a 403
        // that says nothing about why. AWS requires one canonical name with its
        // values comma-joined. Found by cross-review R-005.
        var combined: [String: [String]] = [:]
        for (name, value) in headers {
            let key = name.lowercased()
            let collapsed = value
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .joined(separator: " ")
            combined[key, default: []].append(collapsed)
        }

        // Values are sorted so the result cannot depend on dictionary iteration
        // order — a signature that varies run to run is unusable.
        let normalised = combined
            .map { ($0.key, $0.value.sorted().joined(separator: ",")) }
            .sorted { $0.0 < $1.0 }

        let canonical = normalised.map { "\($0.0):\($0.1)\n" }.joined()
        let signed = normalised.map(\.0).joined(separator: ";")
        return (canonical, signed)
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The hash of an empty body, which S3 requires for unsigned-payload
    /// requests and which appears constantly in tests.
    public static let emptyPayloadHash =
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    // MARK: - Signing

    private static func hmac(_ key: SymmetricKey, _ message: String) -> SymmetricKey {
        SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)))
    }

    private static func hmacHex(_ key: SymmetricKey, _ message: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Derives the date-, region- and service-scoped signing key.
    ///
    /// The chain is why a leaked signature is not a leaked secret: it is only
    /// valid for one day, one region and one service.
    public func signingKey(secret: String, dateStamp: String) -> SymmetricKey {
        var key = SymmetricKey(data: Data("AWS4\(secret)".utf8))
        key = Self.hmac(key, dateStamp)
        key = Self.hmac(key, region)
        key = Self.hmac(key, service)
        key = Self.hmac(key, "aws4_request")
        return key
    }

    /// The canonical request, as AWS defines it.
    public func canonicalRequest(
        method: String,
        path: String,
        query: [(name: String, value: String)],
        headers: [String: String],
        payloadHash: String
    ) -> (request: String, signedHeaders: String) {
        let (canonicalHeaders, signedHeaders) = Self.canonicalHeaders(headers)
        let request = [
            method.uppercased(),
            Self.canonicalURI(path: path),
            Self.canonicalQuery(query),
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")
        return (request, signedHeaders)
    }

    public func stringToSign(
        timestamp: String,
        dateStamp: String,
        canonicalRequest: String
    ) -> String {
        [
            "AWS4-HMAC-SHA256",
            timestamp,
            "\(dateStamp)/\(region)/\(service)/aws4_request",
            Self.sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")
    }

    /// Produces the `Authorization` header value for a request.
    public func authorizationHeader(
        credentials: Credentials,
        method: String,
        path: String,
        query: [(name: String, value: String)] = [],
        headers: [String: String],
        payloadHash: String,
        timestamp: String,
        dateStamp: String
    ) -> String {
        let (canonical, signedHeaders) = canonicalRequest(
            method: method, path: path, query: query,
            headers: headers, payloadHash: payloadHash)
        let toSign = stringToSign(
            timestamp: timestamp, dateStamp: dateStamp, canonicalRequest: canonical)
        let key = signingKey(secret: credentials.secretAccessKey, dateStamp: dateStamp)
        let signature = Self.hmacHex(key, toSign)

        return "AWS4-HMAC-SHA256 "
            + "Credential=\(credentials.accessKeyID)/\(dateStamp)/\(region)/\(service)/aws4_request, "
            + "SignedHeaders=\(signedHeaders), "
            + "Signature=\(signature)"
    }

    /// Just the signature, for tests and for comparison against published vectors.
    public func signature(
        secret: String,
        timestamp: String,
        dateStamp: String,
        canonicalRequest: String
    ) -> String {
        Self.hmacHex(
            signingKey(secret: secret, dateStamp: dateStamp),
            stringToSign(timestamp: timestamp, dateStamp: dateStamp, canonicalRequest: canonicalRequest))
    }
}
