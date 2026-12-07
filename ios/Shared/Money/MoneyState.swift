import Foundation

/// What the Money widget knows. Every failure carries the last good answer of this sign-in, when
/// there is one, so the widget shows it as stale instead of blanking.
enum MoneyState: Equatable, Sendable {
    /// No credential item: the app is not signed in.
    case signedOut
    /// helm answered 200 with balances (they may still be stale: see `MoneyFace`).
    case answered(MoneyAnswer)
    /// helm answered 503: it has no good fetch yet.
    case waiting(lastError: String?, last: MoneyAnswer?)
    /// helm answered 401: the app token was rejected.
    case rejected(last: MoneyAnswer?)
    /// No answer at all: the Mac, the dashboard or the tailnet is down, or a timeout.
    case unreachable(last: MoneyAnswer?)
    /// Any other status, or a 200 that cannot be read (status 0 then).
    case serverError(Int, last: MoneyAnswer?)
    /// The keychain could not be read (locked before the first unlock, or another error).
    case keychain(KeychainError, last: MoneyAnswer?)

    /// The answer to draw from: a fresh one, or the last good one.
    var answer: MoneyAnswer? {
        switch self {
        case .signedOut: nil
        case .answered(let a): a
        case .waiting(_, let last), .rejected(let last), .unreachable(let last),
             .serverError(_, let last), .keychain(_, let last): last
        }
    }
}

/// The widget's words for one state, one selection and one moment. Pure, so tests read it
/// without drawing. State is carried by words (STALE, TOKEN REJECTED, NO HELM, HELM ERROR,
/// LOCKED), never by colour alone.
struct MoneyFace: Equatable {
    /// Balances to draw, or nil for a message.
    var shown: MoneyShown?
    /// The italic line when there is nothing to draw.
    var message: String
    /// The mono line at the bottom: "AS OF 4:12", "NO HELM · AS OF 4:12", or what to do.
    var footer: String
    /// Something is off: the footer is drawn in the foreground ink, not the quiet grey.
    var alarm: Bool

    /// Older than this, balances are shown as stale (docs/money.md, Staleness).
    static let staleAfter: TimeInterval = 2 * 3600

    init(_ state: MoneyState, selection: MoneySelection, now: Date, timeZone: TimeZone = .current) {
        shown = nil
        message = ""
        footer = ""
        alarm = true

        /// Draws the answer, or says what to do when there is none, with `problem` in the footer.
        func show(_ answer: MoneyAnswer?, problem: String?, fallback: String, fallbackFooter: String) {
            let (figures, missing) = answer?.shown(selection) ?? (nil, false)
            guard let figures else {
                message = missing ? "Account not found" : fallback
                footer = missing ? "CHOOSE IT AGAIN" : fallbackFooter
                return
            }
            shown = figures
            let asOf = "AS OF \(Self.time(figures.fetchedAt, now: now, timeZone: timeZone))"
            let old = now.timeIntervalSince(figures.fetchedAt) > Self.staleAfter
            let word = problem ?? ((old || answer?.lastError != nil) ? "STALE" : nil)
            footer = word.map { "\($0) · \(asOf)" } ?? asOf
            alarm = word != nil
        }

        switch state {
        case .signedOut:
            message = "Sign in to Helm"
            footer = "OPEN HELM"
            alarm = false
        case .answered(let a):
            show(a, problem: nil, fallback: "Waiting for balances", fallbackFooter: "NO FETCH YET")
            if shown != nil, a.accounts.isEmpty {
                shown = nil
                message = "No accounts"
            }
        case .waiting(_, let last):
            show(last, problem: last == nil ? nil : "STALE", fallback: "Waiting for balances", fallbackFooter: "NO FETCH YET")
        case .rejected(let last):
            show(last, problem: "TOKEN REJECTED", fallback: "Helm refused the token", fallbackFooter: "TOKEN REJECTED")
        case .unreachable(let last):
            show(last, problem: "NO HELM", fallback: "Can’t reach Helm", fallbackFooter: "NO HELM · ON THE TAILNET?")
        case .serverError(let code, let last):
            let what = code == 0 ? "HELM ERROR · BAD ANSWER" : "HELM ERROR \(code)"
            show(last, problem: "HELM ERROR", fallback: "Helm answered wrong", fallbackFooter: what)
        case .keychain(let e, let last):
            show(last, problem: e.isLocked ? "LOCKED" : "KEYCHAIN",
                 fallback: e.isLocked ? "Unlock this phone once" : "Can’t read the sign-in",
                 fallbackFooter: e.isLocked ? "LOCKED" : "KEYCHAIN ERROR")
        }
    }

    /// "4:12" today, "DEC 6" on another day, on the phone's clock and time zone.
    static func time(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = cal.isDate(date, inSameDayAs: now) ? "h:mm" : "MMM d"
        return f.string(from: date).uppercased()
    }

    // MARK: Formatting

    /// $5,430 in whole dollars, with cents only under $100, and a real minus sign.
    static func money(_ value: Double) -> String {
        let small = abs(value) < 100
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.locale = Locale(identifier: "en_US")
        f.maximumFractionDigits = small ? 2 : 0
        f.minimumFractionDigits = small ? 2 : 0
        let body = f.string(from: NSNumber(value: abs(value))) ?? "$0"
        let rounded = small ? (abs(value) * 100).rounded() : abs(value).rounded()
        return (value < 0 && rounded > 0 ? "\u{2212}" : "") + body
    }

    /// +$2,310 or −$45; no sign when it rounds to nothing.
    static func signedMoney(_ value: Double) -> String {
        let body = money(abs(value))
        if abs(value) < 0.005 { return body }
        return (value < 0 ? "\u{2212}" : "+") + body
    }

    /// +7.4% or −12% (one decimal under 10%).
    static func percent(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude < 0.05 { return "0%" }
        let digits = magnitude < 10 ? String(format: "%.1f", magnitude) : String(format: "%.0f", magnitude)
        return (value < 0 ? "\u{2212}" : "+") + digits + "%"
    }

    /// The change line: "+$2,310 · +74%", or nil without two points of history.
    static func change(_ f: MoneyFigure) -> String? {
        guard let change = f.change else { return nil }
        if let p = f.changePercent { return "\(signedMoney(change)) · \(percent(p))" }
        return signedMoney(change)
    }

    /// The short change in a row: the percent, or the amount when there is no percent.
    static func shortChange(_ f: MoneyFigure) -> String? {
        guard let change = f.change else { return nil }
        return f.changePercent.map(percent) ?? signedMoney(change)
    }
}

/// The widget's dated entries: now, and the moment fresh balances turn stale when that comes
/// before the next refresh, so STALE shows on time even if WidgetKit reloads late.
enum MoneyTimeline {
    static let refresh: TimeInterval = 30 * 60

    static func dates(_ state: MoneyState, now: Date) -> [Date] {
        guard case .answered(let a) = state, a.lastError == nil, let at = a.fetchedDate else { return [now] }
        let turns = at.addingTimeInterval(MoneyFace.staleAfter + 1)
        return turns > now && turns < now.addingTimeInterval(refresh) ? [now, turns] : [now]
    }
}
