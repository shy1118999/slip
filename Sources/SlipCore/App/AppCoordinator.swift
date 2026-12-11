import AppKit
import Combine

public final class AppCoordinator: NSObject, NSApplicationDelegate {
    public let settings = SlipSettings.shared
    public let hotKeyManager = HotKeyManager.shared
    public let blobStorage: BlobStorage
    public let database: DatabaseManager
    public let cleanupScheduler: CleanupScheduler
    public let clipboardMonitor: ClipboardMonitor
    public let pasteEngine: PasteEngine
    public let pasteStackManager: PasteStackManager
    public let stickyNoteManager: StickyNoteManager
    public let lanShareServer: LANShareServer
    public let tailscaleSyncManager: TailscaleSyncManager
    public let updateChecker: UpdateChecker

    private var mainPanelController: MainPanelController!
    private var quickLookController: QuickLookPanelController!
    private var pasteStackPanelController: PasteStackPanelController!
    private var stickyNoteWindowCoordinator: StickyNoteWindowCoordinator!
    private var stickyNotesManagerWindow: StickyNotesManagerWindowController!
    private var lanShareWindowController: LANShareWindowController!
    private var preferencesWindowController: PreferencesWindowController!
    private var menuBarController: MenuBarController!
    private var languageObserver: NSObjectProtocol?

    public override init() {
        self.blobStorage = BlobStorage()
        do {
            self.database = try DatabaseManager()
        } catch {
            fatalError("Failed to initialize Slip database: \(error)")
        }
        self.cleanupScheduler = CleanupScheduler(database: database, blobStorage: blobStorage, settings: settings)
        self.clipboardMonitor = ClipboardMonitor(database: database, blobStorage: blobStorage, settings: settings)
        self.pasteEngine = PasteEngine(database: database, blobStorage: blobStorage, settings: settings)
        self.pasteStackManager = PasteStackManager(pasteEngine: pasteEngine, settings: settings)
        self.stickyNoteManager = StickyNoteManager(database: database, blobStorage: blobStorage)
        self.lanShareServer = LANShareServer(database: database, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)
        self.tailscaleSyncManager = TailscaleSyncManager(database: database, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)
        self.updateChecker = UpdateChecker(settings: settings)
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if let appIcon = Bundle.main.image(forResource: "AppIcon") {
            NSApp.applicationIconImage = appIcon
        }
        setupMainMenu()
        languageObserver = NotificationCenter.default.addObserver(
            forName: .slipLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.setupMainMenu()
        }
        setupControllers()
        cleanupScheduler.protectedItemIdsProvider = { [weak self] in
            self?.pasteStackManager.threadSafeActiveItemIds() ?? []
        }
        setupHotKeys()
        setupClipboardCallbacks()

        clipboardMonitor.start()
        cleanupScheduler.start()
        stickyNoteWindowCoordinator.syncWindows()
        updateChecker.scheduleAutomaticCheckIfNeeded()

        // First launch or missing Accessibility permission: open Preferences strictly on top (do NOT hijack focus with System Settings)
        let firstLaunchKey = "slip.hasLaunchedBefore"
        let isFirstLaunch = !UserDefaults.standard.bool(forKey: firstLaunchKey)
        if isFirstLaunch {
            UserDefaults.standard.set(true, forKey: firstLaunchKey)
        }
        if isFirstLaunch || !AccessibilityHelper.isTrusted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.preferencesWindowController.show()
            }
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !AccessibilityHelper.isTrusted {
            preferencesWindowController.show()
        } else {
            mainPanelController.show()
        }
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        stickyNoteManager.flushPendingSaves()
        clipboardMonitor.stop()
        cleanupScheduler.stop()
        pasteStackManager.deactivate()
        lanShareServer.stop()
        tailscaleSyncManager.stopListener()
        if let obs = languageObserver {
            NotificationCenter.default.removeObserver(obs)
            languageObserver = nil
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu (⌘Q Quit, ⌘, Preferences)
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let updateItem = NSMenuItem(title: L10n.t("menu.check_updates"), action: #selector(checkForUpdatesFromMenu), keyEquivalent: "")
        updateItem.target = self
        appMenu.addItem(updateItem)
        let prefsItem = NSMenuItem(title: L10n.t("menu.preferences"), action: #selector(openPreferencesFromMenu), keyEquivalent: ",")
        prefsItem.target = self
        appMenu.addItem(prefsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: L10n.t("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu (⌘W Close Window)
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: L10n.t("menu.file"))
        fileMenu.addItem(NSMenuItem(title: L10n.t("action.close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu (standard text editing ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z in Preferences & Sheets)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.t("menu.edit"))
        editMenu.addItem(NSMenuItem(title: L10n.t("menu.undo"), action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: L10n.t("menu.redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: L10n.t("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: L10n.t("action.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: L10n.t("action.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: L10n.t("menu.select_all"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openPreferencesFromMenu() {
        preferencesWindowController?.show()
    }

    @objc private func checkForUpdatesFromMenu() {
        updateChecker.checkManuallyWithAlert()
    }

    private func setupControllers() {
        let mainVM = MainPanelViewModel(
            database: database,
            blobStorage: blobStorage,
            pasteEngine: pasteEngine,
            settings: settings
        )
        mainPanelController = MainPanelController(viewModel: mainVM)
        quickLookController = QuickLookPanelController(database: database, blobStorage: blobStorage)
        mainPanelController.isQuickLookOpen = { [weak self] in
            self?.quickLookController.isVisible == true
        }
        mainPanelController.onWillHide = { [weak self] in
            self?.quickLookController.close()
        }
        quickLookController.onDidClose = { [weak self] in
            self?.mainPanelController.refocusPanel()
        }
        quickLookController.onNavigateDelta = { [weak self] delta in
            guard let self else { return nil }
            self.mainPanelController.viewModel.moveFocus(delta: delta, extendSelection: false)
            return self.mainPanelController.viewModel.focusedItem
        }
        quickLookController.onPasteCurrent = { [weak self] plainTextOnly in
            self?.mainPanelController.viewModel.pasteSelected(plainTextOnly: plainTextOnly)
        }
        pasteStackPanelController = PasteStackPanelController(
            stackManager: pasteStackManager,
            database: database,
            blobStorage: blobStorage
        )
        lanShareWindowController = LANShareWindowController(server: lanShareServer, settings: settings)
        stickyNotesManagerWindow = StickyNotesManagerWindowController(manager: stickyNoteManager)
        preferencesWindowController = PreferencesWindowController(
            settings: settings,
            hotKeyManager: hotKeyManager,
            database: database,
            blobStorage: blobStorage,
            cleanupScheduler: cleanupScheduler,
            tailscaleSyncManager: tailscaleSyncManager,
            updateChecker: updateChecker
        )
        stickyNoteWindowCoordinator = StickyNoteWindowCoordinator(
            manager: stickyNoteManager,
            database: database,
            blobStorage: blobStorage,
            onShareLAN: { [weak self] note in
                self?.lanShareWindowController.open(payload: LANSharedPayload(stickyNote: note), allowUpload: self?.settings.lanAllowUploadByDefault)
            },
            onOpenManager: { [weak self] in
                self?.stickyNotesManagerWindow.show()
            }
        )

        // Wire MainPanel callbacks
        mainVM.onQuickLook = { [weak self] item in
            self?.quickLookController.toggle(item: item)
        }
        mainVM.onCreatePasteStack = { [weak self] items in
            self?.pasteStackManager.activate(with: items)
            self?.pasteStackPanelController.syncVisibility()
        }
        mainVM.onPinAsStickyNote = { [weak self] item in
            _ = self?.stickyNoteManager.createNote(fromClipItem: item)
        }
        mainVM.onShareViaLAN = { [weak self] items in
            self?.lanShareWindowController.open(
                payload: LANSharedPayload(items: items),
                allowUpload: items.isEmpty ? true : self?.settings.lanAllowUploadByDefault
            )
        }
        mainVM.onOpenPreferences = { [weak self] in
            self?.preferencesWindowController.show()
        }

        // Menu bar
        menuBarController = MenuBarController(
            monitor: clipboardMonitor,
            stickyNoteManager: stickyNoteManager,
            pasteStackManager: pasteStackManager
        )
        menuBarController.onToggleMainPanel = { [weak self] in
            self?.mainPanelController.toggle()
        }
        menuBarController.onTogglePasteStack = { [weak self] in
            self?.pasteStackManager.toggle()
            self?.pasteStackPanelController.syncVisibility()
        }
        menuBarController.onOpenLANTransfer = { [weak self] in
            self?.lanShareWindowController.open(payload: LANSharedPayload(), allowUpload: true)
        }
        menuBarController.onNewStickyNote = { [weak self] in
            _ = self?.stickyNoteManager.createNote()
        }
        menuBarController.onToggleAllStickyNotes = { [weak self] in
            self?.stickyNoteManager.toggleHideAllNotes()
        }
        menuBarController.onManageStickyNotes = { [weak self] in
            self?.stickyNotesManagerWindow.show()
        }
        menuBarController.onClearHistory = { [weak self] in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.t("menu.clear_confirm_title")
            alert.informativeText = L10n.t("menu.clear_confirm_msg")
            alert.addButton(withTitle: L10n.t("action.clear"))
            alert.addButton(withTitle: L10n.t("action.cancel"))
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try? self?.database.clearHistory()
            self?.cleanupScheduler.runCleanupInBackground()
            NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
        }
        menuBarController.onCheckForUpdates = { [weak self] in
            self?.updateChecker.checkManuallyWithAlert()
        }
        menuBarController.onOpenPreferences = { [weak self] in
            self?.preferencesWindowController.show()
        }
        menuBarController.onQuit = {
            NSApp.terminate(nil)
        }
    }

    private func setupHotKeys() {
        hotKeyManager.registerHandler(for: .toggleMainPanel) { [weak self] in
            self?.mainPanelController.toggle()
        }
        hotKeyManager.registerHandler(for: .togglePasteStack) { [weak self] in
            self?.pasteStackManager.toggle()
            self?.pasteStackPanelController.syncVisibility()
        }
        hotKeyManager.registerHandler(for: .pasteStackAll) { [weak self] in
            let prev = NSWorkspace.shared.frontmostApplication
            self?.pasteStackManager.pasteAll(targetApp: prev)
        }
        hotKeyManager.registerHandler(for: .newStickyNote) { [weak self] in
            _ = self?.stickyNoteManager.createNote()
        }
        hotKeyManager.registerHandler(for: .toggleAllStickyNotes) { [weak self] in
            self?.stickyNoteManager.toggleHideAllNotes()
        }
    }

    private func setupClipboardCallbacks() {
        clipboardMonitor.onClipCaptured = { [weak self] item in
            guard let self else { return }
            SoundFeedback.playCopy(settings: self.settings)
            if self.pasteStackManager.isActive {
                self.pasteStackManager.enqueue(item)
            }
            self.tailscaleSyncManager.pushItemToPeerIfConfigured(item)
        }
    }
}
