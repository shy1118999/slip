import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct MainPanelView: View {
    @ObservedObject public var viewModel: MainPanelViewModel
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFieldFocused: Bool

    @State private var hoveredPinboardId: String?
    @State private var newPinboardName: String = ""
    @State private var newPinboardColor: PinboardColorToken = .blue
    @State private var editPinboardName: String = ""
    @State private var editPinboardColor: PinboardColorToken = .blue
    @State private var renameDraft: String = ""
    @State private var editTextDraft: String = ""
    @State private var filterMenuAnchor = MenuAnchorBox()

    private static let pinboardDropTypes: [UTType] = [
        UTType(exportedAs: "com.opopai.slip.clip-id"),
        .plainText,
        .utf8PlainText,
        .url,
        .fileURL,
        .image,
        .png,
        .data
    ]

    public init(viewModel: MainPanelViewModel) {
        self.viewModel = viewModel
    }

    private let dockShape = UnevenRoundedRectangle(
        topLeadingRadius: 20,
        bottomLeadingRadius: 0,
        bottomTrailingRadius: 0,
        topTrailingRadius: 20,
        style: .continuous
    )

    public var body: some View {
        ZStack {
            ZStack {
                VisualEffectBlurView(material: .hudWindow, blendingMode: .behindWindow, state: .active)
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.14), Color.white.opacity(0.03), Color.clear]
                        : [Color.white.opacity(0.45), Color.white.opacity(0.12), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
            .clipShape(dockShape)
            .overlay(
                dockShape
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.40), Color.white.opacity(0.10), Color.clear]
                                : [Color.black.opacity(0.14), Color.black.opacity(0.05), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                if viewModel.showAccessibilityBanner {
                    accessibilityBanner
                }
                topBar
                cardCarousel
                bottomStatusBar
            }
        }
        .clipShape(dockShape)
        .onChange(of: viewModel.isSearchFocused) { _, focused in
            searchFieldFocused = focused
        }
        .onChange(of: searchFieldFocused) { _, focused in
            if viewModel.isSearchFocused != focused {
                viewModel.isSearchFocused = focused
            }
        }
        .sheet(isPresented: $viewModel.showingNewPinboardSheet) {
            pinboardEditorSheet(
                title: l10n.string(for: "panel.new_pinboard"),
                name: $newPinboardName,
                color: $newPinboardColor,
                confirmLabel: l10n.string(for: "action.create"),
                onCancel: { viewModel.showingNewPinboardSheet = false },
                onConfirm: {
                    viewModel.createPinboard(name: newPinboardName, color: newPinboardColor)
                    viewModel.showingNewPinboardSheet = false
                }
            )
            .onAppear {
                newPinboardName = ""
                newPinboardColor = .blue
            }
        }
        .sheet(item: $viewModel.editingPinboard) { pb in
            pinboardEditorSheet(
                title: l10n.string(for: "panel.edit_pinboard"),
                name: $editPinboardName,
                color: $editPinboardColor,
                confirmLabel: l10n.string(for: "action.save"),
                onCancel: { viewModel.editingPinboard = nil },
                onConfirm: {
                    viewModel.updatePinboard(pb, name: editPinboardName, color: editPinboardColor)
                    viewModel.editingPinboard = nil
                }
            )
            .onAppear {
                editPinboardName = pb.name
                editPinboardColor = pb.colorToken
            }
        }
        .sheet(item: $viewModel.renamingItem) { item in
            renameSheet(for: item)
        }
        .sheet(item: $viewModel.editingItem) { item in
            editTextSheet(for: item)
        }
    }

    private var accessibilityBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.yellow)
            Text(l10n.string(for: "panel.accessibility_banner"))
                .font(.system(size: 12, weight: .medium))
            Spacer()
            LiquidGlassPillButton(
                title: l10n.string(for: "panel.grant_access"),
                systemImage: "lock.open",
                accent: .yellow,
                isActive: true
            ) {
                viewModel.requestAccessibilityAndPoll()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Color.yellow.opacity(0.14))
    }

    private var topBar: some View {
        ZStack {
            // Centered Paste-style minimalist search + group tabs + "+" button
            HStack(spacing: 8) {
                if viewModel.isSearchFocused || !viewModel.searchQuery.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                            .font(.system(size: 12))
                        TextField(l10n.string(for: "panel.search_placeholder"), text: $viewModel.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .focused($searchFieldFocused)
                            .frame(width: 170)
                        if !viewModel.searchQuery.isEmpty {
                            Button(action: { viewModel.searchQuery = "" }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.plain)
                        }
                        Button(action: { viewModel.isGlobalSearch.toggle() }) {
                            Image(systemName: viewModel.isGlobalSearch ? "globe.badge.chevron.backward" : "globe")
                                .font(.system(size: 11.5))
                                .foregroundColor(viewModel.isGlobalSearch ? .accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(viewModel.isGlobalSearch ? l10n.string(for: "panel.search_all_groups") : l10n.string(for: "panel.search_current_group"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5.5)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.14),
                            lineWidth: 0.8
                        )
                    )
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else {
                    LiquidGlassIconButton(
                        systemImage: "magnifyingglass",
                        isActive: false,
                        helpText: "\(l10n.string(for: "panel.search_placeholder")) (⌘F)"
                    ) {
                        withAnimation(.interactiveSpring(response: 0.20, dampingFraction: 0.85)) {
                            viewModel.isSearchFocused = true
                        }
                    }
                }

                // Group tabs: Clipboard History + Pinboards + "+"
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        PinboardTabPill(
                            title: l10n.string(for: "panel.history"),
                            color: .accentColor,
                            showHistoryIcon: true,
                            isSelected: viewModel.selectedGroup == .history,
                            isDropHovered: false,
                            onSelect: { viewModel.selectedGroup = .history },
                            onDoubleClick: nil
                        )

                        ForEach(viewModel.pinboards) { pb in
                            PinboardTabPill(
                                title: pb.name,
                                color: pb.colorToken.color,
                                showHistoryIcon: false,
                                isSelected: viewModel.selectedGroup == .pinboard(pb.id),
                                isDropHovered: hoveredPinboardId == pb.id,
                                onSelect: { viewModel.selectedGroup = .pinboard(pb.id) },
                                onDoubleClick: {
                                    editPinboardName = pb.name
                                    editPinboardColor = pb.colorToken
                                    viewModel.editingPinboard = pb
                                }
                            )
                            .overlay(
                                NativeRightClickMenuOverlay(
                                    onBeforeShow: { viewModel.isPresentingMenu = true },
                                    onAfterHide: { clickedOutside in handleMenuDismissed(clickedOutside: clickedOutside) },
                                    entriesBuilder: { buildPinboardContextMenuEntries(for: pb) }
                                )
                            )
                            .onDrop(of: Self.pinboardDropTypes, isTargeted: Binding(
                                get: { hoveredPinboardId == pb.id },
                                set: { hoveredPinboardId = $0 ? pb.id : nil }
                            )) { providers in
                                handleDropOntoPinboard(providers: providers, pinboardId: pb.id)
                            }
                        }

                        LiquidGlassIconButton(
                            systemImage: "plus",
                            isActive: false,
                            helpText: "\(l10n.string(for: "panel.new_pinboard")) (⇧⌘N)"
                        ) {
                            newPinboardName = ""
                            newPinboardColor = .blue
                            viewModel.showingNewPinboardSheet = true
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 184)
            .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.86), value: viewModel.isSearchFocused)

            // Right-aligned utility controls (Filter, LAN QR, Pin, Preferences)
            HStack(spacing: 8) {
                Spacer()

                let isFiltered = (viewModel.typeFilter != nil || viewModel.sourceAppFilter != nil)
                LiquidGlassIconButton(
                    systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease",
                    isActive: isFiltered,
                    helpText: l10n.string(for: "panel.filter_tooltip")
                ) {
                    filterMenuAnchor.popUp(
                        entries: buildFilterMenuEntries(),
                        onBeforeShow: { viewModel.isPresentingMenu = true },
                        onAfterHide: { clickedOutside in handleMenuDismissed(clickedOutside: clickedOutside) }
                    )
                }
                .background(MenuAnchorCaptureView(box: filterMenuAnchor))

                LiquidGlassIconButton(
                    systemImage: "qrcode",
                    isActive: false,
                    helpText: l10n.string(for: "panel.lan_share")
                ) {
                    viewModel.onShareViaLAN?(viewModel.effectiveSelectedItems)
                }

                LiquidGlassIconButton(
                    systemImage: viewModel.isPinnedWindow ? "pin.fill" : "pin",
                    isActive: viewModel.isPinnedWindow,
                    helpText: viewModel.isPinnedWindow ? l10n.string(for: "panel.unpin_window") : l10n.string(for: "panel.pin_window")
                ) {
                    viewModel.isPinnedWindow.toggle()
                }

                LiquidGlassIconButton(
                    systemImage: "ellipsis",
                    isActive: false,
                    helpText: l10n.string(for: "panel.preferences")
                ) {
                    viewModel.onOpenPreferences?()
                }
            }
            .padding(.horizontal, 18)
        }
        .frame(height: SlipDesign.topBarHeight)
    }

    private var cardCarousel: some View {
        Group {
            if viewModel.items.isEmpty {
                let isFilteredOrSearching = !viewModel.searchQuery.isEmpty || viewModel.typeFilter != nil || viewModel.sourceAppFilter != nil
                VStack(spacing: 8) {
                    Image(systemName: isFilteredOrSearching ? "magnifyingglass" : "clipboard")
                        .font(.system(size: 28, weight: .light))
                        .foregroundColor(.secondary.opacity(0.75))
                    Text(isFilteredOrSearching ? l10n.string(for: "panel.no_match") : l10n.string(for: "panel.empty"))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            Color.clear
                                .frame(width: 16, height: 1)
                                .id("slip-carousel-start")
                            LazyHStack(spacing: 14) {
                            ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { idx, item in
                            ClipCardView(
                                item: item,
                                index: idx,
                                isFocused: idx == viewModel.focusedIndex,
                                isSelected: viewModel.selectedIds.contains(item.id),
                                pinboards: viewModel.pinboards,
                                currentGroup: viewModel.selectedGroup,
                                database: viewModel.database,
                                blobStorage: viewModel.blobStorage,
                                onClick: { isCmd in
                                    viewModel.handleCardClick(itemId: item.id, isCommandPressed: isCmd)
                                },
                                onPaste: {
                                    if let currentIdx = viewModel.items.firstIndex(where: { $0.id == item.id }) {
                                        viewModel.selectSingle(index: currentIdx)
                                        viewModel.pasteSelected(plainTextOnly: false)
                                    }
                                },
                                onPastePlainText: {
                                    if let currentIdx = viewModel.items.firstIndex(where: { $0.id == item.id }) {
                                        viewModel.selectSingle(index: currentIdx)
                                        viewModel.pasteSelected(plainTextOnly: true)
                                    }
                                },
                                onQuickLook: {
                                    viewModel.onQuickLook?(item)
                                },
                                onRename: {
                                    renameDraft = item.customTitle ?? ""
                                    viewModel.renamingItem = item
                                },
                                onEditText: {
                                    editTextDraft = item.plainText ?? ""
                                    viewModel.editingItem = item
                                },
                                onPinToPinboard: { pbId in
                                    let ids = viewModel.selectedIds.contains(item.id)
                                        ? Array(viewModel.selectedIds)
                                        : [item.id]
                                    viewModel.pinItems(ids, toPinboard: pbId)
                                },
                                onAddToPasteStack: {
                                    let batch = viewModel.selectedIds.contains(item.id)
                                        ? viewModel.effectiveSelectedItems
                                        : [item]
                                    viewModel.onCreatePasteStack?(batch)
                                },
                                onPinAsStickyNote: {
                                    viewModel.onPinAsStickyNote?(item)
                                },
                                onShareLAN: {
                                    let batch = viewModel.selectedIds.contains(item.id)
                                        ? viewModel.effectiveSelectedItems
                                        : [item]
                                    viewModel.onShareViaLAN?(batch)
                                },
                                onDelete: {
                                    if !viewModel.selectedIds.contains(item.id),
                                       let currentIdx = viewModel.items.firstIndex(where: { $0.id == item.id }) {
                                        viewModel.selectSingle(index: currentIdx)
                                    }
                                    viewModel.deleteSelected()
                                },
                                onDragStart: {
                                    viewModel.draggingClipId = item.id
                                },
                                onMenuWillShow: {
                                    viewModel.isPresentingMenu = true
                                },
                                onMenuDidHide: { clickedOutside in
                                    handleMenuDismissed(clickedOutside: clickedOutside)
                                }
                            )
                            .id(item.id)
                            }
                            }
                            .padding(.trailing, 16)
                            .padding(.vertical, 12)
                        }
                    }
                    .onChange(of: viewModel.focusedIndex) { _, newIndex in
                        if viewModel.items.indices.contains(newIndex) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo(viewModel.items[newIndex].id, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: viewModel.scrollToStartToken) { _, _ in
                        proxy.scrollTo("slip-carousel-start", anchor: .leading)
                        DispatchQueue.main.async {
                            proxy.scrollTo("slip-carousel-start", anchor: .leading)
                        }
                    }
                }
        }
        }
        .frame(height: SlipDesign.cardListHeight)
    }

    private var bottomStatusBar: some View {
        HStack {
            Text("\(viewModel.items.count) \(l10n.string(for: "panel.items_count"))")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            if viewModel.selectedIds.count > 1 {
                Text("• \(viewModel.selectedIds.count) \(l10n.string(for: "panel.selected_count"))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.accentColor)
            }
            Spacer()
            Text(l10n.string(for: "panel.shortcuts_hint"))
                .font(.system(size: 10.5))
                .foregroundColor(.secondary.opacity(0.85))
        }
        .padding(.horizontal, 16)
        .frame(height: SlipDesign.bottomBarHeight)
    }

    private func handleMenuDismissed(clickedOutside: Bool) {
        viewModel.isPresentingMenu = false
        if clickedOutside {
            if !viewModel.isPinnedWindow &&
                viewModel.renamingItem == nil &&
                viewModel.editingItem == nil &&
                !viewModel.showingNewPinboardSheet &&
                viewModel.editingPinboard == nil {
                viewModel.onHidePanel?()
            }
        } else {
            viewModel.onRefocusPanel?()
        }
    }

    private func buildPinboardContextMenuEntries(for pb: Pinboard) -> [FloatingMenuEntry] {
        [
            .item(title: l10n.string(for: "panel.edit_pinboard"), systemImage: "pencil") {
                editPinboardName = pb.name
                editPinboardColor = pb.colorToken
                viewModel.editingPinboard = pb
            },
            .separator(),
            .item(title: l10n.string(for: "panel.delete_pinboard"), systemImage: "trash", isDestructive: true) {
                viewModel.deletePinboard(id: pb.id)
            }
        ]
    }

    private func buildFilterMenuEntries() -> [FloatingMenuEntry] {
        var entries: [FloatingMenuEntry] = [
            .sectionHeader(title: l10n.string(for: "panel.filter_type")),
            .item(
                title: l10n.string(for: "panel.filter_all_types"),
                isChecked: viewModel.typeFilter == nil
            ) {
                viewModel.typeFilter = nil
            }
        ]
        for t in ClipItemType.allCases {
            entries.append(.item(
                title: t.displayName,
                isChecked: viewModel.typeFilter == t
            ) {
                viewModel.typeFilter = t
            })
        }

        if !viewModel.distinctSourceApps.isEmpty {
            entries.append(.separator())
            var appChildren: [FloatingMenuEntry] = [
                .item(
                    title: l10n.string(for: "panel.filter_all_apps"),
                    isChecked: viewModel.sourceAppFilter == nil
                ) {
                    viewModel.sourceAppFilter = nil
                }
            ]
            for app in viewModel.distinctSourceApps {
                appChildren.append(.item(
                    title: app.appName,
                    isChecked: viewModel.sourceAppFilter == app.bundleId
                ) {
                    viewModel.sourceAppFilter = app.bundleId
                })
            }
            let activeAppName = viewModel.distinctSourceApps
                .first(where: { $0.bundleId == viewModel.sourceAppFilter })?.appName
            let submenuTitle = activeAppName.map { "\(l10n.string(for: "panel.filter_app")) · \($0)" }
                ?? l10n.string(for: "panel.filter_app")
            entries.append(.submenu(
                id: "filter-source-app",
                title: submenuTitle,
                systemImage: "app.badge",
                children: appChildren
            ))
        }
        return entries
    }

    private func handleDropOntoPinboard(providers: [NSItemProvider], pinboardId: String) -> Bool {
        // Fast, zero-latency in-process drag resolution (works reliably for all clip types including images/files)
        if let clipId = viewModel.draggingClipId {
            viewModel.draggingClipId = nil
            let ids = viewModel.selectedIds.contains(clipId) ? Array(viewModel.selectedIds) : [clipId]
            viewModel.pinItems(ids, toPinboard: pinboardId)
            SoundFeedback.playCopy(settings: viewModel.settings)
            return true
        }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("com.opopai.slip.clip-id") {
                provider.loadDataRepresentation(forTypeIdentifier: "com.opopai.slip.clip-id") { data, _ in
                    guard let data, let clipId = String(data: data, encoding: .utf8) else { return }
                    DispatchQueue.main.async {
                        let ids = viewModel.selectedIds.contains(clipId) ? Array(viewModel.selectedIds) : [clipId]
                        viewModel.pinItems(ids, toPinboard: pinboardId)
                        SoundFeedback.playCopy(settings: viewModel.settings)
                    }
                }
                return true
            }
        }
        return false
    }

    private func pinboardEditorSheet(
        title: String,
        name: Binding<String>,
        color: Binding<PinboardColorToken>,
        confirmLabel: String,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) -> some View {
        ZStack {
            LiquidGlassBackdrop(material: .popover, cornerRadius: 16, showBorder: true)
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.headline)
                TextField(l10n.string(for: "panel.pinboard_name"), text: name)
                    .textFieldStyle(.roundedBorder)
                VStack(alignment: .leading, spacing: 6) {
                    Text(l10n.string(for: "panel.pinboard_color"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        ForEach(PinboardColorToken.allCases) { token in
                            Circle()
                                .fill(token.color)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().stroke(Color.primary, lineWidth: color.wrappedValue == token ? 2.5 : 0)
                                )
                                .scaleEffect(color.wrappedValue == token ? 1.12 : 1.0)
                                .animation(.easeOut(duration: 0.12), value: color.wrappedValue)
                                .onTapGesture { color.wrappedValue = token }
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button(l10n.string(for: "action.cancel"), action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    Button(confirmLabel, action: onConfirm)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(name.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
        }
        .frame(width: 300, height: 196)
    }

    private func renameSheet(for item: ClipItem) -> some View {
        ZStack {
            LiquidGlassBackdrop(material: .popover, cornerRadius: 16, showBorder: true)
            VStack(alignment: .leading, spacing: 14) {
                Text(l10n.string(for: "panel.rename_clip")).font(.headline)
                TextField(l10n.string(for: "panel.custom_title"), text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button(l10n.string(for: "action.cancel")) { viewModel.renamingItem = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(l10n.string(for: "action.save")) {
                        viewModel.renameItem(item, newTitle: renameDraft)
                        viewModel.renamingItem = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .onAppear {
                renameDraft = item.customTitle ?? ""
            }
            .padding(20)
        }
        .frame(width: 300, height: 148)
    }

    private func editTextSheet(for item: ClipItem) -> some View {
        ZStack {
            LiquidGlassBackdrop(material: .popover, cornerRadius: 16, showBorder: true)
            VStack(alignment: .leading, spacing: 12) {
                Text(l10n.string(for: "panel.edit_text")).font(.headline)
                TextEditor(text: $editTextDraft)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .frame(minHeight: 190)
                HStack {
                    Spacer()
                    Button(l10n.string(for: "action.cancel")) { viewModel.editingItem = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(l10n.string(for: "action.save")) {
                        viewModel.saveEditedText(for: item, newText: editTextDraft)
                        viewModel.editingItem = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .onAppear {
                editTextDraft = item.plainText ?? ""
            }
            .padding(20)
        }
        .frame(width: 460, height: 300)
    }
}

private struct PinboardTabPill: View {
    let title: String
    let color: Color
    let showHistoryIcon: Bool
    let isSelected: Bool
    let isDropHovered: Bool
    let onSelect: () -> Void
    let onDoubleClick: (() -> Void)?

    @State private var isHovered = false
    @State private var lastTapTime: TimeInterval = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            if showHistoryIcon {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(isSelected ? .primary : .secondary)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
            }
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .primary : .primary.opacity(0.82))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(
            isDropHovered
                ? color.opacity(0.32)
                : (isSelected
                   ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10))
                   : (isHovered
                      ? (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.05))
                      : Color.clear))
        )
        .clipShape(Capsule())
        .scaleEffect(isDropHovered ? 1.08 : (isHovered ? 1.02 : 1.0))
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.14), value: isDropHovered)
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 1) {
            let now = ProcessInfo.processInfo.systemUptime
            if let onDoubleClick, isSelected, (now - lastTapTime) < 0.32 {
                lastTapTime = 0
                onDoubleClick()
            } else {
                lastTapTime = now
                onSelect()
            }
        }
    }
}
