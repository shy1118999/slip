import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct ClipCardView: View {
    public let item: ClipItem
    public let index: Int
    public let isFocused: Bool
    public let isSelected: Bool
    public let pinboards: [Pinboard]
    public let currentGroup: MainPanelGroup
    public let database: DatabaseManager
    public let blobStorage: BlobStorage

    public let onClick: (Bool) -> Void
    public let onPaste: () -> Void
    public let onPastePlainText: () -> Void
    public let onQuickLook: () -> Void
    public let onRename: () -> Void
    public let onEditText: () -> Void
    public let onPinToPinboard: (String) -> Void
    public let onAddToPasteStack: () -> Void
    public let onPinAsStickyNote: () -> Void
    public let onShareLAN: () -> Void
    public let onDelete: () -> Void
    public let onDragStart: () -> Void
    public let onMenuWillShow: () -> Void
    public let onMenuDidHide: (Bool) -> Void

    @State private var loadedImage: NSImage?
    @State private var imageLoadFailed: Bool = false
    @State private var loadedFavicon: NSImage?
    @State private var isHovered: Bool = false
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme

    public var body: some View {
        let meta = item.metadata
        let activeHighlight = isFocused || isSelected

        VStack(spacing: 0) {
            headerBar
            contentArea(meta: meta)
            footerBar
        }
        .frame(width: SlipDesign.cardWidth, height: SlipDesign.cardHeight)
        .background(cardGlassBackground)
        .clipShape(RoundedRectangle(cornerRadius: SlipDesign.cardCornerRadius + 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SlipDesign.cardCornerRadius + 2, style: .continuous)
                .strokeBorder(
                    activeHighlight
                        ? AnyShapeStyle(Color.accentColor)
                        : AnyShapeStyle(
                            LinearGradient(
                                colors: isHovered
                                    ? [Color.white.opacity(colorScheme == .dark ? 0.42 : 0.95), Color.white.opacity(0.16)]
                                    : [Color.white.opacity(colorScheme == .dark ? 0.18 : 0.72), Color.primary.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        ),
                    lineWidth: activeHighlight ? 2.5 : (isHovered ? 1.4 : 1.0)
                )
        )
        .shadow(
            color: activeHighlight ? Color.accentColor.opacity(0.24) : Color.black.opacity(0.12),
            radius: activeHighlight ? 10 : 4,
            x: 0,
            y: activeHighlight ? 4 : 2
        )
        .compositingGroup()
        .scaleEffect(activeHighlight ? 1.02 : (isHovered ? 1.01 : 1.0))
        .animation(.easeOut(duration: 0.12), value: isFocused)
        .animation(.easeOut(duration: 0.10), value: isHovered)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        // Single-tap handler with ZERO 350ms SwiftUI double-tap delay!
        .onTapGesture(count: 1) {
            let cmdPressed = NSEvent.modifierFlags.contains(.command)
            onClick(cmdPressed)
        }
        .onDrag {
            onDragStart()
            return makeDragItemProvider()
        }
        .overlay(
            NativeRightClickMenuOverlay(
                onBeforeShow: onMenuWillShow,
                onAfterHide: onMenuDidHide,
                entriesBuilder: { buildContextMenuEntries() }
            )
        )
        .task(id: "\(item.thumbBlobId ?? "")|\(item.imageBlobId ?? "")|\(item.linkFaviconBlobId ?? "")") {
            await loadCardImages()
        }
    }

    private var cardGlassBackground: some View {
        ZStack {
            Rectangle()
                .fill(
                    colorScheme == .dark
                        ? Color(nsColor: .windowBackgroundColor).opacity(isHovered ? 0.72 : 0.58)
                        : Color.white.opacity(isHovered ? 0.82 : 0.68)
                )
            LinearGradient(
                colors: [
                    Color.white.opacity(colorScheme == .dark ? (isHovered ? 0.14 : 0.08) : 0.65),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.white)
            } else {
                Image(systemName: item.type.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.95))
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(item.displayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(item.relativeTimeString)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.88))
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
            }

            Spacer(minLength: 4)

            if let appIcon = SystemIconCache.shared.appIcon(forBundleId: item.sourceBundleId) {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: SlipDesign.cardHeaderHeight + 6)
        .background(
            ZStack {
                LinearGradient(
                    colors: [item.type.accentColor.opacity(0.96), item.type.accentColor.opacity(0.82)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                if item.type == .image || item.type == .file {
                    Color.black.opacity(colorScheme == .light ? 0.16 : 0.08)
                }
            }
        )
    }

    @ViewBuilder
    private func contentArea(meta: ClipItemMetadata?) -> some View {
        switch item.type {
        case .text, .rtf:
            let isCode = meta?.isCode == true
            ZStack(alignment: .topLeading) {
                if isCode {
                    Color.primary.opacity(0.05)
                }
                Text(item.plainText ?? "")
                    .font(isCode ? .system(size: 11.5, design: .monospaced) : .system(size: 13))
                    .lineSpacing(3)
                    .lineLimit(7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(12)
            }
            .frame(height: SlipDesign.cardContentHeight - 6)

        case .link:
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    if let img = loadedImage {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        let initial = String((URL(string: item.plainText ?? "")?.host ?? "L").prefix(1)).uppercased()
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Text(initial)
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .foregroundColor(.accentColor.opacity(0.8))
                    }
                }
                .frame(height: 96)
                .frame(maxWidth: .infinity)
                .clipped()

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.linkTitle ?? item.plainText ?? "")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(2)
                    HStack(spacing: 4) {
                        if let fav = loadedFavicon {
                            Image(nsImage: fav)
                                .resizable()
                                .frame(width: 12, height: 12)
                        }
                        Text(URL(string: item.plainText ?? "")?.host ?? (item.plainText ?? ""))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 10)
                Spacer(minLength: 0)
            }
            .frame(height: SlipDesign.cardContentHeight - 6)

        case .image:
            ZStack {
                Color.primary.opacity(0.04)
                if let img = loadedImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                } else if imageLoadFailed {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 24, weight: .light))
                        .foregroundColor(.secondary)
                } else {
                    ProgressView().scaleEffect(0.7)
                }
            }
            .frame(height: SlipDesign.cardContentHeight - 6)

        case .file:
            let paths = item.filePaths
            let firstPath = paths.first ?? ""
            let firstName = (firstPath as NSString).lastPathComponent
            let icon = SystemIconCache.shared.fileIcon(forPath: firstPath)
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 8) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 48, height: 48)
                    Text(firstName)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                    Text((firstPath as NSString).deletingLastPathComponent)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if paths.count > 1 {
                    Text("+\(paths.count - 1)")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                        .padding(10)
                }
            }
            .frame(height: SlipDesign.cardContentHeight - 6)

        case .color:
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
                VStack(spacing: 4) {
                    Text(meta?.colorHex ?? parsed.hex)
                        .font(.system(size: 20, weight: .bold, design: .monospaced))
                        .foregroundColor(fg)
                    if let raw = item.plainText, raw.uppercased() != (meta?.colorHex ?? parsed.hex).uppercased() {
                        Text(raw)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(fg.opacity(0.8))
                    }
                }
            }
            .frame(height: SlipDesign.cardContentHeight - 6)
        }
    }

    private var footerBar: some View {
        HStack {
            Text(item.footerText)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 10)
        .frame(height: SlipDesign.cardFooterHeight)
        .background(Color.primary.opacity(0.03))
    }

    private func loadCardImages() async {
        imageLoadFailed = false
        if let blobId = item.thumbBlobId ?? item.imageBlobId {
            if let blob = try? database.fetchBlob(id: blobId),
               let img = await ThumbnailCache.shared.loadImage(
                   blobId: blob.id,
                   relativePath: blob.relativePath,
                   storage: blobStorage
               ) {
                loadedImage = img
            } else if item.type == .image {
                imageLoadFailed = true
            }
        } else if item.type == .image {
            imageLoadFailed = true
        }
        if let favId = item.linkFaviconBlobId,
           let favBlob = try? database.fetchBlob(id: favId) {
            loadedFavicon = await ThumbnailCache.shared.loadImage(
                blobId: favBlob.id,
                relativePath: favBlob.relativePath,
                storage: blobStorage
            )
        }
    }

    private func buildContextMenuEntries() -> [FloatingMenuEntry] {
        var entries: [FloatingMenuEntry] = [
            .item(title: L10n.t("action.paste"), systemImage: "doc.on.clipboard") { onPaste() },
            .item(title: L10n.t("action.paste_plain"), systemImage: "text.alignleft") { onPastePlainText() },
            .item(title: L10n.t("action.quick_look"), systemImage: "eye") { onQuickLook() },
            .separator()
        ]

        if item.type == .text || item.type == .rtf {
            entries.append(.item(title: L10n.t("action.edit_text"), systemImage: "square.and.pencil") { onEditText() })
        }
        entries.append(.item(title: L10n.t("action.rename"), systemImage: "pencil") { onRename() })

        if !pinboards.isEmpty {
            let children: [FloatingMenuEntry] = pinboards.map { pb in
                .item(title: pb.name, systemImage: "pin") {
                    onPinToPinboard(pb.id)
                }
            }
            entries.append(.submenu(title: L10n.t("action.pin_to"), systemImage: "folder.badge.plus", children: children))
        }

        entries.append(.separator())
        entries.append(.item(title: L10n.t("action.add_stack"), systemImage: "square.stack.3d.up") { onAddToPasteStack() })
        entries.append(.item(title: L10n.t("action.pin_note"), systemImage: "note.text") { onPinAsStickyNote() })
        entries.append(.item(title: L10n.t("action.share_lan"), systemImage: "qrcode") { onShareLAN() })
        entries.append(.separator())

        let deleteTitle = currentGroup == .history
            ? L10n.t("action.delete_history")
            : L10n.t("action.remove_pinboard")
        entries.append(.item(title: deleteTitle, systemImage: "trash", isDestructive: true) { onDelete() })
        return entries
    }

    private func makeDragItemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: "com.opopai.slip.clip-id", visibility: .all) { completion in
            completion(Data(item.id.utf8), nil)
            return nil
        }

        switch item.type {
        case .text, .rtf, .color:
            if let text = item.plainText {
                provider.registerObject(text as NSString, visibility: .all)
            }
        case .link:
            if let text = item.plainText {
                if let url = URL(string: text) {
                    provider.registerObject(url as NSURL, visibility: .all)
                }
                provider.registerObject(text as NSString, visibility: .all)
            }
        case .file:
            if let first = item.filePaths.first {
                provider.registerObject(URL(fileURLWithPath: first) as NSURL, visibility: .all)
            }
        case .image:
            if let blobId = item.imageBlobId, let blob = try? database.fetchBlob(id: blobId) {
                let fileURL = blobStorage.fileURL(for: blob.relativePath)
                provider.registerObject(fileURL as NSURL, visibility: .all)
                let storage = blobStorage
                let relPath = blob.relativePath
                provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
                    DispatchQueue.global(qos: .userInitiated).async {
                        completion(storage.readData(relativePath: relPath), nil)
                    }
                    return nil
                }
            }
        }
        return provider
    }
}
