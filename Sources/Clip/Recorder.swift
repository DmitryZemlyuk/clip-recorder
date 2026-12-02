import Foundation
import AVFoundation
import ScreenCaptureKit
import CoreMedia
import ClipKit

struct RecordingConfig {
    let display: SCDisplay
    /// Set in window mode: only this window is recorded, wherever it moves.
    let window: SCWindow?
    let excludedApps: [SCRunningApplication]
    /// Area in the display's point coordinates (origin top left); nil = the whole display.
    let sourceRect: CGRect?
    /// Size of the captured area in points.
    let pointSize: CGSize
    let backingScale: CGFloat
    let showCursor: Bool
    /// Windows of the excluded apps that stay in the recording (Clip's click overlay).
    let includedWindows: [SCWindow]
    let systemAudio: Bool
    /// nil = no microphone, "" = the default input, otherwise AVCaptureDevice.uniqueID.
    let microphoneID: String?
    let quality: Quality
    let codec: Codec
}

enum RecorderError: LocalizedError {
    case noFrames
    case writer(Error?)

    var errorDescription: String? {
        switch self {
        case .noFrames: return L("error.noframes")
        case .writer(let e): return e?.localizedDescription ?? L("error.save")
        }
    }
}

/// Captures the screen with ScreenCaptureKit and writes an MP4 with AVAssetWriter.
/// System sound and the microphone go into separate audio tracks; `Finalizer` mixes them afterwards.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let url: URL
    /// Called on the main queue when the stream stops by itself (display gone, access revoked…).
    var onStop: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "clip.recorder.samples")
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var audioIn: AVAssetWriterInput?
    private var micIn: AVAssetWriterInput?
    // Touched only on `queue`.
    private var sessionStart: CMTime?
    private var lastVideo: CMSampleBuffer?
    private var finished = false
    private var clock = PauseClock()
    private var offset = CMTime.zero

    private(set) var hasSystemAudio = false
    private(set) var hasMicrophone = false

    init(url: URL) {
        self.url = url
    }

    func start(_ c: RecordingConfig) async throws {
        let scale = c.quality.scale(backingScale: c.backingScale)
        let width = Geometry.evenPixels(c.pointSize.width * scale)
        let height = Geometry.evenPixels(c.pointSize.height * scale)
        let fps = c.quality.fps

        // Stream
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        if c.window == nil, let r = c.sourceRect { cfg.sourceRect = r }
        if c.window != nil { cfg.scalesToFit = true }
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.showsCursor = c.showCursor
        // ScreenCaptureKit's own click circles don't show up; ClickOverlay draws them.
        cfg.showMouseClicks = false
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        cfg.queueDepth = 6
        cfg.capturesAudio = c.systemAudio
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        if let mic = c.microphoneID {
            cfg.captureMicrophone = true
            if !mic.isEmpty { cfg.microphoneCaptureDeviceID = mic }
        }

        // Writer
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: c.quality.bitRate(width: width, height: height, codec: c.codec),
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
            AVVideoAllowFrameReorderingKey: false
        ]
        if c.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: c.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        v.expectsMediaDataInRealTime = true
        guard w.canAdd(v) else { throw RecorderError.writer(nil) }
        w.add(v)
        videoIn = v

        if c.systemAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aac(channels: 2, bitRate: 128_000))
            a.expectsMediaDataInRealTime = true
            if w.canAdd(a) { w.add(a); audioIn = a; hasSystemAudio = true }
        }
        if c.microphoneID != nil {
            let m = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aac(channels: 1, bitRate: 64_000))
            m.expectsMediaDataInRealTime = true
            if w.canAdd(m) { w.add(m); micIn = m; hasMicrophone = true }
        }
        guard w.startWriting() else { throw RecorderError.writer(w.error) }
        writer = w

        let filter: SCContentFilter
        if let win = c.window {
            filter = SCContentFilter(desktopIndependentWindow: win)
        } else {
            filter = SCContentFilter(display: c.display, excludingApplications: c.excludedApps, exceptingWindows: c.includedWindows)
        }
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if c.systemAudio { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if c.microphoneID != nil { try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        stream = s
        do {
            try await s.startCapture()
        } catch {
            stream = nil
            w.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func aac(channels: Int, bitRate: Int) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRate
        ]
    }

    // MARK: Pause

    private static func hostSeconds() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    /// Stops writing new samples; the capture keeps running so resuming is instant.
    func pause() {
        queue.async { [self] in
            guard !finished else { return }
            clock.pause(at: Self.hostSeconds())
        }
    }

    func resume() {
        queue.async { [self] in
            guard !finished else { return }
            clock.resume(at: Self.hostSeconds())
            offset = CMTime(seconds: clock.offset, preferredTimescale: 1_000_000_000)
        }
    }

    /// Stops capturing and closes the file.
    func stop() async throws {
        if let s = stream {
            stream = nil
            try? await s.stopCapture()
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                self.finish { error in
                    if let error { cont.resume(throwing: error) } else { cont.resume() }
                }
            }
        }
    }

    /// Runs on `queue`.
    private func finish(_ done: @escaping (Error?) -> Void) {
        guard !finished, let w = writer else { done(nil); return }
        finished = true
        guard let start = sessionStart, w.status == .writing else {
            w.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            done(w.status == .failed ? RecorderError.writer(w.error) : RecorderError.noFrames)
            return
        }
        // A still screen sends no new frames: repeat the last one so the video lasts until "Stop"
        // (or until the pause it was stopped in).
        let now = CMTime(seconds: clock.end(at: Self.hostSeconds()), preferredTimescale: 1_000_000_000)
        var end = now
        if let last = lastVideo {
            let lastPTS = last.presentationTimeStamp
            if CMTimeCompare(now, lastPTS) > 0, let copy = Self.retimed(last, to: now),
               let v = videoIn, v.isReadyForMoreMediaData {
                v.append(copy)
            } else if CMTimeCompare(now, lastPTS) <= 0 {
                end = lastPTS
            }
        }
        if CMTimeCompare(end, start) <= 0 { end = CMTimeAdd(start, CMTime(value: 1, timescale: 30)) }
        lastVideo = nil
        videoIn?.markAsFinished()
        audioIn?.markAsFinished()
        micIn?.markAsFinished()
        w.endSession(atSourceTime: end)
        w.finishWriting { [url] in
            if w.status == .completed {
                done(nil)
            } else {
                try? FileManager.default.removeItem(at: url)
                done(RecorderError.writer(w.error))
            }
        }
    }

    private static func retimed(_ sb: CMSampleBuffer, to pts: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sb,
                                                           sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                           sampleBufferOut: &out)
        return status == noErr ? out : nil
    }

    // MARK: SCStreamOutput (on `queue`)

    func stream(_ stream: SCStream, didOutputSampleBuffer raw: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finished, !clock.isPaused, raw.isValid, let w = writer, w.status == .writing else { return }
        if type == .screen && !Self.isCompleteFrame(raw) { return }
        // After a pause everything is moved back by the paused time.
        guard let sb = offset == .zero ? raw : Self.shifted(raw, by: offset) else { return }
        switch type {
        case .screen:
            let pts = sb.presentationTimeStamp
            if sessionStart == nil {
                w.startSession(atSourceTime: pts)
                sessionStart = pts
            }
            if let last = lastVideo, CMTimeCompare(pts, last.presentationTimeStamp) <= 0 { return }
            if let v = videoIn, v.isReadyForMoreMediaData, v.append(sb) {
                lastVideo = sb
            }
        case .audio:
            append(sb, to: audioIn)
        case .microphone:
            append(sb, to: micIn)
        @unknown default:
            break
        }
    }

    private func append(_ sb: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard let input, let start = sessionStart,
              CMTimeCompare(sb.presentationTimeStamp, start) >= 0,
              input.isReadyForMoreMediaData else { return }
        input.append(sb)
    }

    private static func shifted(_ sb: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        var timings: [CMSampleTimingInfo] = []
        if CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
           count > 0 {
            timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
            if CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &timings,
                                                      entriesNeededOut: &count) != noErr {
                timings = []
            }
        }
        // Some audio buffers carry no per-sample timing: use the buffer's own start and length,
        // otherwise everything after a pause would be silent.
        if timings.isEmpty {
            guard sb.presentationTimeStamp.isValid else { return nil }
            timings = [CMSampleTimingInfo(duration: sb.duration, presentationTimeStamp: sb.presentationTimeStamp,
                                          decodeTimeStamp: .invalid)]
            count = 1
        }
        for i in timings.indices {
            timings[i].presentationTimeStamp = CMTimeSubtract(timings[i].presentationTimeStamp, offset)
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = CMTimeSubtract(timings[i].decodeTimeStamp, offset)
            }
        }
        var out: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sb,
                                                           sampleTimingEntryCount: count, sampleTimingArray: &timings,
                                                           sampleBufferOut: &out)
        return status == noErr ? out : nil
    }

    private static func isCompleteFrame(_ sb: CMSampleBuffer) -> Bool {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = arr.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onStop?(error)
        }
    }
}
