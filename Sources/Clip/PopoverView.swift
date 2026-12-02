import SwiftUI
import ClipKit

struct PopoverActions {
    let record: () -> Void
    let openFolder: () -> Void
    let openLast: () -> Void
    let requestAccess: () -> Void
}

struct PopoverView: View {
    @ObservedObject var prefs: Prefs
    @ObservedObject var model: AppModel
    @ObservedObject var hotKeys = HotKeyCenter.shared
    let actions: PopoverActions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !model.screenAccess { accessBanner }
            modes
            modeHint
            options
            quality
            recordButton
            if let last = model.last { lastRow(last) }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var header: some View {
        Text(L("app.title"))
            .font(.headline)
            .padding(.horizontal, 4)
    }

    private var accessBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L("access.title"), systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            Text(L("access.text")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("access.open"), action: actions.requestAccess)
                Button(L("access.relaunch")) { AppLanguage.relaunch() }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var modes: some View {
        HStack(spacing: 8) {
            ModeTile(title: L("mode.area"), icon: "rectangle.dashed", selected: prefs.mode == .area) {
                prefs.mode = .area
            }
            ModeTile(title: L("mode.window"), icon: "macwindow", selected: prefs.mode == .window) {
                prefs.mode = .window
            }
            ModeTile(title: L("mode.screen"), icon: "display", selected: prefs.mode == .screen) {
                prefs.mode = .screen
            }
        }
    }

    private var modeHint: some View {
        Text(modeHintText)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.top, -4)
    }

    private var clicksAvailable: Bool { prefs.showCursor && prefs.mode != .window }

    private var modeHintText: String {
        switch prefs.mode {
        case .area: return L("mode.area.hint")
        case .window: return L("mode.window.hint")
        case .screen: return L("mode.screen.hint")
        }
    }

    private var options: some View {
        VStack(spacing: 0) {
            OptionRow(icon: "cursorarrow", title: L("opt.cursor"), isOn: $prefs.showCursor)
            Divider().padding(.leading, 30)
            // A window recording shows only that window, so the click overlay can't appear in it.
            OptionRow(icon: "cursorarrow.click", title: L("opt.clicks"), isOn: $prefs.showClicks)
                .disabled(!clicksAvailable)
                .opacity(clicksAvailable ? 1 : 0.45)
                .help(prefs.mode == .window ? L("opt.clicks.window") : "")
            Divider().padding(.leading, 30)
            OptionRow(icon: "speaker.wave.2", title: L("opt.system"), isOn: $prefs.systemAudio)
            Divider().padding(.leading, 30)
            OptionRow(icon: "mic", title: L("opt.mic"), isOn: $prefs.microphone) {
                if prefs.microphone {
                    Picker("", selection: $prefs.micID) {
                        Text(L("mic.default")).tag("")
                        ForEach(model.microphones) { m in
                            Text(m.name).tag(m.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 120)
                }
            }
        }
        .padding(.horizontal, 12)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var quality: some View {
        HStack {
            Text(L("quality")).foregroundStyle(.secondary)
            Spacer()
            Picker("", selection: $prefs.quality) {
                Text(L("quality.compact")).tag(Quality.compact)
                Text(L("quality.high")).tag(Quality.high)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .font(.callout)
        .padding(.horizontal, 4)
    }

    private var recordButton: some View {
        Button(action: actions.record) {
            HStack(spacing: 8) {
                Image(systemName: "record.circle.fill")
                Text(L("record")).fontWeight(.semibold)
                if let s = hotKeys.shortcuts[.toggle] {
                    Text(s.label).opacity(0.75)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 28)
        }
        .controlSize(.large)
        .tint(.red)
        .prominentGlassButton()
        .disabled(model.phase != .idle)
    }

    private func lastRow(_ last: RecordingInfo) -> some View {
        HStack(spacing: 8) {
            Button(action: actions.openLast) {
                Text(LF("last.summary", last.whenText, Format.duration(last.duration), bytes(last.size)))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(L("last.all"), action: actions.openFolder)
                .buttonStyle(.link)
        }
        .font(.caption)
        .padding(.horizontal, 4)
    }
}

private struct ModeTile: View {
    let title: String
    let icon: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.callout.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct OptionRow<Accessory: View>: View {
    let icon: String
    let title: String
    @Binding var isOn: Bool
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(.secondary)
            Text(title)
            Spacer(minLength: 4)
            accessory()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(height: 38)
    }
}

extension OptionRow where Accessory == EmptyView {
    init(icon: String, title: String, isOn: Binding<Bool>) {
        self.init(icon: icon, title: title, isOn: isOn, accessory: { EmptyView() })
    }
}
