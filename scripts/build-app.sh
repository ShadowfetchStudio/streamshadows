#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
config="${1:-release}"
case "$config" in
    debug|release) ;;
    *) echo "Usage: $0 [debug|release] [--bundle-ffmpeg] [-- <swift build options>]" >&2; exit 2 ;;
esac
if [[ $# -gt 0 ]]; then shift; fi
bundle_ffmpeg=false
if [[ "${1:-}" == --bundle-ffmpeg ]]; then bundle_ffmpeg=true; shift; fi
if [[ $# -gt 0 ]]; then
    if [[ "$1" != -- ]]; then echo "Expected -- before swift build options" >&2; exit 2; fi
    shift
fi

swift build -c "$config" "$@"
bin_dir="$(swift build -c "$config" "$@" --show-bin-path)"
dist="${STREAMSHADOWS_DIST_DIR:-$PWD/dist}"
mkdir -p "$dist"
dist="$(cd "$dist" && pwd)"
stage="$(mktemp -d "$dist/.build-app.XXXXXXXX")"
app="$stage/StreamShadows.app"
previous="$stage/previous.app"
cleanup() {
    if [[ -d "$previous" && ! -e "$dist/StreamShadows.app" ]]; then
        mv "$previous" "$dist/StreamShadows.app" || return 1
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin_dir/StreamShadows" "$app/Contents/MacOS/StreamShadows"
cp Resources/Info.plist "$app/Contents/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist" Resources/StreamShadows.entitlements

identity="${CODESIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ && !found {print $2; found=1}' || true)"
fi
if [[ -z "$identity" ]]; then
    identity="-"
    echo "No Apple Development signing identity available. Using an ad-hoc signature for local testing." >&2
fi

sign_options=(--force --options runtime --sign "$identity")
if [[ "$bundle_ffmpeg" == true ]]; then
    ffmpeg_path="$(command -v ffmpeg)" || { echo "Requested FFmpeg executable is missing from PATH" >&2; exit 1; }
    install -m 755 "$ffmpeg_path" "$app/Contents/Resources/ffmpeg"
    codesign "${sign_options[@]}" "$app/Contents/Resources/ffmpeg"
fi
codesign "${sign_options[@]}" --entitlements Resources/StreamShadows.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"

if [[ -e "$dist/StreamShadows.app" ]]; then mv "$dist/StreamShadows.app" "$previous"; fi
mv "$app" "$dist/StreamShadows.app"
echo "Built $dist/StreamShadows.app"
