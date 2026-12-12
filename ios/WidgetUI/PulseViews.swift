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

/// The mono header over a hairline: HELM, and the state word on the right.
private struct PulseHeader: View {
    var face: PulseFace
    var gap: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The state word never truncates: on iPad's Small, HELM gives way to a long one.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    PulseLabel("HELM", color: PulseInk.foreground).fixedSize()
                    Spacer(minLength: 8)
                    word.fixedSize()
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    word
                }
            }
            Rectangle()
                .fill(PulseInk.hairline)
                .frame(height: 1)
                .padding(.top, gap)
        }
    }

    private var word: some View {
        PulseLabel(face.word, color: face.tone == .red ? PulseInk.foreground : PulseInk.secondary)
            .accessibilityLabel(face.tone == .green ? "healthy" : face.tone == .red ? "failing" : "not signed in")
    }
}

/// The failing names to list one per line: all of them when they fit in `lines`, else the first
/// ones and "+N more".
private func listed(_ names: [String], lines: Int) -> [String] {
    guard names.count > lines, lines >= 1 else { return names }
    return Array(names.prefix(lines - 1)) + ["+\(names.count - lines + 1) more"]
}

/// The small widget: a mono header over a hairline, the state in serif, and a mono footer.
/// Failing shows how many fail as a large numeral with their names below. iPad's Small (88
/// points inside) takes a compact version. `tall` is the Large and Extra Large layout, drawn
/// bigger (`ScaledFace`) with bigger serif type: the body and the footer under it are centred, and the
/// failing names go one per line.
struct PulseSmallView: View {
    var face: PulseFace
    /// The failing names, in the server's order, when the state is failing and judged.
    var failing: [String]?
    var tall = false

    /// The design size of the Large and Extra Large face: about 1.75 times on an iPhone Large.
    static let tallBase = CGSize(width: 190, height: 190)

    private var alarm: Bool { face.tone == .red }

    private struct Metrics {
        var headerGap: CGFloat, space: CGFloat, count: CGFloat, word: CGFloat, names: CGFloat
        var headline: CGFloat, ok: CGFloat, detail: CGFloat, footer: CGFloat, nameLines: Int, showDetail: Bool
    }

    private static let regular = Metrics(headerGap: 8, space: 6, count: 46, word: 19, names: 13, headline: 23, ok: 28,
                                         detail: 12.5, footer: 7.5, nameLines: 2, showDetail: true)
    /// Large and Extra Large: the serif body sized for the 190-point base, labels unchanged.
    private static let tallSet = Metrics(headerGap: 8, space: 6, count: 72, word: 28, names: 17, headline: 30, ok: 42,
                                         detail: 15.5, footer: 7.5, nameLines: 4, showDetail: true)
    /// Large and Extra Large when the tall set doesn't fit (three or more names on iPad's Large).
    private static let tallCompact = Metrics(headerGap: 8, space: 6, count: 46, word: 20, names: 14, headline: 26, ok: 36,
                                             detail: 13, footer: 7.5, nameLines: 3, showDetail: true)
    private static let compact = Metrics(headerGap: 6, space: 3, count: 34, word: 15, names: 12, headline: 16, ok: 24,
                                         detail: 11, footer: 7, nameLines: 1, showDetail: false)

    var body: some View {
        if tall {
            // Many failing names make the body taller than the widget: step down until it fits.
            ViewThatFits(in: .vertical) {
                layout(Self.tallSet)
                layout(Self.tallCompact)
                layout(Self.regular)
            }
        } else {
            ViewThatFits(in: .vertical) {
                layout(Self.regular)
                layout(Self.compact)
            }
        }
    }

    private func layout(_ m: Metrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PulseHeader(face: face, gap: m.headerGap)
            if tall {
                // Body and footer together, centred in the room under the header.
                Spacer(minLength: 10)
                VStack(alignment: .leading, spacing: m.count > 60 ? 14 : 8) {
                    content(m)
                    footer(m)
                }
                Spacer(minLength: 10)
            } else {
                Spacer(minLength: m.space)
                content(m)
                Spacer(minLength: m.space)
                footer(m)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func content(_ m: Metrics) -> some View {
        if let failing {
            failingBody(failing, m)
        } else {
            messageBody(m)
        }
    }

    @ViewBuilder
    private func footer(_ m: Metrics) -> some View {
        if let footer = face.footer {
            PulseLabel(footer, size: m.footer, color: alarm ? PulseInk.foreground : PulseInk.secondary)
        }
    }

    /// "All good" and every red state that is not a list of failures: one serif line and a note.
    private func messageBody(_ m: Metrics) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(face.headline)
                .font(face.tone == .green ? PulseFont.display(m.ok) : PulseFont.italic(m.headline))
                .foregroundStyle(face.tone == .grey ? PulseInk.secondary : PulseInk.foreground)
                .lineLimit(face.tone == .green ? 1 : 3)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = face.detail {
                Text(detail)
                    .font(PulseFont.book(m.detail))
                    .foregroundStyle(PulseInk.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    /// The count in Didot, "failing" in italic beside it, the names and (for one) its detail.
    private func failingBody(_ names: [String], _ m: Metrics) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text("\(names.count)")
                    .font(PulseFont.display(m.count))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                Text("failing")
                    .font(PulseFont.italic(m.word))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
            }
            if tall {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(listed(names, lines: m.nameLines).enumerated()), id: \.offset) { _, name in
                        Text(name)
                            .font(PulseFont.value(m.names))
                            .foregroundStyle(PulseInk.foreground)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            } else {
                Text(names.joined(separator: ", "))
                    .font(PulseFont.value(m.names))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(names.count == 1 ? 1 : m.nameLines)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
            }
            if names.count == 1, m.showDetail, let detail = face.detail {
                Text(detail)
                    .font(PulseFont.book(m.detail - 1))
                    .foregroundStyle(PulseInk.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }
}

/// The medium widget, laid out for its own shape: the header across the top, the state on the left
/// (the count failing, or "All good"), a hairline, and on the right the names one per line, the
/// note and the footer. iPad's Medium (228×88 inside) takes smaller sizes; its wide Extra Large
/// draws this face bigger.
struct PulseMediumView: View {
    var face: PulseFace
    var failing: [String]?

    private var alarm: Bool { face.tone == .red }

    private struct Metrics {
        var headerGap: CGFloat, gap: CGFloat, count: CGFloat, word: CGFloat, names: CGFloat, ok: CGFloat
        var headline: CGFloat, headlineWidth: CGFloat, detail: CGFloat, footer: CGFloat, lines: Int, showDetail: Bool
    }

    private static let regular = Metrics(headerGap: 8, gap: 14, count: 50, word: 19, names: 16, ok: 38,
                                         headline: 22, headlineWidth: 138, detail: 12.5, footer: 7.5, lines: 3, showDetail: true)
    private static let compact = Metrics(headerGap: 6, gap: 10, count: 34, word: 14, names: 13.5, ok: 26,
                                         headline: 16, headlineWidth: 96, detail: 10.5, footer: 7.5, lines: 3, showDetail: true)
    private static let tight = Metrics(headerGap: 6, gap: 10, count: 34, word: 14, names: 13, ok: 26,
                                       headline: 15, headlineWidth: 96, detail: 10, footer: 7.5, lines: 2, showDetail: false)

    var body: some View {
        ViewThatFits {
            layout(Self.regular)
            layout(Self.compact)
            layout(Self.tight)
        }
    }

    private func layout(_ m: Metrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PulseHeader(face: face, gap: m.headerGap)
            Spacer(minLength: 4)
            HStack(alignment: .center, spacing: m.gap) {
                left(m)
                Rectangle()
                    .fill(PulseInk.hairline)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                right(m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func left(_ m: Metrics) -> some View {
        if let failing {
            HStack(alignment: .lastTextBaseline, spacing: 5) {
                Text("\(failing.count)")
                    .font(PulseFont.display(m.count))
                    .foregroundStyle(PulseInk.foreground)
                Text("failing")
                    .font(PulseFont.italic(m.word))
                    .foregroundStyle(PulseInk.foreground)
            }
            .lineLimit(1)
            .fixedSize()
        } else if face.tone == .green {
            Text(face.headline)
                .font(PulseFont.display(m.ok))
                .foregroundStyle(PulseInk.foreground)
                .lineLimit(1)
                .fixedSize()
        } else {
            Text(face.headline)
                .font(PulseFont.italic(m.headline))
                .foregroundStyle(face.tone == .grey ? PulseInk.secondary : PulseInk.foreground)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: m.headlineWidth, alignment: .leading)
        }
    }

    private func right(_ m: Metrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let failing {
                ForEach(Array(listed(failing, lines: m.lines).enumerated()), id: \.offset) { _, name in
                    Text(name)
                        .font(PulseFont.value(m.names))
                        .foregroundStyle(PulseInk.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                if failing.count == 1, m.showDetail, let detail = face.detail {
                    note(detail, m, lines: 1)
                }
            } else if let detail = face.detail {
                note(detail, m, lines: m.showDetail ? 3 : 2)
            }
            if let footer = face.footer {
                PulseLabel(footer, size: m.footer, color: alarm ? PulseInk.foreground : PulseInk.secondary)
                    .padding(.top, 5)
            }
        }
    }

    private func note(_ text: String, _ m: Metrics, lines: Int) -> some View {
        Text(text)
            .font(PulseFont.book(m.detail))
            .foregroundStyle(PulseInk.secondary)
            .lineLimit(lines)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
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

/// One entry point for every family, used by the widget and by the screenshot test alike. Medium
/// has its own two-column face (drawn bigger on iPad's wide Extra Large); Large and Extra Large draw
/// the small face's tall layout bigger, in proportion (`ScaledFace`).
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
        } else {
            switch size {
            case .small:
                PulseSmallView(face: face, failing: failing)
            case .medium:
                PulseMediumView(face: face, failing: failing)
            case .wide:
                ScaledFace(base: ScaledFace<EmptyView>.medium) { PulseMediumView(face: face, failing: failing) }
            case .large, .extraLarge:
                ScaledFace(base: PulseSmallView.tallBase) { PulseSmallView(face: face, failing: failing, tall: true) }
            }
        }
    }
}
