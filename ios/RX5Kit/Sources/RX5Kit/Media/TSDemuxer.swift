import Foundation

public enum TSDemuxError: Error, Equatable {
    /// A packet did not start with 0x47 where one was expected.
    case lostSync(byteOffset: Int)
    /// The PMT lists a video stream that is not H.264 (0x1B).
    case unsupportedVideo(streamType: UInt8)
    /// The PMT lists an audio stream that is not AAC in ADTS (0x0F).
    case unsupportedAudio(streamType: UInt8)
    case noProgramMap
    case noVideoStream
    case noAudioStream
    case sectionTooLarge(pid: Int)
    case malformedPES(pid: Int)
    case malformedADTS
    /// Continuity counter jump on a video or audio PID: packets are missing.
    case continuityError(pid: Int)
}

/// AAC stream parameters as carried in every ADTS header.
public struct AACConfig: Equatable, Sendable {
    public let audioObjectType: Int
    public let sampleRateIndex: Int
    public let channelConfiguration: Int

    static let sampleRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    public var sampleRate: Int { Self.sampleRates[sampleRateIndex] }

    /// The two-byte AudioSpecificConfig that MP4 needs.
    public var audioSpecificConfig: Data {
        let v = UInt16(audioObjectType << 11 | sampleRateIndex << 7 | channelConfiguration << 3)
        return Data([UInt8(v >> 8), UInt8(v & 0xFF)])
    }
}

public struct VideoAccessUnit: Sendable {
    /// 90 kHz ticks.
    public let pts: Int64
    public let dts: Int64
    /// NAL units without start codes.
    public let nalUnits: [Data]
    public var isIDR: Bool { nalUnits.contains { $0.first.map { $0 & 0x1F == 5 } ?? false } }
}

public struct AudioFrame: Sendable {
    public let pts: Int64
    /// One raw AAC frame, ADTS header removed.
    public let data: Data
    public let config: AACConfig
}

public enum DemuxedUnit: Sendable {
    case video(VideoAccessUnit)
    case audio(AudioFrame)
}

/// Incremental MPEG-TS demuxer for the RX5 file layout: H.264 video and AAC (ADTS) audio.
///
/// - Only the PIDs named in the PMT are read. The extra private streams on 0x300 / 0x301 are not
///   in this recorder's PMT and are discarded by that rule; other unknown stream types are ignored too.
/// - Only a video or audio stream of the wrong codec is an error.
/// - CRC32 of PAT / PMT is not verified (the sync byte, table ids and lengths are); this keeps the
///   parser working on test fixtures whose PMT was edited.
/// - Video PES packets have length 0, so an access unit is only known to be complete when the next
///   one starts or `finish()` is called. A file that ends in the middle of a packet or a PES is
///   still decoded as far as possible: `droppedTrailingBytes` reports the incomplete tail packet and,
///   in that case, the unfinished last video frame is discarded (`droppedIncompleteVideoFrame`).
///   A file cut exactly on a packet boundary but inside a frame cannot be detected.
public final class TSDemuxer {
    private static let packetSize = 188

    private var carry = Data()
    private var offset = 0
    private var pmtPID: Int?
    private var videoPID: Int?
    private var audioPID: Int?
    private var pmtParsed = false
    private var assemblers: [Int: PESAssembler] = [:]
    private var lastContinuity: [Int: UInt8] = [:]
    private var lastAudioPTS: Int64?

    /// Bytes left over at `finish()` that did not form a whole 188-byte packet.
    public private(set) var droppedTrailingBytes = 0
    /// True when `finish()` discarded the last video frame because the input ended mid-packet.
    public private(set) var droppedIncompleteVideoFrame = false

    public init() {}

    public func feed(_ data: Data) throws -> [DemuxedUnit] {
        carry.append(data)
        var out: [DemuxedUnit] = []
        var pos = carry.startIndex
        while carry.endIndex - pos >= Self.packetSize {
            let packet = carry[pos ..< pos + Self.packetSize]
            try handle(packet, into: &out)
            pos += Self.packetSize
            offset += Self.packetSize
        }
        carry = Data(carry[pos...])
        return out
    }

    public func finish() throws -> [DemuxedUnit] {
        droppedTrailingBytes = carry.count
        carry = Data()
        guard pmtParsed else { throw TSDemuxError.noProgramMap }
        var out: [DemuxedUnit] = []
        for pid in assemblers.keys.sorted() {
            // A partial packet at the end means the file was cut mid-write, so the video frame still
            // being assembled is incomplete too (it would decode as a corrupt frame and stop playback).
            if pid == videoPID, droppedTrailingBytes > 0 {
                assemblers[pid] = nil
                droppedIncompleteVideoFrame = true
                continue
            }
            try flush(pid: pid, isFinal: true, into: &out)
        }
        return out
    }

    // MARK: packets

    private func handle(_ packet: Data.SubSequence, into out: inout [DemuxedUnit]) throws {
        let b = packet.startIndex
        guard packet[b] == 0x47 else { throw TSDemuxError.lostSync(byteOffset: offset) }
        let pusi = packet[b + 1] & 0x40 != 0
        let pid = Int(packet[b + 1] & 0x1F) << 8 | Int(packet[b + 2])
        let afc = (packet[b + 3] >> 4) & 3
        let cc = packet[b + 3] & 0x0F

        var payloadStart = b + 4
        if afc & 2 != 0 {
            payloadStart += 1 + Int(packet[b + 4])
            guard payloadStart <= packet.endIndex else { throw TSDemuxError.malformedPES(pid: pid) }
        }
        let hasPayload = afc & 1 != 0
        let payload = hasPayload ? packet[payloadStart...] : Data().suffix(0)

        if pid == 0 {
            if pmtPID == nil, hasPayload { pmtPID = try parsePAT(payload, pusi: pusi) }
            return
        }
        if pid == pmtPID {
            if !pmtParsed, hasPayload, try parsePMT(payload, pusi: pusi, pid: pid) { pmtParsed = true }
            return
        }
        guard pmtParsed, pid == videoPID || pid == audioPID else { return }

        if hasPayload {
            if let last = lastContinuity[pid], cc != (last + 1) & 0x0F {
                throw TSDemuxError.continuityError(pid: pid)
            }
            lastContinuity[pid] = cc
        }
        guard hasPayload else { return }
        if pusi { try flush(pid: pid, isFinal: false, into: &out) }
        else if assemblers[pid] == nil { return } // stream began mid-PES
        if pusi { assemblers[pid] = try PESAssembler(first: payload, pid: pid) }
        else { assemblers[pid]!.append(payload) }
    }

    // MARK: tables

    private func sectionBody(_ payload: Data.SubSequence, pusi: Bool, pid: Int, tableID: UInt8) throws -> Data.SubSequence? {
        guard pusi, !payload.isEmpty else { return nil }
        let pointer = Int(payload[payload.startIndex])
        let start = payload.startIndex + 1 + pointer
        guard start + 3 <= payload.endIndex, payload[start] == tableID else { return nil }
        let length = Int(payload[start + 1] & 0x0F) << 8 | Int(payload[start + 2])
        guard start + 3 + length <= payload.endIndex else { throw TSDemuxError.sectionTooLarge(pid: pid) }
        return payload[(start + 3) ..< (start + 3 + length)]
    }

    private func parsePAT(_ payload: Data.SubSequence, pusi: Bool) throws -> Int? {
        guard let body = try sectionBody(payload, pusi: pusi, pid: 0, tableID: 0x00) else { return nil }
        var p = body.startIndex + 5 // transport_stream_id, version, section numbers
        let end = body.endIndex - 4 // CRC
        while p + 4 <= end {
            let program = Int(body[p]) << 8 | Int(body[p + 1])
            let pid = Int(body[p + 2] & 0x1F) << 8 | Int(body[p + 3])
            if program != 0 { return pid }
            p += 4
        }
        return nil
    }

    /// Returns true once a PMT was read.
    private func parsePMT(_ payload: Data.SubSequence, pusi: Bool, pid: Int) throws -> Bool {
        guard let body = try sectionBody(payload, pusi: pusi, pid: pid, tableID: 0x02) else { return false }
        let programInfoLength = Int(body[body.startIndex + 7] & 0x0F) << 8 | Int(body[body.startIndex + 8])
        var p = body.startIndex + 9 + programInfoLength
        let end = body.endIndex - 4
        while p + 5 <= end {
            let type = body[p]
            let esPID = Int(body[p + 1] & 0x1F) << 8 | Int(body[p + 2])
            let infoLength = Int(body[p + 3] & 0x0F) << 8 | Int(body[p + 4])
            p += 5 + infoLength
            switch type {
            case 0x1B: if videoPID == nil { videoPID = esPID }
            case 0x0F: if audioPID == nil { audioPID = esPID }
            case 0x01, 0x02, 0x10, 0x24, 0x42: throw TSDemuxError.unsupportedVideo(streamType: type)
            case 0x03, 0x04, 0x11, 0x81, 0x87: throw TSDemuxError.unsupportedAudio(streamType: type)
            default: continue
            }
        }
        guard videoPID != nil else { throw TSDemuxError.noVideoStream }
        guard audioPID != nil else { throw TSDemuxError.noAudioStream }
        return true
    }

    // MARK: PES

    private struct PESAssembler {
        var pts: Int64?
        var dts: Int64?
        var data = Data()

        init(first payload: Data.SubSequence, pid: Int) throws {
            let p = payload.startIndex
            guard payload.count >= 9, payload[p] == 0, payload[p + 1] == 0, payload[p + 2] == 1 else {
                throw TSDemuxError.malformedPES(pid: pid)
            }
            let flags = payload[p + 7]
            let headerLength = Int(payload[p + 8])
            guard payload.count >= 9 + headerLength else { throw TSDemuxError.malformedPES(pid: pid) }
            func timestamp(at i: Int) -> Int64 {
                Int64(payload[i] >> 1 & 0x07) << 30 | Int64(payload[i + 1]) << 22 | Int64(payload[i + 2] >> 1) << 15
                    | Int64(payload[i + 3]) << 7 | Int64(payload[i + 4] >> 1)
            }
            if flags & 0x80 != 0 {
                guard headerLength >= 5 else { throw TSDemuxError.malformedPES(pid: pid) }
                pts = timestamp(at: p + 9)
                if flags & 0x40 != 0 {
                    guard headerLength >= 10 else { throw TSDemuxError.malformedPES(pid: pid) }
                    dts = timestamp(at: p + 14)
                }
            }
            data.append(payload[(p + 9 + headerLength)...])
        }

        mutating func append(_ payload: Data.SubSequence) { data.append(payload) }
    }

    private func flush(pid: Int, isFinal: Bool, into out: inout [DemuxedUnit]) throws {
        guard let pes = assemblers.removeValue(forKey: pid) else { return }
        guard let pts = pes.pts else { throw TSDemuxError.malformedPES(pid: pid) }
        if pid == videoPID {
            let nals = AnnexB.split(pes.data)
            guard !nals.isEmpty else { return }
            out.append(.video(VideoAccessUnit(pts: pts, dts: pes.dts ?? pts, nalUnits: nals)))
        } else {
            try emitAudio(pes.data, pts: pts, isFinal: isFinal, into: &out)
        }
    }

    private func emitAudio(_ data: Data, pts: Int64, isFinal: Bool, into out: inout [DemuxedUnit]) throws {
        var p = data.startIndex
        var framePTS = pts
        while data.endIndex - p >= 7 {
            guard data[p] == 0xFF, data[p + 1] & 0xF6 == 0xF0 else { throw TSDemuxError.malformedADTS }
            let protectionAbsent = data[p + 1] & 1 == 1
            let headerSize = protectionAbsent ? 7 : 9
            let objectType = Int(data[p + 2] >> 6) + 1
            let rateIndex = Int(data[p + 2] >> 2 & 0x0F)
            let channels = Int(data[p + 2] & 1) << 2 | Int(data[p + 3] >> 6)
            let frameLength = Int(data[p + 3] & 0x03) << 11 | Int(data[p + 4]) << 3 | Int(data[p + 5] >> 5)
            guard rateIndex < AACConfig.sampleRates.count, frameLength >= headerSize else { throw TSDemuxError.malformedADTS }
            guard p + frameLength <= data.endIndex else { break }
            let config = AACConfig(audioObjectType: objectType, sampleRateIndex: rateIndex, channelConfiguration: channels)
            out.append(.audio(AudioFrame(pts: framePTS, data: data[(p + headerSize) ..< (p + frameLength)], config: config)))
            framePTS += Int64(1024 * 90_000 / config.sampleRate)
            p += frameLength
        }
        // Frames never straddle PES boundaries on this recorder; a cut-off frame is only legitimate
        // at the very end of a truncated file.
        let leftover = data.endIndex - p
        if leftover > 0 {
            guard isFinal else { throw TSDemuxError.malformedADTS }
            droppedTrailingBytes += leftover
        }
    }
}

enum AnnexB {
    /// Splits an Annex B byte stream (3- or 4-byte start codes) into NAL units.
    static func split(_ data: Data) -> [Data] {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Data] in
            let bytes = raw.bindMemory(to: UInt8.self)
            var nals: [Data] = []
            var start: Int?
            var i = 0
            let n = bytes.count
            func emit(_ from: Int, _ to: Int) {
                var e = to
                // A 4-byte start code leaves one zero at the end of the previous NAL; NALs never end in 0x00.
                while e > from, bytes[e - 1] == 0 { e -= 1 }
                if e > from { nals.append(Data(bytes[from ..< e])) }
            }
            while i + 3 <= n {
                if bytes[i + 2] > 1 { i += 3; continue }
                if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                    if let s = start { emit(s, i) }
                    start = i + 3
                    i += 3
                } else {
                    i += 1
                }
            }
            if let s = start { emit(s, n) }
            return nals
        }
    }
}
