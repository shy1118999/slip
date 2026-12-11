import AppKit
import Combine

public final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let monitor: ClipboardMonitor
    private let stickyNoteManager: StickyNoteManager
    private let pasteStackManager: PasteStackManager
    private var cancellables = Set<AnyCancellable>()

    public var onToggleMainPanel: (() -> Void)?
    public var onTogglePasteStack: (() -> Void)?
    public var onOpenLANTransfer: (() -> Void)?
    public var onNewStickyNote: (() -> Void)?
    public var onToggleAllStickyNotes: (() -> Void)?
    public var onManageStickyNotes: (() -> Void)?
    public var onClearHistory: (() -> Void)?
    public var onCheckForUpdates: (() -> Void)?
    public var onOpenPreferences: (() -> Void)?
    public var onQuit: (() -> Void)?

    public init(
        monitor: ClipboardMonitor,
        stickyNoteManager: StickyNoteManager,
        pasteStackManager: PasteStackManager
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.monitor = monitor
        self.stickyNoteManager = stickyNoteManager
        self.pasteStackManager = pasteStackManager
        super.init()

        statusItem.isVisible = true
        updateIcon(paused: monitor.isPaused)
        rebuildMenu()

        monitor.$isPaused
            .receive(on: DispatchQueue.main)
            .sink { [weak self] paused in
                self?.updateIcon(paused: paused)
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        stickyNoteManager.$areAllNotesHidden
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        pasteStackManager.$isActive
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .slipLanguageDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.rebuildMenu()
                self.updateIcon(paused: self.monitor.isPaused)
            }
            .store(in: &cancellables)
    }

    private func updateIcon(paused: Bool) {
        guard let button = statusItem.button else { return }
        if let appIcon = Self.loadScaledAppIcon(size: 19) {
            appIcon.isTemplate = false
            button.image = appIcon
        }
        button.imagePosition = .imageOnly
        button.alphaValue = paused ? 0.42 : 1.0
        button.toolTip = paused ? "Slip (\(L10n.t("menu.paused_status")))" : "Slip"
    }

    /// Crops the ~9.4% HIG outer transparent margin of AppIcon.icns so the visible squircle fills the full 19x19pt menu bar slot.
    private static func loadScaledAppIcon(size: CGFloat) -> NSImage? {
        let source = Bundle.main.image(forResource: "AppIcon")
            ?? NSImage(named: NSImage.applicationIconName)
            ?? NSApp.applicationIconImage
        guard let source else { return nil }
        let srcSize = source.size
        let insetRatio: CGFloat = 0.092
        let srcRect = NSRect(
            x: srcSize.width * insetRatio,
            y: srcSize.height * insetRatio,
            width: srcSize.width * (1.0 - insetRatio * 2.0),
            height: srcSize.height * (1.0 - insetRatio * 2.0)
        )
        let targetSize = NSSize(width: size, height: size)
        let scaled = NSImage(size: targetSize, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: rect, from: srcRect, operation: .sourceOver, fraction: 1.0)
            return true
        }
        scaled.isTemplate = false
        return scaled
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let openItem = NSMenuItem(title: L10n.t("menu.show_panel"), action: #selector(handleToggleMainPanel), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let stackTitle = pasteStackManager.isActive ? L10n.t("menu.hide_stack") : L10n.t("menu.open_stack")
        let stackItem = NSMenuItem(title: stackTitle, action: #selector(handleTogglePasteStack), keyEquivalent: "")
        stackItem.target = self
        menu.addItem(stackItem)

        let lanItem = NSMenuItem(title: L10n.t("menu.lan_transfer"), action: #selector(handleOpenLAN), keyEquivalent: "")
        lanItem.target = self
        menu.addItem(lanItem)

        menu.addItem(.separator())

        let newNoteItem = NSMenuItem(title: L10n.t("menu.new_note"), action: #selector(handleNewStickyNote), keyEquivalent: "")
        newNoteItem.target = self
        menu.addItem(newNoteItem)

        let toggleNotesTitle = stickyNoteManager.areAllNotesHidden ? L10n.t("menu.show_notes") : L10n.t("menu.hide_notes")
        let toggleNotesItem = NSMenuItem(title: toggleNotesTitle, action: #selector(handleToggleAllNotes), keyEquivalent: "")
        toggleNotesItem.target = self
        menu.addItem(toggleNotesItem)

        let manageNotesItem = NSMenuItem(title: L10n.t("menu.manage_notes"), action: #selector(handleManageNotes), keyEquivalent: "")
        manageNotesItem.target = self
        menu.addItem(manageNotesItem)

        menu.addItem(.separator())

        let pauseTitle = monitor.isPaused ? L10n.t("menu.resume") : L10n.t("menu.pause")
        let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(handleTogglePause), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let clearItem = NSMenuItem(title: L10n.t("menu.clear_history"), action: #selector(handleClearHistory), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let updateItem = NSMenuItem(title: L10n.t("menu.check_updates"), action: #selector(handleCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let prefsItem = NSMenuItem(title: L10n.t("menu.preferences"), action: #selector(handlePreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let quitItem = NSMenuItem(title: L10n.t("menu.quit"), action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func handleToggleMainPanel() { onToggleMainPanel?() }
    @objc private func handleTogglePasteStack() { onTogglePasteStack?() }
    @objc private func handleOpenLAN() { onOpenLANTransfer?() }
    @objc private func handleNewStickyNote() { onNewStickyNote?() }
    @objc private func handleToggleAllNotes() { onToggleAllStickyNotes?() }
    @objc private func handleManageNotes() { onManageStickyNotes?() }
    @objc private func handleTogglePause() { monitor.togglePaused() }
    @objc private func handleClearHistory() { onClearHistory?() }
    @objc private func handleCheckForUpdates() { onCheckForUpdates?() }
    @objc private func handlePreferences() { onOpenPreferences?() }
    @objc private func handleQuit() { onQuit?() }
}
