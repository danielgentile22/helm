import SwiftUI

/// One idea as a card, with its writes (spec 7.2), used by Ideas and by a project's detail.
struct IdeaRow: View {
    let idea: Idea
    var writer: IdeaWriter?
    /// The project an idea is promoted into, when it has a promote target.
    var promoteProject: Project?
    /// The edit form's project picker; nil hides it (a project's detail).
    var projectTitles: [String]?
    var pending = false

    @Environment(\.openURL) private var openURL
    @State private var mode: Mode = .actions
    @State private var promoting = false
    @State private var askRepo = false
    @State private var confirmRepo: String?
    @State private var draftTitle = ""
    @State private var draftNotes = ""
    @State private var draftProject = ""
    @State private var saving = false
    @State private var pickedDue = Date()

    private enum Mode { case actions, due, edit }

    private var today: String { HelmTime.localDate(Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if mode == .edit {
                editForm
            } else {
                content
            }
            if let error = writer?.rowErrors[idea.id] {
                Notice(text: error).padding(.top, 4)
            }
        }
        .card()
        .opacity(pending ? 0.6 : 1)
        .sheet(isPresented: Binding(get: { mode == .due }, set: { if !$0 { mode = .actions } })) { dueSheet }
        .confirmationDialog("File the issue in which repo?", isPresented: $askRepo, titleVisibility: .visible) {
            ForEach(promoteProject?.githubRepos ?? [], id: \.self) { repo in
                Button(repo) { Task { await promote(repo: repo, confirm: false) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Other people read \(confirmRepo ?? "this repo"). File this idea there as an issue?",
               isPresented: Binding(get: { confirmRepo != nil }, set: { if !$0 { confirmRepo = nil } })) {
            Button("File the issue") {
                let repo = confirmRepo
                confirmRepo = nil
                Task { await promote(repo: repo, confirm: true) }
            }
            Button("Cancel", role: .cancel) { confirmRepo = nil }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(idea.title)
                .font(.helmBody)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let notes = idea.notes, !notes.isEmpty {
                Text(notes)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.dim)
                    .lineLimit(3)
                    .padding(.top, 2)
            }
            subLine.padding(.top, 2)
            if let issue = idea.issue, !issue.isEmpty {
                if issue.hasPrefix("https://"), let url = URL(string: issue) {
                    Button("Open the issue") { openURL(url) }
                        .font(.helmSmall)
                        .foregroundStyle(Palette.accent)
                        .padding(.top, 4)
                } else {
                    Text("issue at \(issue)").font(.helmSmall).foregroundStyle(Palette.faint).padding(.top, 4)
                        .textSelection(.enabled)
                }
            }
            if writer != nil, !pending, !idea.isPromoted {
                actions.padding(.top, 2).padding(.leading, -8).padding(.bottom, -8)
            }
        }
    }

    private var subLine: some View {
        var parts: [Text] = [Text(idea.project ?? idea.department)]
        if let due = idea.due {
            let late = idea.isOpen && due <= today
            parts.append(Text(HelmTime.dueLabel(due, today: today)).foregroundStyle(late ? Palette.warn : Palette.dim))
        }
        parts.append(Text(pending ? "adding" : HelmTime.daysAgo(idea.created, today: today)))
        let joined = parts.dropFirst().reduce(parts[0]) { Text("\($0) · \($1)") }
        return joined.font(.helmSmall).foregroundStyle(Palette.dim)
    }

    private var actions: some View {
        FlowRow {
            if idea.isOpen {
                Button("Done") { writer?.setStatus(idea, to: "done") }
                Button("Drop") { writer?.setStatus(idea, to: "dropped") }
                if idea.project != nil, let p = promoteProject, p.canPromote {
                    Button(promoting ? "Promoting" : "Promote") { startPromote(p) }
                        .disabled(promoting)
                }
            } else {
                Button("Reopen") { writer?.setStatus(idea, to: "open") }
            }
            Button(idea.due == nil ? "Set due" : "Change due") {
                pickedDue = HelmTime.day(idea.due) ?? Date()
                mode = .due
            }
            Button("Edit") {
                draftTitle = idea.title
                draftNotes = idea.notes ?? ""
                draftProject = idea.project ?? ""
                mode = .edit
            }
        }
        .buttonStyle(.helmText)
    }

    private func startPromote(_ project: Project) {
        if project.tracker == "github", project.githubRepos.count > 1 {
            askRepo = true
        } else {
            Task { await promote(repo: nil, confirm: false) }
        }
    }

    private func promote(repo: String?, confirm: Bool) async {
        guard let writer else { return }
        promoting = true
        let outcome = await writer.promote(idea, repo: repo, confirm: confirm)
        promoting = false
        if case .needsConfirm(let r) = outcome { confirmRepo = r }
    }

    // MARK: Due

    private var dueSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                DatePicker("Due", selection: $pickedDue, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(Palette.accent)
                HStack(spacing: 8) {
                    Button("Set \(HelmTime.shortDate(HelmTime.localDate(pickedDue), today: today))") {
                        send(due: HelmTime.localDate(pickedDue))
                    }
                    .buttonStyle(.helmPrimary)
                    if idea.due != nil {
                        Button("Clear") { send(due: nil) }.buttonStyle(.helm)
                    }
                    Spacer()
                }
                Spacer()
            }
            .padding(16)
            .background(Palette.bg)
            .navigationTitle(idea.due == nil ? "Set due" : "Change due")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { mode = .actions } }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(Palette.accent)
    }

    private func send(due: String?) {
        mode = .actions
        if due != idea.due { writer?.setDue(idea, to: due) }
    }

    // MARK: Edit

    private var editForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Title", text: $draftTitle)
                .inputBox()
                .onChange(of: draftTitle) { _, t in if t.count > 200 { draftTitle = String(t.prefix(200)) } }
            TextField("Notes", text: $draftNotes, axis: .vertical)
                .lineLimit(3 ... 8)
                .padding(.vertical, 10)
                .inputBox()
                .onChange(of: draftNotes) { _, t in if t.count > 4000 { draftNotes = String(t.prefix(4000)) } }
            if let titles = projectTitles {
                Picker("Project", selection: $draftProject) {
                    Text("No project").tag("")
                    ForEach(pickerTitles(titles), id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                .tint(Palette.ink)
            }
            HStack(spacing: 8) {
                Button("Cancel") { mode = .actions }.buttonStyle(.helm)
                Button(saving ? "Saving" : "Save") { Task { await save() } }
                    .buttonStyle(.helmPrimary)
                    .disabled(saving || IdeasStore.cleanTitle(draftTitle).isEmpty)
            }
        }
    }

    /// The idea's own project is offered even when it is not in the list.
    private func pickerTitles(_ titles: [String]) -> [String] {
        if let p = idea.project, !titles.contains(p) { return [p] + titles }
        return titles
    }

    private func save() async {
        guard let writer else { return }
        saving = true
        let project = projectTitles == nil ? idea.project : draftProject
        let ok = await writer.edit(idea, title: draftTitle, notes: draftNotes, project: project)
        saving = false
        if ok { mode = .actions }
    }
}

/// Buttons that wrap onto a second line on a narrow phone.
struct FlowRow: Layout {
    var spacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { y += row + spacing; x = 0; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}
