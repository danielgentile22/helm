import Foundation

/// GET /api/alerts
struct AlertsResponse: Decodable, Equatable {
    var alerts: [HelmAlert]
    var counts: [String: Int]
    var total: Int

    init(alerts: [HelmAlert] = [], counts: [String: Int] = [:], total: Int = 0) {
        self.alerts = alerts
        self.counts = counts
        self.total = total
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        alerts = c.list("alerts")
        counts = c.intMap("counts")
        total = c.optional("total") ?? alerts.count
    }

    /// The answer with some alerts hidden, counts recomputed at once (spec 1.3).
    func hiding(_ keys: Set<String>) -> AlertsResponse {
        guard !keys.isEmpty else { return self }
        let left = alerts.filter { !keys.contains($0.key) }
        var counts: [String: Int] = [:]
        for tab in HelmTab.allCases { counts[tab.rawValue] = 0 }
        for a in left { counts[a.tab, default: 0] += 1 }
        return AlertsResponse(alerts: left, counts: counts, total: left.count)
    }

    func count(for tab: HelmTab) -> Int { counts[tab.rawValue] ?? 0 }
}

struct HelmAlert: Decodable, Equatable, Identifiable {
    var key: String
    var tab: String
    var title: String
    var opened: String?
    var fingerprint: String?
    var session: String?

    var id: String { key }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        key = try c.required("key")
        tab = c.value("tab", default: "")
        title = c.value("title", default: key)
        opened = c.optional("opened")
        fingerprint = c.optional("fingerprint")
        session = c.optional("session")
    }

    enum SessionLine: Equatable {
        case link(URL)
        case headless(String)
        case inT3
    }

    /// The fix session line under an alert (spec 1.4).
    var sessionLine: SessionLine? {
        guard let s = session?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("https://"), let url = URL(string: s) { return .link(url) }
        if s.hasPrefix("~") || s.hasPrefix("/") { return .headless(s) }
        return .inT3
    }
}

/// 200 from dismiss.
struct AlertWrite: Decodable, Equatable {
    var alert: HelmAlert?
    var changed: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        alert = c.optional("alert")
        changed = c.value("changed", default: true)
    }
}
