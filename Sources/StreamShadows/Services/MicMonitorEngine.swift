import Foundation
import AVFoundation

/// Low-latency local headphone monitor for processed microphone audio (48 kHz stereo Float32).
/// Only runs an AVAudioEngine while monitoring is explicitly enabled.
final class MicMonitorEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private let format = AVAudioFormat(standardFormatWithSampleRate: AudioMixer.sampleRate, channels: AVAudioChannelCount(AudioMixer.channels))
    private var scheduledBuffers: Int = 0
    private let maxScheduledBuffers = 4

    func setEnabled(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if enabled {
            startLocked()
        } else {
            stopLocked()
        }
    }

    func play(interleavedStereo samples: [Float], gain: Float, limit: Bool = true) {
        guard gain > 0.0001, !samples.isEmpty else { return }
        let frameCount = samples.count / 2
        guard frameCount > 0 else { return }

        lock.lock()
        guard let engine, engine.isRunning, let player, let format, scheduledBuffers < maxScheduledBuffers else {
            lock.unlock()
            return
        }
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let left = pcmBuffer.floatChannelData?[0],
              let right = pcmBuffer.floatChannelData?[1] else {
            lock.unlock()
            return
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        for i in 0..<frameCount {
            left[i] = limit ? AudioMixer.softClip(samples[i * 2] * gain) : samples[i * 2]
            right[i] = limit ? AudioMixer.softClip(samples[i * 2 + 1] * gain) : samples[i * 2 + 1]
        }
        scheduledBuffers += 1
        lock.unlock()

        player.scheduleBuffer(pcmBuffer) { [weak self] in
            self?.lock.withLock {
                if let self, self.scheduledBuffers > 0 {
                    self.scheduledBuffers -= 1
                }
            }
        }
    }

    func stop() {
        lock.withLock { stopLocked() }
    }

    private func startLocked() {
        guard engine == nil, let format else { return }
        let newEngine = AVAudioEngine()
        let newPlayer = AVAudioPlayerNode()
        newEngine.attach(newPlayer)
        newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: format)
        do {
            try newEngine.start()
            newPlayer.play()
            self.engine = newEngine
            self.player = newPlayer
            self.scheduledBuffers = 0
        } catch {
            newEngine.stop()
        }
    }

    private func stopLocked() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        scheduledBuffers = 0
    }

    deinit {
        stop()
    }
}
