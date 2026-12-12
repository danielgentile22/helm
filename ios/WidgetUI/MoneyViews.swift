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

/// The mono header over a hairline, shared by every Money face.
private struct MoneyHeader: View {
    var title: String
    var trailing: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PulseLabel(title, color: PulseInk.foreground)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                PulseLabel(trailing)
            }
            Rectangle()
                .fill(PulseInk.hairline)
                .frame(height: 1)
                .padding(.top, 7)
        }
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
struct MoneySmallView: View {
    var face: MoneyFace
    /// Drawn bigger on Large and Extra Large, where the sparkline takes the spare height.
    var fillsHeight = false

    var body: some View {
        if let shown = face.shown {
            let f = shown.total
            VStack(alignment: .leading, spacing: 0) {
                MoneyHeader(title: f.title, trailing: shown.period.key)
                Spacer(minLength: 4)
                Text(MoneyFace.money(f.balance))
                    .font(PulseFont.display(36))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                HStack(spacing: 6) {
                    if let change = MoneyFace.change(f) {
                        Text(change)
                            .font(PulseFont.value(12.5))
                            .foregroundStyle(PulseInk.foreground)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    if f.owed { PulseLabel("OWED", size: 7.5) }
                }
                Spacer(minLength: 5)
                MoneySparkline(values: f.history)
                    .frame(minHeight: 24, maxHeight: fillsHeight ? .infinity : 24)
                Spacer(minLength: 5)
                MoneyFooter(face: face)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            MoneyMessageView(face: face, size: 23)
        }
    }
}

/// Medium: one figure gets the balance on the left and a wide sparkline on the right; two or
/// three chosen accounts are rows of name, sparkline, balance and change.
struct MoneyMediumView: View {
    var face: MoneyFace

    var body: some View {
        if let shown = face.shown {
            if shown.accounts.count >= 2 {
                rows(shown)
            } else {
                single(shown)
            }
        } else {
            MoneyMessageView(face: face, size: 26)
        }
    }

    private func single(_ shown: MoneyShown) -> some View {
        let f = shown.total
        return VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(title: f.owed ? "\(f.title) · OWED" : f.title, trailing: "CHANGE · \(shown.period.key)")
            Spacer(minLength: 6)
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(MoneyFace.money(f.balance))
                        .font(PulseFont.display(42))
                        .foregroundStyle(PulseInk.foreground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if let change = MoneyFace.change(f) {
                        Text(change)
                            .font(PulseFont.value(14))
                            .foregroundStyle(PulseInk.foreground)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .frame(width: 150, alignment: .leading)
                MoneySparkline(values: f.history, lineWidth: 1.6)
                    .frame(height: 58)
            }
            Spacer(minLength: 6)
            MoneyFooter(face: face, size: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func rows(_ shown: MoneyShown) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(title: "NET \(MoneyFace.money(shown.total.balance))", trailing: "CHANGE · \(shown.period.key)")
            Spacer(minLength: 2)
            ForEach(Array(shown.accounts.prefix(MoneySelection.maxAccounts).enumerated()), id: \.offset) { i, f in
                if i > 0 {
                    Rectangle().fill(PulseInk.hairline).frame(height: 1)
                }
                row(f).frame(maxHeight: .infinity)
            }
            Spacer(minLength: 2)
            MoneyFooter(face: face, size: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func row(_ f: MoneyFigure) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(f.name)
                    .font(PulseFont.smallItalic(15))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                let mark = [f.mask, f.owed ? "OWED" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
                if !mark.isEmpty { PulseLabel(mark, size: 7.5) }
            }
            .frame(width: 104, alignment: .leading)
            MoneySparkline(values: f.history, lineWidth: 1.1)
                .frame(height: 18)
            VStack(alignment: .trailing, spacing: 0) {
                Text(MoneyFace.money(f.balance))
                    .font(PulseFont.value(17))
                    .foregroundStyle(PulseInk.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let c = MoneyFace.shortChange(f) { PulseLabel(c, size: 7.5) }
            }
            .frame(width: 86, alignment: .trailing)
        }
    }
}

/// Large and Extra Large with two or three accounts: a row for each, name and balance over its own
/// sparkline, designed at 166×175 and drawn twice that (`ScaledFace`).
struct MoneyRowsView: View {
    var face: MoneyFace
    var shown: MoneyShown

    static let base = CGSize(width: 166, height: 175)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MoneyHeader(title: "NET \(MoneyFace.money(shown.total.balance))", trailing: shown.period.key)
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
                let mark = [f.mask, f.owed ? "OWED" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
                PulseLabel(mark, size: 6.5)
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
            MoneyHeader(title: "MONEY", trailing: "HELM")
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
                ScaledFace(base: ScaledFace<EmptyView>.small) { MoneySmallView(face: face, fillsHeight: true) }
            }
        }
    }
}
