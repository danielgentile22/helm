import SwiftUI
import UIKit
import WidgetKit

// The Pulse widget's views, in the Atlas look of the owner's other widgets: a Didone serif for the
// state, small tracked mono caps for labels, four tones and a hairline. Compiled into the widget
// extension and the app (so tests can render them); the widget never draws a copy of its own.
//
// Tinted and clear Home Screens strip colour, so state is never carried by colour: the words say
// it, and the only marks are outlines.

/// The Atlas palette: Ink when the system is dark, Paper when it is light. Copied from the Atlas
/// theme on purpose (four tokens), not shared with the app's dashboard palette.
enum PulseInk {
    static let background = dynamic(0x1A1A1A, 0xF1ECE2)
    static let foreground = dynamic(0xF4F2EE, 0x1C1B19)
    static let secondary = dynamic(0x9C9A96, 0x7A756C)
    static let hairline = dynamic(0x3A3937, 0xCFC8BA)

    private static func dynamic(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { t in
            let hex = t.userInterfaceStyle == .light ? light : dark
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Atlas type. Bodoni 72 keeps its weight at small sizes, where Didot's hairlines vanish.
enum PulseFont {
    static func display(_ size: CGFloat) -> Font { .custom("Didot-Bold", size: size) }
    static func italic(_ size: CGFloat) -> Font { .custom("Didot-Italic", size: size) }
    static func value(_ size: CGFloat) -> Font { .custom("BodoniSvtyTwoITCTT-Bold", size: size) }
    static func book(_ size: CGFloat) -> Font { .custom("BodoniSvtyTwoITCTT-Book", size: size) }
    static func smallItalic(_ size: CGFloat) -> Font { .custom("BodoniSvtyTwoITCTT-BookIta", size: size) }
    static func label(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .monospaced) }
}

/// Small tracked mono caps, the label of every Atlas widget.
struct PulseLabel: View {
    var text: String
    var size: CGFloat = 8.5
    var color: Color = PulseInk.secondary

    init(_ text: String, size: CGFloat = 8.5, color: Color = PulseInk.secondary) {
        self.text = text
        self.size = size
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(PulseFont.label(size))
            .tracking(size * 0.16)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

extension PulseFace {
    /// The header's state word: the kicker when red, OK when green, SIGNED OUT when grey.
    var word: String {
        if let kicker { return kicker }
        return tone == .green ? "OK" : "SIGNED OUT"
    }
}

/// The small widget: a mono header over a hairline, the state in serif, and a mono footer.
/// Failing shows how many fail as a large numeral with their names below.
struct PulseSmallView: View {
    var face: PulseFace
    /// The failing names, in the server's order, when the state is failing and judged.
    var failing: [String]?

    private var alarm: Bool { face.tone == .red }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PulseLabel("HELM", color: PulseInk.foreground)
                Spacer(minLength: 4)
                PulseLabel(face.word, color: alarm ? PulseInk.foreground : PulseInk.secondary)
                    .accessibilityLabel(face.tone == .green ? "healthy" : face.tone == .red ? "failing" : "not signed in")
            }
            Rectangle()
                .fill(PulseInk.hairline)
                .frame(height: 1)
                .padding(.top, 8)
            Spacer(minLength: 6)
            if let failing {
                failingBody(failing)
            } else {
                messageBody
            }
            Spacer(minLength: 6)
            if let footer = face.footer {
                PulseLabel(footer, size: 7.5, color: alarm ? PulseInk.foreground : PulseInk.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// "All good" and every red state that is not a list of failures: one serif line and a note.
    private var messageBody: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(face.headline)
                .font(face.tone == .green ? PulseFont.display(28) : PulseFont.italic(23))
                .foregroundStyle(face.tone == .grey ? PulseInk.secondary : PulseInk.foreground)
                .lineLimit(face.tone == .green ? 1 : 3)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = face.detail {
                Text(detail)
                    .font(PulseFont.book(12.5))
                    .foregroundStyle(PulseInk.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    /// The count in Didot, "failing" in italic beside it, the names and (for one) its detail.
    private func failingBody(_ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text("\(names.count)")
                    .font(PulseFont.display(46))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                Text("failing")
                    .font(PulseFont.italic(19))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
            }
            Text(names.joined(separator: ", "))
                .font(PulseFont.value(13))
                .foregroundStyle(PulseInk.foreground)
                .lineLimit(names.count == 1 ? 1 : 2)
                .truncationMode(.tail)
                .minimumScaleFactor(0.8)
            if names.count == 1, let detail = face.detail {
                Text(detail)
                    .font(PulseFont.book(11.5))
                    .foregroundStyle(PulseInk.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }
}

/// The Lock Screen circle: a hairline ring, HELM (or FAILING) in mono, the state in serif (OK, or
/// the number failing), and one mono word (the first failing name, or what went wrong). During an outage a
/// tiny italic "was OK" or "was <name>" replaces HELM. The system tints it.
struct PulseCircularView: View {
    var face: PulseFace
    var failing: [String]?

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
                .opacity(0.5)
            Circle()
                .strokeBorder(.primary.opacity(0.6), lineWidth: 1)
            VStack(spacing: 0) {
                if face.lastShort == nil {
                    // Failing says so on top, so "2" over a name never reads as two of it.
                    Text(failing == nil ? "HELM" : "FAILING")
                        .font(PulseFont.label(6.5))
                        .tracking(6.5 * 0.16)
                        .foregroundStyle(.secondary)
                }
                center
                    .widgetAccentable()
                if face.tone != .green {
                    Text(face.short.uppercased())
                        .font(PulseFont.label(7.5))
                        .tracking(7.5 * 0.1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                if let was = face.lastShort {
                    // During an outage, what the last answer under an hour old said.
                    Text(was)
                        .font(PulseFont.smallItalic(9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 10)
        }
    }

    @ViewBuilder
    private var center: some View {
        if let failing {
            Text("\(failing.count)")
                .font(PulseFont.display(face.lastShort == nil ? 26 : 22))
                .lineLimit(1)
        } else if face.tone == .green {
            Text("OK")
                .font(PulseFont.display(26))
                .lineLimit(1)
        } else {
            Image(systemName: face.symbol)
                .font(.system(size: face.lastShort == nil ? 17 : 14, weight: .light))
                .padding(.vertical, 2)
        }
    }
}

/// One entry point for every family, used by the widget and by the screenshot test alike. Every Home
/// Screen size draws the small face, scaled up in proportion to the widget's height (`ScaledFace`).
struct PulseWidgetContent: View {
    var state: PulseState
    var now: Date
    var circular: Bool
    var size: HelmWidgetSize = .small

    var body: some View {
        let face = PulseFace(state, now: now)
        let failing: [String]? = if case .failing(let f, _) = state, !f.isUnjudged { f.names } else { nil }
        if circular {
            PulseCircularView(face: face, failing: failing)
        } else if size == .small {
            PulseSmallView(face: face, failing: failing)
        } else {
            ScaledFace(base: ScaledFace<EmptyView>.small) { PulseSmallView(face: face, failing: failing) }
        }
    }
}
