import Foundation
import AVFoundation
import os

/// Low-latency local headphone monitor for processed microphone audio (48 kHz stereo Float32).
/// Only runs an AVAudioEngine while monitoring is explicitly enabled.
final class MicMonitorEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private let format = AVAudioFormat(standardFormatWithSampleRate: AudioMixer.sampleRate, channels: AVAudioChannelCount(AudioMixer.channels))
    // Completion can run during stop(). Each player owns its count and its own lock.
    private var scheduledBuffers = OSAllocatedUnfairLock(initialState: 0)

    func setEnabled(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if enabled {
            startLocked()
        } else {
            stopLocked()
        }
    }

    func play(interleavedStereo samples: [Float], gain: Float) {
        guard gain > 0.0001, !samples.isEmpty else { return }
        let frameCount = samples.count / 2
        guard frameCount > 0 else { return }

        lock.lock()
        defer { lock.unlock() }
        guard let engine, engine.isRunning, let player, let format,
              scheduledBuffers.withLock({ $0 < 4 }) else {
            return
        }
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let left = pcmBuffer.floatChannelData?[0],
              let right = pcmBuffer.floatChannelData?[1] else {
            return
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        for i in 0..<frameCount {
            left[i] = AudioMixer.softClip(samples[i * 2] * gain)
            right[i] = AudioMixer.softClip(samples[i * 2 + 1] * gain)
        }
        let count = scheduledBuffers
        count.withLock { $0 += 1 }
        player.scheduleBuffer(pcmBuffer) { count.withLock { $0 -= 1 } }
    }

    func stop() {
        lock.withLock { stopLocked() }
    }

    private func startLocked() {
        guard engine?.isRunning != true, let format else { return }
        stopLocked()
        let newEngine = AVAudioEngine()
        let newPlayer = AVAudioPlayerNode()
        newEngine.attach(newPlayer)
        newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: format)
        do {
            try newEngine.start()
            newPlayer.play()
            self.engine = newEngine
            self.player = newPlayer
            self.scheduledBuffers = OSAllocatedUnfairLock(initialState: 0)
        } catch {
            newEngine.stop()
        }
    }

    private func stopLocked() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }

    deinit {
        stop()
    }
}
