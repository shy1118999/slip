import AppKit
import SwiftUI
import Carbon.HIToolbox

private final class QuickLookViewState: ObservableObject {
    @Published var item: ClipItem
    init(item: ClipItem) {
        self.item = item
    }
}

public final class QuickLookPanelController: NSObject, NSWindowDelegate {
    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private var panel: NSPanel?
    private var viewState: QuickLookViewState?
    private var keyMonitor: Any?
    private var screenCaptureObserver: NSObjectProtocol?

    public var isVisible: Bool { panel?.isVisible == true }
    public var onDidClose: (() -> Void)?
    public var onNavigateDelta: ((Int) -> ClipItem?)?
    public var onPasteCurrent: ((Bool) -> Void)?

    public init(database: DatabaseManager, blobStorage: BlobStorage) {
        self.database = database
        self.blobStorage = blobStorage
        super.init()
        screenCaptureObserver = NotificationCenter.default.addObserver(
            forName: .slipScreenCaptureSettingChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.panel?.sharingType = SlipSettings.shared.hideFromScreenCapture ? .none : .readOnly
        }
    }

    public func toggle(item: ClipItem) {
        if let existing = panel, existing.isVisible {
            close()
            return
        }
        show(item: item)
    }

    public func show(item: ClipItem) {
        close()
        let state = QuickLookViewState(item: item)
        self.viewState = state

        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        var targetWidth: CGFloat = 660
        var targetHeight: CGFloat = 480
        var origin: NSPoint?

        if let screen {
            let vf = screen.visibleFrame
            let bottomLimit = screen.frame.minY + SlipDesign.panelHeight + 12
            let topLimit = vf.maxY - 12
            let availableHeight = max(260, topLimit - bottomLimit)
            targetHeight = min(480, availableHeight)
            targetWidth = min(660, vf.width - 32)
            let x = vf.minX + (vf.width - targetWidth) / 2
            let y = bottomLimit + max(0, (availableHeight - targetHeight) / 2)
            origin = NSPoint(x: x, y: y)
        }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.title = item.displayTitle
        p.titleVisibility = .hidden
        LiquidGlassWindowStyler.configure(p, cornerRadius: 18)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.animationBehavior = .none
        p.isReleasedWhenClosed = false
        p.delegate = self
        p.sharingType = SlipSettings.shared.hideFromScreenCapture ? .none : .readOnly
        p.contentView = NSHostingView(rootView: QuickLookContentView(
            state: state,
            database: database,
            blobStorage: blobStorage,
            onClose: { [weak self] in self?.close() }
        ))

        if let origin {
            p.setFrameOrigin(origin)
        } else {
            p.center()
        }

        // CRITICAL: assign self.panel BEFORE makeKeyAndOrderFront so MainPanelController.windowDidResignKey sees isQuickLookOpen == true!
        self.panel = p
        p.makeKeyAndOrderFront(nil)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true else { return event }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let code = Int(event.keyCode)
            if code == kVK_Escape || code == kVK_Space {
                self.close()
                return nil
            }
            if code == kVK_LeftArrow && flags.isEmpty, let nextItem = self.onNavigateDelta?(-1) {
                self.updateDisplayedItem(nextItem)
                return nil
            }
            if code == kVK_RightArrow && flags.isEmpty, let nextItem = self.onNavigateDelta?(1) {
                self.updateDisplayedItem(nextItem)
                return nil
            }
            if code == kVK_Return {
                let plainOnly = flags.contains(.shift)
                self.close()
                self.onPasteCurrent?(plainOnly)
                return nil
            }
            return event
        }
    }

    public func updateDisplayedItem(_ item: ClipItem) {
        panel?.title = item.displayTitle
        viewState?.item = item
    }

    public func windowWillClose(_ notification: Notification) {
        cleanupAndNotify(wasVisible: true)
    }

    public func close() {
        let wasVisible = panel?.isVisible == true
        panel?.delegate = nil
        panel?.orderOut(nil)
        cleanupAndNotify(wasVisible: wasVisible)
    }

    private func cleanupAndNotify(wasVisible: Bool) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        panel = nil
        viewState = nil
        if wasVisible {
            onDidClose?()
        }
    }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let obs = screenCaptureObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }
}

private struct QuickLookContentView: View {
    @ObservedObject var state: QuickLookViewState
    let database: DatabaseManager
    let blobStorage: BlobStorage
    let onClose: () -> Void
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var fullImage: NSImage?
    @State private var imageLoadFailed = false

    private var item: ClipItem { state.item }

    var body: some View {
        ZStack {
            LiquidGlassBackdrop(material: .hudWindow, cornerRadius: 18, showBorder: true)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Label(item.displayTitle, systemImage: item.type.symbolName)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                    if let app = item.sourceAppName {
                        Text(app).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                    Text(item.footerText).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    LiquidGlassPillButton(title: l10n.string(for: "action.close")) { onClose() }
                }
                .padding(.top, 28)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                Divider().opacity(0.25)

                contentBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: item.id) {
            fullImage = nil
            imageLoadFailed = false
            guard item.type == .image else { return }
            guard let blobId = item.imageBlobId else {
                imageLoadFailed = true
                return
            }
            let db = database
            let storage = blobStorage
            let decoded: NSImage? = await Task.detached(priority: .userInitiated) {
                guard let blob = try? db.fetchBlob(id: blobId),
                      let data = storage.readData(relativePath: blob.relativePath) else {
                    return nil
                }
                return NSImage(data: data)
            }.value
            guard !Task.isCancelled else { return }
            if let decoded {
                fullImage = decoded
            } else {
                imageLoadFailed = true
            }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch item.type {
        case .text, .rtf:
            ScrollView {
                Text(item.plainText ?? "")
                    .font(item.metadata?.isCode == true ? .system(size: 13, design: .monospaced) : .system(size: 14))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            }

        case .link:
            VStack(alignment: .leading, spacing: 14) {
                LiquidGlassSection {
                    Text(item.linkTitle ?? l10n.string(for: "type.link")).font(.title3.bold())
                    if let desc = item.linkDesc, !desc.isEmpty {
                        Text(desc).foregroundColor(.secondary)
                    }
                    Text(item.plainText ?? "")
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                    if let urlStr = item.plainText, let url = URL(string: urlStr) {
                        LiquidGlassPillButton(
                            title: l10n.string(for: "action.open_browser"),
                            systemImage: "safari",
                            accent: .accentColor,
                            isActive: true
                        ) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Spacer()
            }
            .padding(20)

        case .image:
            ZStack {
                if let img = fullImage {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                } else if imageLoadFailed {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 32, weight: .light))
                            .foregroundColor(.secondary)
                    }
                } else {
                    ProgressView()
                }
            }

        case .file:
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(item.filePaths, id: \.self) { path in
                        LiquidGlassSection {
                            HStack {
                                Image(nsImage: SystemIconCache.shared.fileIcon(forPath: path))
                                    .resizable()
                                    .frame(width: 28, height: 28)
                                VStack(alignment: .leading) {
                                    Text((path as NSString).lastPathComponent).font(.body.weight(.medium))
                                    Text(path).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer()
                                LiquidGlassPillButton(title: l10n.string(for: "action.reveal_finder"), systemImage: "folder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }

        case .color:
            let meta = item.metadata
            let r = meta?.colorR ?? 0.5
            let g = meta?.colorG ?? 0.5
            let b = meta?.colorB ?? 0.5
            let a = meta?.colorA ?? 1.0
            let bgLuma = colorScheme == .dark ? 0.14 : 0.94
            let effR = r * a + bgLuma * (1 - a)
            let effG = g * a + bgLuma * (1 - a)
            let effB = b * a + bgLuma * (1 - a)
            let parsed = ParsedColor(hex: meta?.colorHex ?? "#808080", r: effR, g: effG, b: effB, a: 1.0)
            let fg: Color = parsed.usesDarkForeground ? Color(hex: 0x1C1C1E) : .white
            ZStack {
                Color(.sRGB, red: r, green: g, blue: b, opacity: a)
                VStack(spacing: 8) {
                    Text(meta?.colorHex ?? parsed.hex)
                        .font(.system(size: 36, weight: .bold, design: .monospaced))
                        .foregroundColor(fg)
                    Text("RGB(\(Int(round(r * 255))), \(Int(round(g * 255))), \(Int(round(b * 255))))")
                        .font(.system(size: 16, design: .monospaced))
                        .foregroundColor(fg.opacity(0.85))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(16)
        }
    }
}
