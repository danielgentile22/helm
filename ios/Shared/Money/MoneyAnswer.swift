import Foundation

// The answer of GET /api/money (helm docs/money.md), decoded tolerantly, and the figures the Money
// widget draws from it. Pure Foundation: compiled into the app and the widget extension alike.
//
// Balances are signed the Copilot way: for `credit` and `loan` a positive balance is owed. A net
// figure turns those into negatives (assets minus liabilities); one liability shown alone keeps
// Copilot's sign and is marked OWED. An account's `id` is an opaque key: never displayed.

/// How far back the change and the sparkline reach. `key` is the key in an account's `history`.
enum MoneyPeriod: String, Codable, CaseIterable, Hashable, Sendable {
    case week, month

    var key: String { self == .week ? "1W" : "1M" }
    var name: String { self == .week ? "One week" : "One month" }
}

struct MoneyPoint: Codable, Hashable, Sendable {
    var date: String
    var balance: Double

    init(date: String, balance: Double) {
        self.date = date
        self.balance = balance
    }

    /// A point needs both a date and a number, or it is dropped from its history alone.
    init(from decoder: Decoder) throws {
        let o = try decoder.object()
        date = try o.required("date")
        balance = try o.required("balance")
    }
}

struct MoneyAccount: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var mask: String
    var type: String
    var subType: String
    var institution: String
    var balance: Double
    var history: [String: [MoneyPoint]]

    init(id: String, name: String, mask: String, type: String, subType: String = "", institution: String = "",
         balance: Double, history: [String: [MoneyPoint]] = [:]) {
        self.id = id
        self.name = name
        self.mask = mask
        self.type = type
        self.subType = subType
        self.institution = institution
        self.balance = balance
        self.history = history
    }

    /// Only the id is required, so an account without one drops alone.
    init(from decoder: Decoder) throws {
        let o = try decoder.object()
        id = try o.required("id")
        guard !id.isEmpty else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "empty id")) }
        name = o.value("name", default: "Account")
        mask = o.value("mask", default: "")
        type = o.value("type", default: "other").lowercased()
        subType = o.value("subType", default: "")
        institution = o.value("institution", default: "")
        balance = o.value("balance", default: 0)
        var history: [String: [MoneyPoint]] = [:]
        if let nested = try? o.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("history")) {
            for key in nested.allKeys {
                history[key.stringValue] = nested.list(key.stringValue, MoneyPoint.self)
            }
        }
        self.history = history
    }

    /// Credit cards and loans: a positive balance is money owed.
    var isLiability: Bool { type == "credit" || type == "loan" }

    /// "Jordan Checking · 0042", as the widget and the edit menu print it.
    var title: String { mask.isEmpty ? name : "\(name) · \(mask)" }

    /// This account's points for a period, oldest first, one per date.
    func points(_ period: MoneyPeriod) -> [MoneyPoint] {
        var seen = Set<String>()
        return (history[period.key] ?? [])
            .filter { HelmTime.day($0.date) != nil && seen.insert($0.date).inserted }
            .sorted { $0.date < $1.date }
    }
}

struct MoneyAnswer: Codable, Hashable, Sendable {
    /// ISO 8601 as sent; read through `fetchedDate`.
    var fetchedAt: String?
    var lastError: String?
    var lastAttemptAt: String?
    var accounts: [MoneyAccount]

    init(fetchedAt: String?, lastError: String? = nil, lastAttemptAt: String? = nil, accounts: [MoneyAccount]) {
        self.fetchedAt = fetchedAt
        self.lastError = lastError
        self.lastAttemptAt = lastAttemptAt
        self.accounts = accounts
    }

    init(from decoder: Decoder) throws {
        let o = try decoder.object()
        fetchedAt = o.optional("fetchedAt")
        lastError = o.optional("lastError").flatMap { (s: String) in s.isEmpty ? nil : s }
        lastAttemptAt = o.optional("lastAttemptAt")
        accounts = o.list("accounts", MoneyAccount.self)
    }

    /// When helm last fetched from Copilot successfully. Nil before the first good fetch.
    var fetchedDate: Date? { HelmTime.instant(fetchedAt) }
}

/// What a Money widget was set to show: up to three accounts by id (none is the net total of
/// every account), over one period.
struct MoneySelection: Hashable, Sendable {
    static let maxAccounts = 3

    var accountIDs: [String]
    var period: MoneyPeriod

    init(accountIDs: [String] = [], period: MoneyPeriod = .week) {
        var seen = Set<String>()
        self.accountIDs = Array(accountIDs.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(Self.maxAccounts))
        self.period = period
    }
}

/// One figure the widget draws: a balance, its history over the period and its change.
struct MoneyFigure: Hashable, Sendable {
    /// "NET" for a total, or an account's title.
    var title: String
    /// The serif name in a row: the account's name, or "Net".
    var name: String
    var mask: String
    /// One liability shown alone, with Copilot's sign: the amount owed.
    var owed: Bool
    var balance: Double
    /// Oldest first, ending with the current balance.
    var history: [Double]

    var start: Double? { history.count >= 2 ? history.first : nil }
    var change: Double? { start.map { balance - $0 } }
    var changePercent: Double? {
        guard let start, abs(start) >= 0.01, let change else { return nil }
        return change / abs(start) * 100
    }
}

/// The figures for one answer and one selection.
struct MoneyShown: Hashable, Sendable {
    var fetchedAt: Date
    var period: MoneyPeriod
    /// The headline: the one chosen account, or the net of the chosen ones (or of every account).
    var total: MoneyFigure
    /// The chosen accounts found in the answer, in the chosen order. Empty for the net of all.
    var accounts: [MoneyFigure]
}

extension MoneyAnswer {
    /// Nil before helm's first good fetch. Chosen accounts the answer no longer has are left out;
    /// when none of them is left, the figures are nil and `missing` is true.
    func shown(_ selection: MoneySelection) -> (shown: MoneyShown?, missing: Bool) {
        guard let fetchedAt = fetchedDate else { return (nil, false) }
        let period = selection.period
        if selection.accountIDs.isEmpty {
            let total = Self.net(accounts, period: period, title: "NET")
            return (MoneyShown(fetchedAt: fetchedAt, period: period, total: total, accounts: []), false)
        }
        let chosen = selection.accountIDs.compactMap { id in accounts.first { $0.id == id } }
        guard !chosen.isEmpty else { return (nil, true) }
        let figures = chosen.map { Self.figure($0, period: period) }
        let total = figures.count == 1 ? figures[0] : Self.net(chosen, period: period, title: "NET · \(chosen.count) ACCOUNTS")
        return (MoneyShown(fetchedAt: fetchedAt, period: period, total: total, accounts: figures), false)
    }

    /// One account as Copilot signs it, with its history ending at the current balance.
    static func figure(_ a: MoneyAccount, period: MoneyPeriod) -> MoneyFigure {
        var history = a.points(period).map(\.balance)
        if let last = history.last, abs(last - a.balance) > 0.005 { history.append(a.balance) }
        if history.isEmpty { history = [a.balance] }
        return MoneyFigure(title: a.title, name: a.name, mask: a.mask, owed: a.isLiability, balance: a.balance, history: history)
    }

    /// Assets minus liabilities. Each day sums every account's balance on that day: an account
    /// with no point that day carries its last earlier one, or its first later one before its
    /// history starts, or its current balance when it has no history at all.
    static func net(_ accounts: [MoneyAccount], period: MoneyPeriod, title: String) -> MoneyFigure {
        func signed(_ a: MoneyAccount, _ v: Double) -> Double { a.isLiability ? -v : v }
        let balance = accounts.reduce(0) { $0 + signed($1, $1.balance) }
        let series = accounts.map { ($0, $0.points(period)) }
        let dates = Set(series.flatMap { $0.1.map(\.date) }).sorted()
        var history = dates.map { day in
            series.reduce(0.0) { sum, pair in
                let (a, points) = pair
                let value = points.last(where: { $0.date <= day })?.balance ?? points.first?.balance ?? a.balance
                return sum + signed(a, value)
            }
        }
        if let last = history.last, abs(last - balance) > 0.005 { history.append(balance) }
        if history.isEmpty { history = [balance] }
        return MoneyFigure(title: title, name: "Net", mask: "", owed: false, balance: balance, history: history)
    }
}

extension MoneyAnswer {
    /// Fictional balances for the widget gallery and previews (the demo vault's cast), never the
    /// owner's accounts.
    static func sample(now: Date = .now) -> MoneyAnswer {
        let cal = Calendar(identifier: .gregorian)
        func days(_ values: [Double]) -> [MoneyPoint] {
            values.enumerated().map { i, v in
                let day = cal.date(byAdding: .day, value: i - values.count + 1, to: now) ?? now
                return MoneyPoint(date: HelmTime.localDate(day), balance: v)
            }
        }
        func history(_ week: [Double]) -> [String: [MoneyPoint]] {
            let month = (0 ..< 23).map { week[0] * (0.9 + Double($0) * 0.004) } + week
            return ["1W": days(week), "1M": days(month)]
        }
        let at = ISO8601DateFormatter().string(from: now.addingTimeInterval(-6 * 60))
        return MoneyAnswer(fetchedAt: at, lastAttemptAt: at, accounts: [
            MoneyAccount(id: "sample-checking", name: "Jordan Checking", mask: "0042", type: "depository",
                         subType: "checking", institution: "Keel Credit Union", balance: 4230.18,
                         history: history([3120, 3080, 3650, 3410, 3390, 4560, 4410, 4230.18])),
            MoneyAccount(id: "sample-savings", name: "Lisbon Trip Savings", mask: "7781", type: "depository",
                         subType: "savings", institution: "Keel Credit Union", balance: 2800,
                         history: history([2300, 2300, 2550, 2550, 2550, 2800, 2800, 2800])),
            MoneyAccount(id: "sample-card", name: "Priya Visa", mask: "3316", type: "credit",
                         subType: "credit card", institution: "Keel Credit Union", balance: 642.37,
                         history: history([210, 260, 315, 402, 480, 590, 610, 642.37])),
        ])
    }
}
