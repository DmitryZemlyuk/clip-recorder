import AppKit
import SwiftUI
import ClipKit

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(prefs: Prefs.shared, model: model))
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

    var body: some View {
        Form {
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
                LabeledContent(L("settings.shortcut")) {
                    Text(L("settings.shortcut.text")).foregroundStyle(.secondary)
                }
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
