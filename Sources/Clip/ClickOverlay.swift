import AppKit
import QuartzCore

/// Transparent, click-through window over the recorded screen that draws a fading circle
/// on every mouse click. Unlike Clip's other windows it is included in the recording.
/// Global mouse monitors need no Accessibility permission.
@MainActor
final class ClickOverlay {
    private var window: NSWindow?
    private var monitors: [Any] = []
    private var screenFrame: CGRect = .zero

    /// CGWindowID of the overlay, to tell ScreenCaptureKit to keep it in the recording.
    var windowID: CGWindowID? {
        guard let w = window, w.windowNumber > 0 else { return nil }
        return CGWindowID(w.windowNumber)
    }

    func show(on screen: NSScreen) {
        hide()
        screenFrame = screen.frame
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.setFrame(screen.frame, display: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        w.contentView = view
        w.orderFrontRegardless()
        window = w

        let types: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: types, handler: { [weak self] e in
            let right = e.type == .rightMouseDown
            DispatchQueue.main.async { self?.ripple(at: NSEvent.mouseLocation, right: right) }
        }) {
            monitors.append(g)
        }
        // Clicks on Clip's own windows (e.g. its menu) don't reach the global monitor.
        if let l = NSEvent.addLocalMonitorForEvents(matching: types, handler: { [weak self] e in
            self?.ripple(at: NSEvent.mouseLocation, right: e.type == .rightMouseDown)
            return e
        }) {
            monitors.append(l)
        }
    }

    func hide() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        window?.orderOut(nil)
        window = nil
    }

    private func ripple(at global: CGPoint, right: Bool) {
        guard let layer = window?.contentView?.layer, screenFrame.contains(global) else { return }
        let p = CGPoint(x: global.x - screenFrame.minX, y: global.y - screenFrame.minY)
        let d: CGFloat = 44
        let circle = CAShapeLayer()
        circle.frame = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        circle.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: d, height: d), transform: nil)
        let tint = right ? NSColor.systemBlue : NSColor.systemYellow
        circle.fillColor = tint.withAlphaComponent(0.35).cgColor
        circle.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        circle.lineWidth = 2
        circle.shadowColor = NSColor.black.cgColor
        circle.shadowOpacity = 0.35
        circle.shadowRadius = 3
        circle.shadowOffset = .zero
        circle.opacity = 0
        layer.addSublayer(circle)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.45
        scale.toValue = 1.25
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 1.0, 1.0, 0.0]
        fade.keyTimes = [0, 0.12, 0.55, 1]
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.55
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { circle.removeFromSuperlayer() }
        circle.add(group, forKey: "ripple")
        CATransaction.commit()
    }
}
