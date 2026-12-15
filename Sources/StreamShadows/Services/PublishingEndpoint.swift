import Foundation

/// FFmpeg's file preset accepts protocol AVOptions. Give it the read end of an
/// anonymous pipe in the otherwise unused stdout slot. No named credential file,
/// environment variable or stream key in the process argument list.
struct PublishingEndpoint: Sendable {
    let target: String
    private let preset: Data

    init(_ destination: StreamDestinationConfig) throws {
        let base = destination.ingestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = destination.streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard destination.fullRTMPURL != nil, var parts = URLComponents(string: base) else {
            throw RTMPStreamerError.noValidDestinations
        }
        let app = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
        parts.query = nil
        parts.fragment = nil
        parts.path = "/live/stream"
        guard let endpoint = parts.string else { throw RTMPStreamerError.noValidDestinations }
        target = endpoint
        var options = ["rtmp_playpath=" + key]
        if !app.isEmpty {
            parts.user = nil
            parts.password = nil
            parts.path = ""
            options += ["rtmp_app=" + app + query, "rtmp_tcurl=" + (parts.string ?? "") + "/" + app + query]
        }
        // ffpreset is line-based and has a fixed line buffer. Reject oversized
        // settings instead of accidentally sending truncated credentials.
        guard options.allSatisfy({ $0.utf8.count < 990 && !$0.contains(where: \.isNewline) }) else {
            throw RTMPStreamerError.invalidConfiguration("The RTMP key or server address is too long for the protected FFmpeg preset.")
        }
        preset = Data((options.joined(separator: "\n") + "\n").utf8)
    }

    func configure(_ process: Process, arguments: [String]) throws {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: preset)
        try pipe.fileHandleForWriting.close()
        process.standardOutput = pipe.fileHandleForReading
        process.arguments = Array(arguments.dropLast()) + ["-fpre", "/dev/fd/1", target]
    }
}
