// =============================================================================
// CloudMapped — S3ErrorMappingTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedRuntime
import CloudMappedCore

final class S3ErrorMappingTests: XCTestCase {

    func testSuccessMapsToNoError() {
        for status in [200, 201, 204, 206] {
            XCTAssertNil(S3ErrorMapping.error(status: status))
        }
    }

    /// MeedyaConverter's shipping behaviour, which §28's parity tests compare
    /// against: retry 429/500/502/503/504, fail fast on 401/403/404/409.
    /// Retrying a permission error is only a slower way to fail.
    func testRetryableAndFailFastStatusesMatchTheEstablishedBehaviour() {
        for status in [429, 500, 502, 503, 504] {
            let error = S3ErrorMapping.error(status: status)
            XCTAssertTrue(error?.isRetryable == true, "HTTP \(status) should be retryable")
        }
        for status in [401, 403, 404, 409] {
            let error = S3ErrorMapping.error(status: status)
            XCTAssertFalse(error?.isRetryable == true, "HTTP \(status) must fail fast")
        }
    }

    /// §39: honour the provider's own guidance rather than guessing a backoff.
    func testRetryAfterIsCarriedThrough() {
        let error = S3ErrorMapping.error(status: 429, retryAfter: 30)
        XCTAssertEqual(error?.retryAfter, .seconds(30))

        let noGuidance = S3ErrorMapping.error(status: 429)
        XCTAssertNil(noGuidance?.retryAfter, "no guidance given; the limiter must choose")
        XCTAssertTrue(noGuidance?.isRetryable == true)
    }

    /// S3's `SlowDown` arrives as 503, which would otherwise be classified as a
    /// generic transient fault and retried without honouring backoff guidance.
    func testSlowDownIsTreatedAsRateLimitingNotAGenericFault() {
        let error = S3ErrorMapping.error(status: 503, errorCode: "SlowDown", retryAfter: 5)
        guard case .rateLimited(let after) = error else {
            return XCTFail("SlowDown should map to rate limiting, got \(String(describing: error))")
        }
        XCTAssertEqual(after, .seconds(5))
    }

    /// §83: a user must not be told to sign in again when the real problem is a
    /// bucket policy. S3 returns 403 for both, so the error code decides.
    func testForbiddenDistinguishesBadCredentialsFromLackingPermission() {
        XCTAssertEqual(S3ErrorMapping.error(status: 403, errorCode: "SignatureDoesNotMatch"),
                       .authenticationRequired)
        XCTAssertEqual(S3ErrorMapping.error(status: 403, errorCode: "InvalidAccessKeyId"),
                       .authenticationRequired)
        XCTAssertEqual(S3ErrorMapping.error(status: 403, errorCode: "AccessDenied"),
                       .permissionDenied)
        XCTAssertEqual(S3ErrorMapping.error(status: 403), .permissionDenied)
    }

    func testSpecificS3CodesBeatTheGenericStatus() {
        XCTAssertEqual(S3ErrorMapping.error(status: 400, errorCode: "EntityTooLarge"),
                       .itemTooLarge(limitInBytes: nil))
        XCTAssertEqual(S3ErrorMapping.error(status: 400, errorCode: "KeyTooLongError"),
                       .invalidName("KeyTooLongError"))
        XCTAssertEqual(S3ErrorMapping.error(status: 409, errorCode: "BucketAlreadyOwnedByYou"),
                       .conflict(nil))
    }

    /// A precondition failure means the object changed underneath us. Retrying
    /// without re-reading would overwrite someone else's write.
    func testAPreconditionFailureIsAConflictNotATransientFault() {
        let error = S3ErrorMapping.error(status: 412, item: "obj-1")
        XCTAssertEqual(error, .conflict("obj-1"))
        XCTAssertFalse(error!.isRetryable)
    }

    func testMethodNotAllowedBecomesUnsupportedOperationWhenKnown() {
        XCTAssertEqual(S3ErrorMapping.error(status: 405, operation: .rename),
                       .unsupportedOperation(.rename))
        XCTAssertEqual(S3ErrorMapping.error(status: 405), .permissionDenied)
    }

    // MARK: - The hard case

    /// THE distinction that matters. A request that failed to SEND is safely
    /// retryable. One that was sent and never answered has an unknown outcome —
    /// the object may already exist, and §66 forbids repeating it blindly.
    func testATimeoutAfterSendingIsIndeterminateNotTransient() {
        let notSent = S3ErrorMapping.transportError(
            NSError(domain: NSURLErrorDomain, code: -1009), requestWasSent: false)
        XCTAssertTrue(notSent.isRetryable)
        XCTAssertFalse(notSent.requiresReconciliation)

        let sent = S3ErrorMapping.transportError(
            NSError(domain: NSURLErrorDomain, code: -1001), requestWasSent: true)
        XCTAssertFalse(sent.isRetryable, "repeating an unknown outcome creates duplicates")
        XCTAssertTrue(sent.requiresReconciliation)
    }

    /// S3's own `RequestTimeout` is the opposite case: the SERVER gave up
    /// waiting for the body, so nothing was stored and a retry is safe.
    func testServerSideRequestTimeoutIsSafelyRetryable() {
        let error = S3ErrorMapping.error(status: 400, errorCode: "RequestTimeout")
        XCTAssertEqual(error, .transient(underlying: "RequestTimeout"))
        XCTAssertTrue(error!.isRetryable)
        XCTAssertFalse(error!.requiresReconciliation)
    }

    /// Every mapped error must classify, or §39 cannot decide what to do with it.
    func testEveryMappedErrorAnswersTheQuestionsTheEngineAsks() {
        let statuses = [400, 401, 403, 404, 405, 409, 412, 413, 416, 429, 500, 502, 503, 504, 599]
        for status in statuses {
            guard let error = S3ErrorMapping.error(status: status, operation: .upload) else {
                return XCTFail("HTTP \(status) produced no error")
            }
            // These must not trap or be ambiguous — they are what the retry
            // policy and the recovery path branch on.
            _ = error.isRetryable
            _ = error.requiresUserAction
            _ = error.requiresReconciliation
        }
    }
}
