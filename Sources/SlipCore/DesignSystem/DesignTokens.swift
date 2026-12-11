import SwiftUI
import AppKit

public enum SlipDesign {
    // Main panel metrics
    public static let panelHeight: CGFloat = 336
    public static let topBarHeight: CGFloat = 48
    public static let cardListHeight: CGFloat = 264
    public static let bottomBarHeight: CGFloat = 24
    public static let panelHorizontalMargin: CGFloat = 16

    // Card metrics
    public static let cardWidth: CGFloat = 256
    public static let cardHeight: CGFloat = 240
    public static let cardCornerRadius: CGFloat = 12
    public static let cardHeaderHeight: CGFloat = 36
    public static let cardContentHeight: CGFloat = 176
    public static let cardFooterHeight: CGFloat = 28

    // Animation
    public static let panelAnimationDuration: TimeInterval = 0.22
}

public enum PinboardColorToken: String, CaseIterable, Codable, Identifiable, Sendable {
    case blue
    case purple
    case pink
    case orange
    case green
    case gray

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .orange: return "Orange"
        case .green: return "Green"
        case .gray: return "Gray"
        }
    }

    public var color: Color {
        switch self {
        case .blue: return Color(red: 0.0, green: 0.48, blue: 1.0)
        case .purple: return Color(red: 0.69, green: 0.32, blue: 0.87)
        case .pink: return Color(red: 1.0, green: 0.18, blue: 0.33)
        case .orange: return Color(red: 1.0, green: 0.58, blue: 0.0)
        case .green: return Color(red: 0.20, green: 0.78, blue: 0.35)
        case .gray: return Color(red: 0.56, green: 0.56, blue: 0.58)
        }
    }
}

public enum StickyNoteTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case yellow
    case blue
    case mint
    case pink
    case gray

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .yellow: return "Yellow"
        case .blue: return "Blue"
        case .mint: return "Mint"
        case .pink: return "Pink"
        case .gray: return "Gray"
        }
    }

    public func backgroundColor(for colorScheme: ColorScheme) -> Color {
        switch (self, colorScheme) {
        case (.yellow, .light): return Color(hex: 0xFFF9C4)
        case (.yellow, .dark): return Color(hex: 0x3A351E)
        case (.blue, .light): return Color(hex: 0xE3F2FD)
        case (.blue, .dark): return Color(hex: 0x1C2D3D)
        case (.mint, .light): return Color(hex: 0xE8F5E9)
        case (.mint, .dark): return Color(hex: 0x1D3527)
        case (.pink, .light): return Color(hex: 0xFCE4EC)
        case (.pink, .dark): return Color(hex: 0x3B202A)
        case (.gray, .light): return Color(hex: 0xF5F5F7)
        case (.gray, .dark): return Color(hex: 0x2C2C2E)
        @unknown default: return Color(hex: 0xFFF9C4)
        }
    }

    public func headerColor(for colorScheme: ColorScheme) -> Color {
        switch (self, colorScheme) {
        case (.yellow, .light): return Color(hex: 0xFFF176)
        case (.yellow, .dark): return Color(hex: 0x4D4523)
        case (.blue, .light): return Color(hex: 0xBBDEFB)
        case (.blue, .dark): return Color(hex: 0x243B52)
        case (.mint, .light): return Color(hex: 0xC8E6C9)
        case (.mint, .dark): return Color(hex: 0x254733)
        case (.pink, .light): return Color(hex: 0xF8BBD0)
        case (.pink, .dark): return Color(hex: 0x4F2937)
        case (.gray, .light): return Color(hex: 0xE5E5EA)
        case (.gray, .dark): return Color(hex: 0x3A3A3C)
        @unknown default: return Color(hex: 0xFFF176)
        }
    }

    public var swatchColor: Color {
        switch self {
        case .yellow: return Color(hex: 0xFFD54F)
        case .blue: return Color(hex: 0x64B5F6)
        case .mint: return Color(hex: 0x81C784)
        case .pink: return Color(hex: 0xF06292)
        case .gray: return Color(hex: 0xAEAEB2)
        }
    }

    public func glassTint(for colorScheme: ColorScheme) -> Color {
        switch (self, colorScheme) {
        case (.yellow, .light): return Color(hex: 0xFFE98A).opacity(0.46)
        case (.yellow, .dark): return Color(hex: 0xB89B2E).opacity(0.24)
        case (.blue, .light): return Color(hex: 0x93D0FF).opacity(0.40)
        case (.blue, .dark): return Color(hex: 0x2574C7).opacity(0.24)
        case (.mint, .light): return Color(hex: 0x99EBB4).opacity(0.40)
        case (.mint, .dark): return Color(hex: 0x248A57).opacity(0.24)
        case (.pink, .light): return Color(hex: 0xFFA8C6).opacity(0.40)
        case (.pink, .dark): return Color(hex: 0xB83B6B).opacity(0.24)
        case (.gray, .light): return Color.white.opacity(0.36)
        case (.gray, .dark): return Color.white.opacity(0.08)
        @unknown default: return Color.white.opacity(0.25)
        }
    }

    public func headerGlassTint(for colorScheme: ColorScheme) -> Color {
        switch (self, colorScheme) {
        case (.yellow, .light): return Color(hex: 0xFFD54F).opacity(0.34)
        case (.yellow, .dark): return Color(hex: 0xD4AF37).opacity(0.24)
        case (.blue, .light): return Color(hex: 0x64B5F6).opacity(0.30)
        case (.blue, .dark): return Color(hex: 0x3B82F6).opacity(0.26)
        case (.mint, .light): return Color(hex: 0x66BB6A).opacity(0.28)
        case (.mint, .dark): return Color(hex: 0x22C55E).opacity(0.24)
        case (.pink, .light): return Color(hex: 0xF06292).opacity(0.28)
        case (.pink, .dark): return Color(hex: 0xEC4899).opacity(0.24)
        case (.gray, .light): return Color.black.opacity(0.05)
        case (.gray, .dark): return Color.white.opacity(0.08)
        @unknown default: return Color.black.opacity(0.05)
        }
    }
}

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

public struct VisualEffectBlurView: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .active
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}
