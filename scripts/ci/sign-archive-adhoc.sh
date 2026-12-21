#!/bin/bash
# Signs an unsigned .xcarchive ad hoc ("-"), giving every bundle the entitlements it ships with.
#
#   scripts/ci/sign-archive-adhoc.sh <archive> <ios|macos> <team id>
#
# Why: the TestFlight workflows archive with signing turned off, because automatic signing at
# archive time wants a development profile, and that needs a registered device. The export step
# re-signs everything for the App Store, but it takes each bundle's entitlements from the archive,
# so each bundle is signed here with its entitlements first.
set -euo pipefail

archive="$1"
platform="$2"
team="$3"
repo="$(cd "$(dirname "$0")/../.." && pwd)"

app=$(find "$archive/Products/Applications" -maxdepth 1 -name "*.app" | head -1)
[ -n "$app" ] || { echo "::error::No app in $archive"; exit 1; }

if [ "$platform" = "macos" ]; then
  plist_of() { echo "$1/Contents/Info.plist"; }
  runtime=(--options runtime)
else
  plist_of() { echo "$1/Info.plist"; }
  runtime=()
fi

work="$(mktemp -d)"

# Source entitlements file for a bundle ID, or nothing for bundles without one.
entitlements_source() {
  case "$1" in
    com.lukesanabria.Unwatched)
      if [ "$platform" = "macos" ]; then
        echo "$repo/Unwatched/Unwatched/Unwatched.entitlements"
      else
        echo "$repo/Unwatched/Unwatched/Unwatched-iOS.entitlements"
      fi ;;
    *.ShareExtension) echo "$repo/Unwatched/UnwatchedShareExtension/UnwatchedShareExtension.entitlements" ;;
    *.watchkitapp) echo "$repo/Unwatched/watchOS/watchOS.entitlements" ;;
    *) ;;
  esac
}

# Writes the resolved entitlements for a bundle to stdout's path argument.
make_entitlements() {
  local bundle_id="$1" out="$2" src
  src=$(entitlements_source "$bundle_id")
  if [ -n "$src" ]; then
    sed -e "s/\$(TeamIdentifierPrefix)/${team}./g" -e "s/\$(CFBundleIdentifier)/${bundle_id}/g" "$src" > "$out"
  else
    plutil -create xml1 "$out"
  fi
  pb() { /usr/libexec/PlistBuddy -c "$1" "$out" >/dev/null 2>&1 || true; }
  if [ "$platform" = "macos" ]; then
    # Sandboxed like ENABLE_APP_SANDBOX would make them; the App Store requires it on macOS.
    pb "Add :com.apple.security.app-sandbox bool true"
    case "$bundle_id" in
      *.UnwatchedSafariExtension) pb "Add :com.apple.security.network.client bool true" ;;
    esac
    pb "Delete :aps-environment"
    pb "Set :com.apple.developer.aps-environment production"
    pb "Add :com.apple.application-identifier string ${team}.${bundle_id}"
  else
    # macOS-only keys
    pb "Delete :com.apple.developer.aps-environment"
    pb "Delete :com.apple.security.app-sandbox"
    pb "Delete :com.apple.security.files.user-selected.read-only"
    pb "Delete :com.apple.security.network.client"
    pb "Set :aps-environment production"
    pb "Add :application-identifier string ${team}.${bundle_id}"
  fi
  pb "Add :com.apple.developer.team-identifier string ${team}"
  # CLOUDKIT_ENVIRONMENT=Development points CloudKit at the development database (used by the
  # schema bootstrap build). Unset, distribution builds use production.
  if [ -n "${CLOUDKIT_ENVIRONMENT:-}" ] && grep -q "icloud-container-identifiers" "$out"; then
    pb "Add :com.apple.developer.icloud-container-environment string ${CLOUDKIT_ENVIRONMENT}"
  fi
}

# Deepest bundles first, so each container is signed after what it holds.
while IFS= read -r item; do
  if [ -d "$item" ] && [ -f "$(plist_of "$item")" ] && { [[ "$item" == *.appex ]] || [[ "$item" == *.app ]]; }; then
    bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$(plist_of "$item")")
    ent="$work/$bundle_id.entitlements"
    make_entitlements "$bundle_id" "$ent"
    echo "Signing $bundle_id ($(basename "$item"))"
    codesign --force --sign - --timestamp=none ${runtime[@]+"${runtime[@]}"} --entitlements "$ent" "$item"
  else
    echo "Signing $(basename "$item")"
    codesign --force --sign - --timestamp=none ${runtime[@]+"${runtime[@]}"} "$item"
  fi
done < <(
  find "$app" -mindepth 1 \( -name "*.framework" -o -name "*.dylib" -o -name "*.appex" -o -name "*.app" -o -name "*.xpc" \) -print \
    | awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-
)

bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$(plist_of "$app")")
ent="$work/app.entitlements"
make_entitlements "$bundle_id" "$ent"
echo "Signing $bundle_id ($(basename "$app"))"
codesign --force --sign - --timestamp=none ${runtime[@]+"${runtime[@]}"} --entitlements "$ent" "$app"

codesign -d --entitlements - --xml "$app" > "$work/signed.plist"
plutil -p "$work/signed.plist"
grep -q "com.apple.developer.icloud-container-identifiers" "$work/signed.plist" \
  || { echo "::error::The archived app has no iCloud entitlements"; exit 1; }
codesign --verify --deep --strict "$app"
echo "Signed $app"
