import Foundation

/// GET /api/projects
struct ProjectsResponse: Decodable, Equatable {
    var produced: String?
    var error: String?
    var refreshing: Bool
    var projects: [Project]

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        produced = c.optional("produced")
        error = c.optional("error")
        refreshing = c.value("refreshing", default: false)
        projects = c.list("projects")
    }
}

struct Project: Decodable, Equatable, Identifiable {
    struct Repo: Decodable, Equatable {
        var name: String
        var path: String?
        var github: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            name = try c.required("name")
            path = c.optional("path")
            github = c.optional("github")
        }
    }

    struct IssueCounts: Decodable, Equatable {
        var open: Int
        var byStatus: [String: Int]

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            open = c.value("open", default: 0)
            byStatus = c.intMap("by_status")
        }

        /// Triage labels in their usual order, then anything else by name.
        var orderedStatuses: [(status: String, count: Int)] {
            let order = ["needs-triage", "needs-info", "ready-for-agent", "ready-for-human", "open", "wontfix"]
            return byStatus.sorted { a, b in
                let ia = order.firstIndex(of: a.key) ?? order.count
                let ib = order.firstIndex(of: b.key) ?? order.count
                return ia != ib ? ia < ib : a.key < b.key
            }.map { ($0.key, $0.value) }
        }
    }

    struct Branch: Decodable, Equatable, Identifiable {
        var repo: String
        var name: String
        var ahead: Int
        var at: String?

        /// The web tab's key: two repos can each have a branch of the same name.
        var id: String { "\(repo)/\(name)" }

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            repo = c.value("repo", default: "")
            name = try c.required("name")
            ahead = c.value("ahead", default: 0)
            at = c.optional("at")
        }
    }

    struct Commit: Decodable, Equatable {
        var at: String?
        var repo: String
        var subject: String

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            at = c.optional("at")
            repo = c.value("repo", default: "")
            subject = c.value("subject", default: "")
        }
    }

    var slug: String
    var title: String
    var note: String?
    var status: String?
    var pinned: Bool
    var tracker: String
    var pullRequestsScope: String
    var repos: [Repo]
    var issues: IssueCounts?
    var pullRequests: [PullRequest]
    var branches: [Branch]
    var lastCommit: Commit?
    var ideasOpen: Int
    var problems: [String]

    var id: String { slug }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        slug = try c.required("slug")
        title = c.optional("title") ?? slug
        note = c.optional("note")
        status = c.optional("status")
        pinned = c.value("pinned", default: false)
        tracker = c.value("tracker", default: "none")
        pullRequestsScope = c.value("pull_requests_scope", default: "all")
        repos = c.list("repos")
        issues = c.optional("issues")
        pullRequests = c.list("pull_requests")
        branches = c.list("branches")
        lastCommit = c.optional("last_commit")
        ideasOpen = c.value("ideas_open", default: 0)
        problems = c.list("problems")
    }

    var trackerLabel: String {
        switch tracker {
        case "github": "GitHub Issues"
        case "scratch": "local tracker"
        case "none": "no tracker"
        default: tracker
        }
    }

    var onlyMine: Bool { pullRequestsScope == "mine" }

    /// Nothing to look at: not pinned, and no issues, pull requests, branches or open ideas.
    var isQuiet: Bool {
        !pinned && (issues?.open ?? 0) == 0 && pullRequests.isEmpty && branches.isEmpty && ideasOpen == 0
    }

    /// GitHub repos an idea can be promoted into, as owner/name.
    var githubRepos: [String] { repos.compactMap(\.github) }

    /// Whether an idea of this project can become an issue (spec 3.5, promoteTarget).
    var canPromote: Bool {
        tracker == "scratch" || (tracker == "github" && !githubRepos.isEmpty)
    }
}

struct PullRequest: Decodable, Equatable, Identifiable {
    var repo: String
    var number: Int
    var title: String
    var url: String?
    var draft: Bool
    var ci: String
    var author: String
    var branch: String

    /// The web tab's key: numbers repeat across a project's repos.
    var id: String { "\(repo)#\(number)" }

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        repo = c.value("repo", default: "")
        number = try c.required("number")
        title = c.value("title", default: "")
        url = c.optional("url")
        draft = c.value("draft", default: false)
        ci = c.value("ci", default: "none")
        author = c.value("author", default: "")
        branch = c.value("branch", default: "")
    }
}

/// GET /api/projects/<slug>
struct ProjectDetail: Decodable, Equatable {
    struct Issue: Decodable, Equatable, Identifiable {
        var id: String
        var title: String
        var status: String
        var url: String?
        var path: String?
        var repo: String?
        var updated: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.object()
            id = try c.required("id")
            title = c.value("title", default: "")
            status = c.value("status", default: "open")
            url = c.optional("url")
            path = c.optional("path")
            repo = c.optional("repo")
            updated = c.optional("updated")
        }
    }

    var project: Project
    var produced: String?
    var error: String?
    var refreshing: Bool
    var issuesList: [Issue]
    var ideas: [Idea]

    init(from decoder: Decoder) throws {
        project = try Project(from: decoder)
        let c = try decoder.object()
        produced = c.optional("produced")
        error = c.optional("error")
        refreshing = c.value("refreshing", default: false)
        issuesList = c.list("issues_list")
        ideas = c.list("ideas")
    }
}

/// POST /api/projects/refresh
struct RefreshAnswer: Decodable, Equatable {
    var refreshing: Bool
    init(from decoder: Decoder) throws {
        refreshing = (try decoder.object()).value("refreshing", default: true)
    }
}
