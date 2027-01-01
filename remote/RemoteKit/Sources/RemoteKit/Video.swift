import AVFoundation
import VideoToolbox

public enum RemoteVideo {
    public static func sample(sps: Data, pps: Data, bytes: Data, timestamp: UInt64) -> CMSampleBuffer? {
        guard !sps.isEmpty, !pps.isEmpty, !bytes.isEmpty else { return nil }
        var format: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { s in pps.withUnsafeBytes { p in
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                parameterSetPointers: [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!],
                parameterSetSizes: [s.count, p.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        } }
        var block: CMBlockBuffer?
        guard status == 0, let format,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count,
                blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes.count,
                flags: 0, blockBufferOut: &block) == 0, let block,
              bytes.withUnsafeBytes({ raw in
                  CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                                dataLength: raw.count)
              }) == 0 else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(clamping: timestamp), timescale: 1_000_000_000), decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: [bytes.count],
            sampleBufferOut: &result) == 0, let result else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(result, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return result
    }
}

#if os(macOS)
import Accelerate
import IOSurface

/// One in-flight frame. Coalesce changes while encoding, never queue stale frames.
/// IOSurface belongs to the VM and may be reused before VideoToolbox finishes.
@MainActor public final class PhoneEncoder {
    private var session: VTCompressionSession?
    private var size = CGSize.zero
    private var busy = false
    private var newest: IOSurface?
    private var force = true
    public var output: (RemotePacket) -> Void = { _ in }
    public var failed: (String) -> Void = { _ in }
    public init() {}
    public func submit(_ surface: IOSurface, keyframe: Bool = false) {
        if keyframe { force = true }
        if busy { newest = surface; return }
        let width = surface.width, height = surface.height
        let dimensions = CGSize(width: width, height: height)
        if dimensions != size || session == nil {
            if let session { VTCompressionSessionInvalidate(session) }
            session = nil
            let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
            let create = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: attributes,
                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            guard let session, create == 0 else { failed("Could not start the H.264 encoder (\(create))"); return }
            VTSessionSetProperties(session, propertyDictionary: [
                kVTCompressionPropertyKey_RealTime: true,
                kVTCompressionPropertyKey_AllowFrameReordering: false,
                kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
                kVTCompressionPropertyKey_MaxKeyFrameInterval: 90,
                kVTCompressionPropertyKey_AverageBitRate: min(24_000_000, max(3_000_000, width * height * 5))
            ] as CFDictionary)
            VTCompressionSessionPrepareToEncodeFrames(session)
            size = dimensions
            force = true
        }
        guard let session, let pool = VTCompressionSessionGetPixelBufferPool(session) else {
            return failed("No video buffer pool")
        }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == 0, let buffer else { return }
        surface.lock(options: .readOnly, seed: nil)
        CVPixelBufferLockBaseAddress(buffer, [])
        var src = vImage_Buffer(data: surface.baseAddress, height: UInt(height), width: UInt(width), rowBytes: surface.bytesPerRow)
        var dst = vImage_Buffer(data: CVPixelBufferGetBaseAddress(buffer), height: UInt(height), width: UInt(width),
                                rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        if surface.pixelFormat == 0x52474241 {
            vImagePermuteChannels_ARGB8888(&src, &dst, [2,1,0,3], 0)
        } else {
            vImageCopyBuffer(&src, &dst, 4, 0)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        surface.unlock(options: .readOnly, seed: nil)
        let now = DispatchTime.now().uptimeNanoseconds
        let options: CFDictionary? = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        force = false
        busy = true
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer,
            presentationTimeStamp: CMTime(value: Int64(now), timescale: 1_000_000_000),
            duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [weak self] _, _, sample in
                let packet = sample.flatMap { Self.packet($0, at: now) }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    busy = false
                    if let packet { output(packet) } else { force = true }
                    if let next = newest { newest = nil; submit(next) }
                }
            }
        if status != 0 { busy = false; force = true; failed("Video encoder error \(status)") }
    }

    private nonisolated static func packet(_ sample: CMSampleBuffer, at time: UInt64) -> RemotePacket? {
        guard let format = sample.formatDescription, let block = sample.dataBuffer else { return nil }
        func parameter(_ index: Int) -> Data? {
            var bytes: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                parameterSetPointerOut: &bytes, parameterSetSizeOut: &size, parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil) == 0, let bytes else { return nil }
            return Data(bytes: bytes, count: size)
        }
        guard let sps = parameter(0), let pps = parameter(1) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        var bytes = Data(count: length)
        guard length > 0, bytes.withUnsafeMutableBytes({ raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }) == 0 else { return nil }
        return .video(sps, pps, bytes, time)
    }
}
#endif
