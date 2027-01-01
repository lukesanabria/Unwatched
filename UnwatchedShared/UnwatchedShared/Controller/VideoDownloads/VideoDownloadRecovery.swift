//
//  VideoDownloadRecovery.swift
//  UnwatchedShared
//

import Foundation

/// What to do when an HLS download stops: carry on with what's saved, start over, or stop trying.
///
/// YouTube sometimes refuses a few segments for some seconds, and the first refusal ends the whole download. The
/// segments saved so far stay usable with the same link, so the download is resumed. Only when that gets nowhere, or
/// the link has expired, does it start from zero with a fresh one.
///
/// The counters are in the record because a background download can outlive the app. Like `VideoDownloadFailure`,
/// this is tested by scripts/ci/test-downloads.sh.
extension VideoDownloadRecord {
    /// The pause before each resume, by how many in a row added nothing; as many of those as further entries.
    static let resumePauses: [Double] = [5, 15]
    /// For the whole download, however much each one added. A three-hour video has about 4400 segments.
    static let maximumResumes = 30
    /// A link about to expire isn't worth resuming with.
    static let linkExpiryMargin: TimeInterval = 60

    /// Decides the next step and counts it.
    /// - Parameter savedSegments: how many segments the partial file holds now; 0 without one.
    mutating func nextStep(
        after failure: VideoDownloadFailure,
        savedSegments: Int,
        now: Date = .now
    ) -> VideoDownloadFailure.Step {
        let resumesSoFar = resumes ?? 0
        let linkIsUsable = linkExpires.map { $0 > now.addingTimeInterval(Self.linkExpiryMargin) } ?? true

        if failure.canResume, savedSegments > 0, linkIsUsable, resumesSoFar < Self.maximumResumes {
            let idle = savedSegments > (partialSegments ?? 0) ? 0 : (idleResumes ?? 0) + 1
            if Self.resumePauses.indices.contains(idle) {
                partialSegments = savedSegments
                idleResumes = idle
                resumes = resumesSoFar + 1
                return .resume(after: Self.resumePauses[idle])
            }
        }

        partialSegments = nil
        idleResumes = nil
        linkExpires = nil
        // after that many resumes, starting from zero would only repeat them
        let retries = resumesSoFar < Self.maximumResumes ? hlsRetries ?? 0 : VideoDownloadFailure.retryPauses.count
        let step = failure.step(afterRetries: retries)
        if case .retryHLS = step {
            hlsRetries = retries + 1
        }
        return step
    }

    /// Back to how a new download starts, for a retry by the viewer.
    mutating func resetRecovery() {
        hlsRetries = nil
        firstError = nil
        firstCode = nil
        partialPath = nil
        partialSegments = nil
        idleResumes = nil
        resumes = nil
        linkExpires = nil
    }

    /// When a stream link stops working, which YouTube writes into it: `/expire/1798797648/` or `expire=1798797648`.
    static func expiry(of link: URL) -> Date? {
        guard let match = link.absoluteString.firstMatch(of: #/[/?&]expire[/=](\d{9,11})/#),
              let seconds = TimeInterval(match.1) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
