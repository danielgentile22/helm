import Foundation

/// The four tabs, in order. Projects is the landing tab.
enum HelmTab: String, CaseIterable, Identifiable, Hashable {
    case projects, ideas, background, devices
    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var systemImage: String {
        switch self {
        case .projects: "square.grid.2x2"
        case .ideas: "lightbulb"
        case .background: "arrow.triangle.2.circlepath"
        case .devices: "desktopcomputer"
        }
    }
}

/// A routine or a service card on Background.
enum CardKind: String, Hashable {
    case routine, service

    var other: CardKind { self == .routine ? .service : .routine }
}

/// A `helm://` link, parsed or built. Pure, so the app and the widget agree on it.
///
/// - `helm://`, `helm:` or any empty path: Projects.
/// - `helm://routine/<name>`, `helm://service/<name>`: that card on Background. The name is the
///   bare card key exactly as `/api/pulse` puts it in `failing[].name`, percent-encoded.
/// - `helm://projects|ideas|background|devices`: that tab.
/// - `helm://copilot`: forwards to the Copilot Money app (the Money widget's tap), signed in or not.
/// - Anything else under `helm:` opens Background, the tab that lists routines and services.
enum HelmLink: Equatable, Hashable {
    case tab(HelmTab)
    case card(CardKind, name: String)
    /// Not a place in Helm: the app forwards it to Copilot Money.
    case copilot

    static let scheme = "helm"

    /// Copilot's universal link: copilot.money's apple-app-site-association hands its paths to the
    /// Copilot app, so this opens the app when it is installed.
    static let copilotApp = URL(string: "https://copilot.money/")!
    /// Copilot's App Store page, when the app is not installed.
    static let copilotAppStore = URL(string: "https://apps.apple.com/app/id1447330651")!

    /// The bare `helm://`, which opens the app where it lands (Projects). The widget's tap when
    /// nothing in particular is failing.
    static let home = URL(string: "helm://")!

    /// Nil only when the URL is not a `helm:` link at all.
    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var segments: [String] = []
        if let host = components?.percentEncodedHost, !host.isEmpty { segments.append(host) }
        // Split before decoding, so an encoded slash stays inside its segment.
        let path = components?.percentEncodedPath ?? ""
        segments += path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let first = segments.first else {
            self = .tab(.projects)
            return
        }
        let head = Self.decode(first).lowercased()
        let name = segments.count > 1 ? Self.decode(segments[1]) : ""
        switch head {
        case "routine", "routines":
            self = name.isEmpty ? .tab(.background) : .card(.routine, name: name)
        case "service", "services":
            self = name.isEmpty ? .tab(.background) : .card(.service, name: name)
        case "copilot":
            self = .copilot
        default:
            self = HelmTab(rawValue: head).map(Self.tab) ?? .tab(.background)
        }
    }

    /// Accepts a string too, for links typed or pasted by hand.
    init?(string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }

    /// Projects, where the app lands, is written as the bare `helm://`.
    var url: URL {
        switch self {
        case .tab(.projects):
            return Self.home
        case .tab(let tab):
            return URL(string: "\(Self.scheme)://\(tab.rawValue)")!
        case .card(let kind, let name):
            return URL(string: "\(Self.scheme)://\(kind.rawValue)/\(Self.encode(name))")!
        case .copilot:
            return URL(string: "\(Self.scheme)://copilot")!
        }
    }

    var tab: HelmTab {
        switch self {
        case .tab(let tab): tab
        case .card: .background
        case .copilot: .projects
        }
    }

    /// The link for one of Pulse's `failing[].name` values (helm docs/pulse.md, Links). A name in
    /// the same answer's routines is a routine; any other is a service; the sentinel `pulse` (or an
    /// empty name) is no card at all, so it is the home link `helm://`.
    static func forPulse(name: String, routineNames: [String]) -> HelmLink {
        if name == "pulse" || name.isEmpty { return .tab(.projects) }
        return .card(routineNames.contains(name) ? .routine : .service, name: name)
    }

    /// Which card a link lands on, forgiving a wrong kind: the asked list first, then the other.
    /// Nil when neither list has the name, and the link just opens Background.
    static func resolve(kind: CardKind, name: String, routines: [String], services: [String]) -> (kind: CardKind, name: String)? {
        func has(_ k: CardKind) -> Bool { (k == .routine ? routines : services).contains(name) }
        if has(kind) { return (kind, name) }
        if has(kind.other) { return (kind.other, name) }
        return nil
    }

    private static func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }

    /// Everything but the unreserved characters is escaped, so any name survives a round trip.
    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// One path segment for the API, `#` and `:` included (spec 3.7).
    static func pathSegment(_ s: String) -> String {
        encode(s)
    }
}
