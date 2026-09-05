// =============================================================================
// CloudMapped — S3RequestBuilder.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Turns "put this object in that bucket" into a fully-formed, signed HTTP
//   request — without performing it. Building and sending are separate so the
//   hard part can be tested without a network.
//
// DETAILED:
//   §64's preflight, §67's upload methods and §68's downloads all need requests
//   that can be inspected before they are sent. Keeping construction pure also
//   means the signing rules are tested against AWS's published vectors rather
//   than against a live account, which no CI run should require.
//
//   S3-COMPATIBLE IS NOT S3. ADR-0014 left open which endpoints are in scope,
//   and the differences are not cosmetic: addressing style, region naming and
//   checksum support all vary between AWS, Backblaze B2, MinIO and Cloudflare
//   R2. Those differences are expressed HERE as configuration rather than
//   assumed away, so adding a compatible service is a data change.
// =============================================================================

import Foundation
import CloudMappedCore

/// How a bucket is addressed in the URL.
public enum S3AddressingStyle: String, Sendable, Hashable, CaseIterable {
    /// `https://bucket.host/key` — AWS's default.
    case virtualHosted
    /// `https://host/bucket/key` — required by MinIO and many compatible
    /// services, and by any deployment whose bucket name is not DNS-safe.
    case path
}

/// Where an S3-compatible service lives and how it behaves.
public struct S3Endpoint: Sendable, Hashable {
    public let host: String
    /// Modelled separately from the host. An earlier version accepted
    /// "minio.internal:9000" as a hostname and assigned it whole to
    /// `URLComponents.host`, which does not populate `port` and produces an
    /// authority that cannot be built reliably — found by cross-review R-005.
    public let port: Int?
    public let region: String
    public let bucket: String
    public let addressing: S3AddressingStyle
    public let usesTLS: Bool
    /// Whether this service honours "only write this if nothing is there".
    ///
    /// AWS does. Some S3-compatible services quietly ignore the header, and a
    /// service that ignores it will overwrite. There is no way to detect that
    /// from the outside, so it is stated per endpoint rather than assumed — and
    /// setting it to `false` is a decision to accept that an upload can replace
    /// an existing file.
    public let honoursConditionalWrites: Bool

    public init(
        host: String, port: Int? = nil, region: String, bucket: String,
        addressing: S3AddressingStyle = .virtualHosted, usesTLS: Bool = true,
        honoursConditionalWrites: Bool = true
    ) {
        precondition(!host.contains(":"),
                     "pass a port through the `port` parameter, not inside `host`")
        self.host = host
        self.port = port
        self.region = region
        self.bucket = bucket
        self.addressing = addressing
        self.usesTLS = usesTLS
        self.honoursConditionalWrites = honoursConditionalWrites
    }

    /// AWS's own endpoint for a region.
    public static func aws(region: String, bucket: String) -> S3Endpoint {
        S3Endpoint(host: "s3.\(region).amazonaws.com", region: region, bucket: bucket)
    }

    /// The `Host` header value, which the signature covers — so getting it
    /// wrong produces a 403 rather than a redirect.
    public var hostHeader: String {
        let name = addressing == .virtualHosted ? "\(bucket).\(host)" : host
        // A non-default port is part of the Host header, and the signature
        // covers Host — so omitting it here signs something the server does not
        // see.
        guard let port, !(usesTLS && port == 443), !(!usesTLS && port == 80) else { return name }
        return "\(name):\(port)"
    }

    /// The request path for a key.
    ///
    /// **S3 keys are literal.** A key named `"/a"` is a DIFFERENT object from
    /// one named `"a"`, and its path is `//a`. An earlier version stripped a
    /// leading slash, so both addressed `/a` — meaning a PUT could silently
    /// overwrite the wrong object. Cross-review R-005 caught it, and the test
    /// that had enforced the defect was replaced.
    public func path(forKey key: String) -> String {
        addressing == .virtualHosted ? "/\(key)" : "/\(bucket)/\(key)"
    }
}

/// A request, built but not sent.
public struct S3Request: Sendable, Hashable {
    public let method: String
    public let url: URL
    public let headers: [String: String]

    /// Whether every header the signature claims to cover is actually present.
    ///
    /// A mismatch here is the single most common cause of an unexplained 403,
    /// so it is checkable rather than discovered at runtime.
    public var signedHeadersArePresent: Bool {
        guard let authorization = headers["Authorization"],
              let range = authorization.range(of: "SignedHeaders=") else { return false }
        let listed = authorization[range.upperBound...]
            .prefix { $0 != "," }
            .split(separator: ";")
            .map(String.init)
        let present = Set(headers.keys.map { $0.lowercased() })
        return listed.allSatisfy(present.contains)
    }
}

/// Builds signed S3 requests.
public struct S3RequestBuilder: Sendable {
    public let endpoint: S3Endpoint
    private let signer: AWSSignatureV4

    public init(endpoint: S3Endpoint) {
        self.endpoint = endpoint
        self.signer = AWSSignatureV4(region: endpoint.region, service: "s3")
    }

    /// Formats a timestamp the way SigV4 requires: basic ISO 8601, UTC, no
    /// separators. `ISO8601DateFormatter` produces separators by default and a
    /// mismatch presents as a 403, so the format is written out explicitly.
    public static func timestamps(for date: Date) -> (timestamp: String, dateStamp: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let dateStamp = String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
        let timestamp = dateStamp + String(format: "T%02d%02d%02dZ", c.hour!, c.minute!, c.second!)
        return (timestamp, dateStamp)
    }

    public func build(
        method: String,
        key: String,
        query: [(name: String, value: String)] = [],
        payload: Data = Data(),
        extraHeaders: [String: String] = [:],
        credentials: AWSSignatureV4.Credentials,
        at date: Date
    ) -> S3Request {
        let (timestamp, dateStamp) = Self.timestamps(for: date)
        let payloadHash = payload.isEmpty
            ? AWSSignatureV4.emptyPayloadHash
            : AWSSignatureV4.sha256Hex(payload)

        // Strip every case variant of a header this builder owns. An earlier
        // version let `extraHeaders["host"]` survive alongside the generated
        // "Host", producing two headers for one name; supplying "Authorization"
        // was worse, because the caller's value was SIGNED and then replaced,
        // so the returned request differed from what was signed. R-005.
        let reserved: Set<String> = [
            "host", "authorization", "x-amz-date", "x-amz-content-sha256", "x-amz-security-token",
        ]
        var headers = extraHeaders.filter { !reserved.contains($0.key.lowercased()) }
        headers["Host"] = endpoint.hostHeader
        headers["x-amz-date"] = timestamp
        // S3 requires the payload hash header on every signed request; omitting
        // it is a 403, not a warning.
        headers["x-amz-content-sha256"] = payloadHash
        if let token = credentials.sessionToken {
            headers["x-amz-security-token"] = token
        }

        let path = endpoint.path(forKey: key)
        let authorization = signer.authorizationHeader(
            credentials: credentials, method: method, path: path, query: query,
            headers: headers, payloadHash: payloadHash,
            timestamp: timestamp, dateStamp: dateStamp)
        headers["Authorization"] = authorization

        var components = URLComponents()
        components.scheme = endpoint.usesTLS ? "https" : "http"
        components.host = endpoint.addressing == .virtualHosted
            ? "\(endpoint.bucket).\(endpoint.host)" : endpoint.host
        components.port = endpoint.port
        components.percentEncodedPath = AWSSignatureV4.canonicalURI(path: path)
        if !query.isEmpty {
            components.percentEncodedQuery = AWSSignatureV4.canonicalQuery(query)
        }

        return S3Request(method: method.uppercased(), url: components.url!, headers: headers)
    }
}
