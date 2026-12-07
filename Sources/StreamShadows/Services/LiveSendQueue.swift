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
/// one second of media per second; audio and video move by the same offset, so they stay in sync.
struct LiveTimeline {
    /// Larger than any normal spacing (20 ms audio chunks, a few skipped 30 fps frames).
    static let maxGapMs: UInt64 = 200
    /// Spacing kept across a closed gap: one audio chunk.
    static let stepMs: UInt64 = 20
    private(set) var offsetMs: UInt64 = 0
    private var lastSentMs: UInt64?

    mutating func map(_ timestampMs: UInt64) -> UInt64 {
        var out = timestampMs >= offsetMs ? timestampMs - offsetMs : 0
        if let last = lastSentMs, out > last + Self.maxGapMs {
            offsetMs += out - (last + Self.stepMs)
            out = last + Self.stepMs
        }
        lastSentMs = max(lastSentMs ?? out, out)
        return out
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
    mutating func next(now: UInt64) -> (packet: LiveOutgoingPacket?, startedDrop: Bool) {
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
                if packet.isKeyframe { dropUntilKeyframe = false }
                return (pop(), started)
            case .audio where stale:
                _ = pop()
                droppedAudioPackets += 1
                continue
            case .audio:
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
/// Backs off quickly when packets wait longer than 30% of the latency budget or have to be dropped, and
/// climbs back slowly once the uplink has stayed clear, never above the preset's bitrate.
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
    static let decreaseCooldownNs: UInt64 = 2_000_000_000
    static let increaseCooldownNs: UInt64 = 10_000_000_000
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
        if droppedSinceLast || excessMs > budgetMs * 0.3 {
            calmSinceNs = now
            guard currentKbps > minimumKbps, now - lastChangeNs >= Self.decreaseCooldownNs || lastChangeNs == 0 else { return nil }
            currentKbps = max(minimumKbps, Int(Double(currentKbps) * 0.7))
            lastChangeNs = now
            return currentKbps
        }
        if excessMs > budgetMs * 0.15 {
            calmSinceNs = now
            return nil
        }
        guard currentKbps < targetKbps,
              now - calmSinceNs >= Self.increaseCooldownNs,
              now - lastChangeNs >= Self.increaseCooldownNs else { return nil }
        currentKbps = min(targetKbps, Int(Double(currentKbps) * 1.15) + 1)
        lastChangeNs = now
        calmSinceNs = now
        return currentKbps
    }
}

/// Assigns 20 ms audio chunk timestamps on the same uptime clock as the video, so dropped or late chunks
/// leave a gap instead of shifting every later chunk earlier (which drifts A/V and grows player buffers).
struct LiveAudioClock {
    static let chunkMs: UInt64 = 20
    /// AAC's 1024-sample priming delay; keeps the first encoded audio timestamp non-negative.
    static let primingOffsetMs: UInt64 = 21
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
