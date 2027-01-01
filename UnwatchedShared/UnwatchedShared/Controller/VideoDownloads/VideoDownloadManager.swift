//
//  VideoDownloadManager.swift
//  UnwatchedShared
//

import AVFoundation
import Foundation
import OSLog
import Synchronization

/// Keeps the videos the viewer picked on disk for offline viewing. Downloads only start on command: nothing here
/// downloads on its own.
///
/// The stream is resolved like the Apple TV does it (`TvStreamResolver`): the VISIONOS client's HLS, H.264 up to
/// 1080p with the VP9 variants left out, saved by a background `AVAssetDownloadURLSession` so it keeps going while
/// the app is suspended. Without HLS, the 360p muxed file the app clients serve is saved with a background
/// `URLSession` instead. Stream URLs expire after a few hours, so a download is resolved and started right away.
///
/// One refused segment ends an HLS download, so it's started again with a fresh link before falling back
/// (`VideoDownloadFailure` decides). What still fails is kept with the record, with the reason, and can be retried.
@MainActor
@Observable
public final class VideoDownloadManager {
    public static let shared = VideoDownloadManager()

    /// iPhone and iPad only.
    public static var isSupported: Bool {
        VideoDownloadStore.directory != nil
    }

    public private(set) var records: [String: VideoDownloadRecord] = [:]
    /// How far each running download is, 0...1.
    public private(set) var progress: [String: Double] = [:]

    @ObservationIgnored private var resolveTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var backgroundEventsCompletions: [String: [@Sendable () -> Void]] = [:]
    @ObservationIgnored private var didRestore = false

    #if os(iOS)
    @ObservationIgnored private lazy var assetSession: AVAssetDownloadURLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Const.videoDownloadHLSSessionId)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        return AVAssetDownloadURLSession(
            configuration: config,
            assetDownloadDelegate: VideoDownloadDelegate.shared,
            delegateQueue: nil
        )
    }()

    @ObservationIgnored private lazy var fileSession: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Const.videoDownloadFileSessionId)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        return URLSession(configuration: config, delegate: VideoDownloadDelegate.shared, delegateQueue: nil)
    }()
    #endif

    #if os(iOS)
    /// The client streams are resolved with, kept across downloads like the TV's.
    @ObservationIgnored private lazy var api = InnerTubeAPI()
    #endif

    private init() {
        guard Self.isSupported else { return }
        records = VideoDownloadStore.loadRecords()
        Task { await restore() }
    }

    // MARK: - State

    public func record(for youtubeId: String) -> VideoDownloadRecord? {
        records[youtubeId]
    }

    public func isDownloaded(_ youtubeId: String) -> Bool {
        records[youtubeId]?.state == .finished
    }

    /// The finished download's file, for playback.
    public func playableUrl(for youtubeId: String) -> URL? {
        guard let record = records[youtubeId], record.state == .finished, let path = record.relativePath else {
            return nil
        }
        let url = VideoDownloadStore.absoluteUrl(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Newest first.
    public var sortedRecords: [VideoDownloadRecord] {
        records.values.sorted { $0.createdAt > $1.createdAt }
    }

    public var totalSize: Int64 {
        records.values.reduce(0) { $0 + ($1.byteSize ?? 0) }
    }

    // MARK: - Commands

    /// Starts downloading the video; does nothing when it's already downloaded or underway.
    public func download(_ video: VideoData) {
        guard Self.isSupported, !video.isPodcast else { return }
        if let existing = records[video.youtubeId], existing.state != .failed {
            return
        }
        let record = VideoDownloadRecord(
            youtubeId: video.youtubeId,
            title: video.title,
            channelTitle: video.channelTitle ?? video.subscriptionData?.displayTitle,
            thumbnailUrl: video.thumbnailUrl,
            duration: video.duration,
            createdAt: .now,
            state: .resolving,
            kind: nil,
            triedMuxed: false,
            relativePath: nil,
            errorMessage: nil,
            byteSize: nil,
            segments: records[video.youtubeId]?.segments ?? []
        )
        update(record)
        start(record.youtubeId)
    }

    public func retry(_ youtubeId: String) {
        guard var record = records[youtubeId], record.state == .failed else { return }
        VideoDownloadStore.remove(youtubeId, relativePath: record.relativePath)
        record.state = .resolving
        record.errorMessage = nil
        record.hlsRetries = nil
        record.firstError = nil
        record.relativePath = nil
        record.kind = nil
        record.triedMuxed = false
        record.createdAt = .now
        update(record)
        start(youtubeId)
    }

    /// Stops a running download, or deletes a finished one, and removes it from the list.
    public func delete(_ youtubeId: String) {
        let record = records.removeValue(forKey: youtubeId)
        progress[youtubeId] = nil
        resolveTasks.removeValue(forKey: youtubeId)?.cancel()
        VideoDownloadStore.remove(youtubeId, relativePath: record?.relativePath)
        cancelTasks(for: youtubeId)
    }

    public func deleteAll() {
        for youtubeId in Array(records.keys) {
            delete(youtubeId)
        }
    }

    /// Reconnects to the background session the system woke the app for, so its delegate can deliver the events.
    public func handleBackgroundEvents(identifier: String, completion: @escaping @Sendable () -> Void) {
        #if os(iOS)
        backgroundEventsCompletions[identifier, default: []].append(completion)
        if identifier == Const.videoDownloadHLSSessionId {
            _ = assetSession
        } else {
            _ = fileSession
        }
        #else
        completion()
        #endif
    }

    public static func handlesBackgroundSession(_ identifier: String) -> Bool {
        identifier == Const.videoDownloadHLSSessionId || identifier == Const.videoDownloadFileSessionId
    }

    // MARK: - Starting

    private func start(_ youtubeId: String, muxedOnly: Bool = false, after pause: Double = 0) {
        resolveTasks[youtubeId]?.cancel()
        resolveTasks[youtubeId] = Task { [weak self] in
            if pause > 0 {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { return }
            }
            await self?.resolveAndStart(youtubeId, muxedOnly: muxedOnly)
        }
    }

    private func resolveAndStart(_ youtubeId: String, muxedOnly: Bool) async {
        #if os(iOS)
        async let segments = VideoDownloadSegments.fetch(for: youtubeId)

        if !muxedOnly {
            let master: URL
            do {
                master = try await hlsMaster(for: youtubeId)
            } catch {
                guard !Task.isCancelled else { return }
                let hasSession = await api.currentVisitorData() != nil
                handleHLSFailure(youtubeId, VideoDownloadFailure(error, hasSession: hasSession))
                return
            }
            let asset = AVURLAsset(url: master, options: [
                "AVURLAssetHTTPHeaderFieldsKey": [
                    "User-Agent": InnerTubeClients.VisionOS.userAgent,
                    "Origin": "https://www.youtube.com",
                    "Referer": "https://www.youtube.com/"
                ]
            ])
            let mediaSelection = await OriginalAudio.mediaSelection(for: asset)
            guard !Task.isCancelled, var record = records[youtubeId] else { return }
            let configuration = AVAssetDownloadConfiguration(asset: asset, title: record.title)
            if let mediaSelection {
                configuration.primaryContentConfiguration.mediaSelections = [mediaSelection]
            }
            configuration.primaryContentConfiguration.variantQualifiers = [
                AVAssetVariantQualifier(predicate: Self.variantPredicate)
            ]
            let task = assetSession.makeAssetDownloadTask(downloadConfiguration: configuration)
            task.taskDescription = youtubeId
            record.state = .downloading
            record.kind = .hls
            record.segments = await segments
            update(record)
            task.resume()
            Log.player.info("video download started (HLS): \(youtubeId)")
            return
        }

        do {
            let url = try await muxedUrl(for: youtubeId)
            guard !Task.isCancelled, var record = records[youtubeId] else { return }
            var request = URLRequest(url: url)
            request.setValue(InnerTubeClients.Android.userAgent, forHTTPHeaderField: "User-Agent")
            let task = fileSession.downloadTask(with: request)
            task.taskDescription = youtubeId
            record.state = .downloading
            record.kind = .muxed
            record.triedMuxed = true
            let fetched = await segments
            if !fetched.isEmpty || record.segments.isEmpty {
                record.segments = fetched
            }
            update(record)
            task.resume()
            Log.player.info("video download started (muxed): \(youtubeId)")
        } catch {
            guard !Task.isCancelled else { return }
            failFallback(youtubeId, VideoDownloadFailure(error))
        }
        #endif
    }

    #if os(iOS)
    /// H.264 variants up to 1080p: the VP9 ones above would fail to play, as they do on the TV.
    nonisolated private static var variantPredicate: NSPredicate {
        let h264 = NSPredicate(
            format: "ANY videoAttributes.codecTypes == %@",
            NSNumber(value: kCMVideoCodecType_H264)
        )
        let height = AVAssetVariantQualifier.predicate(
            forPresentationHeight: CGFloat(InnerTubeClients.VisionOS.maximumHLSHeight),
            operatorType: .lessThanOrEqualTo
        )
        return NSCompoundPredicate(andPredicateWithSubpredicates: [h264, height])
    }

    private func hlsMaster(for youtubeId: String) async throws -> URL {
        do {
            guard let master = try await api.fetchPlayerInfoVisionOS(videoId: youtubeId).hlsURL else {
                throw VideoDownloadFailure.noStream
            }
            return master
        } catch {
            Log.player.info("video download: VisionOS client failed for \(youtubeId): \(error.localizedDescription)")
            throw error
        }
    }

    /// The muxed 360p file, tried with the clients the TV falls back to.
    private func muxedUrl(for youtubeId: String) async throws -> URL {
        let api = api
        let attempts: [(client: String, fetch: () async throws -> PlayerInfo)] = [
            ("Android", { try await api.fetchPlayerInfoAndroid(videoId: youtubeId) }),
            ("iOS", { try await api.fetchPlayerInfo(videoId: youtubeId) }),
            ("Android VR", { try await api.fetchPlayerInfoAndroidVR(videoId: youtubeId) })
        ]
        var firstError: Error?
        for attempt in attempts {
            do {
                if let url = try await attempt.fetch().bestMuxedDownloadURL {
                    return url
                }
                Log.player.info("video download: \(attempt.client) has no muxed file for \(youtubeId)")
            } catch {
                Log.player.info("video download: \(attempt.client) failed for \(youtubeId): \(error.localizedDescription)")
                firstError = firstError ?? error
            }
        }
        throw firstError ?? VideoDownloadFailure.noStream
    }
    #endif

    // MARK: - Delegate callbacks

    fileprivate func didWrite(_ youtubeId: String, fraction: Double) {
        guard records[youtubeId]?.state == .downloading else { return }
        let stepped = (min(max(fraction, 0), 1) * 100).rounded(.down) / 100
        guard progress[youtubeId] != stepped else { return }
        progress[youtubeId] = stepped
    }

    fileprivate func didFinish(_ youtubeId: String, storedAt url: URL?, error: Error?) {
        guard var record = records[youtubeId] else {
            // deleted while running: drop whatever arrived
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        progress[youtubeId] = nil
        if let url {
            record.state = .finished
            record.relativePath = VideoDownloadStore.relativePath(of: url)
            record.byteSize = VideoDownloadStore.size(of: url)
            record.errorMessage = nil
            update(record)
            Log.player.info("video download finished: \(youtubeId), \(record.byteSize ?? 0) bytes")
            return
        }
        let failure = error.map { VideoDownloadFailure($0) } ?? .notSaved
        if failure == .cancelled {
            if record.state == .downloading {
                fail(youtubeId, message: failure.message)
            }
            return
        }
        if let error {
            Log.player.info("video download: \(record.kind?.rawValue ?? "?") failed for \(youtubeId): \(error as NSError)")
        }
        if record.kind == .hls, !record.triedMuxed {
            handleHLSFailure(youtubeId, failure)
        } else {
            failFallback(youtubeId, failure)
        }
    }

    fileprivate func didFinishBackgroundEvents(_ identifier: String?) {
        guard let identifier else { return }
        let completions = backgroundEventsCompletions.removeValue(forKey: identifier) ?? []
        guard !completions.isEmpty else { return }
        Task {
            // the system suspends the app once these are called, which would leave a retry waiting for the next launch
            let deadline = Date.now + Self.backgroundRetryTime
            while records.values.contains(where: { $0.state == .resolving }), .now < deadline {
                try? await Task.sleep(for: .seconds(0.5))
            }
            completions.forEach { $0() }
        }
    }

    /// The system allows about 30s in the background.
    private static let backgroundRetryTime: TimeInterval = 20

    // MARK: - Failures

    /// Resolving or downloading HLS failed: a fresh link, the 360p file, or giving up.
    private func handleHLSFailure(_ youtubeId: String, _ failure: VideoDownloadFailure) {
        guard var record = records[youtubeId] else { return }
        let retries = record.hlsRetries ?? 0
        let step = failure.step(afterRetries: retries)
        Log.player.info("video download: HLS failed for \(youtubeId) after \(retries) retries: \(failure.message) → \(String(describing: step))")
        if step == .giveUp {
            fail(youtubeId, message: failure.finalMessage(first: record.firstError, duringFallback: false))
            return
        }
        progress[youtubeId] = nil
        record.firstError = record.firstError ?? failure.message
        record.errorMessage = nil
        record.state = .resolving
        if case .retryHLS(let pause) = step {
            record.hlsRetries = retries + 1
            update(record)
            start(youtubeId, after: pause)
        } else {
            record.triedMuxed = true
            update(record)
            start(youtubeId, muxedOnly: true)
        }
    }

    private func failFallback(_ youtubeId: String, _ failure: VideoDownloadFailure) {
        fail(youtubeId, message: failure.finalMessage(first: records[youtubeId]?.firstError, duringFallback: true))
    }

    // MARK: - Helpers

    private func fail(_ youtubeId: String, message: String) {
        guard var record = records[youtubeId] else { return }
        Log.player.error("video download failed: \(youtubeId): \(message)")
        progress[youtubeId] = nil
        record.state = .failed
        record.errorMessage = message
        update(record)
    }

    private func update(_ record: VideoDownloadRecord) {
        records[record.youtubeId] = record
        VideoDownloadStore.save(record)
    }

    private func cancelTasks(for youtubeId: String) {
        #if os(iOS)
        Task {
            for task in await assetSession.allTasks where task.taskDescription == youtubeId {
                task.cancel()
            }
            for task in await fileSession.allTasks where task.taskDescription == youtubeId {
                task.cancel()
            }
        }
        #endif
    }

    /// After a relaunch: downloads the system kept running report back through the delegate; the rest were lost
    /// with the app (resolving, or killed by the user) and can be retried.
    private func restore() async {
        #if os(iOS)
        guard !didRestore else { return }
        didRestore = true
        let pending = records.values.filter { $0.state == .resolving || $0.state == .downloading }
        guard !pending.isEmpty else { return }
        var running = Set<String>()
        for task in await assetSession.allTasks {
            if let id = task.taskDescription { running.insert(id) }
        }
        for task in await fileSession.allTasks {
            if let id = task.taskDescription { running.insert(id) }
        }
        for record in pending where !running.contains(record.youtubeId) && resolveTasks[record.youtubeId] == nil {
            // finished while the app was away, and the record wasn't updated in time
            if let path = record.relativePath,
               FileManager.default.fileExists(atPath: VideoDownloadStore.absoluteUrl(path).path) {
                continue
            }
            fail(record.youtubeId, message: record.firstError ?? String(localized: "Download interrupted"))
        }
        #endif
    }
}

// MARK: - SponsorBlock

/// The skip segments saved with a download. Never throws: a download must not wait on or fail because of it.
enum VideoDownloadSegments {
    static let categories: [ChapterCategory] = [.sponsor, .selfpromo]

    static func fetch(for youtubeId: String) async -> [VideoDownloadRecord.Segment] {
        var components = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments")
        let names = categories.compactMap(\.apiName).map { "\"\($0)\"" }.joined(separator: ",")
        components?.queryItems = [
            URLQueryItem(name: "videoID", value: youtubeId),
            URLQueryItem(name: "categories", value: "[\(names)]")
        ]
        guard let url = components?.url else { return [] }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            // 404 is SponsorBlock's answer for "no segments"
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let segments = try JSONDecoder().decode([Response].self, from: data)
            return segments.compactMap { segment in
                guard segment.actionType == nil || segment.actionType == "skip",
                      segment.segment.count == 2,
                      segment.segment[1] > segment.segment[0] else { return nil }
                return VideoDownloadRecord.Segment(
                    start: segment.segment[0],
                    end: segment.segment[1],
                    category: segment.category ?? "sponsor"
                )
            }
        } catch {
            Log.chapters.info("SponsorBlock (download) failed for \(youtubeId): \(error.localizedDescription)")
            return []
        }
    }

    private struct Response: Decodable {
        let segment: [Double]
        let actionType: String?
        let category: String?
    }
}

// MARK: - Session delegate

#if os(iOS)
private final class VideoDownloadDelegate: NSObject, AVAssetDownloadDelegate, URLSessionDownloadDelegate, Sendable {
    static let shared = VideoDownloadDelegate()

    /// Where each HLS package was written; moved into the downloads folder once the task completes.
    private let packageLocations = Mutex<[String: URL]>([:])
    /// Why a finished 360p file wasn't kept; the task itself completes without an error then.
    private let fileFailures = Mutex<[String: VideoDownloadFailure]>([:])

    // HLS

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let youtubeId = assetDownloadTask.taskDescription else { return }
        packageLocations.withLock { $0[youtubeId] = location }
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        guard let youtubeId = assetDownloadTask.taskDescription else { return }
        let expected = timeRangeExpectedToLoad.duration.seconds
        guard expected.isFinite, expected > 0 else { return }
        let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        let fraction = loaded / expected
        Task { @MainActor in
            VideoDownloadManager.shared.didWrite(youtubeId, fraction: fraction)
        }
    }

    // Muxed file

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let youtubeId = downloadTask.taskDescription,
              let destination = VideoDownloadStore.muxedFileUrl(youtubeId) else { return }
        guard downloadTask.response?.isSuccessfulHttp != false else {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            Log.player.info("video download rejected: \(youtubeId), HTTP \(status)")
            fileFailures.withLock { $0[youtubeId] = .http(status) }
            return
        }
        // the temporary file is gone once this returns
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            Log.player.error("video download failed to store: \(error.localizedDescription)")
            let failure = VideoDownloadFailure(error)
            fileFailures.withLock { $0[youtubeId] = failure == .diskFull ? .diskFull : .notSaved }
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let youtubeId = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            VideoDownloadManager.shared.didWrite(youtubeId, fraction: fraction)
        }
    }

    // Both

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let youtubeId = task.taskDescription else { return }
        var stored: URL?
        let fileFailure = fileFailures.withLock { $0.removeValue(forKey: youtubeId) }
        if task is AVAssetDownloadTask {
            let location = packageLocations.withLock { $0.removeValue(forKey: youtubeId) }
            if error == nil, let location {
                stored = Self.movePackage(location, youtubeId: youtubeId)
            } else if let location {
                try? FileManager.default.removeItem(at: location)
            }
        } else if error == nil, fileFailure == nil, task.response?.isSuccessfulHttp != false,
                  let file = VideoDownloadStore.muxedFileUrl(youtubeId),
                  FileManager.default.fileExists(atPath: file.path) {
            stored = file
        }
        let failure: Error? = stored == nil ? (error ?? fileFailure ?? VideoDownloadFailure.notSaved) : nil
        Task { @MainActor in
            VideoDownloadManager.shared.didFinish(youtubeId, storedAt: stored, error: failure)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier
        Task { @MainActor in
            VideoDownloadManager.shared.didFinishBackgroundEvents(identifier)
        }
    }

    /// Into the downloads folder; left where the system put it when that fails, which still plays.
    private static func movePackage(_ location: URL, youtubeId: String) -> URL? {
        guard FileManager.default.fileExists(atPath: location.path) else { return nil }
        guard let destination = VideoDownloadStore.packageUrl(youtubeId) else { return location }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            return destination
        } catch {
            Log.player.error("video download: package not moved: \(error.localizedDescription)")
            return location
        }
    }
}
#endif
