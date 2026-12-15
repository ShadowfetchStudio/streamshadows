import Foundation
import AVFoundation

protocol AudioMonitorOutput: Sendable {
    func setEnabled(_ enabled: Bool, onFailure: (@Sendable () -> Void)?)
    func play(interleavedStereo samples: [Float], gain: Float, limit: Bool)
    func stop()
}

/// Monitor either processed microphone audio or the exact outgoing mix. Device
/// startup, scheduling and shutdown never block the real-time mixer or the UI.
final class MicMonitorEngine: AudioMonitorOutput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.shadowfetch.streamshadows.monitor", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 4)

    // All mutable state belongs to queue.
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var routeObserver: NSObjectProtocol?
    private var generation = 0
    private let format = AVAudioFormat(standardFormatWithSampleRate: AudioMixer.sampleRate,
                                       channels: AVAudioChannelCount(AudioMixer.channels))

    func setEnabled(_ enabled: Bool, onFailure: (@Sendable () -> Void)?) {
        queue.async { [self] in
            if !enabled { self.stopOnQueue(); return }
            guard self.engine == nil else { return }
            guard let format = self.format else { onFailure?(); return }
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            do {
                try engine.start()
                player.play()
            } catch {
                engine.stop()
                onFailure?()
                return
            }
            self.engine = engine
            self.player = player
            self.generation += 1
            let current = self.generation
            // Do not resume on a different output device after headphones disconnect.
            self.routeObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self] _ in
                self?.queue.async { [weak self] in
                    guard let self, self.engine != nil, current == self.generation else { return }
                    self.stopOnQueue()
                    onFailure?()
                }
            }
        }
    }

    func play(interleavedStereo samples: [Float], gain: Float, limit: Bool) {
        let frameCount = samples.count / 2
        guard gain > 0.0001, frameCount > 0, slots.wait(timeout: .now()) == .success else { return }
        queue.async { [slots] in
            guard self.engine?.isRunning == true, let player = self.player, let format = self.format,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
                  let left = buffer.floatChannelData?[0], let right = buffer.floatChannelData?[1] else {
                slots.signal()
                return
            }
            buffer.frameLength = AVAudioFrameCount(frameCount)
            for i in 0..<frameCount {
                left[i] = limit ? AudioMixer.softClip(samples[i * 2] * gain) : samples[i * 2]
                right[i] = limit ? AudioMixer.softClip(samples[i * 2 + 1] * gain) : samples[i * 2 + 1]
            }
            player.scheduleBuffer(buffer) { slots.signal() }
        }
    }

    func stop() { queue.async { self.stopOnQueue() } }

    private func stopOnQueue() {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        player?.stop()
        engine?.stop()
    }
}
