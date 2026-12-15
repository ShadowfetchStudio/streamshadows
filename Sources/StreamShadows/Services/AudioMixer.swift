import Foundation
import CoreMedia
import AVFoundation
import Accelerate

public struct AudioMixerSettings: Sendable {
    public var systemAudioEnabled: Bool = true
    public var systemAudioMuted: Bool = false
    public var systemAudioVolume: Float = 1.0

    public var micAudioEnabled: Bool = true
    public var micAudioMuted: Bool = false
    public var micAudioVolume: Float = 1.0
    /// Linear peak threshold (0.0 = off, up to 0.15) below which mic audio is smoothly gated.
    public var micNoiseGateThreshold: Float = 0.0
    /// Sync delay applied to microphone audio (0...300 ms) to align with higher-latency cameras.
    public var micDelayMs: Int = 0
    /// Auto-ducking attenuation applied to Desktop Sound when speaking (0.0 = off, up to 0.70 = 70% reduction).
    public var audioDuckingAmount: Float = 0.0
    /// Routes processed microphone audio to the default output device for headphone monitoring.
    public var micMonitoringEnabled: Bool = false
    var mixMonitoringEnabled = false
    var separateAudio = false

    public var masterMuted: Bool = false
    public var masterVolume: Float = 1.0

    public var isStreaming: Bool = false

    public init() {}

    // Encoders need a continuous clock even when both sources are silent.
    fileprivate var needsMixTimer: Bool {
        isStreaming || mixMonitoringEnabled || (systemAudioEnabled && !systemAudioMuted)
            || (micAudioEnabled && !micAudioMuted)
    }
}

/// The capture callbacks and the 20 ms audio blocks can both run several
/// times between display updates. Keep every transient until its first draw.
/// Only the previously displayed value is allowed to decay.
private struct MeterEnvelope {
    private var pending: Float = 0
    private var displayed: Float = 0

    mutating func observe(_ peak: Float) {
        if peak.isFinite { pending = max(pending, min(peak, 1)) }
    }

    mutating func sample(release: Float) -> Float {
        displayed = max(pending, displayed * release)
        pending = 0
        if displayed < 0.0001 { displayed = 0 }
        return displayed
    }
}

/// Fixed-capacity O(1) circular ring buffer for interleaved Float32 audio samples.
public struct FloatRingBuffer: Sendable {
    private var storage: [Float]
    private let capacity: Int
    private var head: Int = 0
    private var tail: Int = 0
    public private(set) var count: Int = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        self.storage = [Float](repeating: 0, count: self.capacity)
    }

    public mutating func push(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        // If incoming chunk exceeds total capacity, keep only the newest `capacity` samples
        let sliceStart = max(0, samples.count - capacity)
        let incomingCount = samples.count - sliceStart

        // Drop oldest samples if buffer would overflow
        let overflow = (count + incomingCount) - capacity
        if overflow > 0 {
            head = (head + overflow) % capacity
            count -= overflow
        }

        let firstCopy = min(incomingCount, capacity - tail)
        storage.withUnsafeMutableBufferPointer { dst in
            samples.withUnsafeBufferPointer { src in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                dstBase.advanced(by: tail).update(from: srcBase.advanced(by: sliceStart), count: firstCopy)
                let remaining = incomingCount - firstCopy
                if remaining > 0 {
                    dstBase.update(from: srcBase.advanced(by: sliceStart + firstCopy), count: remaining)
                }
            }
        }
        tail = (tail + incomingCount) % capacity
        count += incomingCount
    }

    public mutating func pop(count requested: Int) -> [Float] {
        var result = [Float](repeating: 0, count: requested)
        pop(into: &result)
        return result
    }

    public mutating func pop(into destination: inout [Float]) {
        let requested = destination.count
        let available = min(requested, count)
        let firstCopy = min(available, capacity - head)
        destination.withUnsafeMutableBufferPointer { dst in
            storage.withUnsafeBufferPointer { src in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                if firstCopy > 0 {
                    dstBase.update(from: srcBase.advanced(by: head), count: firstCopy)
                }
                let remaining = available - firstCopy
                if remaining > 0 {
                    dstBase.advanced(by: firstCopy).update(from: srcBase, count: remaining)
                }
                if available < requested {
                    dstBase.advanced(by: available).initialize(repeating: 0, count: requested - available)
                }
            }
        }
        head = (head + available) % capacity
        count -= available
    }

    mutating func discardOldest(_ requested: Int) {
        let removed = min(requested, count)
        head = (head + removed) % capacity
        count -= removed
    }

    public mutating func clear() {
        head = 0
        tail = 0
        count = 0
    }
}

/// Carries sample timing and the interpolation boundary across device callbacks.
/// The position is measured in units of the output rate so integer device rates
/// stay exact even when the device supplies a different buffer size on each call.
struct StereoStreamResampler {
    private var inputRate: Double = 0
    private var nextPosition: Double = 0
    private var previousLeft: Float = 0
    private var previousRight: Float = 0

    mutating func convert(_ stereo: [Float], from rate: Double) -> [Float] {
        let outputRate = AudioMixer.sampleRate
        let frames = stereo.count / 2
        guard frames > 0, rate.isFinite, rate >= 1_000, rate <= 768_000 else { return [] }
        if rate != inputRate {
            nextPosition = 0
            inputRate = rate
        }
        guard rate != outputRate else { return stereo }
        let lastPosition = Double(frames - 1) * outputRate
        var result: [Float] = []
        result.reserveCapacity(2 * (Int(Double(frames) * outputRate / rate) + 2))
        while nextPosition <= lastPosition {
            let index = Int(floor(nextPosition / outputRate))
            let weight = Float((nextPosition - Double(index) * outputRate) / outputRate)
            let left = index < 0 ? previousLeft : stereo[2 * index]
            let right = index < 0 ? previousRight : stereo[2 * index + 1]
            let next = 2 * min(index + 1, frames - 1)
            result.append(left + (stereo[next] - left) * weight)
            result.append(right + (stereo[next + 1] - right) * weight)
            nextPosition += rate
        }
        nextPosition -= Double(frames) * outputRate
        previousLeft = stereo[2 * frames - 2]
        previousRight = stereo[2 * frames - 1]
        return result
    }
}

/// Thread-safe real-time 48kHz stereo PCM audio mixer with O(1) ring buffers, drift protection, and 16/24/32-bit PCM support.
public final class AudioMixer: @unchecked Sendable {
    public static let sampleRate: Double = 48_000
    public static let channels: Int = 2
    public static let chunkFrames: Int = 960 // 20ms at 48kHz

    private let lock = NSLock()
    private var settings = AudioMixerSettings()

    // Interleaved stereo Float32 ring buffers (max ~0.5s = 48000 floats)
    private var systemBuffer = FloatRingBuffer(capacity: 48_000)
    private var micBuffer = FloatRingBuffer(capacity: 48_000)
    private var micDelayLine = FloatRingBuffer(capacity: 48_000)
    private var systemResampler = StereoStreamResampler()
    private var micResampler = StereoStreamResampler()
    private var micInputRevision: UInt64 = 0
    private var systemInputRevision: UInt64 = 0
    private var micBufferEndNs: UInt64 = 0
    private var systemBufferEndNs: UInt64 = 0
    private var processedMicRevision: UInt64 = 0  // Owned by mixQueue.
    private var lastMicDelayMs: Int = 0
    private var micGateGain: Float = 1.0
    private var duckingGain: Float = 1.0  // Owned by mixQueue.
    private let monitor: any AudioMonitorOutput
    var onMonitorUnavailable: (@Sendable () -> Void)?
    private var sysChunkScratch = [Float](repeating: 0, count: chunkFrames * channels)  // Owned by mixQueue.
    private var micChunkScratch = [Float](repeating: 0, count: chunkFrames * channels)  // Owned by mixQueue.

    // Reset and sample these together under lock so a stale peak cannot
    // cross a mute, device switch, or output boundary.
    private var systemMeter = MeterEnvelope()
    private var micMeter = MeterEnvelope()
    private var masterMeter = MeterEnvelope()
    // The mix queue owns meter publication. Silent inputs do not need repeated SwiftUI updates.
    private var lastPublishedLevels: AudioLevels?
    private var lastMeterUpdateNs: UInt64 = 0

    // Wall-clock drift tracking while streaming
    private var streamStartUptimeNs: UInt64 = 0
    private var emittedStreamChunks: UInt64 = 0

    // Owned by mixQueue. A started, idle mixer stays armed for input changes.
    private var running = false
    private var timer: DispatchSourceTimer?
    private let mixQueue = DispatchQueue(label: "com.shadowfetch.streamshadows.audiomixer", qos: .userInteractive)

    public var onMixedPCMFrame: (@Sendable (Data) -> Void)?
    /// The first stereo sample in each 20 ms block, on the video capture uptime clock.
    var onRecordingFrame: (@Sendable (Data, UInt64, [Data]) -> Void)?
    var onTimestampedPCMFrame: (@Sendable (Data, UInt64) -> Void)?
    public var onLevelsUpdated: (@Sendable (AudioLevels) -> Void)?

    private let uptimeNanoseconds: @Sendable () -> UInt64

    public convenience init() {
        self.init(uptimeNanoseconds: { DispatchTime.now().uptimeNanoseconds })
    }

    init(uptimeNanoseconds: @escaping @Sendable () -> UInt64, monitor: any AudioMonitorOutput = MicMonitorEngine()) {
        self.uptimeNanoseconds = uptimeNanoseconds
        self.monitor = monitor
    }

    // Drive the same serial mixer tick with a supplied clock when no timer is running.
    func mixOnce() {
        mixQueue.sync { mixTick() }
    }

    public func updateSettings(_ newSettings: AudioMixerSettings) {
        lock.lock()
        let needsTimerUpdate = settings.needsMixTimer != newSettings.needsMixTimer
        let wasStreaming = settings.isStreaming
        let boundary = wasStreaming != newSettings.isStreaming || settings.masterMuted != newSettings.masterMuted
        if boundary || settings.micAudioMuted != newSettings.micAudioMuted || settings.micAudioEnabled != newSettings.micAudioEnabled {
            clearMicInputLocked()
        }
        if boundary || settings.systemAudioMuted != newSettings.systemAudioMuted || settings.systemAudioEnabled != newSettings.systemAudioEnabled {
            clearSystemInputLocked()
        }
        settings = newSettings
        if !wasStreaming && newSettings.isStreaming {
            streamStartUptimeNs = uptimeNanoseconds()
            emittedStreamChunks = 0
        } else if wasStreaming && !newSettings.isStreaming {
            streamStartUptimeNs = 0
            emittedStreamChunks = 0
        }
        lock.unlock()
        if needsTimerUpdate {
            mixQueue.async { [weak self] in self?.reconcileTimer() }
        }
        let shouldMonitor = newSettings.micMonitoringEnabled && newSettings.micAudioEnabled && !newSettings.micAudioMuted
        monitor.setEnabled(shouldMonitor || newSettings.mixMonitoringEnabled, onFailure: onMonitorUnavailable)
    }

    public func start() {
        mixQueue.async { [weak self] in
            self?.running = true
            self?.reconcileTimer()
        }
    }

    public func stop() {
        monitor.stop()
        mixQueue.async { [weak self] in
            self?.running = false
            self?.cancelTimer()
            self?.clearBuffers()
        }
    }

    /// Read from outside the mix queue to verify the actual timer lifecycle.
    var hasScheduledMixTimer: Bool { mixQueue.sync { timer != nil } }

    private func reconcileTimer() {
        guard running else { return }
        // Read the latest settings here. Rapid toggles can supersede a queued change.
        guard lock.withLock({ settings.needsMixTimer }) else {
            cancelTimer()
            publishIdleSilence()
            return
        }
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: mixQueue)
        source.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
        source.setEventHandler { [weak self] in self?.mixTick() }
        timer = source
        source.resume()
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    private func publishIdleSilence() {
        duckingGain = 1
        lastMeterUpdateNs = 0
        let silent = AudioLevels()
        guard lastPublishedLevels != silent else { return }
        lastPublishedLevels = silent
        onLevelsUpdated?(silent)
    }

    private func clearBuffers() {
        lock.lock()
        clearSystemInputLocked()
        clearMicInputLocked()
        lastPublishedLevels = nil
        lastMeterUpdateNs = 0
        streamStartUptimeNs = 0
        emittedStreamChunks = 0
        duckingGain = 1.0
        lock.unlock()
    }

    func clearMicInput() {
        lock.withLock { clearMicInputLocked() }
    }

    private func clearMicInputLocked() {
        micResampler = StereoStreamResampler()
        micInputRevision &+= 1
        micBuffer.clear()
        micBufferEndNs = 0
        micMeter = MeterEnvelope()
        masterMeter = MeterEnvelope()
        // mixQueue observes the revision before processing its next delay-line chunk.
    }

    func clearSystemInput() {
        lock.withLock { clearSystemInputLocked() }
    }

    private func clearSystemInputLocked() {
        systemResampler = StereoStreamResampler()
        systemInputRevision &+= 1
        systemBuffer.clear()
        systemBufferEndNs = 0
        systemMeter = MeterEnvelope()
        masterMeter = MeterEnvelope()
    }

    public func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        let revision = lock.withLock { settings.systemAudioEnabled && !settings.systemAudioMuted ? systemInputRevision : nil }
        guard let revision, let input = Self.decodeStereo(from: sampleBuffer) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard revision == systemInputRevision else { return }
        let stereo = systemResampler.convert(input.samples, from: input.rate)
        systemMeter.observe(Self.peakMagnitude(stereo) * abs(settings.systemAudioVolume))
        Self.appendCaptured(stereo, to: &systemBuffer, endTime: &systemBufferEndNs, now: uptimeNanoseconds())
    }

    public func appendMicAudio(_ sampleBuffer: CMSampleBuffer) {
        let revision = lock.withLock { settings.micAudioEnabled && !settings.micAudioMuted ? micInputRevision : nil }
        guard let revision, let input = Self.decodeStereo(from: sampleBuffer) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard revision == micInputRevision else { return }
        let stereo = micResampler.convert(input.samples, from: input.rate)
        micMeter.observe(Self.peakMagnitude(stereo) * abs(settings.micAudioVolume))
        Self.appendCaptured(stereo, to: &micBuffer, endTime: &micBufferEndNs, now: uptimeNanoseconds())
    }

    private static func appendCaptured(_ samples: [Float], to buffer: inout FloatRingBuffer,
                                       endTime: inout UInt64, now: UInt64) {
        guard !samples.isEmpty else { return }
        if buffer.count > 0, endTime > 0 {
            // Do not attach speech from before a capture interruption to the timestamp
            // of the first packet after it. Fill only the gap that can fit in the input ring.
            let seconds = min(0.5, Double(now - endTime) / 1_000_000_000)
            let missing = Int(seconds * sampleRate) * channels - samples.count
            if missing > 3 * chunkFrames * channels {
                buffer.push([Float](repeating: 0, count: missing))
            }
        }
        buffer.push(samples)
        endTime = now
    }

    private static func peakMagnitude(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        return peak.isFinite ? peak : 0
    }

    // Reconstruct the bounded portion of the input timeline still needed after a missed deadline.
    // Use the old buffer endpoint to place captured samples, then anchor the reconstructed
    // window to this tick so captures arriving between recovery chunks extend the new timeline.
    private static func recoverInput(_ buffer: inout FloatRingBuffer, endTime: inout UInt64, now: UInt64,
                                     history: Int, output: Int) -> [Float] {
        guard buffer.count > 0 else { return [Float](repeating: 0, count: history) }
        let window = history + output
        let age = now > endTime ? now - endTime : 0
        let silence = min(window, Int(age / 20_000_000) * chunkFrames * channels)
        let end = window - silence
        let available = min(end, buffer.count)
        buffer.discardOldest(buffer.count - available)
        var samples = [Float](repeating: 0, count: window)
        samples.replaceSubrange((end - available)..<end, with: buffer.pop(count: available))
        buffer.push(Array(samples.suffix(output)))
        endTime = max(endTime, now)
        return Array(samples.prefix(history))
    }

    private func mixTick() {
        let nowNs = uptimeNanoseconds()

        lock.lock()
        let cfg = settings
        guard cfg.needsMixTimer else {
            lock.unlock()
            publishIdleSilence()
            return
        }
        if processedMicRevision != micInputRevision {
            micDelayLine.clear()
            lastMicDelayMs = 0
            micGateGain = 1
            processedMicRevision = micInputRevision
        }
        configureMicDelay(cfg.micAudioEnabled && !cfg.micAudioMuted && cfg.micAudioVolume > 0 ? cfg.micDelayMs : 0)
        let chunksToEmit: Int
        if cfg.isStreaming {
            if streamStartUptimeNs == 0 {
                streamStartUptimeNs = nowNs
                emittedStreamChunks = 0
            }
            let elapsedNs = nowNs >= streamStartUptimeNs ? (nowNs - streamStartUptimeNs) : 0
            let expectedChunks = (elapsedNs / 20_000_000) + 1
            let due = expectedChunks > emittedStreamChunks ? expectedChunks - emittedStreamChunks : 0
            chunksToEmit = Int(min(due, 3))
            if due > 3 {
                let samplesPerChunk = Self.chunkFrames * Self.channels
                let output = chunksToEmit * samplesPerChunk
                // Skip expired playout slots. A microphone sample already delayed for a
                // future slot must survive, as must input arriving just before this tick.
                let advance = min(micDelayLine.count, Int(due - 3) * samplesPerChunk)
                let pending = Self.recoverInput(&micBuffer, endTime: &micBufferEndNs, now: nowNs,
                                                history: advance, output: output)
                micDelayLine.discardOldest(advance)
                micDelayLine.push(pending)
                _ = Self.recoverInput(&systemBuffer, endTime: &systemBufferEndNs, now: nowNs,
                                      history: 0, output: output)
            }
            emittedStreamChunks = max(emittedStreamChunks, expectedChunks)
        } else {
            chunksToEmit = 1
        }
        let firstSlotNs = cfg.isStreaming ? streamStartUptimeNs + (emittedStreamChunks - UInt64(chunksToEmit)) * 20_000_000 : 0
        let micRevision = micInputRevision
        let systemRevision = systemInputRevision
        lock.unlock()

        guard chunksToEmit > 0 else { return }

        let sysGain: Float = (cfg.systemAudioEnabled && !cfg.systemAudioMuted) ? cfg.systemAudioVolume : 0
        let micGain: Float = (cfg.micAudioEnabled && !cfg.micAudioMuted) ? cfg.micAudioVolume : 0
        let masterGain: Float = cfg.masterMuted ? 0 : cfg.masterVolume

        var blockPeak: Float = 0

        for slot in 0..<chunksToEmit {
            lock.lock()
            guard micInputRevision == micRevision && systemInputRevision == systemRevision else {
                lock.unlock()
                return
            }
            systemBuffer.pop(into: &sysChunkScratch)
            micBuffer.pop(into: &micChunkScratch)
            lock.unlock()

            let processedMic: [Float]
            if micGain > 0 {
                processedMic = applyMicProcessing(micChunkScratch, gateThreshold: cfg.micNoiseGateThreshold)
                if cfg.micMonitoringEnabled && !cfg.mixMonitoringEnabled {
                    monitor.play(interleavedStereo: processedMic, gain: micGain, limit: true)
                }
            } else {
                micGateGain = 1.0
                processedMic = micChunkScratch
            }

            let effectiveSysGain = sysGain * Self.stepDuckingGain(
                micSamples: processedMic,
                micGain: micGain,
                duckingAmount: cfg.audioDuckingAmount,
                currentGain: &duckingGain
            )

            let (pcmData, masterPeak) = Self.mixToInt16PCM(
                systemSamples: sysChunkScratch,
                micSamples: processedMic,
                systemGain: effectiveSysGain,
                micGain: micGain,
                masterGain: masterGain
            )

            blockPeak = max(blockPeak, masterPeak)

            if cfg.mixMonitoringEnabled {
                let samples = pcmData.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
                monitor.play(interleavedStereo: samples, gain: 1, limit: false)
            }
            // Only emit PCM to FFmpeg when actively streaming
            if cfg.isStreaming && lock.withLock({ micRevision == micInputRevision && systemRevision == systemInputRevision }) {
                let timestamp = firstSlotNs + UInt64(slot) * 20_000_000
                onTimestampedPCMFrame?(pcmData, timestamp)
                if let onRecordingFrame {
                    var stems: [Data] = []
                    if cfg.separateAudio {
                        // Preserve faders, mutes and ducking, including master mute, in the editing tracks.
                        stems = [Self.mixToInt16PCM(systemSamples: sysChunkScratch, micSamples: processedMic,
                                                   systemGain: effectiveSysGain, micGain: 0, masterGain: masterGain).0,
                                 Self.mixToInt16PCM(systemSamples: sysChunkScratch, micSamples: processedMic,
                                                   systemGain: 0, micGain: micGain, masterGain: masterGain).0]
                    }
                    onRecordingFrame(pcmData, timestamp, stems)
                }
                onMixedPCMFrame?(pcmData)
            }
        }

        let elapsed = nowNs >= lastMeterUpdateNs ? nowNs - lastMeterUpdateNs : 0
        lock.lock()
        guard micInputRevision == micRevision && systemInputRevision == systemRevision else {
            lock.unlock()
            return
        }
        masterMeter.observe(blockPeak)
        guard lastPublishedLevels == nil || elapsed >= 50_000_000 else {
            lock.unlock()
            return
        }
        // Keep the old 20 ms release constants independent of capture packet size.
        let slots = Float(elapsed) / 20_000_000
        let inputRelease = pow(Float(0.85), slots)
        let levels = AudioLevels(
            systemPeak: systemMeter.sample(release: inputRelease),
            micPeak: micMeter.sample(release: inputRelease),
            masterPeak: masterMeter.sample(release: pow(Float(0.8), slots)),
            isDucking: cfg.audioDuckingAmount > 0.01 && duckingGain < 0.96 && sysGain > 0
        )
        lock.unlock()
        lastMeterUpdateNs = nowNs
        guard levels != lastPublishedLevels else { return }
        lastPublishedLevels = levels
        onLevelsUpdated?(levels)
    }

    private func configureMicDelay(_ delayMs: Int) {
        let delay = max(0, min(300, delayMs))
        guard lastMicDelayMs != delay else { return }
        micDelayLine.clear()
        let samples = delay * Int(Self.sampleRate) / 1_000 * Self.channels
        micDelayLine.push([Float](repeating: 0, count: samples))
        lastMicDelayMs = delay
    }

    private func applyMicProcessing(_ samples: [Float], gateThreshold: Float) -> [Float] {
        let delayed: [Float]
        if lastMicDelayMs > 0 {
            micDelayLine.push(samples)
            delayed = micDelayLine.pop(count: samples.count)
        } else {
            delayed = samples
        }

        // 2. Apply optional noise gate with smooth attack/release
        guard gateThreshold > 0.0001 else {
            micGateGain = 1.0
            return delayed
        }
        return Self.applyNoiseGate(delayed, threshold: gateThreshold, currentGain: &micGateGain)
    }

    public static func stepDuckingGain(
        micSamples: [Float],
        micGain: Float,
        duckingAmount: Float,
        currentGain: inout Float
    ) -> Float {
        let clampedAmount = max(0, min(0.75, duckingAmount))
        guard clampedAmount > 0.01, micGain > 0 else {
            currentGain = 1.0
            return 1.0
        }
        let micPeak = peakMagnitude(micSamples) * abs(micGain)
        let target: Float = micPeak >= 0.025 ? (1.0 - clampedAmount) : 1.0
        // Fast attack (~40ms) when speaking, smooth release (~450ms) when silent
        let alpha: Float = target < currentGain ? 0.45 : 0.06
        currentGain += (target - currentGain) * alpha
        if abs(currentGain - 1.0) < 0.002 && target == 1.0 {
            currentGain = 1.0
        }
        return currentGain
    }

    public static func applyNoiseGate(_ samples: [Float], threshold: Float, currentGain: inout Float) -> [Float] {
        guard threshold > 0, !samples.isEmpty else { return samples }
        let targetGain: Float = peakMagnitude(samples) >= threshold ? 1.0 : 0.0
        // Fast attack (open immediately), smooth release (~120ms across 20ms chunks)
        let alpha: Float = targetGain > currentGain ? 0.85 : 0.25
        var startGain = currentGain
        let endGain = currentGain + (targetGain - currentGain) * alpha
        currentGain = endGain
        if startGain == 1.0 && endGain == 1.0 { return samples }

        var out = [Float](repeating: 0, count: samples.count)
        var step = (endGain - startGain) / Float(max(1, samples.count - 1))
        vDSP_vrampmul(samples, 1, &startGain, &step, &out, 1, vDSP_Length(samples.count))
        return out
    }

    /// Mixes two equal-length stereo Float32 buffers with soft-clipping and converts to interleaved s16le PCM.
    public static func mixToInt16PCM(
        systemSamples: [Float],
        micSamples: [Float],
        systemGain: Float,
        micGain: Float,
        masterGain: Float
    ) -> (Data, Float) {
        let count = min(systemSamples.count, micSamples.count)
        guard count > 0 else { return (Data(), 0) }
        let effSys = systemGain * masterGain
        let effMic = micGain * masterGain
        var data = Data(count: count * MemoryLayout<Int16>.size)
        if effSys == 0 && effMic == 0 { return (data, 0) }

        var mixed = [Float](unsafeUninitializedCapacity: count) { buf, initialized in
            let n = vDSP_Length(count)
            guard let dst = buf.baseAddress else { initialized = 0; return }
            if effSys != 0 && effMic != 0 {
                var sGain = effSys, mGain = effMic
                vDSP_vsmul(systemSamples, 1, &sGain, dst, 1, n)
                vDSP_vsma(micSamples, 1, &mGain, dst, 1, dst, 1, n)
            } else if effSys != 0 {
                var sGain = effSys
                vDSP_vsmul(systemSamples, 1, &sGain, dst, 1, n)
            } else {
                var mGain = effMic
                vDSP_vsmul(micSamples, 1, &mGain, dst, 1, n)
            }
            initialized = count
        }

        var peak: Float = 0
        vDSP_maxmgv(mixed, 1, &peak, vDSP_Length(count))
        if peak.isFinite && peak <= 0.92 {
            var scale: Float = 32767.0
            vDSP_vsmul(mixed, 1, &scale, &mixed, 1, vDSP_Length(count))
            data.withUnsafeMutableBytes { raw in
                guard let dst = raw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
                vDSP_vfix16(mixed, 1, dst, 1, vDSP_Length(count))
            }
            return (data, peak)
        }

        peak = 0
        data.withUnsafeMutableBytes { raw in
            guard let dst = raw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<count {
                let limited = softClip(mixed[i])
                let absVal = abs(limited)
                if absVal > peak { peak = absVal }
                dst[i] = Int16(max(-32768, min(32767, Int32(limited * 32767.0))))
            }
        }
        return (data, min(peak, 1.0))
    }

    public static func softClip(_ sample: Float) -> Float {
        guard sample.isFinite else { return 0 }
        let knee: Float = 0.92
        let magnitude = abs(sample)
        guard magnitude > knee else { return sample }
        let limited = knee + (1 - knee) * tanh((magnitude - knee) / (1 - knee))
        return sample < 0 ? -limited : limited
    }

    /// Linearly resamples interleaved stereo Float32 samples between sample rates.
    public static func resampleStereo(_ stereo: [Float], fromSampleRate: Double, toSampleRate: Double = sampleRate) -> [Float] {
        let numFrames = stereo.count / 2
        guard numFrames > 0, fromSampleRate > 0, abs(fromSampleRate - toSampleRate) > 10 else {
            return stereo
        }
        let ratio = toSampleRate / fromSampleRate
        let outFrames = max(1, Int((Double(numFrames) * ratio).rounded()))
        var resampled = [Float](repeating: 0, count: outFrames * 2)
        for outF in 0..<outFrames {
            let srcPos = Double(outF) / ratio
            let idx0 = min(numFrames - 1, Int(srcPos))
            let idx1 = min(numFrames - 1, idx0 + 1)
            let frac = Float(srcPos - Double(idx0))
            resampled[outF * 2] = stereo[idx0 * 2] * (1 - frac) + stereo[idx1 * 2] * frac
            resampled[outF * 2 + 1] = stereo[idx0 * 2 + 1] * (1 - frac) + stereo[idx1 * 2 + 1] * frac
        }
        return resampled
    }

    /// Decodes packed 24-bit signed little-endian PCM bytes into interleaved stereo Float32.
    public static func decode24BitSignedInterleaved(_ bytes: UnsafePointer<UInt8>, numFrames: Int, channels: Int) -> [Float] {
        let ch = max(1, channels)
        var stereo = [Float](repeating: 0, count: numFrames * 2)
        let scale: Float = 1.0 / 8_388_608.0 // 2^23

        func readSample(at byteOffset: Int) -> Float {
            let b0 = Int32(bytes[byteOffset])
            let b1 = Int32(bytes[byteOffset + 1]) << 8
            let b2 = Int32(Int8(bitPattern: bytes[byteOffset + 2])) << 16
            let value = b0 | b1 | b2
            return Float(value) * scale
        }

        for f in 0..<numFrames {
            let frameBase = f * ch * 3
            let left = readSample(at: frameBase)
            let right = ch > 1 ? readSample(at: frameBase + 3) : left
            stereo[f * 2] = left
            stereo[f * 2 + 1] = right
        }
        return stereo
    }

    /// One-shot conversion for callers processing an isolated buffer.
    public static func extractStereoFloat32(from sampleBuffer: CMSampleBuffer) -> [Float]? {
        guard let input = decodeStereo(from: sampleBuffer) else { return nil }
        return resampleStereo(input.samples, fromSampleRate: input.rate)
    }

    private static func decodeStereo(from sampleBuffer: CMSampleBuffer) -> (samples: [Float], rate: Double)? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }

        let asbd = asbdPtr.pointee
        let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numFrames > 0, asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mSampleRate.isFinite, (1_000...768_000).contains(asbd.mSampleRate),
              asbd.mChannelsPerFrame > 0, asbd.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return nil }

        let channelCount = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0

        var bufferListSizeNeeded = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard bufferListSizeNeeded > 0 else { return nil }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        let ablPtr = rawPtr.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }
        // The buffers may refer to a separately aligned copy owned by this block.
        defer { withExtendedLifetime(blockBuffer) {} }

        let audioBuffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        let bytesPerSample = Int(asbd.mBitsPerChannel) / 8
        let expectedStride = bytesPerSample * (isNonInterleaved ? 1 : channelCount)
        let buffersNeeded = isNonInterleaved ? min(2, channelCount) : 1
        guard bytesPerSample > 0, Int(asbd.mBytesPerFrame) == expectedStride,
              audioBuffers.count >= buffersNeeded,
              audioBuffers.prefix(buffersNeeded).allSatisfy({ numFrames <= Int($0.mDataByteSize) / expectedStride }) else { return nil }

        let stereo: [Float]
        if isFloat && asbd.mBitsPerChannel == 32 {
            if !isNonInterleaved && channelCount == 2,
               let src = audioBuffers[0].mData?.assumingMemoryBound(to: Float.self) {
                stereo = Array(UnsafeBufferPointer(start: src, count: numFrames * 2))
            } else {
                guard let decoded = decodePCM(Float.self, buffers: audioBuffers, numFrames: numFrames,
                                              channels: channelCount, nonInterleaved: isNonInterleaved, convert: { $0 }) else { return nil }
                stereo = decoded
            }
        } else if isSignedInt && asbd.mBitsPerChannel == 16 {
            let scale: Float = 1.0 / 32_768.0
            guard let decoded = decodePCM(Int16.self, buffers: audioBuffers, numFrames: numFrames,
                                          channels: channelCount, nonInterleaved: isNonInterleaved, convert: { Float($0) * scale }) else { return nil }
            stereo = decoded
        } else if isSignedInt && asbd.mBitsPerChannel == 24 && !isNonInterleaved {
            guard let bytes = audioBuffers[0].mData?.assumingMemoryBound(to: UInt8.self) else { return nil }
            stereo = decode24BitSignedInterleaved(bytes, numFrames: numFrames, channels: channelCount)
        } else if isSignedInt && asbd.mBitsPerChannel == 32 {
            let scale: Float = 1.0 / 2_147_483_648.0
            guard let decoded = decodePCM(Int32.self, buffers: audioBuffers, numFrames: numFrames,
                                          channels: channelCount, nonInterleaved: isNonInterleaved, convert: { Float($0) * scale }) else { return nil }
            stereo = decoded
        } else {
            return nil
        }

        return (stereo, asbd.mSampleRate)
    }

    private static func decodePCM<T>(
        _ type: T.Type,
        buffers: UnsafeMutableAudioBufferListPointer,
        numFrames: Int,
        channels: Int,
        nonInterleaved: Bool,
        convert: (T) -> Float
    ) -> [Float]? {
        var stereo = [Float](repeating: 0, count: numFrames * 2)
        if nonInterleaved {
            guard let left = buffers[0].mData?.assumingMemoryBound(to: T.self),
                  let right = (buffers.count > 1 ? buffers[1].mData : buffers[0].mData)?.assumingMemoryBound(to: T.self) else { return nil }
            for f in 0..<numFrames {
                stereo[f * 2] = convert(left[f])
                stereo[f * 2 + 1] = convert(right[f])
            }
        } else {
            guard let data = buffers[0].mData?.assumingMemoryBound(to: T.self) else { return nil }
            for f in 0..<numFrames {
                let base = f * channels
                stereo[f * 2] = convert(data[base])
                stereo[f * 2 + 1] = convert(channels > 1 ? data[base + 1] : data[base])
            }
        }
        return stereo
    }
}
