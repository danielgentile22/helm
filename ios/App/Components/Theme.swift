import SwiftUI
import UIKit

/// The dashboard's color tokens (spec 8.1), light and dark, following the system appearance.
enum Palette {
    static let bg = dynamic(0x0B0C10, 0xF6F5F2)
    static let surface = dynamic(0x14161B, 0xFFFFFF)
    static let surface2 = dynamic(0x1B1E25, 0xF0EEE9)
    static let line = dynamic(0x272B34, 0xE1DFD9)
    static let ink = dynamic(0xE9E7E2, 0x1C1B19)
    static let dim = dynamic(0xA2A6AE, 0x5C5E63)
    static let faint = dynamic(0x7D828C, 0x6B6E74)
    static let accent = dynamic(0xE2A64C, 0x94600F)
    static let onAccent = dynamic(0x1A1407, 0xFFFFFF)
    static let accentLine = dynamic(0x5A4422, 0xE2C79A)
    static let accentWash = dynamic(0x1D1A14, 0xFBF5EA)
    static let ok = dynamic(0x6FBF8A, 0x2F8A55)
    static let bad = dynamic(0xE5695C, 0xB53D32)
    static let warn = dynamic(0xD9B45A, 0x85690F)
    static let off = dynamic(0x3A3F48, 0xC4C2BC)

    /// `bad` mixed 45% into `line`, the alert card border.
    static let alertBorder = Color(uiColor: UIColor { t in
        mix(uiColor(t, 0xE5695C, 0xB53D32), uiColor(t, 0x272B34, 0xE1DFD9), 0.45)
    })

    private static func uiColor(_ traits: UITraitCollection, _ dark: UInt32, _ light: UInt32) -> UIColor {
        rgb(traits.userInterfaceStyle == .light ? light : dark)
    }

    private static func dynamic(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { uiColor($0, dark, light) })
    }

    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private static func mix(_ a: UIColor, _ b: UIColor, _ share: CGFloat) -> UIColor {
        var (r1, g1, b1, a1) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        var (r2, g2, b2, a2) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 * share + r2 * (1 - share), green: g1 * share + g2 * (1 - share),
                       blue: b1 * share + b2 * (1 - share), alpha: 1)
    }
}

enum Tone {
    case plain, accent, ok, warn, bad, off

    var color: Color {
        switch self {
        case .plain: Palette.dim
        case .accent: Palette.accent
        case .ok: Palette.ok
        case .warn: Palette.warn
        case .bad: Palette.bad
        case .off: Palette.off
        }
    }
}

extension Font {
    static let helmBody = Font.system(size: 14).monospacedDigit()
    static let helmSmall = Font.system(size: 12).monospacedDigit()
    static let helmTitle = Font.system(size: 20, weight: .semibold).monospacedDigit()
}

// MARK: Card

struct CardModifier: ViewModifier {
    var border: Color = Palette.line
    var fill: AnyShapeStyle = AnyShapeStyle(Palette.surface)

    func body(content: Content) -> some View {
        content
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border, lineWidth: 1))
    }
}

extension View {
    func card(border: Color = Palette.line) -> some View { modifier(CardModifier(border: border)) }
    func card(border: Color, fill: some ShapeStyle) -> some View {
        modifier(CardModifier(border: border, fill: AnyShapeStyle(fill)))
    }
}

// MARK: Small pieces

struct Pill: View {
    var text: String
    var tone: Tone = .plain

    var body: some View {
        Text(text)
            .font(.system(size: 11).monospacedDigit())
            .lineLimit(1)
            .foregroundStyle(tone == .plain ? Palette.dim : tone.color)
            .padding(.vertical, 1)
            .padding(.horizontal, 8)
            .overlay(Capsule().strokeBorder(border, lineWidth: 1))
            .fixedSize()
    }

    private var border: Color {
        switch tone {
        case .plain: Palette.line
        case .accent: Palette.accentLine
        default: tone.color.opacity(0.4)
        }
    }
}

struct Dot: View {
    var tone: Tone
    var hollow = false
    /// An SF Symbol drawn instead of the plain dot, when color alone must not carry the state.
    var symbol: String?
    var label: String

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tone.color)
                    .frame(width: 12, height: 12)
            } else if hollow {
                Circle().strokeBorder(Palette.faint, lineWidth: 1).frame(width: 8, height: 8)
            } else {
                Circle().fill(tone.color).frame(width: 8, height: 8)
            }
        }
        .accessibilityLabel(label)
    }
}

struct Badge: View {
    var count: Int

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 16, minHeight: 16)
                .background(Palette.bad, in: Capsule())
                .accessibilityLabel("\(count) alerts")
        }
    }
}

struct SectionHeader: View {
    var title: String
    var first = false

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .tracking(0.96)
            .foregroundStyle(Palette.faint)
            .padding(.top, first ? 0 : 16)
            .padding(.bottom, 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Notice: View {
    var text: String
    var body: some View {
        Text(text).font(.helmSmall).foregroundStyle(Palette.warn)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmptyLine: View {
    var text: String
    var body: some View {
        Text(text).font(.helmBody).foregroundStyle(Palette.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SubLine: View {
    var text: String
    var body: some View {
        Text(text).font(.helmSmall).foregroundStyle(Palette.dim).padding(.top, 2)
    }
}

// MARK: Buttons

struct HelmButtonStyle: ButtonStyle {
    enum Kind { case standard, primary, text }
    var kind: Kind = .standard
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: kind == .primary ? .semibold : .regular))
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .text ? 8 : 12)
            .frame(minHeight: kind == .text ? 40 : 44)
            .background(background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(border, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        switch kind {
        case .primary: Palette.onAccent
        case .standard: Palette.ink
        case .text: Palette.dim
        }
    }

    private var background: Color {
        switch kind {
        case .primary: Palette.accent
        case .standard: Palette.surface2
        case .text: .clear
        }
    }

    private var border: Color {
        switch kind {
        case .primary: Palette.accent
        case .standard: Palette.line
        case .text: .clear
        }
    }
}

extension ButtonStyle where Self == HelmButtonStyle {
    static var helm: HelmButtonStyle { HelmButtonStyle() }
    static var helmPrimary: HelmButtonStyle { HelmButtonStyle(kind: .primary) }
    static var helmText: HelmButtonStyle { HelmButtonStyle(kind: .text) }
}

/// A label above a value, as the routine and service cards list facts.
struct Facts: View {
    var rows: [(String, String?)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                if let value = row.1, !value.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.0).foregroundStyle(Palette.faint)
                        Text(value).foregroundStyle(Palette.dim).textSelection(.enabled)
                    }
                    .font(.helmSmall)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// A field in the dashboard's input look.
struct InputBox: ViewModifier {
    var focused = false
    func body(content: Content) -> some View {
        content
            .font(.system(size: 16))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Palette.accentLine : Palette.line, lineWidth: 1))
    }
}

extension View {
    func inputBox(focused: Bool = false) -> some View { modifier(InputBox(focused: focused)) }
}
