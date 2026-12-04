import Foundation

/// Both writers wait for both readers. The input formats are explicit, so probing
/// the first FIFO for packets before opening the second would deadlock startup.
enum RawCaptureInputs {
    static func arguments(
        video: String,
        audio: String,
        preset: VideoQualityPreset,
        fps: Int,
        pixelFormat: String = "nv12",
        latencyMode: StreamLatencyMode = .ultraLow
    ) -> [String] {
        return [
            "-fflags", "+nobuffer+flush_packets",
            "-flags", "low_delay",
            "-thread_queue_size", "\(latencyMode.videoThreadQueueSize)",
            "-f", "rawvideo", "-pixel_format", pixelFormat,
            "-video_size", "\(preset.width)x\(preset.height)", "-framerate", "\(fps)",
            "-nofind_stream_info", "-i", video,
            "-fflags", "+nobuffer",
            "-thread_queue_size", "\(latencyMode.audioThreadQueueSize)",
            "-f", "s16le", "-ar", "48000", "-ac", "2",
            "-nofind_stream_info", "-i", audio
        ]
    }

    /// Zero-probe single-pipe Matroska input for native Apple Silicon VideoToolbox H.264 + 48 kHz stereo PCM.
    /// CodecPrivate (`avcC`) is declared in the Matroska header, so `-nofind_stream_info` starts muxing
    /// on frame 1 with 0 ms probe delay and 0 ms parser boundary delay.
    static func preEncodedMatroskaArguments() -> [String] {
        return [
            "-fflags", "+nobuffer+flush_packets",
            "-flags", "low_delay",
            "-f", "matroska",
            "-nofind_stream_info",
            "-i", "pipe:0"
        ]
    }
}
