import Foundation
import os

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
        // Use the real hardware or software publisher, with only its local FLV
        // output. No source, key, account or remote address reaches the encoder.
        let publisher = RTMPStreamer()
        let packets = OSAllocatedUnfairLock(initialState: (video: false, audio: false, exit: Int32?.none))
        publisher.onTerminated = { code, _ in packets.withLock { $0.exit = code } }
        try publisher.startReplay(preset: preset, encoder: encoder, customFFmpegPath: binary) { packet, header in
            guard !header.isEmpty else { return }
            packets.withLock {
                if packet.isKeyframe && packet.data[11] & 0xf == 7 { $0.video = true }
                if packet.type == 8 && packet.data[11] >> 4 == 10 && packet.data[12] == 1 { $0.audio = true }
            }
        }

        // One immutable synthetic picture can be handed to the encoder repeatedly.
        // Keep our original pool reference until both tracks have drained.
        let pool = FrameBufferPool()
        let frame = pool.acquire(byteCount: preset.width * preset.height * 4)
        defer { frame.recycle() }
        memset(frame.pointer, 0x40, frame.byteCount)
        let silence = Data(count: 960 * 2 * 2)
        let deadline = DispatchTime.now() + 4
        while DispatchTime.now() < deadline && !packets.withLock({ $0.exit != nil || ($0.video && $0.audio) }) {
            frame.retain()
            publisher.writeVideoFrame(frame)
            publisher.writeAudioFrame(silence)
            Thread.sleep(forTimeInterval: 0.02)
        }
        publisher.stopAndWait(timeout: 3)
        guard packets.withLock({ $0.video && $0.audio && $0.exit == 0 }) else {
            throw RTMPStreamerError.invalidConfiguration("The encoder did not produce a complete H.264 and AAC test stream.")
        }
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
                let endpoint = try PublishingEndpoint(dest)
                rows.append(.init(dest.platform.displayName, dest.isEncryptedIngestURL ? .pass : .caution,
                                  dest.isEncryptedIngestURL ? "RTMPS address and key configured." : "Unencrypted RTMP. Prefer RTMPS where available."))
                if endpoint.usesLogin {
                    rows.append(.init(dest.platform.displayName + " login", .caution,
                                      "This server has a login in its address. That login is visible in FFmpeg process arguments. Prefer a server that uses a separate stream key."))
                }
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
