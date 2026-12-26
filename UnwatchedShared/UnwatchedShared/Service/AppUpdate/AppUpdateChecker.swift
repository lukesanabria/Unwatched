//
//  AppUpdateChecker.swift
//  UnwatchedShared
//
//  Tells the user when a newer TestFlight build of WuTube is out. The TestFlight workflows
//  publish the latest installable build per platform to version.json on the `app-version`
//  branch of the public repo (see docs/TESTFLIGHT.md); the app compares that with its own
//  CFBundleVersion.
//

import Foundation
import Observation

/// One platform's entry in version.json.
public struct AppUpdateInfo: Codable, Equatable, Sendable {
    /// CFBundleVersion of the newest installable TestFlight build.
    public var build: Int
    /// CFBundleShortVersionString of that build.
    public var version: String?
    /// Optional note from the owner, shown on the update screen.
    public var message: String?
    /// Builds below this one must update: the update screen has no "Later" button.
    public var minimumBuild: Int?
    /// App Store Connect's numeric app ID; lets iPhone and Mac open TestFlight on WuTube's page.
    public var appStoreId: String?

    public init(
        build: Int,
        version: String? = nil,
        message: String? = nil,
        minimumBuild: Int? = nil,
        appStoreId: String? = nil
    ) {
        self.build = build
        self.version = version
        self.message = message
        self.minimumBuild = minimumBuild
        self.appStoreId = appStoreId
    }
}

@MainActor @Observable
public final class AppUpdateChecker {
    public static let shared = AppUpdateChecker()

    public static let versionURL = URL(
        string: "https://raw.githubusercontent.com/lukesanabria/Unwatched/app-version/version.json"
    )!

    /// Coming back to the foreground re-checks at most this often; a launch always checks.
    static let foregroundInterval: TimeInterval = 3 * 60 * 60

    /// The newer build the update screen is about, if any.
    public private(set) var available: AppUpdateInfo?
    /// Whether the full-screen update screen is up.
    public var isPresented = false
    /// Shows the screen with sample data, from Settings, even when up to date.
    public private(set) var isPreview = false
    /// Latest build seen for this platform (also when it's not newer), for Settings.
    public private(set) var latestKnown: AppUpdateInfo?
    public private(set) var isChecking = false
    public private(set) var lastCheckFailed = false

    @ObservationIgnored private var lastCheck: Date?
    @ObservationIgnored private var dismissedThisSession: Int?
    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Key {
        static let cached = "appUpdateCachedInfo"
        static let snoozedBuild = "appUpdateSnoozedBuild"
        static let snoozedUntil = "appUpdateSnoozedUntil"
    }

    public static var platformKey: String? {
        #if os(tvOS)
        "tvos"
        #elseif os(macOS)
        "macos"
        #elseif os(iOS)
        "ios"
        #else
        nil
        #endif
    }

    public static var installedBuild: Int {
        let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return Int(value ?? "") ?? 0
    }

    public static var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    public var isRequired: Bool {
        guard let available, !isPreview else { return false }
        return Self.installedBuild < (available.minimumBuild ?? 0)
    }

    init() {
        if let data = defaults.data(forKey: Key.cached),
           let info = try? JSONDecoder().decode(AppUpdateInfo.self, from: data) {
            latestKnown = info
        }
    }

    /// Call on launch (`launch: true`) and whenever the app becomes active.
    public func check(launch: Bool = false, force: Bool = false) async {
        guard Self.platformKey != nil, !isChecking else { return }
        #if DEBUG
        // Builds from Xcode carry the project's build number, not TestFlight's.
        guard force else { return }
        #endif
        if !launch, !force, let lastCheck, Date().timeIntervalSince(lastCheck) < Self.foregroundInterval {
            evaluate(force: false)
            return
        }

        isChecking = true
        defer { isChecking = false }
        do {
            let info = try await fetch()
            lastCheck = Date()
            lastCheckFailed = false
            latestKnown = info
            if let info, let data = try? JSONEncoder().encode(info) {
                defaults.set(data, forKey: Key.cached)
            }
        } catch {
            // Offline or GitHub unreachable: stay quiet, but a build seen earlier still counts.
            lastCheckFailed = true
            Log.general.info("AppUpdateChecker: \(error.localizedDescription)")
        }
        evaluate(force: force)
    }

    /// "Later": hides the screen until tomorrow, or until an even newer build comes out.
    public func snooze() {
        guard let available, !isRequired else { return }
        isPresented = false
        if isPreview {
            isPreview = false
            self.available = nil
            return
        }
        dismissedThisSession = available.build
        defaults.set(available.build, forKey: Key.snoozedBuild)
        let tomorrow = Calendar.current.startOfDay(for: Date().addingTimeInterval(24 * 60 * 60))
        defaults.set(tomorrow, forKey: Key.snoozedUntil)
    }

    /// Called when the system dismisses the screen (e.g. the Menu button on the Siri Remote).
    public func didDismiss() {
        if isPreview {
            isPreview = false
            available = nil
        } else if let available {
            // A required update comes back on the next foreground check.
            dismissedThisSession = isRequired ? nil : available.build
        }
    }

    public func showPreview() {
        isPreview = true
        available = AppUpdateInfo(
            build: Self.installedBuild + 1,
            version: Self.installedVersion,
            message: "This is a preview of the update screen.",
            appStoreId: latestKnown?.appStoreId
        )
        isPresented = true
    }

    private func evaluate(force: Bool) {
        guard !isPreview else { return }
        guard let info = latestKnown, info.build > Self.installedBuild else {
            available = nil
            isPresented = false
            return
        }
        available = info
        let required = isRequired
        if !force && !required {
            if dismissedThisSession == info.build { return }
            let snoozedBuild = defaults.integer(forKey: Key.snoozedBuild)
            if snoozedBuild >= info.build,
               let until = defaults.object(forKey: Key.snoozedUntil) as? Date,
               Date() < until {
                return
            }
        }
        isPresented = true
    }

    private func fetch() async throws -> AppUpdateInfo? {
        guard let key = Self.platformKey else { return nil }
        var request = URLRequest(url: Self.versionURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 {
            return nil // nothing published yet
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let all = try JSONDecoder().decode([String: AppUpdateInfo].self, from: data)
        return all[key]
    }
}
