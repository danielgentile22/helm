import SwiftUI
import WidgetKit

struct MoneyEntry: TimelineEntry {
    var date: Date
    var state: MoneyState
    var selection: MoneySelection

    /// Copilot, unless only Helm can fix what is wrong: signed out, token rejected, keychain unreadable.
    var tapURL: URL {
        switch state {
        case .signedOut, .rejected, .keychain: HelmLink.home
        default: HelmLink.copilot.url
        }
    }
}

/// Asks helm every 30 minutes, the money routine's own pace, with the app's credentials from the
/// shared keychain. Off the tailnet or on an error, the last good answer shows as stale.
struct MoneyProvider: AppIntentTimelineProvider {
    /// The gallery shows fictional balances (the demo cast), never the owner's.
    func placeholder(in context: Context) -> MoneyEntry {
        MoneyEntry(date: .now, state: .answered(.sample()), selection: MoneySelection())
    }

    func snapshot(for configuration: MoneyConfigIntent, in context: Context) async -> MoneyEntry {
        if context.isPreview, case .success(nil) = CredentialStore.load() {
            return placeholder(in: context)
        }
        let state = await MoneyFetcher.current()
        return MoneyEntry(date: .now, state: state, selection: configuration.selection)
    }

    func timeline(for configuration: MoneyConfigIntent, in context: Context) async -> Timeline<MoneyEntry> {
        let state = await MoneyFetcher.current()
        let now = Date()
        let entries = MoneyTimeline.dates(state, now: now).map {
            MoneyEntry(date: $0, state: state, selection: configuration.selection)
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(MoneyTimeline.refresh)))
    }
}

struct MoneyWidget: Widget {
    /// Never change this once shipped: a new kind drops every placed widget.
    static let kind = "HelmMoney"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: MoneyConfigIntent.self, provider: MoneyProvider()) { entry in
            MoneyWidgetView(entry: entry)
        }
        .configurationDisplayName("Helm Money")
        .description("Your balances from Copilot Money, through helm. Choose up to three accounts, or none for the net total. Bigger sizes draw it bigger.")
        .supportedFamilies(HelmWidgetSize.homeFamilies)
    }
}

struct MoneyWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: MoneyEntry

    var body: some View {
        MoneyWidgetContent(state: entry.state, selection: entry.selection, now: entry.date, size: HelmWidgetSize(family))
            .containerBackground(for: .widget) { PulseInk.background }
            // A widget tap always launches Helm, whatever the URL; Helm forwards helm://copilot to
            // Copilot. Never Button(intent: OpenURLIntent(...)) (ios/README.md).
            .widgetURL(entry.tapURL)
    }
}
