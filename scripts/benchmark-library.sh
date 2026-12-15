#!/usr/bin/env bash
# Compare production Foundation search logic on the same Mac, without file I/O.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-$PWD/.build}/library-bench.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
sourceFile=Sources/StreamShadows/Services/RecordingLibrary.swift
for version in v3.4.0 working; do
    if [[ $version == working ]]; then
        cat "$sourceFile"
    else
        git show "$version:$sourceFile"
    fi | sed '/^enum RecordingLibrary {/,$d' > "$tmp/main.swift"
    cat >> "$tmp/main.swift" <<'SWIFT'
let fixtures = (0..<5000).map { i in
    RecordingItem(url: URL(fileURLWithPath:"/studio/Clip-\((i*137)%5000).mp4"),size:Int64(i*1024),date:Date(timeIntervalSince1970: Double(i)),partial:false)
}
for _ in 0..<3 {
    let start = ContinuousClock.now
    var count = 0
    // INIT
    for q in ["C","Cl","Cli","Clip","Clip-","Clip-1","Clip-15","Clip-155"] {
        let filter = LibraryFilter(query:q, order:.name)
        count += LibraryResults(items: fixtures, filter:filter).visible.count
    }
    print("LIBRARY",count,start.duration(to:.now))
}
SWIFT
    if [[ $version == working ]]; then
        sed -i '' -e 's|// INIT|let index = LibraryIndex(fixtures, order: .name)|' \
            -e 's/LibraryResults(items: fixtures/LibraryResults(index: index/' "$tmp/main.swift"
    fi
    swiftc -O "$tmp/main.swift" -o "$tmp/bench"
    echo "$version"
    "$tmp/bench"
done
