import Foundation

/// What the menu bar shows while the studio window is hidden. A dropped or
/// reconnecting stream must never look the same as a healthy one.
struct MenuBarStatus: Equatable {
    /// Nil shows the icon alone.
    let title: String?
    let symbol: String

    static let idle = MenuBarStatus(title: nil, symbol: "dot.radiowaves.left.and.right")
}

extension StreamViewModel {
    var menuBarStatus: MenuBarStatus {
        let recording = recordingState.isRecording || recordingState.isPaused
        let rec = recording ? " · REC" : ""
        if case .reconnecting = streamState {
            return MenuBarStatus(title: "RECONNECTING" + rec, symbol: "arrow.triangle.2.circlepath")
        }
        if streamDropped, case .error = streamState {
            return MenuBarStatus(title: "OFFLINE" + rec, symbol: "exclamationmark.triangle.fill")
        }
        if hasNoLiveOutput {
            return MenuBarStatus(title: "NO OUTPUT", symbol: "exclamationmark.triangle.fill")
        }
        if streamState.isLive {
            if routes.values.contains(.disconnected) {
                return MenuBarStatus(title: "LIVE · DEST LOST", symbol: "exclamationmark.triangle.fill")
            }
            if !droppedRoutes.isEmpty {
                return MenuBarStatus(title: "LIVE · RETRYING", symbol: "arrow.triangle.2.circlepath")
            }
            return MenuBarStatus(title: "LIVE", symbol: "dot.radiowaves.left.and.right")
        }
        if recordingDropped, case .error = recordingState {
            return MenuBarStatus(title: "REC STOPPED", symbol: "exclamationmark.triangle.fill")
        }
        if recordingState.isRecording { return MenuBarStatus(title: "REC", symbol: "record.circle.fill") }
        if recordingState.isPaused { return MenuBarStatus(title: "PAUSED", symbol: "pause.circle.fill") }
        if replayActive { return MenuBarStatus(title: "REPLAY", symbol: "gobackward") }
        if schedule != nil { return MenuBarStatus(title: "SCHEDULED", symbol: "clock.badge.checkmark") }
        return .idle
    }

    /// One line for the menu bar menu explaining a problem, if there is one.
    var menuBarProblem: String? {
        if let reconnectSummary { return reconnectSummary }
        if streamDropped, case .error = streamState { return "Stream ended unexpectedly" }
        guard streamState.isLive || streamState == .starting else { return nil }
        let lost = routes.filter { $0.value == .disconnected }.map(\.key.displayName).sorted()
        if !lost.isEmpty { return "Disconnected: \(lost.joined(separator: ", "))" }
        let retrying = droppedRoutes.map(\.displayName).sorted()
        if !retrying.isEmpty { return "Retrying: \(retrying.joined(separator: ", "))" }
        return nil
    }

    /// One alert when a destination falls back to background retry, one when it
    /// recovers, one when it gives up. Its 15-second cycles stay quiet.
    func alertForRoute(_ platform: StreamingPlatform, state: RouteState) {
        switch state {
        case .waiting(let deadline):
            guard droppedRoutes.insert(platform).inserted else { return }
            alerts.post(.destinationDropped(platform, givesUpAt: deadline), sound: alertSoundEnabled)
        case .disconnected:
            droppedRoutes.remove(platform)
            alerts.post(.destinationLost(platform), sound: alertSoundEnabled)
        case .sending:
            guard droppedRoutes.remove(platform) != nil else { return }
            alerts.post(.destinationRecovered(platform), sound: alertSoundEnabled)
        case .stopped:
            droppedRoutes.remove(platform)
        case .connecting, .retrying:
            break
        }
    }

    /// A take ended. Errors and automatic stops alert; a normal save is only announced.
    func alertForRecordingEnd(error: String?) {
        if error != nil {
            recordingDropped = true
            alerts.post(.recordingStopped("The recording stopped because of an error. Open StreamShadows for details."),
                        sound: alertSoundEnabled)
        } else {
            alerts.post(.recordingSaved, sound: false)
        }
    }
}
