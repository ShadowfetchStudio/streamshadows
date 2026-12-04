import Foundation

/// Streaming Matroska framing. Capture timestamps survive dropped input frames; FFmpeg
/// can repeat the last picture and insert silence without accumulating A/V drift.
enum TimestampedCapture {
    private static func number(_ value: UInt64) -> [UInt8] {
        let count = max(1, (64 - value.leadingZeroBitCount + 7) / 8)
        return (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    private static func size(_ count: Int) -> [UInt8] {
        var width = 1
        while count >= (1 << (7 * width)) - 1 { width += 1 }
        return number(UInt64(count) | (1 << (7 * width)))
    }

    private static func element(_ id: UInt64, _ bytes: [UInt8]) -> [UInt8] {
        number(id) + size(bytes.count) + bytes
    }

    static func header(preset: VideoQualityPreset) -> Data {
        let ebml = element(0x4286, [1]) + element(0x42F7, [1]) + element(0x42F2, [4])
            + element(0x42F3, [8]) + element(0x4282, Array("matroska".utf8))
            + element(0x4287, [4]) + element(0x4285, [2])
        let app = Array("StreamShadows".utf8)
        let info = element(0x2AD7B1, number(1_000_000)) + element(0x4D80, app) + element(0x5741, app)

        // BITMAPINFOHEADER, little-endian BI_RGB with negative height for top-down BGRA.
        func little(_ value: Int32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        var bitmap = little(40)
        bitmap += little(Int32(preset.width))
        bitmap += little(-Int32(preset.height))
        bitmap += [1, 0, 32, 0] // One plane, 32 bits per pixel.
        bitmap += little(0)
        bitmap += little(Int32(preset.width * preset.height * 4))
        bitmap += [UInt8](repeating: 0, count: 16)
        let dimensions = element(0xB0, number(UInt64(preset.width))) + element(0xBA, number(UInt64(preset.height)))
        var video = element(0xD7, [1]) + element(0x73C5, [1]) + element(0x83, [1])
        video += element(0x86, Array("V_MS/VFW/FOURCC".utf8)) + element(0x63A2, bitmap)
        video += element(0x23E383, number(1_000_000_000 / UInt64(preset.fps))) + element(0xE0, dimensions)

        let frequency = withUnsafeBytes(of: Double(48_000).bitPattern.bigEndian) { Array($0) }
        let format = element(0xB5, frequency) + element(0x9F, [2]) + element(0x6264, [16])
        var audio = element(0xD7, [2]) + element(0x73C5, [2]) + element(0x83, [2])
        audio += element(0x86, Array("A_PCM/INT/LIT".utf8)) + element(0xE1, format)
        var result = element(0x1A45DFA3, ebml)
        result += number(0x18538067) + [0x01] + Array(repeating: 0xff, count: 7) // unknown segment length
        result += element(0x1549A966, info) + element(0x1654AE6B, element(0xAE, video) + element(0xAE, audio))
        return Data(result)
    }

    static func encodedH264Header(width: Int, height: Int, fps: Int, avcC: Data) -> Data {
        let ebml = element(0x4286, [1]) + element(0x42F7, [1]) + element(0x42F2, [4])
            + element(0x42F3, [8]) + element(0x4282, Array("matroska".utf8))
            + element(0x4287, [4]) + element(0x4285, [2])
        let app = Array("StreamShadows".utf8)
        let info = element(0x2AD7B1, number(1_000_000)) + element(0x4D80, app) + element(0x5741, app)

        let dimensions = element(0xB0, number(UInt64(width))) + element(0xBA, number(UInt64(height)))
        var video = element(0xD7, [1]) + element(0x73C5, [1]) + element(0x83, [1])
        video += element(0x86, Array("V_MPEG4/ISO/AVC".utf8)) + element(0x63A2, Array(avcC))
        video += element(0x23E383, number(1_000_000_000 / UInt64(max(1, fps)))) + element(0xE0, dimensions)

        let frequency = withUnsafeBytes(of: Double(48_000).bitPattern.bigEndian) { Array($0) }
        let format = element(0xB5, frequency) + element(0x9F, [2]) + element(0x6264, [16])
        var audio = element(0xD7, [2]) + element(0x73C5, [2]) + element(0x83, [2])
        audio += element(0x86, Array("A_PCM/INT/LIT".utf8)) + element(0xE1, format)

        var result = element(0x1A45DFA3, ebml)
        result += number(0x18538067) + [0x01] + Array(repeating: 0xff, count: 7) // unknown segment length
        result += element(0x1549A966, info) + element(0x1654AE6B, element(0xAE, video) + element(0xAE, audio))
        return Data(result)
    }

    static func packetPrefix(video: Bool, milliseconds: UInt64, bytes: Int, keyframe: Bool = true) -> Data {
        let timestamp = element(0xE7, number(milliseconds))
        let flags: UInt8 = (!video || keyframe) ? 0x80 : 0x00
        let block = [UInt8(0xA3)] + size(bytes + 4) + [video ? 0x81 : 0x82, 0, 0, flags]
        return Data(number(0x1F43B675) + size(timestamp.count + block.count + bytes) + timestamp + block)
    }
}
