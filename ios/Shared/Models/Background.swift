import Foundation

/// GET /api/background
struct BackgroundResponse: Decodable, Equatable {
    var routines: [Routine]
    var services: [Service]

    init(routines: [Routine] = [], services: [Service] = []) {
        self.routines = routines
        self.services = services
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        routines = c.list("routines")
        services = c.list("services")
    }

    /// Groups by project in the order the routines, then the services, first name each project,
    /// and a last group for jobs no project claims (spec 5.1).
    var groups: [BackgroundGroup] {
        var order: [String] = []
        for p in routines.compactMap(\.project) + services.compactMap(\.project) where !order.contains(p) {
            order.append(p)
        }
        var out = order.map { p in
            BackgroundGroup(title: p, routines: routines.filter { $0.project == p },
                            services: services.filter { $0.project == p }.sorted { $0.name < $1.name })
        }
        let loose = BackgroundGroup(title: "Not in models.json", routines: routines.filter { $0.project == nil },
                                    services: services.filter { $0.project == nil }.sorted { $0.name < $1.name })
        if !loose.routines.isEmpty || !loose.services.isEmpty { out.append(loose) }
        return out
    }
}

struct BackgroundGroup: Identifiable, Equatable {
    var title: String
    var routines: [Routine]
    var services: [Service]
    var id: String { title }
}

struct Routine: Decodable, Equatable, Identifiable {
    enum Result: String { case pass, fail, paused, unknown }

    var name: String
    var schedule: String
    var model: String?
    var effort: String?
    var why: String?
    var project: String?
    var does: String?
    var writes: String?
    var command: String?
    var label: String
    var loaded: Bool
    var running: Bool
    var pid: Int?
    var lastExit: Int?
    var paused: Bool
    var lastRun: String?
    var result: String
    var resultText: String?
    var failures: Int?
    var lastSuccess: String?
    var nextRun: String?
    var logTail: [String]
    var logUpdated: String?

    var id: String { name }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        name = try c.required("name")
        schedule = c.value("schedule", default: "")
        model = c.optional("model")
        effort = c.optional("effort")
        why = c.optional("why")
        project = c.optional("project")
        does = c.optional("does")
        writes = c.optional("writes")
        command = c.optional("command")
        label = c.value("label", default: "com.helm.\(name)")
        loaded = c.value("loaded", default: false)
        running = c.value("running", default: false)
        pid = c.optional("pid")
        lastExit = c.optional("last_exit")
        paused = c.value("paused", default: false)
        lastRun = c.optional("last_run")
        result = c.value("result", default: "unknown")
        resultText = c.optional("result_text")
        failures = c.optional("failures")
        lastSuccess = c.optional("last_success")
        nextRun = c.optional("next_run")
        logTail = c.list("log_tail")
        logUpdated = c.optional("log_updated")
    }

    /// An unknown result reads as unknown, never as a pass.
    var resultKind: Result { Result(rawValue: result) ?? .unknown }
    var isPaused: Bool { paused || resultKind == .paused }
}

struct Service: Decodable, Equatable, Identifiable {
    var name: String
    var why: String?
    var listed: Bool
    var project: String?
    var does: String?
    var writes: String?
    var command: String?
    var label: String
    var loaded: Bool
    var running: Bool
    var pid: Int?
    var lastExit: Int?
    var logTail: [String]
    var logUpdated: String?

    var id: String { name }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        let label: String? = c.optional("label")
        let named: String? = c.optional("name")
        guard let name = named ?? label.map({ $0.hasPrefix("com.helm.") ? String($0.dropFirst(9)) : $0 }) else {
            throw DecodingError.keyNotFound(AnyKey("name"), .init(codingPath: c.codingPath, debugDescription: "a service needs a name"))
        }
        self.name = name
        self.label = label ?? "com.helm.\(name)"
        why = c.optional("why")
        listed = c.value("listed", default: false)
        project = c.optional("project")
        does = c.optional("does")
        writes = c.optional("writes")
        command = c.optional("command")
        loaded = c.value("loaded", default: false)
        running = c.value("running", default: false)
        pid = c.optional("pid")
        lastExit = c.optional("last_exit")
        logTail = c.list("log_tail")
        logUpdated = c.optional("log_updated")
    }
}

/// 200 from run, pause and resume.
struct RoutineWrite: Decodable, Equatable {
    var routine: Routine?
    var changed: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        routine = c.optional("routine")
        changed = c.value("changed", default: true)
    }
}

enum RoutineAction: String {
    case run, pause, resume

    /// What the one disabled button reads while the request is out.
    var pendingTitle: String {
        switch self {
        case .run: "Starting"
        case .pause: "Pausing"
        case .resume: "Resuming"
        }
    }
}
