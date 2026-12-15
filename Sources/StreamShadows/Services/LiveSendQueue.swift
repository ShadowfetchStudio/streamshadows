import Foundation

/// One Matroska packet waiting to be written to the FFmpeg remuxer.
struct LiveOutgoingPacket: Sendable {
    enum Kind: Sendable { case header, video, audio }
    let kind: Kind
    let isKeyframe: Bool
    /// Uptime when the content was captured (video) or mixed (audio).
    let captureNs: UInt64
    /// For `.header` the complete bytes; for media the payload, framed with its timestamp when it is written.
    let data: Data
    /// Stream timestamp before gap closing. `nil` means `data` is already framed (headers and tests).
    let timestampMs: UInt64?

    init(kind: Kind, isKeyframe: Bool, captureNs: UInt64, data: Data, timestampMs: UInt64? = nil) {
        self.kind = kind
        self.isKeyframe = isKeyframe
        self.captureNs = captureNs
        self.data = data
        self.timestampMs = timestampMs
    }
}

/// Keeps the sent timeline continuous when stale content is skipped.
///
/// Skipped packets keep their capture timestamps, so without this the stream time jumps ahead by the
/// skipped span the moment sending resumes. Ingest servers such as YouTube measure media time against
/// arrival time and report that jump as "sending data faster than realtime". Closing each gap delivers
/// one second of media per second. Both tracks share the gap offset, with a lower bound per track.
struct LiveTimeline {
    /// Larger than any normal spacing (20 ms audio chunks, a few skipped 30 fps frames).
    static let maxGapMs: UInt64 = 200
    /// Spacing kept across a closed gap: one audio chunk.
    static let stepMs = LiveAudioClock.chunkMs
    private(set) var offsetMs: UInt64 = 0
    private var lastVideoMs: UInt64?
    private var lastAudioMs: UInt64?

    mutating func map(_ timestampMs: UInt64, for kind: LiveOutgoingPacket.Kind) -> UInt64 {
        // An audio callback can arrive before a delayed hardware frame, or
        // vice versa. A gap closed by one track must not rewind the other.
        let minimum: UInt64
        switch kind {
        case .header: return timestampMs
        case .video: minimum = lastVideoMs.map { $0 + 1 } ?? 0
        case .audio: minimum = lastAudioMs.map { $0 + Self.stepMs } ?? LiveAudioClock.primingOffsetMs
        }

        // The first queued IDR can expire while VideoToolbox starts. Anchor
        // the muxer to the first frame that actually reaches its input.
        if lastVideoMs == nil && lastAudioMs == nil && kind == .video {
            offsetMs = timestampMs
        }
        var out = timestampMs >= offsetMs ? timestampMs - offsetMs : 0
        if lastVideoMs != nil || lastAudioMs != nil {
            let last = max(lastVideoMs ?? 0, lastAudioMs ?? 0)
            if out > last + Self.maxGapMs {
                // The first AAC frame needs 22 ms even if the preceding
                // video packet is at zero and the normal step is only 20 ms.
                out = max(last + Self.stepMs, minimum)
                offsetMs = timestampMs - out
            }
        }
        out = max(out, minimum)
        if kind == .video { lastVideoMs = out } else { lastAudioMs = out }
        return out
    }
}

/// A single clock for interleaved audio and video. A blocked write moves the schedule
/// forward. Repay that delay at 1.04× at most, with 15 ms of scheduling tolerance.
/// Working from the running deadline prevents each small early wake from adding credit.
struct LivePacer {
    private var lastMediaMs: UInt64 = 0
    private var deadlineNs: UInt64 = 0

    // At the lower rate only the saved bandwidth is free to clear outstanding
    // bytes. Cap the reserve below the shortest send budget to leave room for
    // a fresh frame. Existing local queue age already counts towards that cap.
    mutating func reserveDrainTime(now: UInt64, backlogMs: Double, packetAgeMs: Double,
                                   previousKbps: Int, nextKbps: Int) {
        guard previousKbps > nextKbps, deadlineNs > 0 else { return }
        let savedFraction = Double(previousKbps - nextKbps) / Double(previousKbps)
        // Keep room for one more congestion event in the 500 ms send budget.
        let reserveMs = max(0, min(380 - packetAgeMs, 200, backlogMs / savedFraction))
        deadlineNs = max(deadlineNs, now + UInt64(reserveMs * 1_000_000))
    }

    private func targetNs(_ mediaMs: UInt64) -> UInt64 {
        let advance = max(mediaMs, lastMediaMs) - lastMediaMs
        return deadlineNs + advance * 1_000_000 * 100 / 104
    }

    func waitNs(mediaMs: UInt64, now: UInt64) -> UInt64 {
        guard deadlineNs != 0 else { return 0 }
        let earliest = now + 15_000_000
        let target = targetNs(mediaMs)
        return target > earliest ? target - earliest : 0
    }

    mutating func sent(mediaMs: UInt64, now: UInt64) {
        deadlineNs = deadlineNs == 0 ? now : max(now, targetNs(mediaMs))
        lastMediaMs = max(lastMediaMs, mediaMs)
    }
}

/// Sample the local muxer handoff on a rolling one-second window. Keep TCP readings
/// optional because a missing socket measurement is different from an empty queue.
struct LiveSendMetrics {
    private var pictures: [(ns: UInt64, ms: UInt64)] = []
    private var backlog: Double?
    private var peak: Double?
    private var jitter: Double?

    mutating func observeSocket(_ milliseconds: Double?) {
        if let milliseconds {
            peak = max(peak ?? 0, milliseconds)
            if let backlog {
                let variation = abs(milliseconds - backlog)
                jitter = jitter.map { $0 + (variation - $0) / 16 } ?? variation
            }
        } else {
            jitter = nil
        }
        backlog = milliseconds
    }

    mutating func sentVideo(mediaMs: UInt64, now: UInt64) {
        pictures.append((now, mediaMs))
        while pictures.count > 120 || (pictures.count > 1 && now - pictures[1].ns >= 1_000_000_000) {
            pictures.removeFirst()
        }
    }

    mutating func populate(_ stats: inout StreamTelemetry, now: UInt64) {
        stats.socketBacklogMs = backlog
        stats.networkJitterMs = jitter
        stats.peakBacklogMs = peak
        peak = nil
        if let first = pictures.first, let last = pictures.last, last.ns - first.ns >= 900_000_000,
           now - last.ns < 1_000_000_000, last.ms >= first.ms {
            stats.sendPace = Double(last.ms - first.ms) * 1_000_000 / Double(last.ns - first.ns)
        }
    }
}

/// Age-bounded live send queue.
///
/// A live stream must never send content that is already older than the latency budget: on a congested
/// uplink a FIFO would keep every packet and the delay would grow for as long as the stream runs. Stale
/// video is dropped up to the next keyframe (the caller requests one immediately) and stale audio is
/// skipped, so the viewer resumes on current content with a short visible skip instead of a rising delay.
struct LiveSendQueue {
    let budgetNs: UInt64
    /// Hard cap so a writer blocked on a stalled pipe cannot grow memory without bound.
    let maxItems: Int
    private var items: [LiveOutgoingPacket] = []
    private var head = 0
    private(set) var dropUntilKeyframe = false
    private(set) var droppedVideoPackets = 0
    private(set) var droppedAudioPackets = 0

    init(budgetMs: Int, maxItems: Int = 900) {
        budgetNs = UInt64(max(1, budgetMs)) * 1_000_000
        self.maxItems = max(8, maxItems)
    }

    var count: Int { items.count - head }
    var isEmpty: Bool { count == 0 }

    /// Age of the oldest queued media packet, in milliseconds.
    func oldestAgeMs(now: UInt64) -> Double {
        guard let first = items[head...].first(where: { $0.kind != .header }) else { return 0 }
        return now > first.captureNs ? Double(now - first.captureNs) / 1_000_000 : 0
    }

    /// Returns `true` when the push started a drop so the caller should request a keyframe.
    @discardableResult
    mutating func push(_ packet: LiveOutgoingPacket, now: UInt64) -> Bool {
        items.append(packet)
        var started = false
        while count > maxItems, let index = items[head...].firstIndex(where: { $0.kind != .header }) {
            started = discard(at: index) || started
        }
        return started
    }

    /// Next packet to write. Discards stale content first.
    /// `startedDrop` is `true` when this call began skipping video to the next keyframe.
    mutating func next(now: UInt64, ready: (LiveOutgoingPacket) -> Bool = { _ in true }) -> (packet: LiveOutgoingPacket?, startedDrop: Bool) {
        var started = false
        while head < items.count {
            let packet = items[head]
            let stale = packet.kind != .header && now > packet.captureNs && now - packet.captureNs > budgetNs
            switch packet.kind {
            case .header:
                return (pop(), started)
            case .video where dropUntilKeyframe && !packet.isKeyframe:
                _ = pop()
                droppedVideoPackets += 1
                continue
            case .video where stale:
                _ = pop()
                droppedVideoPackets += 1
                // Also re-request when the keyframe we were waiting for arrived too late to send.
                if !dropUntilKeyframe || packet.isKeyframe { started = true }
                dropUntilKeyframe = true
                continue
            case .video:
                guard ready(packet) else { return (nil, started) }
                if packet.isKeyframe { dropUntilKeyframe = false }
                return (pop(), started)
            case .audio where stale:
                _ = pop()
                droppedAudioPackets += 1
                continue
            case .audio:
                guard ready(packet) else { return (nil, started) }
                return (pop(), started)
            }
        }
        return (nil, started)
    }

    mutating func removeAll() {
        items.removeAll(keepingCapacity: false)
        head = 0
        dropUntilKeyframe = false
    }

    private mutating func pop() -> LiveOutgoingPacket {
        let packet = items[head]
        head += 1
        if head == items.count {
            items.removeAll(keepingCapacity: true)
            head = 0
        } else if head > 256 && head * 2 > items.count {
            items.removeFirst(head)
            head = 0
        }
        return packet
    }

    private mutating func discard(at index: Int) -> Bool {
        let packet = items.remove(at: index)
        switch packet.kind {
        case .video:
            droppedVideoPackets += 1
            let started = !dropUntilKeyframe
            dropUntilKeyframe = true
            return started
        case .audio:
            droppedAudioPackets += 1
        case .header:
            break
        }
        return false
    }
}

/// Congestion-driven bitrate controller for the live hardware encoder.
///
/// Ignore isolated jitter. Back off early under sustained pressure, use the emergency
/// step for drops or severe delays, and probe capacity slowly after a calm interval.
struct AdaptiveBitrateController {
    let targetKbps: Int
    let minimumKbps: Int
    let budgetMs: Double
    private(set) var currentKbps: Int
    private var lastChangeNs: UInt64 = 0
    private var calmSinceNs: UInt64 = 0
    private var firstObservationNs: UInt64 = 0
    // Rolling floor of the send delay: the delay this Mac and FFmpeg add with an idle uplink.
    // Pressure is judged above the floor, so a busy machine is not mistaken for a slow network.
    private var floorWindowStartNs: UInt64 = 0
    private var currentWindowMinMs = Double.infinity
    private var previousWindowMinMs = Double.infinity
    private var lastReductionNs: UInt64?
    private var recoveryNs = Self.increaseCooldownNs
    private var recoveryCeilingKbps: Int?
    private var pressureSinceNs: UInt64?
    private var lastPressureNs: UInt64 = 0
    static let decreaseCooldownNs: UInt64 = 1_200_000_000
    static let increaseCooldownNs: UInt64 = 10_000_000_000
    static let retryCeilingNs: UInt64 = 90_000_000_000
    /// FFmpeg connects and fills its buffers while the stream starts; that backlog is not congestion.
    static let warmUpNs: UInt64 = 3_000_000_000
    static let floorWindowNs: UInt64 = 10_000_000_000

    init(targetKbps: Int, budgetMs: Int, minimumFraction: Double = 0.4) {
        self.targetKbps = max(1, targetKbps)
        self.minimumKbps = max(300, Int(Double(targetKbps) * minimumFraction))
        self.budgetMs = Double(max(1, budgetMs))
        currentKbps = self.targetKbps
    }

    mutating func sync(currentKbps kbps: Int) {
        currentKbps = min(targetKbps, max(1, kbps))
    }

    var floorMs: Double {
        let floor = min(currentWindowMinMs, previousWindowMinMs)
        return floor.isFinite ? floor : 0
    }

    /// Feed the age of every written video packet. Returns a new bitrate when one should be applied.
    mutating func observe(queueAgeMs: Double, droppedSinceLast: Bool, now: UInt64) -> Int? {
        if firstObservationNs == 0 {
            firstObservationNs = now
            floorWindowStartNs = now
        }
        if now - floorWindowStartNs >= Self.floorWindowNs {
            previousWindowMinMs = currentWindowMinMs
            currentWindowMinMs = .infinity
            floorWindowStartNs = now
        }
        currentWindowMinMs = min(currentWindowMinMs, queueAgeMs)
        guard now - firstObservationNs >= Self.warmUpNs else {
            calmSinceNs = now
            return nil
        }
        // Cap the floor so a permanently slow path can still register as pressure.
        let excessMs = queueAgeMs - min(floorMs, budgetMs * 0.3)
        if calmSinceNs == 0 { calmSinceNs = now }
        let emergency = droppedSinceLast || excessMs > min(180, budgetMs * 0.3)
        // TCP acknowledgements arrive in groups. Several high samples in a short
        // interval still signal pressure even if the queue briefly drained between them.
        if now - lastPressureNs > 180_000_000 { pressureSinceNs = nil }
        if emergency || excessMs >= 45 {
            lastPressureNs = now
            if pressureSinceNs == nil { pressureSinceNs = now }
            let sustained = now - (pressureSinceNs ?? now) >= 65_000_000
            calmSinceNs = now
            guard emergency || sustained, currentKbps > minimumKbps, now - lastChangeNs >= Self.decreaseCooldownNs || lastChangeNs == 0 else { return nil }
            pressureSinceNs = nil
            if let lastReductionNs {
                let failedProbe = lastChangeNs > lastReductionNs && now - lastChangeNs < 2 * Self.increaseCooldownNs
                if failedProbe || now - lastReductionNs < Self.increaseCooldownNs {
                    recoveryNs = max(recoveryNs, (failedProbe ? 3 : 2) * Self.increaseCooldownNs)
                    recoveryCeilingKbps = failedProbe || !emergency ? currentKbps * 85 / 100 : nil
                } else {
                    recoveryCeilingKbps = nil
                }
            }
            currentKbps = max(minimumKbps, Int(Double(currentKbps) * (emergency ? 0.7 : 0.75)))
            lastReductionNs = now
            lastChangeNs = now
            return currentKbps
        }
        if excessMs > 30 {
            calmSinceNs = now
            return nil
        }
        guard currentKbps < targetKbps,
              now - calmSinceNs >= recoveryNs,
              now - lastChangeNs >= Self.increaseCooldownNs else { return nil }
        let probe = Int(Double(currentKbps) * 1.10) + 1
        var next = probe >= targetKbps * 93 / 100 ? targetKbps : probe
        if let ceiling = recoveryCeilingKbps, let lastReductionNs, next > ceiling {
            guard now - lastReductionNs >= Self.retryCeilingNs else { return nil }
            next = min(targetKbps, currentKbps + max(1, currentKbps / 20))
            recoveryCeilingKbps = nil
            recoveryNs = 2 * Self.increaseCooldownNs
        } else {
            recoveryNs = Self.increaseCooldownNs
        }
        currentKbps = next
        lastChangeNs = now
        calmSinceNs = now
        return currentKbps
    }
}

/// Assigns 20 ms audio chunk timestamps on the same uptime clock as the video, so dropped or late chunks
/// leave a gap instead of shifting every later chunk earlier (which drifts A/V and grows player buffers).
struct LiveAudioClock {
    static let chunkMs: UInt64 = 20
    /// AAC primes with 1,024 samples at 48 kHz (21⅓ ms). Round up to the
    /// millisecond clock. Rounding down lets FFmpeg emit a negative first
    /// audio timestamp after the low-latency muxer has already sent video.
    static let primingOffsetMs: UInt64 = (1_024 * 1_000 + 48_000 - 1) / 48_000
    private var nextIndex: UInt64?

    /// Returns `nil` when the chunk would run more than three chunks ahead of the clock; dropping it keeps
    /// timestamps monotonic without letting audio drift ahead of the picture.
    mutating func timestampMs(now: UInt64, originNs: UInt64) -> UInt64? {
        let elapsedMs = now > originNs ? (now - originNs) / 1_000_000 : 0
        let wallIndex = elapsedMs >= Self.chunkMs ? elapsedMs / Self.chunkMs - 1 : 0
        var index = nextIndex ?? wallIndex
        if index > wallIndex + 3 { return nil }
        // Skip forward when chunks were lost, so later audio stays aligned with the video clock.
        if index + 3 < wallIndex { index = wallIndex }
        nextIndex = index + 1
        return index * Self.chunkMs + Self.primingOffsetMs
    }
}
