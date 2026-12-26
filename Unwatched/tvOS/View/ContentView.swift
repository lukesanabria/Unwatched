//
//  ContentView.swift
//  UnwatchedTV
//

import SwiftUI
import SwiftData
import UnwatchedShared

struct ContentView: View {
    @State var imageManager = ImageCacheManager()
    @State var progress = SyncProgress()
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            QueueGridView()
                .tabItem {
                    Label("queue", systemImage: "rectangle.stack")
                }
            TvFeedView()
                .tabItem {
                    Label("subscriptions", systemImage: "person.2")
                }
            TvSearchView()
                .tabItem {
                    Label("search", systemImage: "magnifyingglass")
                }
            TvSettingsView()
                .tabItem {
                    Label("settings", systemImage: Const.settingsViewSF)
                }
        }
        .environment(imageManager)
        .environment(progress)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            NSUbiquitousKeyValueStore.default.synchronize()
            await progress.track(in: modelContext.container)
        }
        // Full-screen "update WuTube" screen when a newer TestFlight build is out
        .appUpdateCover()
    }
}

#Preview {
    ContentView()
        .environment(ImageCacheManager())
        .environment(SyncManager())
        .modelContainer(DataProvider.previewContainerFilled)
}
