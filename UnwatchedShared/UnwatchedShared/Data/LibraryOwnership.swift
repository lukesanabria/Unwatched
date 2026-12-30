//
//  LibraryOwnership.swift
//  UnwatchedShared
//

import CryptoKit
import Foundation
import SQLite3

/// Decides which library an Apple TV profile may open, and whether it may sync.
///
/// tvOS keeps each profile's files and iCloud account apart, but it has bugs that start an app
/// with another profile's files. A synced store records the iCloud account it belongs to, so a
/// store that belongs to someone else is left alone (never opened, changed or deleted) and this
/// profile gets a store of its own. An app can't detect that tvOS started it entirely as another
/// profile, files and iCloud account included.
public enum LibraryOwnership {
    public enum Account: Equatable, Sendable {
        /// The CloudKit user record name
        case available(String)
        case noAccount
        /// Offline or iCloud didn't answer
        case unknown
    }

    public enum Store: Equatable, Sendable {
        case empty
        /// Has content, but never synced (or can't be read), so nothing says whose it is
        case unowned
        case owned(by: String)
    }

    public enum Location: Equatable, Sendable {
        case standard
        case account(String)
        case noAccount
    }

    public enum Notice: Equatable, Sendable {
        /// The standard store belongs to a different iCloud account
        case otherAccountsLibrary
        /// Not synced until someone confirms that this library is theirs
        case notLinked
        case accountUnverified
    }

    public struct Plan: Equatable, Sendable {
        public let location: Location
        public let syncs: Bool
        public let notice: Notice?

        public init(location: Location, syncs: Bool, notice: Notice? = nil) {
            self.location = location
            self.syncs = syncs
            self.notice = notice
        }
    }

    /// - Parameter linkedAccount: the account someone confirmed an unowned library belongs to
    public static func plan(
        store: Store,
        account: Account,
        syncWanted: Bool,
        linkedAccount: String?
    ) -> Plan {
        switch (store, account) {
        case (.owned(let owner), .available(let current)) where owner != current:
            return Plan(location: .account(current), syncs: syncWanted, notice: .otherAccountsLibrary)
        case (.owned, .noAccount):
            return Plan(location: .noAccount, syncs: false, notice: .otherAccountsLibrary)
        case (.unowned, .available(let current)) where syncWanted && linkedAccount != current:
            return Plan(location: .standard, syncs: false, notice: .notLinked)
        case (_, .available):
            return Plan(location: .standard, syncs: syncWanted)
        case (_, .noAccount):
            return Plan(location: .standard, syncs: false)
        case (_, .unknown):
            return Plan(location: .standard, syncs: false, notice: syncWanted ? .accountUnverified : nil)
        }
    }

    public static func storeURL(for location: Location, standard: URL) -> URL {
        let folder: String
        switch location {
        case .standard:
            return standard
        case .account(let id):
            let digest = SHA256.hash(data: Data(id.utf8))
            folder = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        case .noAccount:
            folder = "no-account"
        }
        return standard.deletingLastPathComponent()
            .appending(path: "Libraries", directoryHint: .isDirectory)
            .appending(path: folder, directoryHint: .isDirectory)
            .appending(path: standard.lastPathComponent)
    }

    // MARK: - Reading a store

    /// Core Data writes the account's user record name here when it first syncs a store. The table
    /// isn't public API: should it ever change, a library reads as `unowned`, which stops sync
    /// until it's confirmed but never opens the wrong one.
    private static let ownerQuery = """
        SELECT ZSTRINGVALUE FROM ANSCKMETADATAENTRY \
        WHERE ZKEY = 'NSCloudKitMirroringDelegateCKIdentityRecordNameDefaultsKey' \
        AND ZSTRINGVALUE IS NOT NULL LIMIT 1
        """

    private static let contentTables = ["ZVIDEO", "ZSUBSCRIPTION", "ZTAG", "ZWATCHTIMEENTRY"]

    /// Read only. Call it before the store is opened.
    public static func inspect(_ url: URL) -> Store {
        guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            return .unowned
        }
        sqlite3_busy_timeout(database, 2000)

        guard let hasOwnerTable = hasTable("ANSCKMETADATAENTRY", in: database) else { return .unowned }
        if hasOwnerTable {
            guard case .success(let owner) = firstText(ownerQuery, in: database) else { return .unowned }
            if let owner, !owner.isEmpty { return .owned(by: owner) }
        }
        for table in contentTables {
            guard let exists = hasTable(table, in: database) else { return .unowned }
            guard exists else { continue }
            guard case .success(let row) = firstText("SELECT 'row' FROM \(table) LIMIT 1", in: database),
                  row == nil else { return .unowned }
        }
        return .empty
    }

    private struct QueryError: Error {}

    private static func hasTable(_ name: String, in database: OpaquePointer?) -> Bool? {
        let query = "SELECT name FROM sqlite_master WHERE type = 'table' AND name = '\(name)'"
        guard case .success(let found) = firstText(query, in: database) else { return nil }
        return found != nil
    }

    private static func firstText(_ query: String, in database: OpaquePointer?) -> Result<String?, QueryError> {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else {
            return .failure(QueryError())
        }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return .success(sqlite3_column_text(statement, 0).map { String(cString: $0) })
        case SQLITE_DONE: return .success(nil)
        default: return .failure(QueryError())
        }
    }
}
