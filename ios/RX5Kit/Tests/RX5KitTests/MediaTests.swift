import AVFoundation
import CoreMedia
import XCTest
@testable import RX5Kit
#if canImport(UIKit)
import UIKit
#endif

/// Reference numbers come from `ffprobe -count_frames` (ffprobe 8.x), run on the inputs below:
///   020A_head_2MB.ts : `head -c 2097152` of the sample cuts the last video frame (96 KB of it).
///       ffprobe -count_frames reports 46 video frames, but ffmpeg flags the 46th as a corrupt decoded
///       frame ("error while decoding MB 119 33"), and AVAssetReader cannot decode it either. Cut at the start
///       of that frame's PES (byte 1998628, `head -c 1998628`) ffprobe -count_frames gives 45 video frames with
///       no decode error. The demuxer drops the unfinished frame, so 45 is the reference for this fixture.
///       Audio: 52 frames (1.664 s) in the raw head; video 45 frames = 1.5 s.
///   020A.TS (full)   : video nb_read_frames=1865 (duration 62.166667), audio nb_read_frames=1946, format duration 62.272
///   019B.TS (full)   : video 1865, audio 1947, format duration 62.304
/// AVURLAsset.duration reports 0.066 s (the AAC priming of 2112 samples at 32 kHz) less than ffprobe for
/// both our MP4 and one made by `ffmpeg -c copy`, so the 0.1 s tolerance is spent mostly on that.
final class MediaTests: XCTestCase {
    private func demuxAll(_ data: Data) throws -> (video: [VideoAccessUnit], audio: [AudioFrame], dropped: Int) {
        let demuxer = TSDemuxer()
        var units = try demuxer.feed(data)
        units += try demuxer.finish()
        var video: [VideoAccessUnit] = [], audio: [AudioFrame] = []
        for unit in units {
            switch unit {
            case .video(let v): video.append(v)
            case .audio(let a): audio.append(a)
            }
        }
        return (video, audio, demuxer.droppedTrailingBytes)
    }

    // MARK: demuxer

    func testDemuxerFindsOnlyH264AndAACAndSkipsPrivateStreams() throws {
        let (video, audio, dropped) = try demuxAll(Fixture.data("020A_head_2MB.ts"))
        XCTAssertEqual(video.count, 45, "46 in the raw head, minus the last frame that `head -c` cut in half")
        XCTAssertEqual(audio.count, 52)
        XCTAssertEqual(dropped, 12, "2097152 bytes = 11154 packets + 12 bytes")
        XCTAssertEqual(video[0].pts, 3000)
        XCTAssertEqual(video[0].dts, 3000)
        XCTAssertTrue(video[0].isIDR)
        XCTAssertEqual(video[1].pts, 6000)
        XCTAssertFalse(video[1].isIDR)
        XCTAssertEqual(audio[0].pts, 3000)
        XCTAssertEqual(audio[1].pts, 6000 - 120, "frame spacing is 1024 samples at 32 kHz = 2880 ticks")
        XCTAssertEqual(audio[0].config, AACConfig(audioObjectType: 2, sampleRateIndex: 5, channelConfiguration: 1))
        XCTAssertEqual(audio[0].config.sampleRate, 32000)
        XCTAssertEqual(audio[0].config.audioSpecificConfig, Data([0x12, 0x88]), "AAC-LC, 32 kHz, mono")
        let sets = try XCTUnwrap(H264.parameterSets(in: video[0]))
        XCTAssertEqual(sets.sps[sets.sps.startIndex] & 0x1F, 7)
        XCTAssertEqual(sets.pps[sets.pps.startIndex] & 0x1F, 8)
        // `ffmpeg -c:v copy -bsf:v h264_mp4toannexb -frames:v 1` on the same file: 67 64 00 33 = SPS NAL
        // header, profile_idc 100 (High), constraint flags 0, level_idc 51 (5.1).
        XCTAssertEqual(Array(sets.sps.prefix(4)), [0x67, 0x64, 0x00, 0x33])
    }

    func testDemuxerWorksWhenFedInOddSizedChunks() throws {
        let data = try Fixture.data("020A_head_2MB.ts")
        let whole = try demuxAll(data)
        let demuxer = TSDemuxer()
        var units: [DemuxedUnit] = []
        var pos = 0
        while pos < data.count {
            let end = min(data.count, pos + 1000)
            units += try demuxer.feed(data[pos ..< end])
            pos = end
        }
        units += try demuxer.finish()
        var video: [VideoAccessUnit] = [], audio: [AudioFrame] = []
        for unit in units {
            switch unit {
            case .video(let v): video.append(v)
            case .audio(let a): audio.append(a)
            }
        }
        XCTAssertEqual(video.count, whole.video.count)
        XCTAssertEqual(audio.count, whole.audio.count)
        for (chunked, reference) in zip(video, whole.video) {
            XCTAssertEqual(chunked.pts, reference.pts)
            XCTAssertEqual(chunked.dts, reference.dts)
            XCTAssertEqual(chunked.nalUnits.map { Data($0) }, reference.nalUnits.map { Data($0) }, "NAL bytes at pts \(reference.pts)")
        }
        for (chunked, reference) in zip(audio, whole.audio) {
            XCTAssertEqual(chunked.pts, reference.pts)
            XCTAssertEqual(Data(chunked.data), Data(reference.data), "AAC bytes at pts \(reference.pts)")
            XCTAssertEqual(chunked.config, reference.config)
        }
        XCTAssertEqual(demuxer.droppedTrailingBytes, whole.dropped)
    }

    func testPMTWithNonH264VideoThrowsSpecificError() throws {
        let data = try Fixture.data("pmt_video_hevc_75k.ts")
        XCTAssertThrowsError(try TSDemuxer().feed(data)) { error in
            XCTAssertEqual(error as? TSDemuxError, .unsupportedVideo(streamType: 0x24))
        }
    }

    func testPMTWithNonAACAudioThrowsSpecificError() throws {
        let data = try Fixture.data("pmt_audio_mp2_75k.ts")
        XCTAssertThrowsError(try TSDemuxer().feed(data)) { error in
            XCTAssertEqual(error as? TSDemuxError, .unsupportedAudio(streamType: 0x03))
        }
    }

    func testRemuxOfNonH264InputFailsAndLeavesNoFile() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("out.mp4")
        do {
            try await MP4Remuxer.remux(tsURL: Fixture.url("pmt_video_hevc_75k.ts"), to: output)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? TSDemuxError, .unsupportedVideo(streamType: 0x24))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testLostSyncIsReported() throws {
        var data = try Fixture.data("020A_head_2MB.ts")
        data = Data(data.prefix(188 * 10))
        data[188 * 5] = 0x00
        XCTAssertThrowsError(try TSDemuxer().feed(data)) { error in
            XCTAssertEqual(error as? TSDemuxError, .lostSync(byteOffset: 188 * 5))
        }
    }

    func testMissingPacketIsReportedAsContinuityError() throws {
        let data = try Fixture.data("020A_head_2MB.ts")
        // Drop one video payload packet from the middle of the first frame.
        var packets = stride(from: 0, to: 188 * 200, by: 188).map { Data(data[$0 ..< $0 + 188]) }
        let victim = try XCTUnwrap(packets.indices.first { i in
            i > 20 && (Int(packets[i][1] & 0x1F) << 8 | Int(packets[i][2])) == 0x200 && packets[i][1] & 0x40 == 0
        })
        packets.remove(at: victim)
        XCTAssertThrowsError(try TSDemuxer().feed(packets.reduce(Data(), +))) { error in
            XCTAssertEqual(error as? TSDemuxError, .continuityError(pid: 0x200))
        }
    }

    // MARK: remux

    private func remuxFixture(_ input: URL, to dir: URL, name: String) async throws -> URL {
        let output = dir.appendingPathComponent(name)
        let progress = ProgressRecorder()
        try await MP4Remuxer.remux(tsURL: input, to: output) { progress.record($0) }
        let values = progress.values
        XCTAssertEqual(values.last, 1)
        XCTAssertEqual(values, values.sorted(), "progress must never go backwards")
        return output
    }

    private struct Inspection {
        var videoTracks = 0, audioTracks = 0, otherTracks = 0
        var width = 0, height = 0
        var videoCodec: FourCharCode = 0, audioCodec: FourCharCode = 0
        var sampleRate = 0.0, channels = 0
        var duration = 0.0
        var videoPTS: [Double] = []
    }

    private func inspect(_ url: URL) async throws -> Inspection {
        let asset = AVURLAsset(url: url)
        var result = Inspection()
        let tracks = try await asset.load(.tracks)
        for track in tracks {
            let descriptions = try await track.load(.formatDescriptions)
            let format = try XCTUnwrap(descriptions.first)
            switch track.mediaType {
            case .video:
                result.videoTracks += 1
                let dims = CMVideoFormatDescriptionGetDimensions(format)
                result.width = Int(dims.width)
                result.height = Int(dims.height)
                result.videoCodec = CMFormatDescriptionGetMediaSubType(format)
            case .audio:
                result.audioTracks += 1
                let asbd = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
                result.sampleRate = asbd.mSampleRate
                result.channels = Int(asbd.mChannelsPerFrame)
                result.audioCodec = CMFormatDescriptionGetMediaSubType(format)
            default:
                result.otherTracks += 1
            }
        }
        result.duration = try await asset.load(.duration).seconds

        let reader = try AVAssetReader(asset: asset)
        let videoTrack = try XCTUnwrap(tracks.first { $0.mediaType == .video })
        let output = AVAssetReaderTrackOutput(
            track: videoTrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        while let sample = output.copyNextSampleBuffer() {
            XCTAssertNotNil(CMSampleBufferGetImageBuffer(sample), "every frame must decode to an image")
            result.videoPTS.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        XCTAssertEqual(reader.status, .completed, "reader error: \(String(describing: reader.error))")
        return result
    }

    private func assertRemuxedStructure(_ info: Inspection, frames: Int, duration: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(info.videoTracks, 1, file: file, line: line)
        XCTAssertEqual(info.audioTracks, 1, file: file, line: line)
        XCTAssertEqual(info.otherTracks, 0, file: file, line: line)
        XCTAssertEqual(info.width, 1920, file: file, line: line)
        XCTAssertEqual(info.height, 1080, file: file, line: line)
        XCTAssertEqual(info.videoCodec, kCMVideoCodecType_H264, file: file, line: line)
        XCTAssertEqual(info.audioCodec, kAudioFormatMPEG4AAC, file: file, line: line)
        XCTAssertEqual(info.sampleRate, 32000, file: file, line: line)
        XCTAssertEqual(info.channels, 1, file: file, line: line)
        XCTAssertEqual(info.videoPTS.count, frames, "decoded frame count vs ffprobe -count_frames", file: file, line: line)
        for (a, b) in zip(info.videoPTS, info.videoPTS.dropFirst()) {
            XCTAssertLessThan(a, b, "PTS must be strictly increasing", file: file, line: line)
        }
        XCTAssertEqual(info.duration, duration, accuracy: 0.1, file: file, line: line)
    }

    func testRemux2MBFixtureProducesDecodableMP4() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = try await remuxFixture(Fixture.url("020A_head_2MB.ts"), to: dir, name: "head.mp4")
        let info = try await inspect(mp4)
        assertRemuxedStructure(info, frames: 45, duration: 1.664)
    }

    func testRemuxFullFrontSample() async throws {
        let sample = try Fixture.fullSample("2026_1116_080736_020A.TS")
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = try await remuxFixture(sample, to: dir, name: "full.mp4")
        let info = try await inspect(mp4)
        assertRemuxedStructure(info, frames: 1865, duration: 62.272)
        print("FULL-FILE REMUX RAN: frames=\(info.videoPTS.count) duration=\(info.duration)")
    }

    /// ffprobe -count_frames on 019B.TS: video 1865 frames (62.166667 s), audio 1947 frames (62.304 s), no decode errors.
    func testRemuxFullRearSample() async throws {
        let sample = try Fixture.fullSample("2026_1116_080736_019B.TS")
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = try await remuxFixture(sample, to: dir, name: "rear.mp4")
        let info = try await inspect(mp4)
        assertRemuxedStructure(info, frames: 1865, duration: 62.304)
        print("FULL-FILE REMUX RAN (rear): frames=\(info.videoPTS.count) duration=\(info.duration)")
    }

    #if canImport(UIKit)
    /// Only compiles for iOS (needs the simulator to run).
    func testRemuxedFilesAreCompatibleWithSavedPhotosAlbum() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = try await remuxFixture(Fixture.url("020A_head_2MB.ts"), to: dir, name: "head.mp4")
        XCTAssertTrue(UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(mp4.path))
        let full = try await remuxFixture(Fixture.fullSample("2026_1116_080736_020A.TS"), to: dir, name: "full.mp4")
        XCTAssertTrue(UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(full.path))
    }
    #endif

    func testRemuxFailureOnTruncatedGarbageLeavesNoOutput() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bad = dir.appendingPathComponent("bad.ts")
        try Data(repeating: 0xAB, count: 4096).write(to: bad)
        let output = dir.appendingPathComponent("bad.mp4")
        do {
            try await MP4Remuxer.remux(tsURL: bad, to: output)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? TSDemuxError, .lostSync(byteOffset: 0))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testRemuxRefusesToOverwriteExistingOutput() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("exists.mp4")
        let ts = try Fixture.url("020A_head_2MB.ts") // 缺檔時在這裡跳過,不被下面的 catch 吞掉
        try Data([1, 2, 3]).write(to: output)
        do {
            try await MP4Remuxer.remux(tsURL: ts, to: output)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? MediaError, .outputExists)
        }
        XCTAssertEqual(try Data(contentsOf: output), Data([1, 2, 3]), "an existing file must not be touched")
    }

    func testFinalPathDoesNotExistUntilRemuxSucceeds() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("atomic.mp4")
        let partial = MP4Remuxer.partialURL(for: output)
        XCTAssertNotEqual(partial.pathExtension.lowercased(), "mp4", "LocalVideoStore lists *.mp4")
        let seen = ProgressRecorder() // 1 = final path existed, 0 = it did not, one entry per callback above 0.3
        try await MP4Remuxer.remux(tsURL: Fixture.url("020A_head_2MB.ts"), to: output) { fraction in
            if fraction > 0.3 { seen.record(FileManager.default.fileExists(atPath: output.path) ? 1 : 0) }
        }
        XCTAssertFalse(seen.values.isEmpty, "the 2 MB fixture is read in two chunks, so 0.5 is reported")
        XCTAssertEqual(seen.values.filter { $0 == 1 }.count, 0, "final path must not exist while remuxing")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["atomic.mp4"])
    }

    func testFailedRemuxLeavesNoPartialAndKeepsExistingOutputUntouched() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("keep.mp4")
        let ts = try Fixture.url("020A_head_2MB.ts") // 缺檔時在這裡跳過,不被下面的 catch 吞掉
        try Data("precious".utf8).write(to: output)
        do {
            try await MP4Remuxer.remux(tsURL: ts, to: output)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? MediaError, .outputExists)
        }
        XCTAssertEqual(try Data(contentsOf: output), Data("precious".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["keep.mp4"])

        let failing = dir.appendingPathComponent("bad.mp4")
        _ = try? await MP4Remuxer.remux(tsURL: Fixture.url("pmt_video_hevc_75k.ts"), to: failing)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["keep.mp4"])
    }

    func testCancelledRemuxDeletesPartialOutput() async throws {
        let sample = try Fixture.fullSample("2026_1116_080736_020A.TS")
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("cancel.mp4")
        let task = Task {
            try await MP4Remuxer.remux(tsURL: sample, to: output) { _ in }
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        do {
            try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: thumbnail

    func testThumbnailFromFirst256KB() throws {
        let head = try Fixture.data("020A_head_2MB.ts").prefix(256 * 1024)
        let image = try TSThumbnailer.thumbnail(fromHead: Data(head))
        XCTAssertEqual(image.width, 1920)
        XCTAssertEqual(image.height, 1080)
        assertMatchesFrame0Luminance(image)
    }

    func testThumbnailFromHeadWithoutKeyframeThrows() throws {
        // The first 3 KB contain PAT / PMT and the start of the IDR but not its end.
        let head = try Fixture.data("020A_head_2MB.ts").prefix(3572 + 188 * 4)
        XCTAssertThrowsError(try TSThumbnailer.thumbnail(fromHead: Data(head))) { error in
            XCTAssertEqual(error as? MediaError, .noKeyframe)
        }
    }
}

final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []
    func record(_ v: Double) { lock.lock(); storage.append(v); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return storage }
}
