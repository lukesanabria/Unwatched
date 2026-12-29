//
//  OriginalAudio.swift
//  UnwatchedShared
//

#if !os(watchOS)
import AVFoundation

/// Tells a video's original audio from its dubs.
///
/// YouTube's HLS masters list every track with `DEFAULT=NO,AUTOSELECT=YES`, so AVPlayer picks the one in the
/// device's language: the English dub of a Spanish video on an English Apple TV. Only YouTube's own label says
/// which is which: "es-US - original", "English - dubbed", "American English - dubbed-auto".
public enum OriginalAudio {
    /// The labelled original, else the only track not labelled a dub. Nil when the labels don't say.
    public static func index(in names: [String]) -> Int? {
        if let original = names.firstIndex(where: { hasLabel("original", $0) }) { return original }
        let undubbed = names.indices.filter { !hasLabel("dubbed", names[$0]) && !hasLabel("dubbed-auto", names[$0]) }
        return undubbed.count == 1 ? undubbed.first : nil
    }

    /// Nil leaves the choice to AVPlayer.
    public static func option(in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        guard group.options.count > 1 else { return nil }
        return index(in: group.options.map(name)).map { group.options[$0] }
    }

    /// Selects the original on an item that isn't playing yet, so no dub is heard first. A later choice in the
    /// player's audio menu replaces it.
    @MainActor
    public static func select(for item: AVPlayerItem) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              let option = option(in: group) else { return }
        Log.player.info("original audio: \(option.displayName)")
        item.select(option, in: group)
    }

    /// What to save for a download, which otherwise keeps the track in the device's language.
    public static func mediaSelection(for asset: AVAsset) async -> AVMediaSelection? {
        guard let group = try? await asset.loadMediaSelectionGroup(for: .audible),
              let option = option(in: group),
              let preferred = try? await asset.load(.preferredMediaSelection),
              let selection = preferred.mutableCopy() as? AVMutableMediaSelection else { return nil }
        selection.select(option, in: group)
        return selection
    }

    /// The manifest's `NAME`. `displayName` is only the language, without YouTube's label.
    private static func name(of option: AVMediaSelectionOption) -> String {
        option.commonMetadata.first { $0.commonKey == .commonKeyTitle }?.stringValue ?? option.displayName
    }

    private static func hasLabel(_ label: String, _ name: String) -> Bool {
        name.lowercased().hasSuffix(" - " + label)
    }
}
#endif
