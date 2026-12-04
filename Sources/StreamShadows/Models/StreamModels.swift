import Foundation
import CoreGraphics

public enum StreamSourceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case screenOnly = "screen_only"
    case cameraOnly = "camera_only"
    case screenWithCameraPiP = "screen_with_camera"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .screenOnly: return "Screen Only"
        case .cameraOnly: return "Camera Only"
        case .screenWithCameraPiP: return "Screen + Cam"
        }
    }

    public var symbolName: String {
        switch self {
        case .screenOnly: return "display"
        case .cameraOnly: return "video"
        case .screenWithCameraPiP: return "pip.enter"
        }
    }

    public var usesScreen: Bool {
        self == .screenOnly || self == .screenWithCameraPiP
    }

    public var usesCamera: Bool {
        self == .cameraOnly || self == .screenWithCameraPiP
    }
}

public enum ScreenCaptureTargetMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case display = "display"
    case window = "window"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .display: return "Full Screen"
        case .window: return "Single Window"
        }
    }
}

public enum PiPPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case topLeft = "top_left"
    case topRight = "top_right"
    case bottomLeft = "bottom_left"
    case bottomRight = "bottom_right"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        }
    }
}

public enum PiPSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case small = "small"
    case medium = "medium"
    case large = "large"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    public var widthFraction: CGFloat {
        switch self {
        case .small: return 0.18
        case .medium: return 0.25
        case .large: return 0.33
        }
    }
}

public enum PiPShape: String, CaseIterable, Identifiable, Codable, Sendable {
    case rounded = "rounded"
    case circle = "circle"
    case rectangle = "rectangle"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rounded: return "Rounded"
        case .circle: return "Circle"
        case .rectangle: return "Sharp"
        }
    }
}

public enum StreamingPlatform: String, CaseIterable, Identifiable, Codable, Sendable {
    case youtube = "youtube"
    case twitch = "twitch"
    case x = "x"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .youtube: return "YouTube"
        case .twitch: return "Twitch"
        case .x: return "X (Twitter)"
        case .custom: return "Custom RTMP"
        }
    }

    public var defaultIngestURL: String {
        switch self {
        case .youtube: return "rtmps://a.rtmps.youtube.com/live2/"
        case .twitch: return "rtmps://ingest.global-contribute.live-video.net:443/app/"
        case .x: return ""
        case .custom: return ""
        }
    }

    public var setupHint: String {
        switch self {
        case .youtube:
            return "YouTube Studio → Go Live → Copy Stream Key"
        case .twitch:
            return "Twitch Creator Dashboard → Settings → Stream → Primary Stream Key"
        case .x:
            return "X Media Studio → Producer → Sources → Paste assigned RTMP/RTMPS URL & Stream Key"
        case .custom:
            return "Kick, Rumble, Facebook Live, Restream, or any custom RTMP/RTMPS server"
        }
    }

    public var accentHex: String {
        switch self {
        case .youtube: return "#FF0033"
        case .twitch: return "#9146FF"
        case .x: return "#1D9BF0"
        case .custom: return "#48C9B5"
        }
    }
}

public struct StreamDestinationConfig: Identifiable, Equatable, Sendable {
    public let platform: StreamingPlatform
    public var isEnabled: Bool
    public var ingestURL: String
    public var streamKey: String

    public var id: StreamingPlatform { platform }

    public init(
        platform: StreamingPlatform,
        isEnabled: Bool = false,
        ingestURL: String? = nil,
        streamKey: String = ""
    ) {
        self.platform = platform
        self.isEnabled = isEnabled
        self.ingestURL = ingestURL ?? platform.defaultIngestURL
        self.streamKey = streamKey
    }

    public var hasValidIngestURL: Bool {
        let base = ingestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty,
              base.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              base.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: base),
              let scheme = url.scheme?.lowercased(),
              (scheme == "rtmp" || scheme == "rtmps"),
              let host = url.host, !host.isEmpty, url.fragment == nil else {
            return false
        }
        return true
    }

    public var isEncryptedIngestURL: Bool {
        let base = ingestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: base) else { return false }
        return url.scheme?.lowercased() == "rtmps"
    }

    public var urlSecretsToRedact: [String] {
        let base = ingestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = URLComponents(string: base) else { return [] }
        var secrets: [String] = []
        if base != platform.defaultIngestURL {
            secrets.append(base)
            // Servers may echo only an application path or token segment on a failed publish.
            let path = address.percentEncodedPath
            for component in [path] + path.split(separator: "/").map(String.init) where !component.isEmpty && component != "/" {
                secrets += [component, component.removingPercentEncoding ?? ""]
            }
        }
        if let user = address.percentEncodedUser {
            secrets += [user, address.user ?? ""]
        }
        if let password = address.percentEncodedPassword {
            secrets += [password, address.password ?? ""]
            if let user = address.percentEncodedUser { secrets.append("\(user):\(password)") }
        }
        // FFmpeg diagnostics can render the entire URL or individual, decoded query values.
        for query in [address.percentEncodedQuery, streamKey.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init)].compactMap({ $0 }) {
            secrets.append(query)
            for pair in query.split(separator: "&") {
                guard let separator = pair.firstIndex(of: "=") else { continue }
                let encoded = String(pair[pair.index(after: separator)...])
                secrets += [encoded, encoded.removingPercentEncoding ?? ""]
            }
        }
        if let keyPath = streamKey.split(separator: "?", maxSplits: 1).first {
            secrets.append(String(keyPath).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let fullRTMPURL { secrets.append(fullRTMPURL) }
        return secrets.filter { !$0.isEmpty }
    }

    public var fullRTMPURL: String? {
        let base = ingestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasValidIngestURL,
              !key.isEmpty,
              key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              key.rangeOfCharacter(from: .controlCharacters) == nil, !key.contains("#") else { return nil }
        let server = base.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let resource = key.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let path = server.first, let name = resource.first, !name.isEmpty else { return nil }
        let query = (Array(server.dropFirst()) + Array(resource.dropFirst())).filter { !$0.isEmpty }.joined(separator: "&")
        return String(path) + (path.hasSuffix("/") ? "" : "/") + name + (query.isEmpty ? "" : "?" + query)
    }

    public static func setupIssue(in destinations: [Self]) -> String? {
        let enabled = destinations.filter(\.isEnabled)
        if enabled.isEmpty { return "Enable a platform in Destinations." }
        for destination in enabled {
            let name = destination.platform.displayName
            if !destination.hasValidIngestURL { return "Paste the RTMP or RTMPS server URL for \(name) in Destinations." }
            if destination.fullRTMPURL == nil { return "Add the stream key for \(name), or turn that destination off." }
        }
        return nil
    }

    public var isReadyToStream: Bool {
        isEnabled && fullRTMPURL != nil
    }
}

public enum VideoQualityPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case p720_30 = "720p30"
    case p720_60 = "720p60"
    case p1080_30 = "1080p30"
    case p1080_60 = "1080p60"
    case p1440_30 = "1440p30"
    case p1440_60 = "1440p60"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .p720_30: return "720p • 30 fps (3,000 kbps)"
        case .p720_60: return "720p • 60 fps (4,500 kbps)"
        case .p1080_30: return "1080p • 30 fps (4,500 kbps)"
        case .p1080_60: return "1080p • 60 fps (6,000 kbps)"
        case .p1440_30: return "1440p • 30 fps (8,000 kbps)"
        case .p1440_60: return "1440p • 60 fps (12,000 kbps)"
        }
    }

    public var width: Int {
        switch self {
        case .p720_30, .p720_60: return 1280
        case .p1080_30, .p1080_60: return 1920
        case .p1440_30, .p1440_60: return 2560
        }
    }

    public var height: Int {
        switch self {
        case .p720_30, .p720_60: return 720
        case .p1080_30, .p1080_60: return 1080
        case .p1440_30, .p1440_60: return 1440
        }
    }

    func publishingPreset(includesX: Bool) -> Self {
        guard includesX else { return self }
        switch self {
        case .p1080_60, .p1440_30, .p1440_60: return .p1080_30
        default: return self
        }
    }

    func publishingFPS(includesX: Bool) -> Int {
        publishingPreset(includesX: includesX).fps
    }

    public var fps: Int {
        switch self {
        case .p720_30, .p1080_30, .p1440_30: return 30
        case .p720_60, .p1080_60, .p1440_60: return 60
        }
    }

    public var videoBitrateKbps: Int {
        switch self {
        case .p720_30: return 3000
        case .p720_60: return 4500
        case .p1080_30: return 4500
        case .p1080_60: return 6000
        case .p1440_30: return 8000
        case .p1440_60: return 12000
        }
    }

    public var audioBitrateKbps: Int {
        switch self {
        case .p720_30: return 128
        case .p720_60, .p1080_30, .p1080_60, .p1440_30, .p1440_60: return 160
        }
    }

    public func recordingVideoBitrateKbps(highQuality: Bool) -> Int {
        if highQuality {
            switch self {
            case .p720_30: return 12_000
            case .p720_60: return 20_000
            case .p1080_30: return 24_000
            case .p1080_60: return 40_000
            case .p1440_30: return 36_000
            case .p1440_60: return 60_000
            }
        }
        return max(videoBitrateKbps, width >= 2560 ? 14_000 : (width >= 1920 ? 8_000 : 5_000))
    }

    public func recordingEstimateLabel(encoder: VideoEncoderPreference, highQuality: Bool) -> String {
        let audioKbps = highQuality ? 320 : 192
        switch encoder {
        case .hardwareVideoToolbox:
            let videoKbps = recordingVideoBitrateKbps(highQuality: highQuality)
            let totalMbps = Double(videoKbps) / 1_000.0
            let gbPerHour = Double(videoKbps + audioKbps) * 3600.0 / (8.0 * 1_000_000.0)
            return String(format: "%.0f Mbps · ~%.1f GB/hr · %d kbps AAC", totalMbps, gbPerHour, audioKbps)
        case .softwareX264:
            let crf = highQuality ? 16 : 20
            return "x264 CRF \(crf) · \(audioKbps) kbps AAC"
        }
    }
}

public enum VideoEncoderPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case hardwareVideoToolbox = "h264_videotoolbox"
    case softwareX264 = "libx264"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hardwareVideoToolbox: return "Apple VideoToolbox (Hardware)"
        case .softwareX264: return "x264 (Software CPU)"
        }
    }
}

public struct DisplayOption: Identifiable, Hashable, Sendable {
    public var persistentID: String? = nil
    public let id: CGDirectDisplayID
    public let name: String
    public let width: Int
    public let height: Int
    public var isMain: Bool = false
    public var positionLabel: String? = nil

    public var resolutionLabel: String {
        "\(width) × \(height)"
    }

    public var subtitleLabel: String {
        var parts = [resolutionLabel]
        if let positionLabel, !positionLabel.isEmpty {
            parts.append(positionLabel)
        }
        return parts.joined(separator: " · ")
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

    var pickerLabel: String {
        "\(displayLabel) · \(width)×\(height)"
    }

    public var displayLabel: String {
        if title.isEmpty || title == appName {
            return appName
        }
        return "\(appName) — \(title)"
    }

    public var resolutionLabel: String {
        "\(width) × \(height)"
    }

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
        self.systemPeak = systemPeak
        self.micPeak = micPeak
        self.masterPeak = masterPeak
        self.isDucking = isDucking
    }
}

public enum StreamHealthLevel: String, Equatable, Sendable {
    case excellent
    case fair
    case poor

    public var label: String {
        switch self {
        case .excellent: return "Healthy"
        case .fair: return "Fair"
        case .poor: return "Degraded"
        }
    }
}

public struct StreamTelemetry: Equatable, Sendable {
    public var fps: String = "0"
    public var bitrate: String = "0 kbps"
    public var speed: String = "0x"
    public var framesSent: Int = 0
    public var droppedFrames: Int = 0
    var muxedBytes: Int64?

    public var bitrateKbps: Double? {
        let lower = bitrate.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty, lower != "n/a" else { return nil }
        let numeric = lower.prefix(while: { $0.isNumber || $0 == "." })
        guard let value = Double(numeric), value.isFinite else { return nil }
        if lower.contains("mbits") || lower.contains("mbps") {
            return value * 1000.0
        }
        return value
    }

    public var speedMultiplier: Double? {
        let trimmed = speed.trimmingCharacters(in: .whitespacesAndNewlines)
        let numeric = trimmed.prefix(while: { $0.isNumber || $0 == "." })
        guard let value = Double(numeric), value.isFinite, value > 0 else { return nil }
        return value
    }

    public func healthLevel(targetBitrateKbps: Int, hasFailedDestination: Bool) -> StreamHealthLevel {
        assessment(targetBitrateKbps: targetBitrateKbps, hasFailedDestination: hasFailedDestination).level
    }

    func assessment(targetBitrateKbps: Int, hasFailedDestination: Bool,
                    recent: RecentEncoderPerformance? = nil) -> (level: StreamHealthLevel, detail: String) {
        if hasFailedDestination { return (.poor, "A destination disconnected. Check its status in Destinations.") }
        let rate = recent?.cadenceRatio ?? speedMultiplier
        let dropRatio = recent?.dropRatio ?? (framesSent > 60 ? Double(droppedFrames) / Double(framesSent) : nil)
        let measuredBitrate = recent?.bitrateKbps ?? bitrateKbps
        let bitrateRatio = framesSent > 30 && targetBitrateKbps > 0
            ? measuredBitrate.map { $0 / Double(targetBitrateKbps) } : nil
        // Report the worst condition first, even when an earlier signal is only mildly degraded.
        for level in [StreamHealthLevel.poor, .fair] {
            let severe = level == .poor
            if let dropRatio, dropRatio > (severe ? 0.05 : 0.015) {
                return (level, "Video input is dropping frames. Check game load and the encoder preset.")
            }
            if let rate, rate < (severe ? 0.88 : 0.96) {
                return (level, "Encoder output is below the selected frame rate. Check Mac load and upload capacity.")
            }
            if let bitrateRatio, bitrateRatio < (severe ? 0.55 : 0.78) {
                let period = recent?.bitrateKbps == nil ? "Average" : "Recent"
                return (level, "\(period) output bitrate is below target. Check bitrate and ingest health in the platform dashboard.")
            }
        }
        return (.excellent, "Encoder is keeping up. Check the platform preview for viewer delay.")
    }
}

struct RecentEncoderPerformance {
    let cadenceRatio: Double
    let dropRatio: Double
    let bitrateKbps: Double?
}

/// Rates over recent FFmpeg progress reports, independent of time spent healthy earlier in the session.
struct EncoderProgressWindow {
    private struct Sample {
        let time: TimeInterval
        let frames: Int
        let drops: Int
        let bytes: Int64?
    }
    private var samples: [Sample] = []
    private(set) var performance: RecentEncoderPerformance?
    var lastUpdate: TimeInterval? { samples.last?.time }

    mutating func update(_ progress: StreamTelemetry, at time: TimeInterval, targetFPS: Int) {
        if let last = samples.last, time <= last.time { return }
        if let last = samples.last {
            let bytesRolledBack = last.bytes.flatMap { previous in progress.muxedBytes.map { $0 < previous } } ?? false
            if progress.framesSent < last.frames || progress.droppedFrames < last.drops || bytesRolledBack {
                samples.removeAll(keepingCapacity: true)
                performance = nil
            }
        }
        samples.append(Sample(time: time, frames: progress.framesSent, drops: progress.droppedFrames, bytes: progress.muxedBytes))
        while samples.count > 1 && (samples[1].time <= time - 5 || samples.count > 32) {
            samples.removeFirst()
        }
        guard let first = samples.first, targetFPS > 0, time - first.time >= 2 else { return }
        let frames = progress.framesSent - first.frames
        let drops = progress.droppedFrames - first.drops
        let elapsed = time - first.time
        var bitrate: Double?
        if let startBytes = first.bytes, let endBytes = progress.muxedBytes, endBytes >= startBytes,
           samples.allSatisfy({ $0.bytes != nil }) {
            bitrate = Double(endBytes - startBytes) * 8 / (elapsed * 1_000)
        }
        performance = RecentEncoderPerformance(
            cadenceRatio: Double(frames) / (elapsed * Double(targetFPS)),
            dropRatio: Double(drops) / Double(max(1, frames)),
            bitrateKbps: bitrate
        )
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

    public static let defaults: [ScenePreset] = [
        ScenePreset(
            id: "gameplay",
            name: "Gameplay",
            symbolName: "gamecontroller.fill",
            sourceMode: .screenOnly,
            screenTargetMode: .display,
            pipPosition: .bottomRight,
            pipSize: .medium,
            pipShape: .rounded,
            mirrorCamera: true,
            systemAudioMuted: false,
            micAudioMuted: false
        ),
        ScenePreset(
            id: "gameplay_cam",
            name: "Game + Cam",
            symbolName: "pip.enter",
            sourceMode: .screenWithCameraPiP,
            screenTargetMode: .display,
            pipPosition: .bottomRight,
            pipSize: .medium,
            pipShape: .rounded,
            mirrorCamera: true,
            systemAudioMuted: false,
            micAudioMuted: false
        ),
        ScenePreset(
            id: "chatting",
            name: "Just Chatting",
            symbolName: "video.fill",
            sourceMode: .cameraOnly,
            screenTargetMode: .display,
            pipPosition: .bottomRight,
            pipSize: .medium,
            pipShape: .rounded,
            mirrorCamera: true,
            systemAudioMuted: false,
            micAudioMuted: false
        )
    ]
}

public enum StreamState: Equatable, Sendable {
    case idle
    case starting
    case live(startedAt: Date)
    case reconnecting(attempt: Int, maxAttempts: Int)
    case stopping
    case error(String)

    public var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    public var isActive: Bool {
        switch self {
        case .starting, .live, .reconnecting, .stopping:
            return true
        case .idle, .error:
            return false
        }
    }
}

public enum RecordingFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp4 = "mp4"
    case mkv = "mkv"
    case mov = "mov"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mp4: return "MP4 (H.264 / AAC)"
        case .mkv: return "MKV (Matroska)"
        case .mov: return "MOV (QuickTime)"
        }
    }

    public var fileExtension: String { rawValue }
}

public enum RecordingState: Equatable, Sendable {
    case idle
    case countdown(remaining: Int, fileURL: URL)
    case recording(startedAt: Date, fileURL: URL)
    case paused(accumulated: TimeInterval, fileURL: URL)
    case stopping
    case error(String)

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }

    public var isCountdown: Bool {
        if case .countdown = self { return true }
        return false
    }

    public var isActive: Bool {
        switch self {
        case .countdown, .recording, .paused, .stopping:
            return true
        case .idle, .error:
            return false
        }
    }
}
