import CoreGraphics
import CoreMedia
import Foundation
import VideoToolbox

/// Decodes the first IDR frame found in the head of a `.TS` file (about 256 KB is enough: GOP is 0.5 s).
public enum TSThumbnailer {
    public static func thumbnail(fromHead data: Data) throws -> CGImage {
        let demuxer = TSDemuxer()
        // No finish(): the head is cut off, so only access units that were seen to end are used.
        let unit = try demuxer.feed(data).compactMap { unit -> VideoAccessUnit? in
            if case .video(let v) = unit, v.isIDR, H264.parameterSets(in: v) != nil { return v }
            return nil
        }.first
        guard let unit, let sets = H264.parameterSets(in: unit) else { throw MediaError.noKeyframe }

        let format = try H264.formatDescription(for: sets)
        let sample = try H264.sampleBuffer(
            payload: H264.avccPayload(for: unit), format: format, pts: unit.pts, dts: unit.dts, duration: 3000, isSync: true)

        var decoder: VTDecompressionSession?
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
        var status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil, decompressionSessionOut: &decoder)
        guard status == noErr, let decoder else { throw MediaError.decode(status) }
        defer { VTDecompressionSessionInvalidate(decoder) }

        var image: CGImage?
        var failure: OSStatus = noErr
        status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { frameStatus, _, buffer, _, _ in
            guard frameStatus == noErr, let buffer else { failure = frameStatus; return }
            var cg: CGImage?
            let s = VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &cg)
            if s == noErr { image = cg } else { failure = s }
        }
        guard status == noErr else { throw MediaError.decode(status) }
        status = VTDecompressionSessionWaitForAsynchronousFrames(decoder)
        guard status == noErr else { throw MediaError.decode(status) }
        guard let image else { throw MediaError.decode(failure) }
        return image
    }
}
