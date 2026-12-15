import Foundation

struct RenderTimings: Sendable {
    private(set) var frames: UInt64 = 0
    var missed: UInt64 = 0
    private(set) var averageMs = 0.0
    private(set) var peakMs = 0.0

    mutating func record(elapsedNs: UInt64) {
        frames += 1
        let ms = Double(elapsedNs) / 1_000_000
        averageMs += (ms - averageMs) / min(Double(frames), 60)
        peakMs = max(ms, peakMs)
    }
}

struct PreflightCheck: Identifiable {
    enum Result { case pass, caution, blocked }
    var id: String { label + "|" + detail }
    var label: String
    var result: Result
    var detail: String

    init(_ label: String, _ result: Result, _ detail: String) {
        self.label = label
        self.result = result
        self.detail = detail
    }

    static func testEncoder(binary: String, encoder: VideoEncoderPreference, preset: VideoQualityPreset) throws {
        // No capture, account access or external network traffic. Exercise the
        // actual output dimensions, AAC and FLV with synthetic picture and sound.
        let args = ["-nostdin", "-v", "error", "-abort_on", "empty_output+empty_output_stream",
                    "-f", "lavfi", "-i", "color=c=black:s=\(preset.width)x\(preset.height):r=\(preset.fps)",
                    "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "0.25",
                    "-c:v", encoder.rawValue, "-pix_fmt", encoder == .softwareX264 ? "yuv420p" : "nv12",
                    "-c:a", "aac", "-f", "flv", "-flvflags", "no_duration_filesize", "pipe:1"]
        try MediaCommand.run(binary, args, timeout: 12)
    }
}

extension StreamViewModel {
    var preflight: [PreflightCheck] {
        var rows: [PreflightCheck] = []
        if let issue = captureSetupIssue { rows.append(.init("Capture", .blocked, issue)) }
        else { rows.append(.init("Capture", .pass, activeSourceSummary)) }
        if sourceMode == .screenWithCameraPiP && (!captured.hasCameraFrame || captured.cameraID != selectedCameraID) {
            rows.append(.init("Camera", .caution, "The screen is ready but the camera overlay has no frame."))
        }
        if masterMuted || masterVolume == 0 {
            rows.append(.init("Mixer", .caution, "Master output is silent."))
        } else {
            if micAudioEnabled && !micAudioMuted && (!hasMicPermission || selectedMicID == nil) {
                rows.append(.init("Microphone", .caution, "Check permission and select an input device."))
            }
            let desktop = systemAudioEnabled && sourceMode.usesScreen && !systemAudioMuted && systemAudioVolume > 0
            let mic = micAudioEnabled && hasMicPermission && selectedMicID != nil && !micAudioMuted && micAudioVolume > 0
            rows.append(.init("Mixer", desktop || mic ? .pass : .caution,
                              desktop || mic ? "Check the meters for the expected audio." : "All available sources are muted or disabled."))
        }
        if let issue = StreamDestinationConfig.setupIssue(in: destinations) {
            rows.append(.init("Destinations", .blocked, issue))
        }
        for dest in readyDestinations {
            do {
                _ = try PublishingEndpoint(dest)
                rows.append(.init(dest.platform.displayName, dest.isEncryptedIngestURL ? .pass : .caution,
                                  dest.isEncryptedIngestURL ? "RTMPS address and key configured." : "Unencrypted RTMP. Prefer RTMPS where available."))
            } catch {
                rows.append(.init(dest.platform.displayName, .blocked, error.localizedDescription))
            }
        }
        for note in publishingProfile.warnings {
            rows.append(.init(note.platform.displayName + " output", .caution, note.message))
        }
        if !readyDestinations.isEmpty {
            let kbps = (publishingProfile.videoKbps + publishingProfile.audioKbps) * readyDestinations.count
            rows.append(.init("Upload", .pass, String(format: "%.1f Mbps total media rate. Allow headroom for overhead and fluctuations.", Double(kbps) / 1000)))
        }
        rows.append(.init("FFmpeg", detectedFFmpegPath == nil ? .blocked : .pass, detectedFFmpegPath ?? "Install or locate FFmpeg in Output."))
        return rows
    }
}
