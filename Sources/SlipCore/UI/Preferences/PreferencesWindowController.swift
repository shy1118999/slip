import AppKit
import SwiftUI
import Combine
import ServiceManagement
import Carbon.HIToolbox

private final class PreferencesWindowState: ObservableObject {
    @Published var isVisible: Bool = false
}

public final class PreferencesWindowController: NSObject, NSWindowDelegate {
    private let settings: SlipSettings
    private let hotKeyManager: HotKeyManager
    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let cleanupScheduler: CleanupScheduler
    private let tailscaleSyncManager: TailscaleSyncManager
    private let updateChecker: UpdateChecker
    private let windowState = PreferencesWindowState()
    private var window: NSWindow?

    public init(
        settings: SlipSettings = .shared,
        hotKeyManager: HotKeyManager = .shared,
        database: DatabaseManager,
        blobStorage: BlobStorage,
        cleanupScheduler: CleanupScheduler,
        tailscaleSyncManager: TailscaleSyncManager,
        updateChecker: UpdateChecker = UpdateChecker()
    ) {
        self.settings = settings
        self.hotKeyManager = hotKeyManager
        self.database = database
        self.blobStorage = blobStorage
        self.cleanupScheduler = cleanupScheduler
        self.tailscaleSyncManager = tailscaleSyncManager
        self.updateChecker = updateChecker
        super.init()
    }

    public func show() {
        if window == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.minSize = NSSize(width: 640, height: 480)
            win.title = L10n.t("prefs.title")
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = true
            win.isMovableByWindowBackground = true
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.contentView = NSHostingView(rootView: PreferencesView(
                settings: settings,
                hotKeyManager: hotKeyManager,
                tailscaleSyncManager: tailscaleSyncManager,
                updateChecker: updateChecker,
                windowState: windowState,
                database: database,
                blobStorage: blobStorage,
                cleanupScheduler: cleanupScheduler
            ))
            win.center()
            self.window = win
        }
        window?.title = L10n.t("prefs.title")
        windowState.isVisible = true
        LiquidGlassWindowStyler.bringToFront(window, isStandardWindow: true)
    }

    public func windowWillClose(_ notification: Notification) {
        windowState.isVisible = false
        if let win = notification.object as? NSWindow {
            LiquidGlassWindowStyler.handleStandardWindowClosed(win)
        }
    }
}

private enum PrefsTab: String, CaseIterable, Identifiable {
    case general, shortcuts, privacy, lan, tailscale, storage
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .privacy: return "hand.raised"
        case .lan: return "wifi"
        case .tailscale: return "point.3.connected.trianglepath.dotted"
        case .storage: return "internaldrive"
        }
    }

    func title(_ l10n: L10n) -> String {
        l10n.string(for: "prefs.tab.\(rawValue)")
    }
}

private struct PreferencesView: View {
    @ObservedObject var settings: SlipSettings
    @ObservedObject var hotKeyManager: HotKeyManager
    @ObservedObject var tailscaleSyncManager: TailscaleSyncManager
    @ObservedObject var updateChecker: UpdateChecker
    @ObservedObject var windowState: PreferencesWindowState
    @ObservedObject private var l10n = L10n.shared
    let database: DatabaseManager
    let blobStorage: BlobStorage
    let cleanupScheduler: CleanupScheduler

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: PrefsTab = .general
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var accessibilityGranted = AccessibilityHelper.isTrusted
    @State private var storageBytes: Int64 = 0
    @State private var newBundleId: String = ""
    @State private var recordingAction: HotKeyAction?
    @State private var conflictMessage: String?
    @State private var portDraft: String = ""
    @State private var copiedLocalKey: Bool = false
    @State private var copiedLocalIP: Bool = false
    @State private var showingImportKeySheet: Bool = false
    @State private var importKeyDraft: String = ""
    @State private var showingClearHistoryConfirm: Bool = false
    @State private var showManualPeerSection: Bool = false
    @State private var manualPeerAddress: String = ""
    @State private var manualPeerKey: String = ""
    @FocusState private var portFieldFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            // Left Paste-style Airy Frosted Sidebar extending seamlessly behind traffic lights
            ZStack {
                VisualEffectBlurView(material: .sidebar, blendingMode: .behindWindow, state: .active)
                (colorScheme == .dark ? Color.white.opacity(0.02) : Color.white.opacity(0.32))
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 4) {
                    Spacer().frame(height: 44)

                    ForEach(PrefsTab.allCases) { tab in
                        SidebarNavRow(
                            title: tab.title(l10n),
                            symbol: tab.symbol,
                            isSelected: selectedTab == tab
                        ) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                selectedTab = tab
                            }
                        }
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        if let appIcon = Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage {
                            Image(nsImage: appIcon)
                                .resizable()
                                .frame(width: 22, height: 22)
                        }
                        Text("Slip \(updateChecker.currentVersion)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        if updateChecker.hasUpdateAvailable {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 16)
                }
                .padding(.horizontal, 10)
            }
            .frame(width: 204)

            // Right Paste-style Clean Content Area extending seamlessly to top edge (zero harsh vertical seam)
            ZStack {
                Color(nsColor: colorScheme == .dark ? .windowBackgroundColor : .white)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(selectedTab.title(l10n))
                            .font(.system(size: 18, weight: .semibold))
                            .padding(.top, 20)

                        switch selectedTab {
                        case .general: generalTab
                        case .shortcuts: shortcutsTab
                        case .privacy: privacyTab
                        case .lan: lanTab
                        case .tailscale: tailscaleTab
                        case .storage: storageTab
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.all, edges: .top)
        .frame(minWidth: 640, minHeight: 480)
        .onAppear {
            refreshLiveState()
        }
        .onChange(of: windowState.isVisible) { _, visible in
            if visible {
                refreshLiveState()
            } else {
                recordingAction = nil
            }
        }
        .onChange(of: selectedTab) { _, tab in
            recordingAction = nil
            if tab == .storage {
                refreshStorageBytes()
            } else if tab == .tailscale {
                tailscaleSyncManager.refreshStatus()
                tailscaleSyncManager.discoverDevices()
            }
        }
        .task(id: windowState.isVisible) {
            guard windowState.isVisible else { return }
            while !Task.isCancelled && windowState.isVisible {
                let trusted = AccessibilityHelper.isTrusted
                if trusted != accessibilityGranted {
                    accessibilityGranted = trusted
                }
                if trusted { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        .sheet(isPresented: $showingImportKeySheet) {
            ZStack {
                LiquidGlassBackdrop(material: .popover, cornerRadius: 16, showBorder: true)
                VStack(alignment: .leading, spacing: 14) {
                    Text(l10n.string(for: "ts.import_key_title")).font(.headline)
                    TextField(l10n.string(for: "ts.import_key_placeholder"), text: $importKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    HStack {
                        Spacer()
                        Button(l10n.string(for: "action.cancel")) { showingImportKeySheet = false }
                            .keyboardShortcut(.cancelAction)
                        Button(l10n.string(for: "ts.import")) {
                            if tailscaleSyncManager.importLocalKey(importKeyDraft) {
                                showingImportKeySheet = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(importKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).count < 16)
                    }
                }
                .padding(20)
            }
            .frame(width: 380, height: 156)
        }
        .alert(l10n.string(for: "menu.clear_confirm_title"), isPresented: $showingClearHistoryConfirm) {
            Button(l10n.string(for: "action.cancel"), role: .cancel) {}
            Button(l10n.string(for: "action.clear"), role: .destructive) {
                try? database.clearHistory()
                cleanupScheduler.runCleanupInBackground { _ in
                    refreshStorageBytes()
                    NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
                }
            }
        } message: {
            Text(l10n.string(for: "menu.clear_confirm_msg"))
        }
    }

    private func commitPortDraft() {
        if let parsed = Int(portDraft), (1024...65535).contains(parsed) {
            if parsed != settings.tailscalePort {
                settings.tailscalePort = parsed
                tailscaleSyncManager.restartListenerIfEnabled()
            }
        } else {
            portDraft = "\(settings.tailscalePort)"
        }
    }

    private func refreshLiveState() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        accessibilityGranted = AccessibilityHelper.isTrusted
        portDraft = "\(settings.tailscalePort)"
        tailscaleSyncManager.refreshStatus()
        refreshStorageBytes()
    }

    private func refreshStorageBytes() {
        let storage = blobStorage
        DispatchQueue.global(qos: .utility).async {
            let bytes = storage.totalDiskUsageBytes()
            DispatchQueue.main.async {
                storageBytes = bytes
            }
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            LiquidGlassSection {
                HStack {
                    Text(l10n.string(for: "prefs.language"))
                    Spacer()
                    Picker("", selection: $l10n.language) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.nativeDisplayName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                SwitchRow(title: l10n.string(for: "prefs.launch_login"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = (SMAppService.mainApp.status == .enabled)
                        }
                    }

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                SwitchRow(title: l10n.string(for: "prefs.plain_text"), isOn: $settings.alwaysPasteAsPlainText)

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                HStack(spacing: 10) {
                    Text(l10n.string(for: "prefs.sound_effects"))
                        .font(.system(size: 13))
                    Spacer()
                    LiquidGlassPillButton(title: l10n.string(for: "prefs.preview_sound"), systemImage: "speaker.wave.2") {
                        SoundFeedback.playCopy(settings: settings, force: true)
                    }
                    Toggle("", isOn: $settings.soundEffectsEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                SwitchRow(title: l10n.string(for: "prefs.fetch_links"), isOn: $settings.fetchLinkMetadata)
            }

            // Paste-style 5-stop Keep History Slider
            LiquidGlassSection(l10n.string(for: "prefs.keep_history")) {
                let allPeriods = RetentionPeriod.allCases
                let currentIdx = Double(allPeriods.firstIndex(of: settings.retentionPeriod) ?? 2)
                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { currentIdx },
                            set: { val in
                                let i = max(0, min(allPeriods.count - 1, Int(round(val))))
                                settings.retentionPeriod = allPeriods[i]
                            }
                        ),
                        in: 0...Double(allPeriods.count - 1),
                        step: 1
                    )
                    .tint(.accentColor)

                    HStack {
                        ForEach(allPeriods) { period in
                            Text(period.displayName)
                                .font(.system(size: 11, weight: period == settings.retentionPeriod ? .semibold : .regular))
                                .foregroundColor(period == settings.retentionPeriod ? .primary : .secondary)
                            if period != allPeriods.last {
                                Spacer()
                            }
                        }
                    }
                }
            }

            LiquidGlassSection(l10n.string(for: "prefs.accessibility")) {
                HStack(spacing: 12) {
                    Image(systemName: accessibilityGranted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.system(size: 22))
                        .foregroundColor(accessibilityGranted ? .green : .orange)
                    Text(accessibilityGranted ? l10n.string(for: "prefs.accessibility_ok") : l10n.string(for: "prefs.accessibility_missing"))
                        .font(.system(size: 12.5))
                        .foregroundColor(accessibilityGranted ? .primary : .orange)
                    Spacer()
                    if !accessibilityGranted {
                        LiquidGlassPillButton(
                            title: l10n.string(for: "panel.grant_access"),
                            systemImage: "lock.open",
                            accent: .accentColor,
                            isActive: true
                        ) {
                            AccessibilityHelper.requestAccess()
                        }
                    }
                    LiquidGlassPillButton(title: l10n.string(for: "prefs.refresh"), systemImage: "arrow.clockwise") {
                        accessibilityGranted = AccessibilityHelper.isTrusted
                    }
                }
            }

            LiquidGlassSection(l10n.string(for: "update.section")) {
                SwitchRow(title: l10n.string(for: "update.auto_check"), isOn: $settings.autoCheckUpdates)

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(l10n.string(for: "update.current_version")): v\(updateChecker.currentVersion)")
                                .font(.system(size: 13))
                            if case .updateAvailable(let release) = updateChecker.state {
                                Text("→ v\(release.version)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.accentColor)
                            }
                        }
                        updateStatusLabel
                    }

                    Spacer()

                    if case .updateAvailable(let release) = updateChecker.state {
                        let canAutoInstall = updateChecker.supportsInAppInstall && release.downloadURL?.pathExtension.lowercased() == "zip"
                        LiquidGlassPillButton(
                            title: canAutoInstall ? l10n.string(for: "update.install_relaunch") : l10n.string(for: "update.download"),
                            systemImage: "arrow.down.circle.fill",
                            accent: .accentColor,
                            isActive: true
                        ) {
                            updateChecker.installUpdate(for: release, showProgressWindow: false)
                        }
                    } else if case .downloading = updateChecker.state {
                        LiquidGlassPillButton(
                            title: l10n.string(for: "action.cancel"),
                            systemImage: "xmark"
                        ) {
                            updateChecker.cancelDownload()
                        }
                    }

                    LiquidGlassPillButton(
                        title: l10n.string(for: "update.check_now"),
                        systemImage: "arrow.triangle.2.circlepath"
                    ) {
                        updateChecker.checkForUpdates(manual: true)
                    }
                    .disabled(updateChecker.state.isBusy)
                }

                if case .downloading(_, let progress) = updateChecker.state {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                } else if case .installing = updateChecker.state {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
        }
    }

    @ViewBuilder
    private var updateStatusLabel: some View {
        switch updateChecker.state {
        case .idle:
            Button {
                NSWorkspace.shared.open(updateChecker.releasesPageURL)
            } label: {
                Text("github.com/\(updateChecker.repository)")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        case .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(l10n.string(for: "update.checking"))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
        case .upToDate:
            Text(l10n.string(for: "update.up_to_date_inline"))
                .font(.system(size: 11.5))
                .foregroundColor(.green)
        case .updateAvailable(let release):
            Button {
                updateChecker.openReleasePage(for: release)
            } label: {
                Text("\(l10n.string(for: "update.available_badge")) · \(l10n.string(for: "update.view_release"))")
                    .font(.system(size: 11.5))
                    .foregroundColor(.accentColor)
            }
            .buttonStyle(.plain)
        case .downloading(_, let progress):
            Text(String(format: l10n.string(for: "update.downloading_pct"), Int(round(progress * 100))))
                .font(.system(size: 11.5))
                .foregroundColor(.accentColor)
        case .installing:
            Text(l10n.string(for: "update.installing_msg"))
                .font(.system(size: 11.5))
                .foregroundColor(.accentColor)
        case .error(let message):
            Text(message)
                .font(.system(size: 11.5))
                .foregroundColor(.orange)
                .lineLimit(2)
        }
    }

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(l10n.string(for: "prefs.shortcuts_hint"))
                .font(.caption)
                .foregroundColor(.secondary)

            if let conflictMessage {
                Text(conflictMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            LiquidGlassSection {
                ForEach(Array(HotKeyAction.allCases.enumerated()), id: \.element.id) { idx, action in
                    if idx > 0 { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5) }
                    HStack {
                        Text(action.displayName).font(.system(size: 13))
                        Spacer()
                        ShortcutRecorderButton(
                            combo: hotKeyManager.bindings[action] ?? action.defaultCombo,
                            isRecording: recordingAction == action,
                            recordingPrompt: l10n.string(for: "prefs.press_keys"),
                            onStartRecording: {
                                conflictMessage = nil
                                recordingAction = (recordingAction == action) ? nil : action
                            },
                            onCancel: {
                                recordingAction = nil
                            },
                            onRecorded: { newCombo in
                                recordingAction = nil
                                if let conflict = hotKeyManager.updateCombo(newCombo, for: action) {
                                    conflictMessage = "\(newCombo.displayString) ↔ \(conflict.displayName)"
                                }
                            }
                        )
                    }
                }
            }

            HStack {
                Spacer()
                LiquidGlassPillButton(title: l10n.string(for: "prefs.reset_defaults"), systemImage: "arrow.counterclockwise") {
                    conflictMessage = nil
                    hotKeyManager.resetDefaults()
                }
            }
        }
    }

    private var privacyTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            LiquidGlassSection {
                SwitchRow(title: l10n.string(for: "prefs.hide_capture"), isOn: $settings.hideFromScreenCapture)
                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)
                SwitchRow(title: l10n.string(for: "prefs.hide_notes_capture"), isOn: $settings.hideStickyNotesFromScreenCapture)
                    .disabled(!settings.hideFromScreenCapture)
            }

            LiquidGlassSection(l10n.string(for: "prefs.ignored_apps")) {
                HStack {
                    TextField("com.1password.1password", text: $newBundleId)
                        .textFieldStyle(.roundedBorder)
                    LiquidGlassPillButton(title: l10n.string(for: "prefs.add"), systemImage: "plus", isActive: true) {
                        let trimmed = newBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !settings.ignoredBundleIDs.contains(trimmed) {
                            settings.ignoredBundleIDs.append(trimmed)
                            newBundleId = ""
                        }
                    }
                }

                ForEach(settings.ignoredBundleIDs, id: \.self) { bundle in
                    HStack {
                        Text(bundle).font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) {
                            settings.ignoredBundleIDs.removeAll { $0 == bundle }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var lanTab: some View {
        LiquidGlassSection {
            SwitchRow(title: l10n.string(for: "prefs.lan_auto_copy"), isOn: $settings.lanAutoCopyReceived)
            Divider().opacity(0.2)
            SwitchRow(title: l10n.string(for: "prefs.lan_allow_upload"), isOn: $settings.lanAllowUploadByDefault)
            Divider().opacity(0.2)
            HStack {
                Text("\(l10n.string(for: "prefs.lan_max_upload")): \(settings.lanMaxUploadMB) MB")
                Spacer()
                Stepper("", value: $settings.lanMaxUploadMB, in: 10...2048, step: 50)
                    .labelsHidden()
            }
            Divider().opacity(0.2)
            HStack {
                Text(l10n.string(for: "prefs.lan_auto_close"))
                Spacer()
                Picker("", selection: $settings.lanAutoClosePolicy) {
                    ForEach(LANAutoClosePolicy.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .labelsHidden()
                .frame(width: 190)
            }
        }
    }

    private var tailscaleTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. Local Sync Service
            LiquidGlassSection(l10n.string(for: "ts.section_service")) {
                HStack {
                    Text(l10n.string(for: "ts.enable_listener")).font(.system(size: 13))
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { settings.tailscaleEnabled },
                        set: { tailscaleSyncManager.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                HStack(spacing: 8) {
                    Text(l10n.string(for: "ts.status_label")).font(.system(size: 13))
                    Spacer()
                    Circle()
                        .fill(tailscaleSyncManager.isListening ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(tailscaleSyncManager.statusMessage)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let ip = tailscaleSyncManager.localTailscaleIP ?? tailscaleSyncManager.localLANIP {
                        LiquidGlassPillButton(title: copiedLocalIP ? l10n.string(for: "action.copied") : l10n.string(for: "ts.copy_ip")) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(ip, forType: .string)
                            pb.setData(Data(), forType: SlipPasteboardTypes.internalMarker)
                            copiedLocalIP = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copiedLocalIP = false }
                        }
                    }
                    LiquidGlassPillButton(title: l10n.string(for: "prefs.refresh")) {
                        tailscaleSyncManager.refreshStatus()
                    }
                }

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                HStack {
                    Text(l10n.string(for: "ts.listen_port")).font(.system(size: 13))
                    Spacer()
                    TextField("9477", text: $portDraft)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .font(.system(size: 13, design: .monospaced))
                        .frame(width: 96)
                        .focused($portFieldFocused)
                        .onSubmit { commitPortDraft() }
                        .onChange(of: portFieldFocused) { _, focused in
                            if !focused { commitPortDraft() }
                        }
                        .onDisappear { commitPortDraft() }
                }

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                SwitchRow(title: l10n.string(for: "ts.auto_push"), isOn: $settings.tailscaleAutoPush)

                Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                SwitchRow(title: l10n.string(for: "ts.auto_write_pb"), isOn: $settings.tailscaleAutoWritePasteboard)
            }

            // 2. Auto-Discovered Devices (LAN Bonjour + Tailscale Tailnet)
            LiquidGlassSection(l10n.string(for: "ts.section_discovered")) {
                HStack {
                    if let feedback = tailscaleSyncManager.lastSyncFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    LiquidGlassPillButton(
                        title: tailscaleSyncManager.isScanning ? l10n.string(for: "ts.scanning") : l10n.string(for: "ts.scan_now"),
                        systemImage: "dot.radiowaves.left.and.right",
                        accent: .accentColor,
                        isActive: tailscaleSyncManager.isScanning
                    ) {
                        tailscaleSyncManager.discoverDevices()
                    }
                    .disabled(tailscaleSyncManager.isScanning)
                }

                if tailscaleSyncManager.discoveredDevices.isEmpty {
                    Text(l10n.string(for: "ts.no_discovered"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(Array(tailscaleSyncManager.discoveredDevices.enumerated()), id: \.element.id) { idx, device in
                        if idx > 0 { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5) }
                        HStack(spacing: 10) {
                            Image(systemName: device.source == "tailscale" ? "point.3.connected.trianglepath.dotted" : "wifi")
                                .font(.system(size: 13))
                                .foregroundColor(device.source == "tailscale" ? .purple : .blue)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(device.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    Text(device.source == "tailscale" ? "Tailscale" : "LAN")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background((device.source == "tailscale" ? Color.purple : Color.blue).opacity(0.16))
                                        .foregroundColor(device.source == "tailscale" ? .purple : .blue)
                                        .clipShape(Capsule())
                                }
                                Text("\(device.address):\(device.port)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            if tailscaleSyncManager.isAlreadyPaired(address: device.address) {
                                Text(l10n.string(for: "ts.paired_badge"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.green)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.14))
                                    .clipShape(Capsule())
                            } else {
                                let isPairingThis = tailscaleSyncManager.pairingDeviceId == device.id
                                LiquidGlassPillButton(
                                    title: isPairingThis ? l10n.string(for: "ts.pairing") : l10n.string(for: "ts.pair_btn"),
                                    systemImage: "link.badge.plus",
                                    accent: .accentColor,
                                    isActive: true
                                ) {
                                    tailscaleSyncManager.requestPairing(with: device)
                                }
                                .disabled(tailscaleSyncManager.pairingDeviceId != nil)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            // 3. Paired Devices (Multi-Device)
            LiquidGlassSection(l10n.string(for: "ts.section_paired")) {
                if settings.syncPeers.isEmpty {
                    Text(l10n.string(for: "ts.no_paired"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(Array(settings.syncPeers.enumerated()), id: \.element.id) { idx, peer in
                        if idx > 0 { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5) }
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { peer.isEnabled },
                                set: { tailscaleSyncManager.togglePeer(id: peer.id, enabled: $0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                Text("\(peer.address):\(peer.port)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            LiquidGlassIconButton(
                                systemImage: "bolt.horizontal.circle",
                                isActive: false,
                                helpText: l10n.string(for: "ts.test_conn")
                            ) {
                                tailscaleSyncManager.testConnection(peer: peer)
                            }

                            LiquidGlassIconButton(
                                systemImage: "arrow.down.circle",
                                isActive: false,
                                helpText: l10n.string(for: "ts.pull_now")
                            ) {
                                tailscaleSyncManager.pullFromPeer(peer, limit: 20)
                            }

                            LiquidGlassIconButton(
                                systemImage: "trash",
                                isActive: false,
                                helpText: l10n.string(for: "ts.remove")
                            ) {
                                tailscaleSyncManager.removePeer(id: peer.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                    HStack {
                        Spacer()
                        LiquidGlassPillButton(
                            title: tailscaleSyncManager.isSyncing ? l10n.string(for: "ts.pulling") : l10n.string(for: "ts.pull_all"),
                            systemImage: "arrow.down.circle",
                            accent: .accentColor,
                            isActive: true
                        ) {
                            tailscaleSyncManager.pullFromAllPeers(limit: 20)
                        }
                        .disabled(tailscaleSyncManager.isSyncing)
                    }
                }
            }

            // 4. Collapsible Manual / Advanced Setup (fallback)
            LiquidGlassSection {
                DisclosureGroup(l10n.string(for: "ts.manual_add"), isExpanded: $showManualPeerSection) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField(l10n.string(for: "ts.peer_placeholder"), text: $manualPeerAddress)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                            SecureField(l10n.string(for: "ts.peer_key_placeholder"), text: $manualPeerKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                            LiquidGlassPillButton(title: l10n.string(for: "ts.add_device"), systemImage: "plus", isActive: true) {
                                tailscaleSyncManager.addManualPeer(
                                    name: "",
                                    address: manualPeerAddress,
                                    port: settings.tailscalePort,
                                    sharedKey: manualPeerKey
                                )
                                manualPeerAddress = ""
                                manualPeerKey = ""
                            }
                            .disabled(manualPeerAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5)

                        HStack(spacing: 6) {
                            Text(l10n.string(for: "ts.local_key"))
                                .font(.system(size: 12.5))
                            Spacer()
                            Text(TailscaleSyncManager.maskKey(settings.tailscaleLocalKey))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            LiquidGlassPillButton(title: copiedLocalKey ? l10n.string(for: "action.copied") : l10n.string(for: "action.copy")) {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(settings.tailscaleLocalKey, forType: .string)
                                pb.setData(Data(), forType: SlipPasteboardTypes.internalMarker)
                                copiedLocalKey = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copiedLocalKey = false }
                            }
                            LiquidGlassPillButton(title: l10n.string(for: "ts.import")) {
                                importKeyDraft = ""
                                showingImportKeySheet = true
                            }
                            LiquidGlassPillButton(title: l10n.string(for: "ts.reset")) {
                                tailscaleSyncManager.resetLocalKey()
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 12.5, weight: .medium))
            }
        }
    }

    private var storageTab: some View {
        LiquidGlassSection {
            HStack {
                Text(l10n.string(for: "prefs.blob_cache_size"))
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(.secondary)
            }
            Divider().opacity(0.2)
            HStack {
                LiquidGlassPillButton(title: l10n.string(for: "prefs.run_gc"), systemImage: "sparkles") {
                    cleanupScheduler.runCleanupInBackground { _ in
                        refreshStorageBytes()
                    }
                }
                Spacer()
                LiquidGlassPillButton(title: l10n.string(for: "prefs.clear_history"), systemImage: "trash", accent: .red, isActive: true) {
                    showingClearHistoryConfirm = true
                }
            }
            Text(l10n.string(for: "prefs.gc_note"))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

private struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

private struct SidebarNavRow: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(isSelected ? .white : .accentColor)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : .primary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.06) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct ShortcutRecorderButton: View {
    let combo: HotKeyCombo
    let isRecording: Bool
    let recordingPrompt: String
    let onStartRecording: () -> Void
    let onCancel: () -> Void
    let onRecorded: (HotKeyCombo) -> Void

    @State private var monitor: Any?

    var body: some View {
        LiquidGlassPillButton(
            title: isRecording ? recordingPrompt : combo.displayString,
            accent: .accentColor,
            isActive: isRecording
        ) {
            onStartRecording()
        }
        .onChange(of: isRecording) { _, active in
            if active {
                installMonitor()
            } else {
                removeMonitor()
            }
        }
        .onAppear {
            if isRecording && monitor == nil {
                installMonitor()
            }
        }
        .onDisappear {
            removeMonitor()
        }
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if Int(event.keyCode) == kVK_Escape && mods.isEmpty {
                onCancel()
                return nil
            }
            guard !mods.isEmpty else { return nil }
            // Prevent hijacking Cmd+Q / Cmd+W
            if mods == .command && (Int(event.keyCode) == kVK_ANSI_Q || Int(event.keyCode) == kVK_ANSI_W) {
                NSSound.beep()
                return nil
            }
            let recorded = HotKeyCombo(keyCode: event.keyCode, modifierFlags: mods)
            onRecorded(recorded)
            return nil
        }
    }

    private func removeMonitor() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}
