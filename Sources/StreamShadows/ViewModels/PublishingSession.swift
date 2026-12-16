import Foundation
import AppKit

@MainActor
final class PublishingSession {
    fileprivate var uptimeTimer: Timer?
    fileprivate var reconnectTask: Task<Void, Never>?
    fileprivate var countdownTimer: Timer?
    fileprivate var budget = ReconnectBudget(window: .fiveMinutes)
    /// A "reconnecting" alert went out for the current outage.
    fileprivate var outageAnnounced = false
    fileprivate var userRequestedStreamStop: Bool = false
    fileprivate var launchTask: Task<Void, Never>?
    fileprivate var launchGeneration = 0
    /// The reconnect window's clock and the pause between attempts. Tests
    /// replace both so a five-minute window can be checked in milliseconds.
    var clock: () -> Date = { Date() }
    var pause: (TimeInterval) async -> Void = { seconds in try? await Task.sleep(for: .seconds(seconds)) }
}

extension StreamViewModel {
    func prepareBroadcastShutdown() {
        broadcast.userRequestedStreamStop = true
        broadcast.reconnectTask?.cancel()
        broadcast.uptimeTimer?.invalidate()
        broadcast.uptimeTimer = nil
        broadcast.countdownTimer?.invalidate()
        broadcast.countdownTimer = nil
    }

    /// After the Mac wakes, the network can take a few seconds to return.
    /// Give a reconnecting stream its full window again.
    func resetReconnectBudget() {
        guard case .reconnecting(let attempt, _) = streamState else { return }
        broadcast.budget.restartWindow(at: broadcast.clock())
        streamState = .reconnecting(attempt: attempt, givesUpAt: broadcast.budget.givesUpAt)
    }

    /// The window in use for the current outage, for tests and diagnostics.
    var reconnectBudget: ReconnectBudget { broadcast.budget }

    /// Keep the countdown ticking only while reconnecting.
    func broadcastStateChanged() {
        guard case .reconnecting = streamState else {
            broadcast.countdownTimer?.invalidate()
            broadcast.countdownTimer = nil
            return
        }
        reconnectClock = broadcast.clock()
        guard broadcast.countdownTimer == nil else { return }
        broadcast.countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.reconnectClock = self.broadcast.clock()
            }
        }
    }

    /// "Reconnecting… (attempt 3, gives up in 4:12)". Nil unless reconnecting.
    var reconnectSummary: String? {
        guard case .reconnecting(let attempt, let deadline) = streamState else { return nil }
        let tries = attempt > 0 ? "attempt \(attempt)" : "waiting for the network"
        guard let deadline else { return "Reconnecting… (\(tries), until you stop)" }
        guard reconnectClock < deadline else { return "Reconnecting… (\(tries), last try)" }
        return "Reconnecting… (\(tries), gives up in \(ReconnectBudget.countdown(until: deadline, now: reconnectClock)))"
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
        broadcast.budget = ReconnectBudget(window: reconnectWindow)
        broadcast.outageAnnounced = false
        alerts.prepare()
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

        // Launching FFmpeg and opening the loopback listener can take up to two
        // seconds. Do it off the main actor so the window stays responsive.
        let streamer = streamer
        let destinations = destinations, preset = qualityPreset, encoder = encoderPreference
        let ffmpegPath = customFFmpegPath, reconnect = autoReconnectEnabled, latency = latencyMode
        let window = reconnectWindow
        broadcast.launchGeneration += 1
        let generation = broadcast.launchGeneration
        updateSleepAssertion()
        updateCompositorConfig()
        pushAudioMixerSettings()
        broadcast.launchTask = Task { [weak self] in
            let failure: String? = await Task.detached(priority: .userInitiated) {
                do {
                    try streamer.start(destinations: destinations, preset: preset, encoder: encoder,
                                       customFFmpegPath: ffmpegPath, autoReconnect: reconnect, latencyMode: latency,
                                       retryWindow: window)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self, generation == self.broadcast.launchGeneration else { return }
            self.broadcast.launchTask = nil
            // The user canceled while FFmpeg was launching: stop what just started.
            guard !self.broadcast.userRequestedStreamStop,
                  self.streamState == .starting || self.streamState.isLive else {
                if failure == nil {
                    streamer.stop()
                } else if self.streamState == .stopping {
                    self.clearRoutes()
                    self.streamState = .idle
                    self.updateSleepAssertion()
                    self.updateCompositorConfig()
                    self.pushAudioMixerSettings()
                }
                return
            }
            if let failure {
                self.clearRoutes()
                if self.broadcast.budget.isRecovering {
                    // A reconnect attempt could not even launch: the broadcast is over.
                    self.endBroadcastAfterFailure("Start failed: \(failure)",
                                                  detail: "StreamShadows could not restart the stream.")
                    return
                }
                self.streamState = .error(failure)
                self.updateSleepAssertion()
                self.updateCompositorConfig()
                self.pushAudioMixerSettings()
                self.appendLog("Start failed: \(failure)")
            }
        }
    }

    /// Waits for an in-flight launch, for tests and shutdown.
    func waitForStreamLaunch() async {
        await broadcast.launchTask?.value
    }

    public func stopStream() {
        guard streamState.isActive else { return }
        broadcast.userRequestedStreamStop = true
        broadcast.reconnectTask?.cancel()
        broadcast.reconnectTask = nil

        if case .reconnecting = streamState {
            broadcast.budget.recovered()
            streamState = .idle
            updateSleepAssertion()
            updateCompositorConfig()
            pushAudioMixerSettings()
            appendLog("Cancelled auto-reconnect.")
            return
        }

        let launching = broadcast.launchTask != nil
        streamState = .stopping
        broadcast.uptimeTimer?.invalidate()
        broadcast.uptimeTimer = nil
        updateSleepAssertion()
        updateCompositorConfig()
        pushAudioMixerSettings()
        if launching {
            // FFmpeg is still launching. The launch task stops it as soon as it
            // returns; stopping here would wait on the launch from the main actor.
            appendLog("Canceling stream start…")
        } else {
            streamer.stop()
            appendLog("Stopping stream…")
        }
    }

    /// Retry with 2, 4, 8, then 15 second pauses until the reconnect window
    /// ends. Local recording is a separate encoder and keeps going throughout.
    private func scheduleReconnect(lastError: String) {
        switch broadcast.budget.failure(at: broadcast.clock()) {
        case .giveUp(let attempts, let elapsed):
            let tries = attempts == 1 ? "1 attempt" : "\(attempts) attempts"
            let detail = "StreamShadows stopped reconnecting after \(Self.outageLength(elapsed)) and \(tries)."
            endBroadcastAfterFailure("\(lastError) (\(detail))", detail: detail)
        case .retry(let attempt, let delay, let deadline):
            streamState = .reconnecting(attempt: attempt, givesUpAt: deadline)
            let limit = deadline.map { "gives up at \($0.formatted(date: .omitted, time: .standard))" } ?? "until you stop"
            appendLog("Connection lost (\(lastError)). Reconnecting in \(Int(delay.rounded(.up)))s (attempt \(attempt), \(limit))…")
            if !broadcast.outageAnnounced {
                broadcast.outageAnnounced = true
                alerts.post(.reconnecting(givesUpAt: deadline), sound: alertSoundEnabled)
            }
            updateCompositorConfig()
            pushAudioMixerSettings()
            retry(after: delay)
        }
    }

    private func retry(after delay: TimeInterval) {
        let pause = broadcast.pause
        broadcast.reconnectTask?.cancel()
        broadcast.reconnectTask = Task { [weak self] in
            await pause(delay)
            guard !Task.isCancelled, let self, !self.broadcast.userRequestedStreamStop else { return }
            if let issue = self.captureSetupIssue {
                self.scheduleReconnect(lastError: issue)
            } else {
                self.launchStreamerProcess()
            }
        }
    }

    /// The broadcast ended without the person stopping it.
    private func endBroadcastAfterFailure(_ message: String, detail: String) {
        broadcast.budget.recovered()
        broadcast.outageAnnounced = false
        streamState = .error(message)
        streamDropped = true
        appendLog(message)
        updateSleepAssertion()
        updateCompositorConfig()
        pushAudioMixerSettings()
        let recording = recordingState.isRecording || recordingState.isPaused
        alerts.post(.streamLost(detail + (recording ? " Your local recording keeps going." : "")), sound: alertSoundEnabled)
    }

    nonisolated static func outageLength(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) seconds" }
        let minutes = Int((seconds / 60).rounded())
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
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

    func markLive() {
        let startTime = Date()
        streamState = .live(startedAt: startTime)
        startUptimeTimer(from: startTime)
        if broadcast.outageAnnounced {
            broadcast.outageAnnounced = false
            appendLog("Reconnected. The stream is sending again.")
            alerts.post(.reconnected, sound: alertSoundEnabled)
        } else {
            appendLog("Encoder is sending frames. Confirm the public broadcast in the platform dashboard.")
            if !broadcast.budget.isRecovering { alerts.post(.wentLive, sound: alertSoundEnabled) }
        }
    }

    func wirePublisher() {
        streamer.onTelemetry = { [weak self] stats in
            Task { @MainActor in
                guard let self, self.streamState == .starting || self.streamState.isLive else { return }
                if case .live(let start) = self.streamState,
                   Date().timeIntervalSince(start) >= ReconnectBudget.stableSeconds {
                    self.broadcast.budget.recovered()
                }
                self.recordTelemetry(stats)
                if self.streamState == .starting && stats.framesSent > 0 && !self.isWaitingForRoutes {
                    self.markLive()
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

                if let errorMessage, !self.broadcast.userRequestedStreamStop {
                    self.endBroadcastAfterFailure(errorMessage, detail: "The connection dropped and automatic reconnect is off.")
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
