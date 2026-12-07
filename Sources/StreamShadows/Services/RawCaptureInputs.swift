import Foundation

enum RawCaptureInputs {
    /// For callers supplying separate raw FIFOs, open both known formats before reading their packets.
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

    /// The header declares the video codec and PCM format, allowing FFmpeg to start without a probing delay.
    static func matroskaArguments(path: String = "pipe:0") -> [String] {
        return [
            "-fflags", "+nobuffer+flush_packets",
            "-flags", "low_delay",
            "-f", "matroska",
            "-nofind_stream_info",
            "-i", path
        ]
    }
}
