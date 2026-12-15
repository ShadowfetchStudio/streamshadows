import AppKit
import Foundation

/// Stop confirmation and sleep/wake handling for live and recording sessions.
extension StreamViewModel {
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
        if streamState.isActive && stopStreamNeedsConfirmation(now: now) {
            confirmingStreamStop = true
            return true
        }
        toggleStream()
        return false
    }

    func confirmStreamStop() {
        confirmingStreamStop = false
        stopStream()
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
