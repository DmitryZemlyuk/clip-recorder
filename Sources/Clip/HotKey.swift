import AppKit
import Carbon.HIToolbox

/// A key combination: Carbon key code + Carbon modifiers, plus the label shown to the user.
struct Shortcut: Equatable {
    let keyCode: Int
    let modifiers: Int
    let label: String

    /// Stored as "keyCode|modifiers|label".
    var stored: String { "\(keyCode)|\(modifiers)|\(label)" }

    init(keyCode: Int, modifiers: Int, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }

    init?(stored: String) {
        let parts = stored.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let k = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        self.init(keyCode: k, modifiers: m, label: String(parts[2]))
    }

    /// From a key press. Needs ⌘, ⌥ or ⌃, so typing in other apps never triggers it.
    init?(event e: NSEvent) {
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard f.contains(.command) || f.contains(.option) || f.contains(.control) else { return nil }
        var mods = 0
        var text = ""
        if f.contains(.control) { mods |= controlKey; text += "⌃" }
        if f.contains(.option) { mods |= optionKey; text += "⌥" }
        if f.contains(.shift) { mods |= shiftKey; text += "⇧" }
        if f.contains(.command) { mods |= cmdKey; text += "⌘" }
        let code = Int(e.keyCode)
        guard let key = Shortcut.keyName(code: code, event: e) else { return nil }
        self.init(keyCode: code, modifiers: mods, label: text + key)
    }

    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    private static func keyName(code: Int, event: NSEvent) -> String? {
        if let n = named[code] { return n }
        if code == kVK_Escape { return nil }
        // The character on the key itself, in the current layout (Latin letters for ⌘ shortcuts).
        guard let s = event.charactersIgnoringModifiers?.uppercased(), let ch = s.first,
              !ch.isWhitespace, ch.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0xF700 }) else {
            return nil
        }
        return String(ch)
    }
}

enum HotKeyAction: UInt32, CaseIterable, Identifiable {
    case toggle = 1, pause, area, window, screen
    var id: UInt32 { rawValue }

    var defaultsKey: String { "hotkey.\(rawValue)" }

    var defaultShortcut: Shortcut? {
        switch self {
        case .toggle: return Shortcut(keyCode: kVK_ANSI_R, modifiers: cmdKey | optionKey | shiftKey, label: "⌥⇧⌘R")
        case .pause: return Shortcut(keyCode: kVK_ANSI_P, modifiers: cmdKey | optionKey | shiftKey, label: "⌥⇧⌘P")
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .toggle: return L("hotkey.toggle")
        case .pause: return L("hotkey.pause")
        case .area: return L("hotkey.area")
        case .window: return L("hotkey.window")
        case .screen: return L("hotkey.screen")
        }
    }
}

/// System-wide shortcuts through Carbon: they need no Accessibility permission.
final class HotKeyCenter: ObservableObject {
    static let shared = HotKeyCenter()

    /// Current shortcut per action (nil = none). Published for the Settings window and the popover.
    @Published private(set) var shortcuts: [HotKeyAction: Shortcut] = [:]
    var handler: ((HotKeyAction) -> Void)?

    private var refs: [HotKeyAction: EventHotKeyRef] = [:]
    private var installed = false
    private var suspended = false

    private init() {
        let d = UserDefaults.standard
        for a in HotKeyAction.allCases {
            if let s = d.string(forKey: a.defaultsKey) {
                shortcuts[a] = s.isEmpty ? nil : Shortcut(stored: s)
            } else {
                shortcuts[a] = a.defaultShortcut
            }
        }
    }

    func start() {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                if status == noErr, let action = HotKeyAction(rawValue: id.id) {
                    DispatchQueue.main.async { HotKeyCenter.shared.handler?(action) }
                }
                return noErr
            }, 1, &spec, nil, nil)
        }
        registerAll()
    }

    /// While a shortcut is being typed in Settings, existing ones must not fire.
    func suspend(_ on: Bool) {
        suspended = on
        if on { unregisterAll() } else { registerAll() }
    }

    enum SetResult { case ok, taken, duplicate(HotKeyAction) }

    /// Saves and registers a shortcut; nil clears it.
    @discardableResult
    func set(_ s: Shortcut?, for action: HotKeyAction) -> SetResult {
        if let s, let other = shortcuts.first(where: { $0.key != action && $0.value.keyCode == s.keyCode && $0.value.modifiers == s.modifiers })?.key {
            return .duplicate(other)
        }
        if let s {
            unregisterAll()   // our own registrations would make the test fail
            let free = canRegister(s)
            if !free { registerAll(); return .taken }
        }
        shortcuts[action] = s
        UserDefaults.standard.set(s?.stored ?? "", forKey: action.defaultsKey)
        if !suspended { registerAll() }
        return .ok
    }

    /// System shortcuts (Spotlight, screenshots, Mission Control…) that are switched on.
    private func isSystemShortcut(_ s: Shortcut) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let arr = list?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        let relevant = cmdKey | optionKey | shiftKey | controlKey
        return arr.contains { d in
            guard (d[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = d[kHISymbolicHotKeyCode as String] as? Int,
                  let mods = d[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            return code == s.keyCode && (mods & relevant) == (s.modifiers & relevant)
        }
    }

    /// Tries the combination once to see whether another app already owns it.
    private func canRegister(_ s: Shortcut) -> Bool {
        if isSystemShortcut(s) { return false }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x434C_5054), id: 99) // "CLPT"
        let status = RegisterEventHotKey(UInt32(s.keyCode), UInt32(s.modifiers), id, GetApplicationEventTarget(), 0, &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status == noErr
    }

    private func registerAll() {
        unregisterAll()
        guard !suspended else { return }
        for (action, shortcut) in shortcuts {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x434C_4950), id: action.rawValue) // "CLIP"
            let status = RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.modifiers), id,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs[action] = ref } else { NSLog("Clip: couldn't register \(shortcut.label) (\(status))") }
        }
    }

    private func unregisterAll() {
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }
}
