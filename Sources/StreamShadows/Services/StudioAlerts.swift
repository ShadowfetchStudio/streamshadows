import AppKit
import SwiftUI
import UserNotifications

/// Events a person may miss while StreamShadows is in the background or while
/// they use VoiceOver. Each event decides its own notification, spoken
/// announcement and sound, so the rules can be tested without the system.
enum StudioAlert: Equatable, Sendable {
    case wentLive
    case reconnecting(givesUpAt: Date?)
    case reconnected
    case streamLost(String)
    case destinationDropped(StreamingPlatform, givesUpAt: Date?)
    case destinationLost(StreamingPlatform)
    case destinationRecovered(StreamingPlatform)
    case recordingStopped(String)
    case recordingSaved

    struct Banner: Equatable, Sendable {
        /// Later events about the same thing replace the earlier banner.
        let id: String
        let title: String
        let body: String
    }

    var banner: Banner? {
        switch self {
        case .wentLive, .recordingSaved:
            return nil
        case .reconnecting(let deadline):
            let until = deadline.map { "It stops trying at \(Self.time($0))." } ?? "It keeps trying until you stop the stream."
            return Banner(id: "stream", title: "Stream reconnecting",
                          body: "The connection dropped. StreamShadows is reconnecting. \(until)")
        case .reconnected:
            return Banner(id: "stream", title: "Stream reconnected", body: "Your stream is sending again.")
        case .streamLost(let detail):
            return Banner(id: "stream", title: "Stream ended", body: detail)
        case .destinationDropped(let platform, let deadline):
            let until = deadline.map { " until \(Self.time($0))" } ?? " until you stop the stream"
            return Banner(id: "destination.\(platform.rawValue)", title: "\(platform.displayName) dropped",
                          body: "Other destinations keep streaming. StreamShadows retries \(platform.displayName) every 15 seconds\(until).")
        case .destinationLost(let platform):
            return Banner(id: "destination.\(platform.rawValue)", title: "\(platform.displayName) disconnected",
                          body: "StreamShadows stopped retrying \(platform.displayName). Retry it in Destinations.")
        case .destinationRecovered(let platform):
            return Banner(id: "destination.\(platform.rawValue)", title: "\(platform.displayName) reconnected",
                          body: "\(platform.displayName) is receiving your stream again.")
        case .recordingStopped(let detail):
            return Banner(id: "recording", title: "Recording stopped", body: detail)
        }
    }

    var announcement: String {
        switch self {
        case .wentLive: "Stream is live."
        case .reconnecting: "Stream connection lost. Reconnecting."
        case .reconnected: "Stream reconnected."
        case .streamLost(let detail): "Stream ended. \(detail)"
        case .destinationDropped(let platform, _): "\(platform.displayName) dropped. Retrying."
        case .destinationLost(let platform): "\(platform.displayName) disconnected."
        case .destinationRecovered(let platform): "\(platform.displayName) reconnected."
        case .recordingStopped(let detail): "Recording stopped. \(detail)"
        case .recordingSaved: "Recording saved."
        }
    }

    /// Only problems play the optional alert sound.
    var isProblem: Bool {
        switch self {
        case .reconnecting, .streamLost, .destinationDropped, .destinationLost, .recordingStopped: true
        case .wentLive, .reconnected, .destinationRecovered, .recordingSaved: false
        }
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

@MainActor
protocol StudioAlertPosting: AnyObject {
    /// Ask for notification permission. Called when a session starts, never at launch.
    func prepare()
    func post(_ alert: StudioAlert, sound: Bool)
}

/// Posts through Notification Center, VoiceOver and NSSound.
@MainActor
final class SystemStudioAlerts: StudioAlertPosting {
    private var requested = false
    private var sound: NSSound?

    nonisolated init() {}

    /// Notification Center needs a real app bundle; test runners and the
    /// command-line encoder check have none.
    private var canNotify: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func prepare() {
        guard !requested, canNotify else { return }
        requested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    func post(_ alert: StudioAlert, sound playSound: Bool) {
        AccessibilityNotification.Announcement(alert.announcement).post()
        if playSound && alert.isProblem {
            sound?.stop()
            sound = NSSound(named: "Funk")
            sound?.play()
        }
        guard canNotify, let banner = alert.banner else { return }
        let content = UNMutableNotificationContent()
        content.title = banner.title
        content.body = banner.body
        // Banners stay silent; the optional sound above also plays while the app is in front.
        let request = UNNotificationRequest(identifier: banner.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
