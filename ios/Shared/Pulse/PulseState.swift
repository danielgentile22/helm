import Foundation

/// What one try at GET /api/pulse came back with, before anyone judges it.
enum PulseReply: Equatable {
    /// No credentials item in the keychain: the app was never signed in, or signed out.
    case signedOut
    /// The keychain answered with an error other than "not found" (locked since boot, a missing
    /// entitlement, an item this build cannot decode). Not signed out: the widget cannot tell, so
    /// it is red.
    case keychainUnreadable(KeychainError)
    /// Any HTTP answer at all, with its body as it arrived.
    case answer(status: Int, body: Data)
    /// No HTTP answer: offline, off the tailnet, the Mac asleep, the server down, or a timeout.
    case noAnswer(timedOut: Bool)
}

/// The last readable 200, kept in the widget's own storage so an unreachable widget can say what
/// it saw last. The body is kept as it came and decoded again when read.
struct PulseMemory: Codable, Equatable {
    var body: Data
    var receivedAt: Date
    /// The sign-in it was asked with (`SignIn.id`), so a later sign-in, even at the same address,
    /// never shows it.
    var signIn: String = ""

    var pulse: Pulse? { try? JSONDecoder().decode(Pulse.self, from: body) }
}

/// What failed, as one readable answer said it.
struct PulseFailing: Equatable {
    /// Distinct names in the server's order (a routine can be listed twice: failed, then quiet).
    /// Never empty.
    var names: [String]
    /// The first entry's detail, verbatim.
    var detail: String
    var since: Date?
    /// Every routine name in the same answer, to tell a routine from a service.
    var routineNames: [String]

    var first: String { names[0] }
    /// How many other distinct names fail besides the first.
    var more: Int { names.count - 1 }
    /// `pulse` is not a routine or a service: the server could not judge one of its checks.
    var isUnjudged: Bool { first == "pulse" }
}

/// What the Pulse widget shows. Green only for a fresh, readable 200 that says `ok: true`; grey
/// only before sign-in; everything else is red, because the dashboard cannot report its own death.
enum PulseState: Equatable {
    enum Tone: Equatable { case green, red, grey }

    /// What the widget saw last, when that is under an hour old.
    struct Last: Equatable {
        /// Nil when the last answer was healthy.
        var failing: PulseFailing?
        var at: Date
    }

    case signedOut
    /// `receivedAt` is this phone's clock when the answer arrived: every expiry counts from it.
    case healthy(receivedAt: Date)
    case failing(PulseFailing, receivedAt: Date)
    /// 401: the app token was refused (rotated, or the app signed in elsewhere).
    case rejected
    /// Any other non-200, or a 200 this widget cannot read (status 200 then).
    case badAnswer(status: Int)
    case unreachable(timedOut: Bool, last: Last?)
    /// The last answer aged out (30 minutes) before WidgetKit asked again. No request failed, so
    /// it is not "No answer", but it is still red.
    case stale(last: Last?)
    /// The shared keychain could not be read. `locked`: the phone has not been unlocked since it
    /// started, so the widget cannot ask helm until it is.
    case noCredentials(locked: Bool, last: Last?)

    var tone: Tone {
        switch self {
        case .signedOut: .grey
        case .healthy: .green
        case .failing, .rejected, .badAnswer, .unreachable, .stale, .noCredentials: .red
        }
    }

    /// The same state without its last answer, once that is too old to show.
    var withoutLast: PulseState {
        switch self {
        case .unreachable(let timedOut, _): .unreachable(timedOut: timedOut, last: nil)
        case .stale: .stale(last: nil)
        case .noCredentials(let locked, _): .noCredentials(locked: locked, last: nil)
        default: self
        }
    }

    var last: Last? {
        switch self {
        case .unreachable(_, let last), .stale(let last), .noCredentials(_, let last): last
        default: nil
        }
    }

    /// Where a tap goes. A failing state opens the first failing card: a routine when the name is
    /// in the same answer's routines, otherwise a service. Everything else, `pulse` included,
    /// opens `helm://`.
    var tapURL: URL {
        guard case .failing(let f, _) = self else { return HelmLink.home }
        return HelmLink.forPulse(name: f.first, routineNames: f.routineNames).url
    }
}

/// The widget's one decision, pure so it can be tested without a network or a keychain.
enum PulseDecision {
    /// A last answer older than this is never shown (helm's contract).
    static let lastAnswerLimit: TimeInterval = 60 * 60

    static func decide(_ reply: PulseReply, last: PulseMemory?, now: Date) -> PulseState {
        switch reply {
        case .signedOut:
            return .signedOut
        case .keychainUnreadable(let error):
            return .noCredentials(locked: error.isLocked, last: recent(last, now: now))
        case .answer(401, _):
            return .rejected
        case .answer(200, let body):
            guard let pulse = try? JSONDecoder().decode(Pulse.self, from: body),
                  let state = judge(pulse, receivedAt: now) else { return .badAnswer(status: 200) }
            return state
        case .answer(let status, _):
            return .badAnswer(status: status)
        case .noAnswer(let timedOut):
            return .unreachable(timedOut: timedOut, last: recent(last, now: now))
        }
    }

    /// What to keep for next time: only a 200 that reads as a judgement, good or bad.
    static func memory(from reply: PulseReply, signIn: String = "", now: Date) -> PulseMemory? {
        guard case .answer(200, let body) = reply,
              let pulse = try? JSONDecoder().decode(Pulse.self, from: body),
              judge(pulse, receivedAt: now) != nil else { return nil }
        return PulseMemory(body: body, receivedAt: now, signIn: signIn)
    }

    /// Green only when `ok`, `failing` is an empty array as sent and `checkedAt` reads as a time;
    /// red with the failures when any are named. Anything else (not ok yet naming nothing, a
    /// `failing` that is missing, not an array or holds only unreadable entries, a green without
    /// its time) is not a judgement at all, so nil.
    ///
    /// The state's time is `receivedAt`, on this phone's clock: the server judges live on each
    /// request, so arrival is the honest measure of freshness, and the Mac's clock (ahead or
    /// behind) never moves an expiry. `checkedAt` only has to be readable.
    static func judge(_ pulse: Pulse, receivedAt: Date) -> PulseState? {
        let checked = HelmTime.instant(pulse.checkedAt)
        // Distinct names in the server's order, then empties dropped: the headline is the first
        // non-empty name.
        var seen = Set<String>()
        let names = pulse.failing.map(\.name).filter { seen.insert($0).inserted }.filter { !$0.isEmpty }
        if names.isEmpty {
            guard pulse.ok, pulse.failingSent == 0, checked != nil else { return nil }
            return .healthy(receivedAt: receivedAt)
        }
        let first = pulse.failing.first { $0.name == names[0] }
        let failing = PulseFailing(names: names, detail: first?.detail ?? "",
                                   since: HelmTime.instant(first?.since),
                                   routineNames: pulse.routines.map(\.name))
        return .failing(failing, receivedAt: receivedAt)
    }

    /// The remembered answer, aged from when it arrived on this phone.
    static func recent(_ memory: PulseMemory?, now: Date) -> PulseState.Last? {
        guard let memory, let pulse = memory.pulse, memory.receivedAt <= now else { return nil }
        let last: PulseState.Last
        switch judge(pulse, receivedAt: memory.receivedAt) {
        case .healthy(let at): last = .init(failing: nil, at: at)
        case .failing(let f, let at): last = .init(failing: f, at: at)
        default: return nil
        }
        guard now.timeIntervalSince(last.at) < lastAnswerLimit else { return nil }
        return last
    }
}

/// The dated entries one fetch stands for, so a state can never outlive its freshness even when
/// WidgetKit defers the next reload. Pure, so it is unit tested.
enum PulseTimeline {
    /// A readable answer, green or failing, is trusted this long after it arrived.
    static let freshLimit: TimeInterval = 30 * 60

    /// Green or failing is followed at its time + 30 minutes by the stale state that keeps it as
    /// the last answer; any state with a last answer is followed at last.at + 1 hour by the
    /// same state without it. An entry whose time has already come replaces the one before it.
    static func entries(_ state: PulseState, now: Date) -> [(date: Date, state: PulseState)] {
        var planned: [(date: Date, state: PulseState)] = [(now, state)]
        var latest = state
        switch latest {
        case .healthy(let at):
            latest = .stale(last: .init(failing: nil, at: at))
            planned.append((at.addingTimeInterval(freshLimit), latest))
        case .failing(let f, let at):
            latest = .stale(last: .init(failing: f, at: at))
            planned.append((at.addingTimeInterval(freshLimit), latest))
        default:
            break
        }
        if let last = latest.last {
            planned.append((last.at.addingTimeInterval(PulseDecision.lastAnswerLimit), latest.withoutLast))
        }
        var out: [(date: Date, state: PulseState)] = []
        for entry in planned {
            if entry.date <= now { out = [(now, entry.state)] } else { out.append(entry) }
        }
        return out
    }
}

/// The words for a state, short and plain, shared by every size.
struct PulseFace: Equatable {
    var tone: PulseState.Tone
    /// A small label above the headline, in the tone's color.
    var kicker: String?
    var headline: String
    /// "+2" when more distinct names fail.
    var more: String?
    var detail: String?
    var footer: String?
    /// The Lock Screen circle: an SF Symbol and one short word.
    var symbol: String
    var short: String
    /// The circle's tiny last state cue during an outage: "was OK" or "was <name>".
    var lastShort: String?

    init(_ state: PulseState, now: Date, calendar: Calendar = .current, locale: Locale = .current) {
        func clock(_ d: Date) -> String {
            let f = DateFormatter()
            f.locale = locale
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            if calendar.isDate(d, inSameDayAs: now) {
                f.timeStyle = .short
            } else {
                f.setLocalizedDateFormatFromTemplate("MMMd")
            }
            return f.string(from: d)
        }
        func plus(_ f: PulseFailing) -> String? { f.more > 0 ? "+\(f.more)" : nil }
        func lastFooter(_ last: PulseState.Last?) -> String {
            guard let last else { return "No recent answer" }
            if let f = last.failing {
                let name = f.isUnjudged ? "check error" : f.first
                return "Last: \(name)\(plus(f).map { " \($0)" } ?? ""), \(clock(last.at))"
            }
            return "Last: all good, \(clock(last.at))"
        }

        tone = state.tone
        lastShort = state.last.map { last in
            guard let f = last.failing else { return "was OK" }
            return "was \(f.isUnjudged ? "check" : f.first)"
        }
        kicker = nil
        more = nil
        detail = nil
        footer = nil
        switch state {
        case .signedOut:
            headline = "Not signed in"
            detail = "Open Helm to sign in."
            symbol = "questionmark"
            short = "SIGN IN"
        case .healthy(let at):
            headline = "All good"
            detail = "Nothing is failing."
            footer = "Checked \(clock(at))"
            symbol = "checkmark"
            short = "OK"
        case .failing(let f, let at):
            kicker = "FAILING"
            headline = f.isUnjudged ? "Check error" : f.first
            more = plus(f)
            detail = f.isUnjudged ? "helm could not judge a check." : (f.detail.isEmpty ? nil : f.detail)
            footer = f.since.map { "Since \(clock($0))" } ?? "Checked \(clock(at))"
            symbol = "exclamationmark"
            short = f.isUnjudged ? "CHECK" : f.first
        case .rejected:
            kicker = "TOKEN"
            headline = "Token refused"
            detail = "Open Helm to sign in again."
            symbol = "key"
            short = "TOKEN"
        case .badAnswer(let status):
            kicker = "ERROR"
            headline = "Bad answer"
            detail = status == 200 ? "helm sent something unreadable." : "helm answered \(status)."
            symbol = "exclamationmark.triangle"
            short = "ERROR"
        case .unreachable(let timedOut, let last):
            kicker = "UNREACHABLE"
            headline = "No answer"
            detail = timedOut ? "helm took too long to answer." : "helm did not answer."
            footer = lastFooter(last)
            symbol = "wifi.slash"
            short = "NO ANSWER"
        case .stale(let last):
            kicker = "STALE"
            headline = "No fresh answer"
            detail = "Nothing new from helm in 30 minutes."
            footer = lastFooter(last)
            symbol = "clock.badge.exclamationmark"
            short = "STALE"
        case .noCredentials(let locked, let last):
            if locked {
                kicker = "LOCKED"
                headline = "Unlock this phone once"
                detail = "Helm can read its sign-in after the first unlock."
                symbol = "lock.fill"
                short = "LOCKED"
            } else {
                kicker = "SIGN IN"
                headline = "Sign-in unreadable"
                detail = "Open Helm to fix the sign-in."
                symbol = "key"
                short = "SIGN IN"
            }
            footer = lastFooter(last)
        }
    }
}
