#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
app="dist/StreamShadows.app"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
build="$(plutil -extract CFBundleVersion raw Resources/Info.plist)"
allow_adhoc=false
if [[ "${1:-}" == --allow-adhoc ]]; then allow_adhoc=true; shift; fi
tag="${1:-v$version}"
if [[ $# -gt 1 || "$tag" != "v$version" ]]; then
    echo "Expected the release tag v$version for build $build" >&2
    exit 1
fi
cmp Resources/Info.plist "$app/Contents/Info.plist"
if ! grep -Fqx "## $version" CHANGELOG.md; then
    echo "Missing changelog entry for $version" >&2
    exit 1
fi
download_section="$(sed -n '/^## Download for Mac$/,/^## /p' README.md)"
if ! grep -Fq '(https://github.com/ShadowfetchStudio/streamshadows/releases/latest)' <<< "$download_section" ||
    grep -Eq '/releases/(download|tag)/v[0-9]' <<< "$download_section"; then
    echo "The README download section must link to the latest release" >&2
    exit 1
fi
if [[ "$(lipo -archs "$app/Contents/MacOS/StreamShadows")" != arm64 ]]; then
    echo "The Mac release must contain a thin arm64 application executable." >&2
    exit 1
fi
if [[ -e "$app/Contents/Resources/ffmpeg" ]]; then
    lipo -verify_arch arm64 "$app/Contents/Resources/ffmpeg"
fi
codesign --verify --deep --strict --verbose=2 "$app"
if [[ "$allow_adhoc" == false ]]; then
    # Require the same Apple signing team and bundle identity as the installed release.
    requirement='anchor apple generic and certificate leaf[subject.OU] = "MJ53Q33F9P" and identifier "com.shadowfetch.streamshadows"'
    if ! codesign --verify --strict -R="$requirement" "$app"; then
        echo "Release packaging needs the StreamShadows signing identity. Use --allow-adhoc for local verification." >&2
        exit 1
    fi
fi

archive="StreamShadows-$version-mac-arm64.zip"
stage="$(mktemp -d "$PWD/dist/.package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
# Verify the actual signed capabilities, including the absence of unexpected entitlements.
codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert xml1 -o "$stage/signed.plist" -
plutil -convert xml1 -o "$stage/expected.plist" Resources/StreamShadows.entitlements
if ! cmp -s "$stage/expected.plist" "$stage/signed.plist"; then
    echo "Signed capabilities do not match Resources/StreamShadows.entitlements." >&2
    exit 1
fi

ditto -c -k --keepParent "$app" "$stage/$archive"
ditto -x -k "$stage/$archive" "$stage/unpacked"
codesign --verify --deep --strict "$stage/unpacked/StreamShadows.app"
cmp "$app/Contents/MacOS/StreamShadows" "$stage/unpacked/StreamShadows.app/Contents/MacOS/StreamShadows"
(cd "$stage" && shasum -a 256 "$archive" > "$archive.sha256")
mv -f "$stage/$archive" "dist/$archive"
mv -f "$stage/$archive.sha256" "dist/$archive.sha256"
echo "Packaged dist/$archive (build $build)"
cat "dist/$archive.sha256"
