import AppKit
import SwiftUI
import Combine
import QuartzCore
import Carbon.HIToolbox

public final class SlipMainPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
}

public final class MainPanelController: NSObject, NSWindowDelegate {
    public let viewModel: MainPanelViewModel
    internal let panel: SlipMainPanel
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?
    private var screenCaptureObserver: NSObjectProtocol?
    private var spaceChangeObserver: NSObjectProtocol?
    private var bannerCancellable: AnyCancellable?
    private var searchFocusCancellable: AnyCancellable?
    private var firstResponderCancellable: AnyCancellable?
    private var pendingCollapseSearchSelectionToEnd: Bool = false
    private var isShowing: Bool = false
    private var animationGeneration: Int = 0
    private var lastClosedHistorySignature: String?

    public var isQuickLookOpen: (() -> Bool)?
    public var onWillHide: (() -> Void)?
    public var isVisible: Bool { panel.isVisible }

    public init(viewModel: MainPanelViewModel) {
        self.viewModel = viewModel
        self.panel = SlipMainPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: SlipDesign.panelHeight),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        // .statusBar (25) sits above the macOS Dock (20) and full-screen apps via .fullScreenAuxiliary,
        // while staying cleanly BELOW NSMenu / .popUpMenu (101) so context & filter menus always appear on top.
        panel.level = .statusBar
        // .moveToActiveSpace prevents macOS WindowServer from flashing the panel across Space swipes
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        applyScreenCaptureSetting()

        let hosting = NSHostingView(rootView: MainPanelView(viewModel: viewModel))
        hosting.wantsLayer = true
        hosting.layer?.masksToBounds = false
        panel.contentView = hosting

        viewModel.onHidePanel = { [weak self] in
            self?.hide(animated: true)
        }
        viewModel.onRefocusPanel = { [weak self] in
            self?.refocusPanel()
        }
        viewModel.getPreviousApp = { [weak self] in
            self?.previousApp
        }

        screenCaptureObserver = NotificationCenter.default.addObserver(
            forName: .slipScreenCaptureSettingChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyScreenCaptureSetting()
        }

        // Prevent Space-switch flicker: cleanly dismiss unpinned panel when user swipes Spaces
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isShowing, !self.viewModel.isPinnedWindow else { return }
            self.hide(animated: false)
        }

        bannerCancellable = viewModel.$showAccessibilityBanner
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] showBanner in
                guard let self, self.panel.isVisible else { return }
                let targetHeight = SlipDesign.panelHeight + (showBanner ? 40 : 0)
                var frame = self.panel.frame
                if abs(frame.height - targetHeight) > 0.5 {
                    frame.size.height = targetHeight
                    self.panel.setFrame(frame, display: true, animate: true)
                }
            }

        searchFocusCancellable = viewModel.$isSearchFocused
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] focused in
                guard let self, !focused else { return }
                self.pendingCollapseSearchSelectionToEnd = false
                if self.panel.firstResponder is NSTextView {
                    self.panel.makeFirstResponder(nil)
                }
            }

        firstResponderCancellable = panel.publisher(for: \.firstResponder)
            .sink { [weak self] responder in
                guard let self, self.pendingCollapseSearchSelectionToEnd, responder is NSTextView else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.collapseSearchSelectionToEndIfNeeded()
                }
            }
    }

    public func toggle() {
        if isShowing && panel.isVisible {
            hide(animated: true)
        } else {
            show()
        }
    }

    public func show() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }

        viewModel.refreshAccessibilityBanner()
        viewModel.reloadAll()
        viewModel.isSearchFocused = false
        let currentHistorySignature = viewModel.latestHistorySignature()
        let hasNewContent = (lastClosedHistorySignature == nil) || (currentHistorySignature != lastClosedHistorySignature)
        if hasNewContent {
            viewModel.focusedIndex = 0
            viewModel.selectedIds.removeAll()
            viewModel.requestScrollToStart()
        }

        guard let screen = targetScreen() else { return }
        // Flush to the absolute bottom of the screen, full screen width (covers Dock like Paste)
        let fullFrame = screen.frame
        let panelHeight = SlipDesign.panelHeight + (viewModel.showAccessibilityBanner ? 40 : 0)

        let targetFrame = NSRect(
            x: fullFrame.minX,
            y: fullFrame.minY,
            width: fullFrame.width,
            height: panelHeight
        )

        isShowing = true
        animationGeneration += 1

        // Set final frame ONCE before showing (zero per-frame SwiftUI relayout -> locked 120fps!)
        panel.setFrame(targetFrame, display: false)
        panel.alphaValue = 1.0

        if let layer = panel.contentView?.layer {
            layer.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 0.0
            layer.transform = CATransform3DMakeTranslation(0, -110, 0)
            CATransaction.commit()
        }

        panel.makeKeyAndOrderFront(nil)

        // Pure GPU CoreAnimation spring slide-up from bottom edge + opacity fade
        if let layer = panel.contentView?.layer {
            let slide = CASpringAnimation(keyPath: "transform")
            slide.fromValue = CATransform3DMakeTranslation(0, -110, 0)
            slide.toValue = CATransform3DIdentity
            slide.mass = 0.72
            slide.stiffness = 380
            slide.damping = 34
            slide.duration = slide.settlingDuration

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.14
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
            CATransaction.commit()

            layer.add(slide, forKey: "slipShowSlide")
            layer.add(fade, forKey: "slipShowFade")
        }

        installLocalKeyMonitor()
    }

    public func hide(animated: Bool = true) {
        guard panel.isVisible || isShowing else { return }
        FloatingMenuPanelController.shared.dismiss()
        lastClosedHistorySignature = viewModel.latestHistorySignature()
        viewModel.draggingClipId = nil
        pendingCollapseSearchSelectionToEnd = false
        if panel.firstResponder is NSTextView {
            panel.makeFirstResponder(nil)
        }
        // Set isShowing = false BEFORE onWillHide so QuickLook's onDidClose -> refocusPanel() sees the panel is hiding!
        isShowing = false
        animationGeneration += 1
        let gen = animationGeneration
        removeLocalKeyMonitor()
        onWillHide?()

        guard animated, let layer = panel.contentView?.layer else {
            panel.orderOut(nil)
            return
        }

        // Capture live presentation state BEFORE removing running animations so mid-flight cancels never snap!
        let currentTransform = layer.presentation()?.transform ?? layer.transform
        let currentOpacity = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAllAnimations()
        let endTransform = CATransform3DMakeTranslation(0, -80, 0)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.animationGeneration == gen, !self.isShowing else { return }
            self.panel.orderOut(nil)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
            CATransaction.commit()
        }

        let slide = CABasicAnimation(keyPath: "transform")
        slide.fromValue = currentTransform
        slide.toValue = endTransform
        slide.duration = 0.14
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = currentOpacity
        fade.toValue = 0.0
        fade.duration = 0.13
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = endTransform
        layer.opacity = 0.0
        CATransaction.commit()

        layer.add(slide, forKey: "slipHideSlide")
        layer.add(fade, forKey: "slipHideFade")
        CATransaction.commit()
    }

    public func refocusPanel() {
        guard isShowing else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    public func windowDidResignKey(_ notification: Notification) {
        if isQuickLookOpen?() == true || viewModel.isPresentingMenu { return }
        if !viewModel.isPinnedWindow &&
            viewModel.renamingItem == nil &&
            viewModel.editingItem == nil &&
            !viewModel.showingNewPinboardSheet &&
            viewModel.editingPinboard == nil {
            hide(animated: true)
        }
    }

    private func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func applyScreenCaptureSetting() {
        panel.sharingType = SlipSettings.shared.hideFromScreenCapture ? .none : .readOnly
    }

    private func installLocalKeyMonitor() {
        removeLocalKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if self.viewModel.renamingItem != nil ||
                self.viewModel.editingItem != nil ||
                self.viewModel.showingNewPinboardSheet ||
                self.viewModel.editingPinboard != nil {
                return event
            }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func removeLocalKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func collapseSearchSelectionToEndIfNeeded() {
        guard pendingCollapseSearchSelectionToEnd,
              let editor = panel.firstResponder as? NSTextView else { return }
        let end = (editor.string as NSString).length
        if end == 0 && !viewModel.searchQuery.isEmpty {
            return
        }
        editor.selectedRange = NSRange(location: end, length: 0)
        pendingCollapseSearchSelectionToEnd = false
    }

    private func hasActiveSearchTextSelection() -> Bool {
        guard let editor = panel.firstResponder as? NSTextView else { return false }
        return editor.selectedRange().length > 0
    }

    @discardableResult
    internal func handleKeyDown(_ event: NSEvent) -> Bool {
        // Mask only standard modifier keys so arrow keys (.numericPad/.function) and Caps Lock never break shortcuts!
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let code = Int(event.keyCode)

        if code == kVK_Escape {
            if !viewModel.searchQuery.isEmpty {
                viewModel.searchQuery = ""
                viewModel.isSearchFocused = false
                return true
            }
            hide(animated: true)
            return true
        }

        if flags == .command && code == kVK_ANSI_F {
            viewModel.isSearchFocused = true
            return true
        }

        if flags == [.command, .shift] && code == kVK_ANSI_N {
            viewModel.showingNewPinboardSheet = true
            return true
        }

        if flags == .command && code == kVK_LeftArrow {
            viewModel.switchGroup(delta: -1)
            return true
        }
        if flags == .command && code == kVK_RightArrow {
            viewModel.switchGroup(delta: 1)
            return true
        }

        let numberKeyCodes = [
            kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
            kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
        ]
        if let numIdx = numberKeyCodes.firstIndex(of: code) {
            if flags == .command {
                viewModel.flushPendingSearchIfNeeded()
                viewModel.pasteAtIndex(numIdx, plainTextOnly: false)
                return true
            }
            if flags == [.command, .shift] {
                viewModel.flushPendingSearchIfNeeded()
                viewModel.pasteAtIndex(numIdx, plainTextOnly: true)
                return true
            }
        }

        if viewModel.isSearchFocused {
            collapseSearchSelectionToEndIfNeeded()

            if code == kVK_Return {
                viewModel.flushPendingSearchIfNeeded()
                if !viewModel.items.isEmpty {
                    viewModel.pasteSelected(plainTextOnly: flags.contains(.shift))
                } else {
                    viewModel.isSearchFocused = false
                }
                return true
            }
            if code == kVK_ANSI_C && (flags == .command || flags == [.command, .shift]) {
                if !hasActiveSearchTextSelection() {
                    viewModel.flushPendingSearchIfNeeded()
                    if !viewModel.items.isEmpty {
                        viewModel.copySelectedAndHide(plainTextOnly: flags.contains(.shift))
                        return true
                    }
                }
                return false
            }
            if code == kVK_DownArrow || code == kVK_Tab {
                viewModel.isSearchFocused = false
                return true
            }
            // If user types fast before SwiftUI finishes mounting/focusing the search TextField,
            // buffer printable characters (and Backspace) directly into searchQuery so no keystrokes are dropped.
            if !(panel.firstResponder is NSTextView) {
                if code == kVK_Delete && flags.isEmpty && !viewModel.searchQuery.isEmpty {
                    viewModel.searchQuery.removeLast()
                    return true
                }
                if !flags.contains(.command) && !flags.contains(.control) && !flags.contains(.option),
                   let chars = event.characters, !chars.isEmpty,
                   chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    pendingCollapseSearchSelectionToEnd = true
                    viewModel.searchQuery += chars
                    return true
                }
            }
            return false
        }

        switch code {
        case kVK_LeftArrow:
            viewModel.moveFocus(delta: -1, extendSelection: flags.contains(.shift))
            return true
        case kVK_RightArrow:
            viewModel.moveFocus(delta: 1, extendSelection: flags.contains(.shift))
            return true
        case kVK_Return:
            viewModel.flushPendingSearchIfNeeded()
            viewModel.pasteSelected(plainTextOnly: flags.contains(.shift))
            return true
        case kVK_Space:
            if let focused = viewModel.focusedItem {
                viewModel.onQuickLook?(focused)
                return true
            }
        case kVK_Delete, kVK_ForwardDelete:
            viewModel.deleteSelected()
            return true
        case kVK_ANSI_C where flags == .command || flags == [.command, .shift]:
            viewModel.flushPendingSearchIfNeeded()
            viewModel.copySelectedAndHide(plainTextOnly: flags.contains(.shift))
            return true
        case kVK_ANSI_R where flags == .command:
            if let focused = viewModel.focusedItem {
                viewModel.renamingItem = focused
                return true
            }
        case kVK_ANSI_A where flags == .command:
            viewModel.selectAll()
            return true
        default:
            if !flags.contains(.command) && !flags.contains(.control) && !flags.contains(.option),
               let chars = event.characters, !chars.isEmpty,
               chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                pendingCollapseSearchSelectionToEnd = true
                viewModel.isSearchFocused = true
                viewModel.searchQuery += chars
                DispatchQueue.main.async { [weak self] in
                    self?.collapseSearchSelectionToEndIfNeeded()
                }
                return true
            }
            break
        }

        return false
    }

    deinit {
        removeLocalKeyMonitor()
        if let observer = screenCaptureObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
