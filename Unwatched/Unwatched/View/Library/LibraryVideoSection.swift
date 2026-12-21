//
//  LibraryVideoSection.swift
//  Unwatched
//

import SwiftUI
import SwiftData
import UnwatchedShared

struct LibraryVideoSection: View {
    var body: some View {
        MySection("videos", hasPadding: false) {
            NavigationLink(value: LibraryDestination.watchHistory) {
                LibraryNavListItem("history",
                                   systemName: "checkmark")
            }
            NavigationLink(value: LibraryDestination.bookmarkedVideos) {
                LibraryNavListItem("bookmarkedVideos",
                                   systemName: "bookmark.fill")
            }
            NavigationLink(value: LibraryDestination.sideloading) {
                LibraryNavListItem("sideloads",
                                   systemName: "arrow.forward.circle.fill")
            }
            #if os(iOS)
            if VideoDownloadManager.isSupported {
                NavigationLink(value: LibraryDestination.downloads) {
                    LibraryNavListItem("Downloads",
                                       systemName: "arrow.down.circle.fill")
                }
            }
            #endif
        }
        .symbolVariant(.fill)
    }
}

#Preview {
    LibraryVideoSection()
        .modelContainer(DataProvider.previewContainer)
        .environment(NavigationManager())
        .environment(PlayerManager())
        .environment(RefreshManager())
        .environment(ImageCacheManager())
        .tint(.teal)
}
