#!/usr/bin/env bash
# Copy a built StreamShadows.app as an isolated QA app for launch measurements.
#
#   ./scripts/make-qa-app.sh <StreamShadows.app> <destination folder> [bundle id suffix]
#
# The copy gets CFBundleIdentifier com.shadowfetch.streamshadows.<suffix> (default "qa")
# and an ad hoc signature. Keychain service names follow the bundle identifier
# (KeychainStore.appService), so the copy has its own preferences and Keychain
# items and never reads the owner's stream keys. The source app is not changed.
set -euo pipefail

source_app="${1:?Usage: $0 <StreamShadows.app> <destination folder> [suffix]}"
destination="${2:?Usage: $0 <StreamShadows.app> <destination folder> [suffix]}"
suffix="${3:-qa}"
[[ "$suffix" =~ ^[a-z0-9-]+$ ]] || { echo "Suffix must be lowercase letters, digits or hyphens" >&2; exit 2; }
cd "$(dirname "${BASH_SOURCE[0]}")/.."

mkdir -p "$destination"
qa="$destination/StreamShadows QA.app"
rm -rf "$qa"
ditto "$source_app" "$qa"
plutil -replace CFBundleIdentifier -string "com.shadowfetch.streamshadows.$suffix" "$qa/Contents/Info.plist"
plutil -replace CFBundleName -string "StreamShadows QA" "$qa/Contents/Info.plist"
codesign --force --options runtime --sign - --entitlements Resources/StreamShadows.entitlements "$qa"
codesign --verify --deep --strict "$qa"
echo "$qa ($(plutil -extract CFBundleIdentifier raw "$qa/Contents/Info.plist"))"
