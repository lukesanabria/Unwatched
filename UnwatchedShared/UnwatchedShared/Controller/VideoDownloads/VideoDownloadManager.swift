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
/// One refused segment ends an HLS download, so it's resumed from the partial package, or started again with a fresh
/// link, before falling back (`VideoDownloadRecovery` decides). What still fails is kept with the record, with the reason, and can be retried.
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
    /// The system's number for each video's HLS task, unknown after a relaunch: what a cancelled one still reports
    /// isn't about the download started since.
    @ObservationIgnored private var hlsTasks: [String: Int] = [:]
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
        VideoDownloadStore.removePartial(record.partialPath)
        record.resetRecovery()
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
        hlsTasks[youtubeId] = nil
        VideoDownloadStore.remove(youtubeId, relativePath: record?.relativePath)
        VideoDownloadStore.removePartial(record?.partialPath)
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
                handleHLSFailure(youtubeId, error, hasSession: hasSession)
                return
            }
            let fetched = await segments
            await startHLS(youtubeId, from: AVURLAsset(url: master, options: Self.assetOptions)) { record in
                record.linkExpires = VideoDownloadRecord.expiry(of: master)
                record.segments = fetched
            }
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
            failFallback(youtubeId, error)
        }
        #endif
    }

    /// Carries on with the partial package: the system fetches only the segments it lacks, with the link it has.
    private func resume(_ youtubeId: String, after pause: Double) {
        #if os(iOS)
        resolveTasks[youtubeId]?.cancel()
        resolveTasks[youtubeId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled, let self, let path = records[youtubeId]?.partialPath else { return }
            let asset = AVURLAsset(url: VideoDownloadStore.absoluteUrl(path), options: Self.assetOptions)
            do {
                // without the tracks, the rest would be saved in the device's language
                _ = try await asset.loadMediaSelectionGroup(for: .audible)
            } catch {
                guard !Task.isCancelled else { return }
                handleHLSFailure(youtubeId, error)
                return
            }
            await startHLS(youtubeId, from: asset)
        }
        #endif
    }

    #if os(iOS)
    private static let assetOptions: [String: Any] = [
        "AVURLAssetHTTPHeaderFieldsKey": [
            "User-Agent": InnerTubeClients.VisionOS.userAgent,
            "Origin": "https://www.youtube.com",
            "Referer": "https://www.youtube.com/"
        ]
    ]

    private func startHLS(
        _ youtubeId: String,
        from asset: AVURLAsset,
        prepare: (inout VideoDownloadRecord) -> Void = { _ in }
    ) async {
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
        hlsTasks[youtubeId] = task.taskIdentifier
        prepare(&record)
        record.state = .downloading
        record.kind = .hls
        update(record)
        task.resume()
        Log.player.info("video download started (HLS): \(youtubeId), resume \(record.resumes ?? 0)")
    }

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
        let error = error ?? VideoDownloadProblem.fileMissing.error()
        let failure = VideoDownloadFailure(error)
        if failure == .cancelled {
            // already failed: reported late after a relaunch, and the package is still to be removed
            if record.state == .downloading || record.state == .failed {
                fail(youtubeId, text: record.errorMessage ?? text(failure.message, for: record, error))
            }
            return
        }
        Log.player.info("video download: \(record.kind?.rawValue ?? "?") failed for \(youtubeId): \(error as NSError)")
        if record.kind == .hls, !record.triedMuxed {
            handleHLSFailure(youtubeId, error)
        } else {
            failFallback(youtubeId, error)
        }
    }

    #if os(iOS)
    /// Noted as soon as it's known, so the package can be found again after the app was killed.
    fileprivate func didLocatePackage(_ youtubeId: String, task: Int, at url: URL) {
        guard isCurrent(task, for: youtubeId),
              var record = records[youtubeId], record.state == .downloading, record.kind == .hls else { return }
        let path = VideoDownloadStore.relativePath(of: url)
        guard record.partialPath != path else { return }
        record.partialPath = path
        update(record)
    }

    /// - Parameter package: where the system wrote it, `nil` if it didn't say again after a relaunch.
    fileprivate func didFinishHLS(_ youtubeId: String, task: Int, package: URL?, error: Error?) {
        let reported = package.map { VideoDownloadStore.relativePath(of: $0) }
        guard isCurrent(task, for: youtubeId), var record = records[youtubeId],
              error == nil || record.state == .downloading || record.state == .failed else {
            // deleted while running, or a cancelled task of a download that was started again since
            if let reported, records[youtubeId]?.owns(package: reported) != true {
                VideoDownloadStore.removePartial(reported)
            }
            return
        }
        hlsTasks[youtubeId] = nil
        if let reported {
            if !record.owns(package: reported) {
                VideoDownloadStore.removePartial(record.partialPath)
            }
            record.partialPath = reported
        }
        do {
            if let error { throw error }
            let locations = [record.partialPath.map(VideoDownloadStore.absoluteUrl), package].compactMap { $0 }
            let stored = try VideoDownloadStore.movePackage(from: locations, youtubeId: youtubeId)
            record.resetRecovery()
            update(record)
            didFinish(youtubeId, storedAt: stored, error: nil)
        } catch {
            update(record)
            didFinish(youtubeId, storedAt: nil, error: error)
        }
    }

    private func isCurrent(_ task: Int, for youtubeId: String) -> Bool {
        hlsTasks[youtubeId].map { $0 == task } ?? true
    }
    #endif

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

    /// Resolving or downloading HLS failed: resume, a fresh link, the 360p file, or giving up.
    private func handleHLSFailure(_ youtubeId: String, _ error: any Error, hasSession: Bool = true) {
        guard var record = records[youtubeId] else { return }
        let failure = VideoDownloadFailure(error, hasSession: hasSession)
        let code = VideoDownloadErrorCode.describe(error)
        let saved = record.partialPath.map { VideoDownloadStore.savedSegments(in: VideoDownloadStore.absoluteUrl($0)) }
        let step = record.nextStep(after: failure, savedSegments: saved ?? 0)
        Log.player.info("""
        video download: HLS failed for \(youtubeId) with \(saved ?? 0) segments saved: \(code) → \(String(describing: step))
        """)
        if step == .giveUp {
            let message = failure.finalMessage(first: record.firstError, duringFallback: false)
            fail(youtubeId, text: text(message, for: record, error))
            return
        }
        progress[youtubeId] = nil
        if record.firstError == nil {
            record.firstError = failure.message
            record.firstCode = code
        }
        record.errorMessage = nil
        record.state = .resolving
        if case .resume(let pause) = step {
            update(record)
            resume(youtubeId, after: pause)
            return
        }
        VideoDownloadStore.removePartial(record.partialPath)
        record.partialPath = nil
        if case .retryHLS(let pause) = step {
            update(record)
            start(youtubeId, after: pause)
        } else {
            record.triedMuxed = true
            update(record)
            start(youtubeId, muxedOnly: true)
        }
    }

    private func failFallback(_ youtubeId: String, _ error: any Error) {
        guard let record = records[youtubeId] else { return }
        let message = VideoDownloadFailure(error).finalMessage(first: record.firstError, duringFallback: true)
        fail(youtubeId, text: text(message, for: record, error))
    }

    /// The reason, and below it the codes of the first and the last error.
    private func text(_ message: String, for record: VideoDownloadRecord, _ error: any Error) -> String {
        VideoDownloadErrorCode.text(message, codes: [record.firstCode, VideoDownloadErrorCode.describe(error)])
    }

    // MARK: - Helpers

    private func fail(_ youtubeId: String, text: String) {
        guard var record = records[youtubeId] else { return }
        Log.player.error("video download failed: \(youtubeId): \(text)")
        progress[youtubeId] = nil
        VideoDownloadStore.removePartial(record.partialPath)
        record.partialPath = nil
        record.state = .failed
        record.errorMessage = text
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

    /// After a relaunch: downloads the system kept running report back through the delegate, and one that was waiting
    /// to be resumed is. The rest were lost with the app (resolving, or killed by the user) and can be retried.
    private func restore() async {
        #if os(iOS)
        guard !didRestore else { return }
        didRestore = true
        guard !unfinished.isEmpty else {
            await removeUnreferencedPackages()
            return
        }
        let pending = unfinished
        var running = Set<String>()
        for task in await assetSession.allTasks {
            if let id = task.taskDescription { running.insert(id) }
        }
        for task in await fileSession.allTasks {
            if let id = task.taskDescription { running.insert(id) }
        }
        // what ended while the app was away is reported about now, and failing it first would delete its package
        try? await Task.sleep(for: .seconds(2))
        for record in pending where !running.contains(record.youtubeId) && resolveTasks[record.youtubeId] == nil {
            guard let current = records[record.youtubeId], current.state == record.state else { continue }
            // finished while the app was away, and the record wasn't updated in time
            if let path = current.relativePath,
               FileManager.default.fileExists(atPath: VideoDownloadStore.absoluteUrl(path).path) {
                continue
            }
            if current.state == .resolving, current.partialPath != nil {
                resume(current.youtubeId, after: 0)
                continue
            }
            let message = current.firstError ?? String(localized: "Download interrupted")
            fail(current.youtubeId, text: text(message, for: current, VideoDownloadProblem.interrupted.error()))
        }
        #endif
    }

    private var unfinished: [VideoDownloadRecord] {
        records.values.filter { $0.state == .resolving || $0.state == .downloading }
    }

    #if os(iOS)
    /// Packages left behind by a crash, or by a delete the system hadn't caught up with. Only while nothing is
    /// downloading, since a package just started isn't in its record yet.
    private func removeUnreferencedPackages() async {
        guard VideoDownloadStore.loadRecords(in: VideoDownloadStore.directory).complete,
              !VideoDownloadStore.unreferencedPackages(records: records.values).isEmpty,
              await assetSession.allTasks.isEmpty,
              unfinished.isEmpty else { return }
        for package in VideoDownloadStore.unreferencedPackages(records: records.values) {
            Log.player.info("video download: removing leftover \(package.lastPathComponent)")
            try? FileManager.default.removeItem(at: package)
        }
    }
    #endif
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

    /// Where each HLS task writes its package; moved into the downloads folder once the task completes. By task, since
    /// a cancelled one can still report after the same video was started again.
    private let packageLocations = Mutex<[Int: URL]>([:])
    /// Why a finished 360p file wasn't kept; the task itself completes without an error then.
    private let fileFailures = Mutex<[String: any Error]>([:])

    // HLS

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        guard let youtubeId = assetDownloadTask.taskDescription else { return }
        let task = assetDownloadTask.taskIdentifier
        packageLocations.withLock { $0[task] = location }
        Task { @MainActor in
            VideoDownloadManager.shared.didLocatePackage(youtubeId, task: task, at: location)
        }
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        packageLocations.withLock { $0[assetDownloadTask.taskIdentifier] = location }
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
            fileFailures.withLock { $0[youtubeId] = VideoDownloadFailure.http(status) }
            return
        }
        // the temporary file is gone once this returns
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            Log.player.error("video download failed to store: \(error.localizedDescription)")
            fileFailures.withLock { $0[youtubeId] = VideoDownloadProblem.fileNotMoved.error(because: error) }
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
        if task is AVAssetDownloadTask {
            let id = task.taskIdentifier
            let package = packageLocations.withLock { $0.removeValue(forKey: id) }
            Task { @MainActor in
                VideoDownloadManager.shared.didFinishHLS(youtubeId, task: id, package: package, error: error)
            }
            return
        }
        var stored: URL?
        let fileFailure = fileFailures.withLock { $0.removeValue(forKey: youtubeId) }
        if error == nil, fileFailure == nil, task.response?.isSuccessfulHttp != false,
           let file = VideoDownloadStore.muxedFileUrl(youtubeId),
           FileManager.default.fileExists(atPath: file.path) {
            stored = file
        }
        let failure: Error? = stored == nil ? (error ?? fileFailure ?? VideoDownloadProblem.fileMissing.error()) : nil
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
}
#endif
