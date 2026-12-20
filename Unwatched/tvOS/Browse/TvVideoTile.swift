//
//  TvVideoTile.swift
//  UnwatchedTV
//

import SwiftData
import SwiftUI
import UnwatchedShared

/// A search, channel or feed result. Selecting it plays it; holding select offers to queue it or
/// open its channel.
struct TvVideoTile: View {
    @Environment(\.modelContext) private var modelContext
    let video: SendableVideo
    let width: Double
    /// Hidden on the channel's own page.
    var showsChannel = true
    let play: (SendableVideo) -> Void
    let openChannel: (TvChannel) -> Void

    @State private var isQueued = false

    var body: some View {
        Menu {
            Button(
                isQueued ? LocalizedStringKey("queued") : LocalizedStringKey("addToQueue"),
                systemImage: isQueued ? Const.checkmarkSF : "text.append"
            ) {
                TvLibrary.addToQueue(video, in: modelContext)
                isQueued = true
            }
            .disabled(isQueued)

            if showsChannel, let channel = video.channel {
                Button("goToChannel", systemImage: "person.crop.square") {
                    openChannel(channel)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                VideoGridItem(video: video, width: width)
                if showsChannel, let channelTitle = video.feedTitle, !channelTitle.isEmpty {
                    Text(channelTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                }
            }
        } primaryAction: {
            play(video)
        }
        .buttonStyle(FocusButtonStyle())
        .task(id: video.youtubeId) {
            isQueued = TvLibrary.isQueued(video.youtubeId, in: modelContext)
        }
    }
}

/// The grid all browse screens lay their results out in.
struct TvVideoGrid: View {
    let videos: [SendableVideo]
    var showsChannel = true
    let play: (SendableVideo) -> Void
    let openChannel: (TvChannel) -> Void

    private let width: Double = 380

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: width + 10))],
            alignment: .center,
            spacing: 10
        ) {
            ForEach(videos, id: \.youtubeId) { video in
                TvVideoTile(
                    video: video,
                    width: width,
                    showsChannel: showsChannel,
                    play: play,
                    openChannel: openChannel
                )
                .padding()
            }
        }
    }
}

/// Plays a browse result full screen in the in-app player. Shared by every browse screen.
struct TvPlayerPresenter: ViewModifier {
    @Environment(\.modelContext) private var modelContext
    @Binding var playing: SendableVideo?
    @State private var video: Video?

    func body(content: Content) -> some View {
        content
            .onChange(of: playing) {
                guard let playing else { return }
                video = TvLibrary.video(for: playing, in: modelContext)
                self.playing = nil
            }
            .fullScreenCover(item: $video) { video in
                TvPlayerView(video: video, filter: .all, openYouTube: TvYouTubeApp.open)
            }
    }
}

extension View {
    func playsInApp(_ playing: Binding<SendableVideo?>) -> some View {
        modifier(TvPlayerPresenter(playing: playing))
    }
}
