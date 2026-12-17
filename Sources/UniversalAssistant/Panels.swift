import AppKit
import SwiftUI

/// Chat panel: floats above all apps and full-screen spaces without stealing app activation.
final class FloatingPanel: NSPanel {
    init<V: View>(content: V) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isFloatingPanel = true
        hidesOnDeactivate = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        contentView = NSHostingView(rootView: content)
        if let v = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: v.maxX - frame.width - 70, y: v.maxY - frame.height - 20))
        }
        setFrameAutosaveName("UAChatPanel")
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }   // Esc closes

    /// Opens on the screen under the mouse (multi-monitor).
    func showNearMouse() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        if !screen.visibleFrame.intersects(frame) {
            let v = screen.visibleFrame
            setFrameOrigin(NSPoint(x: v.maxX - frame.width - 20, y: v.maxY - frame.height - 20))
        }
        makeKeyAndOrderFront(nil)
    }
}

/// Small draggable floating icon. Click toggles the chat; on release it snaps to the nearest screen edge.
final class BubblePanel: NSPanel {
    init(onClick: @escaping () -> Void) {
        let size: CGFloat = 44
        let v = NSScreen.main!.visibleFrame
        super.init(contentRect: NSRect(x: v.maxX - size - 8, y: v.midY, width: size, height: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        contentView = BubbleView(onClick: onClick)
        setFrameAutosaveName("UABubble")
    }
}

final class BubbleView: NSView {
    let onClick: () -> Void
    private var dragOffset: NSPoint?
    private var dragged = false

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        wantsLayer = true
        layer?.cornerRadius = 22
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Sabai")!)
        icon.contentTintColor = .white
        icon.frame = bounds.insetBy(dx: 11, dy: 11)
        addSubview(icon)
        toolTip = "Sabai (⌥Space)"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with e: NSEvent) { dragOffset = e.locationInWindow; dragged = false }

    override func mouseDragged(with e: NSEvent) {
        guard let w = window, let off = dragOffset else { return }
        let p = NSEvent.mouseLocation
        w.setFrameOrigin(NSPoint(x: p.x - off.x, y: p.y - off.y))
        dragged = true
    }

    override func mouseUp(with e: NSEvent) {
        if dragged { snapToEdge() } else { onClick() }
    }

    private func snapToEdge() {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        let v = screen.visibleFrame
        var f = w.frame
        f.origin.x = (f.midX < v.midX) ? v.minX + 8 : v.maxX - f.width - 8
        f.origin.y = min(max(f.origin.y, v.minY + 8), v.maxY - f.height - 8)
        w.animator().setFrame(f, display: true)
    }
}
