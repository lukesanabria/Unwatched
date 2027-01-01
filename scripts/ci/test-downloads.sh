#!/bin/bash
# Runs the unit tests that need neither the app nor a simulator: why a download failed and what happens next,
# and the original audio track choice. Copies those sources into a throwaway Swift package whose module is
# called UnwatchedShared, so the same test files also work in the Xcode test target.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
shared="$root/UnwatchedShared/UnwatchedShared"
package="$(mktemp -d)"
trap 'rm -rf "$package"' EXIT

mkdir -p "$package/Sources/UnwatchedShared" "$package/Tests/UnwatchedSharedTests"
cp "$shared/Controller/VideoDownloads/VideoDownloadFailure.swift" \
   "$shared/Controller/VideoDownloads/VideoDownloadErrorCode.swift" \
   "$shared/Controller/VideoDownloads/VideoDownloadRecovery.swift" \
   "$shared/Controller/VideoDownloads/VideoDownloadStore.swift" \
   "$shared/InnerTube/Core/InnerTubeModels.swift" \
   "$shared/InnerTube/Core/ITVideo.swift" \
   "$shared/InnerTube/Core/CaptionTrack.swift" \
   "$shared/InnerTube/HLS/OriginalAudio.swift" \
   "$package/Sources/UnwatchedShared/"
cp "$root/Unwatched/UnwatchedUITests/VideoDownloadFailureTests.swift" \
   "$root/Unwatched/UnwatchedUITests/VideoDownloadRecoveryTests.swift" \
   "$root/Unwatched/UnwatchedUITests/OriginalAudioTests.swift" \
   "$package/Tests/UnwatchedSharedTests/"

cat > "$package/Sources/UnwatchedShared/Log.swift" <<'SWIFT'
import OSLog

enum Log {
    static let player = Logger(subsystem: "tests", category: "player")
}
SWIFT

cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UnwatchedShared",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "UnwatchedShared"),
        .testTarget(name: "UnwatchedSharedTests", dependencies: ["UnwatchedShared"])
    ],
    swiftLanguageModes: [.v5]
)
SWIFT

swift test --package-path "$package"
