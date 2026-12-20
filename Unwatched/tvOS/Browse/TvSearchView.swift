//
//  TvSearchView.swift
//  UnwatchedTV
//

import SwiftUI
import UnwatchedShared

/// YouTube search. `searchable` brings the system search screen: on-screen keyboard, dictation
/// from the remote's microphone, and typing from a paired iPhone.
struct TvSearchView: View {
    @State private var query = ""
    @State private var results: Results?
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var playing: SendableVideo?
    @State private var path = NavigationPath()

    private static let api = InnerTubeAPI()

    struct Results {
        var channels: [YoutubeChannelSearchResult]
        var videos: [SendableVideo]
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    content
                }
                .frame(maxWidth: .infinity)
            }
            .searchable(text: $query, prompt: Text("searchPrompt"))
            .onSubmit(of: .search) {
                Task { await search() }
            }
            .task(id: query) {
                // Search as you type, once typing pauses: dictation and the iPhone keyboard
                // deliver the whole query at once, the on-screen keyboard letter by letter.
                guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
                    results = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                await search()
            }
            .navigationDestination(for: TvChannel.self) { channel in
                TvChannelView(channel: channel)
            }
        }
        .playsInApp($playing)
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage {
            ContentUnavailableView(
                "searchFailed",
                systemImage: Const.errorSF,
                description: Text(errorMessage)
            )
        } else if let results {
            if results.channels.isEmpty && results.videos.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            if !results.channels.isEmpty {
                channelRow(results.channels)
            }
            TvVideoGrid(
                videos: results.videos,
                play: { playing = $0 },
                openChannel: { path.append($0) }
            )
        } else if isSearching {
            ProgressView()
                .frame(maxWidth: .infinity)
        }
    }

    private func channelRow(_ channels: [YoutubeChannelSearchResult]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 40) {
                ForEach(channels) { result in
                    let channel = TvChannel(
                        id: result.channelId,
                        title: result.title,
                        thumbnailUrl: result.thumbnailUrl
                    )
                    NavigationLink(value: channel) {
                        TvChannelLabel(channel: channel, detail: result.subscriberCount)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
    }

    private func search() async {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            async let page = Self.api.search(query: query)
            // Channels are a bonus: a failure there shouldn't hide the videos.
            async let channels = try? Self.api.searchChannels(query: query)
            let videos = try await page.videos
                .filter { !$0.isShort && !$0.isUpcoming }
                .map(SendableVideo.from)
            let found = await channels ?? []
            guard query == self.query.trimmingCharacters(in: .whitespaces) else { return }
            results = Results(channels: Array(found.prefix(10)), videos: videos)
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

/// A channel's avatar and name, for rows of channels.
struct TvChannelLabel: View {
    let channel: TvChannel
    var detail: String?

    var body: some View {
        VStack(spacing: 12) {
            AsyncImage(url: channel.thumbnailUrl) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            }
            .frame(width: 160, height: 160)
            .clipShape(Circle())

            Text(channel.title)
                .font(.caption)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 220)
    }
}
