import SwiftUI
import WidgetKit

// The Pulse widget's views, in the dashboard's palette and type. Compiled into the widget
// extension and the app (so tests can render them); the widget never draws a copy of its own.

extension PulseState.Tone {
    var color: Color {
        switch self {
        case .green: Palette.ok
        case .red: Palette.bad
        case .grey: Palette.faint
        }
    }
}

/// The small widget: HELM and a status dot, the headline, one line of detail, and when.
struct PulseSmallView: View {
    var face: PulseFace

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text("HELM")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.96)
                    .foregroundStyle(Palette.faint)
                Spacer(minLength: 4)
                PulseDot(tone: face.tone)
            }
            Spacer(minLength: 6)
            if let kicker = face.kicker {
                Text(kicker)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(face.tone.color)
                    .lineLimit(1)
                    .padding(.bottom, 2)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(face.headline)
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .tracking(-0.2)
                    .foregroundStyle(face.tone == .grey ? Palette.dim : Palette.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .layoutPriority(1)
                if let more = face.more {
                    Pill(text: more, tone: .bad)
                }
            }
            if let detail = face.detail {
                Text(detail)
                    .font(.helmSmall)
                    .foregroundStyle(Palette.dim)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .padding(.top, 2)
            }
            Spacer(minLength: 6)
            if let footer = face.footer {
                Text(footer)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The dashboard's status dot, with a soft ring so it reads at widget size. Hollow when grey.
struct PulseDot: View {
    var tone: PulseState.Tone

    var body: some View {
        ZStack {
            if tone == .grey {
                Circle().strokeBorder(Palette.faint, lineWidth: 1.4).frame(width: 10, height: 10)
            } else {
                Circle().fill(tone.color.opacity(0.22)).frame(width: 18, height: 18)
                Circle().fill(tone.color).frame(width: 9, height: 9)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityLabel(tone == .green ? "healthy" : tone == .red ? "failing" : "not signed in")
    }
}

/// The Lock Screen circle: a symbol and one word (the failing name, with +N under it, or during an
/// outage a tiny "was OK" or "was <name>"). On the Lock Screen the system tints it; in full color
/// the symbol takes the tone.
struct PulseCircularView: View {
    @Environment(\.widgetRenderingMode) private var mode
    var face: PulseFace

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: face.symbol)
                    // Smaller whenever a third row (+N, or the last state cue) shares the circle.
                    .font(.system(size: face.more != nil || face.lastShort != nil ? 14 : 17, weight: .semibold))
                    .foregroundStyle(mode == .fullColor ? face.tone.color : .primary)
                    .widgetAccentable()
                Text(face.short)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.top, 1)
                if let more = face.more {
                    Text(more)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if let was = face.lastShort {
                    // During an outage, what the last answer under an hour old said.
                    Text(was)
                        .font(.system(size: 8, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 9)
        }
    }
}

/// One entry point for both families, used by the widget and by the screenshot test alike.
struct PulseWidgetContent: View {
    var state: PulseState
    var now: Date
    var circular: Bool

    var body: some View {
        let face = PulseFace(state, now: now)
        if circular {
            PulseCircularView(face: face)
        } else {
            PulseSmallView(face: face)
        }
    }
}
