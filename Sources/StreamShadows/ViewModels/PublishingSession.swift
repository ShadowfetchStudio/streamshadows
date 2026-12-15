import Foundation
import AppKit

@MainActor
final class PublishingSession {
    fileprivate var uptimeTimer: Timer?
    fileprivate var reconnectTask: Task<Void, Never>?
    fileprivate var reconnectAttempt: Int = 0
    fileprivate let maxReconnectAttempts: Int = 5
    fileprivate var userRequestedStreamStop: Bool = false
}

extension StreamViewModel {
    func prepareBroadcastShutdown() {
        broadcast.userRequestedStreamStop = true
        broadcast.reconnectTask?.cancel()
        broadcast.uptimeTimer?.invalidate()
        broadcast.uptimeTimer = nil
    }

    // MARK: - Streaming Control (with Auto-Reconnect)

    public func toggleStream() {
        guard !shuttingDown else { return }
        if streamState.isActive {
            stopStream()
        } else if reviewBeforeLive {
            // Repeated menu or global shortcut presses stay on the review screen.
            // Only the explicit Go Live button in Preflight confirms this start.
            revealStudio?()
            studioTool = .preflight
        } else {
            startStream()
        }
    }

    public func startStream() {
        guard !shuttingDown, !streamState.isActive else { return }
        flushPendingDestinationSaves()

        guard detectedFFmpegPath != nil else {
            streamState = .error(RTMPStreamerError.ffmpegNotFound.localizedDescription)
            return
        }

        if let issue = streamSetupIssue {
            streamState = .error(issue)
            return
        }

        broadcast.userRequestedStreamStop = false
        broadcast.reconnectAttempt = 0
        uplinkHistory = UplinkHistory()
        broadcast.reconnectTask?.cancel()
        broadcast.reconnectTask = nil
        launchStreamerProcess()
    }

    func recordTelemetry(_ stats: StreamTelemetry, second: Int = Int(ProcessInfo.processInfo.systemUptime)) {
        uplinkHistory.record(stats, second: second)
        telemetry = stats
        if let kbps = stats.bitrateKbps {
            bitrateHistory.append(kbps)
            if bitrateHistory.count > 32 {
                bitrateHistory.removeFirst(bitrateHistory.count - 32)
            }
        }
    }

    private func launchStreamerProcess() {
        uplinkHistory.beginConnection()
        clearRoutes()
        routes = readyDestinations.count > 1 ? Dictionary(uniqueKeysWithValues: readyDestinations.map { ($0.platform, .connecting) }) : [:]
        streamState = .starting
        telemetry = StreamTelemetry()
        bitrateHistory.removeAll()
        elapsedTimeText = "00:00:00"

        do {
            try streamer.start(
                destinations: destinations,
                preset: qualityPreset,
                encoder: encoderPreference,
                customFFmpegPath: customFFmpegPath,
                autoReconnect: autoReconnectEnabled,
                latencyMode: latencyMode
            )
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
        } catch {
            clearRoutes()
            streamState = .error(error.localizedDescription)
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Start failed: \(error.localizedDescription)")
        }
    }

    public func stopStream() {
        guard streamState.isActive else { return }
        broadcast.userRequestedStreamStop = true
        broadcast.reconnectTask?.cancel()
        broadcast.reconnectTask = nil

        if case .reconnecting = streamState {
            streamState = .idle
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Cancelled auto-reconnect.")
            return
        }

        streamState = .stopping
        broadcast.uptimeTimer?.invalidate()
        broadcast.uptimeTimer = nil
        updateSleepAssertion()
        updateCompositorConfig()
        pushAudioMixerSettings()
        streamer.stop()
        appendLog("Stopping stream…")
    }

    private func scheduleReconnect(lastError: String) {
        broadcast.reconnectAttempt += 1
        guard broadcast.reconnectAttempt <= broadcast.maxReconnectAttempts else {
            streamState = .error("\(lastError) (Auto-reconnect exhausted after \(broadcast.maxReconnectAttempts) attempts.)")
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            return
        }

        let delaySeconds = min(15, Int(pow(2.0, Double(broadcast.reconnectAttempt - 1))) * 2)
        streamState = .reconnecting(attempt: broadcast.reconnectAttempt, maxAttempts: broadcast.maxReconnectAttempts)
        appendLog("Connection lost (\(lastError)). Reconnecting in \(delaySeconds)s (attempt \(broadcast.reconnectAttempt)/\(broadcast.maxReconnectAttempts))…")
        updateCompositorConfig()
        pushAudioMixerSettings()

        broadcast.reconnectTask?.cancel()
        broadcast.reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, !self.broadcast.userRequestedStreamStop else { return }
            if let issue = self.captureSetupIssue {
                self.scheduleReconnect(lastError: issue)
            } else {
                self.launchStreamerProcess()
            }
        }
    }

    private func startUptimeTimer(from startDate: Date) {
        broadcast.uptimeTimer?.invalidate()
        broadcast.uptimeTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let elapsed = max(0, Int(Date().timeIntervalSince(startDate)))
                self.elapsedTimeText = Self.formatDuration(elapsed)
            }
        }
    }

    func wirePublisher() {
        streamer.onTelemetry = { [weak self] stats in
            Task { @MainActor in
                guard let self, self.streamState == .starting || self.streamState.isLive else { return }
                if case .live(let start) = self.streamState, Date().timeIntervalSince(start) >= 30 { self.broadcast.reconnectAttempt = 0 }
                self.recordTelemetry(stats)
                if self.streamState == .starting && stats.framesSent > 0 && !self.isWaitingForRoutes {
                    let startTime = Date()
                    self.streamState = .live(startedAt: startTime)
                    self.startUptimeTimer(from: startTime)
                    self.appendLog("Encoder is sending frames. Confirm the public broadcast in the platform dashboard.")
                }
            }
        }
        streamer.onRouteChange = { [weak self] platform, state in
            Task { @MainActor in self?.routeChanged(platform, state: state) }
        }
        streamer.onLogLine = { [weak self] line in
            Task { @MainActor in
                self?.appendLog(line)
            }
        }
        streamer.onTerminated = { [weak self] code, errorMessage in
            Task { @MainActor in
                guard let self else { return }
                self.broadcast.uptimeTimer?.invalidate()
                self.broadcast.uptimeTimer = nil
                self.clearRoutes()

                if let errorMessage, !self.broadcast.userRequestedStreamStop, self.autoReconnectEnabled {
                    self.scheduleReconnect(lastError: errorMessage)
                    return
                }

                if let errorMessage {
                    self.streamState = .error(errorMessage)
                    self.appendLog(errorMessage)
                } else {
                    self.streamState = .idle
                    self.appendLog("Stream stopped cleanly (exit \(code)).")
                }
                self.updateSleepAssertion()
                self.updateCompositorConfig()
                self.pushAudioMixerSettings()
            }
        }
    }
}
