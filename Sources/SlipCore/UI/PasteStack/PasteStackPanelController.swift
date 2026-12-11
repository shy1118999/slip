import AppKit
import SwiftUI
import UniformTypeIdentifiers

public final class PasteStackPanelController: NSObject {
    private let stackManager: PasteStackManager
    private let blobStorage: BlobStorage
    private let database: DatabaseManager
    private var panel: NSPanel?
    private var screenCaptureObserver: NSObjectProtocol?

    public init(
        stackManager: PasteStackManager,
        database: DatabaseManager,
        blobStorage: BlobStorage
    ) {
        self.stackManager = stackManager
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

    public func syncVisibility() {
        if stackManager.isActive {
            show()
        } else {
            hide()
        }
    }

    public func show() {
        if panel == nil {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            let width: CGFloat = 340
            let height: CGFloat = 460
            let frame = NSRect(
                x: screen.maxX - width - 20,
                y: screen.midY - height / 2,
                width: width,
                height: height
            )
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.title = L10n.t("stack.title")
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.standardWindowButton(.closeButton)?.isHidden = true
            p.standardWindowButton(.miniaturizeButton)?.isHidden = true
            p.standardWindowButton(.zoomButton)?.isHidden = true
            p.level = .floating
            p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            p.animationBehavior = .none
            p.isMovableByWindowBackground = true
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.isReleasedWhenClosed = false
            p.minSize = NSSize(width: 310, height: 320)
            p.sharingType = SlipSettings.shared.hideFromScreenCapture ? .none : .readOnly
            p.contentView = NSHostingView(rootView: PasteStackView(
                manager: stackManager,
                database: database,
                blobStorage: blobStorage,
                onClose: { [weak self] in
                    self?.stackManager.deactivate()
                    self?.hide()
                }
            ))
            self.panel = p
        }
        panel?.orderFrontRegardless()
    }

    public func hide() {
        panel?.orderOut(nil)
    }

    deinit {
        if let observer = screenCaptureObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

private struct PasteStackView: View {
    @ObservedObject var manager: PasteStackManager
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme
    let database: DatabaseManager
    let blobStorage: BlobStorage
    let onClose: () -> Void

    var body: some View {
        ZStack {
            LiquidGlassBackdrop(material: .hudWindow, cornerRadius: 18, showBorder: true)

            VStack(spacing: 0) {
                // Clean single-line Header Bar
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.accentColor)

                    Text(l10n.string(for: "stack.title"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)

                    Text("\(manager.items.count)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16))
                        .clipShape(Capsule())

                    Spacer(minLength: 6)

                    Picker("", selection: $manager.orderMode) {
                        ForEach(StackOrderMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 96)

                    LiquidGlassIconButton(systemImage: "xmark", isActive: false, action: onClose)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)

                if manager.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 30, weight: .light))
                            .foregroundColor(.secondary.opacity(0.75))
                        Text(l10n.string(for: "stack.empty"))
                            .font(.system(size: 12.5))
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary)
                            .lineSpacing(3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(manager.items.enumerated()), id: \.element.id) { idx, item in
                                PasteStackCardRow(
                                    index: idx,
                                    item: item,
                                    isNext: idx == 0,
                                    onRemove: { manager.removeItem(id: item.id) }
                                )
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)

                // Clean Bottom Action Bar
                HStack(spacing: 8) {
                    LiquidGlassPillButton(title: l10n.string(for: "stack.reverse"), systemImage: "arrow.up.arrow.down") {
                        manager.reverseOrder()
                    }
                    .disabled(manager.items.count < 2)

                    LiquidGlassPillButton(
                        title: l10n.string(for: "stack.paste_all"),
                        systemImage: "doc.on.clipboard",
                        accent: .accentColor,
                        isActive: !manager.items.isEmpty
                    ) {
                        let front = NSWorkspace.shared.frontmostApplication
                        let target = (front?.processIdentifier == ProcessInfo.processInfo.processIdentifier) ? nil : front
                        manager.pasteAll(targetApp: target)
                    }
                    .disabled(manager.items.isEmpty)

                    Spacer()

                    Button(l10n.string(for: "action.clear")) { manager.clear() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                        .disabled(manager.items.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .ignoresSafeArea(.all, edges: .top)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onDrop(of: [.plainText, .fileURL], isTargeted: nil) { providers in
            handleExternalDrop(providers)
        }
    }

    private func handleExternalDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    let snapshot = url.isFileURL
                        ? PasteboardSnapshot(fileURLs: [url])
                        : PasteboardSnapshot(urlString: url.absoluteString, plainText: url.absoluteString)
                    if let parsed = PasteboardParser.parse(snapshot: snapshot, blobStorage: blobStorage, sourceBundleId: nil, sourceAppName: "Drag & Drop") {
                        DispatchQueue.main.async { manager.enqueue(parsed.item) }
                    }
                }
                handled = true
                continue
            }
            if provider.canLoadObject(ofClass: String.self) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    let snapshot = PasteboardSnapshot(plainText: text)
                    if let parsed = PasteboardParser.parse(snapshot: snapshot, blobStorage: blobStorage, sourceBundleId: nil, sourceAppName: "Drag & Drop") {
                        DispatchQueue.main.async { manager.enqueue(parsed.item) }
                    }
                }
                handled = true
            }
        }
        return handled
    }
}

private struct PasteStackCardRow: View {
    let index: Int
    let item: ClipItem
    let isNext: Bool
    let onRemove: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            // Queue index badge
            Text("\(index + 1)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .frame(width: 22, height: 22)
                .background(isNext ? Color.accentColor : Color.primary.opacity(0.10))
                .foregroundColor(isNext ? .white : .secondary)
                .clipShape(Circle())

            // Rich preview icon (real file icon / color swatch / type symbol)
            itemLeadingIcon

            // Clean title & subtitle (shows filename for files instead of raw /Users/... path!)
            VStack(alignment: .leading, spacing: 2) {
                Text(primaryTitle)
                    .font(.system(size: 12.5, weight: isNext ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 5) {
                    Text(item.type.displayName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(item.type.accentColor)
                    if let sub = secondarySubtitle, !sub.isEmpty {
                        Text("· \(sub)")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            Spacer(minLength: 4)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary.opacity(isHovered ? 0.9 : 0.38))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    isNext
                        ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                        : (colorScheme == .dark
                           ? Color.white.opacity(isHovered ? 0.11 : 0.06)
                           : Color.white.opacity(isHovered ? 0.72 : 0.48))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isNext
                        ? Color.accentColor.opacity(0.55)
                        : Color.white.opacity(isHovered ? 0.35 : (colorScheme == .dark ? 0.10 : 0.55)),
                    lineWidth: isNext ? 1.2 : 0.8
                )
        )
        .scaleEffect(isHovered ? 1.01 : 1.0)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private var itemLeadingIcon: some View {
        switch item.type {
        case .file:
            if let first = item.filePaths.first {
                Image(nsImage: SystemIconCache.shared.fileIcon(forPath: first))
                    .resizable()
                    .frame(width: 26, height: 26)
            }
        case .color:
            let meta = item.metadata
            Circle()
                .fill(Color(.sRGB, red: meta?.colorR ?? 0.5, green: meta?.colorG ?? 0.5, blue: meta?.colorB ?? 0.5, opacity: meta?.colorA ?? 1))
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1))
        default:
            Image(systemName: item.type.symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(item.type.accentColor)
                .frame(width: 26, height: 26)
                .background(item.type.accentColor.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private var primaryTitle: String {
        if let custom = item.customTitle, !custom.isEmpty { return custom }
        switch item.type {
        case .file:
            if let first = item.filePaths.first {
                let name = (first as NSString).lastPathComponent
                return item.filePaths.count > 1 ? "\(name) (+\(item.filePaths.count - 1))" : name
            }
            return item.displayTitle
        case .link:
            return item.linkTitle ?? item.plainText ?? item.displayTitle
        default:
            let cleaned = (item.plainText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            return cleaned.isEmpty ? item.displayTitle : cleaned
        }
    }

    private var secondarySubtitle: String? {
        switch item.type {
        case .file:
            if let first = item.filePaths.first {
                return ((first as NSString).deletingLastPathComponent as NSString).lastPathComponent
            }
            return nil
        default:
            return item.footerText
        }
    }
}
