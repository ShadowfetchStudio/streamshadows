import XCTest
import Combine
import Darwin
@testable import StreamShadows

/// Opt-in stress tests that drive the real view model, compositor, encoders and
/// FFmpeg against local receivers. Nothing leaves 127.0.0.1 and every key is synthetic.
///
///     STREAMSHADOWS_STRESS=1 swift test -c release --filter RealPipelineStressTests
///
/// The volume test also needs `STREAMSHADOWS_SMALL_VOLUME`, a mounted disk image of
/// at most 2 GB that the test may fill (see docs/QA.md). It never writes to any other volume.
final class RealPipelineStressTests: XCTestCase {
    private final class Keys: StreamKeyStorage, @unchecked Sendable {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    @MainActor
    private final class SilentAlerts: StudioAlertPosting {
        var posted: [StudioAlert] = []
        func prepare() {}
        func post(_ alert: StudioAlert, sound: Bool) { posted.append(alert) }
    }

    /// Everything one test needs: a model publishing through a fault proxy to a local receiver.
    @MainActor
    private final class Rig {
        let vm: StreamViewModel
        let proxy: FaultProxy
        let receiver: RestartingReceiver
        /// A second destination that bypasses the proxy, when the rig has one.
        let cleanReceiver: RestartingReceiver?
        let alerts = SilentAlerts()
        let folder: URL
        let ffmpeg: String
        let began = Date()
        private let suite: String
        private var sinks: Set<AnyCancellable> = []
        private(set) var streamStates: [String] = []
        private(set) var banners: [String] = []

        var now: Double { Date().timeIntervalSince(began) }

        init(name: String, recordings: URL? = nil, cleanSecondDestination: Bool = false) throws {
            folder = TestStorage.root.appendingPathComponent("ss-\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            suite = "Stress-\(UUID())"
            let defaults = TestStorage.makeDefaults()
            vm = StreamViewModel(defaults: defaults, keychain: Keys(), serverKeychain: Keys(), browserKeychain: TestWidgetStore())
            guard let ffmpeg = vm.detectedFFmpegPath else { throw XCTSkip("FFmpeg required") }
            self.ffmpeg = ffmpeg
            vm.alerts = alerts
            vm.sourceMode = .slate
            vm.slateBackground = .aurora
            // Shipping defaults otherwise: 1080p30, VideoToolbox, fragmented MP4.
            vm.recordingDirectoryPath = (recordings ?? folder).path
            vm.askRecordingLocationOnRecord = false
            vm.recordingCountdownEnabled = false
            vm.autoReconnectEnabled = true
            vm.reconnectWindow = .fiveMinutes

            let receiverPort = try freeLoopbackPort()
            receiver = RestartingReceiver(ffmpeg: ffmpeg, url: "rtmp://127.0.0.1:\(receiverPort)/live/stress-key-1", folder: folder)
            try receiver.start()
            proxy = try FaultProxy(forwardingTo: receiverPort)
            vm.updateDestination(StreamDestinationConfig(platform: .youtube, isEnabled: true,
                                                         ingestURL: "rtmp://127.0.0.1:\(proxy.port)/live", streamKey: "stress-key-1"))
            if cleanSecondDestination {
                let port = try freeLoopbackPort()
                let cleanFolder = folder.appendingPathComponent("clean", isDirectory: true)
                try FileManager.default.createDirectory(at: cleanFolder, withIntermediateDirectories: true)
                let clean = RestartingReceiver(ffmpeg: ffmpeg, url: "rtmp://127.0.0.1:\(port)/live/stress-key-2", folder: cleanFolder)
                try clean.start()
                cleanReceiver = clean
                vm.updateDestination(StreamDestinationConfig(platform: .twitch, isEnabled: true,
                                                             ingestURL: "rtmp://127.0.0.1:\(port)/live", streamKey: "stress-key-2"))
            } else {
                cleanReceiver = nil
            }
            for destination in vm.destinations where destination.isEnabled && ![.youtube, .twitch].contains(destination.platform)
                || (!cleanSecondDestination && destination.platform == .twitch && destination.isEnabled) {
                var off = destination
                off.isEnabled = false
                vm.updateDestination(off)
            }
            vm.flushPendingDestinationSaves()
            vm.$streamState.sink { [unowned self] state in
                let text = "\(state)"
                if self.streamStates.last != text { self.streamStates.append(text) }
            }.store(in: &sinks)
            vm.$statusBanner.sink { [unowned self] banner in
                if let banner { self.banners.append(banner) }
            }.store(in: &sinks)
            vm.startMediaPipeline()
        }

        @discardableResult
        func wait(_ what: String, timeout: Double, until condition: () -> Bool) async -> Double? {
            let begin = now
            while !condition() {
                if now - begin > timeout {
                    print("STRESS timeout waiting for \(what) after \(timeout) s")
                    return nil
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return now - begin
        }

        func finish() async {
            vm.stopStream()
            vm.stopRecording()
            await wait("idle", timeout: 60) { !vm.streamState.isActive && !vm.recordingState.isActive }
            await vm.shutdown()
            release()
        }

        /// Stops the fixture's proxy and receiver and drops the test preferences.
        func release() {
            proxy.stop()
            receiver.stop()
            cleanReceiver?.stop()
            TestStorage.makeDefaults().removePersistentDomain(forName: suite)
        }
    }

    private struct Probe {
        var videoEnd = 0.0, audioEnd = 0.0, videoPackets = 0, audioPackets = 0
        var decodeErrors: [String] = []
        var drift: Double { abs(videoEnd - audioEnd) }
    }

    /// Last packet time of each stream and every decode error, read with FFmpeg's own tools.
    private static func probe(_ file: URL, ffmpeg: String) throws -> Probe {
        func run(_ tool: String, _ arguments: [String]) throws -> (out: String, err: String, status: Int32) {
            let process = Process(), out = Pipe(), err = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = out
            process.standardError = err
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let errors = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (String(decoding: data, as: UTF8.self), String(decoding: errors, as: UTF8.self), process.terminationStatus)
        }
        let ffprobe = (ffmpeg as NSString).deletingLastPathComponent + "/ffprobe"
        var result = Probe()
        let packets = try run(ffprobe, ["-v", "error", "-show_entries", "packet=codec_type,pts_time,duration_time",
                                        "-of", "csv=p=0", file.path])
        for line in packets.out.split(separator: "\n") {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, let pts = Double(fields[1]) else { continue }
            let end = pts + (Double(fields[2]) ?? 0)
            if fields[0] == "video" { result.videoPackets += 1; result.videoEnd = max(result.videoEnd, end) }
            if fields[0] == "audio" { result.audioPackets += 1; result.audioEnd = max(result.audioEnd, end) }
        }
        let decode = try run(ffmpeg, ["-v", "error", "-i", file.path, "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"])
        result.decodeErrors = decode.err.split(separator: "\n").map(String.init) + (decode.status == 0 ? [] : ["exit \(decode.status)"])
        return result
    }

    private func requireStress() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_STRESS"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_STRESS=1 to run the real-pipeline stress tests.")
        }
    }

    // MARK: Rapid toggling

    /// Go Live, Stop, Record, Pause and Stop Recording in a seeded random order with
    /// gaps from 0 to 1.5 s, including presses during startup and finalization.
    @MainActor
    func testRapidGoLiveStopAndRecordTogglingLeavesNothingBehind() async throws {
        try requireStress()
        let rig = try Rig(name: "toggle")
        let seed = UInt64(ProcessInfo.processInfo.environment["STREAMSHADOWS_STRESS_SEED"] ?? "") ?? 0x5EED_2026_1216
        var generator = SplitMix64(seed: seed)
        let vm = rig.vm
        let gaps: [UInt64] = [0, 0, 50, 150, 400, 900, 1500]
        var actions: [String] = []
        for _ in 0..<60 {
            switch generator.next() % 5 {
            case 0: vm.startStream(); actions.append("live")
            case 1: vm.stopStream(); actions.append("stop")
            case 2: vm.startRecording(); actions.append("rec")
            case 3: vm.togglePauseRecording(); actions.append("pause")
            default: vm.stopRecording(); actions.append("stoprec")
            }
            try await Task.sleep(for: .milliseconds(gaps[Int(generator.next() % UInt64(gaps.count))]))
        }
        print("STRESS toggle seed=\(seed) actions=\(actions.joined(separator: " "))")
        vm.stopStream()
        vm.stopRecording()
        let settled = await rig.wait("everything to stop", timeout: 60) {
            !vm.streamState.isActive && !vm.recordingState.isActive
        }
        XCTAssertNotNil(settled, "Still active: stream \(vm.streamState), recording \(vm.recordingState)")
        let lingering = await rig.wait("publishers and recorders to exit", timeout: 15) { ChildProcesses.publishers().isEmpty }
        let leftovers = ChildProcesses.publishers().compactMap { ChildProcesses.commandLine(of: $0)?.prefix(160) }
        let states = rig.streamStates
        let errors = states.filter { $0.hasPrefix("error") }
        await rig.finish()

        print("STRESS toggle stream states=\(states.count) errors=\(errors) banners=\(rig.banners.count)")
        XCTAssertNotNil(lingering, "FFmpeg left running after Stop: \(leftovers)")
        XCTAssertTrue(errors.isEmpty, "Toggling quickly must not surface a stream error: \(errors)")
        XCTAssertEqual(vm.streamState, .idle)

        let files = try FileManager.default.contentsOfDirectory(at: rig.folder, includingPropertiesForKeys: nil)
        let staged = files.filter { $0.lastPathComponent.hasPrefix(".streamshadows-") }
        XCTAssertTrue(staged.isEmpty, "Unfinalized takes: \(staged.map(\.lastPathComponent))")
        let takes = files.filter { $0.pathExtension == "mp4" }
        XCTAssertFalse(takes.isEmpty, "The sequence never produced a recording")
        for take in takes {
            let probe = try Self.probe(take, ffmpeg: rig.ffmpeg)
            print(String(format: "STRESS toggle take %@ video %.2f s (%d) audio %.2f s (%d) errors %d",
                         take.lastPathComponent, probe.videoEnd, probe.videoPackets, probe.audioEnd, probe.audioPackets,
                         probe.decodeErrors.count))
            XCTAssertTrue(probe.decodeErrors.isEmpty, "\(take.lastPathComponent): \(probe.decodeErrors.prefix(3))")
            if probe.videoEnd >= 1 {
                XCTAssertLessThan(probe.drift, 0.25, "\(take.lastPathComponent) audio and video end apart")
            }
        }
    }

    // MARK: Quit

    /// Quit while recording, and quit right after Stop while the take is finalizing.
    /// Each time the take must be saved whole, with no staging file or FFmpeg left behind.
    @MainActor
    func testQuitWhileRecordingAndWhileFinalizingSavesTheWholeTake() async throws {
        try requireStress()
        for stopFirst in [false, true] {
            let rig = try Rig(name: stopFirst ? "quit-finalizing" : "quit-recording")
            let vm = rig.vm
            vm.startStream()
            vm.startRecording()
            let ready = await rig.wait("live and recording", timeout: 30) { vm.streamState.isLive && vm.recordingState.isRecording }
            XCTAssertNotNil(ready, "\(vm.streamState) \(vm.recordingState)")
            try await Task.sleep(for: .seconds(6))
            if stopFirst { vm.stopRecording() }
            let quitAt = rig.now
            await vm.shutdown()
            let quitSeconds = rig.now - quitAt
            let exited = await rig.wait("children to exit", timeout: 10) { ChildProcesses.publishers().isEmpty }
            rig.release()

            let files = try FileManager.default.contentsOfDirectory(at: rig.folder, includingPropertiesForKeys: nil)
            let staged = files.filter { $0.lastPathComponent.hasPrefix(".streamshadows-") }
            let takes = files.filter { $0.pathExtension == "mp4" && !$0.lastPathComponent.hasPrefix(".") }
            let label = stopFirst ? "while finalizing" : "while recording"
            XCTAssertNotNil(exited, "FFmpeg still running after quit \(label)")
            XCTAssertTrue(staged.isEmpty, "Quit \(label) left \(staged.map(\.lastPathComponent))")
            XCTAssertEqual(takes.count, 1, "Quit \(label): \(files.map(\.lastPathComponent))")
            guard let take = takes.first else { continue }
            let probe = try Self.probe(take, ffmpeg: rig.ffmpeg)
            print(String(format: "STRESS quit %@: shutdown %.2f s, take video %.2f s audio %.2f s drift %.3f s errors %d",
                         label, quitSeconds, probe.videoEnd, probe.audioEnd, probe.drift, probe.decodeErrors.count))
            XCTAssertTrue(probe.decodeErrors.isEmpty, "\(label): \(probe.decodeErrors.prefix(3))")
            XCTAssertGreaterThan(probe.videoEnd, 5, "Quit \(label) lost the end of the take")
            XCTAssertLessThan(probe.drift, 0.25)
        }
    }

    // MARK: A stalled uplink

    /// The path goes silent without a reset, as when Wi-Fi hangs. The studio must
    /// stop showing Live, reconnect on its own and resume once bytes flow again.
    @MainActor
    func testStalledUplinkIsDetectedAndRecovers() async throws {
        try requireStress()
        let rig = try Rig(name: "stall")
        let vm = rig.vm
        vm.startStream()
        let live = await rig.wait("live", timeout: 30) { vm.streamState.isLive }
        XCTAssertNotNil(live)
        try await Task.sleep(for: .seconds(10))
        let before = vm.telemetry
        rig.proxy.set(.stall)
        let detected = await rig.wait("stall detection", timeout: 90) { !vm.streamState.isLive }
        let during = vm.telemetry
        print(String(format: "STRESS stall detected after %.1f s as %@; frames %d→%d dropped %d→%d backlog %.0f ms; last error %@",
                     detected ?? -1, "\(vm.streamState)", before.framesSent, during.framesSent,
                     before.droppedFrames, during.droppedFrames, during.socketBacklogMs ?? -1, vm.statusBanner ?? "none"))
        rig.proxy.set(.pass)
        let recovered = await rig.wait("recovery", timeout: 90) { vm.streamState.isLive }
        print(String(format: "STRESS stall recovered %.1f s after the path returned", recovered ?? -1))
        await rig.finish()
        XCTAssertNotNil(detected, "A silent uplink was shown as Live for 90 s")
        // FFmpeg's frame counter stops once the send queue holds the latency budget; the watchdog acts 15 s later.
        XCTAssertLessThanOrEqual(detected ?? .infinity, 25, "Stall detection slower than the 15 s watchdog allows")
        XCTAssertNotNil(recovered, "No recovery after the path returned: \(vm.streamState)")
    }

    /// One multistream destination goes silent while the other keeps sending. The silent
    /// one must leave Sending and retry on its own; its peer must never restart.
    @MainActor
    func testStalledDestinationIsDetectedWhileItsPeerKeepsSending() async throws {
        try requireStress()
        let rig = try Rig(name: "route-stall", cleanSecondDestination: true)
        let vm = rig.vm
        var peerChanges: [String] = []
        let watch = vm.$routes.sink { routes in
            if let twitch = routes[.twitch], twitch != .sending, twitch != .connecting { peerChanges.append("\(twitch)") }
        }
        defer { watch.cancel() }
        vm.startStream()
        let both = await rig.wait("both sending", timeout: 30) { vm.routes[.youtube] == .sending && vm.routes[.twitch] == .sending }
        XCTAssertNotNil(both, "\(vm.routes)")
        try await Task.sleep(for: .seconds(10))
        rig.proxy.set(.stall)
        let detected = await rig.wait("stalled route to leave Sending", timeout: 120) { vm.routes[.youtube] != .sending }
        print(String(format: "STRESS route stall: left Sending after %.1f s as %@", detected ?? -1, "\(vm.routes[.youtube].map { "\($0)" } ?? "nil")"))
        rig.proxy.set(.pass)
        let back = await rig.wait("stalled route to send again", timeout: 90) { vm.routes[.youtube] == .sending }
        print(String(format: "STRESS route stall: sending again %.1f s after the path returned; peer changes %@",
                     back ?? -1, peerChanges.joined(separator: ",")))
        await rig.finish()
        XCTAssertNotNil(detected, "A silent destination was shown as Sending for 120 s")
        XCTAssertLessThanOrEqual(detected ?? .infinity, 25, "Slower than the 15 s route watchdog allows")
        XCTAssertNotNil(back, "The destination did not come back after the path returned")
        XCTAssertTrue(peerChanges.isEmpty, "The healthy destination was disturbed: \(peerChanges)")
    }

    // MARK: Sleep and wake

    /// Sleep pauses the take, the connection drops while asleep, and wake reconnects.
    /// The take must hold only the awake time and stay in sync.
    @MainActor
    func testSleepAndWakeDuringARecordedLiveStream() async throws {
        try requireStress()
        let rig = try Rig(name: "sleep")
        let vm = rig.vm
        vm.startStream()
        vm.startRecording()
        let live = await rig.wait("live", timeout: 30) { vm.streamState.isLive && vm.recordingState.isRecording }
        XCTAssertNotNil(live, "Did not go live and record: \(vm.streamState) \(vm.recordingState)")
        try await Task.sleep(for: .seconds(10))

        vm.handleSystemWillSleep()
        XCTAssertTrue(vm.recordingState.isPaused, "Sleep must pause the recording")
        // The network goes away while the Mac sleeps.
        rig.proxy.set(.refuse)
        rig.proxy.resetAll()
        let asleep = rig.now
        await rig.wait("reconnecting", timeout: 30) { if case .reconnecting = vm.streamState { return true }; return false }
        try await Task.sleep(for: .seconds(8))
        rig.proxy.set(.pass)
        vm.handleSystemDidWake()
        let banner = vm.statusBanner ?? ""
        XCTAssertTrue(banner.contains("asleep"), banner)
        XCTAssertTrue(vm.recordingState.isPaused, "Wake must not resume the recording on its own")
        let recovered = await rig.wait("live after wake", timeout: 90) { vm.streamState.isLive }
        XCTAssertNotNil(recovered, "No recovery after wake: \(vm.streamState)")
        print(String(format: "STRESS sleep asleep %.1f s, live again %.1f s after wake; banner: %@",
                     rig.now - asleep - (recovered ?? 0), recovered ?? -1, banner))

        vm.togglePauseRecording()
        try await Task.sleep(for: .seconds(10))
        vm.stopRecording()
        await rig.wait("recording saved", timeout: 60) { vm.recordingState == .idle }
        let take = try XCTUnwrap(vm.lastRecordingURL, "No saved take: \(vm.recordingState)")
        await rig.finish()

        let probe = try Self.probe(take, ffmpeg: rig.ffmpeg)
        print(String(format: "STRESS sleep take video %.2f s audio %.2f s drift %.3f s errors %d",
                     probe.videoEnd, probe.audioEnd, probe.drift, probe.decodeErrors.count))
        XCTAssertTrue(probe.decodeErrors.isEmpty, "\(probe.decodeErrors.prefix(3))")
        // About 20 s awake; the 10+ s asleep must not be in the file.
        XCTAssertGreaterThan(probe.videoEnd, 17)
        XCTAssertLessThan(probe.videoEnd, 25, "The take contains the time asleep")
        XCTAssertLessThan(probe.drift, 0.25, "Audio and video drifted across the pause")
    }

    // MARK: A filling volume

    /// A take on a small volume first stops itself at the space reserve, then
    /// another writer fills the volume outright. The stream must stay live
    /// throughout and each take must be readable up to where it ended.
    @MainActor
    func testRecordingOnAFillingVolumeEndsSafelyWhileTheStreamStaysLive() async throws {
        try requireStress()
        guard let path = ProcessInfo.processInfo.environment["STREAMSHADOWS_SMALL_VOLUME"] else {
            throw XCTSkip("Set STREAMSHADOWS_SMALL_VOLUME to a mounted disk image of at most 2 GB.")
        }
        let volume = URL(fileURLWithPath: path, isDirectory: true)
        let capacity = try XCTUnwrap(volume.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity)
        // Never fill the host disk.
        guard capacity <= 2_000_000_000 else { throw XCTSkip("\(path) is \(capacity / 1_000_000) MB; use a disk image of 2 GB or less.") }
        let manager = FileManager.default
        let takes = volume.appendingPathComponent("takes-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: takes, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: takes) }
        func free() -> Int64 { LocalRecorder.availableDiskSpaceBytes(for: volume) ?? 0 }
        /// Writes zeros until the volume reports `leaving` bytes free, or until it is full.
        func fill(_ name: String, leaving: Int64) -> Int64 {
            let file = takes.appendingPathComponent(name)
            manager.createFile(atPath: file.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: file) else { return 0 }
            defer { try? handle.close() }
            let block = Data(count: 4 << 20)
            var written: Int64 = 0
            while free() - Int64(block.count) > leaving {
                do { try handle.write(contentsOf: block) } catch { break }
                written += Int64(block.count)
            }
            if leaving == 0 {
                let small = Data(count: 64 << 10)
                while (try? handle.write(contentsOf: small)) != nil { written += Int64(small.count) }
            }
            try? handle.synchronize()
            return written
        }

        let rig = try Rig(name: "volume", recordings: takes)
        let vm = rig.vm
        vm.startStream()
        let live = await rig.wait("live", timeout: 30) { vm.streamState.isLive }
        XCTAssertNotNil(live)

        // 1. The space reserve stops the take and saves it.
        vm.startRecording()
        await rig.wait("recording", timeout: 15) { vm.recordingState.isRecording }
        XCTAssertTrue(vm.recordingState.isRecording, "\(vm.recordingState)")
        // Bring the volume near the reserve, then let another writer add 2 MB/s, as a filling disk would,
        // until the take ends. It never goes more than 30 MB below the reserve.
        var reserveFill = fill("filler-reserve", leaving: LocalRecorder.minimumFreeDiskBytes + 20_000_000)
        let reserveStart = rig.now
        let growing = takes.appendingPathComponent("filler-growing")
        manager.createFile(atPath: growing.path, contents: nil)
        let grower = try FileHandle(forWritingTo: growing)
        while vm.recordingState.isRecording, rig.now - reserveStart < 120,
              free() > LocalRecorder.minimumFreeDiskBytes - 30_000_000 {
            try? grower.write(contentsOf: Data(count: 512 << 10))
            reserveFill += 512 << 10
            try await Task.sleep(for: .milliseconds(250))
        }
        try? grower.close()
        let stopped = await rig.wait("reserve stop", timeout: 60) { !vm.recordingState.isActive }
        print(String(format: "STRESS volume reserve: filled %.0f MB, take ended after %.1f s as %@, free %.0f MB, banner %@",
                     Double(reserveFill) / 1e6, stopped ?? -1, "\(vm.recordingState)", Double(free()) / 1e6, vm.statusBanner ?? "none"))
        XCTAssertNotNil(stopped, "The take never stopped at the reserve")
        XCTAssertEqual(vm.recordingState, .idle, "Stopping at the reserve must save the take")
        XCTAssertTrue(vm.statusBanner?.contains("reserve space") == true, vm.statusBanner ?? "no banner")
        XCTAssertTrue(vm.streamState.isLive, "The stream must stay live: \(vm.streamState)")
        let reserveTake = try XCTUnwrap(vm.lastRecordingURL)
        let reserveProbe = try Self.probe(reserveTake, ffmpeg: rig.ffmpeg)
        print(String(format: "STRESS volume reserve take %.1f s video, %.1f s audio, errors %d (started %.1f s into the run)",
                     reserveProbe.videoEnd, reserveProbe.audioEnd, reserveProbe.decodeErrors.count, reserveStart))
        XCTAssertTrue(reserveProbe.decodeErrors.isEmpty, "\(reserveProbe.decodeErrors.prefix(3))")
        XCTAssertLessThan(reserveProbe.drift, 0.25)

        // 2. Another writer fills the volume faster than the reserve check can react.
        try manager.removeItem(at: takes.appendingPathComponent("filler-reserve"))
        try manager.removeItem(at: growing)
        try manager.removeItem(at: reserveTake)
        vm.statusBanner = nil
        vm.startRecording()
        await rig.wait("second recording", timeout: 15) { vm.recordingState.isRecording }
        XCTAssertTrue(vm.recordingState.isRecording, "\(vm.recordingState)")
        // Wait until the first fragments are on disk; fragmented MP4 writes one per keyframe interval.
        var growth: [String] = []
        let recordingStart = rig.now
        while rig.now - recordingStart < 12 {
            let size = vm.recorder.inProgressURL.flatMap { try? LocalRecorder.recordingFileSize(at: $0) } ?? 0
            growth.append(String(format: "%.1f:%lld", rig.now - recordingStart, size))
            if size > 64 << 10, rig.now - recordingStart > 4 { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        print("STRESS volume staged size before the fill (s:bytes): \(growth.joined(separator: " "))")
        let fullFill = fill("filler-full", leaving: 0)
        let ended = await rig.wait("take to end on a full volume", timeout: 90) { !vm.recordingState.isActive }
        let outcome = "\(vm.recordingState)"
        print(String(format: "STRESS volume full: filled %.0f MB, free %lld bytes, take ended after %.1f s as %@; stream %@",
                     Double(fullFill) / 1e6, free(), ended ?? -1, outcome, "\(vm.streamState)"))
        XCTAssertNotNil(ended, "The take hung on a full volume: \(vm.recordingState)")
        XCTAssertTrue(vm.streamState.isLive, "A full recording volume must not end the stream: \(vm.streamState)")
        let files = try manager.contentsOfDirectory(at: takes, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "mp4" }
        XCTAssertEqual(files.count, 1, "Exactly one saved or partial take: \(files.map(\.lastPathComponent))")
        if let partial = files.first {
            // Keep the evidence off the scratch volume.
            try? manager.copyItem(at: partial, to: rig.folder.appendingPathComponent("full-volume-" + partial.lastPathComponent))
            let probe = try Self.probe(partial, ffmpeg: rig.ffmpeg)
            print(String(format: "STRESS volume full take %@ video %.1f s audio %.1f s, decode errors %d: %@",
                         partial.lastPathComponent, probe.videoEnd, probe.audioEnd, probe.decodeErrors.count,
                         probe.decodeErrors.prefix(2).joined(separator: " / ")))
            XCTAssertGreaterThan(probe.videoEnd, 2, "The take before the volume filled must be readable")
        }
        if case .error(let message) = vm.recordingState {
            XCTAssertTrue(message.contains("space") || message.contains("Partial"), message)
        }

        // 3. With space back, recording works again.
        try manager.removeItem(at: takes.appendingPathComponent("filler-full"))
        for file in files { try? manager.removeItem(at: file) }
        if case .error = vm.recordingState { vm.recordingState = .idle }
        vm.startRecording()
        await rig.wait("recording after space returns", timeout: 15) { vm.recordingState.isRecording }
        XCTAssertTrue(vm.recordingState.isRecording, "Could not record again: \(vm.recordingState)")
        try await Task.sleep(for: .seconds(3))
        vm.stopRecording()
        await rig.wait("final save", timeout: 30) { vm.recordingState == .idle }
        XCTAssertTrue(vm.streamState.isLive, "\(vm.streamState)")
        print("STRESS volume stream states: \(rig.streamStates.joined(separator: " → ").prefix(600))")
        await rig.finish()
    }
}

/// A small, seedable generator so a failing order can be replayed.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E9B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
