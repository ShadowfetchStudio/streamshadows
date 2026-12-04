import Foundation

/// Both writers wait for both readers. The input formats are explicit, so probing
/// the first FIFO for packets before opening the second would deadlock startup.
enum RawCaptureInputs {
    static func arguments(video: String, audio: String, preset: VideoQualityPreset, fps: Int, pixelFormat: String = "nv12") -> [String] {
        // Stamp video as FFmpeg reads the capture FIFO. A busy filter or encoder may
        // process these pictures much later, including after the user stops sending.
        return ["-thread_queue_size", "16", "-use_wallclock_as_timestamps", "1", "-f", "rawvideo", "-pixel_format", pixelFormat,
                "-video_size", "\(preset.width)x\(preset.height)", "-framerate", "\(fps)"]
            + ["-nofind_stream_info", "-i", video,
                "-thread_queue_size", "32", "-f", "matroska",
                "-nofind_stream_info", "-i", audio]
    }
}
