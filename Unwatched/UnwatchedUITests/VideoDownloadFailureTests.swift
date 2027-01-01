//
//  VideoDownloadFailureTests.swift
//  UnwatchedUITests
//

import XCTest
@testable import UnwatchedShared

/// Also run in CI by scripts/ci/test-downloads.sh.
final class VideoDownloadFailureTests: XCTestCase {

    /// What AVFoundation reported for an HLS download with one refused segment.
    private let refusedSegment = NSError(domain: "CoreMediaErrorDomain", code: -12660, userInfo: [
        NSLocalizedDescriptionKey:
            "The operation couldn’t be completed. (CoreMediaErrorDomain error -12660 - HTTP 403: Forbidden)"
    ])

    private func error(_ domain: String, _ code: Int, underlying: NSError? = nil) -> NSError {
        NSError(domain: domain, code: code, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }

    // MARK: Retrying

    func testRefusedSegmentIsRetriedTwiceThenFallsBack() {
        let failure = VideoDownloadFailure(refusedSegment)
        XCTAssertEqual(failure, .http(403))
        XCTAssertEqual(failure.step(afterRetries: 0), .retryHLS(after: 3))
        XCTAssertEqual(failure.step(afterRetries: 1), .retryHLS(after: 10))
        XCTAssertEqual(failure.step(afterRetries: 2), .fallBackTo360p)
    }

    func testMissingHLSIsRetried() {
        for failure in [VideoDownloadFailure.noStream, .unreadable, .noSession, .other("x 1")] {
            XCTAssertEqual(failure.step(afterRetries: 0), .retryHLS(after: 3), "\(failure)")
            XCTAssertEqual(failure.step(afterRetries: 2), .fallBackTo360p, "\(failure)")
        }
    }

    func testLostConnectionIsRetriedWithoutTheFallback() {
        let failure = VideoDownloadFailure(URLError(.notConnectedToInternet))
        XCTAssertEqual(failure, .connection)
        XCTAssertEqual(failure.step(afterRetries: 1), .retryHLS(after: 10))
        XCTAssertEqual(failure.step(afterRetries: 2), .giveUp)
    }

    func testCancellingIsNeverRetried() {
        for error in [URLError(.cancelled), CancellationError()] as [any Error] {
            XCTAssertEqual(VideoDownloadFailure(error), .cancelled)
        }
        XCTAssertEqual(VideoDownloadFailure.cancelled.step(afterRetries: 0), .giveUp)
    }

    func testVideosNobodyCanPlayAreNotRetried() {
        for error in [APIError.ageRestricted, .removed("Video unavailable"), .scheduled(nil)] {
            XCTAssertEqual(VideoDownloadFailure(error).step(afterRetries: 0), .giveUp, "\(error)")
        }
    }

    func testUnavailableOnOneClientSkipsTheRetry() {
        for error in [APIError.unavailable("Not available in your country"), .signInRequired] {
            XCTAssertEqual(VideoDownloadFailure(error).step(afterRetries: 0), .fallBackTo360p, "\(error)")
        }
    }

    func testBlockIsNotAskedAgain() {
        XCTAssertEqual(VideoDownloadFailure(APIError.botCheck("")), .blocked)
        XCTAssertEqual(VideoDownloadFailure(APIError.ipBlocked("")).step(afterRetries: 0), .giveUp)
        // without a session every request looks like a bot, so a fresh one can help
        let withoutSession = VideoDownloadFailure(APIError.botCheck(""), hasSession: false)
        XCTAssertEqual(withoutSession, .noSession)
        XCTAssertEqual(withoutSession.step(afterRetries: 0), .retryHLS(after: 3))
    }

    // MARK: Storage

    func testFullDiskIsFoundInsideOtherErrors() {
        let posix = error(NSPOSIXErrorDomain, Int(ENOSPC))
        for error in [
            posix,
            error(NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue),
            error("AVFoundationErrorDomain", -11807),
            error("AVFoundationErrorDomain", -11800, underlying: error(NSOSStatusErrorDomain, -1, underlying: posix)),
            error(NSURLErrorDomain, NSURLErrorCannotWriteToFile, underlying: posix)
        ] {
            XCTAssertEqual(VideoDownloadFailure(error), .diskFull, "\(error)")
        }
        XCTAssertEqual(VideoDownloadFailure.diskFull.step(afterRetries: 0), .giveUp)
    }

    func testFileThatCannotBeSaved() {
        XCTAssertEqual(VideoDownloadFailure(CocoaError(.fileWriteNoPermission)), .notSaved)
        XCTAssertEqual(VideoDownloadFailure(URLError(.cannotMoveFile)), .notSaved)
        for problem in [VideoDownloadProblem.packageMissing, .locationUnknown, .fileMissing, .fileNotMoved] {
            XCTAssertEqual(VideoDownloadFailure(problem.error()), .notSaved, "\(problem)")
        }
        XCTAssertEqual(VideoDownloadFailure.notSaved.step(afterRetries: 0), .giveUp)
    }

    func testOnlyAFullDiskIsBlamedOnStorage() {
        let others: [VideoDownloadFailure] = [
            .cancelled, .notSaved, .connection, .blocked, .noSession, .http(401), .http(500), .noStream, .unreadable, .other("x 1")
        ]
        for failure in others {
            XCTAssertFalse(failure.message.localizedCaseInsensitiveContains("storage"), failure.message)
        }
        XCTAssertTrue(VideoDownloadFailure.diskFull.message.contains("storage"))
        let full = error(NSPOSIXErrorDomain, Int(ENOSPC))
        XCTAssertEqual(VideoDownloadFailure(VideoDownloadProblem.fileNotMoved.error(because: full)), .diskFull)
    }

    // MARK: Which error is shown

    func testFirstErrorHidesTheFallbacks() {
        let first = VideoDownloadFailure(refusedSegment).message
        for later in [VideoDownloadFailure.http(500), .noStream, .blocked, .video("Sign in"), .connection] {
            XCTAssertEqual(later.finalMessage(first: first, duringFallback: true), first, "\(later)")
        }
        XCTAssertTrue(first.contains("403"), first)
        XCTAssertFalse(first.contains("CoreMedia"), first)
    }

    func testStorageProblemsAreAlwaysShown() {
        for failure in [VideoDownloadFailure.diskFull, .notSaved] {
            XCTAssertEqual(failure.finalMessage(first: "first", duringFallback: true), failure.message)
        }
    }

    func testReasonForGivingUpOnHLSIsShown() {
        XCTAssertEqual(
            VideoDownloadFailure.blocked.finalMessage(first: "first", duringFallback: false),
            VideoDownloadFailure.blocked.message
        )
        XCTAssertEqual(VideoDownloadFailure.noStream.finalMessage(first: nil, duringFallback: true),
                       VideoDownloadFailure.noStream.message)
    }

    func testUnknownErrorKeepsItsCode() {
        XCTAssertEqual(VideoDownloadFailure(error("SomeDomain", 42)), .other("SomeDomain 42"))
        XCTAssertEqual(VideoDownloadErrorCode.describe(error("SomeDomain", 42)), "SomeDomain 42")
    }

    // MARK: The code for a screenshot

    func testCodeNamesTheErrorAndItsCause() {
        XCTAssertEqual(
            VideoDownloadErrorCode.describe(error("AVFoundationErrorDomain", -11800, underlying: refusedSegment)),
            "AVFoundationErrorDomain -11800 / CoreMediaErrorDomain -12660 HTTP 403"
        )
        XCTAssertEqual(
            VideoDownloadErrorCode.describe(VideoDownloadProblem.fileNotMoved.error(because: CocoaError(.fileWriteNoPermission))),
            "WuTube 4 / NSCocoaErrorDomain 513"
        )
        XCTAssertEqual(VideoDownloadErrorCode.describe(APIError.httpError(429)), "YouTube HTTP 429")
        XCTAssertEqual(VideoDownloadErrorCode.describe(VideoDownloadFailure.http(403)), "HTTP 403")
    }

    func testCodeHoldsNoLinksPathsOrText() {
        let secret = "https://example.com/u/someone?ip=1.2.3.4"
        let leaky = NSError(domain: secret, code: 7, userInfo: [
            NSLocalizedDescriptionKey: secret, NSURLErrorFailingURLStringErrorKey: secret, NSFilePathErrorKey: "/var/mobile/x"
        ])
        let errors: [any Error] = [
            leaky, error("Outer", 1, underlying: leaky), APIError.unavailable(secret), APIError.invalidURL(secret),
            APIError.decodingError(secret), APIError.botCheck(secret), VideoDownloadFailure.video(secret),
            VideoDownloadFailure.unplayable(secret), VideoDownloadFailure.other(secret)
        ]
        for error in errors {
            let code = VideoDownloadErrorCode.describe(error)
            XCTAssertFalse(code.contains(":") || code.contains("?") || code.contains("//"), code)
            XCTAssertFalse(code.contains("someone?") || code.contains("mobile"), code)
        }
        XCTAssertFalse(VideoDownloadFailure(leaky).message.contains("example"))
    }

    func testCodeIsShownBelowTheReason() {
        XCTAssertEqual(VideoDownloadErrorCode.text("Reason.", codes: [nil, "B 2"], build: "26"), "Reason.\nError code: B 2 (build 26)")
        XCTAssertEqual(VideoDownloadErrorCode.text("Reason.", codes: ["A 1", "B 2"], build: "26"),
                       "Reason.\nError code: A 1 → B 2 (build 26)")
        XCTAssertEqual(VideoDownloadErrorCode.text("Reason.", codes: ["A 1", "A 1"], build: nil), "Reason.\nError code: A 1")
    }

    // MARK: Saved records

    /// A list written by a build without the retry fields must still load.
    func testRecordFromAnOlderBuildLoads() throws {
        let json = """
        {"youtubeId":"abc","title":"Title","createdAt":0,"state":"failed","kind":"muxed","triedMuxed":true,"segments":[]}
        """
        let record = try JSONDecoder().decode(VideoDownloadRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.hlsRetries)
        XCTAssertNil(record.firstError)
        XCTAssertNil(record.firstCode)
    }
}
