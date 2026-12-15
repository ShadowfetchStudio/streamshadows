import Foundation

/// Streaming Matroska framing. Capture timestamps survive dropped input frames; FFmpeg
/// can repeat the last picture and insert silence without accumulating A/V drift.
enum TimestampedCapture {
    private static func appendNumber(_ value: UInt64, to out: inout [UInt8]) {
        let count = max(1, (64 - value.leadingZeroBitCount + 7) / 8)
        for shift in stride(from: (count - 1) * 8, through: 0, by: -8) {
            out.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    private static func appendVint(_ value: Int, to out: inout [UInt8]) {
        var width = 1
        while value >= (1 << (7 * width)) - 1 { width += 1 }
        appendNumber(UInt64(value) | (1 << (7 * width)), to: &out)
    }

    private static func number(_ value: UInt64) -> [UInt8] {
        var out: [UInt8] = []
        appendNumber(value, to: &out)
        return out
    }

    private static func element(_ id: UInt64, _ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 8)
        appendNumber(id, to: &out)
        appendVint(bytes.count, to: &out)
        out.append(contentsOf: bytes)
        return out
    }

    private static func containerHeader(width: Int, height: Int, fps: Int, codecID: String, codecPrivate: [UInt8], separateAudio: Bool = false) -> Data {
        let ebml = element(0x4286, [1]) + element(0x42F7, [1]) + element(0x42F2, [4])
            + element(0x42F3, [8]) + element(0x4282, Array("matroska".utf8))
            + element(0x4287, [4]) + element(0x4285, [2])
        let app = Array("StreamShadows".utf8)
        let info = element(0x2AD7B1, number(1_000_000)) + element(0x4D80, app) + element(0x5741, app)
        let dimensions = element(0xB0, number(UInt64(width))) + element(0xBA, number(UInt64(height)))
        let video = element(0xD7, [1]) + element(0x73C5, [1]) + element(0x83, [1])
            + element(0x86, Array(codecID.utf8)) + element(0x63A2, codecPrivate)
            + element(0x23E383, number(1_000_000_000 / UInt64(max(1, fps)))) + element(0xE0, dimensions)
        let frequency = withUnsafeBytes(of: Double(48_000).bitPattern.bigEndian) { Array($0) }
        var tracks = element(0xAE, video)
        for index: UInt8 in 2...(separateAudio ? 4 : 2) {
            let audio = element(0xD7, [index]) + element(0x73C5, [index]) + element(0x83, [2])
            + element(0x86, Array("A_PCM/INT/LIT".utf8))
            + element(0xE1, element(0xB5, frequency) + element(0x9F, [2]) + element(0x6264, [16]))
            tracks += element(0xAE, audio)
        }
        var result = element(0x1A45DFA3, ebml)
        result += number(0x18538067) + [0x01, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]
        result += element(0x1549A966, info) + element(0x1654AE6B, tracks)
        return Data(result)
    }

    static func header(preset: VideoQualityPreset, separateAudio: Bool = false) -> Data {
        func little(_ value: Int32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        let bitmap = little(40) + little(Int32(preset.width)) + little(-Int32(preset.height))
            + [1, 0, 32, 0] + little(0) + little(Int32(preset.width * preset.height * 4))
            + [UInt8](repeating: 0, count: 16)
        return containerHeader(width: preset.width, height: preset.height, fps: preset.fps,
                               codecID: "V_MS/VFW/FOURCC", codecPrivate: bitmap, separateAudio: separateAudio)
    }

    /// NV12 is a top-down Y plane followed by interleaved UV, identified by its FourCC.
    static func nv12Header(width: Int, height: Int, fps: Int) -> Data {
        func little(_ value: Int32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        let bitmap = little(40) + little(Int32(width)) + little(Int32(height))
            + [1, 0, 12, 0] + Array("NV12".utf8) + little(Int32(width * height * 3 / 2))
            + [UInt8](repeating: 0, count: 16)
        return containerHeader(width: width, height: height, fps: fps, codecID: "V_MS/VFW/FOURCC", codecPrivate: bitmap)
    }

    static func encodedH264Header(width: Int, height: Int, fps: Int, avcC: Data) -> Data {
        containerHeader(width: width, height: height, fps: fps, codecID: "V_MPEG4/ISO/AVC", codecPrivate: Array(avcC))
    }

    static func packetPrefix(video: Bool, milliseconds: UInt64, bytes: Int, keyframe: Bool = true, audioIndex: UInt8 = 0) -> Data {
        let tsLen = max(1, (64 - milliseconds.leadingZeroBitCount + 7) / 8)
        let blockPayloadLen = bytes + 4
        var blockVintLen = 1
        while blockPayloadLen >= (1 << (7 * blockVintLen)) - 1 { blockVintLen += 1 }
        let clusterContentLen = (2 + tsLen) + (1 + blockVintLen + blockPayloadLen)
        var clusterVintLen = 1
        while clusterContentLen >= (1 << (7 * clusterVintLen)) - 1 { clusterVintLen += 1 }

        let totalPrefixLen = 4 + clusterVintLen + 2 + tsLen + 1 + blockVintLen + 4
        var data = Data(count: totalPrefixLen)
        data.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var i = 0
            // Cluster ID 0x1F43B675
            ptr[i] = 0x1F; ptr[i + 1] = 0x43; ptr[i + 2] = 0xB6; ptr[i + 3] = 0x75; i += 4
            let cVint = UInt64(clusterContentLen) | (1 << (7 * clusterVintLen))
            for s in stride(from: (clusterVintLen - 1) * 8, through: 0, by: -8) {
                ptr[i] = UInt8(truncatingIfNeeded: cVint >> s); i += 1
            }
            // Timestamp element 0xE7
            ptr[i] = 0xE7; ptr[i + 1] = UInt8(0x80 | tsLen); i += 2
            for s in stride(from: (tsLen - 1) * 8, through: 0, by: -8) {
                ptr[i] = UInt8(truncatingIfNeeded: milliseconds >> s); i += 1
            }
            // SimpleBlock 0xA3
            ptr[i] = 0xA3; i += 1
            let bVint = UInt64(blockPayloadLen) | (1 << (7 * blockVintLen))
            for s in stride(from: (blockVintLen - 1) * 8, through: 0, by: -8) {
                ptr[i] = UInt8(truncatingIfNeeded: bVint >> s); i += 1
            }
            ptr[i] = video ? 0x81 : 0x82 + audioIndex
            ptr[i + 1] = 0
            ptr[i + 2] = 0
            ptr[i + 3] = (!video || keyframe) ? 0x80 : 0x00
        }
        return data
    }
}
