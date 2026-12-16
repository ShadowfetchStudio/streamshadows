import AppKit
import Foundation

/// The transport bar's state in words. Color only reinforces it, so VoiceOver
/// and people who cannot tell red from orange get the same information.
struct StreamStatus: Equatable {
    enum Tone { case idle, attention, live }
    let text: String
    let tone: Tone
}

/// Stop confirmation and sleep/wake handling for live and recording sessions.
extension StreamViewModel {
    var streamStatus: StreamStatus {
        switch streamState {
        case .idle: StreamStatus(text: "OFFLINE", tone: .idle)
        case .starting: StreamStatus(text: hasNoLiveOutput ? "NO OUTPUT" : "CONNECTING", tone: .attention)
        case .live: hasNoLiveOutput ? StreamStatus(text: "NO OUTPUT", tone: .attention) : StreamStatus(text: "LIVE", tone: .live)
        case .reconnecting(_, let deadline):
            StreamStatus(text: deadline.map { "RECONNECTING · \(ReconnectBudget.countdown(until: $0, now: reconnectClock))" }
                         ?? "RECONNECTING", tone: .attention)
        case .stopping: StreamStatus(text: "STOPPING", tone: .attention)
        case .error: StreamStatus(text: "ERROR", tone: .live)
        }
    }

    var streamButtonTitle: String {
        switch streamState {
        case .idle, .error:
            if streamSetupIssue != nil { return "Set Up Stream" }
            return reviewBeforeLive ? "Review Live…" : "Go Live"
        case .starting: return "Cancel Start"
        case .live: return "Stop Stream"
        case .reconnecting: return "Cancel Retry"
        case .stopping: return "Stopping…"
        }
    }

    /// A broadcast that has been live at least this long asks before stopping
    /// from the window or menus. Shorter sessions, a pending start and a
    /// reconnect stop immediately. Global shortcuts always stop immediately.
    static let stopConfirmationThreshold: TimeInterval = 10

    func stopStreamNeedsConfirmation(now: Date = Date()) -> Bool {
        guard confirmBeforeStopping, case .live(let startedAt) = streamState else { return false }
        return now.timeIntervalSince(startedAt) >= Self.stopConfirmationThreshold
    }

    /// Start or stop from the window and menus. Returns true when the caller
    /// must ask first; `toggleStream()` remains the immediate path.
    @discardableResult
    func requestStreamToggle(now: Date = Date()) -> Bool {
        guard !shuttingDown, streamState != .stopping else { return false }
        if !streamState.isActive, let blocker = setupBlocker, let destination = blocker.destination {
            reviewPreflightIssue(destination, platform: blocker.platform)
            revealStudio?()
            return false
        }
        if case .live(let start) = streamState, stopStreamNeedsConfirmation(now: now) {
            pendingStopStart = start
            return true
        }
        toggleStream()
        return false
    }

    func confirmStreamStop(startedAt start: Date) {
        // A dialog action may arrive after SwiftUI dismissed its binding.
        guard streamState == .live(startedAt: start) else { return }
        pendingStopStart = nil
        stopStream()
    }

    func destinationStatus(_ platform: StreamingPlatform) -> String {
        if let route = routes[platform] { return route.title }
        if failedDestinations.contains(platform) { return "Disconnected" }
        switch streamState {
        case .live: return routes.isEmpty ? "Sending" : "Waiting"
        case .starting: return "Connecting"
        case .stopping: return "Stopping"
        case .reconnecting: return "Reconnecting"
        default: return "Offline"
        }
    }

    var stopMessage: String {
        let sending = destinations.filter { destination in
            guard destination.isEnabled, !failedDestinations.contains(destination.platform) else { return false }
            return routes.isEmpty || routes[destination.platform] == .sending
        }.map(\.platform.displayName)
        var text = "Broadcast duration \(elapsedTimeText)."
        if hasNoLiveOutput {
            text += " No destination is receiving the stream."
        } else if !sending.isEmpty {
            text += " This will stop sending to \(sending.joined(separator: ", "))."
        }
        if recordingState.isPaused { text += " Your local recording stays paused." }
        if recordingState.isRecording { text += " Your local recording keeps going." }
        return text
    }

    var studioSubtitle: String {
        if hasNoLiveOutput {
            if recordingState.isRecording { return "No output · Recording" }
            if recordingState.isPaused { return "No output · Recording paused" }
            return "No output"
        }
        switch streamState {
        case .live:
            if recordingState.isPaused { return "Live · Recording paused" }
            return recordingState.isRecording ? "Live and recording" : "Live · \(activeSourceSummary)"
        case .starting: return "Connecting…"
        case .reconnecting: return reconnectSummary ?? "Reconnecting…"
        case .stopping: return "Stopping…"
        default:
            if recordingState.isRecording { return "Recording · \(activeSourceSummary)" }
            if recordingState.isPaused { return "Recording paused" }
            return activeSourceSummary
        }
    }

    var streamMenuDisabled: Bool {
        shuttingDown || streamState == .stopping
    }

    func streamMenuTitle(showDuration: Bool) -> String {
        guard streamState.isLive else { return streamButtonTitle }
        let suffix = showDuration ? " (\(elapsedTimeText))" : ""
        return streamButtonTitle + suffix + (stopStreamNeedsConfirmation() ? "…" : "")
    }

    var recordMenuTitle: String {
        switch recordingState {
        case .idle, .error: return "Start Recording…"
        case .countdown: return "Cancel Countdown"
        case .stopping: return "Saving…"
        case .recording, .paused: return "Stop Recording"
        }
    }

    // MARK: - Sleep and wake

    func observeSystemSleep() {
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemWillSleep() }
        })
        sleepObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemDidWake() }
        })
    }

    func removeSleepObservers() {
        for observer in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        sleepObservers.removeAll()
    }

    /// Pause a recording so the take does not contain a frozen gap the length
    /// of the sleep. The stream connection drops on its own; reconnect handles it.
    func handleSystemWillSleep() {
        guard !shuttingDown else { return }
        if recordingState.isRecording {
            togglePauseRecording()
            pausedForSleep = true
        }
        if streamState.isActive { appendLog("The Mac is going to sleep. The stream connection will drop.") }
    }

    func handleSystemDidWake() {
        guard !shuttingDown else { return }
        var notes: [String] = []
        if pausedForSleep, recordingState.isPaused {
            notes.append("Recording paused while your Mac was asleep. Resume when you’re ready (⌘⇧P).")
        }
        pausedForSleep = false
        if case .reconnecting = streamState {
            resetReconnectBudget()
            notes.append("Your Mac woke up. Reconnecting to your destinations.")
        }
        if !notes.isEmpty { statusBanner = notes.joined(separator: " ") }
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = Task { [weak self] in
            // Give ScreenCaptureKit and cameras a moment to come back before retrying.
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, !self.shuttingDown,
                  self.sourceMode != .slate, self.captureSetupIssue != nil else { return }
            self.retryActiveCapture()
        }
    }
}
