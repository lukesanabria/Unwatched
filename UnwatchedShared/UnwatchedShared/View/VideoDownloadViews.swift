//
//  VideoDownloadViews.swift
//  UnwatchedShared
//

import SwiftUI

/// Download, cancel or delete the offline copy of a video, for its menus. Hidden where downloads aren't offered and
/// for podcast episodes, which have their own downloads.
public struct VideoDownloadMenuButton: View {
    let video: VideoData

    public init(video: VideoData) {
        self.video = video
    }

    public var body: some View {
        let manager = VideoDownloadManager.shared
        if VideoDownloadManager.isSupported, !video.isPodcast {
            let youtubeId = video.youtubeId
            switch manager.record(for: youtubeId)?.state {
            case nil:
                Button("Download", systemImage: "arrow.down.circle") {
                    manager.download(video)
                }
            case .failed:
                Button("Retry Download", systemImage: "arrow.clockwise.circle") {
                    manager.retry(youtubeId)
                }
            case .resolving, .downloading:
                Button(role: .destructive) {
                    manager.delete(youtubeId)
                } label: {
                    if let fraction = manager.progress[youtubeId] {
                        Label("Cancel Download (\(Int(fraction * 100))%)", systemImage: "xmark.circle")
                    } else {
                        Label("Cancel Download", systemImage: "xmark.circle")
                    }
                }
            case .finished:
                Button(role: .destructive) {
                    manager.delete(youtubeId)
                } label: {
                    Label("Delete Download", systemImage: "trash.circle")
                }
            }
        }
    }
}

/// Marks a video that's downloaded for offline viewing, or shows the download running, on its thumbnail.
public struct VideoDownloadIndicator: View {
    let video: VideoData
    let radius: CGFloat
    let padding: CGFloat

    @ScaledMetric private var iconSize = 10

    public init(video: VideoData, radius: CGFloat, padding: CGFloat) {
        self.video = video
        self.radius = radius
        self.padding = padding
    }

    public var body: some View {
        let manager = VideoDownloadManager.shared
        if VideoDownloadManager.isSupported, !video.isPodcast, let record = manager.record(for: video.youtubeId) {
            Group {
                switch record.state {
                case .finished:
                    Image(systemName: Const.downloadedSF)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                case .resolving, .downloading:
                    Image(systemName: "arrow.down.circle.dotted")
                        .symbolEffect(.pulse, options: .repeating)
                }
            }
            .font(.system(size: iconSize))
            .fontWeight(.heavy)
            .padding(padding)
            .foregroundStyle(.primary.opacity(0.9))
            .background(.thinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityValue(Text(record.state == .finished ? "Downloaded" : "Downloading"))
        }
    }
}
