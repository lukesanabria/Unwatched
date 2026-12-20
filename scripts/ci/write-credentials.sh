#!/bin/sh
# credentials.swift is gitignored (see credentials.swift.example). CI writes one so the shared
# framework compiles. YOUTUBE_API_KEY is optional: the TV app plays through InnerTube without it.
set -eu
file="UnwatchedShared/UnwatchedShared/credentials.swift"
[ -f "$file" ] && exit 0
cat > "$file" <<SWIFT
import Foundation

public struct Credentials {
    public static let youtubeApiKey: String = "${YOUTUBE_API_KEY:-}"
    public static let unwatchedPremiumApiKey: String = "${YOUTUBE_API_KEY:-}"
    public static let analyticsEndpoint: String = ""
    public static let analyticsSecret: String = ""
}
SWIFT
