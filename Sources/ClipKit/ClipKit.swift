import Foundation
import CoreGraphics

/// What to capture.
public enum CaptureMode: String, CaseIterable, Sendable {
    case area
    case window
    case screen
}

/// Time bookkeeping for pauses: everything recorded after a pause is shifted back
/// by the total paused time, so the parts join without a gap.
public struct PauseClock: Sendable {
    public private(set) var offset: Double = 0
    public private(set) var pausedAt: Double?

    public init() {}

    public var isPaused: Bool { pausedAt != nil }

    public mutating func pause(at t: Double) {
        if pausedAt == nil { pausedAt = t }
    }

    public mutating func resume(at t: Double) {
        guard let p = pausedAt else { return }
        offset += max(0, t - p)
        pausedAt = nil
    }

    /// Timeline time for a source time `t`.
    public func adjusted(_ t: Double) -> Double { t - offset }

    /// Where the recording ends if stopped at `t` (at the pause point while paused).
    public func end(at t: Double) -> Double { adjusted(pausedAt ?? t) }
}

/// Video codec of the MP4 file.
public enum Codec: String, CaseIterable, Sendable {
    /// HEVC (H.265): about half the size of H.264 at the same quality.
    case hevc
    /// H.264: plays everywhere, including old players and some websites.
    case h264
}

/// Size/quality trade-off.
public enum Quality: String, CaseIterable, Sendable {
    /// 30 fps at 1× (point) resolution – small files.
    case compact
    /// 60 fps at the display's native (Retina) resolution.
    case high

    public var fps: Int { self == .compact ? 30 : 60 }

    /// Pixels per point of the recorded video.
    public func scale(backingScale: CGFloat) -> CGFloat {
        self == .compact ? 1 : max(1, backingScale)
    }

    /// Target average bit rate in bits per second for a video of the given pixel size.
    /// Screen content is mostly static; ScreenCaptureKit only delivers changed frames,
    /// so real files usually come out well below this ceiling.
    public func bitRate(width: Int, height: Int, codec: Codec) -> Int {
        let bitsPerPixel: Double
        switch (self, codec) {
        case (.compact, .hevc): bitsPerPixel = 0.035
        case (.compact, .h264): bitsPerPixel = 0.06
        case (.high, .hevc): bitsPerPixel = 0.022
        case (.high, .h264): bitsPerPixel = 0.04
        }
        let raw = Double(width) * Double(height) * Double(fps) * bitsPerPixel
        return Int(min(max(raw, 600_000), 40_000_000))
    }
}

public enum Geometry {
    /// Converts a rect in AppKit screen-local coordinates (origin at the bottom left)
    /// into a ScreenCaptureKit `sourceRect` (origin at the top left). Both are in points.
    public static func sourceRect(fromLocal r: CGRect, screenHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: screenHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Encoders need even dimensions; never less than 2.
    public static func evenPixels(_ v: CGFloat) -> Int {
        let n = Int(v.rounded(.down))
        return max(2, n - n % 2)
    }

    /// Rect between two points, clamped to `bounds`, with whole-point edges.
    public static func rect(from a: CGPoint, to b: CGPoint, in bounds: CGRect) -> CGRect {
        let x0 = min(max(min(a.x, b.x), bounds.minX), bounds.maxX)
        let x1 = min(max(max(a.x, b.x), bounds.minX), bounds.maxX)
        let y0 = min(max(min(a.y, b.y), bounds.minY), bounds.maxY)
        let y1 = min(max(max(a.y, b.y), bounds.minY), bounds.maxY)
        return CGRect(x: x0.rounded(), y: y0.rounded(),
                      width: (x1 - x0).rounded(), height: (y1 - y0).rounded())
    }

    /// Moves `r` by `delta` without leaving `bounds`.
    public static func move(_ r: CGRect, by delta: CGVector, in bounds: CGRect) -> CGRect {
        var x = r.minX + delta.dx
        var y = r.minY + delta.dy
        x = min(max(x, bounds.minX), bounds.maxX - r.width)
        y = min(max(y, bounds.minY), bounds.maxY - r.height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: r.width, height: r.height)
    }

    /// A remembered area is reused only if it still fits the screen and is big enough.
    public static func usable(_ r: CGRect?, in bounds: CGRect, minSide: CGFloat = 16) -> CGRect? {
        guard let r, r.width >= minSide, r.height >= minSide, bounds.contains(r) else { return nil }
        return r
    }
}

public enum Naming {
    /// "Clip 2026-12-01 12.31.05.mp4" (prefix is localized by the app).
    public static func fileName(prefix: String, date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(prefix) \(f.string(from: date)).mp4"
    }

    /// "Name (trimmed).mp4" from "Name.mp4".
    public static func derivedName(_ original: String, suffix: String) -> String {
        let url = URL(fileURLWithPath: original)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        return "\(base) (\(suffix)).\(ext)"
    }

    /// First free name in `dir`: "a.mp4", "a 2.mp4", "a 3.mp4"…
    public static func uniqueURL(in dir: URL, name: String, exists: (URL) -> Bool) -> URL {
        let first = dir.appendingPathComponent(name)
        if !exists(first) { return first }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 2
        while true {
            let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
            if !exists(candidate) { return candidate }
            i += 1
        }
    }
}

public enum Format {
    /// 42 → "0:42", 3723 → "1:02:03".
    public static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// With tenths, for trim edges: 4.04 → "0:04.0", 75.25 → "1:15.2".
    public static func precise(_ seconds: Double) -> String {
        let tenths = max(0, Int((seconds * 10).rounded(.down)))
        let m = tenths / 600, s = (tenths % 600) / 10, t = tenths % 10
        return String(format: "%d:%02d.%d", m, s, t)
    }

    /// Length of a piece: under a minute as "3,4 s" in the user's locale, otherwise like `duration`.
    public static func seconds(_ seconds: Double, unit: String, locale: Locale = .current) -> String {
        guard seconds < 60 else { return duration(seconds) }
        let f = NumberFormatter()
        f.locale = locale
        f.minimumFractionDigits = 1
        f.maximumFractionDigits = 1
        let n = f.string(from: NSNumber(value: max(0, seconds))) ?? String(format: "%.1f", seconds)
        return "\(n) \(unit)"
    }
}
