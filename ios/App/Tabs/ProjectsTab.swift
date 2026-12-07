import SwiftUI

struct ProjectsTab: View {
    let store: ProjectsStore
    @Environment(AppModel.self) private var app
    @State private var showQuiet = false

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.projectPath) {
            TabScreen(tab: .projects, refresh: { await store.resource.refresh() }) { _ in
                LoadView(resource: store.resource) { answer in
                    list(answer)
                }
            }
            .poll(store.resource, on: .projects)
            .navigationTitle("Projects")
            .navigationDestination(for: String.self) { slug in
                ProjectDetailView(slug: slug, store: store)
            }
        }
    }

    @ViewBuilder private func list(_ answer: ProjectsResponse) -> some View {
        caption(answer)
        if let e = store.refreshError { Notice(text: e) }
        if let e = answer.error { Notice(text: e) }
        let active = answer.projects.filter { !$0.isQuiet }
        let quiet = answer.projects.filter(\.isQuiet)
        if answer.projects.isEmpty, answer.error == nil {
            EmptyLine(text: "No projects yet. Capture has not written any.")
        }
        ForEach(active) { ProjectCard(project: $0) }
        if !quiet.isEmpty {
            Button {
                withAnimation(.easeOut(duration: 0.12)) { showQuiet.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(showQuiet ? 90 : 0))
                    Text("\(quiet.count) with nothing open")
                    Spacer()
                }
                .font(.helmSmall)
                .foregroundStyle(Palette.faint)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showQuiet ? "expanded" : "collapsed")
            if showQuiet {
                ForEach(quiet) { ProjectCard(project: $0) }
            }
        }
    }

    private func caption(_ answer: ProjectsResponse) -> some View {
        HStack(spacing: 0) {
            if store.isRefreshing {
                Text("refreshing")
                    .accessibilityAddTraits(.updatesFrequently)
            } else {
                Text(answer.produced.map { "captured \(HelmTime.age($0)) · " } ?? "never captured · ")
                Button("Refresh") { Task { await store.requestRefresh() } }
                    .foregroundStyle(Palette.accent)
                    .accessibilityHint("Asks the Mac to reread every project source")
            }
        }
        .font(.helmSmall)
        .foregroundStyle(Palette.faint)
        .frame(minHeight: 24)
    }
}

struct ProjectCard: View {
    let project: Project
    @State private var showProblems = false

    var body: some View {
        NavigationLink(value: project.slug) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    if project.pinned {
                        Image(systemName: "pin.fill").font(.system(size: 12)).foregroundStyle(Palette.accent)
                            .accessibilityLabel("pinned")
                    }
                    Text(project.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
                    if project.note == nil { Pill(text: "no note") }
                    if !project.problems.isEmpty {
                        Pill(text: "note has problems", tone: .warn)
                            .onLongPressGesture { showProblems = true }
                            .accessibilityHint(project.problems.joined(separator: "; "))
                    }
                    Spacer(minLength: 0)
                }
                SubLine(text: subLine)
                stats.padding(.top, 6)
                if project.tracker == "scratch", let issues = project.issues, issues.open > 0 {
                    FlowRow(spacing: 4) {
                        ForEach(issues.orderedStatuses, id: \.status) { Pill(text: "\($0.count) \($0.status)").padding(.trailing, 4) }
                    }
                    .padding(.top, 6)
                }
                if let pr = project.pullRequests.first {
                    HStack(spacing: 6) {
                        CIDot(ci: pr.ci)
                        Text(pr.title).font(.helmSmall).foregroundStyle(Palette.dim).lineLimit(1).truncationMode(.tail)
                    }
                    .padding(.top, 6)
                }
            }
            .modifier(PinnedCard(pinned: project.pinned))
        }
        .buttonStyle(.plain)
        .alert("Note problems", isPresented: $showProblems) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(project.problems.joined(separator: "\n"))
        }
    }

    private var subLine: String {
        var s = project.trackerLabel
        if project.onlyMine { s += " · only your pull requests" }
        if let c = project.lastCommit, let at = c.at { s += " · last commit \(HelmTime.age(at))" } else { s += " · no commits" }
        return s
    }

    private var stats: some View {
        FlowRow(spacing: 2) {
            if let issues = project.issues {
                stat(issues.open, "open issue", "open issues")
            } else if project.tracker == "github" {
                Text("issues unknown").foregroundStyle(Palette.faint).padding(.trailing, 14)
            }
            stat(project.pullRequests.count, "pull request", "pull requests")
            stat(project.branches.count, "branch", "branches")
            if project.ideasOpen > 0 {
                Pill(text: "\(project.ideasOpen) open \(project.ideasOpen == 1 ? "idea" : "ideas")", tone: .accent)
            } else {
                stat(0, "open idea", "open ideas")
            }
        }
        .font(.helmSmall)
        .foregroundStyle(Palette.dim)
    }

    private func stat(_ n: Int, _ one: String, _ many: String) -> some View {
        Text("\(Text("\(n)").bold().foregroundStyle(Palette.ink)) \(n == 1 ? one : many)")
            .padding(.trailing, 14)
    }
}

struct PinnedCard: ViewModifier {
    var pinned: Bool
    func body(content: Content) -> some View {
        if pinned {
            content.card(border: Palette.accentLine,
                         fill: LinearGradient(colors: [Palette.accentWash, Palette.surface], startPoint: .top, endPoint: .bottom))
        } else {
            content.card()
        }
    }
}

/// A pull request's checks. Pass, fail and pending each have their own symbol, so the state
/// reads without telling the colors apart.
struct CIDot: View {
    let ci: String
    var body: some View {
        switch ci {
        case "pass": Dot(tone: .ok, symbol: "checkmark.circle.fill", label: "checks passing")
        case "fail": Dot(tone: .bad, symbol: "xmark.circle.fill", label: "checks failing")
        case "pending": Dot(tone: .warn, symbol: "clock.fill", label: "checks running")
        default: Dot(tone: .off, label: "no checks")
        }
    }
}

// MARK: Detail

struct ProjectDetailView: View {
    let slug: String
    let store: ProjectsStore
    @State private var resource: Resource<ProjectDetail>
    @State private var writer: IdeaWriter?
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    init(slug: String, store: ProjectsStore) {
        self.slug = slug
        self.store = store
        _resource = State(initialValue: store.detail(slug))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LoadView(resource: resource) { detail in
                    content(detail)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .refreshable { await resource.refresh() }
        .font(.helmBody)
        .foregroundStyle(Palette.ink)
        .background(Palette.bg)
        .overlay(alignment: .bottom) { ToastView() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .poll(resource, on: .projects)
        .onAppear {
            if writer == nil, let client = app.session?.client {
                writer = IdeaWriter(client: client, app: app) { [resource] in await resource.refresh() }
            }
        }
    }

    @ViewBuilder private func content(_ d: ProjectDetail) -> some View {
        let p = d.project
        VStack(alignment: .leading, spacing: 6) {
            Text(p.title).font(.helmTitle).foregroundStyle(Palette.ink)
            HStack(spacing: 6) {
                Pill(text: p.trackerLabel)
                if p.onlyMine { Pill(text: "only your pull requests") }
                if d.refreshing { Text("refreshing").font(.helmSmall).foregroundStyle(Palette.faint) }
            }
        }
        if let e = d.error { Notice(text: e) }
        if !p.problems.isEmpty { Notice(text: "Note problems: " + p.problems.joined(separator: "; ")) }

        SectionHeader(title: "Issues")
        if d.issuesList.isEmpty { EmptyLine(text: "No open issues") }
        ForEach(d.issuesList) { issue in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(issue.id).font(.helmSmall).foregroundStyle(Palette.faint).lineLimit(1)
                    .frame(maxWidth: 110, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    if let s = issue.url, let url = URL(string: s) {
                        Button(issue.title) { openURL(url) }.foregroundStyle(Palette.accent).multilineTextAlignment(.leading)
                    } else {
                        Text(issue.title)
                    }
                    HStack(spacing: 6) {
                        Pill(text: issue.status)
                        if let u = issue.updated { Text(HelmTime.age(u)).font(.helmSmall).foregroundStyle(Palette.faint) }
                    }
                    if issue.url == nil, let path = issue.path {
                        Text(path).font(.helmSmall).foregroundStyle(Palette.faint).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 0)
            }
            .card()
        }

        SectionHeader(title: "Ideas")
        let ideas = writer?.apply(d.ideas, filter: .open) ?? d.ideas
        if ideas.isEmpty { EmptyLine(text: "No open ideas") }
        ForEach(ideas) { idea in
            IdeaRow(idea: idea, writer: writer, promoteProject: p, projectTitles: nil)
        }

        SectionHeader(title: "Pull requests")
        if p.pullRequests.isEmpty { EmptyLine(text: "No open pull requests") }
        ForEach(p.pullRequests) { pr in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CIDot(ci: pr.ci)
                VStack(alignment: .leading, spacing: 0) {
                    if let s = pr.url, let url = URL(string: s) {
                        Button(pr.title) { openURL(url) }.foregroundStyle(Palette.accent).multilineTextAlignment(.leading)
                    } else {
                        Text(pr.title)
                    }
                    SubLine(text: "\(pr.repo) · \(pr.branch)" + (p.onlyMine ? "" : " · \(pr.author)"))
                }
                Spacer(minLength: 0)
                if pr.draft { Pill(text: "draft") }
            }
            .card()
        }

        SectionHeader(title: "Branches")
        if p.branches.isEmpty { EmptyLine(text: "No unmerged branches") }
        ForEach(p.branches) { b in
            VStack(alignment: .leading, spacing: 0) {
                Text("\(b.repo)/\(b.name)")
                SubLine(text: "\(b.ahead) ahead" + (b.at.map { " · \(HelmTime.age($0))" } ?? ""))
            }
            .card()
        }

        SectionHeader(title: "Last commit")
        if let c = p.lastCommit {
            VStack(alignment: .leading, spacing: 0) {
                Text(c.subject)
                SubLine(text: c.repo + (c.at.map { " · \(HelmTime.age($0))" } ?? ""))
            }
            .card()
        } else {
            EmptyLine(text: "No commits yet")
        }
    }
}
