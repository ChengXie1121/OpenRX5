import CoreMedia
import Foundation

enum H264 {
    struct ParameterSets: Equatable {
        let sps: Data
        let pps: Data
    }

    static func nalType(_ nal: Data) -> UInt8 { nal[nal.startIndex] & 0x1F }

    static func parameterSets(in unit: VideoAccessUnit) -> ParameterSets? {
        guard let sps = unit.nalUnits.first(where: { nalType($0) == 7 }),
              let pps = unit.nalUnits.first(where: { nalType($0) == 8 }) else { return nil }
        return ParameterSets(sps: sps, pps: pps)
    }

    static func formatDescription(for sets: ParameterSets) throws -> CMVideoFormatDescription {
        var description: CMVideoFormatDescription?
        let status = sets.sps.withUnsafeBytes { sps in
            sets.pps.withUnsafeBytes { pps in
                let pointers = [sps.bindMemory(to: UInt8.self).baseAddress!, pps.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sets.sps.count, sets.pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
        }
        guard status == noErr, let description else { throw MediaError.formatDescription(status) }
        return description
    }

    /// AVCC payload: 4-byte big-endian length before each NAL. Parameter sets and access unit
    /// delimiters live in the format description / are not needed, so they are left out.
    static func avccPayload(for unit: VideoAccessUnit) -> Data {
        var out = Data()
        for nal in unit.nalUnits {
            switch nalType(nal) {
            case 7, 8, 9: continue
            default: break
            }
            var length = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
            out.append(nal)
        }
        return out
    }

    static func sampleBuffer(payload: Data, format: CMFormatDescription, pts: Int64, dts: Int64, duration: Int64, isSync: Bool) throws -> CMSampleBuffer {
        let sample = try makeSample(
            payload: payload, format: format,
            timing: CMSampleTimingInfo(
                duration: CMTime(value: duration, timescale: 90_000),
                presentationTimeStamp: CMTime(value: pts, timescale: 90_000),
                decodeTimeStamp: CMTime(value: dts, timescale: 90_000)))
        if !isSync,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

func makeSample(payload: Data, format: CMFormatDescription, timing: CMSampleTimingInfo) throws -> CMSampleBuffer {
    var block: CMBlockBuffer?
    var status = CMBlockBufferCreateWithMemoryBlock(
        allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: payload.count, blockAllocator: kCFAllocatorDefault,
        customBlockSource: nil, offsetToData: 0, dataLength: payload.count, flags: 0, blockBufferOut: &block)
    guard status == noErr, let block else { throw MediaError.sampleBuffer(status) }
    status = payload.withUnsafeBytes {
        CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: payload.count)
    }
    guard status == noErr else { throw MediaError.sampleBuffer(status) }

    var timing = timing
    var size = payload.count
    var sample: CMSampleBuffer?
    status = CMSampleBufferCreateReady(
        allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
        sampleBufferOut: &sample)
    guard status == noErr, let sample else { throw MediaError.sampleBuffer(status) }
    return sample
}

enum AAC {
    /// ES_Descriptor (the "esds" payload), the form Core Audio expects as the AAC magic cookie.
    static func magicCookie(_ config: AACConfig) -> Data {
        let specificConfig = config.audioSpecificConfig
        let decoderSpecific = Data([0x05, UInt8(specificConfig.count)]) + specificConfig
        // objectTypeIndication 0x40 (MPEG-4 audio), streamType 0x15 (audio), buffer size and bitrates left 0.
        let decoderConfig = Data([0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) + decoderSpecific
        let decoderConfigDescriptor = Data([0x04, UInt8(decoderConfig.count)]) + decoderConfig
        let slConfig = Data([0x06, 0x01, 0x02])
        let body = Data([0x00, 0x00, 0x00]) + decoderConfigDescriptor + slConfig
        return Data([0x03, UInt8(body.count)]) + body
    }

    static func formatDescription(for config: AACConfig) throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(config.sampleRate), mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: AudioFormatFlags(config.audioObjectType), mBytesPerPacket: 0, mFramesPerPacket: 1024,
            mBytesPerFrame: 0, mChannelsPerFrame: UInt32(config.channelConfiguration), mBitsPerChannel: 0, mReserved: 0)
        let cookie = magicCookie(config)
        var description: CMAudioFormatDescription?
        let status = cookie.withUnsafeBytes {
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                magicCookieSize: cookie.count, magicCookie: $0.baseAddress, extensions: nil, formatDescriptionOut: &description)
        }
        guard status == noErr, let description else { throw MediaError.formatDescription(status) }
        return description
    }

    static func sampleBuffer(frame: AudioFrame, format: CMFormatDescription) throws -> CMSampleBuffer {
        let ticks = Int64(1024 * 90_000 / frame.config.sampleRate)
        return try makeSample(
            payload: frame.data, format: format,
            timing: CMSampleTimingInfo(
                duration: CMTime(value: ticks, timescale: 90_000),
                presentationTimeStamp: CMTime(value: frame.pts, timescale: 90_000),
                decodeTimeStamp: .invalid))
    }
}

public enum MediaError: Error, Equatable {
    case formatDescription(OSStatus)
    case sampleBuffer(OSStatus)
    case missingParameterSets
    /// A later SPS / PPS differs from the first one; one MP4 sample description cannot represent that.
    case parameterSetsChanged
    case streamDoesNotStartWithKeyframe
    case noAudio
    case outputExists
    case writer(String)
    case decode(OSStatus)
    case noKeyframe
}
