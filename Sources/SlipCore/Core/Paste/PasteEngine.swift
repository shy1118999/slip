import Foundation
import AppKit
import Carbon.HIToolbox

public enum AccessibilityHelper {
    public static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

public enum SoundFeedback {
    // Paste-inspired warm, silky, ultra-short water-droplet / glass-pip micro-tones (zero harshness, zero noise!)
    private static let copyWAVData: Data = synthesizeDropletWAV(startHz: 780, endHz: 1320, durationMs: 28, gain: 0.24)
    private static let pasteWAVData: Data = synthesizeDropletWAV(startHz: 1180, endHz: 740, durationMs: 30, gain: 0.22)
    private static var activeSounds: [NSSound] = []

    public static func playCopy(settings: SlipSettings = .shared, force: Bool = false) {
        guard force || settings.soundEffectsEnabled else { return }
        playRetained(data: copyWAVData)
    }

    public static func playPaste(settings: SlipSettings = .shared, force: Bool = false) {
        guard force || settings.soundEffectsEnabled else { return }
        playRetained(data: pasteWAVData)
    }

    private static func playRetained(data: Data) {
        DispatchQueue.main.async {
            activeSounds.removeAll { !$0.isPlaying }
            if let sound = NSSound(data: data) {
                activeSounds.append(sound)
                sound.play()
            }
        }
    }

    /// Synthesizes a clean, studio-smooth Apple/Paste-style soft pitch-swept droplet pop (pure phase-continuous sine + smooth Hann envelope).
    private static func synthesizeDropletWAV(startHz: Double, endHz: Double, durationMs: Int, gain: Double) -> Data {
        let sampleRate = 44100
        let count = (sampleRate * durationMs) / 1000
        var pcm = Data(capacity: count * 2)
        var phase = 0.0

        for i in 0..<count {
            let p = Double(i) / Double(count)
            // Smooth exponential frequency glide (natural droplet/pop acoustics)
            let freq = startHz * pow(endHz / startHz, p)
            phase += 2.0 * .pi * freq / Double(sampleRate)

            // Smooth zero-click window: fast smooth rise + gentle decay
            let rise = sin(min(1.0, p / 0.18) * .pi * 0.5)
            let tail = pow(1.0 - p, 2.2)
            let env = rise * tail * gain

            // Fundamental + whisper-subtle 2nd harmonic for warm woody/glassy polish
            let signal = (sin(phase) * 0.85 + sin(phase * 2.0) * 0.15) * env
            var sample = Int16(max(-32767, min(32767, signal * 32767.0))).littleEndian
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }

        var wav = Data()
        let dataSize = UInt32(pcm.count)
        let chunkSize = UInt32(36 + pcm.count)
        wav.append(contentsOf: "RIFF".utf8)
        var cs = chunkSize.littleEndian
        withUnsafeBytes(of: &cs) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "WAVEfmt ".utf8)
        var sub1: UInt32 = UInt32(16).littleEndian
        var fmt: UInt16 = UInt16(1).littleEndian
        var ch: UInt16 = UInt16(1).littleEndian
        var sr: UInt32 = UInt32(sampleRate).littleEndian
        var br: UInt32 = UInt32(sampleRate * 2).littleEndian
        var ba: UInt16 = UInt16(2).littleEndian
        var bps: UInt16 = UInt16(16).littleEndian
        withUnsafeBytes(of: &sub1) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &fmt) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &ch) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &sr) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &br) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &ba) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: &bps) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "data".utf8)
        var ds = dataSize.littleEndian
        withUnsafeBytes(of: &ds) { wav.append(contentsOf: $0) }
        wav.append(pcm)
        return wav
    }
}

public final class PasteEngine {
    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let settings: SlipSettings
    private let defaultPasteboard: NSPasteboard
    internal var onDidWriteItem: ((ClipItem, Bool) -> Void)?

    public init(
        database: DatabaseManager,
        blobStorage: BlobStorage,
        settings: SlipSettings = .shared,
        pasteboard: NSPasteboard = .general
    ) {
        self.database = database
        self.blobStorage = blobStorage
        self.settings = settings
        self.defaultPasteboard = pasteboard
    }

    public static func canBatchPaste(_ items: [ClipItem]) -> Bool {
        guard !items.isEmpty else { return false }
        return items.allSatisfy { $0.type != .image && $0.type != .file }
    }

    public func writeItemToPasteboard(
        _ item: ClipItem,
        plainTextOnly: Bool = false,
        pasteboard: NSPasteboard? = nil
    ) {
        let pasteboard = pasteboard ?? defaultPasteboard
        pasteboard.clearContents()
        let effectivePlainText = plainTextOnly || settings.alwaysPasteAsPlainText

        switch item.type {
        case .text, .color, .link:
            if let text = item.plainText {
                pasteboard.setString(text, forType: .string)
                if item.type == .link && !effectivePlainText {
                    pasteboard.setString(text, forType: .URL)
                }
            }

        case .rtf:
            if effectivePlainText {
                if let text = item.plainText {
                    pasteboard.setString(text, forType: .string)
                }
            } else {
                if let rtfId = item.rtfBlobId,
                   let blob = try? database.fetchBlob(id: rtfId),
                   let data = blobStorage.readData(relativePath: blob.relativePath) {
                    if item.metadata?.isHTML == true {
                        pasteboard.setData(data, forType: .html)
                    } else {
                        pasteboard.setData(data, forType: .rtf)
                    }
                }
                if let text = item.plainText {
                    pasteboard.setString(text, forType: .string)
                }
            }

        case .image:
            if let imgId = item.imageBlobId,
               let blob = try? database.fetchBlob(id: imgId),
               let data = blobStorage.readData(relativePath: blob.relativePath) {
                if blob.mimeType == "image/jpeg" {
                    pasteboard.setData(data, forType: NSPasteboard.PasteboardType("public.jpeg"))
                } else {
                    pasteboard.setData(data, forType: .png)
                }
                if let img = NSImage(data: data), let tiff = img.tiffRepresentation {
                    pasteboard.setData(tiff, forType: .tiff)
                }
            }

        case .file:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            if effectivePlainText {
                pasteboard.setString(item.filePaths.joined(separator: "\n"), forType: .string)
            } else if !urls.isEmpty {
                pasteboard.writeObjects(urls)
            }
        }

        // Always attach Slip internal marker so ClipboardMonitor ignores our own write
        pasteboard.setData(Data(), forType: SlipPasteboardTypes.internalMarker)
        onDidWriteItem?(item, effectivePlainText)
    }

    @discardableResult
    public func writeCombinedPlainText(
        _ items: [ClipItem],
        separator: String = "\n",
        pasteboard: NSPasteboard? = nil
    ) -> Bool {
        let pasteboard = pasteboard ?? defaultPasteboard
        guard Self.canBatchPaste(items) else { return false }
        let combined = items.compactMap { $0.plainText }.joined(separator: separator)
        pasteboard.clearContents()
        pasteboard.setString(combined, forType: .string)
        pasteboard.setData(Data(), forType: SlipPasteboardTypes.internalMarker)
        return true
    }

    public func pasteItem(
        _ item: ClipItem,
        plainTextOnly: Bool = false,
        targetApp: NSRunningApplication?,
        onNeedsAccessibility: (() -> Void)? = nil
    ) {
        writeItemToPasteboard(item, plainTextOnly: plainTextOnly)
        try? database.touchLastUsed(itemId: item.id)

        if let targetApp, targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            targetApp.activate()
        }

        guard AccessibilityHelper.isTrusted else {
            onNeedsAccessibility?()
            return
        }

        SoundFeedback.playPaste(settings: settings)
        Self.scheduleCommandV(waitingFor: targetApp)
    }

    @discardableResult
    public func pasteMultiple(
        _ items: [ClipItem],
        separator: String = "\n",
        targetApp: NSRunningApplication?,
        onNeedsAccessibility: (() -> Void)? = nil
    ) -> Bool {
        guard writeCombinedPlainText(items, separator: separator) else { return false }

        if let targetApp, targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            targetApp.activate()
        }

        guard AccessibilityHelper.isTrusted else {
            onNeedsAccessibility?()
            return true
        }

        SoundFeedback.playPaste(settings: settings)
        Self.scheduleCommandV(waitingFor: targetApp)
        return true
    }

    private static func scheduleCommandV(waitingFor targetApp: NSRunningApplication?, attempt: Int = 0) {
        let maxAttempts = 6
        if let targetApp,
           targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApp.processIdentifier,
           attempt < maxAttempts {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                scheduleCommandV(waitingFor: targetApp, attempt: attempt + 1)
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            Self.simulateCommandV()
        }
    }

    public static func simulateCommandV() {
        let source = CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .hidSystemState)
        let keyV: CGKeyCode = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
