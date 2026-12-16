import Foundation
import CoreGraphics

public enum StreamSourceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case screenOnly = "screen_only", cameraOnly = "camera_only", screenWithCameraPiP = "screen_with_camera", slate = "slate"
    public var id: String { rawValue }
    public var title: String { switch self { case .slate: "Slate"; case .screenOnly: "Screen Only"; case .cameraOnly: "Camera Only"; case .screenWithCameraPiP: "Screen + Cam" } }
    public var symbolName: String { switch self { case .slate: "rectangle.on.rectangle"; case .screenOnly: "display"; case .cameraOnly: "video"; case .screenWithCameraPiP: "pip.enter" } }
    public var usesScreen: Bool { self != .cameraOnly && self != .slate }
    public var usesCamera: Bool { self != .screenOnly && self != .slate }
}

public enum ScreenCaptureTargetMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case display = "display", window = "window"
    public var id: String { rawValue }
    public var title: String { self == .display ? "Full Screen" : "Single Window" }
}

public enum PiPPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case topLeft = "top_left", topRight = "top_right", bottomLeft = "bottom_left", bottomRight = "bottom_right"
    public var id: String { rawValue }
    public var title: String { switch self { case .topLeft: "Top Left"; case .topRight: "Top Right"; case .bottomLeft: "Bottom Left"; case .bottomRight: "Bottom Right" } }
}

public enum PiPSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case small = "small", medium = "medium", large = "large"
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var widthFraction: CGFloat { switch self { case .small: 0.18; case .medium: 0.25; case .large: 0.33 } }
}

public enum PiPShape: String, CaseIterable, Identifiable, Codable, Sendable {
    case rounded = "rounded", circle = "circle", rectangle = "rectangle"
    public var id: String { rawValue }
    public var title: String { switch self { case .rounded: "Rounded"; case .circle: "Circle"; case .rectangle: "Sharp" } }
}

public struct StreamDestinationConfig: Identifiable, Equatable, Sendable {
    public let platform: StreamingPlatform
    public var isEnabled: Bool
    public var ingestURL: String
    public var streamKey: String
    public var id: StreamingPlatform { platform }

    public init(platform: StreamingPlatform, isEnabled: Bool = false, ingestURL: String? = nil, streamKey: String = "") {
        self.platform = platform
        self.isEnabled = isEnabled
        self.ingestURL = ingestURL ?? platform.defaultIngestURL
        self.streamKey = streamKey
    }

    private var trimmedIngestURL: String { ingestURL.trimmingCharacters(in: .whitespacesAndNewlines) }

    var hasEmbeddedLogin: Bool {
        guard let url = URLComponents(string: trimmedIngestURL) else { return false }
        return url.user != nil || url.password != nil
    }

    public var hasValidIngestURL: Bool {
        let base = trimmedIngestURL
        guard !base.isEmpty, !hasEmbeddedLogin,
              base.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              base.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: base),
              let scheme = url.scheme?.lowercased(), (scheme == "rtmp" || scheme == "rtmps"),
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    public var isEncryptedIngestURL: Bool { URL(string: trimmedIngestURL)?.scheme?.lowercased() == "rtmps" }

    // Protect partial edits too, even while the address is not yet a valid URL.
    var hasPrivateServerComponents: Bool { ingestURL.contains { "@?#".contains($0) } }

    /// Any address other than the platform default can carry a persistent stream key in its
    /// path (for example `rtmp://host/app/<key>`), so every custom address stays in Keychain.
    var needsProtectedServerStorage: Bool {
        let address = trimmedIngestURL
        return !address.isEmpty && address != platform.defaultIngestURL
    }

    public var urlSecretsToRedact: [String] {
        let custom = needsProtectedServerStorage ? [trimmedIngestURL] : []
        guard hasPrivateServerComponents, let url = URLComponents(string: trimmedIngestURL) else { return custom }
        var secrets = [trimmedIngestURL]
        secrets += [url.percentEncodedPassword, url.user, url.percentEncodedUser, url.percentEncodedQuery, url.fragment].compactMap { $0 }
        secrets += (url.queryItems ?? []).compactMap(\.value)
        secrets += (url.percentEncodedQueryItems ?? []).compactMap(\.value)
        if let password = url.password, !password.isEmpty { secrets.append(password) }
        if let user = url.user, !user.isEmpty, let password = url.password { secrets.append("\(user):\(password)") }
        return secrets
    }

    public var fullRTMPURL: String? {
        let base = trimmedIngestURL, key = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasValidIngestURL, !key.isEmpty,
              key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              key.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return base.hasSuffix("/") ? base + key : base + "/" + key
    }

    public static func setupIssue(in destinations: [Self]) -> String? {
        let enabled = destinations.filter(\.isEnabled)
        if enabled.isEmpty { return "Enable a platform in Destinations." }
        for d in enabled {
            if d.hasEmbeddedLogin { return "Remove the login from the \(d.platform.displayName) server URL and use a separate stream key." }
            if !d.hasValidIngestURL { return "Paste the RTMP or RTMPS server URL for \(d.platform.displayName) in Destinations." }
            if d.fullRTMPURL == nil { return "Add the stream key for \(d.platform.displayName), or turn that destination off." }
        }
        return nil
    }

    public var isReadyToStream: Bool { isEnabled && fullRTMPURL != nil }
}

public enum VideoQualityPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case p720_30 = "720p30", p720_60 = "720p60", p1080_30 = "1080p30", p1080_60 = "1080p60", p1440_30 = "1440p30", p1440_60 = "1440p60"
    case vertical720 = "720×1280", vertical1080 = "1080×1920", vertical1080_60 = "1080×1920 60"
    public var id: String { rawValue }
    var portrait: Bool { height > width }
    var resolution: String { portrait ? "\(width)×\(height)" : "\(height)p" }
    public var title: String {
        switch self {
        case .vertical720, .vertical1080, .vertical1080_60: "\(resolution) • \(fps) fps • Vertical"
        case .p720_30: "720p • 30 fps (3,000 kbps)"
        case .p720_60: "720p • 60 fps (4,500 kbps)"
        case .p1080_30: "1080p • 30 fps (6,000 kbps)"
        case .p1080_60: "1080p • 60 fps (6,000 kbps)"
        case .p1440_30: "1440p • 30 fps (8,000 kbps)"
        case .p1440_60: "1440p • 60 fps (12,000 kbps)"
        }
    }
    public var width: Int { switch self { case .p720_30, .p720_60: 1280; case .p1080_30, .p1080_60: 1920; case .p1440_30, .p1440_60: 2560; case .vertical720: 720; case .vertical1080, .vertical1080_60: 1080 } }
    public var height: Int { switch self { case .p720_30, .p720_60: 720; case .p1080_30, .p1080_60: 1080; case .p1440_30, .p1440_60: 1440; case .vertical720: 1280; case .vertical1080, .vertical1080_60: 1920 } }
    public var fps: Int { switch self { case .p720_30, .p1080_30, .p1440_30, .vertical720, .vertical1080: 30; case .vertical1080_60, .p720_60, .p1080_60, .p1440_60: 60 } }
    public var videoBitrateKbps: Int {
        switch self { case .p720_30, .vertical720: 3000; case .p720_60: 4500; case .p1080_30, .p1080_60, .vertical1080, .vertical1080_60: 6000; case .p1440_30: 8000; case .p1440_60: 12000 }
    }
    public var audioBitrateKbps: Int { self == .p720_30 || self == .vertical720 ? 128 : 160 }

    public func recordingVideoBitrateKbps(highQuality: Bool) -> Int {
        if highQuality {
            switch self {
            case .p720_30, .vertical720: return 12_000; case .p720_60: return 20_000
            case .p1080_30, .vertical1080: return 24_000; case .p1080_60, .vertical1080_60: return 40_000
            case .p1440_30: return 36_000; case .p1440_60: return 60_000
            }
        }
        return max(videoBitrateKbps, width >= 2560 ? 14_000 : (max(width, height) >= 1920 ? 8_000 : 5_000))
    }

    public func recordingEstimateLabel(encoder: VideoEncoderPreference, highQuality: Bool) -> String {
        let audioKbps = highQuality ? 320 : 192
        switch encoder {
        case .hardwareVideoToolbox:
            let videoKbps = recordingVideoBitrateKbps(highQuality: highQuality)
            let gbPerHour = Double(videoKbps + audioKbps) * 3600.0 / (8.0 * 1_000_000.0)
            return String(format: "%.0f Mbps · ~%.1f GB/hr · %d kbps AAC", Double(videoKbps) / 1_000.0, gbPerHour, audioKbps)
        case .softwareX264:
            return "x264 CRF \(highQuality ? 16 : 20) · \(audioKbps) kbps AAC"
        }
    }
}

public enum VideoEncoderPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case hardwareVideoToolbox = "h264_videotoolbox", softwareX264 = "libx264"
    public var id: String { rawValue }
    public var title: String { self == .hardwareVideoToolbox ? "Apple VideoToolbox (Hardware)" : "x264 (Software CPU)" }
}

public enum StreamLatencyMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case ultraLow = "ultra_low", balanced = "balanced"
    public var id: String { rawValue }
    public var title: String { self == .ultraLow ? "Ultra-Low (YouTube / Interactive)" : "Balanced (Higher Jitter Tolerance)" }
    public var shortLabel: String { self == .ultraLow ? "Ultra-Low" : "Balanced" }
    public var summary: String {
        self == .ultraLow
            ? "Targets 1 s keyframes and a 0.5 s local send budget. The hardware publisher can skip stale video and reduce bitrate under pressure. Pair with Ultra-low latency in YouTube Studio."
            : "Targets 2 s keyframes and a 1.2 s local send budget to absorb brief uplink stalls. Destination limits can change the keyframe interval."
    }
    public var videoThreadQueueSize: Int { self == .ultraLow ? 2 : 4 }
    public var audioThreadQueueSize: Int { self == .ultraLow ? 8 : 16 }
    /// Oldest content StreamShadows will still send. Older video is dropped to the next keyframe.
    public var liveSendBudgetMs: Int { self == .ultraLow ? 500 : 1_200 }
    /// TCP send buffer, expressed as milliseconds of the stream's bitrate.
    public var sendBufferMilliseconds: Int { self == .ultraLow ? 400 : 1_000 }
    public var multistreamFIFOQueueSize: Int { self == .ultraLow ? 90 : 180 }
}

public struct DisplayOption: Identifiable, Hashable, Sendable {
    public var persistentID: String? = nil
    public let id: CGDirectDisplayID
    public let name: String
    public let width: Int
    public let height: Int
    public var isMain: Bool = false
    public var positionLabel: String? = nil
    public var resolutionLabel: String { "\(width) × \(height)" }
    public var subtitleLabel: String {
        guard let positionLabel, !positionLabel.isEmpty else { return resolutionLabel }
        return "\(resolutionLabel) · \(positionLabel)"
    }
}

public struct WindowOption: Identifiable, Hashable, Sendable {
    public let id: CGWindowID
    public let bundleIdentifier: String?
    public let processID: pid_t
    public let appName: String
    public let title: String
    public let width: Int
    public let height: Int
    public var isOnScreen: Bool = true

    func identifies(_ other: WindowOption?) -> Bool {
        guard let other else { return false }
        return id == other.id && processID == other.processID && bundleIdentifier == other.bundleIdentifier
    }
    var pickerLabel: String { "\(displayLabel) · \(width)×\(height)" }
    public var displayLabel: String { (title.isEmpty || title == appName) ? appName : "\(appName) — \(title)" }
    public var resolutionLabel: String { "\(width) × \(height)" }
    public func matchesSearch(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return appName.localizedCaseInsensitiveContains(trimmed)
            || title.localizedCaseInsensitiveContains(trimmed)
            || (bundleIdentifier?.localizedCaseInsensitiveContains(trimmed) ?? false)
    }
}

public struct CaptureDeviceOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
}

public struct AudioLevels: Equatable, Sendable {
    public var systemPeak: Float = 0
    public var micPeak: Float = 0
    public var masterPeak: Float = 0
    public var isDucking: Bool = false

    public init(systemPeak: Float = 0, micPeak: Float = 0, masterPeak: Float = 0, isDucking: Bool = false) {
        self.systemPeak = systemPeak; self.micPeak = micPeak; self.masterPeak = masterPeak; self.isDucking = isDucking
    }
}

public enum StreamHealthLevel: String, Equatable, Sendable {
    case excellent, fair, poor
    public var label: String { switch self { case .excellent: "Healthy"; case .fair: "Fair"; case .poor: "Degraded" } }
}

public struct StreamTelemetry: Equatable, Sendable {
    public var fps: String = "0"
    public var bitrate: String = "0 kbps"
    public var speed: String = "0x"
    public var framesSent: Int = 0
    public var droppedFrames: Int = 0
    public var pipelineLatencyMs: Double? = nil
    public var sendDelayMs: Double? = nil
    public var liveBitrateKbps: Int? = nil
    /// Recent media seconds per second at the local handoff. FFmpeg's speed is a session average.
    public var sendPace: Double? = nil
    public var socketBacklogMs: Double? = nil
    public var networkJitterMs: Double? = nil
    public var peakBacklogMs: Double? = nil

    static let queueWarningMs = 150.0
    var sendingFast: Bool { (sendPace ?? 0) > 1.10 }
    var queuePressure: Bool { (peakBacklogMs ?? socketBacklogMs ?? 0) >= Self.queueWarningMs }

    public var bitrateKbps: Double? {
        let lower = bitrate.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty, lower != "n/a",
              let value = Double(lower.prefix(while: { $0.isNumber || $0 == "." })), value.isFinite else { return nil }
        return (lower.contains("mbits") || lower.contains("mbps")) ? value * 1000.0 : value
    }

    public var speedMultiplier: Double? {
        let trimmed = speed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed.prefix(while: { $0.isNumber || $0 == "." })), value.isFinite, value > 0 else { return nil }
        return value
    }

    public func healthLevel(targetBitrateKbps: Int, hasFailedDestination: Bool) -> StreamHealthLevel {
        if hasFailedDestination { return .poor }
        if (sendPace ?? 0) > 1.25 || (peakBacklogMs ?? socketBacklogMs ?? 0) >= 500 { return .poor }
        if let sendDelayMs { if sendDelayMs > 1_000 { return .poor }; if sendDelayMs > 400 { return .fair } }
        if let liveBitrateKbps, targetBitrateKbps > 0, Double(liveBitrateKbps) < Double(targetBitrateKbps) * 0.6 { return .fair }
        if let mult = speedMultiplier { if mult < 0.88 { return .poor }; if mult < 0.96 { return .fair } }
        if let kbps = bitrateKbps, targetBitrateKbps > 0, framesSent > 30 {
            let ratio = kbps / Double(targetBitrateKbps)
            if ratio < 0.55 { return .poor }; if ratio < 0.78 { return .fair }
        }
        if framesSent > 60 {
            let dropRatio = Double(droppedFrames) / Double(framesSent)
            if dropRatio > 0.05 { return .poor }; if dropRatio > 0.015 { return .fair }
        }
        return sendingFast || queuePressure ? .fair : .excellent
    }
}

/// Retain spikes that disappear between UI refreshes. Gaps in telemetry stay blank.
struct UplinkHistory: Equatable {
    struct Sample: Equatable {
        let second: Int
        var backlogMs: Double
    }

    static let window = 60
    private(set) var samples: [Sample] = []
    private(set) var latestSecond = 0
    private(set) var peakPace: Double?
    private(set) var peakBacklogMs: Double?
    private(set) var bitrateReductions = 0
    private(set) var bitrateIncreases = 0
    private(set) var lowestBitrateKbps: Int?
    private var previousBitrateKbps: Int?
    var hasMeasurements: Bool { peakPace != nil || peakBacklogMs != nil }

    mutating func beginConnection() {
        previousBitrateKbps = nil
    }

    mutating func record(_ stats: StreamTelemetry, second: Int) {
        latestSecond = second
        if let rate = stats.liveBitrateKbps {
            if let previous = previousBitrateKbps {
                if rate < previous { bitrateReductions += 1 }
                if rate > previous { bitrateIncreases += 1 }
            }
            previousBitrateKbps = rate
            lowestBitrateKbps = min(lowestBitrateKbps ?? rate, rate)
        }
        samples.removeAll { second - $0.second >= Self.window }
        if let pace = stats.sendPace {
            peakPace = max(peakPace ?? pace, pace)
        }
        guard let backlog = stats.peakBacklogMs ?? stats.socketBacklogMs else { return }
        peakBacklogMs = max(peakBacklogMs ?? backlog, backlog)
        if let last = samples.last, last.second == second {
            samples[samples.count - 1].backlogMs = max(last.backlogMs, backlog)
        } else {
            samples.append(Sample(second: second, backlogMs: backlog))
        }
    }
}

public struct ScenePreset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var symbolName: String
    public var sourceMode: StreamSourceMode
    public var screenTargetMode: ScreenCaptureTargetMode
    public var pipPosition: PiPPosition
    public var pipSize: PiPSize
    public var pipShape: PiPShape
    public var mirrorCamera: Bool
    public var systemAudioMuted: Bool
    public var micAudioMuted: Bool
    var layers: [StudioLayer]?
    var fillScreen: Bool?
    var slateBackground: SlateBackground?

    public static let defaults: [ScenePreset] = [
        ScenePreset(id: "gameplay", name: "Gameplay", symbolName: "gamecontroller.fill", sourceMode: .screenOnly,
                    screenTargetMode: .display, pipPosition: .bottomRight, pipSize: .medium, pipShape: .rounded,
                    mirrorCamera: true, systemAudioMuted: false, micAudioMuted: false),
        ScenePreset(id: "gameplay_cam", name: "Game + Cam", symbolName: "pip.enter", sourceMode: .screenWithCameraPiP,
                    screenTargetMode: .display, pipPosition: .bottomRight, pipSize: .medium, pipShape: .rounded,
                    mirrorCamera: true, systemAudioMuted: false, micAudioMuted: false),
        ScenePreset(id: "chatting", name: "Just Chatting", symbolName: "video.fill", sourceMode: .cameraOnly,
                    screenTargetMode: .display, pipPosition: .bottomRight, pipSize: .medium, pipShape: .rounded,
                    mirrorCamera: true, systemAudioMuted: false, micAudioMuted: false),
        slate(id: "starting", name: "Starting Soon", icon: "clock"),
        slate(id: "break", name: "Be Right Back", icon: "cup.and.saucer.fill")
    ]

    static func slate(id: String, name: String, icon: String) -> Self {
        ScenePreset(id: id, name: name, symbolName: icon, sourceMode: .slate,
                    screenTargetMode: .display, pipPosition: .bottomRight, pipSize: .medium, pipShape: .rounded,
                    mirrorCamera: true, systemAudioMuted: true, micAudioMuted: true,
                    layers: [StudioLayer(kind: .text, content: name, width: 0.64, x: 0.5, y: 0.5, textStyle: .title)],
                    slateBackground: id == "break" ? .dusk : .aurora)
    }
}

public enum StreamState: Equatable, Sendable {
    /// `givesUpAt` is nil when the person chose to keep reconnecting until they stop.
    case idle, starting, live(startedAt: Date), reconnecting(attempt: Int, givesUpAt: Date?), stopping, error(String)
    public var isLive: Bool { if case .live = self { return true }; return false }
    public var isActive: Bool {
        switch self { case .starting, .live, .reconnecting, .stopping: true; case .idle, .error: false }
    }
}

public enum RecordingFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp4 = "mp4", mkv = "mkv", mov = "mov"
    public var id: String { rawValue }
    public var title: String { switch self { case .mp4: "MP4 (H.264 / AAC)"; case .mkv: "MKV (Matroska)"; case .mov: "MOV (QuickTime)" } }
    public var fileExtension: String { rawValue }
}

public enum RecordingState: Equatable, Sendable {
    case idle, countdown(remaining: Int, fileURL: URL), recording(startedAt: Date, fileURL: URL), paused(accumulated: TimeInterval, fileURL: URL), stopping, error(String)
    public var isRecording: Bool { if case .recording = self { return true }; return false }
    public var isPaused: Bool { if case .paused = self { return true }; return false }
    public var isCountdown: Bool { if case .countdown = self { return true }; return false }
    public var isActive: Bool {
        switch self { case .countdown, .recording, .paused, .stopping: true; case .idle, .error: false }
    }
}
