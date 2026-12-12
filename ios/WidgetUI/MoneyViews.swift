import SwiftUI
import WidgetKit

// The Money widget's views, in the same Atlas look as Pulse (PulseInk, PulseFont, PulseLabel): the
// balance in the Didone serif, its change below, a sparkline, and "AS OF h:mm". Compiled into the
// widget extension and the app, so tests render the real views. Words carry every state.

/// A thin line through the balances, a faint fill under it, and a dot at today.
struct MoneySparkline: View {
    var values: [Double]
    var lineWidth: CGFloat = 1.4

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            if pts.count >= 2 {
                ZStack(alignment: .topLeading) {
                    area(pts, height: geo.size.height)
                        .fill(LinearGradient(colors: [PulseInk.foreground.opacity(0.18), PulseInk.foreground.opacity(0)],
                                             startPoint: .top, endPoint: .bottom))
                    line(pts)
                        .stroke(PulseInk.foreground, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    Circle()
                        .fill(PulseInk.foreground)
                        .frame(width: 5, height: 5)
                        .position(pts[pts.count - 1])
                }
            } else {
                Rectangle()
                    .fill(PulseInk.hairline)
                    .frame(height: 1)
                    .frame(maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count >= 2, let lo = values.min(), let hi = values.max() else { return [] }
        let range = max(hi - lo, max(abs(hi) * 0.002, 0.01))
        let inset: CGFloat = 3
        return values.enumerated().map { i, v in
            CGPoint(x: inset + (size.width - inset * 2) * CGFloat(i) / CGFloat(values.count - 1),
                    y: inset + (size.height - inset * 2) * (1 - CGFloat((v - lo) / range)))
        }
    }

    private func line(_ pts: [CGPoint]) -> Path {
        var p = Path()
        p.move(to: pts[0])
        for i in 1 ..< pts.count {
            let a = pts[i - 1], b = pts[i]
            let mid = (a.x + b.x) / 2
            p.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
        }
        return p
    }

    private func area(_ pts: [CGPoint], height: CGFloat) -> Path {
        var p = line(pts)
        p.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: height))
        p.addLine(to: CGPoint(x: pts[0].x, y: height))
        p.closeSubpath()
        return p
    }
}

/// The mono header over a hairline, shared by every Money face. Narrow widgets (iPad's Small and
/// Medium) take the first title and trailing label that fit whole, shortest last, so the period and
/// the account never truncate to an ellipsis.
private struct MoneyHeader: View {
    var titles: [String]
    var trailings: [String]
    var gap: CGFloat = 7

    /// `title` and `trailing` first, then each shorter form to fall back to.
    init(_ titles: [String], trailing: [String], gap: CGFloat = 7) {
        self.titles = titles.isEmpty ? [""] : titles
        self.trailings = trailing.isEmpty ? [""] : trailing
        self.gap = gap
    }

    /// Every pairing, preferring the full title: the trailing label shortens before the title does.
    private var pairs: [(String, String)] {
        titles.flatMap { t in trailings.map { (t, $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                ForEach(pairs.indices, id: \.self) { i in
                    line(pairs[i].0, pairs[i].1, whole: true)
                }
                line(titles[titles.count - 1], trailings[trailings.count - 1], whole: false)
            }
            Rectangle()
                .fill(PulseInk.hairline)
                .frame(height: 1)
                .padding(.top, gap)
        }
    }

    private func line(_ title: String, _ trailing: String, whole: Bool) -> some View {
        // No stack spacing: it would count on both sides of the spacer.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if whole {
                PulseLabel(title, color: PulseInk.foreground).fixedSize()
            } else {
                PulseLabel(title, color: PulseInk.foreground)
            }
            Spacer(minLength: 8)
            PulseLabel(trailing).fixedSize()
        }
    }
}

private extension MoneyFigure {
    /// The header's title, then shorter forms: the account without its mask, and "NET · 3" (then
    /// "NET") for the net of chosen accounts. With `owed`, a liability's titles end in OWED.
    func titles(owed showOwed: Bool = false) -> [String] {
        let owedMark = showOwed && owed ? " · OWED" : ""
        var out = [title + owedMark]
        if !mask.isEmpty {
            out.append(name + owedMark)
            if !owedMark.isEmpty { out.append(name) }
        }
        let accounts = " ACCOUNTS"
        if title.hasPrefix("NET · "), title.hasSuffix(accounts) {
            out.append(String(title.dropLast(accounts.count)))
            out.append("NET")
        }
        return out
    }

    /// The small mono mark under a row's name: the mask, and OWED for a liability.
    var mark: String {
        [mask, owed ? "OWED" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct MoneyFooter: View {
    var face: MoneyFace
    var size: CGFloat = 7.5

    var body: some View {
        PulseLabel(face.footer, size: size, color: face.alarm ? PulseInk.foreground : PulseInk.secondary)
    }
}

/// Small: the headline figure (one account, or a net), its change, a sparkline and the footer.
/// iPad's Small (88 points inside) takes a compact version with the balance still dominant.
struct MoneySmallView: View {
    var face: MoneyFace
    /// Drawn bigger on Large and Extra Large, where the sparkline takes some of the spare height.
    var fillsHeight = false

    /// The design size of the Large and Extra Large face (`ScaledFace`): about 1.65 times on an
    /// iPhone Large, so the mono labels stay near the size of Pidgets' own.
    static let tallBase = CGSize(width: 200, height: 210)

    private struct Metrics {
        var headerGap: CGFloat, balance: CGFloat, change: CGFloat, owed: CGFloat
        var spark: CGFloat, space: CGFloat, footer: CGFloat
    }

    private static let regular = Metrics(headerGap: 7, balance: 36, change: 12.5, owed: 7.5, spark: 24, space: 5, footer: 7.5)
    private static let compact = Metrics(headerGap: 5, balance: 28, change: 10.5, owed: 6.5, spark: 14, space: 2, footer: 7)

    var body: some View {
        if let shown = face.shown {
            if fillsHeight {
                figure(shown, Self.regular)
            } else {
                ViewThatFits(in: .vertical) {
                    figure(shown, Self.regular)
                    figure(shown, Self.compact)
                }
            }
        } else {
            MoneyMessageView(face: face, size: 23)
        }
    }

    private func figure(_ shown: MoneyShown, _ m: Metrics) -> some View {
        let f = shown.total
        return VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(f.titles(), trailing: [shown.period.key], gap: m.headerGap)
            if fillsHeight {
                // Large and Extra Large: the figure sits right under the header, as on Large.
                Color.clear.frame(height: m.space + 4)
            } else {
                Spacer(minLength: m.space + 1)
            }
            // OWED labels the balance, the thing owed, not the change after it.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(MoneyFace.money(f.balance))
                    .font(PulseFont.display(m.balance))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                if f.owed { PulseLabel("OWED", size: m.owed * 1.3).fixedSize() }
            }
            HStack(spacing: 6) {
                if let change = MoneyFace.change(f) {
                    Text(change)
                        .font(PulseFont.value(m.change))
                        .foregroundStyle(PulseInk.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            if fillsHeight {
                // The sparkline rests on the footer and takes the spare height up to a cap, so a
                // small change never climbs most of an Extra Large widget.
                Spacer(minLength: 12)
                MoneySparkline(values: f.history)
                    .frame(minHeight: m.spark, maxHeight: 190)
                Color.clear.frame(height: m.space)
            } else {
                Spacer(minLength: m.space)
                MoneySparkline(values: f.history)
                    .frame(height: m.spark)
                Spacer(minLength: m.space)
            }
            MoneyFooter(face: face, size: m.footer)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Medium: one figure gets the balance on the left and a wide sparkline on the right; two or
/// three chosen accounts are rows of name, sparkline, balance and change. iPad's Medium (228
/// points wide inside) takes compact versions of both, so the sparklines keep their width.
struct MoneyMediumView: View {
    var face: MoneyFace

    var body: some View {
        if let shown = face.shown {
            if shown.accounts.count >= 2 {
                ViewThatFits {
                    rows(shown, .regular)
                    rows(shown, .compact)
                    rows(shown, .oneLine)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    single(shown, compact: false)
                    single(shown, compact: true)
                }
            }
        } else {
            MoneyMessageView(face: face, size: 26)
        }
    }

    private func single(_ shown: MoneyShown, compact: Bool) -> some View {
        let f = shown.total
        return VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(f.titles(owed: true), trailing: ["CHANGE · \(shown.period.key)", shown.period.key])
            Spacer(minLength: compact ? 4 : 6)
            HStack(alignment: .bottom, spacing: compact ? 10 : 16) {
                VStack(alignment: .leading, spacing: compact ? 2 : 3) {
                    Text(MoneyFace.money(f.balance))
                        .font(PulseFont.display(compact ? 34 : 42))
                        .foregroundStyle(PulseInk.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if let change = MoneyFace.change(f) {
                        Text(change)
                            .font(PulseFont.value(compact ? 12 : 14))
                            .foregroundStyle(PulseInk.foreground)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .frame(width: compact ? 108 : 150, alignment: .leading)
                MoneySparkline(values: f.history, lineWidth: compact ? 1.4 : 1.6)
                    .frame(minWidth: compact ? 70 : 120)
                    .frame(height: compact ? 42 : 58)
            }
            Spacer(minLength: compact ? 4 : 6)
            MoneyFooter(face: face, size: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Row sizes: the iPhone's, iPad's narrower two-line rows, and one line each when even those
    /// would crowd the hairlines.
    private enum RowStyle {
        case regular, compact, oneLine

        var name: CGFloat { self == .regular ? 104 : 88 }
        var balance: CGFloat { self == .regular ? 86 : 62 }
        var gap: CGFloat { self == .regular ? 12 : 7 }
        var nameSize: CGFloat { self == .regular ? 15 : (self == .compact ? 13 : 12) }
        var balanceSize: CGFloat { self == .regular ? 17 : 14.5 }
        var label: CGFloat { self == .regular ? 7.5 : 6.5 }
        var spark: CGFloat { self == .regular ? 60 : 50 }
    }

    private func rows(_ shown: MoneyShown, _ style: RowStyle) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(["NET \(MoneyFace.money(shown.total.balance))"],
                        // One-line rows show no change, so the header names only the period.
                        trailing: style == .oneLine ? [shown.period.key] : ["CHANGE · \(shown.period.key)", shown.period.key],
                        gap: style == .regular ? 7 : (style == .compact ? 5 : 4))
            Spacer(minLength: style == .oneLine ? 0 : 2)
            ForEach(Array(shown.accounts.prefix(MoneySelection.maxAccounts).enumerated()), id: \.offset) { i, f in
                if i > 0 {
                    Rectangle().fill(PulseInk.hairline).frame(height: 1)
                }
                row(f, style)
                    .padding(.vertical, style == .regular ? 2 : (style == .compact ? 1 : 0))
                    .frame(maxHeight: .infinity)
            }
            // Clear of the last row's mask, so the time doesn't read as part of it.
            Spacer(minLength: style == .regular ? 6 : 2)
            MoneyFooter(face: face, size: style == .regular ? 8 : 7.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func row(_ f: MoneyFigure, _ style: RowStyle) -> some View {
        HStack(spacing: style.gap) {
            VStack(alignment: .leading, spacing: style == .regular ? 1 : 0) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(f.name)
                        .font(PulseFont.smallItalic(style.nameSize))
                        .foregroundStyle(PulseInk.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    // One-line rows drop the mask but keep OWED, so a debt never reads as savings.
                    if style == .oneLine, f.owed { PulseLabel("OWED", size: style.label).fixedSize() }
                }
                if style != .oneLine, !f.mark.isEmpty { PulseLabel(f.mark, size: style.label) }
            }
            .frame(width: style.name, alignment: .leading)
            MoneySparkline(values: f.history, lineWidth: 1.1)
                .frame(minWidth: style.spark)
                .frame(height: style == .regular ? 18 : 14)
            VStack(alignment: .trailing, spacing: 0) {
                Text(MoneyFace.money(f.balance))
                    .font(PulseFont.value(style.balanceSize))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if style != .oneLine, let c = MoneyFace.shortChange(f) { PulseLabel(c, size: style.label) }
            }
            .frame(width: style.balance, alignment: .trailing)
        }
    }
}

/// Large and Extra Large with two or three accounts: a row for each, name and balance over its own
/// sparkline, designed at 190×200 and drawn about 1.75 times that on an iPhone (`ScaledFace`).
struct MoneyRowsView: View {
    var face: MoneyFace
    var shown: MoneyShown

    static let base = CGSize(width: 190, height: 200)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(["NET \(MoneyFace.money(shown.total.balance))"], trailing: [shown.period.key])
            ForEach(Array(shown.accounts.prefix(MoneySelection.maxAccounts).enumerated()), id: \.offset) { i, f in
                if i > 0 {
                    Rectangle().fill(PulseInk.hairline).frame(height: 1)
                }
                row(f)
                    .padding(.vertical, 5)
                    .frame(maxHeight: .infinity)
            }
            MoneyFooter(face: face, size: 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func row(_ f: MoneyFigure) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(f.name)
                    .font(PulseFont.smallItalic(13))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Text(MoneyFace.money(f.balance))
                    .font(PulseFont.value(14))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .layoutPriority(1)
            }
            HStack(spacing: 6) {
                PulseLabel(f.mark, size: 6.5)
                Spacer(minLength: 4)
                if let c = MoneyFace.shortChange(f) { PulseLabel(c, size: 6.5) }
            }
            MoneySparkline(values: f.history, lineWidth: 1)
                .frame(minHeight: 10, maxHeight: .infinity)
        }
    }
}

/// Signed out, waiting and every failure without a last answer: one italic line and the footer.
struct MoneyMessageView: View {
    var face: MoneyFace
    var size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(["MONEY"], trailing: ["HELM"])
            Spacer(minLength: 6)
            Text(face.message)
                .font(PulseFont.italic(size))
                .foregroundStyle(face.alarm ? PulseInk.foreground : PulseInk.secondary)
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            MoneyFooter(face: face, size: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// One entry point for every size, used by the widget and the screenshot test alike. Large and Extra
/// Large draw the small face (one figure) or a row per account bigger, in proportion; iPad's wide
/// Extra Large draws the medium face bigger.
struct MoneyWidgetContent: View {
    var state: MoneyState
    var selection: MoneySelection
    var now: Date
    var size: HelmWidgetSize

    var body: some View {
        let face = MoneyFace(state, selection: selection, now: now)
        switch size {
        case .small:
            MoneySmallView(face: face)
        case .medium:
            MoneyMediumView(face: face)
        case .wide:
            ScaledFace(base: ScaledFace<EmptyView>.medium) { MoneyMediumView(face: face) }
        case .large, .extraLarge:
            if let shown = face.shown, shown.accounts.count >= 2 {
                ScaledFace(base: MoneyRowsView.base) { MoneyRowsView(face: face, shown: shown) }
            } else {
                ScaledFace(base: MoneySmallView.tallBase) { MoneySmallView(face: face, fillsHeight: true) }
            }
        }
    }
}
