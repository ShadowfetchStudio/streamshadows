import Foundation
import os
import Darwin

public enum RTMPStreamerError: LocalizedError, Sendable {
    case alreadyStreaming
    case invalidConfiguration(String)
    case ffmpegNotFound
    case noValidDestinations
    case pipeCreationFailed(String)
    case processFailedToStart(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyStreaming: return "A stream is already active or finishing."
        case .invalidConfiguration(let message): return message
        case .ffmpegNotFound:
            return "FFmpeg was not found. Install FFmpeg (e.g. `brew install ffmpeg`) or set its path in the Output tab."
        case .noValidDestinations:
            return "Enable at least one destination (YouTube, Twitch, Kick, X or another service) with a valid rtmp:// or rtmps:// URL and stream key."
        case .pipeCreationFailed(let msg):
            return "Failed to initialize media pipes: \(msg)"
        case .processFailedToStart(let msg):
            return "Failed to launch FFmpeg encoder: \(msg)"
        }
    }
}

/// Manages FFmpeg hardware/software encoding and RTMP(S) output to one or multiple platforms.
public final class RTMPStreamer: @unchecked Sendable {
    public static let maxPendingVideoFrames = 1
    public static let maxPendingAudioFrames = StreamLatencyMode.balanced.liveSendBudgetMs / Int(LiveAudioClock.chunkMs)

    /// Silent PCM written ahead of the first software-encoded picture. The whole
    /// software timeline moves by the same amount, so A/V sync is unchanged.
    ///
    /// FLV rejects any packet whose DTS is below the first packet it wrote
    /// ("Error muxing a packet"). With the 50 ms interleave window, either track can
    /// reach the muxer first, depending on when x264 and AAC finish. The lead-in gives
    /// AAC both the earliest DTS and the first bytes FFmpeg reads, so audio is written
    /// first and every later packet is at or after it. Routes and replay start at a
    /// keyframe and discard it. The hardware path copies video and needs no lead-in.
    static let softwareLeadInMs: UInt64 = 100

    private let lock = NSLock()
    private let lifecycle = NSLock()
    private let finalization = DispatchGroup()
    private var process: Process?

    private var stdinHandle: FileHandle?
    private var isStopping = true
    private var secretsToRedact: [String] = []
    private var lastErrorLine: String?
    private var videoCadence: PublisherFrameCadence?
    private var latestFrame = 0
    private var lastProgress = DispatchTime.now()
    private var watchdog: DispatchSourceTimer?
    private var platforms: [StreamingPlatform] = []
    private var destinationHub: DestinationHub?
    private var publishingConnection: PublishingConnection?
    var onRouteChange: (@Sendable (StreamingPlatform, RouteState) -> Void)?

    func setDestination(_ platform: StreamingPlatform, enabled: Bool) {
        lock.withLock { destinationHub }?.setEnabled(enabled, for: platform)
    }

    public var onDestinationFailure: (@Sendable (StreamingPlatform) -> Void)?

    // Latest-frame 1-slot video mailbox: under backpressure, replaces the stale waiting frame
    // instead of building a multi-frame FIFO queue.
    private var latestPendingVideoFrame: PooledFrameBuffer?
    private var latestPendingVideoEnqueueNs: UInt64 = 0
    private var videoDrainScheduled = false
    private var scheduledPCMBlocks: Int = 0
    private var droppedFrames = 0
    // Separate initial pipe negotiation from later encoder pressure and stale send packets.
    private var startupReplacements = 0
    var videoDropCounts: (startup: Int, encoder: Int, send: Int) {
        lock.withLock { (startupReplacements, droppedFrames - startupReplacements, liveQueue.droppedVideoPackets) }
    }
    public var droppedVideoFrames: Int { lock.withLock { droppedFrames + liveQueue.droppedVideoPackets } }
    /// 20 ms PCM blocks discarded because they waited longer than the live send budget.
    var droppedAudioBlocks: Int { lock.withLock { liveQueue.droppedAudioPackets } }
    private var latestPipelineLatencyMs: Double?
    public var currentPipelineLatencyMs: Double? { lock.withLock { latestPipelineLatencyMs } }

    // The same age-bounded queue holds native encoded media or the software publisher's pending PCM.
    private var liveQueue = LiveSendQueue(budgetMs: StreamLatencyMode.ultraLow.liveSendBudgetMs)
    private var liveDrainScheduled = false
    private var bitrateController: AdaptiveBitrateController?
    private var pendingBitrateKbps: Int?
    private var keyframeRequested = false
    private var droppedSinceObservation = false
    private var streamOriginNs: UInt64 = 0
    private var audioClock = LiveAudioClock()
    private var sendMetrics = LiveSendMetrics() // Protected by lock.
    private var rateTransition: (boundaryNs: UInt64, backlogMs: Double, previous: Int, next: Int)?
    private var pacer = LivePacer() // Owned by encodedWriteQueue.
    private var liveTimeline = LiveTimeline() // Owned by encodedWriteQueue.
    // Backlog on FFmpeg's connection, refreshed at most every 15 ms. Owned by encodedWriteQueue.
    private var monitorsSocketBacklog = false
    private var socketBacklogMs: Double = 0
    private var socketBacklogSampledNs: UInt64 = 0
    private var activeAudioKbps = 0
    private var latestSendDelayMs: Double?
    private var liveBitrateKbps: Int?
    /// Smoothed time from capture until a packet is handed to the network muxer.
    public var currentSendDelayMs: Double? { lock.withLock { latestSendDelayMs } }
    /// Bitrate the hardware encoder is producing after congestion control.
    public var currentLiveBitrateKbps: Int? { lock.withLock { liveBitrateKbps } }

    private var nv12Converter: NV12Converter? // Owned by videoWriteQueue.
    private var vtEncoder: VideoToolboxEncoder? // Owned by videoWriteQueue.
    private var useNativeHardwareEncoder = false
    private var hasWrittenFirstVideoPacket = false
    private var activeVideoSize: (width: Int, height: Int) = (0, 0)
    private var activePublishingFPS: Int = 30
    private var activeBitrateKbps: Int = 3000
    private var activeKeyframeIntervalSeconds: Int = 1
    private var activeLatencyMode: StreamLatencyMode = .ultraLow

    private let videoWriteQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.rtmp.video", qos: .userInteractive)
    private let encodedWriteQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.rtmp.encoded", qos: .userInteractive)

    public var onTelemetry: (@Sendable (StreamTelemetry) -> Void)?
    public var onLogLine: (@Sendable (String) -> Void)?
    public var onTerminated: (@Sendable (Int32, String?) -> Void)?

    public init() {
        // Ignore SIGPIPE so writing to a closed FFmpeg FIFO returns EPIPE instead of terminating the app
        signal(SIGPIPE, SIG_IGN)
    }

    public static func detectFFmpegPath(customPath: String = "") -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func isExecutableFile(_ path: String) -> Bool {
            var info = stat()
            return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
                && FileManager.default.isExecutableFile(atPath: path)
        }
        var candidates: [String] = []
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            return isExecutableFile(trimmedCustom) ? trimmedCustom : nil
        }
        if let bundlePath = Bundle.main.resourcePath {
            candidates.append("\(bundlePath)/ffmpeg")
        }
        candidates.append(contentsOf: [
            "\(home)/.local/bin/ffmpeg",
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ])

        for path in candidates where isExecutableFile(path) {
            return path
        }

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let candidate = "\(dir)/ffmpeg"
                if isExecutableFile(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Escapes special characters for FFmpeg's `tee` muxer target syntax.
    public static func escapeTeeTarget(_ target: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(target.count + 8)
        for ch in target {
            switch ch {
            case "\\", "|", "[", "]", "'":
                escaped.append("\\")
                escaped.append(ch)
            default:
                escaped.append(ch)
            }
        }
        return escaped
    }

    /// A single input carries timestamped Matroska. Supplying two paths selects the raw FIFO CLI format.
    public static func buildFFmpegArguments(
        videoPipePath: String = "pipe:0",
        audioPipePath: String? = nil,
        preset: VideoQualityPreset,
        encoder: VideoEncoderPreference,
        destinationURLs: [String],
        platforms: [StreamingPlatform] = [],
        autoReconnect: Bool = true,
        latencyMode: StreamLatencyMode = .ultraLow,
        useNativeVideoToolbox: Bool? = nil,
        localFLV: Bool = false
    ) -> [String] {
        let profile = PublishingProfile(preset: preset, platforms: platforms, latencyMode: latencyMode)
        let fps = profile.fps
        let keyframeSeconds = profile.keyframeSeconds
        let videoKbps = profile.videoKbps
        let nativeVT = useNativeVideoToolbox ?? (encoder == .hardwareVideoToolbox)

        var args: [String] = nativeVT
            ? ["-hide_banner", "-loglevel", "warning", "-stats"]
            : ["-nostdin", "-hide_banner", "-loglevel", "warning", "-stats"]

        if nativeVT {
            args += RawCaptureInputs.matroskaArguments()
            args += [
                "-map", "0:v:0",
                "-map", "0:a:0",
                "-c:v", "copy",
                // No B-frames. Reuse the accurate capture PTS for both clocks instead of
                // synthesizing decode times by accumulating rounded frame durations.
                "-bsf:v", "setts=ts=PTS",
                "-max_delay", "0",
                "-max_interleave_delta", "1000",
                "-muxdelay", "0",
                "-muxpreload", "0"
            ]
        } else {
            if let audioPipePath {
                args += RawCaptureInputs.arguments(video: videoPipePath, audio: audioPipePath,
                                                   preset: preset, fps: fps, latencyMode: latencyMode)
                args += ["-map", "0:v:0", "-map", "1:a:0",
                         "-vf", "settb=1/1000,setpts=(RTCTIME-RTCSTART)/(1000000*TB)"]
            } else {
                args += RawCaptureInputs.matroskaArguments(path: videoPipePath)
                args += ["-map", "0:v:0", "-map", "0:a:0"]
            }
            args += [
                "-c:v", encoder.rawValue,
                // Capture arrives as NV12, which both encoders accept. Requesting yuv420p made
                // swscale split the chroma planes only for x264 to interleave them again.
                "-pix_fmt", "nv12",
                // Never duplicate frames to hit a constant rate: on a slow uplink invented duplicates
                // would be encoded at full CBR ahead of fresh pictures and the delay would only grow.
                // Frames StreamShadows skipped stay skipped, which also lowers the bitrate to fit.
                "-fps_mode", "vfr",
                "-enc_time_base:v", "1/1000",
                "-bf", "0",
                "-g", "\(fps * keyframeSeconds)",
                "-b:v", "\(videoKbps)k",
                "-max_delay", "0",
                "-max_interleave_delta", "50000"
            ]

            if encoder == .hardwareVideoToolbox {
                // VideoToolbox treats -constant_bit_rate and -maxrate (DataRateLimits) as mutually exclusive:
                // passing -maxrate silently disables CBR and causes bitrate to collapse on low-motion scenes.
                args.append(contentsOf: [
                    "-profile:v", "high",
                    "-coder", "cabac",
                    "-constant_bit_rate", "true",
                    "-prio_speed", "true",
                    "-realtime", "true"
                ])
            } else {
                let bufsizeKbps = latencyMode == .ultraLow ? videoKbps : videoKbps * 2
                args.append(contentsOf: [
                    "-minrate", "\(videoKbps)k",
                    "-maxrate", "\(videoKbps)k",
                    "-bufsize", "\(bufsizeKbps)k",
                    "-preset", "veryfast",
                    "-tune", "zerolatency",
                    // Sliced threads default to one per logical core. Four slices kept 1080p60
                    // in real time with about 14 percent fewer CPU cycles in round 12.
                    "-threads", "4",
                    // The frame-count GOP can span many seconds when capture or x264 drops frames.
                    // A recovered destination needs an IDR on the next available deadline frame.
                    "-force_key_frames", "expr:if(isnan(prev_forced_t),1,gte(t,prev_forced_t+\(keyframeSeconds)))",
                    "-forced-idr", "1",
                    // fps= tells x264's rate control the real frame rate; with the millisecond timebase it
                    // would otherwise budget CBR for 1000 fps and collapse to about 100 kbps on static scenes.
                    "-x264-params", "nal-hrd=cbr:rc-lookahead=0:sync-lookahead=0:sliced-threads=1:fps=\(fps)"
                ])
            }
        }

        // Audio encoding
        args.append(contentsOf: [
            "-c:a", "aac",
            "-b:a", "\(profile.audioKbps)k",
            "-ar", "48000",
            "-ac", "2"
        ])

        if localFLV {
            args += ["-flush_packets", "1", "-flvflags", "no_duration_filesize", "-f", "flv", "pipe:1"]
            return args
        }
        let sendBuffer = sendBufferBytes(profile: profile, latencyMode: latencyMode)
        if destinationURLs.count == 1, let onlyURL = destinationURLs.first {
            if onlyURL.lowercased().hasPrefix("rtmps://") {
                args.append(contentsOf: ["-tls_verify", "1"])
            }
            args.append(contentsOf: [
                "-tcp_nodelay", "1",
                // macOS auto-tunes TCP send buffers up to 4 MB (about 7 s of a 4.5 Mbps stream). Bound it so a
                // slow uplink pushes back into StreamShadows, which drops stale frames and lowers the bitrate.
                "-send_buffer_size", "\(sendBuffer)",
                "-rw_timeout", "10000000",
                "-fflags", "+flush_packets",
                "-flush_packets", "1",
                "-flvflags", "no_duration_filesize",
                "-f", "flv",
                onlyURL
            ])
        } else {
            // Each destination gets its own bounded encoded-packet queue.
            // Ultra-low mode tightens queue_size to keep latency low while still absorbing brief hiccups.
            var fifoOptions = "queue_size=\(latencyMode.multistreamFIFOQueueSize):drop_pkts_on_overflow=1:restart_with_keyframe=1"
            if autoReconnect {
                // Retry each interrupted output in its own FIFO worker. Bound retries so a
                // permanently unavailable destination is still reported by the tee muxer.
                fifoOptions += ":attempt_recovery=1:recover_any_error=1:max_recovery_attempts=3:recovery_wait_time=1"
            }
            args.append(contentsOf: ["-flags", "+global_header", "-flush_packets", "1", "-use_fifo", "1", "-fifo_options", fifoOptions])
            let teeTargets = destinationURLs
                .map { url in
                    let tls = url.lowercased().hasPrefix("rtmps://") ? ":tls_verify=1" : ""
                    return "[f=flv:onfail=ignore:tcp_nodelay=1:send_buffer_size=\(sendBuffer):rw_timeout=10000000:flvflags=no_duration_filesize\(tls)]\(escapeTeeTarget(url))"
                }
                .joined(separator: "|")
            args.append(contentsOf: [
                "-f", "tee",
                teeTargets
            ])
        }

        return args
    }

    /// Socket send buffer sized to a fraction of a second of the stream. TCP throughput is capped near
    /// buffer / round-trip time, so the 192 KB floor keeps distant or cellular ingest paths at full rate.
    public static func sendBufferBytes(profile: PublishingProfile, latencyMode: StreamLatencyMode) -> Int {
        let kbps = profile.videoKbps + profile.audioKbps
        let bytesPerSecond = kbps * 1000 / 8
        return max(192 * 1024, bytesPerSecond * latencyMode.sendBufferMilliseconds / 1000)
    }

    public static func redactSecrets(in text: String, secrets: [String]) -> String {
        var sanitized = text
        for secret in secrets where !secret.isEmpty {
            sanitized = sanitized.replacingOccurrences(of: secret, with: "••••••••")
        }
        return sanitized
    }

    /// Relocatable OpenSSL builds may point at the build machine's CA directory.
    /// Honor an explicit CA file or directory, otherwise supply the Mac's CA bundle.
    static func encoderEnvironment(_ inherited: [String: String], caBundle: String = "/etc/ssl/cert.pem") -> [String: String] {
        var environment = inherited
        // FFmpeg reports include the complete command line, including destination keys.
        environment.removeValue(forKey: "FFREPORT")
        if environment["SSL_CERT_FILE"] == nil, environment["SSL_CERT_DIR"] == nil,
           FileManager.default.isReadableFile(atPath: caBundle) {
            environment["SSL_CERT_FILE"] = caBundle
        }
        return environment
    }

    public func start(
        destinations: [StreamDestinationConfig],
        preset: VideoQualityPreset,
        encoder: VideoEncoderPreference,
        customFFmpegPath: String = "",
        autoReconnect: Bool = true,
        latencyMode: StreamLatencyMode = .ultraLow,
        retryWindow: ReconnectWindow = .fiveMinutes
    ) throws {
        let activeDestinations = destinations.filter { $0.isReadyToStream }
        try lifecycle.withLock {
            guard lock.withLock({ process == nil }) else { throw RTMPStreamerError.alreadyStreaming }
            if let issue = StreamDestinationConfig.setupIssue(in: destinations) {
                throw RTMPStreamerError.invalidConfiguration(issue)
            }
            try launch(activeDestinations: activeDestinations, preset: preset, encoder: encoder,
                       customFFmpegPath: customFFmpegPath, autoReconnect: autoReconnect, latencyMode: latencyMode,
                       retryWindow: retryWindow)
        }
        let profile = PublishingProfile(preset: preset, platforms: activeDestinations.map(\.platform), latencyMode: latencyMode)
        onLogLine?("Starting \(encoder.title) stream (\(preset.width)x\(preset.height) @ \(profile.fps)fps, \(profile.videoKbps) kbps, \(latencyMode.shortLabel) latency) to \(activeDestinations.map(\.platform.displayName).joined(separator: ", "))…")
        for note in profile.adjustments { onLogLine?(note.message) }
    }

    func startReplay(preset: VideoQualityPreset, encoder: VideoEncoderPreference, customFFmpegPath: String,
                     receive: @escaping @Sendable (FLVPacket, Data) -> Void) throws {
        try lifecycle.withLock {
            guard lock.withLock({ process == nil }) else { throw RTMPStreamerError.alreadyStreaming }
            try launch(activeDestinations: [], preset: preset, encoder: encoder, customFFmpegPath: customFFmpegPath,
                       autoReconnect: false, latencyMode: .ultraLow, replay: receive)
        }
    }

    private func launch(activeDestinations: [StreamDestinationConfig], preset: VideoQualityPreset,
                        encoder: VideoEncoderPreference, customFFmpegPath: String, autoReconnect: Bool,
                        latencyMode: StreamLatencyMode, retryWindow: ReconnectWindow = .fiveMinutes,
                        replay: (@Sendable (FLVPacket, Data) -> Void)? = nil) throws {
        guard let ffmpegPath = Self.detectFFmpegPath(customPath: customFFmpegPath) else {
            throw RTMPStreamerError.ffmpegNotFound
        }

        let urls = activeDestinations.compactMap { $0.fullRTMPURL }
        guard !urls.isEmpty || replay != nil else {
            throw RTMPStreamerError.noValidDestinations
        }

        let keys = activeDestinations.map { $0.streamKey.trimmingCharacters(in: .whitespacesAndNewlines) }
        let urlSecrets = activeDestinations.flatMap(\.urlSecretsToRedact)
        let rawSecrets = keys + urlSecrets
        // The tee muxer can print either the escaped target or the original URL.
        let secrets = Set(rawSecrets + rawSecrets.map(Self.escapeTeeTarget)).sorted { $0.count > $1.count }

        let platforms = activeDestinations.map(\.platform)
        let profile = PublishingProfile(preset: preset, platforms: platforms, latencyMode: latencyMode)
        let publishingFPS = profile.fps
        let keyframeSeconds = profile.keyframeSeconds
        let useNativeVT = (encoder == .hardwareVideoToolbox)

        let args = Self.buildFFmpegArguments(
            preset: preset,
            encoder: encoder,
            destinationURLs: activeDestinations.map { $0.ingestURL },
            platforms: platforms,
            autoReconnect: autoReconnect,
            latencyMode: latencyMode,
            useNativeVideoToolbox: useNativeVT, localFLV: activeDestinations.count != 1
        )

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        proc.environment = Self.encoderEnvironment(ProcessInfo.processInfo.environment)

        let stdinPipe = Pipe()
        // Give Process the handle explicitly so Foundation leaves the startup monitor's read end open.
        proc.standardInput = stdinPipe.fileHandleForReading
        if !useNativeVT {
            // A small, complete header fits the empty pipe before either producer can submit media.
            let header = TimestampedCapture.nv12Header(width: preset.width, height: preset.height, fps: publishingFPS)
            try stdinPipe.fileHandleForWriting.write(contentsOf: header)
        }
        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = FileHandle.nullDevice
        var hub: DestinationHub?
        let reader: FLVReader?
        let connection: PublishingConnection?
        if let replay {
            reader = FLVReader(process: proc, receive: replay)
            connection = nil
        } else if activeDestinations.count > 1 {
            // Report a destination failure once per outage: when it falls back to
            // background retry, or when it disconnects without one.
            let failing = OSAllocatedUnfairLock(initialState: Set<StreamingPlatform>())
            let routes = try DestinationHub(destinations: activeDestinations, binary: ffmpegPath, profile: profile,
                                            latency: latencyMode, reconnect: autoReconnect,
                                            retry: RouteRetryTiming(window: retryWindow)) { [weak self, weak proc] platform, state in
                guard let self, let proc, self.lock.withLock({ self.process === proc && !self.isStopping }) else { return }
                self.onRouteChange?(platform, state)
                let report: Bool = failing.withLock { reported in
                    switch state {
                    case .waiting, .disconnected: return reported.insert(platform).inserted
                    case .sending, .stopped: reported.remove(platform); return false
                    case .connecting, .retrying: return false
                    }
                }
                if report { self.onDestinationFailure?(platform) }
            }
            hub = routes
            connection = nil
            reader = FLVReader(process: proc) { packet, header in routes.receive(packet, preamble: header) }
        } else {
            reader = nil
            connection = try PublishingConnection(endpoint: PublishingEndpoint(activeDestinations[0]), process: proc, arguments: args)
        }
        let routes = hub

        lock.lock()
        self.process = proc
        self.destinationHub = routes
        self.publishingConnection = connection
        self.stdinHandle = useNativeVT ? stdinPipe.fileHandleForWriting : nil
        self.isStopping = false
        self.secretsToRedact = secrets
        self.lastErrorLine = nil
        self.videoCadence = PublisherFrameCadence(sourceFPS: preset.fps, publishingFPS: publishingFPS)
        self.latestFrame = 0
        self.lastProgress = .now()
        self.platforms = activeDestinations.map(\.platform)
        self.latestPendingVideoFrame?.recycle()
        self.latestPendingVideoFrame = nil
        self.latestPendingVideoEnqueueNs = 0
        self.videoDrainScheduled = false
        self.scheduledPCMBlocks = 0
        self.droppedFrames = 0
        self.startupReplacements = 0
        self.latestPipelineLatencyMs = nil
        self.useNativeHardwareEncoder = useNativeVT
        self.hasWrittenFirstVideoPacket = false
        self.activeVideoSize = (preset.width, preset.height)
        self.activePublishingFPS = publishingFPS
        self.activeBitrateKbps = profile.videoKbps
        self.activeKeyframeIntervalSeconds = keyframeSeconds
        self.activeLatencyMode = latencyMode
        self.activeAudioKbps = profile.audioKbps
        if useNativeVT {
            self.liveQueue = LiveSendQueue(budgetMs: latencyMode.liveSendBudgetMs)
        } else {
            let blocks = latencyMode.liveSendBudgetMs / Int(LiveAudioClock.chunkMs)
            self.liveQueue = LiveSendQueue(budgetMs: latencyMode.liveSendBudgetMs, maxItems: min(blocks, Self.maxPendingAudioFrames))
        }
        self.liveDrainScheduled = false
        self.bitrateController = (useNativeVT && urls.count == 1)
            ? AdaptiveBitrateController(targetKbps: profile.videoKbps, budgetMs: latencyMode.liveSendBudgetMs)
            : nil
        self.pendingBitrateKbps = nil
        self.keyframeRequested = false
        self.droppedSinceObservation = false
        self.streamOriginNs = 0
        self.audioClock = LiveAudioClock()
        self.sendMetrics = LiveSendMetrics()
        self.latestSendDelayMs = nil
        self.liveBitrateKbps = useNativeVT ? profile.videoKbps : nil
        // Schedule this before unlocking: a concurrent producer can now see the new process
        // only after its timeline and backlog reset are ahead of its drain on the serial queue.
        let singleDestination = urls.count == 1
        encodedWriteQueue.async { [weak self] in
            self?.liveTimeline = LiveTimeline()
            self?.pacer = LivePacer()
            self?.rateTransition = nil
            self?.monitorsSocketBacklog = singleDestination
            self?.socketBacklogMs = 0
            self?.socketBacklogSampledNs = 0
        }
        lock.unlock()

        let diagnostics = EncoderDiagnostics(handle: stderrPipe.fileHandleForReading) { [weak self, weak proc] line in
            if let proc { self?.handleStderrLine(line, from: proc) }
        }

        let completion = finalization
        completion.enter()
        proc.terminationHandler = { [weak self] terminatedProc in
            defer { completion.leave() }
            diagnostics.finish()
            reader?.finish()
            routes?.finish()
            connection?.finish()
            guard let self else { return }
            let code = terminatedProc.terminationStatus
            let (wasStopping, detail): (Bool, String?) = self.lock.withLock {
                let stopping = self.isStopping
                self.isStopping = true
                return (stopping, connection?.errorMessage ?? self.lastErrorLine)
            }

            self.cleanupInput()
            let message: String?
            if !wasStopping {
                if let detail, !detail.isEmpty {
                    message = "Stream failed: \(detail)"
                } else {
                    message = "Stream encoder exited unexpectedly (code \(code)). Check your stream key, ingest URL, and internet connection."
                }
            } else {
                message = nil
            }
            self.onTerminated?(code, message)
        }

        do {
            try proc.run()
        } catch {
            try? stdinPipe.fileHandleForReading.close()
            try? stdinPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            diagnostics.finish()
            completion.leave()
            cleanupInput()
            throw RTMPStreamerError.processFailedToStart(error.localizedDescription)
        }
        try? stderrPipe.fileHandleForWriting.close()
        if useNativeVT {
            try? stdinPipe.fileHandleForReading.close()
        } else {
            videoWriteQueue.async { [weak self] in
                self?.waitForSoftwareInput(stdinPipe, process: proc)
            }
        }
        monitorProgress(of: proc)
    }

    /// The prewritten Matroska header is the only data in the pipe. Its read end
    /// stops being readable as soon as FFmpeg consumes the header. Keep the old
    /// five-second startup diagnosis without waiting for the ingest connection.
    private func waitForSoftwareInput(_ pipe: Pipe, process owner: Process) {
        let reader = pipe.fileHandleForReading
        let writer = pipe.fileHandleForWriting
        var opened = false
        defer {
            try? reader.close()
            if !opened { try? writer.close() }
        }
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let deadline = DispatchTime.now() + 5
        while DispatchTime.now() < deadline {
            guard lock.withLock({ process === owner && !isStopping }), owner.isRunning else { return }
            let result = poll(&descriptor, 1, 0)
            if result == 0 {
                opened = lock.withLock {
                    guard process === owner, !isStopping else { return false }
                    stdinHandle = writer
                    if latestPendingVideoFrame != nil, !videoDrainScheduled {
                        videoDrainScheduled = true
                        videoWriteQueue.async { [weak self] in self?.drainLatestVideoFrames(owner: owner) }
                    }
                    return true
                }
                return
            }
            if result < 0 && errno != EINTR { break }
            usleep(10_000)
        }
        lock.withLock {
            guard process === owner, !isStopping, owner.isRunning else { return }
            lastErrorLine = "FFmpeg did not read its media input. Check the FFmpeg path in Output."
            kill(owner.processIdentifier, SIGKILL)
        }
    }

    private func monitorProgress(of proc: Process) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let stalled = self.lock.withLock {
                guard self.process === proc, !self.isStopping, proc.isRunning,
                      DispatchTime.now().uptimeNanoseconds - self.lastProgress.uptimeNanoseconds > 15_000_000_000
                else { return false }
                self.lastErrorLine = "No encoder progress for 15 seconds. Check the ingest address and network connection."
                return true
            }
            if stalled { kill(proc.processIdentifier, SIGKILL) }
        }
        lock.withLock {
            if process === proc { watchdog = timer } else { timer.cancel() }
            timer.resume()
        }
    }

    /// Writes a pooled BGRA video frame using a 1-slot latest-frame mailbox (drop-oldest) so
    /// encoder or network backpressure never builds a stale multi-frame backlog.
    public func writeVideoFrame(_ buffer: PooledFrameBuffer) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        // Retain the first software picture while FFmpeg reads the header. A sparse
        // source may not produce another picture before the ingest probes its tracks.
        guard !isStopping, process != nil, stdinHandle != nil || !useNativeHardwareEncoder,
              videoCadence?.admitsFrame(at: nowNs) != false else {
            lock.unlock()
            buffer.recycle()
            return
        }
        let owner = process
        if !useNativeHardwareEncoder, streamOriginNs == 0 { streamOriginNs = nowNs }
        let replaced = latestPendingVideoFrame
        if replaced != nil {
            droppedFrames += 1
            if stdinHandle == nil { startupReplacements += 1 }
        }
        latestPendingVideoFrame = buffer
        latestPendingVideoEnqueueNs = nowNs
        let shouldSchedule = !videoDrainScheduled && stdinHandle != nil
        if shouldSchedule {
            videoDrainScheduled = true
        }
        lock.unlock()
        replaced?.recycle()

        guard shouldSchedule else { return }
        videoWriteQueue.async { [weak self] in
            self?.drainLatestVideoFrames(owner: owner)
        }
    }

    private func drainLatestVideoFrames(owner: Process?) {
        while true {
            let item: (PooledFrameBuffer, UInt64, FileHandle, UInt64, Bool, (Int, Int), Int, Int, Int, StreamLatencyMode)? = lock.withLock {
                guard process === owner else { return nil }
                guard let frame = latestPendingVideoFrame else {
                    videoDrainScheduled = false
                    return nil
                }
                latestPendingVideoFrame = nil
                let enqueueNs = latestPendingVideoEnqueueNs
                guard !isStopping, let handle = stdinHandle else {
                    frame.recycle()
                    videoDrainScheduled = false
                    return nil
                }
                return (
                    frame,
                    enqueueNs,
                    handle,
                    streamOriginNs,
                    useNativeHardwareEncoder,
                    activeVideoSize,
                    activePublishingFPS,
                    activeBitrateKbps,
                    activeKeyframeIntervalSeconds,
                    activeLatencyMode
                )
            }
            guard let (buffer, enqueueNs, handle, origin, nativeVT, size, fps, bitrateKbps, keyframeSec, latencyMode) = item else {
                return
            }

            if nativeVT {
                if vtEncoder == nil {
                    let origin = lock.withLock { () -> UInt64 in
                        if streamOriginNs == 0 { streamOriginNs = enqueueNs }
                        return streamOriginNs
                    }
                    vtEncoder = VideoToolboxEncoder(
                        width: size.0,
                        height: size.1,
                        fps: fps,
                        bitrateKbps: bitrateKbps,
                        keyframeIntervalSeconds: keyframeSec,
                        latencyMode: latencyMode,
                        originNs: origin
                    ) { [weak self] packet in
                        self?.enqueueEncodedVideo(packet, size: size, fps: fps, owner: owner)
                    }
                    if vtEncoder == nil {
                        // Without a session nothing would be sent; end the stream with a clear cause.
                        let proc: Process? = lock.withLock {
                            guard process === owner, !isStopping else { return nil }
                            lastErrorLine = "Cannot create compression session: Apple VideoToolbox could not start a \(size.0)x\(size.1) H.264 encoder. Try a lower preset or the software encoder."
                            return process
                        }
                        buffer.recycle()
                        if let proc, proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                        continue
                    }
                }
                if let vtEncoder {
                    let (bitrate, keyframe): (Int?, Bool) = lock.withLock {
                        let change = pendingBitrateKbps
                        pendingBitrateKbps = nil
                        let force = keyframeRequested
                        keyframeRequested = false
                        return (change, force)
                    }
                    if let bitrate {
                        let applied = vtEncoder.updateBitrate(bitrate)
                        let actual = vtEncoder.currentBitrateKbps
                        lock.withLock {
                            guard process === owner else { return }
                            liveBitrateKbps = actual
                            // Keep the controller on the bitrate the encoder really uses if a session swap failed.
                            bitrateController?.sync(currentKbps: actual)
                        }
                        if applied {
                            onLogLine?("Uplink congestion control: video bitrate now \(actual) kbps.")
                        }
                    }
                    vtEncoder.encode(buffer: buffer, captureTimeNs: enqueueNs, forceKeyframe: keyframe)
                }
                buffer.recycle()
            } else {
                if nv12Converter?.width != size.0 || nv12Converter?.height != size.1 {
                    nv12Converter = NV12Converter(width: size.0, height: size.1)
                }
                if let converter = nv12Converter,
                   let nv12Base = converter.convertBGRA(buffer.pointer, byteCount: buffer.byteCount) {
                    let elapsed = enqueueNs >= origin ? (enqueueNs - origin) / 1_000_000 : 0
                    let milliseconds = elapsed + Self.softwareLeadInMs
                    // Only this serial queue writes software pictures, so the flag cannot change under it.
                    let firstPicture = lock.withLock { process === owner && !hasWrittenFirstVideoPacket }
                    // Finish the packet before the converter reuses its NV12 storage.
                    encodedWriteQueue.sync {
                        if firstPicture { Self.writeSoftwareLeadIn(to: handle) }
                        Self.writePacket(to: handle, video: true, milliseconds: milliseconds,
                                         base: nv12Base, count: converter.nv12ByteCount)
                    }
                    let doneNs = DispatchTime.now().uptimeNanoseconds
                    let latencyMs = doneNs >= enqueueNs ? Double(doneNs - enqueueNs) / 1_000_000.0 : 0
                    lock.withLock {
                        if process === owner {
                            sendMetrics.sentVideo(mediaMs: milliseconds, now: doneNs)
                            // Start both tracks on the first picture. Otherwise a sparse
                            // source can make a low-probe receiver select an audio-only stream.
                            if !hasWrittenFirstVideoPacket {
                                hasWrittenFirstVideoPacket = true
                                scheduleSoftwarePCM(owner: owner)
                            }
                            if let prev = latestPipelineLatencyMs {
                                latestPipelineLatencyMs = prev * 0.75 + latencyMs * 0.25
                            } else {
                                latestPipelineLatencyMs = latencyMs
                            }
                        }
                    }
                }
                buffer.recycle()
            }
        }
    }

    /// Frames an encoded hardware packet (plus the codec header before the first keyframe) for the live queue.
    private func enqueueEncodedVideo(_ packet: VideoToolboxEncoder.EncodedPacket, size: (Int, Int), fps: Int, owner: Process?) {
        if let avcc = packet.avccHeader {
            let header = TimestampedCapture.encodedH264Header(width: size.0, height: size.1, fps: fps, avcC: avcc)
            enqueueLive(LiveOutgoingPacket(kind: .header, isKeyframe: true, captureNs: packet.captureNs, data: header), owner: owner)
        }
        enqueueLive(LiveOutgoingPacket(kind: .video, isKeyframe: packet.isKeyframe, captureNs: packet.captureNs,
                                       data: packet.payload, timestampMs: packet.timestampMs), owner: owner)
        lock.withLock {
            guard process === owner else { return }
            if let prev = latestPipelineLatencyMs {
                latestPipelineLatencyMs = prev * 0.75 + packet.encodeLatencyMs * 0.25
            } else {
                latestPipelineLatencyMs = packet.encodeLatencyMs
            }
        }
    }

    private func enqueueLive(_ packet: LiveOutgoingPacket, owner: Process?) {
        let now = DispatchTime.now().uptimeNanoseconds
        let shouldSchedule: Bool = lock.withLock {
            guard !isStopping, process === owner, stdinHandle != nil else { return false }
            if liveQueue.push(packet, now: now) {
                keyframeRequested = true
                droppedSinceObservation = true
            }
            guard !liveDrainScheduled else { return false }
            liveDrainScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        encodedWriteQueue.async { [weak self] in self?.drainLiveQueue(owner: owner) }
    }

    /// Writes queued packets in order, skipping anything older than the latency budget.
    private func drainLiveQueue(owner: Process?) {
        while true {
            guard lock.withLock({ process === owner && !isStopping }) else { return }
            refreshSocketBacklog(owner: owner)
            // Judge each packet by when it will really leave: after the bytes already waiting on the socket.
            let backlogNs = UInt64(socketBacklogMs * 1_000_000)
            let next: (LiveOutgoingPacket, FileHandle)? = lock.withLock {
                // A drain left over from a previous session must not touch a restarted session's queue.
                guard process === owner else { return nil }
                guard !isStopping, let handle = stdinHandle else {
                    liveQueue.removeAll()
                    liveDrainScheduled = false
                    return nil
                }
                let now = DispatchTime.now().uptimeNanoseconds
                var retryNs: UInt64 = 0
                // Leave waiting packets in the queue. On wake, recheck session identity,
                // packet age and TCP occupancy before committing either track's timestamp.
                let (packet, startedDrop) = liveQueue.next(now: now + backlogNs) { candidate in
                    guard monitorsSocketBacklog, let timestamp = candidate.timestampMs else { return true }
                    if let transition = rateTransition, candidate.captureNs >= transition.boundaryNs {
                        let ageMs = Double(now - min(candidate.captureNs, now)) / 1_000_000
                        pacer.reserveDrainTime(now: now, backlogMs: transition.backlogMs, packetAgeMs: ageMs,
                                               previousKbps: transition.previous, nextKbps: transition.next)
                        rateTransition = nil
                    }
                    let baseline = min(120, bitrateController?.floorMs ?? 0)
                    if socketBacklogMs > baseline + 65 {
                        retryNs = 15_000_000
                    } else {
                        var preview = liveTimeline
                        retryNs = pacer.waitNs(mediaMs: preview.map(timestamp, for: candidate.kind), now: now)
                    }
                    return retryNs == 0
                }
                if startedDrop {
                    keyframeRequested = true
                    // When the entire queue expires, no successful video write follows to sample
                    // congestion. Back off on the drop itself so recovery can start during the stall.
                    if let kbps = bitrateController?.observe(queueAgeMs: max(socketBacklogMs, Double(activeLatencyMode.liveSendBudgetMs)),
                                                             droppedSinceLast: true, now: now) {
                        prepareBitrateChange(kbps, now: now)
                    }
                }
                if retryNs > 0 {
                    if let kbps = bitrateController?.observe(queueAgeMs: socketBacklogMs,
                                                             droppedSinceLast: false, now: now) {
                        prepareBitrateChange(kbps, now: now)
                    }
                    encodedWriteQueue.asyncAfter(deadline: .now() + .nanoseconds(Int(retryNs))) { [weak self] in
                        self?.drainLiveQueue(owner: owner)
                    }
                    return nil
                }
                guard let packet else {
                    liveDrainScheduled = false
                    return nil
                }
                return (packet, handle)
            }
            guard let (packet, handle) = next else { return }
            let writeStart = DispatchTime.now().uptimeNanoseconds
            if let timestampMs = packet.timestampMs {
                // Only this serial queue touches the timeline; gaps left by skipped packets close here.
                let sentMs = liveTimeline.map(timestampMs, for: packet.kind)
                packet.data.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        Self.writePacket(to: handle, video: packet.kind == .video, milliseconds: sentMs,
                                         base: base, count: raw.count, keyframe: packet.isKeyframe)
                    }
                }
                let completed = DispatchTime.now().uptimeNanoseconds
                pacer.sent(mediaMs: sentMs, now: completed)
                if packet.kind == .video {
                    lock.withLock {
                        guard process === owner else { return }
                        // An enqueued keyframe can still expire while waiting
                        // for the pipe. Start audio only after writing video.
                        hasWrittenFirstVideoPacket = true
                        sendMetrics.sentVideo(mediaMs: sentMs, now: completed)
                    }
                }
            } else {
                packet.data.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        Self.writeAll(fd: handle.fileDescriptor, base: base, count: raw.count)
                    }
                }
            }
            guard packet.kind == .video else { continue }
            let done = DispatchTime.now().uptimeNanoseconds
            let delayMs = (done > packet.captureNs ? Double(done - packet.captureNs) / 1_000_000 : 0) + socketBacklogMs
            lock.withLock {
                guard process === owner else { return }
                latestSendDelayMs = latestSendDelayMs.map { $0 * 0.8 + delayMs * 0.2 } ?? delayMs
                let dropped = droppedSinceObservation
                droppedSinceObservation = false
                // Intentional pacing delay is not a fresh congestion signal.
                let pressureMs = Double(done - writeStart) / 1_000_000 + socketBacklogMs
                if let change = bitrateController?.observe(queueAgeMs: pressureMs, droppedSinceLast: dropped, now: done) {
                    prepareBitrateChange(change, now: done)
                }
            }
        }
    }

    // The replacement CBR session produces small pictures while it fills its rate
    // buffer. Let outstanding bytes drain before those pictures can race through.
    private func prepareBitrateChange(_ kbps: Int, now: UInt64) {
        let previous = liveBitrateKbps ?? activeBitrateKbps
        if kbps < previous {
            let excess = max(0, socketBacklogMs - (bitrateController?.floorMs ?? 0))
            rateTransition = (now, excess, previous, kbps)
        }
        pendingBitrateKbps = kbps
    }

    /// Samples the outgoing socket send queue (unsent plus unacknowledged bytes) as milliseconds of stream.
    private func refreshSocketBacklog(owner: Process?) {
        // Multistream destinations already have independent queues. The slowest TCP socket
        // must not age packets on the shared feed and interrupt the healthy receivers.
        guard monitorsSocketBacklog else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now &- socketBacklogSampledNs >= 15_000_000, let owner, owner.isRunning else { return }
        socketBacklogSampledNs = now
        let (kbps, connection) = lock.withLock {
            ((liveBitrateKbps ?? activeBitrateKbps) + activeAudioKbps, publishingConnection)
        }
        let sample = connection?.queuedBytes().map {
            SocketBacklog.milliseconds(bytes: $0, totalKbps: kbps)
        }
        socketBacklogMs = sample ?? 0
        lock.withLock {
            if process === owner { sendMetrics.observeSocket(sample) }
        }
    }

    public func writeAudioFrame(_ data: Data) {
        writeAudioFrame(data, captureTimeNs: nil)
    }

    /// Pass the mixer's capture slot when available. Delivery may be delayed or batched,
    /// so the time a block reaches this method need not equal the time of its first sample.
    func writeAudioFrame(_ data: Data, captureTimeNs: UInt64?) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        guard !isStopping, let owner = process, streamOriginNs != 0 else {
            lock.unlock()
            return
        }
        if useNativeHardwareEncoder {
            guard stdinHandle != nil, hasWrittenFirstVideoPacket,
                  let timestamp = audioClock.timestampMs(now: now, originNs: streamOriginNs) else {
                lock.unlock()
                return
            }
            lock.unlock()
            enqueueLive(LiveOutgoingPacket(kind: .audio, isKeyframe: true, captureNs: now,
                                           data: data, timestampMs: timestamp), owner: owner)
            return
        }

        let capture = min(captureTimeNs ?? now, now)
        let milliseconds: UInt64
        if captureTimeNs != nil {
            // A chunk straddling the origin can start at zero. An entirely
            // pre-session chunk belongs to the previous capture timeline.
            if capture < streamOriginNs && streamOriginNs - capture >= LiveAudioClock.chunkMs * 1_000_000 {
                lock.unlock()
                return
            }
            let elapsed = capture >= streamOriginNs ? (capture - streamOriginNs) / 1_000_000 : 0
            milliseconds = elapsed + LiveAudioClock.primingOffsetMs + Self.softwareLeadInMs
        } else {
            guard let inferred = audioClock.timestampMs(now: now, originNs: streamOriginNs) else {
                lock.unlock()
                return
            }
            milliseconds = inferred + Self.softwareLeadInMs
        }
        let packet = LiveOutgoingPacket(kind: .audio, isKeyframe: true, captureNs: capture, data: data, timestampMs: milliseconds)
        // Hold audio captured alongside the first picture until its video packet has
        // entered the pipe. At capacity, keep the newest samples within the live budget.
        liveQueue.push(packet, now: now)
        scheduleSoftwarePCM(owner: owner)
        lock.unlock()
    }

    /// Called under the session lock. Reserve one serial write per queued block so
    /// video and audio retain their normal turn on the pipe, even under sustained load.
    private func scheduleSoftwarePCM(owner: Process?) {
        guard hasWrittenFirstVideoPacket, let handle = stdinHandle else { return }
        while scheduledPCMBlocks < liveQueue.count {
            scheduledPCMBlocks += 1
            encodedWriteQueue.async { [weak self] in
                guard let self else { return }
                let packet: LiveOutgoingPacket? = self.lock.withLock {
                    guard self.process === owner else { return nil }
                    self.scheduledPCMBlocks -= 1
                    guard !self.isStopping else { return nil }
                    return self.liveQueue.next(now: DispatchTime.now().uptimeNanoseconds).packet
                }
                guard let packet, let milliseconds = packet.timestampMs else { return }
                packet.data.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        Self.writePacket(to: handle, video: false, milliseconds: milliseconds, base: base, count: raw.count)
                    }
                }
            }
        }
    }

    /// 20 ms stereo s16 blocks of silence, ending where the first captured audio begins.
    private static let silentPCMBlock = Data(count: Int(LiveAudioClock.chunkMs) * 48 * 2 * MemoryLayout<Int16>.size)

    private static func writeSoftwareLeadIn(to handle: FileHandle) {
        silentPCMBlock.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for block in 0..<(softwareLeadInMs / LiveAudioClock.chunkMs) {
                writePacket(to: handle, video: false, milliseconds: LiveAudioClock.primingOffsetMs + block * LiveAudioClock.chunkMs,
                            base: base, count: raw.count)
            }
        }
    }

    private static func writePacket(to handle: FileHandle, video: Bool, milliseconds: UInt64,
                                    base: UnsafeRawPointer, count: Int, keyframe: Bool = true) {
        let prefix = TimestampedCapture.packetPrefix(video: video, milliseconds: milliseconds, bytes: count, keyframe: keyframe)
        prefix.withUnsafeBytes { raw in
            if let bytes = raw.baseAddress { writeAll(fd: handle.fileDescriptor, base: bytes, count: raw.count) }
        }
        writeAll(fd: handle.fileDescriptor, base: base, count: count)
    }

    public func stop() {
        _ = requestStop()
    }

    private func requestStop() -> Process? {
        let (proc, shouldStop, droppedFrame) = lifecycle.withLock {
            lock.withLock {
                let pending = latestPendingVideoFrame
                latestPendingVideoFrame = nil
                videoDrainScheduled = false
                liveQueue.removeAll()
                liveDrainScheduled = false
                let handle = stdinHandle
                stdinHandle = nil
                let resources = (process, !isStopping, pending)
                if !isStopping { closeEncoderInput(handle, flush: true) }
                isStopping = true
                return resources
            }
        }
        droppedFrame?.recycle()
        guard shouldStop else { return proc }

        if let proc, proc.isRunning {
            // Closing inputs gives the muxer a chance to send its final packets
            // and RTMP unpublish before interrupting a blocked network write.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if proc.isRunning { proc.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
        return proc
    }

    /// Keep the app alive until the child exits and recording finalization has finished.
    public func stopAndWait(timeout: TimeInterval = 3) {
        let proc = requestStop()
        if finalization.wait(timeout: .now() + timeout) == .timedOut, let proc, proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
            _ = finalization.wait(timeout: .now() + 1)
        }
    }

    private func cleanupInput() {
        lock.lock()
        closeEncoderInput(stdinHandle, flush: false)
        stdinHandle = nil
        let pending = latestPendingVideoFrame
        latestPendingVideoFrame = nil
        videoDrainScheduled = false
        liveQueue.removeAll()
        liveDrainScheduled = false
        process = nil
        destinationHub = nil
        publishingConnection = nil
        watchdog?.cancel()
        watchdog = nil
        lock.unlock()
        pending?.recycle()
    }

    /// Schedule teardown while the session lock is held, before a restart can queue a new frame.
    private func closeEncoderInput(_ handle: FileHandle?, flush: Bool) {
        let output = encodedWriteQueue
        videoWriteQueue.async { [weak self] in
            if flush { self?.vtEncoder?.flushAndInvalidate() } else { self?.vtEncoder?.invalidate() }
            self?.vtEncoder = nil
            self?.nv12Converter = nil
            if let handle { output.async { try? handle.close() } }
        }
    }

    private static func writeAll(fd: Int32, base: UnsafeRawPointer, count: Int) {
        var totalWritten = 0
        while totalWritten < count {
            let written = Darwin.write(fd, base.advanced(by: totalWritten), count - totalWritten)
            if written < 0 {
                if errno == EINTR { continue }
                break
            }
            if written == 0 {
                break
            }
            totalWritten += written
        }
    }

    private func handleStderrLine(_ raw: String, from owner: Process) {
        let state = lock.withLock {
            process === owner
                ? (secretsToRedact, droppedFrames + liveQueue.droppedVideoPackets, latestPipelineLatencyMs, latestSendDelayMs, liveBitrateKbps)
                : nil
        }
        guard let (secrets, dropped, pipelineLatency, sendDelay, liveBitrate) = state else { return }
        // Credentials may contain ordinary letters or digits used in FFmpeg's stats and route indices.
        // Read structured values first. Only recognized numeric metrics can reach the studio.
        if var telemetry = Self.parseProgressLine(raw) {
            guard lock.withLock({
                guard process === owner else { return false }
                sendMetrics.populate(&telemetry, now: DispatchTime.now().uptimeNanoseconds)
                if telemetry.framesSent > latestFrame {
                    latestFrame = telemetry.framesSent
                    lastProgress = .now()
                }
                return true
            }) else { return }
            telemetry.droppedFrames = dropped
            telemetry.pipelineLatencyMs = pipelineLatency
            telemetry.sendDelayMs = sendDelay
            telemetry.liveBitrateKbps = liveBitrate
            onTelemetry?(telemetry)
            return
        }
        if let index = Self.failedOutputIndex(raw),
           let platform = lock.withLock({ platforms.indices.contains(index) ? platforms[index] : nil }) {
            onDestinationFailure?(platform)
        }
        let line = Self.redactSecrets(in: raw, secrets: secrets)
        lock.withLock { EncoderDiagnostics.retainCause(line, in: &lastErrorLine) }
        onLogLine?(line)
    }

    static func failedOutputIndex(_ line: String) -> Int? {
        guard let start = line.range(of: "Slave muxer #"), line[start.upperBound...].contains("failed") else { return nil }
        return Int(line[start.upperBound...].prefix(while: { $0.isNumber }))
    }

    public static func isMeaningfulErrorLine(_ line: String) -> Bool {
        EncoderDiagnostics.priority(of: line) != nil
    }

    public static func parseProgressLine(_ line: String) -> StreamTelemetry? {
        guard line.drop(while: \.isWhitespace).hasPrefix("frame=") else { return nil }
        var telemetry = StreamTelemetry()
        var foundFrame = false
        var foundFPS = false
        var i = line.startIndex
        let end = line.endIndex
        while i < end {
            while i < end && line[i].isWhitespace { i = line.index(after: i) }
            let keyStart = i
            while i < end && line[i] != "=" && !line[i].isWhitespace { i = line.index(after: i) }
            guard i < end && line[i] == "=" else {
                while i < end && !line[i].isWhitespace { i = line.index(after: i) }
                continue
            }
            let key = line[keyStart..<i]
            i = line.index(after: i)
            while i < end && line[i].isWhitespace { i = line.index(after: i) }
            let valStart = i
            while i < end && !line[i].isWhitespace { i = line.index(after: i) }
            let val = line[valStart..<i]
            guard !val.isEmpty else { continue }
            switch key {
            case "frame":
                guard let count = Int(val), count >= 0 else { return nil }
                telemetry.framesSent = count
                foundFrame = true
            case "fps":
                guard let fps = numericMetric(val) else { return nil }
                telemetry.fps = fps
                foundFPS = true
            case "bitrate":
                guard let bitrate = numericMetric(val, suffix: "kbits/s") else { return nil }
                telemetry.bitrate = bitrate
            case "speed":
                guard let speed = numericMetric(val, suffix: "x") else { return nil }
                telemetry.speed = speed
            default: break
            }
        }
        return foundFrame && foundFPS ? telemetry : nil
    }

    private static func numericMetric(_ token: Substring, suffix: String = "") -> String? {
        if token == "N/A" { return "N/A" }
        guard token.hasSuffix(suffix) else { return nil }
        let number = token.dropLast(suffix.count)
        guard number.allSatisfy({ "0123456789.+-eE".contains($0) }),
              let value = Double(number), value.isFinite, value >= 0 else { return nil }
        return String(token)
    }
}

/// Select one capture per output time slot before writing a lower-rate live feed.
struct PublisherFrameCadence {
    private let interval: UInt64
    private var origin: UInt64?
    private var lastSlot: UInt64 = 0

    init?(sourceFPS: Int, publishingFPS: Int) {
        guard sourceFPS > publishingFPS else { return nil }
        interval = 1_000_000_000 / UInt64(publishingFPS)
    }

    mutating func admitsFrame(at now: UInt64) -> Bool {
        guard let origin else {
            self.origin = now
            return true
        }
        // Allow a quarter-frame of scheduling jitter. After a capture gap, resume at the
        // current slot without submitting a burst of stale frames.
        let slot = (now - origin + interval / 4) / interval
        guard slot > lastSlot else { return false }
        lastSlot = slot
        return true
    }
}

/// FFmpeg runs independently of its stderr callbacks. Drain ready bytes on a single queue
/// before finalizing so even a fast exit or an unterminated final line reports its cause.
final class EncoderDiagnostics: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.shadowfetch.streamshadows.encoder.diagnostics", qos: .utility)
    private let source: DispatchSourceRead
    private let handle: FileHandle
    private let onLine: @Sendable (String) -> Void
    private var bytes = Data()
    private var oversized = false
    private var finished = false

    init(handle: FileHandle, onLine: @escaping @Sendable (String) -> Void) {
        self.handle = handle
        self.onLine = onLine
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { try? handle.close() }
        source.setEventHandler { [weak self] in self?.drain() }
        source.resume()
    }

    func finish() {
        queue.sync {
            drain()
            finishReading()
        }
    }

    private func drain() {
        guard !finished else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 {
                if count == 0 || errno != EAGAIN { finishReading() }
                return
            }
            for byte in buffer.prefix(count) {
                if byte == 10 || byte == 13 {
                    emitLine()
                } else if bytes.count < 65_536 {
                    bytes.append(byte)
                } else {
                    // Discard an oversized line whole so partial stream keys cannot leak.
                    oversized = true
                }
            }
        }
    }

    private func finishReading() {
        guard !finished else { return }
        finished = true
        emitLine()
        source.cancel()
    }

    private func emitLine() {
        if !oversized && !bytes.isEmpty {
            let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { onLine(line) }
        }
        bytes.removeAll(keepingCapacity: true)
        oversized = false
    }

    static func retainCause(_ line: String, in previous: inout String?) {
        guard let rank = priority(of: line), rank >= (previous.flatMap(priority(of:)) ?? -1) else { return }
        previous = line
    }

    static func priority(of line: String) -> Int? {
        let lower = line.lowercased()
        if ["cannot create compression session", "no space left", "read-only file system", "unknown encoder",
            "certificate", "handshake", "unauthorized", "forbidden", "authentication", "permission denied",
            "server error:", "connection refused", "failed to resolve", "timed out"].contains(where: lower.contains) {
            return 2
        }
        if ["error opening output", "input/output error", "conversion failed", "all tee outputs failed",
            "nothing was written", "task finished with error code", "terminating thread with return code"]
            .contains(where: lower.contains) { return 0 }
        if ["error", "failed", "cannot", "refused", "invalid", "broken pipe", "could not", "no such",
            "no space", "rejected", "unrecognized"].contains(where: lower.contains) { return 1 }
        return nil
    }
}
