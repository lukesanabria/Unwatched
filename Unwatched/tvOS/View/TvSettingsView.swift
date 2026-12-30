//
//  TvSettingsView.swift
//  Unwatched
//

import SwiftUI
import UnwatchedShared

struct TvSettingsView: View {
    @AppStorage(Const.markAsWatched) var markAsWatched: Bool = false
    @AppStorage(Const.tvSkipSponsorSegments) var skipSponsorSegments: Bool = true
    @AppStorage(Const.enableIcloudSync) var enableIcloudSync: Bool = true
    @Environment(TvLibraryOpener.self) private var library: TvLibraryOpener?
    @State var playbackSpeed = CloudKeyValueStore.defaultPlaybackSpeed

    private let speeds = SpeedHelper.selectable

    var body: some View {
        ScrollView {
            VStack(spacing: 40) {
                libraryNotice
                Section(footer: Text("playbackSpeedSettingHelper")) {
                    speedSetting
                }
                Section(footer: Text("skipSponsorSegmentsSettingHelper")) {
                    Toggle("skipSponsorSegmentsSetting", isOn: $skipSponsorSegments)
                }
                Section(footer: Text("markWatchedSettingHelper")) {
                    Toggle("markWatchedSetting", isOn: $markAsWatched)
                }
                Section(footer: Text("icloudSyncSettingHelper")) {
                    Toggle("icloudSyncSetting", isOn: $enableIcloudSync)
                }
                if enableIcloudSync {
                    VStack(spacing: 40) {
                        Section {
                            VStack(spacing: 20) {
                                HStack {
                                    Text("icloudSync")
                                    Spacer()
                                    SyncStatusLabel()
                                }
                                SyncCountsView()
                                    .syncProblem()
                            }
                        } footer: {
                            Text("syncCountsFooter")
                                .multilineTextAlignment(.center)
                        }
                    }
                    // Lets focus, and with it scrolling, reach this section
                    .focusable()
                }
                Section {
                    AppUpdateSettingsRow()
                }
            }
            .frame(maxWidth: 800)
            .frame(maxWidth: .infinity)
        }
        .onReceive(CloudKeyValueStore.defaultPlaybackSpeedChanges) { playbackSpeed = $0 }
    }

    @ViewBuilder
    private var libraryNotice: some View {
        switch library?.notice {
        case .otherAccountsLibrary:
            noticeLabel("libraryNoticeOtherAccount").focusable()
        case .accountUnverified:
            noticeLabel("libraryNoticeUnverified").focusable()
        case .notLinked:
            VStack(spacing: 20) {
                noticeLabel("libraryNoticeNotLinked")
                Button("libraryNoticeLink") { library?.linkLibrary() }
            }
        case nil:
            EmptyView()
        }
    }

    private func noticeLabel(_ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
        }
        .font(.callout)
    }

    /// A stepper rather than a picker: 15 speeds don't fit a segmented control, and stepping is
    /// what the remote is good at.
    @ViewBuilder
    var speedSetting: some View {
        HStack(spacing: 20) {
            Text("playbackSpeed")

            Spacer()

            Button {
                setSpeed(faster: false)
            } label: {
                Image(systemName: "minus")
            }
            .disabled(playbackSpeed <= (speeds.first ?? 1))

            Text(verbatim: SpeedHelper.label(playbackSpeed))
                .monospacedDigit()
                .frame(minWidth: 120)

            Button {
                setSpeed(faster: true)
            } label: {
                Image(systemName: "plus")
            }
            .disabled(playbackSpeed >= (speeds.last ?? 1))
        }
    }

    private func setSpeed(faster: Bool) {
        let next = faster
            ? speeds.first(where: { $0 > playbackSpeed })
            : speeds.last(where: { $0 < playbackSpeed })
        // A stored value can sit outside the stepped range; snapping into it keeps the buttons
        // from doing nothing.
        playbackSpeed = next ?? (faster ? speeds.last : speeds.first) ?? 1
        CloudKeyValueStore.defaultPlaybackSpeed = playbackSpeed
    }
}

#Preview {
    TvSettingsView()
        .environment(ImageCacheManager())
        .environment(SyncManager())
        .environment(SyncProgress())
        .modelContainer(DataProvider.previewContainerFilled)
}
