import XCTest
import Darwin
@testable import StreamShadows

final class LiveSendQueueTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    private func video(_ at: UInt64, key: Bool = false) -> LiveOutgoingPacket {
        LiveOutgoingPacket(kind: .video, isKeyframe: key, captureNs: at, data: Data([key ? 1 : 0]))
    }

    private func audio(_ at: UInt64) -> LiveOutgoingPacket {
        LiveOutgoingPacket(kind: .audio, isKeyframe: true, captureNs: at, data: Data([2]))
    }

    func testPacerBoundsCatchUpAfterBlockedWritesWithoutChargingForInterleaving() {
        var pace = LivePacer()
        let start: UInt64 = 9_000 * ms
        pace.sent(mediaMs: 0, now: start)
        pace.sent(mediaMs: 33, now: start + 300 * ms)
        var now = start + 300 * ms
        for stamp in stride(from: UInt64(53), through: 1_033, by: 20) {
            now += pace.waitNs(mediaMs: stamp, now: now)
            pace.sent(mediaMs: stamp, now: now)
            XCTAssertEqual(0, pace.waitNs(mediaMs: stamp - 5, now: now))
            pace.sent(mediaMs: stamp - 5, now: now)
        }
        XCTAssertGreaterThanOrEqual(now - start, 1_246 * ms)
        XCTAssertLessThan(now - start, 1_300 * ms)
    }

    func testRateChangeReservesOnlyRemainingDrainHeadroom() {
        let start = 1_000 * ms
        var pace = LivePacer()
        pace.sent(mediaMs: 0, now: start)
        pace.reserveDrainTime(now: start, backlogMs: 60, packetAgeMs: 0, previousKbps: 6000, nextKbps: 4500)
        XCTAssertEqual(pace.waitNs(mediaMs: 0, now: start), 185 * ms)
        // A second cut while already delayed cannot keep extending the queue.
        pace.sent(mediaMs: 20, now: start + 300 * ms)
        pace.reserveDrainTime(now: start + 300 * ms, backlogMs: 120, packetAgeMs: 330,
                               previousKbps: 4500, nextKbps: 3600)
        XCTAssertEqual(pace.waitNs(mediaMs: 20, now: start + 300 * ms), 35 * ms)
    }

    func testWaitingPacketCanExpireBeforeTheScheduledWrite() {
        var queue = LiveSendQueue(budgetMs: 500)
        queue.push(video(ms, key: true), now: ms)
        XCTAssertNil(queue.next(now: ms, ready: { _ in false }).packet)
        XCTAssertEqual(queue.count, 1)
        XCTAssertTrue(queue.next(now: 502 * ms).startedDrop)
        XCTAssertTrue(queue.isEmpty)
        XCTAssertTrue(queue.dropUntilKeyframe)
    }

    func testBriefJitterDoesNotTriggerEncoderReplacement() {
        var control = AdaptiveBitrateController(targetKbps: 6000, budgetMs: 500)
        for t: UInt64 in [1, 3001, 4001, 4050, 4150, 5000] {
            let pressure = (4001...4050).contains(t) || t == 5000
            XCTAssertNil(control.observe(queueAgeMs: pressure ? 90 : 5, droppedSinceLast: false, now: t * ms))
        }
        XCTAssertEqual(control.observe(queueAgeMs: 90, droppedSinceLast: false, now: 5100 * ms), 4500)
        XCTAssertNil(control.observe(queueAgeMs: 10, droppedSinceLast: false, now: 12_000 * ms))
        XCTAssertEqual(control.observe(queueAgeMs: 10, droppedSinceLast: false, now: 15_100 * ms), 4951)
    }

    func testFailedProbeNeedsThirtyCalmSecondsBeforeRetrying() {
        var control = AdaptiveBitrateController(targetKbps: 6000, budgetMs: 500)
        func sample(_ seconds: UInt64, dropped: Bool = false) -> Int? {
            control.observe(queueAgeMs: 10, droppedSinceLast: dropped, now: seconds * 1_000 * ms)
        }
        XCTAssertNil(sample(1))
        XCTAssertEqual(sample(5, dropped: true), 4200)
        XCTAssertEqual(sample(15), 4621)
        XCTAssertEqual(sample(18, dropped: true), 3234)
        XCTAssertNil(sample(28))
        XCTAssertNil(sample(47))
        XCTAssertEqual(sample(48), 3558)
        XCTAssertEqual(sample(58), 3914)
        XCTAssertNil(sample(68))
        XCTAssertNil(sample(107))
        XCTAssertEqual(sample(108), 4109)
        XCTAssertNil(sample(118))
        XCTAssertEqual(sample(128), 4520)
        for second in stride(from: UInt64(138), through: 188, by: 10) {
            _ = sample(second)
        }
        XCTAssertEqual(control.currentKbps, 6000)
    }

    func testRecurringPressureHoldsBelowTheFailedRateButStillRespondsToDrops() {
        var control = AdaptiveBitrateController(targetKbps: 6000, budgetMs: 500)
        func sample(_ timeMs: UInt64, age: Double = 5, dropped: Bool = false) -> Int? {
            control.observe(queueAgeMs: age, droppedSinceLast: dropped, now: timeMs * ms)
        }
        XCTAssertNil(sample(1))
        XCTAssertNil(sample(10_700, age: 80))
        XCTAssertEqual(sample(10_770, age: 80), 4500)
        XCTAssertNil(sample(12_880, age: 80))
        XCTAssertEqual(sample(12_950, age: 80), 3375)
        XCTAssertNil(sample(22_950))
        XCTAssertEqual(sample(32_950), 3713)
        for time in stride(from: UInt64(42_950), through: 92_950, by: 500) {
            XCTAssertNil(sample(time))
        }
        XCTAssertEqual(sample(93_000, dropped: true), 2599)
    }

    func testDelayedCongestionAfterIncreaseStillCountsAsAFailedProbe() {
        var control = AdaptiveBitrateController(targetKbps: 6000, budgetMs: 500)
        func sample(_ second: UInt64, age: Double = 5) -> Int? {
            control.observe(queueAgeMs: age, droppedSinceLast: false, now: second * 1000 * ms)
        }
        XCTAssertNil(sample(1))
        XCTAssertEqual(sample(5, age: 300), 4200)
        XCTAssertEqual(sample(15), 4621)
        XCTAssertNil(sample(24, age: 42))
        XCTAssertEqual(sample(29, age: 300), 3234)
        XCTAssertNil(sample(49))
        XCTAssertEqual(sample(59), 3558)
    }

    func testHandoffPaceUsesRecentMediaAndRetainsQueueSpikes() {
        var metrics = LiveSendMetrics()
        var stats = StreamTelemetry()
        metrics.populate(&stats, now: ms)
        XCTAssertNil(stats.socketBacklogMs)
        XCTAssertNil(stats.sendPace)
        for index in 0...100 {
            metrics.sentVideo(mediaMs: UInt64(index * 22), now: UInt64(index * 20) * ms)
        }
        metrics.observeSocket(150)
        metrics.observeSocket(10)
        metrics.populate(&stats, now: 2_000 * ms)
        XCTAssertEqual(stats.sendPace ?? 0, 1.1, accuracy: 0.001)
        XCTAssertEqual(stats.peakBacklogMs, 150)
        XCTAssertEqual(stats.socketBacklogMs, 10)
        XCTAssertEqual(stats.networkJitterMs, 140)
        var later = StreamTelemetry()
        metrics.observeSocket(nil)
        metrics.populate(&later, now: 4_000 * ms)
        XCTAssertNil(later.sendPace)
        XCTAssertNil(later.peakBacklogMs)
        XCTAssertNil(later.networkJitterMs)
    }

    func testFreshPacketsPassInOrder() {
        var queue = LiveSendQueue(budgetMs: 500)
        let base: UInt64 = 10_000 * ms
        queue.push(LiveOutgoingPacket(kind: .header, isKeyframe: true, captureNs: base, data: Data([9])), now: base)
        queue.push(video(base, key: true), now: base)
        queue.push(audio(base + 5 * ms), now: base)
        queue.push(video(base + 33 * ms), now: base)
        var kinds: [LiveOutgoingPacket.Kind] = []
        while let packet = queue.next(now: base + 100 * ms).packet { kinds.append(packet.kind) }
        XCTAssertEqual(kinds, [.header, .video, .audio, .video])
        XCTAssertEqual(queue.droppedVideoPackets, 0)
        XCTAssertEqual(queue.droppedAudioPackets, 0)
    }

    func testDrainedQueueReleasesPayloadBeforeNextPush() {
        let released = expectation(description: "Sent payload released while the stream is idle")
        var queue = LiveSendQueue(budgetMs: 500)
        func sendOneFrame() {
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: 65_536, alignment: 16)
            let data = Data(bytesNoCopy: bytes, count: 65_536, deallocator: .custom { buffer, _ in
                buffer.deallocate()
                released.fulfill()
            })
            queue.push(LiveOutgoingPacket(kind: .video, isKeyframe: true, captureNs: 10, data: data), now: 10)
            XCTAssertNotNil(queue.next(now: 10).packet)
        }
        sendOneFrame()
        withExtendedLifetime(queue) { wait(for: [released], timeout: 0.2) }
    }

    func testStaleVideoIsSkippedToTheNextKeyframe() {
        var queue = LiveSendQueue(budgetMs: 500)
        let base: UInt64 = 10_000 * ms
        queue.push(video(base, key: true), now: base)
        queue.push(video(base + 33 * ms), now: base)
        queue.push(audio(base + 40 * ms), now: base)
        queue.push(video(base + 900 * ms), now: base)          // Fresh, but not decodable without a keyframe.
        queue.push(video(base + 933 * ms, key: true), now: base)
        queue.push(video(base + 966 * ms), now: base)
        let now = base + 1_000 * ms
        let first = queue.next(now: now)
        XCTAssertTrue(first.startedDrop, "The caller must request a keyframe")
        XCTAssertEqual(first.packet?.captureNs, base + 933 * ms)
        XCTAssertEqual(first.packet?.isKeyframe, true)
        XCTAssertEqual(queue.next(now: now).packet?.captureNs, base + 966 * ms)
        XCTAssertEqual(queue.droppedVideoPackets, 3)
        XCTAssertEqual(queue.droppedAudioPackets, 1)
        XCTAssertFalse(queue.dropUntilKeyframe)
    }

    func testStaleRequestedKeyframeRequestsAnother() {
        var queue = LiveSendQueue(budgetMs: 500)
        let base: UInt64 = 10_000 * ms
        queue.push(video(base), now: base)
        XCTAssertTrue(queue.next(now: base + 600 * ms).startedDrop)
        queue.push(video(base + 100 * ms, key: true), now: base)
        let late = queue.next(now: base + 700 * ms)
        XCTAssertNil(late.packet)
        XCTAssertTrue(late.startedDrop, "A keyframe that arrives too late must trigger another request")
    }

    func testHeaderIsNeverDropped() {
        var queue = LiveSendQueue(budgetMs: 100)
        queue.push(LiveOutgoingPacket(kind: .header, isKeyframe: true, captureNs: 0, data: Data([9])), now: 0)
        XCTAssertEqual(queue.next(now: 10_000 * ms).packet?.kind, .header)
    }

    func testItemCapBoundsMemoryWhileTheWriterIsBlocked() {
        var queue = LiveSendQueue(budgetMs: 60_000, maxItems: 10)
        var started = false
        for index in 0..<50 { started = queue.push(video(UInt64(index) * ms, key: index == 0), now: 0) || started }
        XCTAssertTrue(started)
        XCTAssertLessThanOrEqual(queue.count, 10)
        XCTAssertGreaterThanOrEqual(queue.droppedVideoPackets, 40)
    }

    func testBitrateBacksOffUnderCongestionAndRecoversSlowly() {
        var controller = AdaptiveBitrateController(targetKbps: 4_500, budgetMs: 500)
        var now: UInt64 = 1_000 * ms
        XCTAssertNil(controller.observe(queueAgeMs: 20, droppedSinceLast: false, now: now))
        now += 100 * ms
        XCTAssertNil(controller.observe(queueAgeMs: 900, droppedSinceLast: true, now: now), "Startup backlog is not congestion")
        now += 3_000 * ms
        XCTAssertEqual(controller.observe(queueAgeMs: 200, droppedSinceLast: false, now: now), 3_150)
        now += 500 * ms
        XCTAssertNil(controller.observe(queueAgeMs: 400, droppedSinceLast: true, now: now), "Cooldown between decreases")
        now += 2_000 * ms
        XCTAssertEqual(controller.observe(queueAgeMs: 30, droppedSinceLast: true, now: now), 2_205)
        for _ in 0..<5 {
            now += 3_000 * ms
            _ = controller.observe(queueAgeMs: 300, droppedSinceLast: true, now: now)
            XCTAssertGreaterThanOrEqual(controller.currentKbps, controller.minimumKbps)
        }
        XCTAssertEqual(controller.currentKbps, controller.minimumKbps)
        XCTAssertEqual(controller.minimumKbps, 1_800)
        // Ten calm seconds before each step up, never above the target.
        var raised = controller.currentKbps
        for _ in 0..<200 {
            now += 500 * ms
            if let next = controller.observe(queueAgeMs: 40, droppedSinceLast: false, now: now) {
                XCTAssertGreaterThan(next, raised)
                raised = next
            }
        }
        XCTAssertEqual(controller.currentKbps, 4_500)
    }

    func testSteadyMachineDelayIsNotMistakenForCongestion() {
        var controller = AdaptiveBitrateController(targetKbps: 4_500, budgetMs: 500)
        var now: UInt64 = 1_000 * ms
        // A loaded Mac adds about 80 ms on every packet with an idle uplink: never a reason to back off.
        for _ in 0..<600 {
            XCTAssertNil(controller.observe(queueAgeMs: 80 + Double(now / ms % 7), droppedSinceLast: false, now: now))
            now += 33 * ms
        }
        // After a congestion step it must climb back on the same steady delay.
        _ = controller.observe(queueAgeMs: 80, droppedSinceLast: true, now: now)
        XCTAssertEqual(controller.currentKbps, 3_150)
        for _ in 0..<1_200 {
            now += 33 * ms
            _ = controller.observe(queueAgeMs: 82, droppedSinceLast: false, now: now)
        }
        XCTAssertEqual(controller.currentKbps, 4_500)
    }

    func testAudioStartsWithAFullFrameOfAACPriming() throws {
        var clock = LiveAudioClock()
        let first = try XCTUnwrap(clock.timestampMs(now: 0, originNs: 0))
        // FLV is on a millisecond clock. Allow only the smallest whole
        // millisecond that covers the encoder's 1,024-sample delay at 48 kHz.
        XCTAssertGreaterThanOrEqual(first * 48, 1_024)
        XCTAssertLessThan(first * 48, 1_024 + 48)
        let second = try XCTUnwrap(clock.timestampMs(now: 20 * ms, originNs: 0))
        XCTAssertEqual(second - first, 20)
    }

    func testAudioClockFollowsTheVideoClockAcrossLostChunks() {
        var clock = LiveAudioClock()
        let origin: UInt64 = 5_000 * ms
        XCTAssertEqual(clock.timestampMs(now: origin + 41 * ms, originNs: origin), 20 + 22)
        XCTAssertEqual(clock.timestampMs(now: origin + 61 * ms, originNs: origin), 40 + 22)
        // Two chunks lost: still within tolerance, the sequence continues without a jump.
        XCTAssertEqual(clock.timestampMs(now: origin + 121 * ms, originNs: origin), 60 + 22)
        // A long gap resynchronizes to the clock instead of compressing the timeline.
        XCTAssertEqual(clock.timestampMs(now: origin + 2_001 * ms, originNs: origin), 1_980 + 22)
        // A burst far ahead of the clock is dropped so timestamps stay monotonic.
        var ahead = LiveAudioClock()
        var last: UInt64 = 0
        var dropped = 0
        for _ in 0..<10 {
            if let value = ahead.timestampMs(now: origin + 100 * ms, originNs: origin) {
                XCTAssertGreaterThan(value, last)
                last = value
            } else {
                dropped += 1
            }
        }
        XCTAssertGreaterThan(dropped, 0)
    }

    func testTimelineAnchorsToFirstSurvivingVideoPacket() {
        var timeline = LiveTimeline()
        XCTAssertEqual(timeline.map(0, for: .header), 0)
        // The initial keyframe expired, so the first usable one arrived
        // 895 ms into capture. Its first AAC packet must not predate it.
        XCTAssertEqual(timeline.map(895, for: .video), 0)
        XCTAssertEqual(timeline.map(902, for: .audio), 22)
        XCTAssertEqual(timeline.map(916, for: .video), 21)
        XCTAssertEqual(timeline.map(922, for: .audio), 42)
        XCTAssertEqual(timeline.map(938, for: .video), 43)
        XCTAssertEqual(timeline.map(982, for: .audio), 87)
        XCTAssertEqual(timeline.offsetMs, 895)
    }

    func testAudioFirstGapProtectsAACAndLateVideoTimestamps() {
        var timeline = LiveTimeline()
        XCTAssertEqual(timeline.map(0, for: .video), 0)
        // A cold encoder delayed the first audio block by more than 200 ms.
        // Closing that delay to 20 ms used to yield an AAC timestamp of −1.
        XCTAssertEqual(timeline.map(242, for: .audio), 22)
        XCTAssertEqual(timeline.offsetMs, 220)
        XCTAssertEqual(timeline.map(217, for: .video), 1)
        XCTAssertEqual(timeline.map(232, for: .video), 12)
        XCTAssertEqual(timeline.map(262, for: .audio), 42)
        XCTAssertEqual(timeline.map(262, for: .video), 42)
        XCTAssertEqual(timeline.map(282, for: .audio), 62)
    }

    func testVideoFirstGapKeepsAudioChunksSeparatedAndPacerPreviewIndependent() {
        var timeline = LiveTimeline()
        XCTAssertEqual(timeline.map(0, for: .video), 0)
        XCTAssertEqual(timeline.map(22, for: .audio), 22)
        XCTAssertEqual(timeline.map(42, for: .audio), 42)
        var preview = timeline
        XCTAssertEqual(preview.map(542, for: .video), 62)
        XCTAssertEqual(timeline.offsetMs, 0)
        XCTAssertEqual(timeline.map(542, for: .video), 62)
        XCTAssertEqual(timeline.map(522, for: .audio), 62)
        XCTAssertEqual(timeline.map(542, for: .audio), 82)
        XCTAssertEqual(timeline.map(580, for: .video), 100)
        XCTAssertEqual(timeline.map(622, for: .audio), 142)
        XCTAssertEqual(timeline.offsetMs, 480)
    }

    func testSentTimelineNeverJumpsAheadAfterSkippedContent() {
        var timeline = LiveTimeline()
        // Normal interleaved audio (20 ms) and video (33 ms) pass through unchanged.
        let steady: [(UInt64, LiveOutgoingPacket.Kind)] = [
            (0, .video), (22, .audio), (33, .video), (42, .audio),
            (62, .audio), (66, .video), (82, .audio), (100, .video)
        ]
        XCTAssertEqual(steady.map { timeline.map($0.0, for: $0.1) }, steady.map(\.0))
        // 1.5 s of stale content was skipped: sending resumes one step later, not 1.5 s later,
        // so an ingest server never sees seconds of media arrive in an instant.
        XCTAssertEqual(timeline.map(1_600, for: .audio), 120)
        XCTAssertEqual(timeline.map(1_620, for: .audio), 140)
        XCTAssertEqual(timeline.map(1_633, for: .video), 153)   // Video keeps its spacing to the audio, so A/V sync holds.
        XCTAssertEqual(timeline.offsetMs, 1_480)
        // A second skip adds to the offset; the timeline stays monotonic and continuous.
        XCTAssertEqual(timeline.map(5_000, for: .audio), 173)
        XCTAssertEqual(timeline.map(5_020, for: .audio), 193)
        // Over any stretch, sent media time can only advance as fast as capture time.
        var paced = LiveTimeline()
        var previous: UInt64 = 0
        for capture in stride(from: UInt64(0), through: 60_000, by: 20) {
            let gapped = capture < 10_000 ? capture : capture + 3_000   // 3 s skipped at 10 s.
            let sent = paced.map(gapped, for: .video)
            XCTAssertLessThanOrEqual(sent, previous + 20)
            previous = sent
        }
    }

    func testFFmpegArgumentsBoundTheSocketBufferAndNeverInventFrames() {
        let single = RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a", preset: .p1080_30,
                                                       encoder: .softwareX264, destinationURLs: ["rtmp://127.0.0.1/live/k"])
        XCTAssertFalse(single.contains("-r"))
        XCTAssertEqual(single[single.firstIndex(of: "-fps_mode")! + 1], "vfr")
        XCTAssertEqual(single[single.firstIndex(of: "-enc_time_base:v")! + 1], "1/1000")
        XCTAssertTrue(single.contains { $0.hasPrefix("settb=1/1000,") })
        XCTAssertFalse(single.contains("-af"), "Explicit raw FIFOs preserve the PCM sample clock")
        let interleaved = RTMPStreamer.buildFFmpegArguments(preset: .p1080_30, encoder: .softwareX264,
                                                            destinationURLs: ["rtmp://127.0.0.1/live/k"])
        XCTAssertTrue(interleaved.contains("matroska"))
        XCTAssertEqual(interleaved.filter { $0 == "-i" }.count, 1)
        XCTAssertFalse(interleaved.contains("-vf"))
        XCTAssertFalse(interleaved.contains("-af"))
        let buffer = RTMPStreamer.sendBufferBytes(
            profile: PublishingProfile(preset: .p1080_30, platforms: [], latencyMode: .ultraLow),
            latencyMode: .ultraLow
        )
        XCTAssertEqual(single[single.firstIndex(of: "-send_buffer_size")! + 1], "\(buffer)")
        XCTAssertLessThan(buffer, 512 * 1024, "A 4 MB autotuned buffer would hide seconds of delay")
        XCTAssertGreaterThanOrEqual(buffer, 192 * 1024, "Too small a buffer caps throughput on long round trips")
        let multi = RTMPStreamer.buildFFmpegArguments(videoPipePath: "v", audioPipePath: "a", preset: .p1080_30,
                                                      encoder: .hardwareVideoToolbox,
                                                      destinationURLs: ["rtmp://a/live/k", "rtmp://b/live/k"])
        XCTAssertTrue(multi.last?.contains("send_buffer_size=") == true)
    }

    func testSocketBacklogSeesBytesTheReceiverHasNotRead() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        // Even without a read(), loopback can acknowledge a full receive window.
        // Bound that window before the handshake and leave ample room for queued writes.
        var receiveBytes: Int32 = 16 * 1024
        let optionSize = socklen_t(MemoryLayout<Int32>.size)
        XCTAssertEqual(setsockopt(listener, SOL_SOCKET, SO_RCVBUF, &receiveBytes, optionSize), 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard Darwin.bind(listener, $0, length) == 0, Darwin.listen(listener, 1) == 0,
                      getsockname(listener, $0, &length) == 0 else { throw XCTSkip("No loopback socket") }
            }
        }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        var sendBytes: Int32 = 256 * 1024
        XCTAssertEqual(setsockopt(client, SOL_SOCKET, SO_SNDBUF, &sendBytes, optionSize), 0)
        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(client, $0, length) == 0 }
        }
        guard connected else { return XCTFail("Loopback connection failed with errno \(errno)") }
        let server = Darwin.accept(listener, nil, nil)
        defer { close(server) }
        let idle = SocketBacklog.queuedBytes(pid: getpid()) ?? 0
        guard fcntl(client, F_SETFL, fcntl(client, F_GETFL) | O_NONBLOCK) == 0 else {
            return XCTFail("Cannot make the loopback writer nonblocking, errno \(errno)")
        }
        let chunk = [UInt8](repeating: 7, count: 64 * 1024)
        for _ in 0..<64 { if write(client, chunk, chunk.count) <= 0 { break } }
        let queued = try XCTUnwrap(SocketBacklog.queuedBytes(pid: getpid()))
        XCTAssertGreaterThan(queued, idle + 16 * 1024)
        XCTAssertEqual(SocketBacklog.milliseconds(bytes: 750_000, totalKbps: 6_000), 1_000, accuracy: 0.1)
        XCTAssertEqual(SocketBacklog.milliseconds(bytes: 0, totalKbps: 6_000), 0)
    }
}
