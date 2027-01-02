//
//  VideoDownloadRecoveryTests.swift
//  UnwatchedUITests
//

import XCTest
@testable import UnwatchedShared

/// Also run in CI by scripts/ci/test-downloads.sh.
final class VideoDownloadRecoveryTests: XCTestCase {
    private let refused = VideoDownloadFailure.http(401)

    private func makeRecord(_ youtubeId: String = "abc", state: String = "downloading") throws -> VideoDownloadRecord {
        let json = """
        {"youtubeId":"\(youtubeId)","title":"Title","createdAt":0,"state":"\(state)","triedMuxed":false,"segments":[]}
        """
        return try JSONDecoder().decode(VideoDownloadRecord.self, from: Data(json.utf8))
    }

    // MARK: Resuming

    func testRefusedSegmentResumesFromWhatIsSaved() throws {
        var record = try makeRecord()
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 299), .resume(after: 5))
        XCTAssertEqual(record.partialSegments, 299)
        XCTAssertNil(record.hlsRetries, "a resume isn't a start from zero")
    }

    func testLostConnectionResumes() throws {
        var record = try makeRecord()
        XCTAssertEqual(record.nextStep(after: .connection, savedSegments: 10), .resume(after: 5))
    }

    /// Refused every 300 segments, which starting from zero never gets past.
    func testProgressAllowsMoreTriesThanStartingOver() throws {
        var record = try makeRecord()
        for saved in stride(from: 300, through: 4200, by: 300) {
            XCTAssertEqual(record.nextStep(after: refused, savedSegments: saved), .resume(after: 5), "\(saved)")
        }
        XCTAssertNil(record.hlsRetries)
    }

    func testNothingSavedStartsOver() throws {
        var record = try makeRecord()
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 0), .retryHLS(after: 3))
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 0), .retryHLS(after: 10))
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 0), .fallBackTo360p)
    }

    func testStorageProblemsAndCancellingNeverResume() throws {
        for failure in [VideoDownloadFailure.diskFull, .notSaved, .cancelled, .blocked] {
            var record = try makeRecord()
            XCTAssertEqual(record.nextStep(after: failure, savedSegments: 299), .giveUp, "\(failure)")
        }
    }

    // MARK: No progress

    func testResumingWithoutProgressStartsOverWithAFreshLink() throws {
        var record = try makeRecord()
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 299), .resume(after: 5))
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 299), .resume(after: 15))
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 299), .retryHLS(after: 3))
        XCTAssertEqual(record.hlsRetries, 1)
        XCTAssertNil(record.partialSegments, "the new start is measured from zero")
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 100), .resume(after: 5))
    }

    func testProgressResetsTheIdleCount() throws {
        var record = try makeRecord()
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 299), .resume(after: 5))
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 299), .resume(after: 15))
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 300), .resume(after: 5))
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 300), .resume(after: 15))
    }

    func testExpiredLinkStartsOver() throws {
        let now = Date(timeIntervalSince1970: 1_798_790_000)
        var record = try makeRecord()
        record.linkExpires = now.addingTimeInterval(3600)
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 299, now: now), .resume(after: 5))
        let later = now.addingTimeInterval(3590)
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 400, now: later), .retryHLS(after: 3))
        XCTAssertNil(record.linkExpires)
    }

    func testExpiryIsReadFromTheLink() throws {
        let expected = Date(timeIntervalSince1970: 1_798_797_648)
        for link in ["https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1798797648/ei/x/file/index.m3u8",
                     "https://example.com/videoplayback?expire=1798797648&ei=x",
                     "https://example.com/videoplayback?ei=x&expire=1798797648"] {
            XCTAssertEqual(VideoDownloadRecord.expiry(of: try XCTUnwrap(URL(string: link))), expected, link)
        }
        XCTAssertNil(VideoDownloadRecord.expiry(of: try XCTUnwrap(URL(string: "https://example.com/master.m3u8"))))
    }

    // MARK: The cap

    /// However the failures alternate, it ends.
    func testItAlwaysEnds() throws {
        let patterns: [(String, (Int) -> Int)] = [
            ("one more segment each time", { $0 + 1 }),
            ("never any progress", { _ in 50 }),
            ("nothing ever saved", { _ in 0 }),
            ("progress every other time", { $0 / 2 + 1 })
        ]
        for (name, saved) in patterns {
            for failure in [refused, .connection, .other("x 1")] {
                var record = try makeRecord()
                var steps = 0
                while steps < 1000 {
                    let step = record.nextStep(after: failure, savedSegments: saved(steps))
                    if step == .fallBackTo360p || step == .giveUp { break }
                    steps += 1
                }
                let most = VideoDownloadRecord.maximumResumes + VideoDownloadFailure.retryPauses.count
                XCTAssertTrue(steps <= most, "\(name), \(failure): \(steps) steps")
                XCTAssertEqual(
                    record.nextStep(after: failure, savedSegments: 0),
                    failure == .connection ? .giveUp : .fallBackTo360p,
                    "\(name), \(failure)"
                )
            }
        }
    }

    func testCapDoesNotStartOverFromZero() throws {
        var record = try makeRecord()
        for saved in 1...VideoDownloadRecord.maximumResumes {
            XCTAssertEqual(record.nextStep(after: refused, savedSegments: saved), .resume(after: 5))
        }
        XCTAssertEqual(record.nextStep(after: refused, savedSegments: 999), .fallBackTo360p)
    }

    /// The counters must outlive the app: the system can relaunch it for every failure.
    func testCountersAreSavedAndReset() throws {
        var record = try makeRecord()
        _ = record.nextStep(after: refused, savedSegments: 299)
        record.partialPath = "Library/x.movpkg"
        record.firstError = "Reason."
        record.firstCode = "A 1"
        var loaded = try JSONDecoder().decode(VideoDownloadRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(loaded, record)
        XCTAssertEqual(loaded.nextStep(after: refused, savedSegments: 299), .resume(after: 15))

        loaded.resetRecovery()
        XCTAssertEqual(loaded, try makeRecord())
    }

    // MARK: Files

    private func withLibrary(_ body: (_ library: URL, _ assets: URL) throws -> Void) throws {
        let library = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let assets = library.appending(path: "com.apple.UserManagedAssets.AbCdEf")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library) }
        try body(library, assets)
    }

    private func makePackage(_ url: URL, segments: Int) throws {
        let stream = url.appending(path: "0-ABC")
        try FileManager.default.createDirectory(at: stream, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url.appending(path: "boot.xml"))
        for index in 0..<segments {
            try Data("x".utf8).write(to: stream.appending(path: "\(index).frag"))
        }
    }

    func testOnlySegmentsCountAsProgress() throws {
        try withLibrary { _, assets in
            let package = assets.appending(path: "a.movpkg")
            try makePackage(package, segments: 7)
            XCTAssertEqual(VideoDownloadStore.savedSegments(in: package), 7)
            try makePackage(assets.appending(path: "b.movpkg"), segments: 0)
            XCTAssertEqual(VideoDownloadStore.savedSegments(in: assets.appending(path: "b.movpkg")), 0)
            XCTAssertEqual(VideoDownloadStore.savedSegments(in: assets.appending(path: "gone.movpkg")), 0)
        }
    }

    func testOnlyPackagesNobodyRefersToAreLeftovers() throws {
        try withLibrary { library, assets in
            for name in ["finished", "partial", "orphan"] {
                try makePackage(assets.appending(path: name + ".movpkg"), segments: 1)
            }
            // not written by a download
            try makePackage(assets.appending(path: "other.txt"), segments: 1)
            try makePackage(library.appending(path: "VideoDownloads/saved.movpkg"), segments: 1)

            // builds 20 to 24 could leave a finished package here, with the path of an earlier launch
            var finished = try makeRecord("one", state: "finished")
            finished.relativePath = "/.nofollow/private/var/old/Library/com.apple.UserManagedAssets.AbCdEf/finished.movpkg"
            var partial = try makeRecord("two")
            partial.partialPath = "Library/com.apple.UserManagedAssets.AbCdEf/partial.movpkg"

            let leftovers = VideoDownloadStore.unreferencedPackages(in: library, records: [finished, partial])
            XCTAssertEqual(leftovers.map(\.lastPathComponent), ["orphan.movpkg"])
        }
    }

    func testRemovingAPartialOnlyRemovesPackages() throws {
        try withLibrary { _, assets in
            let package = assets.appending(path: "a.movpkg")
            try makePackage(package, segments: 1)
            VideoDownloadStore.removePartial(nil)
            VideoDownloadStore.removePartial("")
            VideoDownloadStore.removePartial(assets.path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: package.path))
            VideoDownloadStore.removePartial(package.path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: assets.path))
        }
    }

    func testSystemPathIsStoredRelative() {
        let home = VideoDownloadStore.homeDirectory.standardizedFileURL.path
        let relative = "Library/com.apple.UserManagedAssets.AbCdEf/a.movpkg"
        for prefix in ["", "/.nofollow"] {
            XCTAssertEqual(VideoDownloadStore.relativePath(of: URL(filePath: "\(prefix)\(home)/\(relative)")), relative)
        }
    }

    /// An iPhone's home is under /var, a link to /private/var. Both spellings must give one path, also before the
    /// package exists: build 25 took them for two packages, and removed the finished one.
    func testPathIsTheSameBeforeAndAfterThePackageExists() throws {
        let home = URL(filePath: "/var/tmp/\(UUID().uuidString)", directoryHint: .isDirectory)
        let relative = "Library/com.apple.UserManagedAssets.AbCdEf/a.movpkg"
        let package = home.appending(path: relative)
        defer { try? FileManager.default.removeItem(at: home) }
        func paths() -> [String] {
            ["", "/private", "/.nofollow", "/.nofollow/private"].map {
                VideoDownloadStore.relativePath(of: URL(filePath: $0 + package.path), home: home)
            }
        }
        XCTAssertEqual(paths(), Array(repeating: relative, count: 4))
        try makePackage(package, segments: 1)
        XCTAssertEqual(paths(), Array(repeating: relative, count: 4))
        XCTAssertEqual(VideoDownloadStore.relativePath(of: package, home: URL(filePath: "/private" + home.path)), relative)

        let neighbour = URL(filePath: home.path + "2/a.movpkg")
        XCTAssertEqual(VideoDownloadStore.relativePath(of: neighbour, home: home), neighbour.path)
    }

    func testDownloadOwnsItsPackageUnderAnyPath() throws {
        var record = try makeRecord()
        XCTAssertFalse(record.owns(package: "Library/a.movpkg"))
        record.partialPath = "/private/var/old/Library/a.movpkg"
        XCTAssertTrue(record.owns(package: "Library/a.movpkg"))
        XCTAssertFalse(record.owns(package: "Library/b.movpkg"))
        record.partialPath = nil
        record.relativePath = "Library/b.movpkg"
        XCTAssertTrue(record.owns(package: "/.nofollow/private/var/x/b.movpkg"))
    }

    func testMissingPackageSaysWhy() throws {
        try withLibrary { _, assets in
            let gone = assets.appending(path: "gone.movpkg")
            XCTAssertThrowsError(try VideoDownloadStore.movePackage(from: [gone], youtubeId: "abc")) { error in
                XCTAssertEqual(VideoDownloadErrorCode.describe(error), "WuTube 1 / NSCocoaErrorDomain 260 / NSPOSIXErrorDomain 2")
            }
            XCTAssertThrowsError(try VideoDownloadStore.movePackage(from: [], youtubeId: "abc")) { error in
                XCTAssertEqual(VideoDownloadErrorCode.describe(error), "WuTube 2")
            }
        }
    }

    /// The first place that has the package is used. On iOS it then moves to the downloads folder; the Mac has none,
    /// so it stays. Either way, the path saved in the record must lead back to it.
    func testFinishedPackageIsStoredAndFoundAgain() throws {
        try withLibrary { _, assets in
            let youtubeId = "test-" + UUID().uuidString
            let gone = assets.appending(path: "gone.movpkg"), there = assets.appending(path: "there.movpkg")
            let destination = VideoDownloadStore.packageUrl(youtubeId)
            defer { if let destination { try? FileManager.default.removeItem(at: destination) } }
            try makePackage(there, segments: 3)

            let stored = try VideoDownloadStore.movePackage(from: [gone, there], youtubeId: youtubeId)
            XCTAssertEqual(stored, destination ?? there)
            XCTAssertEqual(FileManager.default.fileExists(atPath: there.path), destination == nil)

            let found = VideoDownloadStore.absoluteUrl(VideoDownloadStore.relativePath(of: stored))
            XCTAssertEqual(VideoDownloadStore.savedSegments(in: found), 3)
        }
    }

    /// Records of builds 20 to 24 load, and one that can't be read keeps the cleanup from taking its files.
    func testUnreadableRecordIsNoticed() throws {
        try withLibrary { library, _ in
            let old = """
            {"youtubeId":"abc","title":"Title","createdAt":0,"state":"finished","kind":"hls","triedMuxed":false,\
            "relativePath":"Library/Application Support/VideoDownloads/abc.movpkg","byteSize":5,"segments":[]}
            """
            try Data(old.utf8).write(to: library.appending(path: "abc.json"))
            var loaded = VideoDownloadStore.loadRecords(in: library)
            XCTAssertTrue(loaded.complete)
            XCTAssertEqual(loaded.records["abc"]?.state, .finished)
            XCTAssertNil(loaded.records["abc"]?.partialPath)

            try Data("{}".utf8).write(to: library.appending(path: "broken.json"))
            loaded = VideoDownloadStore.loadRecords(in: library)
            XCTAssertFalse(loaded.complete)
            XCTAssertEqual(loaded.records.count, 1)
            XCTAssertFalse(VideoDownloadStore.loadRecords(in: nil).complete)
        }
    }
}
