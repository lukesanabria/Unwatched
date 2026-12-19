//
//  TvSponsorBlock.swift
//  UnwatchedTV
//

import Foundation
import UnwatchedShared

/// What the in-app player skips on its own.
///
/// Two sources:
/// - the video's inactive chapters: sponsor segments the iOS app merged in with "show and skip",
///   skipped intros and outros, chapters toggled off. These sync over iCloud with the video.
/// - SponsorBlock, asked directly: the iOS app only merges segments into videos it plays itself,
///   so a video that's only ever watched on the TV would otherwise skip nothing.
///   `SponsorBlockAPI` lives in the iOS target, so this is a small self-contained fetch.
enum TvSponsorBlock {
    static let baseUrl = "https://sponsor.ajay.app/api/skipSegments"

    /// The segment categories the TV skips when `Const.tvSkipSponsorSegments` is on.
    static let skippedCategories: [ChapterCategory] = [.sponsor, .selfpromo]

    /// Shorter than this isn't worth the seek: it would only stutter.
    private static let minimumSkipLength: Double = 1

    /// On unless turned off in the TV's settings.
    static var skipsSponsorSegments: Bool {
        UserDefaults.standard.object(forKey: Const.tvSkipSponsorSegments) as? Bool ?? true
    }

    /// SponsorBlock's skip segments for the video, empty when it has none or can't be reached.
    /// Never throws: skipping is a nicety, playback must not wait on or fail because of it.
    static func segments(for youtubeId: String) async -> [ClosedRange<Double>] {
        var components = URLComponents(string: baseUrl)
        let categories = skippedCategories.compactMap(\.apiName).map { "\"\($0)\"" }.joined(separator: ",")
        components?.queryItems = [
            URLQueryItem(name: "videoID", value: youtubeId),
            URLQueryItem(name: "categories", value: "[\(categories)]")
        ]
        guard let url = components?.url else { return [] }

        do {
            let (data, response) = try await URLSession.app.data(from: url)
            // 404 is SponsorBlock's answer for "no segments for this video"
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let segments = try JSONDecoder().decode([Segment].self, from: data)
            let ranges = segments.compactMap { segment -> ClosedRange<Double>? in
                guard segment.actionType == nil || segment.actionType == "skip",
                      segment.segment.count == 2,
                      segment.segment[1] > segment.segment[0] else { return nil }
                return segment.segment[0]...segment.segment[1]
            }
            Log.chapters.info("SponsorBlock (tvOS): \(ranges.count) segments for \(youtubeId)")
            return ranges
        } catch {
            Log.chapters.info("SponsorBlock (tvOS) failed for \(youtubeId): \(error.localizedDescription)")
            return []
        }
    }

    /// The video's inactive chapters as time ranges.
    static func inactiveChapterRanges(_ chapters: [SendableChapter], duration: Double?) -> [ClosedRange<Double>] {
        chapters.enumerated().compactMap { index, chapter in
            guard !chapter.isActive else { return nil }
            let next = chapters.dropFirst(index + 1).first
            guard let end = chapter.endTime ?? next?.startTime ?? duration,
                  end > chapter.startTime else { return nil }
            return chapter.startTime...end
        }
    }

    /// Sorted, with overlapping and touching ranges joined, so one seek clears back-to-back segments.
    static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var merged = [ClosedRange<Double>]()
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound + 0.5 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged.filter { $0.upperBound - $0.lowerBound >= minimumSkipLength }
    }

    private struct Segment: Decodable {
        let segment: [Double]
        let actionType: String?
    }
}
