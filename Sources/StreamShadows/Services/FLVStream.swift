import Foundation

/// FFmpeg emits classic FLV with H.264 and AAC. Keep whole tags (including
/// PreviousTagSize) so slow outputs can resume at an independently decodable IDR.
struct FLVPacket: Sendable {
    let data: Data
    var type: UInt8 { data[0] }
    var timestamp: UInt32 {
        (UInt32(data[7]) << 24) | (UInt32(data[4]) << 16) | (UInt32(data[5]) << 8) | UInt32(data[6])
    }
    var isConfiguration: Bool { type == 18 || ((type == 8 || type == 9) && data[12] == 0) }
    var isKeyframe: Bool { type == 9 && data[11] >> 4 == 1 && data[12] == 1 }

    func rebased(to start: UInt32) -> Data {
        guard start != 0 else { return data }
        // Relative timestamps can cross the 32-bit FLV millisecond rollover.
        // Clamp an audio packet just before the first keyframe to zero.
        let elapsed = timestamp &- start
        let ms = timestamp >= start || elapsed <= UInt32(Int32.max) ? elapsed : 0
        var result = data
        result[4] = UInt8(truncatingIfNeeded: ms >> 16)
        result[5] = UInt8(truncatingIfNeeded: ms >> 8)
        result[6] = UInt8(truncatingIfNeeded: ms)
        result[7] = UInt8(truncatingIfNeeded: ms >> 24)
        return result
    }
}

/// Each reconnect or saved replay starts at a video keyframe. Audio can
/// arrive after that keyframe even when it was captured earlier. Discard
/// preroll instead of collapsing multiple AAC packets onto timestamp zero.
struct FLVSegment {
    let start: UInt32
    private var hasAudio = false

    init(start: UInt32) { self.start = start }

    mutating func media(_ packet: FLVPacket) -> Data? {
        if packet.type == 8 && !hasAudio {
            // Compare only at startup so a long broadcast can cross the
            // 32-bit FLV rollover without mistaking new audio for preroll.
            guard Int32(bitPattern: packet.timestamp &- start) >= 0 else { return nil }
            hasAudio = true
        }
        return packet.rebased(to: start)
    }
}

struct FLVParser {
    private var pending = Data()
    private var header = Data()
    private var configuration: [UInt8: Data] = [:]
    private var preamble = Data()

    mutating func feed(_ bytes: Data, accept: (FLVPacket, Data) -> Void) throws {
        pending.append(bytes)
        var i = pending.startIndex
        if header.isEmpty {
            guard pending.count >= 13 else { return }
            guard pending.prefix(3) == Data("FLV".utf8), pending[i+8] == 9 else { throw CocoaError(.fileReadCorruptFile) }
            header = pending.subdata(in: i..<(i+13))
            i += 13
        }
        while pending.endIndex - i >= 15 {
            let size = Int(pending[i+1]) << 16 | Int(pending[i+2]) << 8 | Int(pending[i+3])
            guard size >= 2 else { throw CocoaError(.fileReadCorruptFile) }
            let end = i + size + 15
            guard pending.endIndex >= end else { break }
            let packet = FLVPacket(data: pending.subdata(in: i..<end))
            i = end
            if packet.isConfiguration {
                configuration[packet.type] = packet.rebased(to: packet.timestamp)
                preamble = [18, 9, 8].reduce(into: header) { data, type in
                    if let config = configuration[UInt8(type)] { data.append(config) }
                }
            } else {
                accept(packet, preamble)
            }
        }
        if i != pending.startIndex { pending.removeSubrange(pending.startIndex..<i) }
    }
}

/// Blocking reads run on a private queue. Reading continues during encoder
/// finalization so FFmpeg never waits for a full stdout pipe on shutdown.
final class FLVReader: @unchecked Sendable {
    private let group = DispatchGroup()

    init(process: Process, receive: @escaping @Sendable (FLVPacket, Data) -> Void) {
        let pipe = Pipe()
        process.standardOutput = pipe
        let input = pipe.fileHandleForReading
        DispatchQueue(label: "com.shadowfetch.streamshadows.flv", qos: .userInitiated).async(group: group) {
            var parser = FLVParser()
            defer { try? input.close() }
            do {
                // Read whatever the pipe has now. Waiting to fill a large
                // FileHandle request can outlast the RTMP peer's timeout on a quiet scene.
                var bytes = [UInt8](repeating: 0, count: 65536)
                while true {
                    let count = Darwin.read(input.fileDescriptor, &bytes, bytes.count)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { break }
                    try parser.feed(Data(bytes.prefix(count)), accept: receive)
                }
            } catch {
                // Closing the reader breaks the producer pipe and reports the error via its termination handler.
            }
        }
    }

    func finish() { _ = group.wait(timeout: .now() + 2) }
}
