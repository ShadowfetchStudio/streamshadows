import Foundation

/// Only the app knows the destination and stream key. FFmpeg connects to an
/// ephemeral loopback port using byte-for-byte stand-ins for its AMF strings.
struct PublishingEndpoint: Sendable {
    let host: String
    let port: UInt16
    let encrypted: Bool
    let application: Field
    let tcURL: Field
    let key: Field
    private let login: String
    var usesLogin: Bool { !login.isEmpty }

    struct Field: Sendable {
        let bytes: Data
        let marker: String

        init(_ value: String, mask: Character) {
            bytes = Data(value.utf8)
            let placeholder = String(repeating: mask, count: bytes.count)
            marker = value == placeholder ? String(repeating: "_", count: bytes.count) : placeholder
        }
    }

    init(_ destination: StreamDestinationConfig) throws {
        let base = destination.ingestURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = destination.streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard destination.fullRTMPURL != nil, var url = URLComponents(string: base),
              let host = url.host, !host.isEmpty,
              let port = UInt16(exactly: url.port ?? (destination.isEncryptedIngestURL ? 443 : 1935)),
              port > 0 else { throw RTMPStreamerError.noValidDestinations }
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port
        encrypted = destination.isEncryptedIngestURL

        // Custom servers can use a separate, explicit username/password challenge.
        // FFmpeg handles that challenge. Platform keys are never used here.
        login = url.percentEncodedUser.map { user in
            user + (url.percentEncodedPassword.map { ":" + $0 } ?? "") + "@"
        } ?? ""
        let path = url.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let app = (path.isEmpty ? "live" : path) + (url.percentEncodedQuery.map { "?" + $0 } ?? "")
        url.user = nil
        url.password = nil
        url.path = ""
        url.query = nil
        url.fragment = nil
        guard let server = url.string else { throw RTMPStreamerError.noValidDestinations }
        let target = server + "/" + app
        guard target.utf8.count < 1024, name.utf8.count < 4096 else {
            throw RTMPStreamerError.invalidConfiguration("The stream key or server address is too long for FFmpeg.")
        }
        application = Field(app, mask: "A")
        tcURL = Field(target, mask: "T")
        key = Field(name, mask: "K")
    }

    func localArguments(_ arguments: [String], port: UInt16) -> [String] {
        // TLS terminates in Network.framework at the remote host. The connection
        // between the app and its own child never leaves the loopback interface.
        var result = Array(arguments.dropLast())
        if let i = result.firstIndex(of: "-tls_verify") { result.removeSubrange(i...i + 1) }
        result += ["-rtmp_app", application.marker, "-rtmp_tcurl", tcURL.marker, "-rtmp_playpath", key.marker,
                   "rtmp://\(login)127.0.0.1:\(port)/live/stream"]
        return result
    }
}

/// Filter only outbound command records from our FFmpeg child. Replacing an
/// equal number of bytes preserves RTMP chunk boundaries and acknowledgements.
/// FFmpeg writes a complete message before starting the next one. No media or
/// server-provided bytes are searched for markers.
struct RTMPCommandFilter {
    enum Failure: Error { case invalidCommand, invalidChunk }
    private struct Header {
        var length: Int
        var type: UInt8
        var extended: Bool
    }

    private let endpoint: PublishingEndpoint
    private var headers: [Int: Header] = [:]
    private var chunkSize = 128
    private var pending = Data()
    private var passthrough = 1 + 1536 + 1536 // C0, C1 and C2
    private(set) var published = false

    init(_ endpoint: PublishingEndpoint) { self.endpoint = endpoint }

    mutating func feed(_ data: Data) throws -> Data {
        pending.append(data)
        var output = Data()
        while !pending.isEmpty {
            if passthrough > 0 {
                let count = min(pending.count, passthrough)
                output.append(pending.prefix(count))
                pending.removeFirst(count)
                passthrough -= count
                continue
            }
            let start = pending.startIndex
            let first = pending[start]
            let format = Int(first >> 6)
            let channel = Int(first & 63)
            // FFmpeg's RTMP client uses only the one-byte channel IDs 2–8.
            guard channel >= 2 else { throw Failure.invalidChunk }
            var head = [12, 8, 4, 1][format]
            guard pending.count >= head else { break }
            var info = headers[channel] ?? Header(length: 0, type: 0, extended: false)
            guard format == 0 || headers[channel] != nil else { throw Failure.invalidChunk }
            if format < 3 { info.extended = Self.u24(pending, start + 1) == 0xFFFFFF }
            if format < 2 {
                info.length = Self.u24(pending, start + 4)
                info.type = pending[start + 7]
            }
            if info.extended { head += 4 }
            let continuation = info.extended ? 5 : 1
            let length = head + info.length + max(info.length - 1, 0) / chunkSize * continuation
            headers[channel] = info
            if info.type != 1 && info.type != 20 {
                // Refuse media if FFmpeg changes its publish handshake.
                if (info.type == 8 || info.type == 9 || info.type == 18) && !published { throw Failure.invalidCommand }
                passthrough = length
                continue
            }
            guard info.length > 0, info.length <= 65536 else { throw Failure.invalidChunk }
            guard pending.count >= length else { break }

            var payload = Data()
            var ranges: [Range<Int>] = []
            var i = start + head
            while payload.count < info.length {
                let range = i..<(i + min(chunkSize, info.length - payload.count))
                payload.append(pending[range])
                ranges.append(range)
                i = range.upperBound
                if payload.count < info.length {
                    guard pending[i] == (0xC0 | UInt8(channel)) else { throw Failure.invalidChunk }
                    i += continuation
                }
            }
            if info.type == 1 {
                guard payload.count == 4, payload[0] == 0 else { throw Failure.invalidChunk }
                chunkSize = Self.u24(payload, 1)
                guard chunkSize >= 128 else { throw Failure.invalidChunk }
            } else {
                try rewrite(&payload)
                var offset = 0
                for range in ranges {
                    pending.replaceSubrange(range, with: payload[offset..<(offset + range.count)])
                    offset += range.count
                }
            }
            output.append(pending.prefix(length))
            pending.removeFirst(length)
        }
        return output
    }

    private static func u24(_ data: Data, _ i: Int) -> Int {
        Int(data[i]) << 16 | Int(data[i + 1]) << 8 | Int(data[i + 2])
    }

    private mutating func rewrite(_ data: inout Data) throws {
        guard data.count >= 3, data[0] == 2 else { throw Failure.invalidCommand }
        let end = 3 + Int(data[1]) * 256 + Int(data[2])
        guard end <= data.count else { throw Failure.invalidCommand }
        let command = String(decoding: data[3..<end], as: UTF8.self)
        switch command {
        case "connect":
            for (property, field) in [("app", endpoint.application), ("tcUrl", endpoint.tcURL)] {
                let prefix = Data([0, UInt8(property.utf8.count)]) + Data(property.utf8) + Data([2])
                guard let range = data.range(of: prefix) else { throw Failure.invalidCommand }
                try Self.replace(field, in: &data, lengthAt: range.upperBound, allowSuffix: true)
            }
        case "releaseStream", "FCPublish", "publish", "FCUnpublish":
            // The string after the transaction number and the null command object.
            guard end + 11 <= data.count, data[end] == 0, data[end + 9] == 5, data[end + 10] == 2
            else { throw Failure.invalidCommand }
            try Self.replace(endpoint.key, in: &data, lengthAt: end + 11, allowSuffix: false)
            if command == "publish" { published = true }
        default: break
        }
    }

    private static func replace(_ field: PublishingEndpoint.Field, in data: inout Data,
                                lengthAt i: Int, allowSuffix: Bool) throws {
        guard i + 2 <= data.count else { throw Failure.invalidCommand }
        let count = Int(data[i]) * 256 + Int(data[i + 1])
        let start = i + 2
        let end = start + field.bytes.count
        guard start + count <= data.count, allowSuffix ? count >= field.bytes.count : count == field.bytes.count,
              data[start..<end].elementsEqual(field.marker.utf8) else { throw Failure.invalidCommand }
        data.replaceSubrange(start..<end, with: field.bytes)
    }
}
