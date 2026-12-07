import AppIntents
import WidgetKit

/// One account in the widget's edit menu, offered by name and mask from `/api/money`. The id is
/// helm's opaque key, stored in the configuration and never displayed.
struct MoneyAccountEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
    static var defaultQuery = MoneyAccountQuery()

    var id: String
    var title: String

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    init(_ account: MoneyAccount) {
        self.init(id: account.id, title: account.title)
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

/// Reads the accounts from helm (or the last good answer when helm cannot be reached), with the
/// app's sign-in from the shared keychain.
struct MoneyAccountQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MoneyAccountEntity] {
        let accounts = await MoneyFetcher.accounts()
        // An account helm no longer lists keeps its place, so a choice survives an outage.
        return identifiers.map { id in
            accounts.first { $0.id == id }.map(MoneyAccountEntity.init) ?? MoneyAccountEntity(id: id, title: "Account")
        }
    }

    func suggestedEntities() async throws -> [MoneyAccountEntity] {
        await MoneyFetcher.accounts().map(MoneyAccountEntity.init)
    }
}

enum MoneyPeriodChoice: String, AppEnum {
    case week, month

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Period"
    static var caseDisplayRepresentations: [MoneyPeriodChoice: DisplayRepresentation] = [
        .week: "One week",
        .month: "One month",
    ]

    var period: MoneyPeriod { self == .week ? .week : .month }
}

/// The Money widget's edit menu: up to three accounts (none shows the net of every account) and
/// the period the change and the sparkline cover.
struct MoneyConfigIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Money"
    static var description = IntentDescription("Choose up to three accounts, or none for the net total of all of them.")

    @Parameter(title: "Accounts", size: 3)
    var accounts: [MoneyAccountEntity]?

    @Parameter(title: "Period", default: .week)
    var period: MoneyPeriodChoice

    init() {}

    var selection: MoneySelection {
        MoneySelection(accountIDs: (accounts ?? []).map(\.id), period: period.period)
    }
}
