import SwiftUI
import UIKit

enum AppThemeAccent: String, CaseIterable, Identifiable, Sendable {
    case glacier
    case apricot
    case sage
    case amber

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .glacier: "冰川蓝"
        case .apricot: "暖杏橘"
        case .sage: "松烟青"
        case .amber: "鎏金琥珀"
        }
    }

    var swatchColor: Color {
        switch self {
        case .glacier: Color(hex: 0x2563EB)
        case .apricot: Color(hex: 0xD97742)
        case .sage: Color(hex: 0x1F7A63)
        case .amber: Color(hex: 0x9E7328)
        }
    }

    var dynamicTintColor: Color {
        Color(uiColor: UIColor { traits in
            let hex: UInt32
            switch (self, traits.userInterfaceStyle == .dark) {
            case (.glacier, false): hex = 0x2563EB
            case (.glacier, true): hex = 0x60A5FA
            case (.apricot, false): hex = 0xD97742
            case (.apricot, true): hex = 0xE8925C
            case (.sage, false): hex = 0x1F7A63
            case (.sage, true): hex = 0x46B99B
            case (.amber, false): hex = 0x9E7328
            case (.amber, true): hex = 0xD8A84E
            }
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        })
    }

    func accentColor(for colorScheme: ColorScheme) -> Color {
        switch (self, colorScheme) {
        case (.glacier, .light): Color(hex: 0x2563EB)
        case (.glacier, .dark): Color(hex: 0x60A5FA)
        case (.apricot, .light): Color(hex: 0xD97742)
        case (.apricot, .dark): Color(hex: 0xE8925C)
        case (.sage, .light): Color(hex: 0x1F7A63)
        case (.sage, .dark): Color(hex: 0x46B99B)
        case (.amber, .light): Color(hex: 0x9E7328)
        case (.amber, .dark): Color(hex: 0xD8A84E)
        @unknown default: swatchColor
        }
    }

    func heroTintColor(for colorScheme: ColorScheme) -> Color {
        accentColor(for: colorScheme).opacity(colorScheme == .dark ? 0.30 : 0.24)
    }

    func heroGradient(for colorScheme: ColorScheme) -> LinearGradient {
        let colors: [Color]
        switch (self, colorScheme) {
        case (.glacier, .light):
            colors = [Color(hex: 0x1E40AF, opacity: 0.90), Color(hex: 0x2563EB, opacity: 0.88), Color(hex: 0x0EA5E9, opacity: 0.82)]
        case (.glacier, .dark):
            colors = [Color(hex: 0x162C6B, opacity: 0.92), Color(hex: 0x1D4ED8, opacity: 0.86), Color(hex: 0x0369A1, opacity: 0.80)]
        case (.apricot, .light):
            colors = [Color(hex: 0xB84E24, opacity: 0.90), Color(hex: 0xD97742, opacity: 0.88), Color(hex: 0xEB985A, opacity: 0.84)]
        case (.apricot, .dark):
            colors = [Color(hex: 0x7A3217, opacity: 0.92), Color(hex: 0xAD5125, opacity: 0.86), Color(hex: 0xCE723C, opacity: 0.82)]
        case (.sage, .light):
            colors = [Color(hex: 0x125444, opacity: 0.92), Color(hex: 0x1F7A63, opacity: 0.88), Color(hex: 0x339C81, opacity: 0.82)]
        case (.sage, .dark):
            colors = [Color(hex: 0x0B382D, opacity: 0.94), Color(hex: 0x165E4B, opacity: 0.88), Color(hex: 0x22826A, opacity: 0.82)]
        case (.amber, .light):
            colors = [Color(hex: 0x6E4C16, opacity: 0.92), Color(hex: 0x9E7328, opacity: 0.88), Color(hex: 0xC6943B, opacity: 0.84)]
        case (.amber, .dark):
            colors = [Color(hex: 0x4E360E, opacity: 0.94), Color(hex: 0x78541B, opacity: 0.88), Color(hex: 0xA87A2C, opacity: 0.82)]
        @unknown default:
            colors = [swatchColor.opacity(0.92), swatchColor.opacity(0.78)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    func creditCardGradient(for colorScheme: ColorScheme, variant: Int = 0) -> LinearGradient {
        let isAlt = abs(variant) % 2 == 1
        let colors: [Color]
        switch (self, colorScheme) {
        case (.glacier, _):
            colors = isAlt
                ? [Color(hex: 0x0F172A, opacity: 0.92), Color(hex: 0x1E3A8A, opacity: 0.88), Color(hex: 0x0284C7, opacity: 0.80)]
                : [Color(hex: 0x172554, opacity: 0.92), Color(hex: 0x2563EB, opacity: 0.86), Color(hex: 0x38BDF8, opacity: 0.78)]
        case (.apricot, _):
            colors = isAlt
                ? [Color(hex: 0x3B2318, opacity: 0.92), Color(hex: 0x8F3F1E, opacity: 0.88), Color(hex: 0xD97742, opacity: 0.82)]
                : [Color(hex: 0x4A2516, opacity: 0.92), Color(hex: 0xB8552A, opacity: 0.86), Color(hex: 0xE8925C, opacity: 0.80)]
        case (.sage, _):
            colors = isAlt
                ? [Color(hex: 0x0B2620, opacity: 0.94), Color(hex: 0x155244, opacity: 0.88), Color(hex: 0x2E8F76, opacity: 0.80)]
                : [Color(hex: 0x0D3129, opacity: 0.92), Color(hex: 0x1F7A63, opacity: 0.86), Color(hex: 0x46B99B, opacity: 0.76)]
        case (.amber, _):
            colors = isAlt
                ? [Color(hex: 0x1F1A14, opacity: 0.94), Color(hex: 0x5C4318, opacity: 0.88), Color(hex: 0x9E7328, opacity: 0.82)]
                : [Color(hex: 0x2B2113, opacity: 0.94), Color(hex: 0x7A571C, opacity: 0.88), Color(hex: 0xC99840, opacity: 0.80)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    func expenseColor(for colorScheme: ColorScheme) -> Color {
        switch (self, colorScheme) {
        case (.apricot, .light): Color(hex: 0xC2410C)
        case (.apricot, .dark): Color(hex: 0xFB923C)
        case (.amber, .light): Color(hex: 0xB45309)
        case (.amber, .dark): Color(hex: 0xFBBF24)
        case (_, .light): Color(hex: 0xD9483B)
        case (_, .dark): Color(hex: 0xF87171)
        @unknown default: .orange
        }
    }

    func incomeColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x0F8A5F)
    }

    func canvasColors(for colorScheme: ColorScheme) -> [Color] {
        switch (self, colorScheme) {
        case (.glacier, .light):
            [Color(hex: 0xE2EEFE), Color(hex: 0xF4F7FC), Color(hex: 0xE7EEFA)]
        case (.glacier, .dark):
            [Color(hex: 0x0C172D), Color(hex: 0x0E1422), Color(hex: 0x141B2F)]
        case (.apricot, .light):
            [Color(hex: 0xFAF3E8), Color(hex: 0xF7F4EE), Color(hex: 0xF2E9DC)]
        case (.apricot, .dark):
            [Color(hex: 0x1B1612), Color(hex: 0x151210), Color(hex: 0x201A15)]
        case (.sage, .light):
            [Color(hex: 0xE5F3EE), Color(hex: 0xF2F7F5), Color(hex: 0xE4F0EC)]
        case (.sage, .dark):
            [Color(hex: 0x0D1916), Color(hex: 0x0E1513), Color(hex: 0x13211D)]
        case (.amber, .light):
            [Color(hex: 0xF5EFE4), Color(hex: 0xF4F2ED), Color(hex: 0xECE6DA)]
        case (.amber, .dark):
            [Color(hex: 0x161410), Color(hex: 0x101012), Color(hex: 0x1B1812)]
        @unknown default:
            [Color(hex: 0xE2EEFE), Color(hex: 0xF4F7FC), Color(hex: 0xE7EEFA)]
        }
    }

    func orbColors(for colorScheme: ColorScheme) -> (Color, Color) {
        switch (self, colorScheme) {
        case (.glacier, .light):
            (Color(hex: 0x60A5FA, opacity: 0.34), Color(hex: 0x818CF8, opacity: 0.24))
        case (.glacier, .dark):
            (Color(hex: 0x2563EB, opacity: 0.28), Color(hex: 0x0EA5E9, opacity: 0.20))
        case (.apricot, .light):
            (Color(hex: 0xFDBA74, opacity: 0.36), Color(hex: 0xFB923C, opacity: 0.22))
        case (.apricot, .dark):
            (Color(hex: 0xC2592A, opacity: 0.24), Color(hex: 0xEA580C, opacity: 0.16))
        case (.sage, .light):
            (Color(hex: 0x6EE7B7, opacity: 0.32), Color(hex: 0x2DD4BF, opacity: 0.22))
        case (.sage, .dark):
            (Color(hex: 0x1F7A63, opacity: 0.28), Color(hex: 0x0D9488, opacity: 0.18))
        case (.amber, .light):
            (Color(hex: 0xFCD34D, opacity: 0.30), Color(hex: 0xD97706, opacity: 0.18))
        case (.amber, .dark):
            (Color(hex: 0xB45309, opacity: 0.22), Color(hex: 0x9E7328, opacity: 0.20))
        @unknown default:
            (Color(hex: 0x60A5FA, opacity: 0.28), Color(hex: 0x818CF8, opacity: 0.20))
        }
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

struct LiquidGlassBackground: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = environment.themeAccent
        let orbs = accent.orbColors(for: colorScheme)

        GeometryReader { geometry in
            ZStack {
                LinearGradient(
                    colors: accent.canvasColors(for: colorScheme),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [orbs.0, .clear],
                            center: .center,
                            startRadius: 12,
                            endRadius: max(geometry.size.width * 0.62, 220)
                        )
                    )
                    .frame(width: max(geometry.size.width * 1.15, 380), height: max(geometry.size.width * 1.15, 380))
                    .position(x: geometry.size.width * 0.16, y: geometry.size.height * 0.08)
                    .blur(radius: 36)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [orbs.1, .clear],
                            center: .center,
                            startRadius: 12,
                            endRadius: max(geometry.size.width * 0.56, 200)
                        )
                    )
                    .frame(width: max(geometry.size.width * 1.05, 340), height: max(geometry.size.width * 1.05, 340))
                    .position(x: geometry.size.width * 0.88, y: geometry.size.height * 0.68)
                    .blur(radius: 42)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

enum LedgerTheme {
    static let colorTokens: [String] = [
        "orange", "blue", "pink", "teal", "indigo", "red", "purple", "rose", "green", "yellow", "gray"
    ]

    static func color(for token: String?) -> Color {
        switch token {
        case "orange": .orange
        case "blue": .blue
        case "pink": .pink
        case "teal": .teal
        case "indigo": .indigo
        case "red": .red
        case "purple": .purple
        case "rose": Color(red: 0.90, green: 0.34, blue: 0.45)
        case "green": .green
        case "yellow": .yellow
        case "gray", "slate": .secondary
        default: .accentColor
        }
    }
}

struct GlassSectionHeader: View {
    let title: String
    var trailing: String? = nil
    var trailingMonospaced: Bool = false

    var body: some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit(trailingMonospaced)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
    }
}

struct LiquidGlassMonthSwitcher: View {
    let year: Int
    let month: Int
    let onShift: (Int) -> Void

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    onShift(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("上个月")

                Spacer(minLength: 0)

                    Text("\(String(year))年\(month)月")
                        .font(.headline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 20)
                        .frame(height: 38)
                        .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 0)

                Button {
                    onShift(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("下个月")
            }
        }
    }
}

private struct GlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    let padding: CGFloat
    let cornerRadius: CGFloat
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let baseFill = colorScheme == .dark
            ? Color.white.opacity(0.04)
            : Color.white.opacity(0.28)
        let tintWash = tint.map { $0.opacity(colorScheme == .dark ? 0.14 : 0.08) } ?? .clear
        let rimStart = colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.75)
        let rimEnd = colorScheme == .dark ? Color.white.opacity(0.03) : Color.white.opacity(0.16)

        content
            .padding(padding)
            .background(
                ZStack {
                    shape.fill(baseFill)
                    shape.fill(tintWash)
                }
            )
            .clipShape(shape)
            .glassEffect(
                tint.map { .regular.tint($0.opacity(colorScheme == .dark ? 0.18 : 0.12)) } ?? .regular,
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [rimStart, rimEnd],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            )
    }
}

private struct LiquidGlassHeroCardModifier: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let padding: CGFloat
    let cornerRadius: CGFloat
    let customGradient: LinearGradient?
    let customTint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let accent = environment.themeAccent
        let gradient = customGradient ?? accent.heroGradient(for: colorScheme)
        let glassTint = customTint ?? accent.heroTintColor(for: colorScheme)

        content
            .padding(padding)
            .background(
                ZStack {
                    shape.fill(gradient)
                    RadialGradient(
                        colors: [Color.white.opacity(colorScheme == .dark ? 0.18 : 0.24), .clear],
                        center: .topLeading,
                        startRadius: 8,
                        endRadius: 240
                    )
                    .clipShape(shape)
                }
            )
            .clipShape(shape)
            .glassEffect(.regular.tint(glassTint), in: shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.38), Color.white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
            )
    }
}

extension View {
    func cardContainerStyle(padding: CGFloat = 16, cornerRadius: CGFloat = 22) -> some View {
        modifier(GlassCardModifier(padding: padding, cornerRadius: cornerRadius, tint: nil))
    }

    func liquidGlassTintedCard(tint: Color, padding: CGFloat = 14, cornerRadius: CGFloat = 22) -> some View {
        modifier(GlassCardModifier(padding: padding, cornerRadius: cornerRadius, tint: tint))
    }

    func liquidGlassHeroCard(padding: CGFloat = 18, cornerRadius: CGFloat = 26) -> some View {
        modifier(
            LiquidGlassHeroCardModifier(
                padding: padding,
                cornerRadius: cornerRadius,
                customGradient: nil,
                customTint: nil
            )
        )
    }

    func liquidGlassCreditCard(
        gradient: LinearGradient,
        tint: Color,
        padding: CGFloat = 18,
        cornerRadius: CGFloat = 22
    ) -> some View {
        modifier(
            LiquidGlassHeroCardModifier(
                padding: padding,
                cornerRadius: cornerRadius,
                customGradient: gradient,
                customTint: tint
            )
        )
    }

    @ViewBuilder
    func monospacedDigit(_ enabled: Bool) -> some View {
        if enabled {
            self.monospacedDigit()
        } else {
            self
        }
    }
}
