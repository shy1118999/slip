import SwiftUI
import AppKit

/// High-performance O(1) memory cache for macOS app & file icons so SwiftUI card bodies NEVER hit disk on render.
public final class SystemIconCache: @unchecked Sendable {
    public static let shared = SystemIconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 200
    }

    public func appIcon(forBundleId bundleId: String?) -> NSImage? {
        guard let bundleId, !bundleId.isEmpty else { return nil }
        let key = "app:\(bundleId)" as NSString
        if let existing = cache.object(forKey: key) {
            return existing
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        cache.setObject(icon, forKey: key)
        return icon
    }

    public func fileIcon(forPath path: String) -> NSImage {
        let key = "file:\(path)" as NSString
        if let existing = cache.object(forKey: key) {
            return existing
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 64, height: 64)
        cache.setObject(icon, forKey: key)
        return icon
    }
}

/// Applies macOS Liquid Glass window chrome (transparent titlebar, full-size behind-window blur, no opaque grey backdrop).
public enum LiquidGlassWindowStyler {
    public static func configure(_ window: NSWindow, cornerRadius: CGFloat = 16) {
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
    }

    private static var openStandardWindows = NSHashTable<NSWindow>.weakObjects()

    /// Brings a standard window (Preferences, LAN Share, Notes Manager) strictly above Finder on macOS 14+
    /// using the official Paste/Raycast pattern: temporarily switch to `.regular` activation policy while open,
    /// then automatically return to `.accessory` (menu-bar only) when all standard windows close.
    public static func bringToFront(_ window: NSWindow?, isStandardWindow: Bool = true) {
        guard let window else { return }
        if isStandardWindow {
            openStandardWindows.add(window)
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            if !window.collectionBehavior.contains(.canJoinAllSpaces) {
                window.collectionBehavior.insert(.moveToActiveSpace)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // Re-assert activation on next runloop tick after macOS processes policy transition from .accessory -> .regular
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    public static func handleStandardWindowClosed(_ window: NSWindow) {
        openStandardWindows.remove(window)
        let hasRemainingVisible = openStandardWindows.allObjects.contains { $0.isVisible && $0 != window }
        if !hasRemainingVisible && NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

/// Full-window Liquid Glass backdrop combining behind-window vibrancy, specular diagonal light sheen, and luminous rim.
public struct LiquidGlassBackdrop: View {
    public var material: NSVisualEffectView.Material
    public var cornerRadius: CGFloat
    public var showBorder: Bool
    @Environment(\.colorScheme) private var colorScheme

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        cornerRadius: CGFloat = 18,
        showBorder: Bool = true
    ) {
        self.material = material
        self.cornerRadius = cornerRadius
        self.showBorder = showBorder
    }

    public var body: some View {
        ZStack {
            VisualEffectBlurView(material: material, blendingMode: .behindWindow, state: .active)

            // Liquid Glass diagonal top-left specular sheen
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color.white.opacity(0.11), Color.white.opacity(0.02), Color.clear, Color.white.opacity(0.05)]
                    : [Color.white.opacity(0.55), Color.white.opacity(0.18), Color.white.opacity(0.06), Color.white.opacity(0.28)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            Group {
                if showBorder {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.32), Color.white.opacity(0.08), Color.white.opacity(0.18)]
                                    : [Color.white.opacity(0.85), Color.black.opacity(0.08), Color.white.opacity(0.55)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
            }
            .allowsHitTesting(false)
        )
    }
}

/// Frosted Liquid Glass grouped section card for Preferences, LAN Share, Quick Look, etc.
public struct LiquidGlassSection<Content: View>: View {
    public let title: String?
    @ViewBuilder public let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    public init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.036))
            )
        }
    }
}

/// Interactive Liquid Glass capsule button with smooth hover highlight.
public struct LiquidGlassPillButton: View {
    public let title: String
    public let systemImage: String?
    public let accent: Color?
    public let isActive: Bool
    public let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    public init(
        title: String,
        systemImage: String? = nil,
        accent: Color? = nil,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.accent = accent
        self.isActive = isActive
        self.action = action
    }

    public var body: some View {
        let effectiveHover = isHovered && isEnabled
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(pillBackground(hovered: effectiveHover))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive
                            ? (accent ?? Color.accentColor).opacity(0.65)
                            : (colorScheme == .dark
                               ? Color.white.opacity(effectiveHover ? 0.34 : 0.14)
                               : Color.black.opacity(effectiveHover ? 0.18 : 0.11)),
                        lineWidth: 1
                    )
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(effectiveHover ? 1.02 : 1.0)
            .animation(.easeOut(duration: 0.12), value: effectiveHover)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private func pillBackground(hovered: Bool) -> Color {
        if isActive {
            return (accent ?? Color.accentColor).opacity(colorScheme == .dark ? 0.30 : 0.22)
        }
        if hovered {
            return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        }
        return colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)
    }
}

/// Interactive Liquid Glass circular icon button with smooth hover highlight.
public struct LiquidGlassIconButton: View {
    public let systemImage: String
    public let isActive: Bool
    public let helpText: String
    public let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    public init(
        systemImage: String,
        isActive: Bool = false,
        helpText: String = "",
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.isActive = isActive
        self.helpText = helpText
        self.action = action
    }

    public var body: some View {
        let effectiveHover = isHovered && isEnabled
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(isActive ? .accentColor : .primary.opacity(effectiveHover ? 1.0 : 0.78))
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(
                            isActive
                                ? Color.accentColor.opacity(0.20)
                                : (effectiveHover
                                   ? (colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.09))
                                   : (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)))
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(effectiveHover ? 0.35 : 0.12)
                                : Color.black.opacity(effectiveHover ? 0.18 : 0.10),
                            lineWidth: 0.8
                        )
                )
                .opacity(isEnabled ? 1.0 : 0.45)
                .scaleEffect(effectiveHover ? 1.06 : 1.0)
                .animation(.easeOut(duration: 0.12), value: effectiveHover)
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { isHovered = $0 }
    }
}
