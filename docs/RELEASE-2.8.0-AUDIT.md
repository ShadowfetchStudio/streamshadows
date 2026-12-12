# StreamShadows 2.8.0 (Build 27) — Audit & Verification Record

- **Target platform:** macOS 14+ on Apple Silicon (`arm64`)
- **Verified hardware:** Apple Silicon Mac, macOS 27.2.1 (`arm64`), Swift 6.4

## Component Coverage Matrix

| Component | Review | Improvements | Verification Evidence |
|---|---|---|---|
| `Sources/StreamShadows/UI/StudioStyle.swift` | Reviewed | Color-neutral Apple Pro Dark (`#161618`/`#222225`) & Light (`#F5F5F7`/`#FFFFFF`), System Blue/Green/Amber/Red tokens, `StudioAppearance` enum | `StudioSnapshotTests` (all 6 PNGs visually inspected) |
| `Sources/StreamShadows/UI/ContentView.swift` | Reviewed | Apple System Blue squircle header emblem, crisp `20pt` title, continuous corner geometry | `StudioSnapshotTests` (`studio-dark.png`, `studio-light.png`) |
| `Sources/StreamShadows/UI/Components/BroadcastStrip.swift` | Reviewed | Apple System Green `healthyInk` for live healthy status | `StudioSnapshotTests` (`studio-dark.png`, `studio-uplink-limited.png`) |
| `Sources/StreamShadows/UI/Components/LevelMeterView.swift` | Reviewed | Broadcast green → amber → red peak segments (`cornerRadius: 2`) | `StudioSnapshotTests` (`studio-dark.png`, `studio-light.png`) |
| `Sources/StreamShadows/UI/Components/InspectorSidebar.swift` | Reviewed | Added **Appearance** (`System` / `Light` / `Dark`) segmented control in Output tab | `StudioSnapshotTests`, `testStudioAppearancePersistsAcrossLaunches` |
| `Sources/StreamShadows/ViewModels/StreamViewModel.swift` & `StreamShadowsApp.swift` | Reviewed | Persisted `studioAppearance` preference (`UserDefaults`), applied `.preferredColorScheme` live | `testStudioAppearancePersistsAcrossLaunches`, live launch check |
| `Services/*` (Capture, AudioMixer, VideoToolboxEncoder, RTMPStreamer, LocalRecorder, KeychainStore) | Reviewed | Preserved verified 2.7.1 Wi-Fi pacing, hardware VideoToolbox pipeline, audio timing, and `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` Keychain isolation | Full `swift test` suite (142 executed, 0 failures) |
| Packaging & Local Install (`scripts/build-app.sh`, `Resources/Info.plist`, `/Applications/StreamShadows.app`) | Reviewed | Bumped `2.8.0` (build `27`), signed with Apple Development identity, backed up `2.7.1`, installed and verified live | `codesign --verify --deep --strict`, `plutil`, live launch check |
