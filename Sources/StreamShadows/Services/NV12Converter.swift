import Foundation
import Accelerate

/// SIMD-accelerated BGRA8888 → NV12 (420Yp8_CbCr8, BT.709) converter using Apple Accelerate/vImage.
/// Cuts live pipe bandwidth by 62.5% (1.5 Bpp vs 4 Bpp) and feeds NV12 directly to VideoToolbox.
final class NV12Converter {
    let width: Int
    let height: Int
    let nv12ByteCount: Int
    private var conversionInfo = vImage_ARGBToYpCbCr()
    private var outputBuffer: UnsafeMutableRawPointer
    private let permuteMap: [UInt8] = [3, 2, 1, 0] // BGRA → ARGB in-register

    init?(width: Int, height: Int) {
        guard width > 0, height > 0, width.isMultiple(of: 2), height.isMultiple(of: 2) else { return nil }
        self.width = width
        self.height = height
        self.nv12ByteCount = width * height * 3 / 2

        var pixelRange = vImage_YpCbCrPixelRange(
            Yp_bias: 16,
            CbCr_bias: 128,
            YpRangeMax: 235,
            CbCrRangeMax: 240,
            YpMax: 235,
            YpMin: 16,
            CbCrMax: 240,
            CbCrMin: 16
        )
        var matrix = vImage_ARGBToYpCbCrMatrix(
            R_Yp: 0.2126,
            G_Yp: 0.7152,
            B_Yp: 0.0722,
            R_Cb: -0.1146,
            G_Cb: -0.3854,
            B_Cb_R_Cr: 0.5,
            G_Cr: -0.4542,
            B_Cr: -0.0458
        )
        let err = vImageConvert_ARGBToYpCbCr_GenerateConversion(
            &matrix,
            &pixelRange,
            &conversionInfo,
            kvImageARGB8888,
            kvImage420Yp8_CbCr8,
            vImage_Flags(kvImageNoFlags)
        )
        guard err == kvImageNoError else { return nil }
        self.outputBuffer = UnsafeMutableRawPointer.allocate(byteCount: nv12ByteCount, alignment: 64)
    }

    deinit {
        outputBuffer.deallocate()
    }

    /// Converts a tightly-packed top-down BGRA frame into NV12 inside the reusable output buffer.
    func convertBGRA(_ bgraBase: UnsafeRawPointer, byteCount: Int) -> UnsafeRawPointer? {
        guard byteCount >= width * height * 4 else { return nil }

        var src = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: bgraBase),
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width * 4
        )
        var dstYp = vImage_Buffer(
            data: outputBuffer,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: width
        )
        var dstCbCr = vImage_Buffer(
            data: outputBuffer.advanced(by: width * height),
            height: vImagePixelCount(height / 2),
            width: vImagePixelCount(width / 2),
            rowBytes: width
        )

        let err = permuteMap.withUnsafeBufferPointer { mapPtr in
            vImageConvert_ARGB8888To420Yp8_CbCr8(
                &src,
                &dstYp,
                &dstCbCr,
                &conversionInfo,
                mapPtr.baseAddress,
                vImage_Flags(kvImageNoFlags)
            )
        }
        guard err == kvImageNoError else { return nil }
        return UnsafeRawPointer(outputBuffer)
    }
}
