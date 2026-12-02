import AppKit
import ClipKit

/// A window that can be recorded, as macOS lists it (front to back).
struct PickableWindow: Equatable {
    let id: CGWindowID
    let owner: String
    /// Frame in AppKit global coordinates (points, origin at the bottom left of the main screen).
    let frame: CGRect
}

/// Dims every screen, highlights the window under the pointer, and returns the one clicked.
@MainActor
final class WindowPicker {
    private var panels: [NSPanel] = []
    private var completion: ((PickableWindow?) -> Void)?
    private var windows: [PickableWindow] = []
    private var hovered: PickableWindow? {
        didSet { if hovered != oldValue { panels.forEach { $0.contentView?.needsDisplay = true } } }
    }
    private var moveMonitor: Any?

    /// `quality` decides the size shown on a window: the size the video will actually have.
    func run(quality: Quality, completion: @escaping (PickableWindow?) -> Void) {
        cancel()
        self.completion = completion
        windows = Self.listWindows()
        for screen in NSScreen.screens {
            let p = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
            p.setFrame(screen.frame, display: false)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.acceptsMouseMovedEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.sharingType = .none
            let v = PickerView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.picker = self
            v.screenFrame = screen.frame
            v.scale = quality.scale(backingScale: screen.backingScaleFactor)
            p.contentView = v
            panels.append(p)
            p.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        if let under = panels.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? panels.first {
            under.makeKeyAndOrderFront(nil)
            under.makeFirstResponder(under.contentView)
        }
        moveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in
            self?.update()
            return e
        }
        update()
    }

    func cancel() { finish(nil) }

    fileprivate func update() {
        hovered = window(at: NSEvent.mouseLocation)
    }

    fileprivate var current: PickableWindow? { hovered }

    fileprivate func click() {
        update()
        if let w = hovered { finish(w) }
    }

    fileprivate func finish(_ w: PickableWindow?) {
        let c = completion
        completion = nil
        if let m = moveMonitor { NSEvent.removeMonitor(m) }
        moveMonitor = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        hovered = nil
        c?(w)
    }

    private func window(at p: CGPoint) -> PickableWindow? {
        windows.first { $0.frame.contains(p) }
    }

    /// Normal app windows on screen, front to back, without Clip's own.
    static func listWindows() -> [PickableWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return info.compactMap { d in
            guard (d[kCGWindowLayer as String] as? Int) == 0,
                  (d[kCGWindowOwnerPID as String] as? Int32) != me,
                  (d[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let id = d[kCGWindowNumber as String] as? Int,
                  let b = d[kCGWindowBounds as String] as? [String: Any],
                  let cg = CGRect(dictionaryRepresentation: b as CFDictionary),
                  cg.width >= 40, cg.height >= 40 else { return nil }
            let owner = d[kCGWindowOwnerName as String] as? String ?? ""
            // CoreGraphics: origin at the top left of the main screen, y down.
            let frame = CGRect(x: cg.minX, y: mainHeight - cg.maxY, width: cg.width, height: cg.height)
            return PickableWindow(id: CGWindowID(id), owner: owner, frame: frame)
        }
    }
}

private final class PickerView: NSView {
    weak var picker: WindowPicker?
    var screenFrame: CGRect = .zero
    var scale: CGFloat = 2

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) { picker?.update() }
    override func mouseDown(with event: NSEvent) { picker?.click() }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { picker?.finish(nil) } else { super.keyDown(with: e) }
    }

    override func cancelOperation(_ sender: Any?) { picker?.finish(nil) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()

        if let w = picker?.current, w.frame.intersects(screenFrame) {
            let r = w.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
            let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 3
            path.stroke()
            if screenFrame.contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) || r.intersection(bounds).width > 200 {
                let center = CGPoint(x: r.intersection(bounds).midX, y: r.intersection(bounds).midY)
                drawCard(title: w.owner,
                         subtitle: "\(Geometry.evenPixels(w.frame.width * scale)) × \(Geometry.evenPixels(w.frame.height * scale))",
                         center: center)
            }
        }

        drawHint(L("window.hint"))
    }

    private func drawCard(title: String, subtitle: String, center: CGPoint) {
        let t: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                .foregroundColor: NSColor.labelColor]
        let s: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                                .foregroundColor: NSColor.secondaryLabelColor]
        let ts = (title as NSString).size(withAttributes: t)
        let ss = (subtitle as NSString).size(withAttributes: s)
        let w = max(ts.width, ss.width) + 36, h = ts.height + ss.height + 26
        let r = NSRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        NSColor.windowBackgroundColor.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16).fill()
        (title as NSString).draw(at: NSPoint(x: r.midX - ts.width / 2, y: r.maxY - 12 - ts.height), withAttributes: t)
        (subtitle as NSString).draw(at: NSPoint(x: r.midX - ss.width / 2, y: r.minY + 12), withAttributes: s)
    }

    private func drawHint(_ text: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium),
                                                    .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let r = NSRect(x: bounds.midX - size.width / 2 - 14, y: bounds.maxY - 70 - size.height / 2 - 6,
                       width: size.width + 28, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: r.minX + 14, y: r.minY + 6), withAttributes: attrs)
    }
}
