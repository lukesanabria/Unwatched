//
//  VideoDownloadViews.swift
//  UnwatchedShared
//

import SwiftUI

/// Download, cancel or delete the offline copy of a video, for its menus. Hidden where downloads aren't offered and
/// for podcast episodes, which have their own downloads.
public struct VideoDownloadMenuButton: View {
    let video: VideoData
    /// Starts the download; the app also puts the video in the queue. Defaults to only downloading.
    let startDownload: (() -> Void)?

    public init(video: VideoData, startDownload: (() -> Void)? = nil) {
        self.video = video
        self.startDownload = startDownload
    }

    public var body: some View {
        let manager = VideoDownloadManager.shared
        if VideoDownloadManager.isSupported, !video.isPodcast {
            let youtubeId = video.youtubeId
            switch manager.record(for: youtubeId)?.state {
            case nil:
                Button("Download", systemImage: "arrow.down.circle") {
                    if let startDownload {
                        startDownload()
                    } else {
                        manager.download(video)
                    }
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

/// Marks a video that's downloaded for offline viewing, or shows the download running, on its thumbnail: a white
/// arrow on a dark badge once it's on the device, a filling ring while it downloads, a warning when it failed.
public struct VideoDownloadIndicator: View {
    let video: VideoData
    let radius: CGFloat
    let padding: CGFloat

    @ScaledMetric private var iconSize = 13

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
                    Image(systemName: "arrow.down.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                case .resolving:
                    Image(systemName: "arrow.down.circle.dotted")
                        .symbolEffect(.pulse, options: .repeating)
                case .downloading:
                    DownloadRing(fraction: manager.progress[video.youtubeId] ?? 0)
                        .frame(width: iconSize, height: iconSize)
                }
            }
            .font(.system(size: iconSize))
            .fontWeight(.bold)
            .foregroundStyle(.white)
            .padding(padding)
            .background(.black.opacity(0.7))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityValue(Text(accessibilityText(record.state)))
        }
    }

    private func accessibilityText(_ state: VideoDownloadRecord.State) -> String {
        switch state {
        case .finished: String(localized: "Downloaded")
        case .failed: String(localized: "Download failed")
        case .resolving, .downloading: String(localized: "Downloading")
        }
    }
}

/// A ring that fills as the download goes.
private struct DownloadRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(0.3), lineWidth: 2)
            Circle()
                .trim(from: 0, to: max(0.03, min(fraction, 1)))
                .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: fraction)
        }
    }
}
