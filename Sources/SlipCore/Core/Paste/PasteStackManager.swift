import Foundation
import AppKit
import Carbon.HIToolbox
import Combine

public enum StackOrderMode: String, CaseIterable, Identifiable, Sendable {
    case fifo
    case lifo

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .fifo: return "FIFO"
        case .lifo: return "LIFO"
        }
    }
}

public final class PasteStackManager: ObservableObject {
    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var items: [ClipItem] = [] {
        didSet {
            let ids = Set(items.map(\.id))
            idsLock.lock()
            activeItemIdsSnapshot = ids
            idsLock.unlock()
        }
    }
    @Published public var orderMode: StackOrderMode = .fifo {
        didSet {
            if isActive { prewriteNextItem() }
        }
    }

    private let pasteEngine: PasteEngine
    private let settings: SlipSettings
    private let idsLock = NSLock()
    private var activeItemIdsSnapshot: Set<String> = []

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isPopping: Bool = false

    public func threadSafeActiveItemIds() -> Set<String> {
        idsLock.lock()
        defer { idsLock.unlock() }
        return activeItemIdsSnapshot
    }

    public init(pasteEngine: PasteEngine, settings: SlipSettings = .shared) {
        self.pasteEngine = pasteEngine
        self.settings = settings
    }

    public func activate(with initialItems: [ClipItem] = []) {
        if !initialItems.isEmpty {
            items = initialItems
        }
        isActive = true
        installEventTapIfPossible()
        prewriteNextItem()
    }

    public func deactivate() {
        isActive = false
        removeEventTap()
    }

    public func toggle() {
        if isActive {
            deactivate()
        } else {
            activate()
        }
    }

    public func enqueue(_ item: ClipItem) {
        guard isActive else { return }
        switch orderMode {
        case .fifo:
            items.append(item)
        case .lifo:
            items.insert(item, at: 0)
        }
        prewriteNextItem()
    }

    public func reverseOrder() {
        items.reverse()
        if isActive { prewriteNextItem() }
    }

    public func removeItem(id: String) {
        items.removeAll { $0.id == id }
        if isActive { prewriteNextItem() }
    }

    public func moveItems(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        if isActive { prewriteNextItem() }
    }

    public func clear() {
        items.removeAll()
    }

    public func pasteAll(targetApp: NSRunningApplication?, onNeedsAccessibility: (() -> Void)? = nil) {
        let textItems = items.filter { $0.type != .image && $0.type != .file }
        guard !textItems.isEmpty else { return }
        let pasted = pasteEngine.pasteMultiple(
            textItems,
            separator: settings.pasteStackSeparator,
            targetApp: targetApp,
            onNeedsAccessibility: onNeedsAccessibility
        )
        if pasted && AccessibilityHelper.isTrusted {
            let pastedIds = Set(textItems.map { $0.id })
            items.removeAll { pastedIds.contains($0.id) }
            if isActive { prewriteNextItem() }
        }
    }

    private func prewriteNextItem() {
        guard let head = items.first else { return }
        pasteEngine.writeItemToPasteboard(head, plainTextOnly: false)
    }

    fileprivate func handleCommandVDetected() {
        guard isActive, let headId = items.first?.id, !isPopping else { return }
        isPopping = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.isPopping = false
            guard self.isActive else { return }
            if let idx = self.items.firstIndex(where: { $0.id == headId }) {
                self.items.remove(at: idx)
                SoundFeedback.playPaste(settings: self.settings)
                self.prewriteNextItem()
            }
        }
    }

    private func installEventTapIfPossible() {
        guard eventTap == nil, AccessibilityHelper.isTrusted else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<PasteStackManager>.fromOpaque(userInfo).takeUnretainedValue()

                // macOS automatically disables event taps on timeout; re-enable immediately
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = manager.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }

                if type == .keyDown {
                    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                    let flags = event.flags
                    let isCommandOnly = flags.contains(.maskCommand)
                        && !flags.contains(.maskShift)
                        && !flags.contains(.maskControl)
                        && !flags.contains(.maskAlternate)
                    if keyCode == Int64(kVK_ANSI_V) && isCommandOnly {
                        DispatchQueue.main.async {
                            manager.handleCommandVDetected()
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
    }

    private func removeEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    deinit {
        removeEventTap()
    }
}
