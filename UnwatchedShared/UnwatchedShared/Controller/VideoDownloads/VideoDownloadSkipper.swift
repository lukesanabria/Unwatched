//
//  VideoDownloadSkipper.swift
//  UnwatchedShared
//

import AVFoundation
import Foundation

/// Skips the SponsorBlock segments saved with a download while the downloaded copy plays — offline, SponsorBlock
/// can't be asked. Works like the Apple TV's skipping (`TvPlayerViewModel`): a boundary observer at the start of every
/// segment, plus a check whenever playback is (re)started inside one.
@MainActor
public final class VideoDownloadSkipper {
    public static let shared = VideoDownloadSkipper()

    private weak var player: AVPlayer?
    private weak var item: AVPlayerItem?
    private var observer: Any?
    private var statusObservation: NSKeyValueObservation?
    private var ranges: [ClosedRange<Double>] = []

    /// Shorter than this isn't worth the seek.
    private static let minimumSkipLength: Double = 1

    private init() { }

    /// Starts skipping for `item`, which must be the downloaded copy of `youtubeId` on `player`.
    public func attach(to player: AVPlayer, item: AVPlayerItem, youtubeId: String) {
        detach()
        let segments = VideoDownloadManager.shared.record(for: youtubeId)?.segments ?? []
        ranges = Self.merge(segments.map { $0.start...$0.end })
        guard !ranges.isEmpty else { return }
        self.player = player
        self.item = item
        let times = ranges.map { NSValue(time: CMTime(seconds: $0.lowerBound, preferredTimescale: 600)) }
        observer = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                self?.skipIfInSegment()
            }
        }
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            Task { @MainActor [weak self] in
                // after the resume seek has had a moment to land
                try? await Task.sleep(for: .seconds(0.5))
                self?.skipIfInSegment()
            }
        }
    }

    public func detach() {
        if let observer, let player {
            player.removeTimeObserver(observer)
        }
        observer = nil
        statusObservation?.invalidate()
        statusObservation = nil
        player = nil
        item = nil
        ranges = []
    }

    private func skipIfInSegment() {
        guard let player, let item, player.currentItem === item else {
            detach()
            return
        }
        let time = player.currentTime().seconds
        guard time.isFinite,
              let range = ranges.first(where: { $0.lowerBound - 0.5 <= time && time < $0.upperBound - 0.5 })
        else { return }
        let duration = item.duration.seconds
        let target = duration.isFinite ? min(range.upperBound, max(duration - 0.1, 0)) : range.upperBound
        Log.player.info("offline: skipping segment \(range.lowerBound)-\(range.upperBound)")
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600)
        )
    }

    /// Sorted, with overlapping and touching ranges joined, so one seek clears back-to-back segments.
    static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var merged = [ClosedRange<Double>]()
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound + 0.5 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged.filter { $0.upperBound - $0.lowerBound >= minimumSkipLength }
    }
}
