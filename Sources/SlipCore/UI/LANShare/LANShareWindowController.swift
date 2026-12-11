import AppKit
import SwiftUI

public final class LANShareWindowController: NSObject, NSWindowDelegate {
    private let server: LANShareServer
    private let settings: SlipSettings
    private var window: NSWindow?
    private var lastPayload = LANSharedPayload()
    private var lastAllowUpload: Bool?

    public init(server: LANShareServer, settings: SlipSettings = .shared) {
        self.server = server
        self.settings = settings
    }

    public func open(payload: LANSharedPayload = LANSharedPayload(), allowUpload: Bool? = nil) {
        lastPayload = payload
        lastAllowUpload = allowUpload
        server.start(payload: payload, allowUpload: allowUpload)

        if window == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 430, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.minSize = NSSize(width: 400, height: 520)
            win.title = L10n.t("lan.title")
            win.titleVisibility = .hidden
            LiquidGlassWindowStyler.configure(win, cornerRadius: 18)
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.contentView = NSHostingView(rootView: LANShareView(
                server: server,
                settings: settings,
                onRestartServer: { [weak self] in
                    guard let self else { return }
                    self.server.start(payload: self.lastPayload, allowUpload: self.lastAllowUpload)
                }
            ))
            win.center()
            self.window = win
        }

        window?.title = L10n.t("lan.title")
        LiquidGlassWindowStyler.bringToFront(window)
    }

    public func windowWillClose(_ notification: Notification) {
        if settings.lanAutoClosePolicy == .onWindowClose {
            server.stop()
        }
        if let win = notification.object as? NSWindow {
            LiquidGlassWindowStyler.handleStandardWindowClosed(win)
        }
    }
}

private struct LANShareView: View {
    @ObservedObject var server: LANShareServer
    @ObservedObject var settings: SlipSettings
    let onRestartServer: () -> Void
    @ObservedObject private var l10n = L10n.shared
    @State private var copiedLink = false
    @State private var qrImage: NSImage?

    var body: some View {
        ZStack {
            LiquidGlassBackdrop(material: .hudWindow, cornerRadius: 18, showBorder: true)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "qrcode")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.accentColor)
                    Text(l10n.string(for: "lan.title"))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                }
                .padding(.top, 26)
                .padding(.horizontal, 18)
                .padding(.bottom, 10)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 14) {
                if let urlStr = server.shareURLString,
                   let qr = qrImage {
                    VStack(spacing: 10) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 184, height: 184)
                            .padding(12)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)

                        Text(urlStr)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .padding(.horizontal, 16)

                        HStack(spacing: 10) {
                            LiquidGlassPillButton(
                                title: copiedLink ? l10n.string(for: "action.copied") : l10n.string(for: "lan.copy_link"),
                                systemImage: copiedLink ? "checkmark" : "doc.on.doc",
                                accent: .accentColor,
                                isActive: true
                            ) {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(urlStr, forType: .string)
                                pb.setData(Data(), forType: SlipPasteboardTypes.internalMarker)
                                copiedLink = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copiedLink = false }
                            }

                            LiquidGlassPillButton(title: l10n.string(for: "lan.stop_server"), systemImage: "stop.circle") {
                                server.stop()
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text(server.lastError ?? l10n.string(for: "lan.server_stopped"))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        LiquidGlassPillButton(title: l10n.string(for: "lan.start_server"), systemImage: "play.circle", isActive: true) {
                            onRestartServer()
                        }
                    }
                    .frame(height: 210)
                }

                LiquidGlassSection {
                    if !server.availableInterfaces.isEmpty {
                        HStack {
                            Text(l10n.string(for: "lan.network_ip")).font(.system(size: 12.5))
                            Spacer()
                            Picker("", selection: $server.selectedInterface) {
                                ForEach(server.availableInterfaces) { iface in
                                    Text(iface.displayLabel).tag(Optional(iface))
                                }
                            }
                            .labelsHidden()
                            .frame(width: 210)
                        }
                    }

                    Divider().opacity(0.2)

                    HStack {
                        Text(l10n.string(for: "lan.allow_device_send")).font(.system(size: 13))
                        Spacer()
                        Toggle("", isOn: $server.allowUpload)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    Divider().opacity(0.2)

                    HStack {
                        Text(l10n.string(for: "lan.require_passcode")).font(.system(size: 13))
                        Spacer()
                        if server.passcodeEnabled {
                            Text(server.passcode)
                                .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.20))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            LiquidGlassIconButton(systemImage: "arrow.clockwise", isActive: false) {
                                server.regeneratePasscode()
                            }
                        }
                        Toggle("", isOn: $server.passcodeEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    Divider().opacity(0.2)

                    HStack {
                        Text(l10n.string(for: "prefs.lan_auto_close")).font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: $settings.lanAutoClosePolicy) {
                            ForEach(LANAutoClosePolicy.allCases) { p in
                                Text(p.displayName).tag(p)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                }
                .padding(.horizontal, 16)

                LiquidGlassSection(l10n.string(for: "lan.activity_log")) {
                    if server.events.isEmpty {
                        Text(l10n.string(for: "lan.waiting"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(server.events) { ev in
                                    HStack {
                                        Text(ev.direction)
                                            .font(.caption2.bold())
                                            .foregroundColor(ev.direction == "Received" ? .green : .blue)
                                        Text(ev.summary).font(.caption).lineLimit(1)
                                        Spacer()
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 68)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                    }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 520)
        .onAppear {
            regenerateQR(for: server.shareURLString)
        }
        .onChange(of: server.shareURLString) { _, newURL in
            regenerateQR(for: newURL)
        }
    }

    private func regenerateQR(for urlStr: String?) {
        guard let urlStr else {
            qrImage = nil
            return
        }
        qrImage = QRCodeGenerator.generate(from: urlStr, scale: 8)
    }
}
