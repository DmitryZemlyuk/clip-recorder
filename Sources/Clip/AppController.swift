import AppKit
import SwiftUI
import AVFoundation
import ScreenCaptureKit
import Carbon.HIToolbox
import ClipKit

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let prefs = Prefs.shared
    private let model = AppModel()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let selector = AreaSelector()
    private let frame = AreaFrame()
    private let clicks = ClickOverlay()
    private let settings = SettingsWindowController()
    private var recorder: Recorder?
    private var timer: Timer?
    private var hotKey: HotKey?
    private var trimWindows: [TrimWindowController] = []

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppLanguage.atLaunch
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusItem()

        let host = NSHostingController(rootView: PopoverView(prefs: prefs, model: model, actions: PopoverActions(
            record: { [weak self] in self?.beginRecording() },
            openFolder: { [weak self] in self?.openFolder() },
            openLast: { [weak self] in self?.openLast() },
            requestAccess: { [weak self] in self?.requestScreenAccess() }
        )))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        hotKey = HotKey(keyCode: kVK_ANSI_R, modifiers: cmdKey | optionKey | shiftKey) { [weak self] in
            self?.toggleFromShortcut()
        }
        model.refresh()
        model.loadLast()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder != nil else { return .terminateNow }
        Task {
            await stopRecording(openTrim: false)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: Status item

    @objc private func statusClicked() {
        if let e = NSApp.currentEvent,
           e.type == .rightMouseUp || (e.type == .leftMouseUp && e.modifierFlags.contains(.control)) {
            showStatusMenu()
            return
        }
        switch model.phase {
        case .recording:
            Task { await stopRecording(openTrim: prefs.openTrimAfter) }
        case .selecting:
            selector.cancel()
        case .saving:
            break
        case .idle:
            togglePopover()
        }
    }

    /// Right click: Settings, the folder and Quit, as in other menu bar apps.
    private func showStatusMenu() {
        popover.performClose(nil)
        let menu = NSMenu()
        if case .recording = model.phase {
            menu.addItem(item(L("status.stop"), #selector(menuStop)))
            menu.addItem(.separator())
        }
        menu.addItem(item(L("menu.folder"), #selector(menuFolder)))
        menu.addItem(item(L("menu.settings"), #selector(menuSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item(L("menu.quit"), #selector(menuQuit), key: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func menuStop() { Task { await stopRecording(openTrim: prefs.openTrimAfter) } }
    @objc private func menuFolder() { openFolder() }
    @objc private func menuSettings() { openSettings() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let b = statusItem.button else { return }
        model.refresh()
        model.loadLast()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        if let w = popover.contentViewController?.view.window {
            w.makeKey()
            Self.clearInitialFocus(w)
        }
    }

    private func updateStatusItem() {
        guard let b = statusItem.button else { return }
        switch model.phase {
        case .recording(let since):
            b.image = Self.badge(Format.duration(Date().timeIntervalSince(since)))
            b.toolTip = L("status.stop")
        case .saving:
            b.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: L("status.processing"))
            b.image?.isTemplate = true
            b.toolTip = L("status.processing")
        case .idle, .selecting:
            b.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: L("app.title"))
            b.image?.isTemplate = true
            b.toolTip = L("app.title")
        }
    }

    /// Red capsule with a dot and the elapsed time.
    private static func badge(_ text: String) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let ts = (text as NSString).size(withAttributes: attrs)
        let h: CGFloat = 18, dot: CGFloat = 7
        let w = ceil(ts.width) + dot + 22
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { r in
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 8, y: (h - dot) / 2, width: dot, height: dot)).fill()
            (text as NSString).draw(at: NSPoint(x: 8 + dot + 5, y: (h - ts.height) / 2), withAttributes: attrs)
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = L("status.stop")
        return img
    }

    // MARK: Actions

    private func toggleFromShortcut() {
        switch model.phase {
        case .recording: Task { await stopRecording(openTrim: prefs.openTrimAfter) }
        case .selecting: selector.cancel()
        case .saving: break
        case .idle: beginRecording()
        }
    }

    private func openSettings() {
        popover.performClose(nil)
        settings.show(model: model)
    }

    private func openFolder() {
        popover.performClose(nil)
        try? FileManager.default.createDirectory(at: prefs.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(prefs.folder)
    }

    private func openLast() {
        popover.performClose(nil)
        guard let url = model.last?.url else { return }
        openTrim(url, autoTrim: false)
    }

    private func requestScreenAccess() {
        // The first request shows the system prompt; afterwards only Settings can change it.
        let asked = UserDefaults.standard.bool(forKey: "askedScreenAccess")
        UserDefaults.standard.set(true, forKey: "askedScreenAccess")
        if !CGRequestScreenCaptureAccess() && asked {
            SystemSettings.openScreenRecording()
        }
        model.refresh()
    }

    // MARK: Recording

    private func beginRecording() {
        guard model.phase == .idle else { return }
        popover.performClose(nil)
        model.refresh()
        guard model.screenAccess else {
            requestScreenAccess()
            if !model.screenAccess { togglePopover() }
            return
        }
        Task { await prepareAndStart() }
    }

    private func prepareAndStart() async {
        var micID: String? = nil
        if prefs.microphone {
            if await Self.microphoneAllowed() {
                micID = prefs.micID
                if !micID!.isEmpty && !model.microphones.contains(where: { $0.id == micID }) { micID = "" }
            } else {
                showAlert(L("mic.denied.title"), L("mic.denied.text"))
            }
        }
        guard let screen = NSScreen.underMouse, let displayID = screen.displayID else {
            showAlert(L("error.title"), L("error.nodisplay"))
            return
        }
        if prefs.mode == .area {
            model.phase = .selecting
            let bounds = CGRect(origin: .zero, size: screen.frame.size)
            let initial = Geometry.usable(prefs.lastArea(for: displayID), in: bounds)
            selector.run(on: screen, initial: initial) { [weak self] rect in
                guard let self else { return }
                self.model.phase = .idle
                guard let rect else { return }
                self.prefs.setLastArea(rect, for: displayID)
                Task { await self.start(screen: screen, displayID: displayID, area: rect, micID: micID) }
            }
        } else {
            await start(screen: screen, displayID: displayID, area: nil, micID: micID)
        }
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private func start(screen: NSScreen, displayID: CGDirectDisplayID, area: CGRect?, micID: String?) async {
        guard model.phase == .idle else { return }
        model.phase = .saving   // busy until the stream is up
        updateStatusItem()
        if prefs.showCursor && prefs.showClicks {
            clicks.show(on: screen)   // must exist before the window list is read
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw NSError(domain: "Clip", code: 1, userInfo: [NSLocalizedDescriptionKey: L("error.nodisplay")])
            }
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let size = screen.frame.size
            let config = RecordingConfig(
                display: display,
                excludedApps: me,
                sourceRect: area.map { Geometry.sourceRect(fromLocal: $0, screenHeight: size.height) },
                pointSize: area?.size ?? size,
                backingScale: screen.backingScaleFactor,
                showCursor: prefs.showCursor,
                includedWindows: content.windows.filter { $0.windowID == clicks.windowID },
                systemAudio: prefs.systemAudio,
                microphoneID: micID,
                quality: prefs.quality,
                codec: prefs.codec
            )
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4")
            let rec = Recorder(url: tmp)
            rec.onStop = { [weak self] error in
                guard let self, self.recorder === rec else { return }
                Task {
                    await self.stopRecording(openTrim: self.prefs.openTrimAfter)
                    showAlert(L("error.title"), error.localizedDescription)
                }
            }
            try await rec.start(config)
            recorder = rec
            if let area {
                frame.show(area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
            }
            model.phase = .recording(since: Date())
            updateStatusItem()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.updateStatusItem() }
            }
        } catch {
            clicks.hide()
            model.phase = .idle
            updateStatusItem()
            model.refresh()
            showAlert(L("error.title"), error.localizedDescription)
        }
    }

    private func stopRecording(openTrim: Bool) async {
        guard let rec = recorder else { return }
        recorder = nil
        timer?.invalidate()
        timer = nil
        frame.hide()
        clicks.hide()
        model.phase = .saving
        updateStatusItem()
        defer {
            model.phase = .idle
            updateStatusItem()
        }
        do {
            try await rec.stop()
        } catch {
            showAlert(L("error.save"), error.localizedDescription)
            return
        }
        let name = Naming.fileName(prefix: L("file.prefix"), date: Date())
        // If the chosen folder can't be written (access denied, disk gone), fall back to Movies
        // rather than lose the recording.
        var folders = [prefs.folder]
        if let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first {
            folders.append(movies.appendingPathComponent("Clip", isDirectory: true))
        }
        var lastError: Error?
        for folder in folders {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let dst = Naming.uniqueURL(in: folder, name: name) { FileManager.default.fileExists(atPath: $0.path) }
                try await Finalizer.finalize(src: rec.url, dst: dst)
                model.setLast(dst)
                if openTrim { self.openTrim(dst, autoTrim: true, announce: LF("toast.saved", FileManager.default.displayName(atPath: folder.path))) }
                return
            } catch {
                lastError = error
                if !FileManager.default.fileExists(atPath: rec.url.path) { break }
            }
        }
        showAlert(L("error.save"), lastError?.localizedDescription ?? "")
    }

    private func openTrim(_ url: URL, autoTrim: Bool, announce: String? = nil) {
        if let existing = trimWindows.first(where: { $0.url == url }) {
            existing.show()
            return
        }
        let c = TrimWindowController(url: url, autoTrim: autoTrim, announce: announce)
        c.onFileChanged = { [weak self] old, new in
            // Keep "last recording" pointing at the file that holds it now.
            guard let self, self.model.last?.url == old else { return }
            self.model.setLast(new)
        }
        let id = ObjectIdentifier(c)
        c.onClose = { [weak self] in
            // Release the controller after AppKit is done with its window.
            DispatchQueue.main.async { self?.trimWindows.removeAll { ObjectIdentifier($0) == id } }
        }
        trimWindows.append(c)
        c.show()
    }

    /// No focus ring on the first control when a window opens; Tab still shows it.
    static func clearInitialFocus(_ w: NSWindow) {
        w.makeFirstResponder(nil)
        DispatchQueue.main.async { w.makeFirstResponder(nil) }
    }

    // MARK: NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {}
}
