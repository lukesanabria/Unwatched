//
//  TvLibraryOpener.swift
//  UnwatchedTV
//

import CloudKit
import SwiftData
import SwiftUI
import UnwatchedShared

/// Checks which iCloud account this process has before any library is opened, see `LibraryOwnership`.
@MainActor
@Observable
final class TvLibraryOpener {
    private(set) var container: ModelContainer?
    private(set) var notice: LibraryOwnership.Notice?

    @ObservationIgnored private var accountID: String?
    @ObservationIgnored private var accountObserver: Task<Void, Never>?

    init() {
        Task { await open() }
    }

    private func open() async {
        #if DEBUG
        if CommandLine.arguments.contains("enable-testing") || ProcessInfo.processInfo.isXcodePreview {
            container = DataProvider.shared.container
            return
        }
        #endif
        let account = await Self.currentAccount(timeout: .seconds(10))
        let plan = DataProvider.prepareTvLibrary(account: account)
        if case .available(let id) = account { accountID = id }
        notice = plan.notice
        container = DataProvider.shared.container
        CloudKitExportTracker.shared.start()
        observeAccount()
    }

    /// Lets an existing library that never synced sync with this account, from the next launch on.
    func linkLibrary() {
        guard let accountID else { return }
        UserDefaults.standard.set(accountID, forKey: DataProvider.tvLinkedAccountKey)
        notice = nil
    }

    /// The open store belongs to the account from launch, so another account needs a new launch.
    private func observeAccount() {
        guard let accountID else { return }
        accountObserver = Task {
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged) {
                switch await Self.currentAccount(timeout: .seconds(10)) {
                case .unknown, .available(accountID):
                    continue
                case .available, .noAccount:
                    Log.sync.warning("iCloud account changed, quitting so the right library opens")
                    try? DataProvider.mainContext.save()
                    exit(0)
                }
            }
        }
    }

    private static func currentAccount(timeout: Duration) async -> LibraryOwnership.Account {
        // CloudKit doesn't reliably stop when cancelled, so whichever answers first wins
        let (answers, continuation) = AsyncStream.makeStream(of: LibraryOwnership.Account.self)
        let lookup = Task { continuation.yield(await lookUpAccount()) }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            continuation.yield(.unknown)
        }
        defer {
            lookup.cancel()
            timer.cancel()
        }
        for await answer in answers { return answer }
        return .unknown
    }

    private nonisolated static func lookUpAccount() async -> LibraryOwnership.Account {
        let container = CKContainer(identifier: DataProvider.cloudKitContainerIdentifier)
        do {
            switch try await container.accountStatus() {
            case .available: return .available(try await container.userRecordID().recordName)
            case .noAccount: return .noAccount
            default: return .unknown
            }
        } catch {
            Log.sync.error("iCloud account lookup failed: \(error)")
            return .unknown
        }
    }
}
