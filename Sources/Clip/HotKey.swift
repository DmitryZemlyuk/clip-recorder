import Carbon.HIToolbox

/// System-wide shortcut through Carbon: needs no Accessibility permission.
final class HotKey {
    private static var handler: (() -> Void)?
    private static var installed = false
    private var ref: EventHotKeyRef?

    init(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        HotKey.handler = action
        if !HotKey.installed {
            HotKey.installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.handler?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        let id = EventHotKeyID(signature: OSType(0x434C_4950), id: 1) // "CLIP"
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("Clip: couldn't register the shortcut (\(status))") }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
    }
}
