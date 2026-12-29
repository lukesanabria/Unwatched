//
//  LibraryOwnershipTests.swift
//  UnwatchedUITests
//

import SQLite3
import UnwatchedShared
import XCTest

/// Two people share an Apple TV, so a library must never open under, or sync to, the other
/// person's iCloud account.
final class LibraryOwnershipTests: XCTestCase {
    private let owner = "_owner"
    private let other = "_other"
    private var folder = URL.temporaryDirectory

    override func setUpWithError() throws {
        folder = URL.temporaryDirectory.appending(path: "LibraryOwnershipTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func plan(
        _ store: LibraryOwnership.Store,
        _ account: LibraryOwnership.Account,
        syncWanted: Bool = true,
        linked: String? = nil
    ) -> LibraryOwnership.Plan {
        LibraryOwnership.plan(store: store, account: account, syncWanted: syncWanted, linkedAccount: linked)
    }

    // MARK: - Plan

    func testOwnerKeepsLibraryAndSync() {
        XCTAssertEqual(plan(.owned(by: owner), .available(owner)), .init(location: .standard, syncs: true))
        XCTAssertEqual(
            plan(.owned(by: owner), .available(owner), syncWanted: false),
            .init(location: .standard, syncs: false)
        )
    }

    func testOtherAccountGetsItsOwnLibrary() {
        for syncWanted in [true, false] {
            XCTAssertEqual(
                plan(.owned(by: owner), .available(other), syncWanted: syncWanted, linked: other),
                .init(location: .account(other), syncs: syncWanted, notice: .otherAccountsLibrary)
            )
        }
    }

    func testNoAccountDoesNotFallBackToSomeoneElsesLibrary() {
        XCTAssertEqual(
            plan(.owned(by: owner), .noAccount),
            .init(location: .noAccount, syncs: false, notice: .otherAccountsLibrary)
        )
        XCTAssertEqual(plan(.empty, .noAccount), .init(location: .standard, syncs: false))
        XCTAssertEqual(plan(.unowned, .noAccount), .init(location: .standard, syncs: false))
    }

    func testUnverifiedAccountNeverSyncs() {
        for store in [LibraryOwnership.Store.empty, .unowned, .owned(by: owner)] {
            XCTAssertEqual(
                plan(store, .unknown, linked: owner),
                .init(location: .standard, syncs: false, notice: .accountUnverified)
            )
        }
    }

    func testNeverSyncedLibraryNeedsConfirmation() {
        XCTAssertEqual(
            plan(.unowned, .available(owner)),
            .init(location: .standard, syncs: false, notice: .notLinked)
        )
        XCTAssertEqual(plan(.unowned, .available(owner), linked: owner), .init(location: .standard, syncs: true))
        XCTAssertFalse(plan(.unowned, .available(other), linked: owner).syncs)
        XCTAssertNil(plan(.unowned, .available(owner), syncWanted: false).notice)
    }

    func testNewLibrarySyncs() {
        XCTAssertEqual(plan(.empty, .available(owner)), .init(location: .standard, syncs: true))
    }

    // MARK: - Location

    func testEachAccountHasItsOwnFile() {
        let standard = folder.appending(path: "default.store")
        let urls = [LibraryOwnership.Location.standard, .noAccount, .account(owner), .account(other)]
            .map { LibraryOwnership.storeURL(for: $0, standard: standard) }
        XCTAssertEqual(urls.first, standard)
        XCTAssertEqual(Set(urls.map(\.path)).count, 4)
        XCTAssertEqual(urls.last, LibraryOwnership.storeURL(for: .account(other), standard: standard))
        XCTAssertFalse(urls.contains { $0.path.contains(other) })
    }

    // MARK: - Reading a store

    func testInspect() throws {
        let entry = "CREATE TABLE ANSCKMETADATAENTRY (Z_PK INTEGER PRIMARY KEY, ZKEY VARCHAR, ZSTRINGVALUE VARCHAR);"
        let identity = """
            INSERT INTO ANSCKMETADATAENTRY (ZKEY, ZSTRINGVALUE) VALUES \
            ('NSCloudKitMirroringDelegateCKIdentityRecordNameDefaultsKey', '_owner');
            """
        let videos = "CREATE TABLE ZVIDEO (Z_PK INTEGER PRIMARY KEY);"
        let video = "INSERT INTO ZVIDEO DEFAULT VALUES;"

        XCTAssertEqual(LibraryOwnership.inspect(folder.appending(path: "missing.store")), .empty)
        XCTAssertEqual(LibraryOwnership.inspect(try store(videos)), .empty)
        XCTAssertEqual(LibraryOwnership.inspect(try store(videos + entry)), .empty)
        XCTAssertEqual(LibraryOwnership.inspect(try store(videos + video)), .unowned)
        XCTAssertEqual(LibraryOwnership.inspect(try store(videos + video + entry)), .unowned)
        XCTAssertEqual(LibraryOwnership.inspect(try store(videos + entry + identity)), .owned(by: owner))
        XCTAssertEqual(LibraryOwnership.inspect(try store(videos + video + entry + identity)), .owned(by: owner))
    }

    func testUnreadableStoreIsNotTreatedAsNew() throws {
        let url = folder.appending(path: "broken.store")
        try Data("not a database, but long enough to look like one".utf8).write(to: url)
        XCTAssertEqual(LibraryOwnership.inspect(url), .unowned)
    }

    func testInspectLeavesTheStoreUnchanged() throws {
        let url = try store("CREATE TABLE ZVIDEO (Z_PK INTEGER PRIMARY KEY); INSERT INTO ZVIDEO DEFAULT VALUES;")
        let before = try Data(contentsOf: url)
        _ = LibraryOwnership.inspect(url)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    /// WAL like Core Data's stores
    private func store(_ sql: String) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).store")
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, "PRAGMA journal_mode=WAL;" + sql, nil, nil, nil), SQLITE_OK)
        return url
    }
}
