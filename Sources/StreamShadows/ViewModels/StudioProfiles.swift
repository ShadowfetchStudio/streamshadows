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
}

extension StreamViewModel {
    func saveProfile(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let profile = StudioProfile(name: trimmed, quality: qualityPreset, latency: latencyMode, encoder: encoderPreference,
                                    platforms: destinations.filter(\.isEnabled).map(\.platform),
                                    format: recordingFormat, highQuality: highQualityRecording, separateAudio: separateAudio,
                                    sceneID: activeSceneID, reconnect: autoReconnectEnabled, performanceMode: performanceMode,
                                    mic: micAudioVolume, desktop: systemAudioVolume, master: masterVolume,
                                    gate: micNoiseGateThreshold, duck: audioDuckingAmount, delay: micDelayMs)
        profiles.append(profile)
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
        performanceMode = profile.performanceMode
        micAudioVolume = profile.mic
        systemAudioVolume = profile.desktop
        masterVolume = profile.master
        micNoiseGateThreshold = profile.gate
        micDelayMs = profile.delay
        audioDuckingAmount = profile.duck
        if let scene = scenes.first(where: { $0.id == profile.sceneID }) { applyScene(scene) }
        statusBanner = "Applied \(profile.name). Check your sources and destinations before going live."
    }
}
