//
//  VideoDownloadStore.swift
//  UnwatchedShared
//

import Foundation
import OSLog

/// A video the viewer chose to keep for offline viewing, written next to the download as JSON.
///
/// Downloads are local to the device on purpose: nothing here is in SwiftData, so nothing syncs over iCloud, and
/// the folder is excluded from backups.
public struct VideoDownloadRecord: Codable, Sendable, Identifiable, Equatable {
    public enum State: String, Codable, Sendable {
        /// Asking YouTube for a stream; stream URLs expire after a few hours, so this runs right away.
        case resolving
        case downloading
        case finished
        case failed
    }

    public enum Kind: String, Codable, Sendable {
        /// The VISIONOS client's HLS, H.264 up to 1080p, saved by `AVAssetDownloadURLSession` as a `.movpkg`.
        case hls
        /// The 360p muxed MP4 the app clients still serve, saved by `URLSession`.
        case muxed
    }

    /// A SponsorBlock segment saved with the download, skipped during offline playback.
    public struct Segment: Codable, Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var category: String
    }

    public var id: String { youtubeId }
    public var youtubeId: String
    public var title: String
    public var channelTitle: String?
    public var thumbnailUrl: URL?
    public var duration: Double?
    public var createdAt: Date
    public var state: State
    public var kind: Kind?
    /// Whether the muxed fallback was already tried, so a failing one doesn't loop.
    public var triedMuxed: Bool
    /// The download's path relative to the home directory: the container's absolute path changes between launches.
    public var relativePath: String?
    public var errorMessage: String?
    /// How often HLS was started again after failing. Kept here because a background download can outlive the app.
    public var hlsRetries: Int?
    /// What went wrong with HLS first, shown instead of the fallback's own error.
    public var firstError: String?
    public var byteSize: Int64?
    public var segments: [Segment]
}

public enum VideoDownloadStore {
    /// `nil` where downloads aren't offered.
    public static let directory: URL? = {
        #if os(iOS)
        guard var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        url.append(path: "VideoDownloads", directoryHint: .isDirectory)
        if (try? url.checkResourceIsReachable()) == true {
            return url
        }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch {
            Log.player.error("video downloads unavailable: \(error.localizedDescription)")
            return nil
        }
        return url
        #else
        return nil
        #endif
    }()

    static let homeDirectory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)

    static func recordUrl(_ youtubeId: String) -> URL? {
        directory?.appending(path: youtubeId + ".json")
    }

    static func muxedFileUrl(_ youtubeId: String) -> URL? {
        directory?.appending(path: youtubeId + ".mp4")
    }

    static func packageUrl(_ youtubeId: String) -> URL? {
        directory?.appending(path: youtubeId + ".movpkg", directoryHint: .isDirectory)
    }

    static func relativePath(of url: URL) -> String {
        let home = homeDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(home) else { return path }
        return String(path.dropFirst(home.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func absoluteUrl(_ relativePath: String) -> URL {
        if relativePath.hasPrefix("/") {
            return URL(fileURLWithPath: relativePath)
        }
        return homeDirectory.appending(path: relativePath)
    }

    static func loadRecords() -> [String: VideoDownloadRecord] {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [:] }
        let decoder = JSONDecoder()
        var records = [String: VideoDownloadRecord]()
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let record = try? decoder.decode(VideoDownloadRecord.self, from: data) else { continue }
            records[record.youtubeId] = record
        }
        return records
    }

    static func save(_ record: VideoDownloadRecord) {
        guard let url = recordUrl(record.youtubeId) else { return }
        do {
            let data = try JSONEncoder().encode(record)
            try data.write(to: url, options: .atomic)
        } catch {
            Log.player.error("video download record not saved: \(error.localizedDescription)")
        }
    }

    /// Removes the record and every file that belongs to it.
    static func remove(_ youtubeId: String, relativePath: String?) {
        let fileManager = FileManager.default
        if let relativePath {
            try? fileManager.removeItem(at: absoluteUrl(relativePath))
        }
        for url in [recordUrl(youtubeId), muxedFileUrl(youtubeId), packageUrl(youtubeId)].compactMap({ $0 }) {
            try? fileManager.removeItem(at: url)
        }
    }

    /// The finished download's file, if it's still there.
    public static func playableUrl(for youtubeId: String) -> URL? {
        guard directory != nil,
              let url = recordUrl(youtubeId),
              let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(VideoDownloadRecord.self, from: data),
              record.state == .finished,
              let relativePath = record.relativePath else {
            return nil
        }
        let file = absoluteUrl(relativePath)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Bytes on disk, counting every file inside a `.movpkg` folder.
    static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isDirectoryKey]
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        guard isDirectory.boolValue else {
            let values = try? url.resourceValues(forKeys: Set(keys))
            return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true { continue }
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}
