import Foundation

/// GET /api/health, the probe that checks a token.
struct Health: Decodable, Equatable {
    var ok: Bool
    var now: String?
    var reach: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        ok = c.value("ok", default: false)
        now = c.optional("now")
        reach = c.optional("reach")
    }

    /// Sign-in trusts only an answer that says `ok: true` and carries `reach`, which helm's
    /// `health` route always sends. Anything else is some other server, or not helm at all.
    var confirmsSignIn: Bool { ok && !(reach ?? "").isEmpty }
}

/// GET /api/pulse, for the widget extension. Note the camelCase keys, unlike every other route.
struct Pulse: Decodable, Equatable {
    struct Failure: Decodable, Equatable {
        var name: String
        var since: String?
        var detail: String

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            name = try c.required("name")
            since = c.optional("since")
            detail = c.value("detail", default: "")
        }
    }

    struct RoutineState: Decodable, Equatable {
        var name: String
        var lastRun: String?
        var ok: Bool
        var state: String

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            name = try c.required("name")
            lastRun = c.optional("lastRun")
            ok = c.value("ok", default: false)
            state = c.value("state", default: "unknown")
        }
    }

    var ok: Bool
    var checkedAt: String?
    var failing: [Failure]
    /// How many entries `failing` held as sent, readable or not; nil when it was missing or not
    /// an array. Green needs it to be exactly 0.
    var failingSent: Int?
    var routines: [RoutineState]

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        failing = c.list("failing")
        failingSent = (try? c.nestedUnkeyedContainer(forKey: AnyKey("failing")))?.count
        routines = c.list("routines")
        ok = c.value("ok", default: false)
        checkedAt = c.optional("checkedAt")
    }

    /// Where a tap on a failing entry should go (spec 5.3): the first entry for each name once.
    var failingLinks: [(failure: Failure, link: HelmLink)] {
        var seen = Set<String>()
        let routineNames = routines.map(\.name)
        return failing.filter { seen.insert($0.name).inserted }.map {
            ($0, HelmLink.forPulse(name: $0.name, routineNames: routineNames))
        }
    }
}
