#!/usr/bin/env bash
# Build a Release StreamShadows.app and install it at ${INSTALL_DIR:-/Applications}.
#
#   ./scripts/install.sh [--force] [-- <swift build options>]
#
# - Signs with the "Apple Development" identity (team MJ53Q33F9P) when it is in
#   the keychain, otherwise ad hoc, and verifies the signature.
# - Copies to a staging name in the install folder, then swaps it into place, so
#   the path (and the Dock icon pointing at it) stays the same. The previous copy
#   is kept as StreamShadows.app.previous until the swap succeeds.
# - Refuses to replace a running copy unless --force is given.
# - Never touches preferences, Keychain items or recordings.
# Build output goes to STREAMSHADOWS_BUILD_DIR (default: a temporary folder).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
force=false
if [[ "${1:-}" == --force ]]; then force=true; shift; fi
if [[ "${1:-}" == -- ]]; then shift; fi

install_dir="${INSTALL_DIR:-/Applications}"
app_name="StreamShadows.app"
target="$install_dir/$app_name"
team="MJ53Q33F9P"

build_dir="${STREAMSHADOWS_BUILD_DIR:-}"
cleanup_build=false
if [[ -z "$build_dir" ]]; then
    build_dir="$(mktemp -d "${TMPDIR:-/tmp}/streamshadows-install.XXXXXX")"
    cleanup_build=true
fi
staging_bundle=""
cleanup() {
    [[ -n "$staging_bundle" && -e "$staging_bundle" ]] && rm -rf "$staging_bundle"
    if [[ "$cleanup_build" == true ]]; then rm -rf "$build_dir"; fi
    return 0
}
trap cleanup EXIT

# Refuse early so a long build is not wasted.
running_copy() {
    local exe="$target/Contents/MacOS/StreamShadows"
    [[ -e "$exe" ]] && pgrep -f "^${exe}( |\$)" >/dev/null 2>&1
}
if running_copy && [[ "$force" != true ]]; then
    echo "StreamShadows is running from $target. Quit it first, or pass --force to replace it anyway." >&2
    echo "(A running copy keeps working until you quit it; the new version opens next time.)" >&2
    exit 3
fi

echo "Building Release…"
swift build -c release --scratch-path "$build_dir/swift" "$@"
bin_dir="$(swift build -c release --scratch-path "$build_dir/swift" "$@" --show-bin-path)"

bundle="$build_dir/$app_name"
rm -rf "$bundle"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin_dir/StreamShadows" "$bundle/Contents/MacOS/StreamShadows"
cp Resources/Info.plist "$bundle/Contents/"
cp Resources/AppIcon.icns "$bundle/Contents/Resources/"
plutil -lint "$bundle/Contents/Info.plist" Resources/StreamShadows.entitlements >/dev/null

identity="${CODESIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Apple Development/ && !found {print $2; found=1}' || true)"
fi
if [[ -z "$identity" ]]; then
    identity="-"
    echo "No Apple Development identity found. Signing ad hoc (runs on this Mac only)." >&2
fi
codesign --force --options runtime --sign "$identity" \
    --entitlements Resources/StreamShadows.entitlements "$bundle"
codesign --verify --deep --strict --verbose=2 "$bundle"
if [[ "$identity" != "-" ]]; then
    details="$(codesign -dv "$bundle" 2>&1)"
    [[ "$details" == *"TeamIdentifier=$team"* ]] \
        || { echo "Signed with $identity, but the team is not $team." >&2; exit 1; }
fi
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bundle/Contents/Info.plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$bundle/Contents/Info.plist")"

mkdir -p "$install_dir"
if running_copy && [[ "$force" != true ]]; then
    echo "StreamShadows started from $target during the build. Quit it, or pass --force." >&2
    exit 3
fi

# Copy into the install folder first so the swap is a same-volume rename.
staging_bundle="$install_dir/.$app_name.installing-$$"
rm -rf "$staging_bundle"
ditto "$bundle" "$staging_bundle"
codesign --verify --deep --strict "$staging_bundle"

previous="$target.previous"
if [[ -e "$target" ]]; then
    rm -rf "$previous"
    mv "$target" "$previous"
fi
if mv "$staging_bundle" "$target"; then
    staging_bundle=""
    rm -rf "$previous"
else
    echo "Could not move the new app into place. Restoring the previous copy." >&2
    [[ -e "$previous" ]] && mv "$previous" "$target"
    exit 1
fi

echo "Installed StreamShadows $version ($build) at $target"
echo "Signed: $identity"
