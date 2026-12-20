//
//  TvChannelView.swift
//  UnwatchedTV
//

import SwiftData
import SwiftUI
import UnwatchedShared

/// A channel's latest uploads, with a button to subscribe to it.
struct TvChannelView: View {
    @Environment(\.modelContext) private var modelContext
    let channel: TvChannel

    @Query private var subscriptions: [Subscription]
    @State private var videos: [SendableVideo]?
    @State private var errorMessage: String?
    @State private var isChangingSubscription = false
    @State private var subscribeError: String?
    @State private var playing: SendableVideo?

    private static let api = InnerTubeAPI()

    init(channel: TvChannel) {
        self.channel = channel
        let channelId = channel.id
        _subscriptions = Query(filter: #Predicate<Subscription> {
            $0.youtubeChannelId == channelId && !$0.isArchived
        })
    }

    private var isSubscribed: Bool { !subscriptions.isEmpty }

    var body: some View {
        ScrollView {
            VStack(spacing: 40) {
                header
                if let videos {
                    TvVideoGrid(
                        videos: videos,
                        showsChannel: false,
                        play: { playing = $0 },
                        openChannel: { _ in }
                    )
                } else if let errorMessage {
                    ContentUnavailableView(
                        "loadFailed",
                        systemImage: Const.errorSF,
                        description: Text(errorMessage)
                    )
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
        }
        .task(id: channel.id) {
            await load()
        }
        .playsInApp($playing)
    }

    private var header: some View {
        HStack(spacing: 40) {
            TvChannelLabel(channel: TvChannel(
                id: channel.id,
                title: title,
                thumbnailUrl: channel.thumbnailUrl ?? subscriptions.first?.thumbnailUrl
            ))
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    Task { await toggleSubscription() }
                } label: {
                    Label(
                        isSubscribed ? LocalizedStringKey("unsubscribe") : LocalizedStringKey("subscribe"),
                        systemImage: isSubscribed ? "person.crop.circle.badge.checkmark" : "plus"
                    )
                }
                .disabled(isChangingSubscription)
                if let subscribeError {
                    Text(subscribeError)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 60)
    }

    private var title: String {
        if !channel.title.isEmpty { return channel.title }
        return subscriptions.first?.title
            ?? videos?.first?.feedTitle
            ?? ""
    }

    private func load() async {
        do {
            let page = try await Self.api.fetchChannelVideos(channelId: channel.id)
            videos = page.videos
                .filter { !$0.isShort && !$0.isUpcoming }
                .map {
                    var video = SendableVideo.from($0)
                    // Channel pages leave the channel out of each video; the store wants it.
                    video.youtubeChannelId = video.youtubeChannelId ?? channel.id
                    video.feedTitle = video.feedTitle ?? (channel.title.isEmpty ? nil : channel.title)
                    return video
                }
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func toggleSubscription() async {
        isChangingSubscription = true
        defer { isChangingSubscription = false }
        subscribeError = nil
        if isSubscribed {
            TvLibrary.unsubscribe(from: channel.id, in: modelContext)
            return
        }
        do {
            var channel = channel
            channel.title = title
            try await TvLibrary.subscribe(to: channel, in: modelContext)
        } catch {
            subscribeError = error.localizedDescription
        }
    }
}
