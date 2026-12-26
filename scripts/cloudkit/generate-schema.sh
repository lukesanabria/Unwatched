#!/bin/bash
# Builds the UnwatchedShared framework for macOS and runs GenerateSchema.swift against it, which
# writes cloudkit/schema.ckdb from the SwiftData models. Needs Xcode 26 or later (no signing).
#   scripts/cloudkit/generate-schema.sh [output.ckdb]
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${1:-cloudkit/schema.ckdb}"
build="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/unwatched-schema-build"
scripts/ci/write-credentials.sh
xcodebuild build -project UnwatchedShared/UnwatchedShared.xcodeproj -target UnwatchedShared \
  -configuration Release -sdk macosx SYMROOT="$build" CODE_SIGNING_ALLOWED=NO -quiet
frameworks="$build/Release"
xcrun swiftc -F "$frameworks" -framework UnwatchedShared -Xlinker -rpath -Xlinker "$frameworks" \
  scripts/cloudkit/GenerateSchema.swift -o "$build/generate-schema"
mkdir -p "$(dirname "$out")"
"$build/generate-schema" "$out"
