//
//  tvOSApp.swift
//  tvOS
//

import SwiftUI
import SwiftData
import UnwatchedShared

@main
struct UnwatchedTVApp: App {
    @State var syncer = SyncManager()
    @State var library = TvLibraryOpener()

    init() {
        TvProcessLifetime.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            if let container = library.container {
                ContentView()
                    .environment(syncer)
                    .environment(library)
                    .modelContainer(container)
                    #if DEBUG
                    .task {
                        DataProvider.seedIfRequested(container.mainContext)
                    }
                #endif
            } else {
                ProgressView()
            }
        }
    }
}
