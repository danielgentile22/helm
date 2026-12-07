import SwiftUI

// MARK: Projects

@MainActor @Observable
final class ProjectsStore {
    let resource: Resource<ProjectsResponse>
    private(set) var asking = false
    private(set) var refreshError: String?
    private let client: HelmClient

    init(client: HelmClient) {
        self.client = client
        // While the server says it is rereading sources, ask again after 2 s.
        resource = Resource(interval: { $0?.refreshing == true ? 2 : 60 }) { try await client.projects() }
    }

    var isRefreshing: Bool { asking || resource.value?.refreshing == true }

    /// POST /api/projects/refresh, then refetch; the poll repeats every 2 s until done.
    func requestRefresh() async {
        asking = true
        refreshError = nil
        do {
            _ = try await client.refreshProjects()
            await resource.refresh()
        } catch {
            refreshError = HelmError.from(error).message
        }
        asking = false
    }

    func detail(_ slug: String) -> Resource<ProjectDetail> {
        Resource(interval: { $0?.refreshing == true ? 2 : 60 }) { [client] in try await client.project(slug) }
    }
}

// MARK: Idea writes, shared by the Ideas tab and a project's detail

@MainActor @Observable
final class IdeaWriter {
    /// What a row shows before the server confirms (spec 3.2, 3.3).
    private(set) var overrides: [String: Idea] = [:]
    private var overrideVersion: [String: Int] = [:]
    var rowErrors: [String: String] = [:]
    private var queues: [String: Task<Void, Never>] = [:]

    private let client: HelmClient
    private weak var app: AppModel?
    let refetch: () async -> Void

    init(client: HelmClient, app: AppModel?, refetch: @escaping () async -> Void) {
        self.client = client
        self.app = app
        self.refetch = refetch
    }

    /// The list with pending changes applied; rows whose new status left the filter drop out.
    func apply(_ ideas: [Idea], filter: IdeaFilter?) -> [Idea] {
        ideas.compactMap { idea in
            let shown = overrides[idea.id] ?? idea
            if let filter, shown.status != filter.rawValue { return nil }
            return shown
        }
    }

    /// Writes to one idea run one after another, so an undo never overtakes its change. When the
    /// session ends its client is invalidated, so a write still waiting here fails as cancelled
    /// before anything is sent.
    private func enqueue(_ id: String, _ work: @escaping @MainActor () async -> Void) {
        let previous = queues[id]
        queues[id] = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    private func override(_ idea: Idea) -> Int {
        let v = (overrideVersion[idea.id] ?? 0) + 1
        overrideVersion[idea.id] = v
        overrides[idea.id] = idea
        return v
    }

    private func clearOverride(_ id: String, version: Int) {
        if overrideVersion[id] == version { overrides[id] = nil }
    }

    func setStatus(_ idea: Idea, to status: String, offerUndo: Bool = true) {
        let previous = idea.status
        var changed = idea
        changed.status = status
        rowErrors[idea.id] = nil
        let version = override(changed)
        var toastID: UUID?
        if offerUndo, status == "done" || status == "dropped" {
            let item = ToastItem(text: status == "done" ? "Marked done" : "Dropped", action: .undo) { [weak self] in
                self?.setStatus(changed, to: previous, offerUndo: false)
            }
            toastID = item.id
            app?.show(item)
        }
        enqueue(idea.id) { [self] in
            do {
                _ = try await client.setIdeaStatus(idea.id, status)
                await refetch()
            } catch {
                if let toastID { app?.withdraw(toastID) }
                rowErrors[idea.id] = HelmError.from(error).message
            }
            clearOverride(idea.id, version: version)
        }
    }

    func setDue(_ idea: Idea, to due: String?) {
        var changed = idea
        changed.due = due
        rowErrors[idea.id] = nil
        let version = override(changed)
        enqueue(idea.id) { [self] in
            do {
                _ = try await client.setIdeaDue(idea.id, due)
                await refetch()
            } catch {
                rowErrors[idea.id] = HelmError.from(error).message
            }
            clearOverride(idea.id, version: version)
        }
    }

    /// Sends only what differs from the idea; nothing changed means no request.
    /// Returns false when the write failed, so the form stays open.
    func edit(_ idea: Idea, title: String, notes: String, project: String?) async -> Bool {
        let fields = Self.editFields(idea, title: title, notes: notes, project: project)
        guard !fields.isEmpty else { return true }
        rowErrors[idea.id] = nil
        var ok = true
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            enqueue(idea.id) { [self] in
                do {
                    _ = try await client.editIdea(idea.id, fields: fields)
                    await refetch()
                } catch {
                    ok = false
                    rowErrors[idea.id] = HelmError.from(error).message
                }
                cont.resume()
            }
        }
        return ok
    }

    nonisolated static func editFields(_ idea: Idea, title: String, notes: String, project: String?) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        let t = IdeasStore.cleanTitle(title)
        if !t.isEmpty, t != idea.title { fields["title"] = .string(t) }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let newNotes: String? = n.isEmpty ? nil : n
        if newNotes != idea.notes { fields["notes"] = .optional(newNotes) }
        let p = (project?.isEmpty ?? true) ? nil : project
        if p != idea.project { fields["project"] = .optional(p) }
        return fields
    }

    enum PromoteOutcome: Equatable {
        case promoted
        case needsConfirm(repo: String)
        case failed
    }

    func promote(_ idea: Idea, repo: String?, confirm: Bool) async -> PromoteOutcome {
        rowErrors[idea.id] = nil
        var outcome = PromoteOutcome.failed
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            enqueue(idea.id) { [self] in
                do {
                    let answer = try await client.promoteIdea(idea.id, repo: repo, confirm: confirm)
                    if answer.issue.hasPrefix("https://"), let url = URL(string: answer.issue) {
                        app?.show(ToastItem(text: "Promoted to an issue", action: .link(title: "Open the issue", url: url)))
                    } else {
                        app?.show(ToastItem(text: "Promoted to \(answer.issue)"))
                    }
                    await refetch()
                    outcome = .promoted
                } catch {
                    let e = HelmError.from(error)
                    if case .needsConfirm(let r, _) = e {
                        outcome = .needsConfirm(repo: r.isEmpty ? (repo ?? "") : r)
                    } else {
                        rowErrors[idea.id] = e.message
                    }
                }
                cont.resume()
            }
        }
        return outcome
    }
}

// MARK: Ideas tab

@MainActor @Observable
final class IdeasStore {
    struct PendingAdd: Identifiable, Equatable {
        var id = UUID()
        var title: String
        var project: String?
        var due: String?
    }

    private(set) var filter: IdeaFilter = .open
    private(set) var resource: Resource<IdeasResponse>
    private(set) var pending: [PendingAdd] = []
    /// From the one GET /api/projects on appear: the picker and promote targets.
    private(set) var projects: [Project] = []
    var addError: String?
    var onAnswer: (() -> Void)?

    private let client: HelmClient
    private(set) var writer: IdeaWriter!
    @ObservationIgnored private var loadingProjects = false

    init(client: HelmClient, app: AppModel) {
        self.client = client
        resource = Resource { try await client.ideas(.open) }
        writer = IdeaWriter(client: client, app: app) { [weak self] in await self?.resource.refresh() }
        watch(resource)
    }

    /// Every answer pings the alerts, and fetches the projects again while they are missing, so
    /// a launch without a connection recovers once ideas load.
    private func watch(_ r: Resource<IdeasResponse>) {
        r.onAnswer = { [weak self] in
            guard let self else { return }
            onAnswer?()
            Task { await self.loadProjectsIfMissing() }
        }
    }

    /// A new filter starts fresh: skeleton, not the previous filter's rows.
    func select(_ f: IdeaFilter) {
        guard f != filter else { return }
        resource.stop()
        filter = f
        resource = Resource { [client] in try await client.ideas(f) }
        watch(resource)
    }

    func loadProjects() async {
        guard !loadingProjects else { return }
        loadingProjects = true
        defer { loadingProjects = false }
        if let answer = try? await client.projects() { projects = answer.projects }
    }

    func loadProjectsIfMissing() async {
        if projects.isEmpty { await loadProjects() }
    }

    /// Project titles the picker offers: every project with a note, sorted.
    var projectTitles: [String] {
        projects.filter { $0.note != nil }.map(\.title).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func project(titled title: String?) -> Project? {
        guard let title else { return nil }
        return projects.first { $0.title == title }
    }

    /// Trimmed, whitespace collapsed, as the server will store it.
    nonisolated static func cleanTitle(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// Returns the text to put back in the box on failure.
    func add(title raw: String, project: String?, due: String?) async -> Bool {
        let title = Self.cleanTitle(raw)
        guard !title.isEmpty else { return false }
        addError = nil
        select(.open)
        let row = PendingAdd(title: String(title.prefix(200)), project: project, due: due)
        pending.insert(row, at: 0)
        defer { pending.removeAll { $0.id == row.id } }
        do {
            _ = try await client.addIdea(title: row.title, project: project, due: due)
            await resource.refresh()
            return true
        } catch {
            addError = HelmError.from(error).message
            return false
        }
    }
}

// MARK: Background

@MainActor @Observable
final class BackgroundStore {
    let resource: Resource<BackgroundResponse>
    private(set) var pending: [String: RoutineAction] = [:]
    var errors: [String: String] = [:]
    /// The user's log toggles win over later polls.
    var logOpen: [String: Bool] = [:]
    private let client: HelmClient

    init(client: HelmClient) {
        self.client = client
        resource = Resource { try await client.background() }
    }

    // MARK: Links

    /// Where a link lands once decided.
    enum LinkTarget: Equatable {
        case top
        case card(CardKind, String)
    }

    /// The focus whose one refresh was started, so waiting never asks twice.
    @ObservationIgnored private var refetchedFor: UUID?

    /// Follows the app's card focus against the list on hand. Returns where to scroll once that
    /// is decided, and clears the focus; nil while it waits, or when an error used it up. A name
    /// missing from a list older than the link starts one refresh (once per focus) and waits for
    /// it to finish, even if it brings back identical rows.
    func follow(_ app: AppModel) -> LinkTarget? {
        guard let focus = app.focus else { return nil }
        let r = resource
        let step = Self.landing(focus, routines: r.value?.routines.map(\.name), services: r.value?.services.map(\.name),
                                valueStartedAt: r.valueStartedAt,
                                failedAfterLink: r.error != nil && (r.errorStartedAt ?? .distantPast) >= focus.at)
        switch step {
        case .wait:
            return nil
        case .refetch:
            if refetchedFor != focus.id {
                refetchedFor = focus.id
                Task { await r.refresh() }
            }
            return nil
        case .drop:
            app.focus = nil
            return nil
        case .top:
            app.focus = nil
            return .top
        case .card(let kind, let name):
            app.focus = nil
            return .card(kind, name)
        }
    }

    enum Landing: Equatable {
        /// No list yet: wait for one.
        case wait
        /// Only a list from before the link, without the name: refresh once and wait for it.
        case refetch
        /// A fetch started after the link failed with no list: the link is used up.
        case drop
        /// Neither list has the name, even fresh: Background's top.
        case top
        case card(CardKind, String)
    }

    /// Where a link lands, given the list on hand. A name missing from a list fetched before the
    /// link arrived waits for one fresh refresh (or a failed one) before falling back to the
    /// other list, then to the top. Pure, so it is unit tested.
    nonisolated static func landing(_ focus: CardFocus, routines: [String]?, services: [String]?,
                        valueStartedAt: Date?, failedAfterLink: Bool) -> Landing {
        guard let routines, let services else { return failedAfterLink ? .drop : .wait }
        let fresh = (valueStartedAt ?? .distantPast) >= focus.at
        if (focus.kind == .routine ? routines : services).contains(focus.name) { return .card(focus.kind, focus.name) }
        if !fresh, !failedAfterLink { return .refetch }
        if let hit = HelmLink.resolve(kind: focus.kind, name: focus.name, routines: routines, services: services) {
            return .card(hit.kind, hit.name)
        }
        return .top
    }

    func act(_ routine: Routine, _ action: RoutineAction) async {
        pending[routine.name] = action
        errors[routine.name] = nil
        do {
            _ = try await client.routine(routine.name, action)
            await resource.refresh()
        } catch {
            errors[routine.name] = HelmError.from(error).message
        }
        pending[routine.name] = nil
    }
}
