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
    private let picker = WindowPicker()
    private let frame = AreaFrame()
    private let clicks = ClickOverlay()
    private let settings = SettingsWindowController()
    private var recorder: Recorder?
    private var timer: Timer?
    private let hotKeys = HotKeyCenter.shared
    /// Mode of the recording in progress.
    private var recordingMode: CaptureMode = .area
    /// The recorded window in window mode, to notice when it's closed.
    private var recordingWindowID: CGWindowID?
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
            record: { [weak self] in self?.beginRecording(mode: nil) },
            openFolder: { [weak self] in self?.openFolder() },
            openLast: { [weak self] in self?.openLast() },
            requestAccess: { [weak self] in self?.requestScreenAccess() }
        )))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        hotKeys.handler = { [weak self] action in self?.handleHotKey(action) }
        hotKeys.start()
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
        case .recording, .paused:
            Task { await stopRecording(openTrim: prefs.openTrimAfter) }
        case .selecting:
            cancelSelection()
        case .saving:
            break
        case .idle:
            togglePopover()
        }
    }

    private func cancelSelection() {
        selector.cancel()
        picker.cancel()
    }

    /// Right click: Settings, the folder and Quit, as in other menu bar apps.
    private func showStatusMenu() {
        popover.performClose(nil)
        let menu = NSMenu()
        switch model.phase {
        case .recording:
            menu.addItem(item(L("menu.pause"), #selector(menuPause), shortcut: hotKeys.shortcuts[.pause]))
            menu.addItem(item(L("status.stop"), #selector(menuStop), shortcut: hotKeys.shortcuts[.toggle]))
            menu.addItem(.separator())
        case .paused:
            menu.addItem(item(L("menu.resume"), #selector(menuPause), shortcut: hotKeys.shortcuts[.pause]))
            menu.addItem(item(L("status.stop"), #selector(menuStop), shortcut: hotKeys.shortcuts[.toggle]))
            menu.addItem(.separator())
        default:
            break
        }
        menu.addItem(item(L("menu.folder"), #selector(menuFolder)))
        menu.addItem(item(L("menu.settings"), #selector(menuSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item(L("menu.quit"), #selector(menuQuit), key: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func item(_ title: String, _ action: Selector, key: String = "", shortcut: Shortcut? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        // Show the global shortcut next to the item (letters and digits; other keys are left out).
        if let shortcut, let ch = shortcut.label.last, ch.isLetter || ch.isNumber, ch.isASCII {
            i.keyEquivalent = String(ch).lowercased()
            var m: NSEvent.ModifierFlags = []
            if shortcut.modifiers & cmdKey != 0 { m.insert(.command) }
            if shortcut.modifiers & optionKey != 0 { m.insert(.option) }
            if shortcut.modifiers & shiftKey != 0 { m.insert(.shift) }
            if shortcut.modifiers & controlKey != 0 { m.insert(.control) }
            i.keyEquivalentModifierMask = m
        }
        return i
    }

    @objc private func menuPause() { togglePause() }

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
            b.image = Self.badge(Format.duration(Date().timeIntervalSince(since)), paused: false)
            b.toolTip = L("status.stop")
        case .paused(let elapsed):
            b.image = Self.badge(Format.duration(elapsed), paused: true)
            b.toolTip = L("status.paused")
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

    /// Capsule with the elapsed time: red with a dot while recording, grey with ❚❚ when paused.
    private static func badge(_ text: String, paused: Bool) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let ts = (text as NSString).size(withAttributes: attrs)
        let h: CGFloat = 18, dot: CGFloat = 7
        let w = ceil(ts.width) + dot + 22
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { r in
            (paused ? NSColor.systemGray : NSColor.systemRed).setFill()
            NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
            NSColor.white.setFill()
            if paused {
                let barH: CGFloat = 8, y = (h - barH) / 2
                NSBezierPath(roundedRect: NSRect(x: 8, y: y, width: 2.5, height: barH), xRadius: 1, yRadius: 1).fill()
                NSBezierPath(roundedRect: NSRect(x: 12.5, y: y, width: 2.5, height: barH), xRadius: 1, yRadius: 1).fill()
            } else {
                NSBezierPath(ovalIn: NSRect(x: 8, y: (h - dot) / 2, width: dot, height: dot)).fill()
            }
            (text as NSString).draw(at: NSPoint(x: 8 + dot + 5, y: (h - ts.height) / 2), withAttributes: attrs)
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = paused ? L("status.paused") : L("status.stop")
        return img
    }

    // MARK: Actions

    /// Start/stop and the per-mode keys stop a running recording; Pause only pauses or resumes.
    private func handleHotKey(_ action: HotKeyAction) {
        if action == .pause {
            togglePause()
            return
        }
        switch model.phase {
        case .recording, .paused: Task { await stopRecording(openTrim: prefs.openTrimAfter) }
        case .selecting: cancelSelection()
        case .saving: break
        case .idle:
            switch action {
            case .area: beginRecording(mode: .area)
            case .window: beginRecording(mode: .window)
            case .screen: beginRecording(mode: .screen)
            default: beginRecording(mode: nil)
            }
        }
    }

    private func togglePause() {
        guard let rec = recorder else { return }
        switch model.phase {
        case .recording(let since):
            rec.pause()
            model.phase = .paused(elapsed: Date().timeIntervalSince(since))
            frame.setPaused(true)
        case .paused(let elapsed):
            rec.resume()
            model.phase = .recording(since: Date().addingTimeInterval(-elapsed))
            frame.setPaused(false)
        default:
            return
        }
        updateStatusItem()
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

    /// `mode` nil = the mode chosen in the popover.
    private func beginRecording(mode: CaptureMode?) {
        guard model.phase == .idle else { return }
        popover.performClose(nil)
        model.refresh()
        guard model.screenAccess else {
            requestScreenAccess()
            if !model.screenAccess { togglePopover() }
            return
        }
        let m = mode ?? prefs.mode
        Task { await prepareAndStart(mode: m) }
    }

    private func prepareAndStart(mode: CaptureMode) async {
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
        let mic = micID
        switch mode {
        case .window:
            model.phase = .selecting
            picker.run(quality: prefs.quality) { [weak self] picked in
                guard let self else { return }
                self.model.phase = .idle
                guard let picked else { return }
                Task { await self.start(mode: .window, screen: screen, area: nil, window: picked, micID: mic) }
            }
        case .area:
            model.phase = .selecting
            let bounds = CGRect(origin: .zero, size: screen.frame.size)
            let initial = Geometry.usable(prefs.lastArea(for: displayID), in: bounds)
            selector.run(on: screen, initial: initial, quality: prefs.quality) { [weak self] rect in
                guard let self else { return }
                self.model.phase = .idle
                guard let rect else { return }
                self.prefs.setLastArea(rect, for: displayID)
                Task { await self.start(mode: .area, screen: screen, area: rect, window: nil, micID: mic) }
            }
        case .screen:
            await start(mode: .screen, screen: screen, area: nil, window: nil, micID: mic)
        }
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private func start(mode: CaptureMode, screen pointerScreen: NSScreen, area: CGRect?,
                       window: PickableWindow?, micID: String?) async {
        guard model.phase == .idle else { return }
        model.phase = .saving   // busy until the stream is up
        updateStatusItem()
        // In window mode the screen is the one holding most of the window.
        var screen = pointerScreen
        if let window {
            let best = NSScreen.screens.max { a, b in
                a.frame.intersection(window.frame).area < b.frame.intersection(window.frame).area
            }
            if let best { screen = best }
        }
        // Clicks are drawn in an overlay window; a window recording shows only the chosen window.
        if prefs.showCursor && prefs.showClicks && mode != .window {
            clicks.show(on: screen)   // must exist before the window list is read
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let displayID = screen.displayID,
                  let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw NSError(domain: "Clip", code: 1, userInfo: [NSLocalizedDescriptionKey: L("error.nodisplay")])
            }
            var scWindow: SCWindow?
            if let window {
                scWindow = content.windows.first { $0.windowID == window.id }
                if scWindow == nil {
                    throw NSError(domain: "Clip", code: 2, userInfo: [NSLocalizedDescriptionKey: L("error.nowindow")])
                }
            }
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let size = screen.frame.size
            let config = RecordingConfig(
                display: display,
                window: scWindow,
                excludedApps: me,
                sourceRect: area.map { Geometry.sourceRect(fromLocal: $0, screenHeight: size.height) },
                pointSize: scWindow?.frame.size ?? area?.size ?? size,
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
                let quiet = self.recordingMode == .window   // the window was closed: just save
                Task {
                    await self.stopRecording(openTrim: self.prefs.openTrimAfter)
                    if !quiet { showAlert(L("error.title"), error.localizedDescription) }
                }
            }
            try await rec.start(config)
            recorder = rec
            recordingMode = mode
            recordingWindowID = window?.id
            if let area {
                frame.show(area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
            }
            model.phase = .recording(since: Date())
            updateStatusItem()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } catch {
            clicks.hide()
            model.phase = .idle
            updateStatusItem()
            model.refresh()
            showAlert(L("error.title"), error.localizedDescription)
        }
    }

    private func tick() {
        updateStatusItem()
        // The recorded window was closed: stop and save.
        if let id = recordingWindowID, recorder != nil, !Self.windowExists(id) {
            recordingWindowID = nil
            Task { await stopRecording(openTrim: prefs.openTrimAfter) }
        }
    }

    private static func windowExists(_ id: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
        return !list.isEmpty
    }

    private func stopRecording(openTrim: Bool) async {
        guard let rec = recorder else { return }
        recorder = nil
        recordingWindowID = nil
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
