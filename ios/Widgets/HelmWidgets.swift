import SwiftUI
import WidgetKit

@main
struct HelmWidgetBundle: WidgetBundle {
    var body: some Widget {
        PulseWidget()
        MoneyWidget()
    }
}

struct PulseEntry: TimelineEntry {
    var date: Date
    var state: PulseState
}

/// Asks helm about every 15 minutes, with the app's credentials from the shared keychain.
struct PulseProvider: TimelineProvider {
    static let refresh: TimeInterval = 15 * 60

    /// Never a green sample: a widget that has not asked helm yet must not say all is well.
    func placeholder(in context: Context) -> PulseEntry {
        PulseEntry(date: .now, state: .signedOut)
    }

    func getSnapshot(in context: Context, completion: @escaping (PulseEntry) -> Void) {
        // The gallery shows the grey signed out face until the app is signed in.
        if context.isPreview, case .success(nil) = CredentialStore.load() {
            completion(placeholder(in: context))
            return
        }
        // The first timeline entry, so a snapshot ages exactly as the timeline does.
        Task {
            let state = await PulseFetcher.current()
            let now = Date()
            completion(PulseEntry(date: now, state: PulseTimeline.entries(state, now: now).first?.state ?? state))
        }
    }

    /// Dated entries (`PulseTimeline`), so green turns stale after 30 minutes and a last
    /// answer drops after an hour even if WidgetKit reloads later than asked.
    func getTimeline(in context: Context, completion: @escaping (Timeline<PulseEntry>) -> Void) {
        Task {
            let state = await PulseFetcher.current()
            let now = Date()
            let entries = PulseTimeline.entries(state, now: now).map { PulseEntry(date: $0.date, state: $0.state) }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(Self.refresh))))
        }
    }
}

struct PulseWidget: Widget {
    /// Never change this once shipped: a new kind drops every placed widget.
    static let kind = "HelmPulse"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: PulseProvider()) { entry in
            PulseWidgetView(entry: entry)
        }
        .configurationDisplayName("Helm Pulse")
        .description("Green when every routine and service is healthy, red with what failed.")
        .supportedFamilies(HelmWidgetSize.homeFamilies + [.accessoryCircular])
    }
}

struct PulseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: PulseEntry

    var body: some View {
        let circular = family == .accessoryCircular
        PulseWidgetContent(state: entry.state, now: entry.date, circular: circular, size: HelmWidgetSize(family))
            .containerBackground(for: .widget) {
                if circular { Color.clear } else { PulseInk.background }
            }
            // The whole small widget is one tap target. Never Button(intent: OpenURLIntent(...)):
            // in Pidgets that did nothing on device and left the widget unresponsive.
            .widgetURL(entry.state.tapURL)
    }
}
