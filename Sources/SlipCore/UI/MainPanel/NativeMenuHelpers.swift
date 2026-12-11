import AppKit
import SwiftUI

/// NSMenuItem subclass that executes a Swift closure directly without requiring Obj-C target boilerplate.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(
        title: String,
        isChecked: Bool = false,
        isDestructive: Bool = false,
        handler: @escaping () -> Void
    ) {
        self.handler = handler
        super.init(title: title, action: #selector(handleInvoke), keyEquivalent: "")
        self.target = self
        self.state = isChecked ? .on : .off
        if isDestructive {
            self.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.foregroundColor: NSColor.systemRed]
            )
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleInvoke() {
        handler()
    }
}

/// Transparent overlay that intercepts ONLY right-click (and Ctrl+click) events and displays a native NSMenu.
/// Left-clicks, drags, hovers, and scroll wheel events pass straight through to SwiftUI untouched.
/// Works reliably inside `.nonactivatingPanel` windows over other apps' Full-Screen Spaces.
struct NativeRightClickMenuOverlay: NSViewRepresentable {
    let onBeforeShow: () -> Void
    let onAfterHide: () -> Void
    let menuBuilder: () -> NSMenu

    func makeNSView(context: Context) -> RightClickInterceptorView {
        let view = RightClickInterceptorView()
        view.onBeforeShow = onBeforeShow
        view.onAfterHide = onAfterHide
        view.menuBuilder = menuBuilder
        return view
    }

    func updateNSView(_ nsView: RightClickInterceptorView, context: Context) {
        nsView.onBeforeShow = onBeforeShow
        nsView.onAfterHide = onAfterHide
        nsView.menuBuilder = menuBuilder
    }
}

final class RightClickInterceptorView: NSView {
    var onBeforeShow: (() -> Void)?
    var onAfterHide: (() -> Void)?
    var menuBuilder: (() -> NSMenu)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContextClick = event.type == .rightMouseDown
            || event.type == .rightMouseUp
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func rightMouseDown(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        presentMenu(at: localPoint)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            let localPoint = convert(event.locationInWindow, from: nil)
            presentMenu(at: localPoint)
        } else {
            super.mouseDown(with: event)
        }
    }

    private func presentMenu(at point: NSPoint) {
        guard let menu = menuBuilder?() else { return }
        onBeforeShow?()
        menu.popUp(positioning: nil, at: point, in: self)
        DispatchQueue.main.async { [weak self] in
            self?.onAfterHide?()
        }
    }
}

/// Captures an underlying NSView anchor so a SwiftUI button can pop up a native NSMenu right beside it,
/// working reliably inside `.nonactivatingPanel` windows over Full-Screen Spaces.
final class MenuAnchorBox {
    weak var view: NSView?

    func popUp(
        menu: NSMenu,
        onBeforeShow: () -> Void,
        onAfterHide: @escaping () -> Void
    ) {
        guard let anchor = view else { return }
        onBeforeShow()
        let point = anchor.isFlipped
            ? NSPoint(x: 0, y: anchor.bounds.maxY + 4)
            : NSPoint(x: 0, y: -4)
        menu.popUp(positioning: nil, at: point, in: anchor)
        DispatchQueue.main.async {
            onAfterHide()
        }
    }
}

struct MenuAnchorCaptureView: NSViewRepresentable {
    let box: MenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}
