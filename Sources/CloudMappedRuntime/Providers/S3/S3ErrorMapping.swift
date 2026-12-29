// =============================================================================
// CloudMapped — S3ErrorMapping.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Turns an S3 HTTP response into a CloudMapped error that says whether
//   retrying could possibly help.
//
// DETAILED:
//   §39's retry policy, §66's reconciliation and §83's explainability all key
//   off WHY something failed. A provider that collapses every failure into one
//   error makes all three impossible: the engine cannot tell a rate limit from
//   a permission problem, so it either retries a wall or gives up on a blip.
//
//   MeedyaConverter's shipping uploader gets this right and is worth copying:
//   it retries 429/500/502/503/504 with bounded backoff and fails FAST on
//   401/403/404/409, because retrying a permission error is only a slower way
//   to fail. §28's parity tests will compare against exactly this behaviour.
//
//   THE HARD CASE IS THE TIMEOUT. A request that never returned has an unknown
//   outcome, and §66 forbids repeating it blindly — the object may exist. That
//   maps to `.indeterminate`, never to `.transient`, and the distinction is the
//   difference between reconciling and creating a duplicate.
// =============================================================================

import Foundation
import CloudMappedCore

/// Maps S3 responses onto `ProviderError`.
public enum S3ErrorMapping {

    /// Maps an HTTP status and optional S3 error code.
    ///
    /// - Parameters:
    ///   - status: the HTTP status code.
    ///   - errorCode: S3's `<Code>` element, when the body carried one. S3
    ///     distinguishes cases the status alone cannot — `NoSuchBucket` and
    ///     `NoSuchKey` are both 404 but mean very different things to a user.
    ///   - retryAfter: the `Retry-After` header, in seconds, when present.
    ///     §39 requires honouring the provider's guidance rather than guessing.
    ///   - operation: the operation attempted, for `unsupportedOperation`.
    public static func error(
        status: Int,
        errorCode: String? = nil,
        retryAfter: TimeInterval? = nil,
        operation: ProviderOperation? = nil,
        item: RemoteItemID? = nil
    ) -> ProviderError? {
        // An embedded error code is checked BEFORE the success shortcut.
        // CompleteMultipartUpload explicitly may return HTTP 200 with an error
        // body, and treating that as success reports an upload as finished when
        // it failed — the worst possible lie for a transfer engine to tell.
        // Cross-review R-005.
        if (200..<300).contains(status) {
            guard let errorCode, !errorCode.isEmpty else { return nil }
            // The status says nothing useful here, so classify from the code and
            // treat anything unrecognised as ambiguous rather than transient:
            // the operation may well have taken effect.
            switch errorCode {
            case "SlowDown":
                return .rateLimited(retryAfter: retryAfter.map { .seconds($0) })
            case "InternalError", "ServiceUnavailable":
                return .indeterminate(
                    detail: "HTTP 200 carried \(errorCode); the operation may have taken effect")
            default:
                return .indeterminate(
                    detail: "HTTP 200 carried error code \(errorCode)")
            }
        }

        // S3's own code is more specific than the status, so it wins where it
        // says something the status cannot.
        switch errorCode {
        case "EntityTooLarge":
            return .itemTooLarge(limitInBytes: nil)
        case "QuotaExceeded", "AccountProblem":
            return .quotaExceeded
        case "InvalidObjectName", "KeyTooLongError":
            return .invalidName(errorCode ?? "")
        case "BucketAlreadyExists", "BucketAlreadyOwnedByYou":
            return .conflict(nil)
        case "SlowDown":
            // S3's own throttling signal. It arrives as 503, which would
            // otherwise be classified as a generic transient fault and retried
            // without honouring any backoff guidance.
            return .rateLimited(retryAfter: retryAfter.map { .seconds($0) })
        case "RequestTimeout":
            // S3 gave up waiting for the body. Nothing was stored, so unlike a
            // CLIENT-side timeout this is safely retryable.
            return .transient(underlying: "RequestTimeout")
        default:
            break
        }

        switch status {
        case 400:
            return .transient(underlying: errorCode ?? "BadRequest")
        case 401:
            return .authenticationRequired
        case 403:
            // Deliberately NOT authenticationRequired. S3 returns 403 both for
            // bad credentials and for valid credentials lacking permission, and
            // §83 must not tell a user to sign in again when the real problem is
            // a bucket policy. `AccessDenied` with valid credentials is a
            // permission problem.
            return errorCode == "InvalidAccessKeyId" || errorCode == "SignatureDoesNotMatch"
                ? .authenticationRequired
                : .permissionDenied
        case 404:
            return .notFound(item ?? RemoteItemID(errorCode ?? "NotFound"))
        case 405:
            return operation.map { ProviderError.unsupportedOperation($0) }
                ?? .permissionDenied
        case 409:
            return .conflict(item)
        case 412:
            // A precondition failed — the object changed under us. Retrying
            // without re-reading would overwrite someone else's write.
            return .conflict(item)
        case 413:
            return .itemTooLarge(limitInBytes: nil)
        case 416:
            return .invalidPageToken("requested range not satisfiable")
        case 429:
            return .rateLimited(retryAfter: retryAfter.map { .seconds($0) })
        case 500, 502, 503, 504:
            return .transient(underlying: "HTTP \(status)\(errorCode.map { " \($0)" } ?? "")")
        default:
            return .transient(underlying: "HTTP \(status)")
        }
    }

    /// Maps a transport-level failure, where no HTTP response was received.
    ///
    /// The distinction that matters: a request that FAILED TO SEND is safely
    /// retryable, whereas one that was sent and never answered has an unknown
    /// outcome. §66 forbids blindly repeating the latter — the object may
    /// already exist, and retrying creates a duplicate.
    public static func transportError(
        _ error: Error,
        requestWasSent: Bool
    ) -> ProviderError {
        let nsError = error as NSError
        let description = "\(nsError.domain) \(nsError.code)"

        guard requestWasSent else {
            return .transient(underlying: description)
        }
        return .indeterminate(
            detail: "the request was sent but no response was received (\(description)); "
                + "the operation may have taken effect")
    }
}
