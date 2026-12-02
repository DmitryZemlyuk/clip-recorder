import AppKit
import SwiftUI
import ClipKit

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(prefs: Prefs.shared, model: model))
            host.sizingOptions = [.preferredContentSize]   // grow when an error line appears under a shortcut
            let w = NSWindow(contentViewController: host)
            w.title = L("settings.title")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if let w = window { AppController.clearInitialFocus(w) }
    }
}

private struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var model: AppModel
    @AppStorage(AppLanguage.key) private var language = ""
    @State private var login = LoginItem.isOn
    @ObservedObject private var hotKeys = HotKeyCenter.shared
    @StateObject private var shortcutRecorder = ShortcutRecorder()

    var body: some View {
        Form {
            Section {
                ForEach(HotKeyAction.allCases) { action in
                    ShortcutRow(action: action, recorder: shortcutRecorder, center: hotKeys)
                }
            } header: {
                Text(L("hotkey.title"))
            } footer: {
                Text(L("hotkey.note")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                LabeledContent(L("settings.folder")) {
                    HStack {
                        Text(prefs.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button(L("settings.change"), action: chooseFolder)
                    }
                }
                Picker(L("settings.codec"), selection: $prefs.codec) {
                    Text(L("settings.codec.hevc")).tag(Codec.hevc)
                    Text(L("settings.codec.h264")).tag(Codec.h264)
                }
                Toggle(L("settings.trim"), isOn: $prefs.openTrimAfter)
            } footer: {
                Text(L("settings.codec.note")).font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle(L("settings.login"), isOn: $login)
                    .onChange(of: login) { _, on in
                        LoginItem.set(on)
                        login = LoginItem.isOn
                    }
                LabeledContent(L("settings.access")) {
                    HStack {
                        Text(model.screenAccess ? L("settings.access.on") : L("settings.access.off"))
                            .foregroundStyle(model.screenAccess ? Color.secondary : Color.orange)
                        if !model.screenAccess {
                            Button(L("access.open")) { SystemSettings.openScreenRecording() }
                        }
                    }
                }
            }

            Section {
                Picker(L("settings.language"), selection: $language) {
                    Text(L("settings.language.system")).tag("")
                    Text("English").tag("en")
                    Text("Русский").tag("ru")
                    Text("Українська").tag("uk")
                }
                .onChange(of: language) { _, v in AppLanguage.apply(v) }
                if language != AppLanguage.atLaunch {
                    HStack {
                        Text(L("settings.language.restart")).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("settings.restart")) { AppLanguage.relaunch() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { shortcutRecorder.stop() }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.allowsMultipleSelection = false
        p.directoryURL = prefs.folder
        p.prompt = L("settings.choose")
        if p.runModal() == .OK, let u = p.url {
            prefs.folderPath = u.path
        }
    }
}

// MARK: - Shortcut fields

/// Listens for the next key press while one of the fields is active.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published var active: HotKeyAction?
    @Published var errors: [HotKeyAction: String] = [:]
    private var monitor: Any?
    private var resignObserver: Any?

    func start(_ action: HotKeyAction) {
        stop()
        active = action
        errors[action] = nil
        HotKeyCenter.shared.suspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            self?.handle(e)
            return nil
        }
        // Clicking elsewhere or leaving the window ends the recording.
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        if let o = resignObserver { NotificationCenter.default.removeObserver(o) }
        resignObserver = nil
        if active != nil {
            active = nil
            HotKeyCenter.shared.suspend(false)
        }
    }

    private func handle(_ e: NSEvent) {
        guard let action = active else { return }
        if e.keyCode == 53 { stop(); return }                         // Esc
        guard let s = Shortcut(event: e) else { NSSound.beep(); return } // needs ⌘, ⌥ or ⌃
        switch HotKeyCenter.shared.set(s, for: action) {
        case .ok: errors[action] = nil
        case .taken: errors[action] = L("hotkey.taken")
        case .duplicate(let other): errors[action] = LF("hotkey.duplicate", other.title)
        }
        stop()
    }
}

private struct ShortcutRow: View {
    let action: HotKeyAction
    @ObservedObject var recorder: ShortcutRecorder
    @ObservedObject var center: HotKeyCenter

    var body: some View {
        let isActive = recorder.active == action
        let shortcut = center.shortcuts[action]
        LabeledContent {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    Button {
                        if isActive { recorder.stop() } else { recorder.start(action) }
                    } label: {
                        Text(isActive ? L("hotkey.press") : (shortcut?.label ?? L("hotkey.none")))
                            .fontWeight(shortcut != nil && !isActive ? .medium : .regular)
                            .foregroundStyle(isActive ? Color.accentColor : (shortcut == nil ? Color.secondary : Color.primary))
                            .frame(minWidth: 130)
                            .padding(.vertical, 4)
                            .padding(.horizontal, 8)
                            .background(isActive ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(isActive ? Color.accentColor : Color.primary.opacity(0.12),
                                                  lineWidth: isActive ? 1.5 : 0.5)
                            }
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    Button {
                        recorder.stop()
                        center.set(nil, for: action)
                        recorder.errors[action] = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L("hotkey.clear"))
                    .accessibilityLabel(L("hotkey.clear"))
                    .opacity(shortcut == nil || isActive ? 0 : 1)
                    .disabled(shortcut == nil || isActive)
                }
                if let err = recorder.errors[action] {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }
        } label: {
            Text(action.title)
        }
    }
}
