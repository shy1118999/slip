import AppKit
import SwiftUI
import UniformTypeIdentifiers

public enum StickyNoteViewMode: String {
    case wysiwyg
    case source
}

/// Native AppKit drag handle: calls `window.performDrag(with:)` directly so dragging NEVER conflicts with SwiftUI gestures,
/// and supports double-click to collapse/expand.
private struct WindowDragHandleView: NSViewRepresentable {
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class DragHandleNSView: NSView {
        var onDoubleClick: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

public final class StickyNotePanel: NSPanel {
    public let noteId: String

    public init(note: StickyNote) {
        self.noteId = note.id
        let rect = NSRect(
            x: note.frameX,
            y: note.frameY,
            width: max(260, note.frameWidth),
            height: note.isCollapsed ? 42 : max(180, note.frameHeight)
        )
        // Borderless + resizable eliminates the hidden 28pt AppKit titlebar that caused top gap / header clipping!
        super.init(
            contentRect: rect,
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        minSize = NSSize(width: 260, height: 42)
        applyNoteWindowProperties(note)
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func performClose(_ sender: Any?) {
        // Desktop sticky notes stay pinned on desktop; do not close/archive on ⌘W.
    }

    public func applyNoteWindowProperties(_ note: StickyNote) {
        // Strictly normal level when unpinned; floating only when explicitly pinned!
        isFloatingPanel = note.isAlwaysOnTop
        level = note.isAlwaysOnTop ? .floating : .normal

        // Strictly stay on the Space where the note was created unless user explicitly enables "All Spaces"!
        collectionBehavior = note.isAllSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : []

        alphaValue = CGFloat(max(0.55, min(1.0, note.opacity)))
        if note.isCollapsed {
            minSize = NSSize(width: 260, height: 42)
            maxSize = NSSize(width: 10_000, height: 42)
        } else {
            minSize = NSSize(width: 260, height: 180)
            maxSize = NSSize(width: 10_000, height: 10_000)
        }
        let hideCapture = SlipSettings.shared.hideFromScreenCapture && SlipSettings.shared.hideStickyNotesFromScreenCapture
        sharingType = hideCapture ? .none : .readOnly
    }
}

public struct StickyNoteContentView: View {
    @ObservedObject public var manager: StickyNoteManager
    @ObservedObject private var l10n = L10n.shared
    public let noteId: String
    public let database: DatabaseManager
    public let blobStorage: BlobStorage
    public let onShareLAN: (StickyNote) -> Void
    public let onOpenManager: () -> Void
    public let onToggleCollapse: (StickyNote) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var mode: StickyNoteViewMode = .wysiwyg
    @State private var showAppearanceBar = false
    @State private var pendingFormatAction: MarkdownFormatAction?

    private var note: StickyNote? {
        manager.notes.first(where: { $0.id == noteId })
    }

    public var body: some View {
        if let note {
            let cornerRadius: CGFloat = note.isCollapsed ? 16 : 14
            ZStack {
                // True macOS Liquid Glass backdrop with rich frosted tint so theme color stays warm & clear over ANY wallpaper
                VisualEffectBlurView(material: .hudWindow, blendingMode: .behindWindow, state: .active)
                (colorScheme == .dark ? Color.black.opacity(0.32) : Color.white.opacity(0.56))
                    .allowsHitTesting(false)
                note.themeColor.glassTint(for: colorScheme)
                    .allowsHitTesting(false)
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.14), Color.white.opacity(0.02), Color.clear]
                        : [Color.white.opacity(0.55), Color.white.opacity(0.14), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    headerBar(for: note)
                        .zIndex(2)

                    if !note.isCollapsed {
                        VStack(spacing: 0) {
                            if showAppearanceBar {
                                appearanceBar(for: note)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }

                            Divider().opacity(0.22)
                            contentBody(for: note)
                            Divider().opacity(0.18)
                            bottomToolbar(for: note)
                        }
                        .clipped()
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .zIndex(1)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(note.isCollapsed ? 0.38 : 0.32), Color.white.opacity(0.10)]
                                : [Color.white.opacity(0.88), Color.black.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            )
            .animation(.interactiveSpring(response: 0.24, dampingFraction: 0.86), value: showAppearanceBar)
            .animation(.easeInOut(duration: 0.22), value: note.isCollapsed)
        }
    }

    private func collapsedSummaryBadge(for note: StickyNote) -> String? {
        let checkboxes = MarkdownCheckboxHelper.findCheckboxes(in: note.markdownContent)
        if !checkboxes.isEmpty {
            let done = checkboxes.filter(\.isChecked).count
            return "✓ \(done)/\(checkboxes.count)"
        }
        let trimmedCount = note.markdownContent.trimmingCharacters(in: .whitespacesAndNewlines).count
        if trimmedCount > 0 {
            return "\(trimmedCount) \(l10n.string(for: "unit.chars"))"
        }
        return nil
    }

    private func headerBar(for note: StickyNote) -> some View {
        ZStack {
            // Dedicated AppKit drag layer behind buttons -> 100% smooth native dragging + double-click collapse!
            WindowDragHandleView {
                onToggleCollapse(note)
            }

            HStack(spacing: 6) {
                // Theme accent indicator (compact capsule bar when collapsed, dot when expanded)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(note.themeColor.swatchColor)
                    .frame(width: note.isCollapsed ? 4 : 9, height: note.isCollapsed ? 16 : 9)
                    .animation(.spring(response: 0.24, dampingFraction: 0.82), value: note.isCollapsed)
                    .allowsHitTesting(false)

                Text(note.derivedTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)

                if note.isCollapsed, let badge = collapsedSummaryBadge(for: note) {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .allowsHitTesting(false)
                }

                Spacer(minLength: 6)

                // Dedicated Expand / Collapse button directly in Header with smooth chevron rotation
                CollapseChevronButton(
                    isCollapsed: note.isCollapsed,
                    helpText: note.isCollapsed ? l10n.string(for: "notes.expand") : l10n.string(for: "notes.collapse")
                ) {
                    onToggleCollapse(note)
                }

                // Always on Top pin toggle
                LiquidGlassIconButton(
                    systemImage: note.isAlwaysOnTop ? "pin.fill" : "pin",
                    isActive: note.isAlwaysOnTop,
                    helpText: note.isAlwaysOnTop ? l10n.string(for: "notes.pinned_on_top") : l10n.string(for: "notes.pin_on_top")
                ) {
                    manager.updateNote(id: note.id) { $0.isAlwaysOnTop.toggle() }
                    manager.onWindowSyncNeeded?()
                }

                if !note.isCollapsed {
                    // Inline Appearance / Color Switcher toggle
                    LiquidGlassIconButton(
                        systemImage: "paintpalette",
                        isActive: showAppearanceBar,
                        helpText: l10n.string(for: "notes.theme_color")
                    ) {
                        showAppearanceBar.toggle()
                    }
                }

                // More menu (Copy, LAN Share, Export, Collapse, Archive)
                Menu {
                    Button(l10n.string(for: "notes.copy_md")) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(note.markdownContent, forType: .string)
                    }
                    Button(l10n.string(for: "action.share_lan")) {
                        onShareLAN(note)
                    }
                    Button(l10n.string(for: "notes.export_md")) {
                        exportNoteWithSavePanel(note)
                    }
                    Button(l10n.string(for: "menu.manage_notes")) {
                        onOpenManager()
                    }
                    Divider()
                    Button(note.isCollapsed ? l10n.string(for: "notes.expand") : l10n.string(for: "notes.collapse")) {
                        onToggleCollapse(note)
                    }
                    Button(l10n.string(for: "notes.archive")) {
                        manager.archiveNote(id: note.id)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.primary.opacity(0.78))
                        .frame(width: 28, height: 28)
                        .background(
                            Circle().fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.32))
                        )
                        .overlay(
                            Circle().strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.50), lineWidth: 0.8)
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                LiquidGlassIconButton(
                    systemImage: "xmark",
                    isActive: false,
                    helpText: l10n.string(for: "action.close")
                ) {
                    manager.archiveNote(id: note.id)
                }
            }
            .padding(.horizontal, 10)
        }
        .frame(height: note.isCollapsed ? 42 : 38)
        .background(note.themeColor.headerGlassTint(for: colorScheme))
    }

    private func appearanceBar(for note: StickyNote) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(l10n.string(for: "notes.theme_color"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                ForEach(StickyNoteTheme.allCases) { theme in
                    Circle()
                        .fill(theme.swatchColor)
                        .frame(width: 20, height: 20)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary, lineWidth: note.themeColor == theme ? 2.5 : 0)
                        )
                        .scaleEffect(note.themeColor == theme ? 1.12 : 1.0)
                        .animation(.easeOut(duration: 0.12), value: note.themeColor)
                        .onTapGesture {
                            manager.updateNote(id: note.id) { $0.themeColor = theme }
                        }
                }
            }

            HStack {
                Text(l10n.string(for: "notes.all_spaces"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { note.isAllSpaces },
                    set: { val in
                        manager.updateNote(id: note.id) { $0.isAllSpaces = val }
                        manager.onWindowSyncNeeded?()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            HStack(spacing: 8) {
                Text(l10n.string(for: "notes.opacity"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Slider(value: Binding(
                    get: { note.opacity },
                    set: { val in
                        manager.updateNote(id: note.id, debounced: true) { $0.opacity = val }
                        manager.onWindowSyncNeeded?()
                    }
                ), in: 0.55...1.0)
                .controlSize(.mini)

                Text(l10n.string(for: "notes.font"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Slider(value: Binding(
                    get: { note.fontSize },
                    set: { val in
                        manager.updateNote(id: note.id, debounced: true) { $0.fontSize = val }
                    }
                ), in: 11...20, step: 1)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.05))
    }

    @ViewBuilder
    private func contentBody(for note: StickyNote) -> some View {
        let binding = Binding<String>(
            get: { note.markdownContent },
            set: { newVal in
                manager.updateNote(id: note.id, debounced: true) { $0.markdownContent = newVal }
            }
        )

        switch mode {
        case .wysiwyg:
            TyporaWYSIWYGEditor(
                markdown: binding,
                fontSize: note.fontSize,
                placeholder: l10n.string(for: "notes.editor_placeholder"),
                pendingAction: $pendingFormatAction,
                database: database,
                blobStorage: blobStorage
            ) { data in
                manager.attachImage(data: data, noteId: note.id)
            }

        case .source:
            WYSIWYGMarkdownEditor(
                text: binding,
                fontSize: note.fontSize,
                pendingAction: $pendingFormatAction
            ) { data in
                manager.attachImage(data: data, noteId: note.id)
            }
        }
    }

    private func bottomToolbar(for note: StickyNote) -> some View {
        HStack(spacing: 4) {
            formatButton("H", help: l10n.string(for: "notes.fmt_heading")) { pendingFormatAction = .heading }
            formatButton("B", weight: .bold, help: l10n.string(for: "notes.fmt_bold")) { pendingFormatAction = .bold }
            formatButton("I", italic: true, help: l10n.string(for: "notes.fmt_italic")) { pendingFormatAction = .italic }
            formatIconButton("checklist", help: l10n.string(for: "notes.fmt_todo")) { pendingFormatAction = .todo }
            formatIconButton("list.bullet", help: l10n.string(for: "notes.fmt_bullet")) { pendingFormatAction = .bullet }
            formatIconButton("chevron.left.forwardslash.chevron.right", help: l10n.string(for: "notes.fmt_code")) { pendingFormatAction = .codeBlock }

            Spacer()

            formatIconButton("list.bullet.rectangle", help: l10n.string(for: "menu.manage_notes")) {
                onOpenManager()
            }

            Button(action: {
                mode = (mode == .wysiwyg) ? .source : .wysiwyg
            }) {
                HStack(spacing: 4) {
                    Image(systemName: mode == .wysiwyg ? "chevron.left.forwardslash.chevron.right" : "sparkles")
                        .font(.system(size: 10.5))
                    Text(mode == .wysiwyg ? "MD" : "WYSIWYG")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("e", modifiers: .command)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private func formatButton(_ label: String, weight: Font.Weight = .semibold, italic: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        StickyFormatButton(help: help, action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: weight))
                .italic(italic)
        }
    }

    private func formatIconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        StickyFormatButton(help: help, action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
        }
    }

    private func exportNoteWithSavePanel(_ note: StickyNote) {
        let panel = NSSavePanel()
        let hasAttachments = manager.hasExportableAttachments(for: note)
        let baseName = note.derivedTitle.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = hasAttachments ? "\(baseName).zip" : "\(baseName).md"
        panel.allowedContentTypes = hasAttachments ? [.zip] : [UTType(filenameExtension: "md") ?? .plainText]
        if panel.runModal() == .OK, let url = panel.url {
            let mgr = manager
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try mgr.exportNote(note, to: url, asZipIfAttachments: hasAttachments)
                } catch {
                    DispatchQueue.main.async {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = L10n.t("notes.export_failed")
                        alert.informativeText = error.localizedDescription
                        alert.runModal()
                    }
                }
            }
        }
    }
}

private struct CollapseChevronButton: View {
    let isCollapsed: Bool
    let helpText: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.up")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.primary.opacity(isHovered ? 1.0 : 0.78))
                .rotationEffect(.degrees(isCollapsed ? 180 : 0))
                .animation(.spring(response: 0.26, dampingFraction: 0.78), value: isCollapsed)
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(
                        isHovered
                            ? (colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.09))
                            : (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045))
                    )
                )
                .overlay(
                    Circle().strokeBorder(
                        colorScheme == .dark
                            ? Color.white.opacity(isHovered ? 0.35 : 0.12)
                            : Color.black.opacity(isHovered ? 0.18 : 0.10),
                        lineWidth: 0.8
                    )
                )
                .scaleEffect(isHovered ? 1.06 : 1.0)
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { isHovered = $0 }
    }
}

private struct StickyFormatButton<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            label()
                .foregroundColor(.primary.opacity(isHovered ? 1.0 : 0.72))
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.11 : 0.04))
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovered = $0 }
    }
}

public final class StickyNoteWindowCoordinator: NSObject, NSWindowDelegate {
    private let manager: StickyNoteManager
    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let onShareLAN: (StickyNote) -> Void
    private let onOpenManager: () -> Void

    private var panels: [String: StickyNotePanel] = [:]
    private var animatingCollapseIds: Set<String> = []
    private var screenCaptureObserver: NSObjectProtocol?

    public init(
        manager: StickyNoteManager,
        database: DatabaseManager,
        blobStorage: BlobStorage,
        onShareLAN: @escaping (StickyNote) -> Void,
        onOpenManager: @escaping () -> Void
    ) {
        self.manager = manager
        self.database = database
        self.blobStorage = blobStorage
        self.onShareLAN = onShareLAN
        self.onOpenManager = onOpenManager
        super.init()

        manager.onWindowSyncNeeded = { [weak self] in
            DispatchQueue.main.async {
                self?.syncWindows()
            }
        }

        screenCaptureObserver = NotificationCenter.default.addObserver(
            forName: .slipScreenCaptureSettingChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncWindows()
        }
    }

    public func syncWindows() {
        let activeNotes = manager.notes.filter { !$0.isArchived && $0.isVisible }
        let activeIds = Set(activeNotes.map { $0.id })

        for (id, panel) in panels where !activeIds.contains(id) {
            panel.orderOut(nil)
            panels.removeValue(forKey: id)
        }

        for note in activeNotes {
            let panel: StickyNotePanel
            let isNewlyCreated: Bool
            if let existing = panels[note.id] {
                panel = existing
                isNewlyCreated = false
            } else {
                panel = StickyNotePanel(note: note)
                panel.delegate = self
                let rootView = StickyNoteContentView(
                    manager: manager,
                    noteId: note.id,
                    database: database,
                    blobStorage: blobStorage,
                    onShareLAN: onShareLAN,
                    onOpenManager: onOpenManager,
                    onToggleCollapse: { [weak self] currentNote in
                        self?.toggleCollapse(for: currentNote)
                    }
                )
                panel.contentView = NSHostingView(rootView: rootView)
                panels[note.id] = panel
                isNewlyCreated = true
            }

            panel.applyNoteWindowProperties(note)
            if manager.areAllNotesHidden {
                panel.orderOut(nil)
            } else if isNewlyCreated {
                LiquidGlassWindowStyler.bringToFront(panel, isStandardWindow: false)
            } else if !panel.isVisible {
                // Re-show existing note without stealing app focus
                panel.orderFront(nil)
            }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        // Intentional no-op: archiving a sticky note is an explicit user action via the ✕ button or menu,
        // preventing accidental archival when closing auxiliary windows (e.g. Sticky Notes Manager) with ⌘W.
    }

    private func toggleCollapse(for note: StickyNote) {
        guard let panel = panels[note.id] else { return }
        let newCollapsed = !note.isCollapsed
        var frame = panel.frame
        let savedExpandedHeight: Double

        if newCollapsed {
            savedExpandedHeight = Double(max(180, frame.height))
            let newY = frame.maxY - 42
            frame = NSRect(x: frame.origin.x, y: newY, width: frame.width, height: 42)
        } else {
            savedExpandedHeight = max(180, note.frameHeight)
            let targetHeight = CGFloat(savedExpandedHeight)
            let newY = frame.maxY - targetHeight
            frame = NSRect(x: frame.origin.x, y: newY, width: frame.width, height: targetHeight)
        }

        // Relax vertical min/max during animation so AppKit doesn't jump-clamp mid-transition
        panel.minSize = NSSize(width: 260, height: 42)
        panel.maxSize = NSSize(width: 10_000, height: 10_000)
        animatingCollapseIds.insert(note.id)

        manager.updateNote(id: note.id) { latest in
            latest.isCollapsed = newCollapsed
            if newCollapsed {
                latest.frameHeight = savedExpandedHeight
            }
        }

        let noteId = note.id
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.0, 0.5, 1.0)
            ctx.allowsImplicitAnimation = true
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.animatingCollapseIds.remove(noteId)
            if newCollapsed {
                panel.minSize = NSSize(width: 260, height: 42)
                panel.maxSize = NSSize(width: 10_000, height: 42)
            } else {
                panel.minSize = NSSize(width: 260, height: 180)
                panel.maxSize = NSSize(width: 10_000, height: 10_000)
            }
            self.manager.updateNote(id: noteId, debounced: true) { latest in
                latest.frameX = Double(panel.frame.origin.x)
                latest.frameY = Double(panel.frame.origin.y)
                latest.frameWidth = Double(panel.frame.size.width)
                if !latest.isCollapsed {
                    latest.frameHeight = Double(panel.frame.size.height)
                }
            }
        })
    }

    public func windowDidMove(_ notification: Notification) {
        persistFrame(from: notification)
    }

    public func windowDidResize(_ notification: Notification) {
        persistFrame(from: notification)
    }

    private func persistFrame(from notification: Notification) {
        guard let panel = notification.object as? StickyNotePanel,
              !animatingCollapseIds.contains(panel.noteId) else {
            return
        }
        manager.updateNote(id: panel.noteId, debounced: true) { note in
            note.frameX = Double(panel.frame.origin.x)
            note.frameY = Double(panel.frame.origin.y)
            note.frameWidth = Double(panel.frame.size.width)
            if !note.isCollapsed {
                note.frameHeight = Double(panel.frame.size.height)
            }
        }
    }

    deinit {
        if let observer = screenCaptureObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
