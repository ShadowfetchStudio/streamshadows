import Security
import XCTest
@testable import StreamShadows

final class StreamingPlatformsTests: XCTestCase {
    private final class MemoryKeys: StreamKeyStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var store: [StreamingPlatform: String] = [:]
        var loadCalls = 0

        init(_ initial: [StreamingPlatform: String] = [:]) {
            store = initial
        }

        func loadStreamKey(for platform: StreamingPlatform) -> String {
            lock.withLock {
                loadCalls += 1
                return store[platform] ?? ""
            }
        }

        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus {
            lock.withLock {
                let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    store.removeValue(forKey: platform)
                } else {
                    store[platform] = trimmed
                }
                return errSecSuccess
            }
        }
    }

    @MainActor
    func testCatalogIntegrityForAllNativePlatforms() throws {
        let all = StreamingPlatform.allCases
        XCTAssertEqual(all.count, 17)
        XCTAssertEqual(Set(all.map(\.rawValue)).count, all.count)
        XCTAssertEqual(Set(all.map(\.displayName)).count, all.count)
        XCTAssertEqual(StreamingPlatform.defaultVisible, [.youtube, .twitch, .x, .custom])

        let grouped = StreamingPlatform.grouped(all).flatMap(\.1)
        XCTAssertEqual(Set(grouped), Set(all))
        XCTAssertEqual(grouped.count, all.count)

        for platform in all {
            XCTAssertFalse(platform.displayName.isEmpty)
            XCTAssertFalse(platform.monogram.isEmpty)
            XCTAssertFalse(platform.setupHint.isEmpty)
            XCTAssertTrue(platform.accentHex.hasPrefix("#") && platform.accentHex.count == 7,
                          "Invalid accentHex for \(platform.rawValue): \(platform.accentHex)")
            XCTAssertNotNil(UInt32(platform.accentHex.dropFirst(), radix: 16))

            if !platform.requiresAssignedServer {
                let config = StreamDestinationConfig(platform: platform, isEnabled: true, streamKey: "test-key")
                XCTAssertTrue(config.hasValidIngestURL, "\(platform.rawValue) defaultIngestURL must be valid")
                XCTAssertTrue(config.isReadyToStream)
                XCTAssertTrue(platform.defaultIngestURL.hasSuffix("/"),
                              "\(platform.rawValue) defaultIngestURL should end with /")
            }

            if platform == .custom {
                XCTAssertNil(platform.dashboardURL)
            } else {
                let url = try XCTUnwrap(platform.dashboardURL, "\(platform.rawValue) should have a dashboardURL")
                XCTAssertEqual(url.scheme, "https")
                XCTAssertNotNil(url.host)
            }

            // Ensure PlatformBadge color resolution succeeds for every platform.
            _ = PlatformBadge.colors(for: platform)
        }
    }

    func testPublishingProfileRespectsPlatformLimitsAndIntersection() {
        // Uncapped destinations keep full preset.
        let standard = PublishingProfile(preset: .p1080_60, platforms: [.youtube, .twitch, .kick], latencyMode: .ultraLow)
        XCTAssertEqual(standard.fps, 60)
        XCTAssertEqual(standard.videoKbps, 6_000)
        XCTAssertEqual(standard.audioKbps, 160)
        XCTAssertEqual(standard.keyframeSeconds, 1)
        XCTAssertTrue(standard.adjustments.isEmpty)
        XCTAssertTrue(standard.warnings.isEmpty)

        // X solo: 30 fps at 1080p60, 128k audio, 3s keyframe; 720p60 stays 60 fps.
        let x1080 = PublishingProfile(preset: .p1080_60, platforms: [.x], latencyMode: .ultraLow)
        XCTAssertEqual(x1080.fps, 30)
        XCTAssertEqual(x1080.audioKbps, 128)
        XCTAssertEqual(x1080.keyframeSeconds, 3)
        XCTAssertEqual(x1080.adjustments.count, 1)

        let x720 = PublishingProfile(preset: .p720_60, platforms: [.x], latencyMode: .ultraLow)
        XCTAssertEqual(x720.fps, 60)
        XCTAssertEqual(x720.audioKbps, 128)
        XCTAssertEqual(x720.keyframeSeconds, 3)

        // LinkedIn: 30 fps even at 720p60, 6000 kbps cap, 128k audio, 1080p height warning at 1440p.
        let linkedin1440 = PublishingProfile(preset: .p1440_60, platforms: [.linkedin], latencyMode: .balanced)
        XCTAssertEqual(linkedin1440.fps, 30)
        XCTAssertEqual(linkedin1440.videoKbps, 6_000)
        XCTAssertEqual(linkedin1440.audioKbps, 128)
        XCTAssertEqual(linkedin1440.keyframeSeconds, 2)
        XCTAssertEqual(linkedin1440.adjustments.count, 2)
        XCTAssertEqual(linkedin1440.warnings.count, 1)

        let linkedin720 = PublishingProfile(preset: .p720_60, platforms: [.linkedin], latencyMode: .ultraLow)
        XCTAssertEqual(linkedin720.fps, 30)

        // Picarto: 3,500 kbps video cap; CHZZK: 1s keyframe even in Balanced mode.
        let multi = PublishingProfile(preset: .p1440_60,
                                      platforms: [.youtube, .picarto, .chzzk, .facebook, .tiktok],
                                      latencyMode: .balanced)
        XCTAssertEqual(multi.fps, 60)
        XCTAssertEqual(multi.videoKbps, 3_500)
        XCTAssertEqual(multi.audioKbps, 128)
        XCTAssertEqual(multi.keyframeSeconds, 1)
        XCTAssertFalse(multi.notes(for: .picarto).isEmpty)
        XCTAssertFalse(multi.notes(for: .tiktok).isEmpty)
        XCTAssertFalse(multi.notes(for: .facebook).isEmpty)

        // Two-pass adjustments never emit contradictory bitrate caps when multiple capped services are enabled.
        let stacked = PublishingProfile(preset: .p1440_60, platforms: [.facebook, .linkedin, .picarto], latencyMode: .balanced)
        XCTAssertEqual(stacked.videoKbps, 3_500)
        XCTAssertEqual(stacked.fps, 30)
        for note in stacked.adjustments where note.message.contains("kbps") {
            XCTAssertTrue(note.message.contains("3,500 kbps"), "Unexpected contradictory bitrate note: \(note.message)")
        }
        let dualFPS = PublishingProfile(preset: .p1080_60, platforms: [.x, .linkedin], latencyMode: .ultraLow)
        XCTAssertEqual(dualFPS.fps, 30)
        XCTAssertEqual(dualFPS.adjustments.filter { $0.message.contains("30 fps") }.count, 2)
    }

    func testFFmpegArgumentsApplyProfileBitrateCap() throws {
        let args = RTMPStreamer.buildFFmpegArguments(
            videoPipePath: "v", audioPipePath: "a",
            preset: .p1080_60, encoder: .softwareX264,
            destinationURLs: ["rtmp://127.0.0.1/live/picarto"],
            platforms: [.picarto], latencyMode: .balanced, useNativeVideoToolbox: false
        )
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        XCTAssertEqual(value("-b:v"), "3500k")
        XCTAssertEqual(value("-minrate"), "3500k")
        XCTAssertEqual(value("-maxrate"), "3500k")
        XCTAssertEqual(value("-bufsize"), "7000k")
    }

    @MainActor
    func testAddRemovePersistAndRestoreVisibleDestinations() throws {
        let suite = "StreamShadowsPlatforms-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keys = MemoryKeys([.rumble: "rumble-legacy-key"])
        let vm = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())

        // Default 4 visible + Rumble surfaced because it already has a stored Keychain key.
        XCTAssertEqual(vm.visiblePlatforms, [.youtube, .twitch, .x, .custom, .rumble])
        XCTAssertEqual(vm.addablePlatforms.count, StreamingPlatform.allCases.count - 5)

        // Add Kick, configure a key and enable it.
        vm.addDestination(.kick)
        XCTAssertTrue(vm.visiblePlatforms.contains(.kick))
        var kick = try XCTUnwrap(vm.destinations.first { $0.platform == .kick })
        XCTAssertFalse(kick.isEnabled, "Adding a destination must not enable it automatically")
        kick.isEnabled = true
        kick.streamKey = "kick-secret-key"
        vm.updateDestination(kick)
        vm.flushPendingDestinationSaves()

        // Reload in a fresh ViewModel and verify order + key + state persisted.
        let reloaded = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(reloaded.visiblePlatforms, [.youtube, .twitch, .x, .custom, .rumble, .kick])
        let reloadedKick = try XCTUnwrap(reloaded.destinations.first { $0.platform == .kick })
        XCTAssertTrue(reloadedKick.isEnabled)
        XCTAssertEqual(reloadedKick.streamKey, "kick-secret-key")

        // Removing Kick turns it off, deletes its Keychain key, and hides it.
        reloaded.removeDestination(.kick)
        XCTAssertFalse(reloaded.visiblePlatforms.contains(.kick))
        XCTAssertEqual(keys.loadStreamKey(for: .kick), "")
        XCTAssertNil(defaults.object(forKey: "dest_enabled_kick"))
        XCTAssertNil(defaults.object(forKey: "dest_url_kick"))

        let afterRemove = StreamViewModel(defaults: defaults, keychain: keys, serverKeychain: TestKeys(), browserKeychain: TestWidgetStore())
        XCTAssertFalse(afterRemove.visiblePlatforms.contains(.kick))
    }
}
