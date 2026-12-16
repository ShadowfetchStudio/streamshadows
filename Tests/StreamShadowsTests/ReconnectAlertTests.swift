import XCTest
@testable import StreamShadows

/// Time-based reconnect, per-destination background retry, menu bar states
/// and alert triggers. Clocks and pauses are injected; nothing waits minutes.
final class ReconnectAlertTests: XCTestCase {
    private final class Keys: StreamKeyStorage, @unchecked Sendable {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    @MainActor
    private final class RecordedAlerts: StudioAlertPosting {
        var prepared = 0
        var posted: [StudioAlert] = []
        var sounds: [Bool] = []
        func prepare() { prepared += 1 }
        func post(_ alert: StudioAlert, sound: Bool) {
            posted.append(alert)
            sounds.append(sound)
        }
    }

    @MainActor
    private final class ManualClock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private var cleanup: [() -> Void] = []

    override func tearDown() {
        cleanup.reversed().forEach { $0() }
        cleanup.removeAll()
        super.tearDown()
    }

    private func folder(_ name: String) throws -> URL {
        let url = TestStorage.root.appendingPathComponent("ss-\(name)-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        cleanup.append { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func script(_ body: String, in directory: URL, name: String = "encoder") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    /// A studio ready to stream to one loopback destination through `encoder`.
    @MainActor
    private func studio(encoder: URL) throws -> (StreamViewModel, RecordedAlerts, ManualClock) {
        let suite = "ReconnectAlertTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        cleanup.append { defaults.removePersistentDomain(forName: suite) }
        defaults.set(encoder.path, forKey: "customFFmpegPath")
        let vm = StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: TestWidgetStore())
        let alerts = RecordedAlerts()
        let clock = ManualClock()
        vm.alerts = alerts
        vm.broadcast.clock = { clock.now }
        vm.broadcast.pause = { _ in try? await Task.sleep(for: .milliseconds(40)) }
        vm.hasScreenPermission = true
        vm.selectedDisplayID = 1
        vm.captured = CaptureReadiness(displayID: 1, hasScreenFrame: true)
        vm.updateDestination(StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                                     ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test"))
        return (vm, alerts, clock)
    }

    @MainActor
    private func wait(_ what: String, timeout: TimeInterval = 8, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Reconnect budget

    func testFiveMinuteWindowKeepsRetryingWithCappedBackoffThenGivesUp() {
        let start = Date(timeIntervalSince1970: 1_000)
        var budget = ReconnectBudget(window: .fiveMinutes)
        var now = start
        var delays: [TimeInterval] = []
        var result: ReconnectBudget.Decision?
        for _ in 0..<1_000 {
            let decision = budget.failure(at: now)
            guard case .retry(let attempt, let delay, let deadline) = decision else { result = decision; break }
            XCTAssertEqual(attempt, delays.count + 1)
            XCTAssertEqual(deadline, start.addingTimeInterval(300))
            delays.append(delay)
            now = now.addingTimeInterval(delay)
        }
        XCTAssertEqual(Array(delays.prefix(6)), [2, 4, 8, 15, 15, 15])
        XCTAssertTrue(delays.allSatisfy { $0 > 0 && $0 <= 15 })
        // 2 + 4 + 8 + 19 × 15 = 299 s, then a final 1 s pause reaches the deadline exactly.
        XCTAssertEqual(delays.last, 1)
        XCTAssertEqual(result, .giveUp(attempts: 23, elapsed: 300))
    }

    func testUntilStoppedNeverGivesUp() {
        var budget = ReconnectBudget(window: .untilStopped)
        var now = Date(timeIntervalSince1970: 0)
        for _ in 0..<6_000 { // 25 hours of 15 s pauses
            guard case .retry(_, let delay, let deadline) = budget.failure(at: now) else {
                return XCTFail("Until I stop must never give up")
            }
            XCTAssertNil(deadline)
            XCTAssertLessThanOrEqual(delay, 15)
            now = now.addingTimeInterval(delay)
        }
        XCTAssertNil(budget.givesUpAt)
        XCTAssertGreaterThan(now.timeIntervalSince1970, 24 * 3600)
    }

    func testWindowChoicesWakeAndRecovery() {
        XCTAssertEqual(ReconnectWindow.allCases.map(\.duration), [60, 300, 900, nil])
        XCTAssertEqual(ReconnectWindow.allCases.map(\.title), ["1 minute", "5 minutes", "15 minutes", "Until I stop"])
        let start = Date(timeIntervalSince1970: 0)
        var budget = ReconnectBudget(window: .oneMinute)
        XCTAssertEqual(budget.failure(at: start), .retry(attempt: 1, delay: 2, givesUpAt: start.addingTimeInterval(60)))
        // The final attempt is never scheduled past the deadline.
        XCTAssertEqual(budget.failure(at: start.addingTimeInterval(55)),
                       .retry(attempt: 2, delay: 4, givesUpAt: start.addingTimeInterval(60)))
        XCTAssertEqual(budget.failure(at: start.addingTimeInterval(59)),
                       .retry(attempt: 3, delay: 1, givesUpAt: start.addingTimeInterval(60)))
        budget.restartWindow(at: start.addingTimeInterval(59))
        XCTAssertEqual(budget.givesUpAt, start.addingTimeInterval(119))
        budget.recovered()
        XCTAssertFalse(budget.isRecovering)
        XCTAssertEqual(budget.failure(at: start.addingTimeInterval(500)),
                       .retry(attempt: 1, delay: 2, givesUpAt: start.addingTimeInterval(560)))
        XCTAssertEqual(ReconnectBudget.countdown(until: start.addingTimeInterval(252), now: start), "4:12")
        XCTAssertEqual(ReconnectBudget.countdown(until: start.addingTimeInterval(0.2), now: start), "0:01")
        XCTAssertEqual(ReconnectBudget.countdown(until: start, now: start.addingTimeInterval(5)), "0:00")
    }

    // MARK: - Stream reconnect in the studio

    @MainActor
    func testStreamReconnectsPastFiveAttemptsAndEndsWhenTheWindowCloses() async throws {
        let dir = try folder("window")
        let (vm, alerts, clock) = try studio(encoder: try script("echo 'Connection refused' >&2\nexit 1", in: dir))
        let start = clock.now
        let take = dir.appendingPathComponent("take.mp4")
        vm.recordingState = .recording(startedAt: Date(), fileURL: take)
        vm.startStream()
        XCTAssertEqual(alerts.prepared, 1, "Notification permission is requested when going live")
        try await wait("seven attempts") {
            if case .reconnecting(let attempt, _) = vm.streamState { return attempt >= 7 }
            return false
        }
        guard case .reconnecting(_, let deadline) = vm.streamState else { return XCTFail("\(vm.streamState)") }
        XCTAssertEqual(deadline, start.addingTimeInterval(300))
        XCTAssertEqual(vm.menuBarStatus, MenuBarStatus(title: "RECONNECTING · REC", symbol: "arrow.triangle.2.circlepath"))
        vm.reconnectClock = start.addingTimeInterval(48)
        XCTAssertTrue(vm.studioSubtitle.hasSuffix("gives up in 4:12)"), vm.studioSubtitle)
        XCTAssertEqual(vm.menuBarProblem, vm.studioSubtitle)
        XCTAssertEqual(alerts.posted, [.reconnecting(givesUpAt: start.addingTimeInterval(300))],
                       "One alert per outage, not one per attempt")
        XCTAssertTrue(vm.recordingState.isRecording, "Reconnecting never touches the local recording")

        clock.now = start.addingTimeInterval(301)
        try await wait("the window to close") { !vm.streamState.isActive }
        guard case .error(let message) = vm.streamState else { return XCTFail("\(vm.streamState)") }
        XCTAssertTrue(message.contains("stopped reconnecting after 5 minutes"), message)
        XCTAssertTrue(vm.streamDropped)
        XCTAssertTrue(vm.recordingState.isRecording)
        XCTAssertEqual(vm.menuBarStatus, MenuBarStatus(title: "OFFLINE · REC", symbol: "exclamationmark.triangle.fill"))
        guard case .streamLost(let detail) = alerts.posted.last else { return XCTFail("\(alerts.posted)") }
        XCTAssertTrue(detail.hasSuffix("Your local recording keeps going."), detail)
        XCTAssertEqual(alerts.posted.count, 2)
        vm.dismissStreamError()
        XCTAssertFalse(vm.streamDropped)
        vm.recordingState = .idle
        XCTAssertEqual(vm.menuBarStatus, .idle)
    }

    @MainActor
    func testUntilIStopKeepsReconnectingAndWakeRestartsAWindow() async throws {
        let dir = try folder("until")
        let (vm, alerts, clock) = try studio(encoder: try script("echo 'Connection refused' >&2\nexit 1", in: dir))
        vm.reconnectWindow = .untilStopped
        vm.startStream()
        try await wait("a second attempt") {
            if case .reconnecting(let attempt, _) = vm.streamState { return attempt >= 2 }
            return false
        }
        clock.now = clock.now.addingTimeInterval(10 * 3600)
        let before: Int
        if case .reconnecting(let attempt, _) = vm.streamState { before = attempt } else { before = 0 }
        try await wait("attempts after ten hours") {
            if case .reconnecting(let attempt, nil) = vm.streamState { return attempt >= before + 2 }
            return false
        }
        XCTAssertTrue(vm.studioSubtitle.hasSuffix("until you stop)"), vm.studioSubtitle)
        XCTAssertNil(vm.reconnectBudget.givesUpAt)
        vm.stopStream()
        XCTAssertEqual(vm.streamState, .idle)
        XCTAssertEqual(alerts.posted, [.reconnecting(givesUpAt: nil)])

        // A five-minute window restarts from the moment the Mac wakes.
        vm.reconnectWindow = .fiveMinutes
        let start = clock.now
        vm.startStream()
        try await wait("a reconnect") { if case .reconnecting = vm.streamState { return true }; return false }
        clock.now = start.addingTimeInterval(250)
        vm.handleSystemDidWake()
        guard case .reconnecting(_, let deadline) = vm.streamState else { return XCTFail("\(vm.streamState)") }
        XCTAssertEqual(deadline, start.addingTimeInterval(550))
        vm.stopStream()
        XCTAssertEqual(vm.streamState, .idle)
        await vm.shutdown()
    }

    @MainActor
    func testReconnectedStreamAnnouncesRecoveryInsteadOfGoingLive() async throws {
        let dir = try folder("recover")
        let marker = dir.appendingPathComponent("connected")
        // The first launch drops; the second sends frames until stdin closes.
        let encoder = try script("""
        if mkdir '\(marker.path)' 2>/dev/null; then echo 'Connection reset by peer' >&2; exit 1; fi
        printf 'frame=  120 fps=30 bitrate=462.1kbits/s speed=1.00x\\n' >&2
        exec cat > /dev/null
        """, in: dir)
        let (vm, alerts, _) = try studio(encoder: encoder)
        vm.startStream()
        try await wait("the stream to come back") { vm.streamState.isLive }
        XCTAssertEqual(alerts.posted.count, 2, "\(alerts.posted)")
        XCTAssertEqual(alerts.posted.last, .reconnected)
        XCTAssertFalse(alerts.posted.contains(.wentLive))
        XCTAssertEqual(vm.menuBarStatus.title, "LIVE")
        vm.stopStream()
        try await wait("the stream to stop") { vm.streamState == .idle }

        // A plain start announces going live. The marker exists, so this launch sends at once.
        alerts.posted.removeAll()
        vm.startStream()
        try await wait("the stream to go live") { vm.streamState.isLive }
        XCTAssertEqual(alerts.posted, [.wentLive])
        vm.stopStream()
        try await wait("the stream to stop") { vm.streamState == .idle }
        await vm.shutdown()
    }

    @MainActor
    func testDropWithoutAutoReconnectAlertsOnce() async throws {
        let dir = try folder("noretry")
        let (vm, alerts, _) = try studio(encoder: try script("echo 'Broken pipe' >&2\nexit 1", in: dir))
        vm.autoReconnectEnabled = false
        vm.alertSoundEnabled = true
        vm.startStream()
        try await wait("the stream to end") { !vm.streamState.isActive }
        XCTAssertTrue(vm.streamDropped)
        guard case .streamLost(let detail) = alerts.posted.first else { return XCTFail("\(alerts.posted)") }
        XCTAssertFalse(detail.contains("recording"), "No recording, so no recording claim")
        XCTAssertEqual(alerts.sounds, [true])
    }

    // MARK: - Destination background retry

    func testFailedDestinationRetriesInBackgroundWithoutDisturbingItsPeer() throws {
        let dir = try folder("routes")
        let healthy = dir.appendingPathComponent("healthy")
        let launches = dir.appendingPathComponent("launches")
        // The first route to launch stays up; every other launch fails at once.
        let encoder = try script("""
        echo x >> '\(launches.path)'
        if mkdir '\(healthy.path)' 2>/dev/null; then
          printf 'frame=   30 fps=30 bitrate=1000kbits/s speed=1.00x\\n' >&2
          exec cat > /dev/null
        fi
        exit 1
        """, in: dir)
        let states = NSLockedRoutes()
        let destinations = [StreamingPlatform.youtube, .twitch].map {
            StreamDestinationConfig(platform: $0, isEnabled: true, ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test")
        }
        // The route reads the clock once per failure. Advancing it 0.2 s per reading makes the
        // 1 s window deterministic: two fast retries, three background waits, then give-up,
        // however slowly a loaded runner launches each connection (CI run 49809823694 fit one wait).
        final class FailureClock: @unchecked Sendable {
            private let lock = NSLock(), base = Date()
            private var readings = 0
            func next() -> Date { lock.withLock { defer { readings += 1 }; return base.addingTimeInterval(Double(readings) * 0.2) } }
        }
        let clock = FailureClock()
        let timing = RouteRetryTiming(fastAttempts: 2, fastDelay: 0.02, backgroundInterval: 0.15, window: 1.0,
                                      now: { clock.next() })
        let hub = try DestinationHub(destinations: destinations, binary: encoder.path,
                                     profile: PublishingProfile(preset: .p720_30, platforms: [.youtube, .twitch],
                                                                latencyMode: .ultraLow),
                                     latency: .ultraLow, reconnect: true, retry: timing) { platform, state in
            states.append(platform, state)
        }
        // Start one route first so it is the healthy one.
        hub.setEnabled(false, for: .twitch)
        let started = Date()
        var timestamp: UInt32 = 0
        while !states.contains(.youtube, .sending) && Date().timeIntervalSince(started) < 20 {
            hub.receive(.fixture(timestamp: timestamp), preamble: Data([1]))
            timestamp += 33
            Thread.sleep(forTimeInterval: 0.02)
        }
        hub.setEnabled(true, for: .twitch)
        while !states.contains(.twitch, .disconnected) && Date().timeIntervalSince(started) < 30 {
            hub.receive(.fixture(timestamp: timestamp), preamble: Data([1]))
            timestamp += 33
            Thread.sleep(forTimeInterval: 0.02)
        }
        hub.finish()

        XCTAssertEqual(states.history(.youtube), [.sending], "The healthy destination never restarts")
        let twitch = states.history(.twitch)
        XCTAssertEqual(Array(twitch.prefix(3)), [.stopped, .connecting, .retrying(1)])
        let waits = twitch.filter(\.isWaiting)
        XCTAssertGreaterThanOrEqual(waits.count, 2, "Keeps retrying in the background after the fast retries: \(twitch)")
        XCTAssertEqual(waits.count, 3, "Failures at 0.4, 0.6 and 0.8 s wait; the one at 1.0 s gives up: \(twitch)")
        XCTAssertEqual(twitch.last, .disconnected)
        let launched = try String(contentsOf: launches, encoding: .utf8).split(separator: "\n").count
        XCTAssertGreaterThanOrEqual(launched, 1 + 1 + 2 + 2, "Background retries launched new connections")
    }

    /// FFmpeg 7 and later print stats on a timer even while the muxer is blocked on a stalled
    /// connection, repeating the same frame count. The route must still count that as no progress.
    func testStalledRouteRestartsWhileFFmpegKeepsPrintingTheSameFrameCount() throws {
        let dir = TestStorage.root.appendingPathComponent("ss-route-stall-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stuck = dir.appendingPathComponent("stuck")
        // The first connection stalls after 30 frames and never reads its input again; every other one keeps sending.
        let encoder = try script("""
        if mkdir '\(stuck.path)' 2>/dev/null; then
          while :; do printf 'frame=   30 fps=30 bitrate=1000kbits/s speed=1.00x\\n' >&2; sleep 0.2; done
        fi
        n=0
        while :; do n=$((n + 6)); printf 'frame= %d fps=30 bitrate=1000kbits/s speed=1.00x\\n' $n >&2; sleep 0.2; done
        """, in: dir)
        let states = NSLockedRoutes()
        let destinations = [StreamingPlatform.youtube, .twitch].map {
            StreamDestinationConfig(platform: $0, isEnabled: true, ingestURL: "rtmp://127.0.0.1/live", streamKey: "local-test")
        }
        var timing = RouteRetryTiming(fastAttempts: 3, fastDelay: 0.05, backgroundInterval: 5, window: 60)
        timing.stallSeconds = 1.5
        let hub = try DestinationHub(destinations: destinations, binary: encoder.path,
                                     profile: PublishingProfile(preset: .p720_30, platforms: [.youtube, .twitch],
                                                                latencyMode: .ultraLow),
                                     latency: .ultraLow, reconnect: true, retry: timing) { platform, state in
            states.append(platform, state)
        }
        let started = Date()
        var timestamp: UInt32 = 0
        func restarted() -> [StreamingPlatform] {
            [.youtube, .twitch].filter { states.contains($0, .sending) && states.contains($0, .retrying(1)) }
        }
        while restarted().isEmpty && Date().timeIntervalSince(started) < 12 {
            hub.receive(.fixture(timestamp: timestamp), preamble: Data([1]))
            timestamp += 33
            Thread.sleep(forTimeInterval: 0.02)
        }
        let detected = Date().timeIntervalSince(started)
        hub.finish()

        let stalled = restarted()
        XCTAssertEqual(stalled.count, 1, "The stalled route must leave Sending and retry: \(states.history(.youtube)) \(states.history(.twitch))")
        XCTAssertLessThan(detected, 8, "Detected after \(detected) s with a 1.5 s stall limit")
        if let stalledPlatform = stalled.first {
            let peer: StreamingPlatform = stalledPlatform == .youtube ? .twitch : .youtube
            XCTAssertFalse(states.history(peer).contains { if case .retrying = $0 { return true }; return $0.isWaiting },
                           "A route whose frames advance keeps sending: \(states.history(peer))")
        }
        XCTAssertEqual(RouteRetryTiming().stallSeconds, 15)
    }

    func testRouteRetryDefaultsAndTitles() throws {
        XCTAssertEqual(RouteState.waiting(givesUpAt: nil).title, "Retrying every 15 s")
        XCTAssertTrue(RouteState.waiting(givesUpAt: Date()).title.hasPrefix("Retrying every 15 s until "))
        XCTAssertNil(RouteRetryTiming(window: .untilStopped).window)
        XCTAssertEqual(RouteRetryTiming(window: .fifteenMinutes).window, 900)
        XCTAssertEqual(RouteRetryTiming().backgroundInterval, 15)
        XCTAssertEqual(RouteRetryTiming().fastAttempts, 3)
    }

    // MARK: - Studio reactions to destinations and recordings

    @MainActor
    func testDestinationAlertsOncePerOutageAndMenuBarShowsIt() throws {
        let suite = "ReconnectAlertTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: TestWidgetStore())
        let alerts = RecordedAlerts()
        vm.alerts = alerts
        vm.streamState = .live(startedAt: Date())
        vm.routes = [.youtube: .sending, .twitch: .sending]
        XCTAssertEqual(vm.menuBarStatus.title, "LIVE")
        let deadline = Date(timeIntervalSince1970: 2_000_000_000)
        vm.routeChanged(.twitch, state: .retrying(1))
        XCTAssertTrue(alerts.posted.isEmpty, "A blip covered by fast retries stays quiet")
        let logged = vm.logs.count
        for _ in 0..<3 {
            vm.routeChanged(.twitch, state: .waiting(givesUpAt: deadline))
            vm.routeChanged(.twitch, state: .connecting)
        }
        XCTAssertEqual(vm.logs.count, logged + 3, "Background cycles do not log every Connecting")
        XCTAssertEqual(alerts.posted, [.destinationDropped(.twitch, givesUpAt: deadline)])
        XCTAssertEqual(vm.menuBarStatus, MenuBarStatus(title: "LIVE · RETRYING", symbol: "arrow.triangle.2.circlepath"))
        XCTAssertEqual(vm.menuBarProblem, "Retrying: Twitch")
        vm.routeChanged(.twitch, state: .sending)
        XCTAssertEqual(alerts.posted.last, .destinationRecovered(.twitch))
        XCTAssertEqual(vm.menuBarStatus.title, "LIVE")

        vm.routeChanged(.twitch, state: .waiting(givesUpAt: deadline))
        vm.routeChanged(.twitch, state: .disconnected)
        XCTAssertEqual(alerts.posted.last, .destinationLost(.twitch))
        XCTAssertEqual(vm.menuBarStatus, MenuBarStatus(title: "LIVE · DEST LOST", symbol: "exclamationmark.triangle.fill"))
        XCTAssertEqual(vm.menuBarProblem, "Disconnected: Twitch")
        XCTAssertEqual(alerts.posted.count, 4)

        // Stopping a destination yourself is not an alert.
        vm.routeChanged(.youtube, state: .stopped)
        XCTAssertEqual(alerts.posted.count, 4)
        vm.routeChanged(.youtube, state: .disconnected)
        vm.routeChanged(.twitch, state: .stopped)
        XCTAssertEqual(vm.menuBarStatus.title, "NO OUTPUT")
        vm.clearRoutes()
        XCTAssertTrue(vm.droppedRoutes.isEmpty)
        vm.streamState = .idle
    }

    @MainActor
    func testMenuBarStatesForRecordingAndIdleSessions() throws {
        let suite = "ReconnectAlertTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: TestWidgetStore())
        let alerts = RecordedAlerts()
        vm.alerts = alerts
        let file = URL(fileURLWithPath: "/tmp/take.mp4")
        XCTAssertEqual(vm.menuBarStatus, .idle)
        vm.recordingState = .recording(startedAt: Date(), fileURL: file)
        XCTAssertEqual(vm.menuBarStatus.title, "REC")
        vm.recordingState = .paused(accumulated: 3, fileURL: file)
        XCTAssertEqual(vm.menuBarStatus.title, "PAUSED")

        // A take that stopped by itself.
        vm.recordingState = .error("The recording drive was disconnected.")
        vm.alertForRecordingEnd(error: "The recording drive was disconnected.")
        XCTAssertEqual(vm.menuBarStatus, MenuBarStatus(title: "REC STOPPED", symbol: "exclamationmark.triangle.fill"))
        guard case .recordingStopped = alerts.posted.last else { return XCTFail("\(alerts.posted)") }
        vm.dismissRecordingError()
        XCTAssertFalse(vm.recordingDropped)
        XCTAssertEqual(vm.menuBarStatus, .idle)

        // A start that failed validation is not a dropped take.
        vm.recordingState = .error("Choose a display.")
        XCTAssertEqual(vm.menuBarStatus, .idle)
        vm.recordingState = .idle
        vm.alertForRecordingEnd(error: nil)
        XCTAssertEqual(alerts.posted.last, .recordingSaved)
        XCTAssertEqual(alerts.sounds.last, false)

        // A stream start that failed validation is not a dropped stream either.
        vm.streamState = .error("Add a stream key.")
        XCTAssertEqual(vm.menuBarStatus, .idle)
        vm.streamState = .idle
    }

    func testAlertContentRoutingAndSoundRules() {
        let deadline = Date(timeIntervalSince1970: 2_000_000_000)
        let all: [StudioAlert] = [
            .wentLive, .reconnecting(givesUpAt: deadline), .reconnecting(givesUpAt: nil), .reconnected,
            .streamLost("Gone."), .destinationDropped(.kick, givesUpAt: nil), .destinationLost(.kick),
            .destinationRecovered(.kick), .recordingStopped("Disk."), .recordingSaved
        ]
        for alert in all { XCTAssertFalse(alert.announcement.isEmpty, "\(alert) is announced") }
        XCTAssertNil(StudioAlert.wentLive.banner, "Going live is announced, not notified")
        XCTAssertNil(StudioAlert.recordingSaved.banner)
        XCTAssertEqual(StudioAlert.reconnecting(givesUpAt: nil).banner?.id, StudioAlert.reconnected.banner?.id,
                       "Reconnected replaces the reconnecting notification")
        XCTAssertEqual(StudioAlert.streamLost("x").banner?.id, "stream")
        XCTAssertEqual(StudioAlert.destinationLost(.kick).banner?.id, "destination.\(StreamingPlatform.kick.rawValue)")
        XCTAssertTrue(StudioAlert.reconnecting(givesUpAt: nil).banner?.body.contains("until you stop") == true)
        XCTAssertTrue(StudioAlert.reconnecting(givesUpAt: deadline).banner?.body.contains("stops trying at") == true)
        XCTAssertEqual(StudioAlert.recordingStopped("Disk.").banner?.title, "Recording stopped")
        XCTAssertEqual(all.filter(\.isProblem).count, 6)
        XCTAssertFalse(StudioAlert.reconnected.isProblem)
        XCTAssertEqual(StreamViewModel.outageLength(45), "45 seconds")
        XCTAssertEqual(StreamViewModel.outageLength(300), "5 minutes")
        XCTAssertEqual(StreamViewModel.outageLength(61), "1 minute")
    }

    @MainActor
    func testReconnectSettingsPersist() throws {
        let suite = "ReconnectAlertTests-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(vm.reconnectWindow, .fiveMinutes)
        XCTAssertFalse(vm.alertSoundEnabled, "The alert sound is off by default")
        vm.reconnectWindow = .untilStopped
        vm.alertSoundEnabled = true
        let reloaded = StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: TestWidgetStore())
        XCTAssertEqual(reloaded.reconnectWindow, .untilStopped)
        XCTAssertTrue(reloaded.alertSoundEnabled)
        defaults.set("forever", forKey: "reconnectWindow")
        XCTAssertEqual(StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: TestWidgetStore()).reconnectWindow, .fiveMinutes)
    }
}

/// Route reports arrive on route queues.
private final class NSLockedRoutes: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [StreamingPlatform: [RouteState]] = [:]
    func append(_ platform: StreamingPlatform, _ state: RouteState) { lock.withLock { states[platform, default: []].append(state) } }
    func history(_ platform: StreamingPlatform) -> [RouteState] { lock.withLock { states[platform] ?? [] } }
    func contains(_ platform: StreamingPlatform, _ state: RouteState) -> Bool { history(platform).contains(state) }
}
