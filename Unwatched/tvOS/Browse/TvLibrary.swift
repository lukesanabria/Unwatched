//
//  TvLibrary.swift
//  UnwatchedTV
//

import SwiftData
import SwiftUI
import UnwatchedShared

/// A channel as the TV's browse screens pass it around: from search, from a video, or from a
/// subscription.
struct TvChannel: Hashable, Identifiable {
    let id: String
    var title: String
    var thumbnailUrl: URL?
}

/// What the browse screens (search, channel pages, the subscriptions feed) change in the store.
/// Everything here works on the local store alone, without iCloud.
@MainActor
enum TvLibrary {
    /// The stored video for a search or feed result, created when there isn't one yet. Playing a
    /// result needs one: the player saves the watch position on it.
    static func video(for sendable: SendableVideo, in context: ModelContext) -> Video {
        if let existing = existingVideo(sendable.youtubeId, in: context) {
            return existing
        }
        let video = sendable.createVideo()
        context.insert(video)
        if let channelId = sendable.youtubeChannelId,
           let subscription = subscription(channelId: channelId, in: context) {
            video.subscription = subscription
        }
        try? context.save()
        return video
    }

    /// Adds the video to the bottom of the queue, or leaves it where it is if it's already queued.
    static func addToQueue(_ sendable: SendableVideo, in context: ModelContext) {
        let video = video(for: sendable, in: context)
        guard video.queueEntry == nil else { return }
        QueueInsertionService.insertQueueEntries(at: -1, videos: [video], modelContext: context)
        try? context.save()
    }

    static func isQueued(_ youtubeId: String, in context: ModelContext) -> Bool {
        existingVideo(youtubeId, in: context)?.queueEntry != nil
    }

    // MARK: - Subscriptions

    /// Subscribes to a channel through its RSS feed, or brings back an archived subscription.
    static func subscribe(to channel: TvChannel, in context: ModelContext) async throws {
        if restore(channel.id, in: context) { return }

        let feedUrl = try YoutubeUrlParser.getFeedUrl(fromChannelId: channel.id)
        let sendable = try await VideoCrawler.loadSubscriptionFromRSS(feedUrl: feedUrl)
        // The feed took a while: it may have been subscribed to in the meantime.
        if restore(channel.id, in: context) { return }

        let subscription = sendable.createSubscription()
        if subscription.youtubeChannelId == nil {
            subscription.youtubeChannelId = channel.id
        }
        if subscription.thumbnailUrl == nil {
            subscription.thumbnailUrl = channel.thumbnailUrl
        }
        context.insert(subscription)
        try context.save()
    }

    /// Archives rather than deletes, like the iOS app: the channel's videos keep their channel.
    static func unsubscribe(from channelId: String, in context: ModelContext) {
        guard let subscription = subscription(channelId: channelId, in: context) else { return }
        subscription.isArchived = true
        try? context.save()
    }

    static func subscription(channelId: String, in context: ModelContext) -> Subscription? {
        var fetch = FetchDescriptor<Subscription>(predicate: #Predicate {
            $0.youtubeChannelId == channelId
        })
        fetch.fetchLimit = 1
        return try? context.fetch(fetch).first
    }

    private static func restore(_ channelId: String, in context: ModelContext) -> Bool {
        guard let existing = subscription(channelId: channelId, in: context) else { return false }
        if existing.isArchived {
            existing.isArchived = false
            existing.subscribedDate = .now
            try? context.save()
        }
        return true
    }

    private static func existingVideo(_ youtubeId: String, in context: ModelContext) -> Video? {
        var fetch = FetchDescriptor<Video>(predicate: #Predicate { $0.youtubeId == youtubeId })
        fetch.fetchLimit = 1
        return try? context.fetch(fetch).first
    }
}

extension SendableVideo {
    /// A search or channel-page result, in the shape the store and the grid items take.
    static func from(_ video: ITVideo) -> SendableVideo {
        let channelTitle = video.channelTitle.isEmpty ? nil : video.channelTitle
        return SendableVideo(
            youtubeId: video.id,
            title: video.title,
            url: YoutubeUrlParser.watchUrl(youtubeId: video.id),
            thumbnailUrl: video.thumbnailURL
                ?? URL(string: "https://i.ytimg.com/vi/\(video.id)/hqdefault.jpg"),
            youtubeChannelId: video.channelId,
            feedTitle: channelTitle,
            duration: video.duration,
            publishedDate: video.publishedAt,
            isYtShort: video.isShort,
            isNew: false
        )
    }

    var channel: TvChannel? {
        guard let youtubeChannelId else { return nil }
        return TvChannel(id: youtubeChannelId, title: feedTitle ?? "")
    }
}

/// Opens a video in the YouTube app: the escape hatch for videos the in-app player can't play.
@MainActor
enum TvYouTubeApp {
    static func open(_ youtubeId: String?) async -> Bool {
        guard let youtubeId, let url = URL(string: "youtube://watch/\(youtubeId)") else { return false }
        return await withCheckedContinuation { continuation in
            UIApplication.shared.open(url, options: [:]) { continuation.resume(returning: $0) }
        }
    }
}
