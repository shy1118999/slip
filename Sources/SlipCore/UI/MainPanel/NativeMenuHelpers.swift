import AppKit
import SwiftUI

public enum FloatingMenuEntry: Identifiable {
    case sectionHeader(id: String = UUID().uuidString, title: String)
    case item(
        id: String = UUID().uuidString,
        title: String,
        systemImage: String? = nil,
        isChecked: Bool = false,
        isDestructive: Bool = false,
        action: () -> Void
    )
    case submenu(
        id: String = UUID().uuidString,
        title: String,
        systemImage: String? = nil,
        children: [FloatingMenuEntry]
    )
    case separator(id: String = UUID().uuidString)

    public var id: String {
        switch self {
        case .sectionHeader(let id, _): return id
        case .item(let id, _, _, _, _, _): return id
        case .submenu(let id, _, _, _): return id
        case .separator(let id): return id
        }
    }
}

private final class FloatingMenuState: ObservableObject {
    @Published var activeSubmenuId: String? = nil
}

/// Sleek, zero-track Liquid Glass overlay scroller for floating menus.
private final class LiquidGlassOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Intentionally empty: zero opaque track/gutter on Liquid Glass
    }

    override func drawKnob() {
        let knobRect = rect(for: .knob)
        guard knobRect.height > 4 else { return }
        let width: CGFloat = 4.0
        let x = knobRect.maxX - width - 2.5
        let insetRect = NSRect(
            x: x,
            y: knobRect.minY + 3,
            width: width,
            height: max(18, knobRect.height - 6)
        )
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = isDark
            ? NSColor.white.withAlphaComponent(0.36)
            : NSColor.black.withAlphaComponent(0.24)
        color.setFill()
        NSBezierPath(roundedRect: insetRect, xRadius: width / 2, yRadius: width / 2).fill()
    }
}

private final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}

private final class FlippedHostingContainer: NSView {
    override var isFlipped: Bool { true }
}

/// Native AppKit `NSScrollView` wrapper for 120fps momentum scrolling with Liquid Glass overlay scroller.
private struct LiquidGlassMenuScrollView<Content: View>: NSViewRepresentable {
    let contentWidth: CGFloat
    let contentHeight: CGFloat
    let content: Content

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = FlippedClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScroller = LiquidGlassOverlayScroller()
        scrollView.automaticallyAdjustsContentInsets = false

        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)

        let container = FlippedHostingContainer(frame: NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight))
        container.addSubview(hosting)
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width]

        scrollView.documentView = container
        context.coordinator.hostingView = hosting
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        if let hosting = context.coordinator.hostingView {
            hosting.rootView = content
            hosting.frame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
        }
        scrollView.documentView?.frame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var hostingView: NSHostingView<Content>?
    }
}

/// A full-screen-Space-safe floating menu built on `NSPanel` (`.nonactivatingPanel` + `.fullScreenAuxiliary`
/// + `.level = .popUpMenu`). Unlike AppKit `NSMenu`, this ALWAYS renders cleanly above other apps'
/// native Full-Screen Spaces without activating the app or switching Spaces.
public final class FloatingMenuPanelController {
    public static let shared = FloatingMenuPanelController()

    private var panel: NSPanel?
    private var submenuPanel: NSPanel?
    private var menuState = FloatingMenuState()
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var onDidDismiss: ((Bool) -> Void)?

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    private init() {}

    public func show(
        entries: [FloatingMenuEntry],
        at screenPoint: NSPoint,
        preferredWidth: CGFloat = 216,
        onWillShow: (() -> Void)? = nil,
        onDidDismiss: ((Bool) -> Void)? = nil
    ) {
        dismiss(clickedOutside: false)
        guard !entries.isEmpty else { return }

        self.onDidDismiss = onDidDismiss
        self.menuState = FloatingMenuState()
        onWillShow?()

        let p = makePanel(
            entries: entries,
            preferredWidth: preferredWidth,
            maxHeight: 440,
            menuState: menuState,
            isSubmenu: false,
            onExecute: { [weak self] action in
                self?.dismiss(clickedOutside: false)
                DispatchQueue.main.async {
                    action()
                }
            },
            onOpenSubmenu: { [weak self] submenuId, children, rowScreenRect in
                self?.showSubmenu(id: submenuId, entries: children, anchoredTo: rowScreenRect)
            },
            onCloseSubmenu: { [weak self] in
                self?.dismissSubmenu()
            }
        )
        let origin = clampedOrigin(for: p.frame.size, anchor: screenPoint)
        p.setFrame(NSRect(origin: origin, size: p.frame.size), display: true)
        p.orderFrontRegardless()

        self.panel = p
        installDismissMonitors()
    }

    private func showSubmenu(id: String, entries: [FloatingMenuEntry], anchoredTo rowScreenRect: NSRect) {
        guard let parentPanel = panel, parentPanel.isVisible else { return }
        if menuState.activeSubmenuId == id, submenuPanel?.isVisible == true {
            return
        }
        dismissSubmenu()
        guard !entries.isEmpty else { return }

        menuState.activeSubmenuId = id

        let sub = makePanel(
            entries: entries,
            preferredWidth: 196,
            maxHeight: 340,
            menuState: FloatingMenuState(),
            isSubmenu: true,
            onExecute: { [weak self] action in
                self?.dismiss(clickedOutside: false)
                DispatchQueue.main.async {
                    action()
                }
            },
            onOpenSubmenu: { _, _, _ in },
            onCloseSubmenu: {}
        )
        let subSize = sub.frame.size

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(parentPanel.frame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let bounds = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 10

        // Expand to the right of the parent menu; flip to the left only if right edge overflows screen
        var x = parentPanel.frame.maxX - 4
        if x + subSize.width > bounds.maxX - margin {
            x = parentPanel.frame.minX - subSize.width + 4
        }
        x = min(max(x, bounds.minX + margin), bounds.maxX - subSize.width - margin)

        // Align top of submenu with the hovered row (6pt top padding offset)
        var y = rowScreenRect.maxY + 6 - subSize.height
        y = min(max(y, bounds.minY + margin), bounds.maxY - subSize.height - margin)

        sub.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: subSize), display: true)
        sub.orderFrontRegardless()
        self.submenuPanel = sub
    }

    private func dismissSubmenu() {
        menuState.activeSubmenuId = nil
        if let sub = submenuPanel {
            sub.orderOut(nil)
            submenuPanel = nil
        }
    }

    public func dismiss(clickedOutside: Bool = false) {
        removeDismissMonitors()
        dismissSubmenu()
        let callback = onDidDismiss
        onDidDismiss = nil
        if let p = panel {
            p.orderOut(nil)
            panel = nil
        }
        if let callback {
            DispatchQueue.main.async {
                callback(clickedOutside)
            }
        }
    }

    private func makePanel(
        entries: [FloatingMenuEntry],
        preferredWidth: CGFloat,
        maxHeight: CGFloat,
        menuState: FloatingMenuState,
        isSubmenu: Bool,
        onExecute: @escaping (@escaping () -> Void) -> Void,
        onOpenSubmenu: @escaping (String, [FloatingMenuEntry], NSRect) -> Void,
        onCloseSubmenu: @escaping () -> Void
    ) -> NSPanel {
        // Measure exact intrinsic content size without ScrollView so there is ZERO bottom blank space
        let measureView = FloatingMenuContentView(
            entries: entries,
            preferredWidth: preferredWidth,
            maxHeight: maxHeight,
            needsScrolling: false,
            measuredContentHeight: 0,
            menuState: menuState,
            isSubmenu: isSubmenu,
            onExecute: onExecute,
            onOpenSubmenu: onOpenSubmenu,
            onCloseSubmenu: onCloseSubmenu
        )
        let measureHost = NSHostingView(rootView: measureView)
        measureHost.layoutSubtreeIfNeeded()
        let exactSize = measureHost.fittingSize

        let width = max(preferredWidth, min(ceil(exactSize.width), 320))
        let exactHeight = max(ceil(exactSize.height), 36)
        let needsScrolling = exactHeight > maxHeight
        let finalHeight = needsScrolling ? maxHeight : exactHeight

        let finalView = FloatingMenuContentView(
            entries: entries,
            preferredWidth: width,
            maxHeight: finalHeight,
            needsScrolling: needsScrolling,
            measuredContentHeight: exactHeight,
            menuState: menuState,
            isSubmenu: isSubmenu,
            onExecute: onExecute,
            onOpenSubmenu: onOpenSubmenu,
            onCloseSubmenu: onCloseSubmenu
        )
        let hosting = NSHostingView(rootView: finalView)

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: finalHeight),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = hosting
        return p
    }

    private func clampedOrigin(for size: NSSize, anchor: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first(where: { NSMouseInRect(anchor, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let bounds = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 10

        var x = anchor.x
        if x + size.width > bounds.maxX - margin {
            x = max(bounds.minX + margin, anchor.x - size.width)
        }
        x = min(max(x, bounds.minX + margin), bounds.maxX - size.width - margin)

        // Default: pop upward if near bottom (clipboard dock sits at screen bottom), else downward
        var y = anchor.y - size.height
        if y < bounds.minY + margin {
            y = anchor.y + 4
        }
        y = min(max(y, bounds.minY + margin), bounds.maxY - size.height - margin)

        return NSPoint(x: x, y: y)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            let screenLoc = NSEvent.mouseLocation
            let insideMain = panel.frame.contains(screenLoc)
            let insideSub = self.submenuPanel?.frame.contains(screenLoc) ?? false
            if !insideMain && !insideSub {
                self.dismiss(clickedOutside: false)
            }
            return event
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel?.isVisible == true else { return }
            self.dismiss(clickedOutside: true)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isVisible == true else { return event }
            if event.keyCode == 53 { // Escape
                self.dismiss(clickedOutside: false)
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
    }
}

private struct FloatingMenuContentView: View {
    let entries: [FloatingMenuEntry]
    let preferredWidth: CGFloat
    let maxHeight: CGFloat
    let needsScrolling: Bool
    let measuredContentHeight: CGFloat
    @ObservedObject var menuState: FloatingMenuState
    let isSubmenu: Bool
    let onExecute: (@escaping () -> Void) -> Void
    let onOpenSubmenu: (String, [FloatingMenuEntry], NSRect) -> Void
    let onCloseSubmenu: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var entriesStack: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(entries) { entry in
                entryView(entry)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, needsScrolling ? 10 : 6)
        .padding(.vertical, 6)
    }

    var body: some View {
        Group {
            if needsScrolling {
                LiquidGlassMenuScrollView(
                    contentWidth: preferredWidth,
                    contentHeight: measuredContentHeight,
                    content: entriesStack.frame(width: preferredWidth, alignment: .leading)
                )
                .frame(width: preferredWidth, height: maxHeight)
            } else {
                entriesStack
                    .frame(minWidth: preferredWidth)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(
            ZStack {
                VisualEffectBlurView(material: .menu, blendingMode: .behindWindow, state: .active)
                (colorScheme == .dark ? Color.black.opacity(0.18) : Color.white.opacity(0.45))
                    .allowsHitTesting(false)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12),
                    lineWidth: 0.8
                )
        )
    }

    @ViewBuilder
    private func entryView(_ entry: FloatingMenuEntry) -> some View {
        switch entry {
        case .sectionHeader(_, let title):
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 5)
                .padding(.bottom, 2)

        case .separator:
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 0.6)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)

        case .item(_, let title, let systemImage, let isChecked, let isDestructive, let action):
            FloatingMenuRow(
                title: title,
                systemImage: systemImage,
                isChecked: isChecked,
                isDestructive: isDestructive,
                isSubmenuActive: false,
                hasSubmenu: false,
                onHoverEnter: {
                    if !isSubmenu {
                        onCloseSubmenu()
                    }
                },
                onTap: { _ in
                    onExecute(action)
                }
            )

        case .submenu(let id, let title, let systemImage, let children):
            FloatingMenuRow(
                title: title,
                systemImage: systemImage,
                isChecked: false,
                isDestructive: false,
                isSubmenuActive: menuState.activeSubmenuId == id,
                hasSubmenu: true,
                onHoverEnterWithRect: { screenRect in
                    onOpenSubmenu(id, children, screenRect)
                },
                onTap: { screenRect in
                    onOpenSubmenu(id, children, screenRect)
                }
            )
        }
    }
}

private struct FloatingMenuRow: View {
    let title: String
    let systemImage: String?
    let isChecked: Bool
    let isDestructive: Bool
    let isSubmenuActive: Bool
    let hasSubmenu: Bool
    var onHoverEnter: (() -> Void)? = nil
    var onHoverEnterWithRect: ((NSRect) -> Void)? = nil
    let onTap: (NSRect) -> Void

    @State private var isHovered = false
    @State private var anchorBox = MenuAnchorBox()

    private var isHighlighted: Bool {
        isHovered || isSubmenuActive
    }

    var body: some View {
        HStack(spacing: 7) {
            if isChecked {
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .frame(width: 13)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 13)
            } else {
                Color.clear.frame(width: 13, height: 1)
            }

            Text(title)
                .font(.system(size: 12.5, weight: .regular))
                .lineLimit(1)

            Spacer(minLength: 10)

            if hasSubmenu {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isHighlighted ? .white.opacity(0.9) : .secondary)
            }
        }
        .foregroundColor(foregroundColor)
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 5.5)
        .background(
            ZStack {
                MenuAnchorCaptureView(box: anchorBox)
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHighlighted ? (isDestructive ? Color.red.opacity(0.85) : Color.accentColor) : Color.clear)
            }
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                onHoverEnter?()
                if let onHoverEnterWithRect {
                    onHoverEnterWithRect(currentScreenRect())
                }
            }
        }
        .onTapGesture {
            onTap(currentScreenRect())
        }
    }

    private func currentScreenRect() -> NSRect {
        if let v = anchorBox.view, let win = v.window {
            let rectInWin = v.convert(v.bounds, to: nil)
            return win.convertToScreen(rectInWin)
        }
        let loc = NSEvent.mouseLocation
        return NSRect(x: loc.x, y: loc.y, width: 1, height: 1)
    }

    private var foregroundColor: Color {
        if isHighlighted { return .white }
        if isDestructive { return .red }
        return .primary
    }
}

/// Transparent overlay that intercepts ONLY right-click (and Ctrl+click) events and shows `FloatingMenuPanelController`.
/// Left-clicks, drags, hovers, and scroll wheel events pass straight through to SwiftUI untouched.
struct NativeRightClickMenuOverlay: NSViewRepresentable {
    let onBeforeShow: () -> Void
    let onAfterHide: (Bool) -> Void
    let entriesBuilder: () -> [FloatingMenuEntry]

    func makeNSView(context: Context) -> RightClickInterceptorView {
        let view = RightClickInterceptorView()
        view.onBeforeShow = onBeforeShow
        view.onAfterHide = onAfterHide
        view.entriesBuilder = entriesBuilder
        return view
    }

    func updateNSView(_ nsView: RightClickInterceptorView, context: Context) {
        nsView.onBeforeShow = onBeforeShow
        nsView.onAfterHide = onAfterHide
        nsView.entriesBuilder = entriesBuilder
    }
}

final class RightClickInterceptorView: NSView {
    var onBeforeShow: (() -> Void)?
    var onAfterHide: ((Bool) -> Void)?
    var entriesBuilder: (() -> [FloatingMenuEntry])?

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
        presentMenu()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            presentMenu()
        } else {
            super.mouseDown(with: event)
        }
    }

    private func presentMenu() {
        guard let entries = entriesBuilder?(), !entries.isEmpty else { return }
        FloatingMenuPanelController.shared.show(
            entries: entries,
            at: NSEvent.mouseLocation,
            onWillShow: onBeforeShow,
            onDidDismiss: onAfterHide
        )
    }
}

/// Captures an underlying NSView anchor so a SwiftUI button can open `FloatingMenuPanelController`
/// directly anchored to the button's screen coordinates.
final class MenuAnchorBox {
    weak var view: NSView?

    func popUp(
        entries: [FloatingMenuEntry],
        preferredWidth: CGFloat = 210,
        onBeforeShow: @escaping () -> Void,
        onAfterHide: @escaping (Bool) -> Void
    ) {
        let screenPoint: NSPoint
        if let anchor = view, let window = anchor.window {
            let rectInWindow = anchor.convert(anchor.bounds, to: nil)
            let rectOnScreen = window.convertToScreen(rectInWindow)
            screenPoint = NSPoint(x: rectOnScreen.maxX, y: rectOnScreen.maxY + 6)
        } else {
            screenPoint = NSEvent.mouseLocation
        }

        FloatingMenuPanelController.shared.show(
            entries: entries,
            at: screenPoint,
            preferredWidth: preferredWidth,
            onWillShow: onBeforeShow,
            onDidDismiss: onAfterHide
        )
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
