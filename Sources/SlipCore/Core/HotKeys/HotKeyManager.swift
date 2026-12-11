import Foundation
import AppKit
import Carbon.HIToolbox

public enum HotKeyAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case toggleMainPanel
    case togglePasteStack
    case pasteStackAll
    case newStickyNote
    case toggleAllStickyNotes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .toggleMainPanel: return L10n.t("hotkey.toggleMainPanel")
        case .togglePasteStack: return L10n.t("hotkey.togglePasteStack")
        case .pasteStackAll: return L10n.t("hotkey.pasteStackAll")
        case .newStickyNote: return L10n.t("hotkey.newStickyNote")
        case .toggleAllStickyNotes: return L10n.t("hotkey.toggleAllStickyNotes")
        }
    }

    public var defaultCombo: HotKeyCombo {
        switch self {
        case .toggleMainPanel:
            return HotKeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(cmdKey | shiftKey))
        case .togglePasteStack:
            return HotKeyCombo(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(cmdKey | shiftKey))
        case .pasteStackAll:
            return HotKeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(cmdKey | optionKey | controlKey))
        case .newStickyNote:
            return HotKeyCombo(keyCode: UInt32(kVK_ANSI_S), carbonModifiers: UInt32(cmdKey | shiftKey))
        case .toggleAllStickyNotes:
            return HotKeyCombo(keyCode: UInt32(kVK_ANSI_N), carbonModifiers: UInt32(cmdKey | optionKey | controlKey))
        }
    }

    fileprivate var hotKeyID: UInt32 {
        switch self {
        case .toggleMainPanel: return 1
        case .togglePasteStack: return 2
        case .pasteStackAll: return 3
        case .newStickyNote: return 4
        case .toggleAllStickyNotes: return 5
        }
    }
}

public struct HotKeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public init(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        self.keyCode = UInt32(keyCode)
        var mods: UInt32 = 0
        if modifierFlags.contains(.command) { mods |= UInt32(cmdKey) }
        if modifierFlags.contains(.shift) { mods |= UInt32(shiftKey) }
        if modifierFlags.contains(.option) { mods |= UInt32(optionKey) }
        if modifierFlags.contains(.control) { mods |= UInt32(controlKey) }
        self.carbonModifiers = mods
    }

    public var displayString: String {
        var result = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { result += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { result += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { result += "⌘" }
        result += Self.keyCodeToString(keyCode)
        return result
    }

    private static func keyCodeToString(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        default: return "Key(\(code))"
        }
    }
}

public final class HotKeyManager: ObservableObject {
    public static let shared = HotKeyManager()

    @Published public private(set) var bindings: [HotKeyAction: HotKeyCombo] = [:]

    private let defaults = UserDefaults.standard
    private let defaultsKey = "slip.hotKeyBindings"
    private let signature: OSType = 0x534C4950 // 'SLIP'

    private var hotKeyRefs: [HotKeyAction: EventHotKeyRef] = [:]
    private var handlers: [HotKeyAction: () -> Void] = [:]
    private var eventHandlerRef: EventHandlerRef?

    public init() {
        loadBindings()
        installCarbonHandler()
    }

    public func registerHandler(for action: HotKeyAction, handler: @escaping () -> Void) {
        handlers[action] = handler
        registerHotKey(for: action)
    }

    public func conflictingAction(for combo: HotKeyCombo, excluding action: HotKeyAction) -> HotKeyAction? {
        bindings.first(where: { $0.key != action && $0.value == combo })?.key
    }

    @discardableResult
    public func updateCombo(_ combo: HotKeyCombo, for action: HotKeyAction) -> HotKeyAction? {
        if let conflict = conflictingAction(for: combo, excluding: action) {
            return conflict
        }
        bindings[action] = combo
        saveBindings()
        registerHotKey(for: action)
        return nil
    }

    public func resetDefaults() {
        for action in HotKeyAction.allCases {
            bindings[action] = action.defaultCombo
        }
        saveBindings()
        for action in HotKeyAction.allCases {
            registerHotKey(for: action)
        }
    }

    private func registerHotKey(for action: HotKeyAction) {
        if let existing = hotKeyRefs[action] {
            UnregisterEventHotKey(existing)
            hotKeyRefs.removeValue(forKey: action)
        }
        guard let combo = bindings[action] else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: action.hotKeyID)
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[action] = ref
        }
    }

    private func installCarbonHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userInfo -> OSStatus in
                guard let eventRef, let userInfo else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userInfo).takeUnretainedValue()
                guard hotKeyID.signature == manager.signature else { return OSStatus(eventNotHandledErr) }
                manager.dispatchHotKey(id: hotKeyID.id)
                return noErr
            },
            1,
            &eventSpec,
            refcon,
            &eventHandlerRef
        )
    }

    private func dispatchHotKey(id: UInt32) {
        guard let action = HotKeyAction.allCases.first(where: { $0.hotKeyID == id }),
              let handler = handlers[action] else {
            return
        }
        DispatchQueue.main.async {
            handler()
        }
    }

    private func loadBindings() {
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: HotKeyCombo].self, from: data) {
            var map: [HotKeyAction: HotKeyCombo] = [:]
            for action in HotKeyAction.allCases {
                map[action] = decoded[action.rawValue] ?? action.defaultCombo
            }
            bindings = map
        } else {
            var map: [HotKeyAction: HotKeyCombo] = [:]
            for action in HotKeyAction.allCases {
                map[action] = action.defaultCombo
            }
            bindings = map
        }
    }

    private func saveBindings() {
        var rawMap: [String: HotKeyCombo] = [:]
        for (action, combo) in bindings {
            rawMap[action.rawValue] = combo
        }
        if let data = try? JSONEncoder().encode(rawMap) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    deinit {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }
}
