//
//  VideoDownloadsView.swift
//  Unwatched
//

import SwiftUI
import SwiftData
import UnwatchedShared

#if os(iOS)

/// The videos downloaded on this device for offline viewing: progress, cancel, retry, delete and the space they take.
/// Downloads stay on the device; they don't sync.
struct VideoDownloadsView: View {
    @Environment(\.modelContext) var modelContext
    @Environment(PlayerManager.self) private var player
    @Environment(NavigationManager.self) private var navManager

    @State private var confirmDeleteAll = false

    private var manager: VideoDownloadManager { .shared }

    var body: some View {
        let records = manager.sortedRecords
        ZStack {
            MyBackgroundColor()

            if records.isEmpty {
                ContentUnavailableView(
                    "No Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Choose Download on a video to watch it without a connection.")
                )
            } else {
                List {
                    Section {
                        ForEach(records) { record in
                            VideoDownloadRow(record: record, play: { play(record) })
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        manager.delete(record.youtubeId)
                                    } label: {
                                        Label(record.state == .finished ? "Delete" : "Cancel",
                                              systemImage: record.state == .finished ? "trash" : "xmark")
                                    }
                                }
                        }
                        .myListRowBackground()
                    } footer: {
                        Text("\(records.count) videos, \(sizeText(manager.totalSize)). Downloads stay on this device.")
                    }
                }
                .scrollContentBackground(.hidden)
                .listStyle(.insetGrouped)
            }
        }
        .myNavigationTitle("Downloads")
        .toolbar {
            if !records.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Delete All", systemImage: "trash") {
                        confirmDeleteAll = true
                    }
                }
            }
        }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) {
                manager.deleteAll()
            }
        }
    }

    /// Plays the local copy, also offline. The video doesn't need to be in the library or the queue: one downloaded
    /// from search before downloads joined the queue is stored from its record here.
    private func play(_ record: VideoDownloadRecord) {
        guard record.state == .finished,
              let video = VideoService.video(for: record, modelContext: modelContext) else { return }
        // like tapping a row in any list: what plays sits at the top of the queue
        VideoService.insertQueueEntries(videos: [video], modelContext: modelContext)
        player.playVideo(video)
        navManager.handlePlay()
    }

    private func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct VideoDownloadRow: View {
    let record: VideoDownloadRecord
    let play: () -> Void

    private var manager: VideoDownloadManager { .shared }

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: record.thumbnailUrl) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.2)
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(record.title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                if let channel = record.channelTitle {
                    Text(channel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                status
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if record.state == .failed {
                Button {
                    manager.retry(record.youtubeId)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Retry")
            } else if record.state != .finished {
                Button {
                    manager.delete(record.youtubeId)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: play)
        .contextMenu {
            if record.state == .failed {
                Button("Retry", systemImage: "arrow.clockwise") {
                    manager.retry(record.youtubeId)
                }
            }
            Button(role: .destructive) {
                manager.delete(record.youtubeId)
            } label: {
                Label(record.state == .finished ? "Delete Download" : "Cancel Download", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch record.state {
        case .resolving:
            Text("Preparing…")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .downloading:
            let fraction = manager.progress[record.youtubeId] ?? 0
            HStack(spacing: 6) {
                ProgressView(value: fraction)
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case .finished:
            HStack(spacing: 4) {
                Image(systemName: Const.downloadedSF)
                Text(ByteCountFormatter.string(fromByteCount: record.byteSize ?? 0, countStyle: .file))
                if record.kind == .muxed {
                    Text("· 360p")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        case .failed:
            Text(record.errorMessage ?? String(localized: "Download failed"))
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
