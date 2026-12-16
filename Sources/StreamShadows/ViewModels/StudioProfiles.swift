import Foundation

/// No credentials, addresses or arbitrary executable paths are copied into a profile.
struct StudioProfile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var quality: VideoQualityPreset
    var latency: StreamLatencyMode
    var encoder: VideoEncoderPreference
    var platforms: [StreamingPlatform]
    var format: RecordingFormat
    var highQuality: Bool
    var separateAudio: Bool
    var sceneID: String?
    var reconnect: Bool
    var performanceMode: Bool
    var mic, desktop, master, gate, duck: Float
    var delay: Int
    // Absent in profiles saved before 3.1.
    var fillScreen: Bool?
    var replaySeconds: Int?
    // Absent in profiles saved by 3.5.0 and earlier. Kept as the raw value so an unknown window never stops the list from loading.
    var reconnectWindow: String?
}

extension StreamViewModel {
    func saveProfile(named name: String, replacing id: UUID? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let profile = StudioProfile(id: id ?? UUID(), name: trimmed, quality: qualityPreset, latency: latencyMode, encoder: encoderPreference,
                                    platforms: destinations.filter(\.isEnabled).map(\.platform),
                                    format: recordingFormat, highQuality: highQualityRecording, separateAudio: separateAudio,
                                    sceneID: activeSceneID, reconnect: autoReconnectEnabled, performanceMode: performanceMode,
                                    mic: micAudioVolume, desktop: systemAudioVolume, master: masterVolume,
                                    gate: micNoiseGateThreshold, duck: audioDuckingAmount, delay: micDelayMs,
                                    fillScreen: fillScreen, replaySeconds: replaySeconds,
                                    reconnectWindow: reconnectWindow.rawValue)
        if let id {
            guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
    }

    func renameProfile(_ id: UUID, to name: String) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = profiles.firstIndex(where: { $0.id == id }), !label.isEmpty else { return }
        profiles[index].name = label
    }

    func applyProfile(_ profile: StudioProfile) {
        guard !isEncodingActive, !shuttingDown else { return }
        for var destination in destinations {
            destination.isEnabled = profile.platforms.contains(destination.platform)
            if destination.isEnabled { addDestination(destination.platform) }
            updateDestination(destination)
        }
        qualityPreset = profile.quality
        encoderPreference = profile.encoder
        latencyMode = profile.latency
        recordingFormat = profile.format
        highQualityRecording = profile.highQuality
        separateAudio = profile.separateAudio
        autoReconnectEnabled = profile.reconnect
        if let raw = profile.reconnectWindow, let window = ReconnectWindow(rawValue: raw) { reconnectWindow = window }
        performanceMode = profile.performanceMode
        micAudioVolume = profile.mic
        systemAudioVolume = profile.desktop
        masterVolume = profile.master
        micNoiseGateThreshold = profile.gate
        micDelayMs = profile.delay
        audioDuckingAmount = profile.duck
        if let scene = scenes.first(where: { $0.id == profile.sceneID }) { applyScene(scene) }
        // Profiles may intentionally frame the same scene differently for vertical output.
        if let value = profile.fillScreen { fillScreen = value }
        if let value = profile.replaySeconds, [30, 60, 90, 120].contains(value) { replaySeconds = value }
        statusBanner = "Applied \(profile.name). Check your sources and destinations before going live."
    }
}
