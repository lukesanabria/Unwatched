//
//  TvPlayerViewModel.swift
//  UnwatchedTV
//

import AVFoundation
import AVKit
import SwiftData
import SwiftUI
import UnwatchedShared

/// Drives in-app playback of a single video: resolves its stream, restores the watch position,
/// skips SponsorBlock segments and inactive chapters, and writes progress back to the queue while
/// it plays.
@MainActor
@Observable
final class TvPlayerViewModel {
    enum State: Equatable {
        case loading
        case playing
        /// Played to the end; the end overlay takes over and the viewer decides what happens next.
        case ended
        case failed(String)
    }

    private(set) var state: State = .loading
    let player = AVPlayer()

    private let video: Video
    private let modelContext: ModelContext
    /// Last position written to the video; keeps writes down to one per
    /// `Const.updateTimeMinimum` seconds instead of one per tick.
    private var savedTime: Double = 0
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var skipObserver: Any?
    private var skipTask: Task<Void, Never>?
    /// Sorted and non-overlapping, see `TvSponsorBlock.merge`.
    private var skipRanges: [ClosedRange<Double>] = []
    private var canFallBack = false
    private var stopped = false

    init(video: Video, modelContext: ModelContext) {
        self.video = video
        self.modelContext = modelContext
    }

    func start() async {
        // Runs next to stream resolution: neither should wait for the other.
        skipTask = Task { await loadSkipRanges() }
        if let mediaUrl = video.mediaUrl {
            canFallBack = video.hlsUrl != nil
            play(AVPlayerItem(url: video.hlsUrl ?? mediaUrl))
            return
        }
        if let item = await TvStreamResolver.hdItem(for: video.youtubeId) {
            guard !Task.isCancelled, !stopped else { return }
            canFallBack = true
            play(item)
            return
        }
        await playFallback()
    }

    private func playFallback() async {
        canFallBack = false
        if let mediaUrl = video.mediaUrl {
            saveProgress()
            play(AVPlayerItem(url: mediaUrl))
            return
        }
        do {
            let url = try await TvStreamResolver.streamURL(for: video.youtubeId)
            let item = AVPlayerItem(url: url)
            await OriginalAudio.select(for: item)
            guard !Task.isCancelled, !stopped else { return }
            play(item)
        } catch {
            Log.player.error("Playback failed for \(video.youtubeId): \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
        }
    }

    /// Stops playback and stores where the viewer left off. Called when the player goes away,
    /// however it goes away.
    func stop() {
        stopped = true
        skipTask?.cancel()
        // A video that ran to the end has no position left to remember — saving here would
        // put the last frame back as its resume point.
        if state != .ended {
            saveProgress()
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        removeObservers()
    }

    /// The app may quit once it's off screen, see `TvProcessLifetime`.
    func saveBeforeBackground() {
        if state == .playing {
            saveProgress()
        }
    }

    private func removeObservers() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        removeSkipObserver()
    }

    private func removeSkipObserver() {
        if let skipObserver {
            player.removeTimeObserver(skipObserver)
            self.skipObserver = nil
        }
    }

    func markWatched() {
        VideoService.setVideoWatched(video, modelContext: modelContext)
    }

    // MARK: - Playback

    private func play(_ item: AVPlayerItem) {
        try? AVAudioSession.sharedInstance().setCategory(
            .playback,
            mode: video.isPodcast ? .spokenAudio : .moviePlayback
        )
        try? AVAudioSession.sharedInstance().setActive(true)

        item.externalMetadata = [titleMetadata()]
        item.navigationMarkerGroups = TvChapters.markerGroups(for: video)
        removeObservers()
        player.replaceCurrentItem(with: item)
        // `defaultRate` rather than `rate`: it also applies when the system player's own play
        // button resumes playback, so the speed survives a pause.
        player.defaultRate = Float(playbackSpeed)
        observeStatus(of: item)
        observeEnd(of: item)
        observeTime()
        observeSkipRanges()

        // Watching a finished video again starts over rather than sitting on the last frame.
        if let elapsed = video.elapsedSeconds, elapsed > 0, video.hasFinished != true {
            savedTime = elapsed
            player.seek(to: CMTime(seconds: elapsed, preferredTimescale: 1000))
        }
        player.play()
    }

    /// The stream URL can resolve and still not play — the CDN rejects it, or the manifest has
    /// gone stale. The player view stays on the spinner until the item is actually ready, so a
    /// stream that never starts ends up on the error screen instead of a black rectangle.
    private func observeStatus(of item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleStatusChange(status, message: message)
            }
        }
    }

    private func handleStatusChange(_ status: AVPlayerItem.Status, message: String?) {
        switch status {
        case .readyToPlay:
            if state == .loading {
                state = .playing
                // The boundary observer only fires when playback crosses a segment's start, not
                // for a resume position or an intro that's already under way.
                skipIfInSegment()
            }
        case .failed where canFallBack && (state == .loading || video.isPodcast):
            Log.player.error("HD stream failed for \(video.youtubeId), falling back: \(message ?? "unknown reason")")
            Task { await playFallback() }
        case .failed:
            Log.player.error("Playback failed for \(video.youtubeId): \(message ?? "unknown reason")")
            state = .failed(message ?? String(localized: "videoNoStream"))
        default:
            break
        }
    }

    /// The channel's or tag's own speed, otherwise the synced default.
    var playbackSpeed: Double {
        if let custom = video.customPlaybackSpeed, custom > 0 {
            return custom
        }
        return CloudKeyValueStore.defaultPlaybackSpeed
    }

    /// Title for the system player's info panel.
    private func titleMetadata() -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierTitle
        item.value = video.title as NSString
        item.extendedLanguageTag = "und"
        return item
    }

    private func observeTime() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            guard seconds.isFinite else { return }
            Task { @MainActor [weak self] in
                self?.handleTimeUpdate(seconds)
            }
        }
    }

    private func handleTimeUpdate(_ seconds: Double) {
        backfillDuration()
        guard abs(seconds - savedTime) >= Const.updateTimeMinimum else { return }
        savedTime = seconds
        video.elapsedSeconds = seconds
        try? modelContext.save()
    }

    /// Videos synced from an iOS device that never played them have no duration, which leaves
    /// the queue thumbnail without a progress bar. The player knows it, so fill it in.
    private func backfillDuration() {
        guard video.duration == nil,
              let duration = player.currentItem?.duration.seconds,
              duration.isFinite, duration > 0 else { return }
        video.duration = duration
    }

    private func saveProgress() {
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds > 0 else { return }
        video.elapsedSeconds = seconds
        try? modelContext.save()
    }

    private func observeEnd(of item: AVPlayerItem) {
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePlaybackEnded()
            }
        }
    }

    /// The viewer decides what happens to a finished video (watched, restart, close), so the only
    /// thing settled here is the watch position: a video that ran to the end has none left.
    private func handlePlaybackEnded() {
        player.pause()
        savedTime = 0
        video.elapsedSeconds = nil
        try? modelContext.save()
        state = .ended
    }

    /// Plays the finished video again from the start.
    func restart() {
        savedTime = 0
        state = .playing
        player.seek(to: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.skipIfInSegment()
            }
        }
        player.play()
    }

    // MARK: - Skipping

    private func loadSkipRanges() async {
        let chapterRanges = TvSponsorBlock.inactiveChapterRanges(video.sortedChapterData, duration: video.duration)
        updateSkipRanges(chapterRanges)

        guard !video.isPodcast, TvSponsorBlock.skipsSponsorSegments else { return }
        let segments = await TvSponsorBlock.segments(for: video.youtubeId)
        guard !Task.isCancelled, !stopped, !segments.isEmpty else { return }
        updateSkipRanges(chapterRanges + segments)
    }

    private func updateSkipRanges(_ ranges: [ClosedRange<Double>]) {
        skipRanges = TvSponsorBlock.merge(ranges)
        observeSkipRanges()
        skipIfInSegment()
    }

    /// A boundary observer at the start of every range: exact to the frame, unlike the
    /// once-a-second progress observer.
    private func observeSkipRanges() {
        removeSkipObserver()
        guard player.currentItem != nil, !skipRanges.isEmpty else { return }
        let times = skipRanges.map {
            NSValue(time: CMTime(seconds: $0.lowerBound, preferredTimescale: 600))
        }
        skipObserver = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
            Task { @MainActor [weak self] in
                self?.skipIfInSegment()
            }
        }
    }

    /// Jumps to the end of the range playback is in, if it's in one. A range that runs to the end
    /// of the video finishes it instead: seeking onto the last frame doesn't reliably end the item.
    private func skipIfInSegment() {
        // Before the item is ready `currentTime` is still 0 while the resume seek is pending.
        guard state == .playing else { return }
        let time = player.currentTime().seconds
        guard time.isFinite,
              let range = skipRanges.first(where: { $0.lowerBound - 0.5 <= time && time < $0.upperBound - 0.5 })
        else { return }

        if let duration = player.currentItem?.duration.seconds, duration.isFinite,
           range.upperBound >= duration - 1 {
            Log.player.info("Skipping to the end at \(time)")
            handlePlaybackEnded()
            return
        }
        Log.player.info("Skipping segment \(range.lowerBound)-\(range.upperBound)")
        player.seek(
            to: CMTime(seconds: range.upperBound, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600)
        )
    }
}
