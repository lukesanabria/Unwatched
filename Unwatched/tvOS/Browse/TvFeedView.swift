//
//  TvFeedView.swift
//  UnwatchedTV
//

import SwiftData
import SwiftUI
import UnwatchedShared

/// The newest videos of every subscribed channel, straight from their RSS feeds, plus a row of
/// the channels themselves. Loaded when the tab opens; nothing here is stored until a video is
/// played or queued.
struct TvFeedView: View {
    @Query(
        filter: #Predicate<Subscription> { !$0.isArchived && !$0.isPodcast },
        sort: \Subscription.title
    )
    private var subscriptions: [Subscription]

    @State private var videos: [SendableVideo]?
    @State private var failedCount = 0
    @State private var playing: SendableVideo?
    @State private var path = NavigationPath()

    /// Enough to scroll through a few days of a typical list of channels.
    private static let limit = 200

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    if subscriptions.isEmpty {
                        ContentUnavailableView(
                            "noSubscriptions",
                            systemImage: "person.2",
                            description: Text("noSubscriptionsDescription")
                        )
                    } else {
                        channelRow
                        feed
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .navigationDestination(for: TvChannel.self) { channel in
                TvChannelView(channel: channel)
            }
            .task(id: feedKey) {
                await load()
            }
        }
        .playsInApp($playing)
    }

    @ViewBuilder
    private var feed: some View {
        if let videos {
            if failedCount > 0 {
                Text("feedPartiallyFailed \(failedCount)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 60)
            }
            TvVideoGrid(
                videos: videos,
                play: { playing = $0 },
                openChannel: { path.append($0) }
            )
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
        }
    }

    private var channelRow: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 40) {
                ForEach(channels) { channel in
                    NavigationLink(value: channel) {
                        TvChannelLabel(channel: channel)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
    }

    private var channels: [TvChannel] {
        subscriptions.compactMap { subscription in
            guard let channelId = subscription.youtubeChannelId else { return nil }
            return TvChannel(id: channelId, title: subscription.title, thumbnailUrl: subscription.thumbnailUrl)
        }
    }

    /// Reloads when a channel is added or removed.
    private var feedKey: [String] {
        subscriptions.compactMap(\.link?.absoluteString)
    }

    private func load() async {
        let feeds = subscriptions.compactMap { subscription -> (URL, String)? in
            guard let link = subscription.link else { return nil }
            return (link, subscription.title)
        }
        var all = [SendableVideo]()
        var failed = 0
        await withTaskGroup(of: [SendableVideo]?.self) { group in
            for (url, title) in feeds {
                group.addTask {
                    guard var videos = try? await VideoCrawler.loadVideosFromRSS(url: url) else {
                        return nil
                    }
                    for index in videos.indices where videos[index].feedTitle == nil {
                        videos[index].feedTitle = title
                    }
                    return videos
                }
            }
            for await result in group {
                if let result {
                    all.append(contentsOf: result)
                } else {
                    failed += 1
                }
            }
        }
        guard !Task.isCancelled else { return }
        videos = Array(
            all
                .filter { !$0.isShortVideo }
                .sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
                .prefix(Self.limit)
        )
        failedCount = failed
    }
}

private extension SendableVideo {
    /// RSS entries don't say whether they're Shorts, but their link does.
    var isShortVideo: Bool {
        isYtShort == true || url?.path().contains("/shorts/") == true
    }
}
