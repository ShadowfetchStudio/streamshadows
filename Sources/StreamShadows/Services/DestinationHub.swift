import Foundation

enum RouteState: Equatable, Sendable {
    /// `waiting` is the background phase after the fast retries: the
    /// destination tries again on its own until `givesUpAt` (nil: until the stream stops).
    case connecting, sending, retrying(Int), waiting(givesUpAt: Date?), disconnected, stopped

    var title: String {
        switch self {
        case .connecting: "Connecting"
        case .sending: "Sending"
        case .retrying(let attempt): "Retry \(attempt)/3"
        case .waiting(let deadline):
            if let deadline { "Retrying every 15 s until \(deadline.formatted(date: .omitted, time: .shortened))" }
            else { "Retrying every 15 s" }
        case .disconnected: "Disconnected"
        case .stopped: "Stopped"
        }
    }

    var isWaiting: Bool { if case .waiting = self { return true }; return false }
}

/// One H.264/AAC encode, independent copy-only network workers. A blocked
/// destination owns at most one bounded window of tags and cannot stall peers.
final class DestinationHub: Sendable {
    private let routes: [StreamingPlatform: OutputRoute]

    init(destinations: [StreamDestinationConfig], binary: String, profile: PublishingProfile,
         latency: StreamLatencyMode, reconnect: Bool, retry: RouteRetryTiming = RouteRetryTiming(),
         report: @escaping @Sendable (StreamingPlatform, RouteState) -> Void) throws {
        var routes: [StreamingPlatform: OutputRoute] = [:]
        for destination in destinations {
            let platform = destination.platform
            let route = try OutputRoute(destination: destination, binary: binary, profile: profile,
                                        latency: latency, reconnect: reconnect, timing: retry) { state in report(platform, state) }
            routes[platform] = route
        }
        self.routes = routes
    }

    func receive(_ packet: FLVPacket, preamble: Data) {
        for route in routes.values { route.submit(packet, preamble: preamble) }
    }

    func setEnabled(_ enabled: Bool, for platform: StreamingPlatform) {
        routes[platform]?.setEnabled(enabled)
    }

    func finish() {
        for route in routes.values { route.shutdown() }
        let deadline = DispatchTime.now() + 2.5
        for route in routes.values { route.wait(until: deadline) }
    }
}

private final class OutputRoute: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.shadowfetch.streamshadows.route", qos: .userInitiated)
    private let completion = DispatchGroup()
    private let binary: String
    private let endpoint: PublishingEndpoint
    private let args: [String]
    private let latency: StreamLatencyMode
    private let reconnect: Bool
    private let timing: RouteRetryTiming
    private let report: @Sendable (RouteState) -> Void

    // All mutable state is owned by queue. Each connection has its own writer,
    // so a terminated connection can never hand stale tags to a restarted one.
    private var worker: RouteWriter?
    private var phase: RouteState = .connecting
    private var attempt = 0
    private var generation = 0
    private var closed = false
    private var lastProgress = DispatchTime.now()
    private var firstProgress: DispatchTime?
    /// When the current outage began. Cleared once the route stays up.
    private var outageStart: Date?

    init(destination: StreamDestinationConfig, binary: String, profile: PublishingProfile,
         latency: StreamLatencyMode, reconnect: Bool, timing: RouteRetryTiming,
         report: @escaping @Sendable (RouteState) -> Void) throws {
        self.binary = binary
        self.latency = latency
        self.reconnect = reconnect
        self.timing = timing
        self.report = report
        endpoint = try PublishingEndpoint(destination)
        let buffer = RTMPStreamer.sendBufferBytes(profile: profile, latencyMode: latency)
        var args = ["-nostdin", "-hide_banner", "-loglevel", "warning", "-stats", "-stats_period", "0.5",
                    "-f", "flv", "-analyzeduration", "100000", "-probesize", "32768", "-fpsprobesize", "0",
                    "-i", "pipe:0", "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", "-max_interleave_delta", "50000"]
        if destination.isEncryptedIngestURL { args += ["-tls_verify", "1"] }
        args += ["-tcp_nodelay", "1", "-send_buffer_size", String(buffer), "-rw_timeout", "10000000",
                 "-flush_packets", "1", "-flvflags", "no_duration_filesize", "-f", "flv", "rtmp://localhost/live/stream"]
        self.args = args
    }

    func submit(_ packet: FLVPacket, preamble: Data) {
        queue.sync {
            guard !closed else { return }
            if let worker {
                if DispatchTime.now() > lastProgress + timing.stallSeconds { worker.abort(); return }
                worker.push(packet)
            } else if phase == .connecting, packet.isKeyframe, !preamble.isEmpty {
                do {
                    lastProgress = .now()
                    firstProgress = nil
                    generation += 1
                    let session = generation
                    let writer = try RouteWriter(binary: binary, endpoint: endpoint, args: args, latency: latency,
                                                 preamble: preamble, first: packet, completion: completion,
                                                 progress: { [weak self] in self?.progress(session) },
                                                 ended: { [weak self] in self?.ended(session) })
                    worker = writer
                } catch {
                    failed()
                }
            }
        }
    }

    private func progress(_ session: Int) {
        queue.async {
            guard self.generation == session, !self.closed, self.worker != nil else { return }
            self.lastProgress = .now()
            if let start = self.firstProgress {
                if self.lastProgress >= start + self.timing.stableSeconds {
                    self.attempt = 0
                    self.outageStart = nil
                }
            } else {
                self.firstProgress = self.lastProgress
                self.transition(.sending)
            }
        }
    }

    private func ended(_ session: Int) {
        queue.async {
            guard self.generation == session, !self.closed else { return }
            self.worker = nil
            self.failed()
        }
    }

    /// A few quick retries cover a blip. After that the route keeps retrying
    /// in the background until the reconnect window ends. Each route has its
    /// own process and writer, so this never restarts or delays its peers.
    private func failed() {
        guard reconnect else { transition(.disconnected); return }
        let now = timing.now()
        if outageStart == nil { outageStart = now }
        if attempt < timing.fastAttempts {
            attempt += 1
            transition(.retrying(attempt))
            retry(after: timing.fastDelay)
            return
        }
        let deadline = timing.window.map { (outageStart ?? now).addingTimeInterval($0) }
        if let deadline, now >= deadline {
            transition(.disconnected)
            return
        }
        transition(.waiting(givesUpAt: deadline))
        var delay = timing.backgroundInterval
        if let deadline { delay = max(0, min(delay, deadline.timeIntervalSince(now))) }
        retry(after: delay)
    }

    private func retry(after delay: TimeInterval) {
        let session = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.closed, self.generation == session else { return }
            self.transition(.connecting)
        }
    }

    private func transition(_ next: RouteState) {
        phase = next
        report(next)
    }

    func setEnabled(_ enabled: Bool) {
        queue.async {
            guard !self.closed else { return }
            self.generation += 1
            self.worker?.close()
            self.worker = nil
            self.attempt = 0
            self.outageStart = nil
            self.transition(enabled ? .connecting : .stopped)
        }
    }

    func shutdown() {
        queue.sync {
            closed = true
            worker?.close()
            worker = nil
        }
    }

    func wait(until deadline: DispatchTime) { _ = completion.wait(timeout: deadline) }
}

/// Losing video breaks the chain of H.264 reference frames. Once a route
/// has started, fresh AAC can keep flowing while we wait for another IDR.
/// Late audio alone never invalidates a subsequent video frame.
enum FLVSendState {
    case starting, sending, recovering

    mutating func accept(_ packet: FLVPacket, available: Bool) -> Bool {
        guard available else {
            if packet.type == 9 && self == .sending { self = .recovering }
            return false
        }
        if packet.isKeyframe { self = .sending }
        return self == .sending || (self == .recovering && packet.type == 8)
    }
}

private final class RouteWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.shadowfetch.streamshadows.copy", qos: .userInitiated)
    private let process = Process()
    private let input = Pipe()
    private let slots: DispatchSemaphore
    private let budget: DispatchTimeInterval
    // Admission and delivery each see different losses. Keep their states
    // independent and confined to the submitting and writing queues.
    private var admission = FLVSendState.starting
    private var delivery = FLVSendState.starting
    private var segment: FLVSegment?

    init(binary: String, endpoint: PublishingEndpoint, args: [String], latency: StreamLatencyMode,
         preamble: Data, first: FLVPacket, completion: DispatchGroup,
         progress: @escaping @Sendable () -> Void, ended: @escaping @Sendable () -> Void) throws {
        slots = DispatchSemaphore(value: latency.multistreamFIFOQueueSize)
        budget = .milliseconds(latency.liveSendBudgetMs)
        process.executableURL = URL(fileURLWithPath: binary)
        process.environment = RTMPStreamer.encoderEnvironment(ProcessInfo.processInfo.environment)
        process.standardInput = input
        let connection = try PublishingConnection(endpoint: endpoint, process: process, arguments: args)
        let stderr = Pipe()
        process.standardError = stderr
        // FFmpeg 7 and later print stats on a timer even while the muxer is blocked on a stalled
        // connection. Only frames that moved count as progress, or the route watchdog never fires.
        let sent = FrameCounter()
        let diagnostics = EncoderDiagnostics(handle: stderr.fileHandleForReading) { line in
            if let sample = RTMPStreamer.parseProgressLine(line), sent.advance(to: sample.framesSent) { progress() }
        }
        completion.enter()
        process.terminationHandler = { [weak self] _ in
            if let self { self.queue.async { try? self.input.fileHandleForWriting.close() } }
            diagnostics.finish()
            connection.finish()
            ended()
            completion.leave()
        }
        do {
            try process.run()
        } catch {
            try? input.fileHandleForReading.close()
            try? input.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
            diagnostics.finish()
            connection.finish()
            completion.leave()
            throw error
        }
        try? input.fileHandleForReading.close()
        try? stderr.fileHandleForWriting.close()
        queue.async { try? self.input.fileHandleForWriting.write(contentsOf: preamble) }
        push(first)
    }

    func push(_ packet: FLVPacket) {
        let acquired = slots.wait(timeout: .now()) == .success
        guard admission.accept(packet, available: acquired) else {
            if acquired { slots.signal() }
            return
        }
        let deadline = DispatchTime.now() + budget
        queue.async {
            defer { self.slots.signal() }
            guard self.delivery.accept(packet, available: DispatchTime.now() <= deadline) else { return }
            if self.segment == nil { self.segment = FLVSegment(start: packet.timestamp) }
            guard let data = self.segment?.media(packet) else { return }
            try? self.input.fileHandleForWriting.write(contentsOf: data)
        }
    }

    func abort() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    func close() {
        queue.async { try? self.input.fileHandleForWriting.close() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [weak self] in self?.abort() }
    }
}

/// The highest frame count a route's FFmpeg has reported.
final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0

    /// True when `count` is higher than any count seen before.
    func advance(to count: Int) -> Bool {
        lock.withLock {
            guard count > frames else { return false }
            frames = count
            return true
        }
    }
}
