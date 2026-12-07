import Foundation

/// GET /api/ideas?status=<s>
struct IdeasResponse: Decodable, Equatable {
    var ideas: [Idea]
    var errors: [String]

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        ideas = c.list("ideas")
        errors = c.list("errors")
    }
}

struct Idea: Decodable, Equatable, Identifiable {
    var id: String
    var path: String
    var title: String
    var created: String
    var status: String
    var department: String
    var project: String?
    var due: String?
    var issue: String?
    var notes: String?

    init(id: String, title: String, created: String, status: String = "open", department: String = "Life",
         project: String? = nil, due: String? = nil, issue: String? = nil, notes: String? = nil) {
        self.id = id
        path = "Atlas/Ideas/\(id).md"
        self.title = title
        self.created = created
        self.status = status
        self.department = department
        self.project = project
        self.due = due
        self.issue = issue
        self.notes = notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        id = try c.required("id")
        path = c.value("path", default: "")
        title = c.value("title", default: id)
        created = c.value("created", default: "")
        status = c.value("status", default: "open")
        department = c.value("department", default: "Life")
        project = c.optional("project")
        due = c.optional("due")
        issue = c.optional("issue")
        notes = c.optional("notes")
    }

    var isOpen: Bool { status == "open" }
    var isPromoted: Bool { status == "promoted" }
}

/// The four lists the Ideas tab can show. The UI never asks for `all`.
enum IdeaFilter: String, CaseIterable, Identifiable {
    case open, done, dropped, promoted
    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var emptySentence: String {
        switch self {
        case .open: "No open ideas"
        case .done: "Nothing done yet"
        case .dropped: "Nothing dropped"
        case .promoted: "Nothing promoted"
        }
    }
}

/// 200/201 from add, status, due and edit.
struct IdeaWrite: Decodable, Equatable {
    var idea: Idea
    var changed: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        idea = try c.required("idea")
        changed = c.value("changed", default: true)
    }
}

/// 200 from promote.
struct PromoteAnswer: Decodable, Equatable {
    var idea: Idea?
    var issue: String
    var changed: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        idea = c.optional("idea")
        issue = c.value("issue", default: "")
        changed = c.value("changed", default: true)
    }
}
