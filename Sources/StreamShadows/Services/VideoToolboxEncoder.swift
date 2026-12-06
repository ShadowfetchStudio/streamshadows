import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Native Apple Silicon H.264 hardware encoder built directly on VideoToolbox (`VTCompressionSession`).
///
/// Emits framed FLV/AVCC video tags with exact relative capture timestamps starting at 0 ms so FFmpeg
/// can remux with `-c:v copy` immediately on every frame boundary (zero H.264 Annex-B parser delay,
/// zero rawvideo pipe overhead, and true hardware CBR on Apple Silicon).
final class VideoToolboxEncoder: @unchecked Sendable {
    struct EncodedPacket: Sendable {
        let avccHeader: Data?
        let payload: Data
        let timestampMs: UInt64
        let isKeyframe: Bool
        let encodeLatencyMs: Double
        /// Uptime when the source frame was captured.
        let captureNs: UInt64
    }

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private let width: Int
    private let height: Int
    private let fps: Int
    private var bitrateKbps: Int
    private let keyframeIntervalSeconds: Int
    private let latencyMode: StreamLatencyMode
    private var streamStartNs: UInt64 = 0
    private var lastTimestampMs: UInt32 = 0
    private var hasSentHeader = false
    private var frameIndex: Int64 = 0
    private var isInvalidated = false
    private var forceNextKeyframe = false
    private let onPacket: @Sendable (EncodedPacket) -> Void

    init?(
        width: Int,
        height: Int,
        fps: Int,
        bitrateKbps: Int,
        keyframeIntervalSeconds: Int = 1,
        latencyMode: StreamLatencyMode = .ultraLow,
        originNs: UInt64 = 0,
        onPacket: @escaping @Sendable (EncodedPacket) -> Void
    ) {
        guard width > 0, height > 0, fps > 0, bitrateKbps > 0 else { return nil }
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.keyframeIntervalSeconds = max(1, keyframeIntervalSeconds)
        self.latencyMode = latencyMode
        self.streamStartNs = originNs
        self.onPacket = onPacket
        guard let session = makeSession(bitrateKbps: bitrateKbps) else { return nil }
        self.session = session
    }

    var currentBitrateKbps: Int { lock.withLock { bitrateKbps } }

    private func makeSession(bitrateKbps: Int) -> VTCompressionSession? {
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue as Any
        ]
        let sourceAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height
        ]

        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: sourceAttrs as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: Self.outputCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &created
        )
        guard status == noErr, let session = created else { return nil }
        configureSession(session, bitrateKbps: bitrateKbps)
        guard VTCompressionSessionPrepareToEncodeFrames(session) == noErr else {
            VTCompressionSessionInvalidate(session)
            return nil
        }
        return session
    }

    /// Forces the next submitted frame to be an IDR keyframe (used after the live queue drops stale video).
    func requestKeyframe() {
        lock.withLock { forceNextKeyframe = true }
    }

    /// Applies a new constant bitrate. VideoToolbox ignores CBR changes on a running session, so a new
    /// session replaces it and starts on a keyframe that carries its parameter sets in-band.
    /// Call from the queue that submits frames.
    @discardableResult
    func updateBitrate(_ kbps: Int) -> Bool {
        guard kbps > 0, kbps != currentBitrateKbps, let replacement = makeSession(bitrateKbps: kbps) else { return false }
        let previous: VTCompressionSession? = lock.withLock {
            guard !isInvalidated else { return replacement }
            let old = session
            session = replacement
            bitrateKbps = kbps
            forceNextKeyframe = true
            return old
        }
        if let previous {
            VTCompressionSessionCompleteFrames(previous, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(previous)
        }
        return previous !== replacement
    }

    deinit {
        invalidate()
    }

    private func configureSession(_ session: VTCompressionSession, bitrateKbps: Int) {
        let bitrateBps = bitrateKbps * 1000
        let gopFrames = max(1, fps * keyframeIntervalSeconds)

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        // The Apple silicon media engine encodes 1080p60 well inside real time at its quality setting, so
        // trading picture quality for speed only made the stream blurrier. RealTime above still bounds latency.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanFalse)
        // A fixed level keeps the parameter sets stable when congestion control replaces the session at a
        // different bitrate (auto level depends on bitrate). Level 4.2 allows 8,704 macroblocks per frame
        // (1080p) and 522,240 per second (1080p60); larger frames such as 1440p need 5.1.
        let macroblocks = ((width + 15) / 16) * ((height + 15) / 16)
        let needsLevel51 = macroblocks > 8_704 || macroblocks * fps > 522_240
        // High profile with CABAC in every latency mode. Frame reordering is off above, so High adds no
        // decode delay over Baseline, and CABAC plus 8x8 transforms give a much sharper picture per bit.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                             value: needsLevel51 ? kVTProfileLevel_H264_High_5_1 : kVTProfileLevel_H264_High_4_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: gopFrames))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: Double(keyframeIntervalSeconds)))

        // True CBR on Apple Silicon (macOS 13+). Avoids bitrate collapse on low-motion gameplay scenes.
        let cbrStatus = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ConstantBitRate, value: NSNumber(value: bitrateBps))
        if cbrStatus != noErr {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrateBps))
            let bytesPerSec = bitrateBps / 8
            let limits = [NSNumber(value: bytesPerSec), NSNumber(value: 1)] as CFArray
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
        }

        // Tag BT.709 colorimetry so YouTube/Twitch/browsers render accurate colors.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
    }

    /// Encodes a tightly packed top-down BGRA `PooledFrameBuffer` zero-copy.
    /// Retains the buffer for the duration of the encode and recycles it automatically when VideoToolbox releases it.
    func encode(buffer: PooledFrameBuffer, captureTimeNs: UInt64 = DispatchTime.now().uptimeNanoseconds, forceKeyframe: Bool = false) {
        let expectedBytes = width * height * 4
        guard buffer.byteCount >= expectedBytes else { return }

        let (activeSession, currentFrame, timestampMs, forced): (VTCompressionSession?, Int64, UInt32, Bool) = lock.withLock {
            guard !isInvalidated, let session else { return (nil, 0, 0, false) }
            if streamStartNs == 0 {
                streamStartNs = captureTimeNs
            }
            let elapsedMs = captureTimeNs >= streamStartNs
                ? UInt32(min(UInt64(UInt32.max), (captureTimeNs - streamStartNs) / 1_000_000))
                : lastTimestampMs
            let monotonicMs = max(elapsedMs, lastTimestampMs)
            lastTimestampMs = monotonicMs
            let idx = frameIndex
            frameIndex += 1
            let force = forceNextKeyframe
            forceNextKeyframe = false
            return (session, idx, monotonicMs, force)
        }
        guard let activeSession else { return }

        buffer.retain()
        let releaseRefCon = Unmanaged.passRetained(buffer).toOpaque()
        var pixelBuffer: CVPixelBuffer?
        let createStatus = CVPixelBufferCreateWithBytes(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            buffer.pointer,
            width * 4,
            { refCon, _ in
                guard let refCon else { return }
                let released = Unmanaged<PooledFrameBuffer>.fromOpaque(refCon).takeRetainedValue()
                released.recycle()
            },
            releaseRefCon,
            nil,
            &pixelBuffer
        )

        guard createStatus == kCVReturnSuccess, let pb = pixelBuffer else {
            let released = Unmanaged<PooledFrameBuffer>.fromOpaque(releaseRefCon).takeRetainedValue()
            released.recycle()
            return
        }

        let pts = CMTime(value: Int64(timestampMs), timescale: 1000)
        let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
        let properties: CFDictionary? = (forceKeyframe || forced || currentFrame == 0)
            ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue as Any] as CFDictionary)
            : nil

        let submitBox = SubmitContext(submitNs: captureTimeNs, timestampMs: timestampMs)
        let frameRefCon = Unmanaged.passRetained(submitBox).toOpaque()
        let encodeStatus = VTCompressionSessionEncodeFrame(
            activeSession,
            imageBuffer: pb,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: properties,
            sourceFrameRefcon: frameRefCon,
            infoFlagsOut: nil
        )
        if encodeStatus != noErr {
            Unmanaged<SubmitContext>.fromOpaque(frameRefCon).release()
        }
    }

    func flushAndInvalidate() {
        let activeSession: VTCompressionSession? = lock.withLock {
            guard !isInvalidated else { return nil }
            isInvalidated = true
            let s = session
            session = nil
            return s
        }
        if let activeSession {
            VTCompressionSessionCompleteFrames(activeSession, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(activeSession)
        }
    }

    func invalidate() {
        let activeSession: VTCompressionSession? = lock.withLock {
            guard !isInvalidated else { return nil }
            isInvalidated = true
            let s = session
            session = nil
            return s
        }
        if let activeSession {
            VTCompressionSessionInvalidate(activeSession)
        }
    }

    private final class SubmitContext {
        let submitNs: UInt64
        let timestampMs: UInt32
        init(submitNs: UInt64, timestampMs: UInt32) {
            self.submitNs = submitNs
            self.timestampMs = timestampMs
        }
    }

    private static let outputCallback: VTCompressionOutputCallback = { refCon, sourceFrameRefCon, status, _, sampleBuffer in
        let submitNs: UInt64
        let timestampMs: UInt32
        if let sourceFrameRefCon {
            let ctx = Unmanaged<SubmitContext>.fromOpaque(sourceFrameRefCon).takeRetainedValue()
            submitNs = ctx.submitNs
            timestampMs = ctx.timestampMs
        } else {
            submitNs = DispatchTime.now().uptimeNanoseconds
            timestampMs = 0
        }
        // Every SubmitContext is released above, including frames the session dropped or failed.

        guard status == noErr,
              let refCon,
              let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        let encoder = Unmanaged<VideoToolboxEncoder>.fromOpaque(refCon).takeUnretainedValue()
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let latencyMs = nowNs >= submitNs ? Double(nowNs - submitNs) / 1_000_000.0 : 0

        guard let packet = encoder.makeAVCCPacket(from: sampleBuffer, timestampMs: UInt64(timestampMs),
                                                  latencyMs: latencyMs, captureNs: submitNs) else {
            return
        }
        encoder.onPacket(packet)
    }

    private func makeAVCCPacket(from sampleBuffer: CMSampleBuffer, timestampMs: UInt64, latencyMs: Double, captureNs: UInt64) -> EncodedPacket? {
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }

        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr, let rawPtr = dataPointer, totalLength > 0 else {
            return nil
        }

        let needHeader: Bool = lock.withLock {
            if !hasSentHeader {
                guard isKeyframe else { return false }
                hasSentHeader = true
                return true
            }
            return false
        }

        var avccHeader: Data? = nil
        if needHeader {
            guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let record = Self.buildAVCDecoderConfigurationRecord(from: formatDesc) else {
                lock.withLock { hasSentHeader = false }
                return nil
            }
            avccHeader = record
        }

        var payload = Data()
        payload.reserveCapacity(totalLength + 64)
        // Repeat SPS/PPS in-band on every keyframe: a bitrate change starts a new session, and late
        // joiners or recovering ingest servers can decode from any keyframe.
        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            payload.append(Self.inBandParameterSets(from: formatDesc))
        }
        payload.append(UnsafeRawPointer(rawPtr).assumingMemoryBound(to: UInt8.self), count: totalLength)
        return EncodedPacket(
            avccHeader: avccHeader,
            payload: payload,
            timestampMs: timestampMs,
            isKeyframe: isKeyframe,
            encodeLatencyMs: latencyMs,
            captureNs: captureNs
        )
    }

    /// SPS and PPS as 4-byte length-prefixed NAL units, matching the AVCC sample format.
    static func inBandParameterSets(from formatDesc: CMFormatDescription) -> Data {
        var result = Data()
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc, parameterSetIndex: 0, parameterSetPointerOut: nil,
            parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        ) == noErr else { return result }
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ) == noErr, let pointer, size > 0 else { continue }
            let length = UInt32(size).bigEndian
            withUnsafeBytes(of: length) { result.append(contentsOf: $0) }
            result.append(pointer, count: size)
        }
        return result
    }

    private static func buildAVCDecoderConfigurationRecord(from formatDesc: CMFormatDescription) -> Data? {
        var spsPtr: UnsafePointer<UInt8>?
        var spsSize = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsSize = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr,
            parameterSetSizeOut: &spsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
        ) == noErr, let sps = spsPtr, spsSize >= 4,
              CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr,
            parameterSetSizeOut: &ppsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
        ) == noErr, let pps = ppsPtr, ppsSize > 0 else {
            return nil
        }

        var record = Data(capacity: 11 + spsSize + ppsSize)
        record.append(contentsOf: [
            0x01,       // configurationVersion
            sps[1],     // AVCProfileIndication
            sps[2],     // profile_compatibility
            sps[3],     // AVCLevelIndication
            0xFF,       // 4-byte NAL length size (lengthSizeMinusOne = 3)
            0xE1,       // numOfSequenceParameterSets = 1
            UInt8((spsSize >> 8) & 0xFF),
            UInt8(spsSize & 0xFF)
        ])
        record.append(sps, count: spsSize)
        record.append(contentsOf: [
            0x01,       // numOfPictureParameterSets = 1
            UInt8((ppsSize >> 8) & 0xFF),
            UInt8(ppsSize & 0xFF)
        ])
        record.append(pps, count: ppsSize)
        return record
    }
}
