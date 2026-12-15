#!/usr/bin/env bash
# Build, package and test on this Mac. This script does not push or upload.
# --extended also exercises every preset, moving sources and a constrained uplink.
set -euo pipefail
cd "$(dirname "$0")/.."
extended=false
if [[ "$#" == 1 && "$1" == "--extended" ]]; then
    extended=true
elif [[ "$#" != 0 ]]; then
    echo "Usage: $0 [--extended]" >&2
    exit 2
fi
for tool in ffmpeg ffprobe swift codesign ditto openssl; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done

version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
name="StreamShadows-$version-mac-arm64.zip"
checks="$PWD/.build/release-checks"
dist="${STREAMSHADOWS_DIST_DIR:-$PWD/dist}"
mkdir -p "$checks" "$dist"
dist="$(cd "$dist" && pwd)"
export STREAMSHADOWS_TEST_DIRECTORY="${STREAMSHADOWS_TEST_DIRECTORY:-$checks/media}"
mkdir -p "$STREAMSHADOWS_TEST_DIRECTORY"
unset UPDATE_STUDIO_IMAGES
if [[ "$extended" == true ]]; then
    export STREAMSHADOWS_STRESS=1 STREAMSHADOWS_MOTION_BENCHMARK=1
    export STREAMSHADOWS_ENDURANCE_SECONDS="${STREAMSHADOWS_ENDURANCE_SECONDS:-8}"
    export STREAMSHADOWS_UPLINK=1 STREAMSHADOWS_UPLINK_RESTART=1
    export STREAMSHADOWS_UPLINK_SECONDS=180 STREAMSHADOWS_UPLINK_PROFILE=congested
    export STREAMSHADOWS_UPLINK_ENCODER=h264_videotoolbox STREAMSHADOWS_UPLINK_PRESET=1080p30
    export STREAMSHADOWS_UPLINK_REPORT="$checks/congested.json"
fi

# Snapshot source and test inputs before the compiler starts.
shasum -a 256 Package.swift Resources/{AppIcon.icns,Info.plist,StreamShadows.entitlements} \
    scripts/*.sh docs/images/studio-*.png > "$checks/verified-files.sha256"
find Sources Tests -name '*.swift' -print0 | xargs -0 shasum -a 256 >> "$checks/verified-files.sha256"

./scripts/build-app.sh release
./scripts/package-release.sh "v$version"
(cd "$dist" && shasum -a 256 -c "$name.sha256")
# Exercise the executable we actually distribute, without creating a studio
# window or using the user's saved settings, inputs or destinations.
unpacked="$(mktemp -d "$checks/launch.XXXXXXXX")"
trap 'rm -rf "$unpacked"' EXIT
ditto -x -k "$dist/$name" "$unpacked"
codesign --verify --deep --strict "$unpacked/StreamShadows.app"
"$unpacked/StreamShadows.app/Contents/MacOS/StreamShadows" --check-encoder | tee "$checks/encoders.log"
grep -q '^h264_videotoolbox passed ' "$checks/encoders.log"
grep -q '^libx264 passed ' "$checks/encoders.log"
shasum -a 256 "$dist/StreamShadows.app/Contents/MacOS/StreamShadows" "$dist/$name" "$dist/$name.sha256" >> "$checks/verified-files.sha256"

# The prior signed release can be supplied as an app or extracted from a local
# archive. Keep all replacements inside the disposable test directory.
previous="${STREAMSHADOWS_TEST_OLD_APP:-}"
if [[ -z "$previous" ]]; then
    old_version="$(awk -v tag="$version" '/^## [0-9]+\.[0-9]+\.[0-9]+$/ { if (found) {print $2; exit} if ($2 == tag) found=1 }' CHANGELOG.md)"
    old_archive="StreamShadows-$old_version-mac-arm64.zip"
    if [[ -n "$old_version" && -f "dist/$old_archive" && -f "dist/$old_archive.sha256" ]]; then
        (cd dist && shasum -a 256 -c "$old_archive.sha256")
        ditto -x -k "dist/$old_archive" "$unpacked/previous"
        previous="$unpacked/previous/StreamShadows.app"
    elif [[ -d "dist/rollback-before-$version/StreamShadows.app" ]]; then
        previous="$PWD/dist/rollback-before-$version/StreamShadows.app"
    fi
fi
if [[ -n "$previous" ]]; then
    [[ -d "$previous" ]] || { echo "Previous signed bundle unavailable" >&2; exit 1; }
    export STREAMSHADOWS_TEST_OLD_APP="$previous" STREAMSHADOWS_TEST_NEW_ZIP="$dist/$name"
else
    echo "No previous signed release found. Set STREAMSHADOWS_TEST_OLD_APP to rehearse the upgrade." >&2
fi

swift test -c release 2>&1 | tee "$checks/tests.log"
grep -q "Test Suite 'All tests' passed" "$checks/tests.log"
if [[ -n "${STREAMSHADOWS_TEST_OLD_APP:-}" && -n "${STREAMSHADOWS_TEST_NEW_ZIP:-}" ]]; then
    grep -Fq " testUpgradeFixtureReplacesOnlyTestCopyAndKeepsPreviousBundle]' passed" "$checks/tests.log"
fi
if [[ -n "${STREAMSHADOWS_VERIFY_GITHUB_VERSION:-}" ]]; then
    grep -Fq " testPublicUpdateMatchesApprovedVersion]' passed" "$checks/tests.log"
fi
if [[ "$extended" == true ]]; then
    grep -q '^MOTION ' "$checks/tests.log"
    if grep -E "Test Case .* skipped" "$checks/tests.log" | grep -Ev "testUpgradeFixture|testPublicUpdate"; then
        echo "Extended verification skipped a required test" >&2
        exit 1
    fi
    grep -q 'ENDURANCE cycle=' "$checks/tests.log"
    for test in testExtendedMatrix testSoftwarePresetMatrix testDecodedLoopbackLatency testSoftwareDecodedLoopbackLatency; do
        grep -Fq " $test]' passed" "$checks/tests.log"
    done
    grep -q '^UPLINK h264_videotoolbox 1080p30 .* congested ' "$checks/tests.log"
    grep -q '^UPLINK h264_videotoolbox 720p30 .* slowPeer ' "$checks/tests.log"
fi
# Check that the inputs and the signed output stayed unchanged while testing.
shasum -a 256 -c "$checks/verified-files.sha256"
codesign --verify --deep --strict "$dist/StreamShadows.app"
(cd "$dist" && shasum -a 256 -c "$name.sha256")
echo "Local checks passed for $name. See $checks/tests.log."
