//
//  StalledStartWatchTests.swift
//  UnwatchedUITests
//

import XCTest
import UnwatchedShared

final class StalledStartWatchTests: XCTestCase {
    private var watch = StalledStartWatch()

    private func pollUntilDecided(limit: Int = 50) -> (polls: Int, outcome: StalledStartWatch.Outcome) {
        watch.beginStart()
        for count in 1...limit {
            let outcome = watch.poll(isStalled: true, isOffline: false)
            guard outcome == .wait else { return (count, outcome) }
        }
        return (limit, .wait)
    }

    func testReloadsOnlyAfterTheWholeWait() {
        let result = pollUntilDecided()
        XCTAssertEqual(result.outcome, .reload)
        XCTAssertEqual(result.polls, StalledStartWatch.pollsBeforeReload)
    }

    func testMediaArrivingEndsTheWait() {
        watch.beginStart()
        for _ in 1..<StalledStartWatch.pollsBeforeReload {
            XCTAssertEqual(watch.poll(isStalled: true, isOffline: false), .wait)
        }
        XCTAssertEqual(watch.poll(isStalled: false, isOffline: false), .started)
    }

    func testOfflineTimeDoesNotCount() {
        watch.beginStart()
        for _ in 0..<100 {
            XCTAssertEqual(watch.poll(isStalled: true, isOffline: true), .wait)
        }
        for _ in 1..<StalledStartWatch.pollsBeforeReload {
            XCTAssertEqual(watch.poll(isStalled: true, isOffline: false), .wait)
        }
        XCTAssertEqual(watch.poll(isStalled: true, isOffline: false), .reload)
    }

    func testEveryStartGetsTheWholeWait() {
        watch.beginStart()
        for _ in 1..<StalledStartWatch.pollsBeforeReload {
            _ = watch.poll(isStalled: true, isOffline: false)
        }
        XCTAssertEqual(pollUntilDecided().polls, StalledStartWatch.pollsBeforeReload)
    }

    func testReloadsOncePerVideo() {
        XCTAssertEqual(pollUntilDecided().outcome, .reload)
        XCTAssertEqual(pollUntilDecided().outcome, .giveUp)
        watch = StalledStartWatch()
        XCTAssertEqual(pollUntilDecided().outcome, .reload)
    }

    // MARK: frozen playback

    private func pollFrozen(at position: Double = 106.77, limit: Int = 20) -> (polls: Int, StalledStartWatch.Progress) {
        for count in 1...limit {
            let progress = watch.pollProgress(position: position)
            guard progress == .wait else { return (count, progress) }
        }
        return (limit, .wait)
    }

    func testMovingPlaybackEndsTheWatch() {
        watch.beginStart()
        XCTAssertEqual(watch.pollProgress(position: 10), .wait)
        XCTAssertEqual(watch.pollProgress(position: 11), .done)
    }

    func testFrozenPlaybackIsNudgedThenReloadedOnce() {
        watch.beginStart()
        let nudge = pollFrozen()
        XCTAssertEqual(nudge.1, .nudge)
        XCTAssertEqual(nudge.polls, StalledStartWatch.frozenPollsBeforeAction + 1, "the first poll has nothing to compare to")
        XCTAssertEqual(pollFrozen().1, .reload)
        watch.beginStart()
        XCTAssertEqual(pollFrozen().1, .nudge)
        XCTAssertEqual(pollFrozen().1, .giveUp)
    }

    func testNudgeThatWorksEndsTheWatch() {
        watch.beginStart()
        XCTAssertEqual(pollFrozen(at: 5).1, .nudge)
        XCTAssertEqual(watch.pollProgress(position: 5.8), .done)
    }

    func testSeekingWhileFrozenKeepsWatching() {
        watch.beginStart()
        XCTAssertEqual(watch.pollProgress(position: 100), .wait)
        XCTAssertEqual(watch.pollProgress(position: 110), .wait)
        XCTAssertEqual(watch.pollProgress(position: 100), .wait)
        XCTAssertEqual(pollFrozen(at: 100).1, .nudge)
    }

    func testBufferingIsNotFrozen() {
        watch.beginStart()
        for _ in 0..<StalledStartWatch.maxProgressPolls {
            XCTAssertEqual(watch.pollProgress(position: nil), .wait)
        }
        XCTAssertEqual(watch.pollProgress(position: nil), .done)
    }
}
