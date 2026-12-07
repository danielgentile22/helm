import Foundation

/// GET /api/devices
struct DevicesResponse: Decodable, Equatable {
    var devices: [Device]
    var tailnetError: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        devices = c.list("devices")
        tailnetError = c.optional("tailnet_error")
    }

    /// The fixed group order, empty groups left out, unknown kinds under Other (spec 7.4).
    var groups: [(title: String, devices: [Device])] {
        var out: [(String, [Device])] = []
        for (kind, title) in Device.kindGroups {
            let these = devices.filter { $0.kind == kind }
            if !these.isEmpty { out.append((title, these)) }
        }
        let known = Set(Device.kindGroups.map(\.kind))
        let other = devices.filter { !known.contains($0.kind) }
        if !other.isEmpty { out.append(("Other", other)) }
        return out
    }
}

struct Device: Decodable, Equatable, Identifiable {
    static let kindGroups: [(kind: String, title: String)] = [
        ("desktop", "Desktops"), ("laptop", "Laptops"), ("phone", "Phones"), ("tablet", "Tablets"),
        ("watch", "Watches"), ("display", "Displays"), ("dock", "Docks"), ("storage", "Storage"),
        ("network", "Network"), ("audio", "Audio"), ("camera", "Cameras"), ("home", "Home"),
    ]

    struct Presence: Decodable, Equatable {
        var online: Bool
        var lastSeen: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            online = c.value("online", default: false)
            lastSeen = c.optional("last_seen")
        }
    }

    var slug: String
    var title: String
    var kind: String
    var status: String
    var role: String?
    var t3: String
    var tailnet: String?
    var specs: [String: String]
    var purchased: String?
    var warrantyUntil: String?
    var path: String
    var presence: Presence?
    var usage: Usage?
    var problems: [String]

    var id: String { slug }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        slug = try c.required("slug")
        title = c.value("title", default: slug)
        kind = c.value("kind", default: "")
        status = c.value("status", default: "in service")
        role = c.optional("role")
        t3 = c.value("t3", default: "none")
        tailnet = c.optional("tailnet")
        specs = c.stringMap("specs") ?? [:]
        purchased = c.optional("purchased")
        warrantyUntil = c.optional("warranty_until")
        path = c.value("path", default: "")
        presence = c.optional("presence")
        usage = c.optional("usage")
        problems = c.list("problems")
    }

    /// Spec entries in a stable order (JSON object order does not survive decoding).
    var orderedSpecs: [(key: String, value: String)] {
        specs.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}

struct Usage: Decodable, Equatable {
    struct Memory: Decodable, Equatable {
        var used: Double
        var total: Double
        var pressure: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            used = try c.required("used")
            total = try c.required("total")
            pressure = c.optional("pressure")
        }
    }

    struct Disk: Decodable, Equatable {
        var used: Double
        var total: Double

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            used = try c.required("used")
            total = try c.required("total")
        }
    }

    struct Load: Decodable, Equatable {
        var one: Double
        var cpus: Int?

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            one = try c.required("one")
            cpus = c.optional("cpus")
        }
    }

    struct Point: Decodable, Equatable {
        var at: Date
        var cpu: Double?
        var gpu: Double?
        var memory: Double?

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            let raw: String = try c.required("at")
            guard let at = HelmTime.instant(raw) else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "unreadable time"))
            }
            self.at = at
            cpu = c.optional("cpu")
            gpu = c.optional("gpu")
            memory = c.optional("memory")
        }
    }

    var memory: Memory?
    var disk: Disk?
    var load: Load?
    var booted: String?
    var history: [Point]

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        memory = c.optional("memory")
        disk = c.optional("disk")
        load = c.optional("load")
        booted = c.optional("booted")
        history = c.list("history")
    }
}
