import AppKit
import SwiftUI
import AVFoundation
import ClipKit
import ServiceManagement

// MARK: - Strings

func L(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

func LF(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale.current, arguments: args)
}

func bytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

enum AppLanguage {
    static let key = "appLanguage"
    /// Language the app was started with ("" = follow the system).
    static let atLaunch: String = UserDefaults.standard.string(forKey: key) ?? ""

    static func apply(_ code: String) {
        if code.isEmpty {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        }
    }

    static func relaunch() {
        let path = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.8; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }
}

enum SystemSettings {
    static func openScreenRecording() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }
    static func openMicrophone() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }
    private static func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }
}

extension CGRect {
    var area: CGFloat { isNull || isEmpty ? 0 : width * height }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static var underMouse: NSScreen? {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
    }
}

// MARK: - Preferences

final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    @Published var mode: CaptureMode { didSet { d.set(mode.rawValue, forKey: "mode") } }
    @Published var showCursor: Bool { didSet { d.set(showCursor, forKey: "showCursor") } }
    @Published var showClicks: Bool { didSet { d.set(showClicks, forKey: "showClicks") } }
    @Published var systemAudio: Bool { didSet { d.set(systemAudio, forKey: "systemAudio") } }
    @Published var microphone: Bool { didSet { d.set(microphone, forKey: "microphone") } }
    /// AVCaptureDevice.uniqueID; "" = the system default input.
    @Published var micID: String { didSet { d.set(micID, forKey: "micID") } }
    @Published var quality: Quality { didSet { d.set(quality.rawValue, forKey: "quality") } }
    @Published var codec: Codec { didSet { d.set(codec.rawValue, forKey: "codec") } }
    @Published var openTrimAfter: Bool { didSet { d.set(openTrimAfter, forKey: "openTrimAfter") } }
    @Published var replaceOnTrim: Bool { didSet { d.set(replaceOnTrim, forKey: "replaceOnTrim") } }
    @Published var folderPath: String { didSet { d.set(folderPath, forKey: "folderPath") } }

    private init() {
        d.register(defaults: [
            "mode": CaptureMode.area.rawValue,
            "showCursor": true,
            "showClicks": false,
            "systemAudio": true,
            "microphone": false,
            "micID": "",
            "quality": Quality.compact.rawValue,
            "codec": Codec.hevc.rawValue,
            "openTrimAfter": true,
            "replaceOnTrim": true
        ])
        mode = CaptureMode(rawValue: d.string(forKey: "mode") ?? "") ?? .area
        showCursor = d.bool(forKey: "showCursor")
        showClicks = d.bool(forKey: "showClicks")
        systemAudio = d.bool(forKey: "systemAudio")
        microphone = d.bool(forKey: "microphone")
        micID = d.string(forKey: "micID") ?? ""
        quality = Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .compact
        codec = Codec(rawValue: d.string(forKey: "codec") ?? "") ?? .hevc
        openTrimAfter = d.bool(forKey: "openTrimAfter")
        replaceOnTrim = d.bool(forKey: "replaceOnTrim")
        folderPath = d.string(forKey: "folderPath") ?? ""
    }

    /// Where recordings go; the Desktop unless changed.
    var folder: URL {
        if !folderPath.isEmpty { return URL(fileURLWithPath: folderPath, isDirectory: true) }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }

    func lastArea(for display: CGDirectDisplayID) -> CGRect? {
        guard let s = d.string(forKey: "area.\(display)") else { return nil }
        let r = NSRectFromString(s)
        return r.isEmpty ? nil : r
    }

    func setLastArea(_ r: CGRect, for display: CGDirectDisplayID) {
        d.set(NSStringFromRect(r), forKey: "area.\(display)")
    }

    var lastRecordingPath: String? {
        get { d.string(forKey: "lastRecording") }
        set { d.set(newValue, forKey: "lastRecording") }
    }
}

// MARK: - App state

struct Microphone: Identifiable, Hashable {
    let id: String
    let name: String
}

struct RecordingInfo: Equatable {
    let url: URL
    let date: Date
    let duration: Double
    let size: Int64

    static func load(_ url: URL) async -> RecordingInfo? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attrs[.creationDate] as? Date) ?? Date()
        let dur = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        return RecordingInfo(url: url, date: date, duration: dur.isFinite ? dur : 0, size: size)
    }

    var whenText: String {
        let t = DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
        if Calendar.current.isDateInToday(date) { return LF("time.today", t) }
        return DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)
    }
}

enum Phase: Equatable {
    case idle
    case selecting
    case recording(since: Date)
    /// Paused after `elapsed` seconds of recording.
    case paused(elapsed: TimeInterval)
    case saving

    var isCapturing: Bool {
        switch self {
        case .recording, .paused: return true
        default: return false
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var phase: Phase = .idle
    @Published var microphones: [Microphone] = []
    @Published var screenAccess = CGPreflightScreenCaptureAccess()
    @Published var last: RecordingInfo?

    func refresh() {
        screenAccess = CGPreflightScreenCaptureAccess()
        let s = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                                 mediaType: .audio, position: .unspecified)
        microphones = s.devices.map { Microphone(id: $0.uniqueID, name: $0.localizedName) }
    }

    func loadLast() {
        guard let p = Prefs.shared.lastRecordingPath else { last = nil; return }
        let url = URL(fileURLWithPath: p)
        Task { self.last = await RecordingInfo.load(url) }
    }

    func setLast(_ url: URL?) {
        Prefs.shared.lastRecordingPath = url?.path
        loadLast()
    }
}

// MARK: - Login item

enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Clip: login item: \(error)")
        }
    }
}

// MARK: - Liquid Glass with a fallback for macOS 15

extension View {
    @ViewBuilder func glassCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
        }
    }

    @ViewBuilder func prominentGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder func glassButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

// MARK: - Alerts

@MainActor
func showAlert(_ title: String, _ text: String) {
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    a.addButton(withTitle: L("ok"))
    a.runModal()
}
