import Foundation
import AVFoundation

enum Finalizer {
    /// Copies `src` to `dst`. When the file has several audio tracks (system sound + microphone),
    /// they are mixed into one track so every player hears both; the video is copied without re-encoding.
    static func finalize(src: URL, dst: URL) async throws {
        let asset = AVURLAsset(url: src)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        if audio.count < 2 {
            try FileManager.default.moveItem(at: src, to: dst)
            return
        }
        do {
            try await mix(asset: asset, audio: audio, dst: dst)
            try? FileManager.default.removeItem(at: src)
        } catch {
            // Mixing failed: keep the unmixed file rather than lose the recording.
            NSLog("Clip: audio mix failed: \(error)")
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: src, to: dst)
        }
    }

    private final class Pump {
        var done = false
    }

    private static func mix(asset: AVURLAsset, audio: [AVAssetTrack], dst: URL) async throws {
        let video = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: dst, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = []
        for track in video {
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw RecorderError.writer(nil) }
            reader.add(out)
            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw RecorderError.writer(nil) }
            writer.add(input)
            pairs.append((out, input))
        }

        let mixOut = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        guard reader.canAdd(mixOut) else { throw RecorderError.writer(nil) }
        reader.add(mixOut)
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: Recorder.aac(channels: 2, bitRate: 160_000))
        audioIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioIn) else { throw RecorderError.writer(nil) }
        writer.add(audioIn)
        pairs.append((mixOut, audioIn))

        guard reader.startReading() else { throw RecorderError.writer(reader.error) }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw RecorderError.writer(writer.error)
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        for (i, (out, input)) in pairs.enumerated() {
            group.enter()
            let pump = Pump()
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "clip.mix.\(i)")) {
                while input.isReadyForMoreMediaData && !pump.done {
                    if let sb = out.copyNextSampleBuffer(), input.append(sb) { continue }
                    pump.done = true
                    input.markAsFinished()
                    group.leave()
                }
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { c.resume() }
        }

        if reader.status == .failed || writer.status == .failed {
            reader.cancelReading()
            writer.cancelWriting()
            throw RecorderError.writer(writer.error ?? reader.error)
        }
        await writer.finishWriting()
        if writer.status != .completed { throw RecorderError.writer(writer.error) }
    }

    /// Saves `range` of `src` (nil = all of it), with or without the sound, without re-encoding.
    static func export(src: URL, range: CMTimeRange?, keepAudio: Bool, dst: URL) async throws {
        let asset = AVURLAsset(url: src)
        if keepAudio, let range {
            try await trim(src: src, range: range, dst: dst)
            return
        }
        // Video only (optionally cut): build a composition from the video tracks.
        let comp = AVMutableComposition()
        for track in try await asset.loadTracks(withMediaType: .video) {
            guard let t = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw RecorderError.writer(nil)
            }
            let full = try await track.load(.timeRange)
            let part = range.map { full.intersection($0) } ?? full
            guard CMTimeCompare(part.duration, .zero) > 0 else { continue }
            try t.insertTimeRange(part, of: track, at: range == nil ? part.start : .zero)
            t.preferredTransform = try await track.load(.preferredTransform)
        }
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            throw RecorderError.writer(nil)
        }
        session.shouldOptimizeForNetworkUse = true
        try? FileManager.default.removeItem(at: dst)
        try await session.export(to: dst, as: .mp4)
    }

    static func hasAudio(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        return !(tracks ?? []).isEmpty
    }

    /// Cuts `range` out of `src` into `dst` without re-encoding.
    static func trim(src: URL, range: CMTimeRange, dst: URL) async throws {
        let asset = AVURLAsset(url: src)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw RecorderError.writer(nil)
        }
        session.timeRange = range
        session.shouldOptimizeForNetworkUse = true
        try? FileManager.default.removeItem(at: dst)
        try await session.export(to: dst, as: .mp4)
    }
}
