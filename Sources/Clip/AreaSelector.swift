import AppKit
import SwiftUI
import ClipKit

/// Full-screen overlay where the user drags out the area to record.
/// Drag outside the frame – a new area; inside – move it; at a corner – resize.
@MainActor
final class AreaSelector {
    private var panel: SelectionPanel?
    private var completion: ((CGRect?) -> Void)?

    var isActive: Bool { panel != nil }

    /// `initial` and the result are in the screen's local coordinates (points, origin bottom left).
    /// `quality` decides the size shown in the frame: the size the video will actually have.
    func run(on screen: NSScreen, initial: CGRect?, quality: Quality, completion: @escaping (CGRect?) -> Void) {
        cancel()
        self.completion = completion
        let p = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        p.setFrame(screen.frame, display: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.sharingType = .none
        let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.scale = quality.scale(backingScale: screen.backingScaleFactor)
        view.area = initial
        view.onFinish = { [weak self] rect in self?.finish(rect) }
        p.contentView = view
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(view)
        view.layoutBar()
    }

    func cancel() {
        finish(nil)
    }

    private func finish(_ rect: CGRect?) {
        let c = completion
        completion = nil
        panel?.orderOut(nil)
        panel = nil
        c?(rect)
    }
}

final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class SelectionView: NSView {
    var area: CGRect? { didSet { needsDisplay = true } }
    var scale: CGFloat = 2
    var onFinish: ((CGRect?) -> Void)?

    private enum Drag {
        case none
        case creating(start: CGPoint)
        case moving(last: CGPoint)
        case resizing(anchor: CGPoint)
    }
    private var drag: Drag = .none
    private var before: CGRect?
    private lazy var bar: NSHostingView<SelectionBar> = {
        let h = NSHostingView(rootView: SelectionBar(onCancel: { [weak self] in self?.onFinish?(nil) },
                                                     onRecord: { [weak self] in self?.confirm() }))
        addSubview(h)
        return h
    }()

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func confirm() {
        guard let a = area, a.width >= 16, a.height >= 16 else { return }
        onFinish?(a)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.4).setFill()
        bounds.fill()
        defer { drawHint() }   // last, so the cleared area can't cut through it
        guard let a = area, a.width > 0, a.height > 0 else { return }
        NSColor.clear.setFill()
        a.fill(using: .copy)
        NSColor.white.withAlphaComponent(0.06).setFill()
        a.fill(using: .sourceOver)

        let border = NSBezierPath(rect: a.insetBy(dx: -0.75, dy: -0.75))
        border.lineWidth = 1.5
        NSColor.white.setStroke()
        border.stroke()

        for c in corners(of: a) {
            let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
            NSColor.white.setFill()
            dot.fill()
        }

        let label = "\(Geometry.evenPixels(a.width * scale)) × \(Geometry.evenPixels(a.height * scale))"
        drawPill(label, center: CGPoint(x: a.midX, y: a.midY))
    }

    /// Instruction at the top of the screen (below the menu bar), always visible.
    private func drawHint() {
        let hasArea = (area?.width ?? 0) >= 16 && (area?.height ?? 0) >= 16
        let text = hasArea ? L("select.hint.adjust") : L("select.hint")
        drawPill(text, center: CGPoint(x: bounds.midX, y: bounds.maxY - 70), size: 15)
    }

    private func drawPill(_ text: String, center: CGPoint, size: CGFloat = 13) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let r = NSRect(x: center.x - size.width / 2 - 10, y: center.y - size.height / 2 - 4,
                       width: size.width + 20, height: size.height + 8)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: r.minX + 10, y: r.minY + 4), withAttributes: attrs)
    }

    private func corners(of r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    // MARK: The Cancel / Record bar

    func layoutBar() {
        guard let a = area, a.width >= 16, a.height >= 16, case .none = drag else {
            bar.isHidden = true
            return
        }
        let size = bar.fittingSize
        var origin = CGPoint(x: a.midX - size.width / 2, y: a.minY - size.height - 12)
        if origin.y < 8 { origin.y = a.maxY + 12 }                       // no room below – above
        if origin.y + size.height > bounds.maxY - 8 { origin.y = a.minY + 12 }  // no room either – inside
        origin.x = min(max(origin.x, 8), bounds.maxX - size.width - 8)
        bar.frame = NSRect(origin: origin, size: size)
        bar.isHidden = false
    }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        before = area
        if let a = area {
            if let corner = corners(of: a).first(where: { hypot($0.x - p.x, $0.y - p.y) <= 12 }) {
                let anchor = CGPoint(x: corner.x == a.minX ? a.maxX : a.minX,
                                     y: corner.y == a.minY ? a.maxY : a.minY)
                drag = .resizing(anchor: anchor)
            } else if a.contains(p) {
                drag = .moving(last: p)
            } else {
                drag = .creating(start: p)
            }
        } else {
            drag = .creating(start: p)
        }
        bar.isHidden = true
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        switch drag {
        case .creating(let start), .resizing(let start):
            area = Geometry.rect(from: start, to: p, in: bounds)
        case .moving(let last):
            if let a = area {
                area = Geometry.move(a, by: CGVector(dx: p.x - last.x, dy: p.y - last.y), in: bounds)
            }
            drag = .moving(last: p)
        case .none:
            break
        }
    }

    override func mouseUp(with e: NSEvent) {
        if case .creating = drag, let a = area, a.width < 16 || a.height < 16 {
            area = before   // a click, not a drag: keep what was there
        }
        drag = .none
        layoutBar()
    }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53: onFinish?(nil)          // Esc
        case 36, 76: confirm()           // Return, Enter
        default: super.keyDown(with: e)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onFinish?(nil)
    }
}

private struct SelectionBar: View {
    let onCancel: () -> Void
    let onRecord: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(L("select.cancel"), action: onCancel)
                .controlSize(.large)
                .glassButton()
            Button(action: onRecord) {
                Label(L("record"), systemImage: "record.circle.fill")
            }
            .controlSize(.large)
            .tint(.red)
            .prominentGlassButton()
            .keyboardShortcut(.defaultAction)
        }
        .padding(6)
        .glassCapsule()
        .fixedSize()
    }
}

/// Thin frame around the recorded area. Clip's own windows are left out of the recording.
@MainActor
final class AreaFrame {
    private var window: NSWindow?

    func show(_ globalRect: CGRect) {
        hide()
        let r = globalRect.insetBy(dx: -3, dy: -3)
        let w = NSWindow(contentRect: r, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.sharingType = .none
        w.contentView = FrameView(frame: NSRect(origin: .zero, size: r.size))
        w.orderFrontRegardless()
        window = w
    }

    /// Grey dashes while the recording is paused.
    func setPaused(_ paused: Bool) {
        guard let v = window?.contentView as? FrameView else { return }
        v.paused = paused
        v.needsDisplay = true
    }

    func hide() {
        window?.orderOut(nil)
        window = nil
    }

    private final class FrameView: NSView {
        var paused = false
        override func draw(_ dirtyRect: NSRect) {
            let p = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            p.lineWidth = 2
            p.setLineDash([6, 4], count: 2, phase: 0)
            (paused ? NSColor.systemGray : NSColor.systemRed).withAlphaComponent(0.85).setStroke()
            p.stroke()
        }
    }
}
