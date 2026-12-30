//
//  TvProcessLifetime.swift
//  UnwatchedTV
//

import TVServices
import UIKit
import UnwatchedShared

/// Quits WuTube when it leaves the screen on an Apple TV with several profiles.
///
/// tvOS should end the app when the profile changes, but some tvOS 26 versions keep the old
/// process, which then shows the previous person's library to the next one. A process can't tell
/// that this happened, so none is kept around: every open is a fresh launch as the current profile.
@MainActor
final class TvProcessLifetime {
    static let shared = TvProcessLifetime()

    private var observers: [any NSObjectProtocol] = []
    private var hasBeenActive = false
    private var isQuitting = false

    func start() {
        guard observers.isEmpty, TVUserManager().shouldStorePreferencesForCurrentUser else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { TvProcessLifetime.shared.hasBeenActive = true }
            },
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { TvProcessLifetime.shared.quit() }
            }
        ]
        // Started in the background by an iCloud push: give the import a moment, then go as well
        Task {
            try? await Task.sleep(for: .seconds(20))
            if !hasBeenActive, UIApplication.shared.applicationState == .background { quit() }
        }
    }

    /// Doesn't stop when the app comes back meanwhile: that may already be another profile.
    private func quit() {
        guard !isQuitting else { return }
        isQuitting = true
        _ = UIApplication.shared.beginBackgroundTask { exit(0) }
        Task {
            if DataProvider.isTvLibraryPrepared {
                try? DataProvider.mainContext.save()
                // Anything not uploaded by then is uploaded on the next launch
                await CloudKitExportTracker.shared.waitForPendingExport(timeout: .seconds(2))
            }
            exit(0)
        }
    }
}
