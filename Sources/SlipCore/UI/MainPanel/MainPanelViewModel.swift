import Foundation
import AppKit
import Combine

public enum MainPanelGroup: Equatable, Hashable, Sendable {
    case history
    case pinboard(String)
}

public final class MainPanelViewModel: ObservableObject {
    @Published public var items: [ClipItem] = []
    @Published public var pinboards: [Pinboard] = []
    @Published public var selectedGroup: MainPanelGroup = .history {
        didSet {
            selectedIds.removeAll()
            focusedIndex = 0
            reloadItems()
            requestScrollToStart()
        }
    }
    @Published public var searchQuery: String = "" {
        didSet { scheduleSearchReload() }
    }
    @Published public var isGlobalSearch: Bool = false {
        didSet { reloadItems(resetSelection: true) }
    }
    @Published public var typeFilter: ClipItemType? = nil {
        didSet { reloadItems(resetSelection: true) }
    }
    @Published public var sourceAppFilter: String? = nil {
        didSet { reloadItems(resetSelection: true) }
    }
    @Published public var distinctSourceApps: [SourceAppInfo] = []
    @Published public var focusedIndex: Int = 0
    @Published public var scrollToStartToken: Int = 0
    @Published public var selectedIds: Set<String> = []
    @Published public var isPinnedWindow: Bool = false
    @Published public var isSearchFocused: Bool = false
    @Published public var showAccessibilityBanner: Bool = false
    public var isPresentingMenu: Bool = false
    public var draggingClipId: String?

    // Modal editors
    @Published public var renamingItem: ClipItem?
    @Published public var editingItem: ClipItem?
    @Published public var showingNewPinboardSheet: Bool = false
    @Published public var editingPinboard: Pinboard?

    private var lastClickedItemId: String?
    private var lastClickTimestamp: TimeInterval = 0

    public let database: DatabaseManager
    public let blobStorage: BlobStorage
    public let pasteEngine: PasteEngine
    public let settings: SlipSettings

    private var searchDebounceWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()
    private var accessibilityPollTimer: Timer?

    // Callbacks wired by AppCoordinator
    public var onHidePanel: (() -> Void)?
    public var onRefocusPanel: (() -> Void)?
    public var onQuickLook: ((ClipItem) -> Void)?
    public var onCreatePasteStack: (([ClipItem]) -> Void)?
    public var onPinAsStickyNote: ((ClipItem) -> Void)?
    public var onShareViaLAN: (([ClipItem]) -> Void)?
    public var onOpenPreferences: (() -> Void)?
    public var getPreviousApp: (() -> NSRunningApplication?)?

    public init(
        database: DatabaseManager,
        blobStorage: BlobStorage,
        pasteEngine: PasteEngine,
        settings: SlipSettings = .shared
    ) {
        self.database = database
        self.blobStorage = blobStorage
        self.pasteEngine = pasteEngine
        self.settings = settings
        self.showAccessibilityBanner = !AccessibilityHelper.isTrusted

        NotificationCenter.default.publisher(for: .slipDatabaseDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reloadAll()
            }
            .store(in: &cancellables)

        reloadAll()
    }

    public func reloadAll() {
        pinboards = (try? database.fetchPinboards()) ?? []
        distinctSourceApps = (try? database.fetchDistinctSourceApps()) ?? []
        reloadItems()
    }

    public func requestScrollToStart() {
        scrollToStartToken &+= 1
    }

    public func latestHistorySignature() -> String {
        guard let top = (try? database.fetchHistory(limit: 1))?.first else { return "" }
        return "\(top.id)|\(top.lastUsedAt)"
    }

    public func reloadItems(resetSelection: Bool = false) {
        let fetched: [ClipItem]
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if isGlobalSearch && !query.isEmpty {
            fetched = (try? database.searchGlobal(
                query: query,
                typeFilter: typeFilter,
                sourceBundleId: sourceAppFilter,
                limit: 100
            )) ?? []
        } else {
            switch selectedGroup {
            case .history:
                fetched = (try? database.fetchHistory(
                    limit: 80,
                    typeFilter: typeFilter,
                    sourceBundleId: sourceAppFilter,
                    searchQuery: query
                )) ?? []
            case .pinboard(let pbId):
                fetched = (try? database.fetchPinboardItems(
                    pinboardId: pbId,
                    limit: 120,
                    typeFilter: typeFilter,
                    sourceBundleId: sourceAppFilter,
                    searchQuery: query
                )) ?? []
            }
        }

        items = fetched
        if items.isEmpty {
            focusedIndex = 0
            selectedIds.removeAll()
        } else if resetSelection {
            focusedIndex = 0
            selectedIds.removeAll()
        } else {
            focusedIndex = min(focusedIndex, items.count - 1)
            let validIds = Set(items.map { $0.id })
            selectedIds = selectedIds.intersection(validIds)
        }
    }

    public func flushPendingSearchIfNeeded() {
        guard let pending = searchDebounceWork else { return }
        pending.cancel()
        searchDebounceWork = nil
        reloadItems(resetSelection: true)
    }

    private func scheduleSearchReload() {
        searchDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.searchDebounceWork = nil
            self.reloadItems(resetSelection: true)
        }
        searchDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    // MARK: - Selection & Navigation

    public var focusedItem: ClipItem? {
        guard items.indices.contains(focusedIndex) else { return nil }
        return items[focusedIndex]
    }

    public var effectiveSelectedItems: [ClipItem] {
        if !selectedIds.isEmpty {
            return items.filter { selectedIds.contains($0.id) }
        }
        if let focused = focusedItem {
            return [focused]
        }
        return []
    }

    /// Zero-latency click handler: selects immediately on first click (0ms delay), pastes on rapid second click.
    public func handleCardClick(itemId: String, isCommandPressed: Bool) {
        guard let index = items.firstIndex(where: { $0.id == itemId }) else { return }
        handleCardClick(index: index, isCommandPressed: isCommandPressed)
    }

    public func handleCardClick(index: Int, isCommandPressed: Bool) {
        guard items.indices.contains(index) else { return }
        isSearchFocused = false
        let item = items[index]
        let now = ProcessInfo.processInfo.systemUptime

        if !isCommandPressed && lastClickedItemId == item.id && (now - lastClickTimestamp) <= 0.30 {
            lastClickedItemId = nil
            lastClickTimestamp = 0
            selectSingle(index: index)
            pasteSelected(plainTextOnly: false)
            return
        }

        lastClickedItemId = item.id
        lastClickTimestamp = now
        if isCommandPressed {
            toggleSelection(index: index)
        } else {
            selectSingle(index: index)
        }
    }

    public func selectSingle(index: Int) {
        guard items.indices.contains(index) else { return }
        isSearchFocused = false
        focusedIndex = index
        selectedIds = [items[index].id]
    }

    public func toggleSelection(index: Int) {
        guard items.indices.contains(index) else { return }
        isSearchFocused = false
        let id = items[index].id
        focusedIndex = index
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    public func moveFocus(delta: Int, extendSelection: Bool = false) {
        guard !items.isEmpty else { return }
        let next = max(0, min(items.count - 1, focusedIndex + delta))
        if extendSelection {
            if selectedIds.isEmpty, let current = focusedItem {
                selectedIds.insert(current.id)
            }
            focusedIndex = next
            selectedIds.insert(items[next].id)
        } else {
            focusedIndex = next
            selectedIds = [items[next].id]
        }
    }

    public func selectAll() {
        selectedIds = Set(items.map { $0.id })
    }

    public func switchGroup(delta: Int) {
        let allGroups: [MainPanelGroup] = [.history] + pinboards.map { .pinboard($0.id) }
        guard let currentIdx = allGroups.firstIndex(of: selectedGroup) else { return }
        let nextIdx = (currentIdx + delta + allGroups.count) % allGroups.count
        selectedGroup = allGroups[nextIdx]
    }

    // MARK: - Paste & Actions

    public func copySelectedAndHide(plainTextOnly: Bool = false) {
        let targets = effectiveSelectedItems
        guard !targets.isEmpty else { return }

        if targets.count == 1 {
            pasteEngine.writeItemToPasteboard(targets[0], plainTextOnly: plainTextOnly)
            try? database.touchLastUsed(itemId: targets[0].id)
            SoundFeedback.playCopy(settings: settings)
            onHidePanel?()
        } else if PasteEngine.canBatchPaste(targets) {
            pasteEngine.writeCombinedPlainText(targets, separator: "\n")
            SoundFeedback.playCopy(settings: settings)
            onHidePanel?()
        } else {
            NSSound.beep()
        }
    }

    public func pasteSelected(plainTextOnly: Bool = false) {
        let targets = effectiveSelectedItems
        guard !targets.isEmpty else { return }
        let prevApp = getPreviousApp?()

        if targets.count == 1 {
            onHidePanel?()
            pasteEngine.pasteItem(targets[0], plainTextOnly: plainTextOnly, targetApp: prevApp) { [weak self] in
                self?.refreshAccessibilityBanner()
            }
        } else if PasteEngine.canBatchPaste(targets) {
            onHidePanel?()
            pasteEngine.pasteMultiple(targets, separator: "\n", targetApp: prevApp) { [weak self] in
                self?.refreshAccessibilityBanner()
            }
        } else {
            NSSound.beep()
        }
    }

    public func pasteAtIndex(_ index: Int, plainTextOnly: Bool = false) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        let prevApp = getPreviousApp?()
        onHidePanel?()
        pasteEngine.pasteItem(item, plainTextOnly: plainTextOnly, targetApp: prevApp) { [weak self] in
            self?.refreshAccessibilityBanner()
        }
    }

    public func deleteSelected() {
        let targets = effectiveSelectedItems
        guard !targets.isEmpty else { return }
        let ids = targets.map { $0.id }
        switch selectedGroup {
        case .history:
            try? database.removeFromHistory(itemIds: ids)
        case .pinboard(let pbId):
            try? database.unpinItems(itemIds: ids, fromPinboard: pbId)
        }
        selectedIds.removeAll()
        reloadItems()
    }

    public func pinItems(_ itemIds: [String], toPinboard pinboardId: String) {
        try? database.pinItems(itemIds: itemIds, toPinboard: pinboardId)
        reloadItems()
    }

    public func createPinboard(name: String, color: PinboardColorToken) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let pb = try? database.createPinboard(name: trimmed, colorToken: color) {
            pinboards = (try? database.fetchPinboards()) ?? []
            selectedGroup = .pinboard(pb.id)
        }
    }

    public func updatePinboard(_ pinboard: Pinboard, name: String, color: PinboardColorToken) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = pinboard
        updated.name = trimmed
        updated.colorToken = color
        try? database.updatePinboard(updated)
        pinboards = (try? database.fetchPinboards()) ?? []
    }

    public func deletePinboard(id: String) {
        try? database.deletePinboard(id: id)
        if selectedGroup == .pinboard(id) {
            selectedGroup = .history
        }
        reloadAll()
    }

    public func renameItem(_ item: ClipItem, newTitle: String) {
        try? database.updateCustomTitle(itemId: item.id, title: newTitle)
        reloadItems()
    }

    public func saveEditedText(for item: ClipItem, newText: String) {
        try? database.updatePlainText(itemId: item.id, newText: newText)
        reloadItems()
    }

    public func refreshAccessibilityBanner() {
        showAccessibilityBanner = !AccessibilityHelper.isTrusted
    }

    public func requestAccessibilityAndPoll() {
        AccessibilityHelper.requestAccess()
        accessibilityPollTimer?.invalidate()
        var elapsed = 0
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            elapsed += 1
            let trusted = AccessibilityHelper.isTrusted
            if trusted || elapsed >= 60 {
                timer.invalidate()
                DispatchQueue.main.async {
                    self?.showAccessibilityBanner = !trusted
                }
            }
        }
    }

    deinit {
        accessibilityPollTimer?.invalidate()
        searchDebounceWork?.cancel()
    }
}
