import Foundation

/// How long StreamShadows keeps trying after a stream or a destination drops.
/// The window is measured from the first failure of an outage, so a link that
/// flaps without staying up cannot keep a broadcast "reconnecting" forever
/// unless the person chose that.
public enum ReconnectWindow: String, CaseIterable, Identifiable, Sendable {
    case oneMinute = "1m", fiveMinutes = "5m", fifteenMinutes = "15m", untilStopped = "untilStopped"

    public var id: Self { self }

    /// Nil keeps trying until the person stops the stream.
    public var duration: TimeInterval? {
        switch self {
        case .oneMinute: 60
        case .fiveMinutes: 5 * 60
        case .fifteenMinutes: 15 * 60
        case .untilStopped: nil
        }
    }

    public var title: String {
        switch self {
        case .oneMinute: "1 minute"
        case .fiveMinutes: "5 minutes"
        case .fifteenMinutes: "15 minutes"
        case .untilStopped: "Until I stop"
        }
    }
}

/// Retry bookkeeping for one outage of the whole stream. Pure value type so the
/// timing rules can be tested without waiting minutes.
struct ReconnectBudget: Equatable, Sendable {
    enum Decision: Equatable, Sendable {
        case retry(attempt: Int, delay: TimeInterval, givesUpAt: Date?)
        case giveUp(attempts: Int, elapsed: TimeInterval)
    }

    /// A stream that stays live this long has recovered; the next drop starts a new window.
    static let stableSeconds: TimeInterval = 30
    static let maximumDelay: TimeInterval = 15

    var window: ReconnectWindow
    private(set) var outageStartedAt: Date?
    private(set) var attempt = 0

    init(window: ReconnectWindow) { self.window = window }

    /// 2, 4, 8, then every 15 seconds.
    static func backoff(attempt: Int) -> TimeInterval {
        guard attempt > 1 else { return 2 }
        return min(maximumDelay, 2 * pow(2, Double(min(attempt, 8) - 1)))
    }

    var givesUpAt: Date? {
        guard let outageStartedAt, let duration = window.duration else { return nil }
        return outageStartedAt.addingTimeInterval(duration)
    }

    var isRecovering: Bool { outageStartedAt != nil }

    /// Record a failed connection and decide what happens next.
    mutating func failure(at now: Date) -> Decision {
        if outageStartedAt == nil { outageStartedAt = now }
        let start = outageStartedAt ?? now
        let deadline = givesUpAt
        if let deadline, now >= deadline {
            return .giveUp(attempts: attempt, elapsed: now.timeIntervalSince(start))
        }
        attempt += 1
        var delay = Self.backoff(attempt: attempt)
        // The last attempt starts at the deadline rather than after it.
        if let deadline { delay = max(0, min(delay, deadline.timeIntervalSince(now))) }
        return .retry(attempt: attempt, delay: delay, givesUpAt: deadline)
    }

    /// After the Mac wakes, the network can take a few seconds to return.
    /// The window starts over so a long sleep does not use it up.
    mutating func restartWindow(at now: Date) {
        guard outageStartedAt != nil else { return }
        outageStartedAt = now
    }

    /// The stream stayed up; forget the outage.
    mutating func recovered() {
        outageStartedAt = nil
        attempt = 0
    }

    /// "4:05" for the remaining time, rounded up so it never shows 0:00 early.
    static func countdown(until deadline: Date, now: Date) -> String {
        let seconds = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Retry timing for one destination in a multistream. A few fast retries
/// cover a blip; after that the destination retries on its own every
/// `backgroundInterval` until the window ends, without touching its peers.
struct RouteRetryTiming: Sendable {
    var fastAttempts = 3
    var fastDelay: TimeInterval = 0.75
    var backgroundInterval: TimeInterval = 15
    var window: TimeInterval? = ReconnectWindow.fiveMinutes.duration
    var stableSeconds: TimeInterval = ReconnectBudget.stableSeconds
    /// A connection whose FFmpeg sends no new frame for this long is restarted.
    var stallSeconds: TimeInterval = 15
    var now: @Sendable () -> Date = { Date() }

    init(window: ReconnectWindow = .fiveMinutes) {
        self.window = window.duration
    }

    init(fastAttempts: Int, fastDelay: TimeInterval, backgroundInterval: TimeInterval,
         window: TimeInterval?, stableSeconds: TimeInterval = ReconnectBudget.stableSeconds,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.fastAttempts = fastAttempts
        self.fastDelay = fastDelay
        self.backgroundInterval = backgroundInterval
        self.window = window
        self.stableSeconds = stableSeconds
        self.now = now
    }
}
