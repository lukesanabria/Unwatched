//
//  OriginalAudioTests.swift
//  UnwatchedUITests
//

import XCTest
@testable import UnwatchedShared

final class OriginalAudioTests: XCTestCase {

    /// Track names as YouTube's HLS masters list them.
    func testAutoDubbedVideoPicksTheOriginal() {
        let names = ["العربية - dubbed-auto", "American English - dubbed-auto", "es-US - original"]
        XCTAssertEqual(OriginalAudio.index(in: names), 2)
    }

    func testHumanDubsPickTheOriginal() {
        XCTAssertEqual(OriginalAudio.index(in: ["English - dubbed", "Español - original", "Français - dubbed"]), 1)
    }

    func testOriginalWinsOverADescriptiveTrack() {
        XCTAssertEqual(OriginalAudio.index(in: ["English - descriptive", "English - original"]), 1)
    }

    func testOnlyUndubbedTrackIsTheOriginal() {
        XCTAssertEqual(OriginalAudio.index(in: ["English - dubbed-auto", "Español"]), 1)
    }

    func testUnlabelledTracksAreLeftToThePlayer() {
        XCTAssertNil(OriginalAudio.index(in: ["English", "Español"]))
        XCTAssertNil(OriginalAudio.index(in: ["English - dubbed", "Français - dubbed"]))
        XCTAssertNil(OriginalAudio.index(in: []))
    }

    func testAdaptiveAudioPrefersTheOriginal() {
        let dub = audio("xtags=acont%3Ddubbed-auto%3Alang%3Den-US", bitrate: 140_000)
        let original = audio("xtags=acont%3Doriginal%3Alang%3Des-US", bitrate: 129_000)
        XCTAssertEqual(info([dub, original]).bestAdaptiveAudioURL, original.url)
        XCTAssertEqual(info([original, dub]).bestAdaptiveAudioURL, original.url)
    }

    func testAdaptiveAudioWithoutMarkerPicksTheBestBitrate() {
        let low = audio("itag=139", bitrate: 48_000)
        let high = audio("itag=140", bitrate: 129_000)
        XCTAssertEqual(info([low, high]).bestAdaptiveAudioURL, high.url)
    }

    private func audio(_ query: String, bitrate: Int) -> VideoFormat {
        VideoFormat(
            label: "medium", width: 0, height: 0, fps: 30, mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
            url: URL(string: "https://example.com/videoplayback?\(query)"), bitrate: bitrate
        )
    }

    private func info(_ formats: [VideoFormat]) -> PlayerInfo {
        PlayerInfo(
            video: ITVideo(id: "id", title: "", channelTitle: ""), formats: formats, hlsURL: nil, dashURL: nil,
            captionTracks: [], trackingURLs: nil, endCards: [], originalAudioLanguage: "es"
        )
    }
}
