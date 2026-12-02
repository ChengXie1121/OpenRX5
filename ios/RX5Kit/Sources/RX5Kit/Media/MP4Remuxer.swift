import AVFoundation
import CoreMedia
import Foundation

/// Remuxes a downloaded RX5 `.TS` into an MP4 without re-encoding (AVAssetWriter passthrough).
public enum MP4Remuxer {
    private static let chunkSize = 1 << 20

    /// The in-progress file next to `outputURL`: hidden and not `.mp4`, so nothing lists it as a video.
    public static func partialURL(for outputURL: URL) -> URL {
        outputURL.deletingLastPathComponent().appendingPathComponent(".\(outputURL.lastPathComponent).partial")
    }

    /// Writes to `partialURL(for:)` and moves the result to `outputURL` only after the writer finished
    /// successfully, so `outputURL` never exists in a half-written state.
    /// - Parameter progress: called with the fraction of the input read, 0...1.
    /// - Throws: `TSDemuxError` / `MediaError`; any failure (or cancellation) deletes the partial file.
    ///   `MediaError.outputExists` leaves the existing `outputURL` untouched.
    public static func remux(tsURL: URL, to outputURL: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: outputURL.path) else { throw MediaError.outputExists }
        let partialURL = partialURL(for: outputURL)
        try? fm.removeItem(at: partialURL) // stale leftover of a crashed run
        let session = Session(outputURL: partialURL)
        do {
            try await session.run(tsURL: tsURL, progress: progress)
            try fm.moveItem(at: partialURL, to: outputURL)
        } catch {
            session.abort()
            try? fm.removeItem(at: partialURL)
            throw error
        }
    }

    private final class Session {
        let outputURL: URL
        var writer: AVAssetWriter?
        var videoInput: AVAssetWriterInput?
        var audioInput: AVAssetWriterInput?
        var videoFormat: CMFormatDescription?
        var audioFormat: CMFormatDescription?
        var parameterSets: H264.ParameterSets?
        var videoQueue: [VideoAccessUnit] = []
        var audioQueue: [AudioFrame] = []
        var lastVideoDuration: Int64 = 3000
        var videoFinished = false
        var audioFinished = false

        init(outputURL: URL) { self.outputURL = outputURL }

        func abort() {
            if let writer, writer.status == .writing { writer.cancelWriting() }
        }

        func run(tsURL: URL, progress: (@Sendable (Double) -> Void)?) async throws {
            let handle = try FileHandle(forReadingFrom: tsURL)
            defer { try? handle.close() }
            let total = max(1, (try FileManager.default.attributesOfItem(atPath: tsURL.path)[.size] as? Int) ?? 1)
            let demuxer = TSDemuxer()
            var read = 0

            while let chunk = try handle.read(upToCount: MP4Remuxer.chunkSize), !chunk.isEmpty {
                try Task.checkCancellation()
                enqueue(try demuxer.feed(chunk))
                try await pump(final: false)
                read += chunk.count
                progress?(Double(read) / Double(total))
            }
            enqueue(try demuxer.finish())
            try await pump(final: true)

            guard let writer else { throw MediaError.missingParameterSets }
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw MediaError.writer(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
            }
            progress?(1)
        }

        func enqueue(_ units: [DemuxedUnit]) {
            for unit in units {
                switch unit {
                case .video(let v): videoQueue.append(v)
                case .audio(let a): audioQueue.append(a)
                }
            }
        }

        /// Feeds each writer input whenever it asks for data. Strict timestamp ordering across the two
        /// inputs would deadlock: AVAssetWriter holds the video input back until the audio input has
        /// delivered enough to write an interleaved chunk. A video frame is only released once the next
        /// one is known, because its DTS gives this frame's duration.
        func pump(final: Bool) async throws {
            if writer == nil {
                guard let firstVideo = videoQueue.first, let firstAudio = audioQueue.first else {
                    if final { throw audioQueue.isEmpty && !videoQueue.isEmpty ? MediaError.noAudio : MediaError.missingParameterSets }
                    return
                }
                guard let sets = H264.parameterSets(in: firstVideo), firstVideo.isIDR else {
                    throw MediaError.streamDoesNotStartWithKeyframe
                }
                try startWriter(sets: sets, audio: firstAudio.config, firstVideo: firstVideo, firstAudio: firstAudio)
            }

            while true {
                try Task.checkCancellation()
                if writer!.status == .failed { throw MediaError.writer(writer!.error?.localizedDescription ?? "failed") }
                let videoPending = videoQueue.count >= 2 || (final && videoQueue.count == 1)
                let audioPending = !audioQueue.isEmpty
                if final {
                    // A finished input stops the writer from waiting on it for interleaving.
                    if videoQueue.isEmpty, !videoFinished { videoInput!.markAsFinished(); videoFinished = true }
                    if audioQueue.isEmpty, !audioFinished { audioInput!.markAsFinished(); audioFinished = true }
                }
                guard videoPending || audioPending else { return }

                var progressed = false
                if videoPending, videoInput!.isReadyForMoreMediaData { try appendVideo(); progressed = true }
                if audioPending, audioInput!.isReadyForMoreMediaData { try appendAudio(); progressed = true }
                if progressed { continue }

                // Both pending streams are being held back by the writer. If the one it waits for has no
                // data queued yet, more input is needed before it can continue.
                let videoBlocked = videoPending && !videoInput!.isReadyForMoreMediaData
                let audioBlocked = audioPending && !audioInput!.isReadyForMoreMediaData
                if !final, (videoBlocked && !audioPending) || (audioBlocked && !videoPending) { return }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
        }

        func startWriter(sets: H264.ParameterSets, audio config: AACConfig, firstVideo: VideoAccessUnit, firstAudio: AudioFrame) throws {
            let videoFormat = try H264.formatDescription(for: sets)
            let audioFormat = try AAC.formatDescription(for: config)
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            writer.movieTimeScale = 90_000
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
            video.mediaTimeScale = 90_000
            video.expectsMediaDataInRealTime = false
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat)
            audio.expectsMediaDataInRealTime = false
            guard writer.canAdd(video), writer.canAdd(audio) else { throw MediaError.writer("cannot add passthrough inputs") }
            writer.add(video)
            writer.add(audio)
            guard writer.startWriting() else { throw MediaError.writer(writer.error?.localizedDescription ?? "startWriting failed") }
            writer.startSession(atSourceTime: CMTime(value: min(firstVideo.dts, firstAudio.pts), timescale: 90_000))
            self.writer = writer
            self.videoInput = video
            self.audioInput = audio
            self.videoFormat = videoFormat
            self.audioFormat = audioFormat
            self.parameterSets = sets
        }

        func appendVideo() throws {
            let unit = videoQueue.removeFirst()
            if let sets = H264.parameterSets(in: unit), sets != parameterSets { throw MediaError.parameterSetsChanged }
            let duration = videoQueue.first.map { $0.dts - unit.dts } ?? lastVideoDuration
            lastVideoDuration = duration
            let sample = try H264.sampleBuffer(
                payload: H264.avccPayload(for: unit), format: videoFormat!, pts: unit.pts, dts: unit.dts,
                duration: duration, isSync: unit.isIDR)
            try append(sample, to: videoInput!)
        }

        func appendAudio() throws {
            let frame = audioQueue.removeFirst()
            try append(try AAC.sampleBuffer(frame: frame, format: audioFormat!), to: audioInput!)
        }

        func append(_ sample: CMSampleBuffer, to input: AVAssetWriterInput) throws {
            guard input.append(sample) else {
                throw MediaError.writer(writer!.error?.localizedDescription ?? "append failed")
            }
        }
    }
}
