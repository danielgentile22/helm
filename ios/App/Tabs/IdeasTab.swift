import SwiftUI

struct IdeasTab: View {
    let store: IdeasStore

    var body: some View {
        NavigationStack {
            TabScreen(tab: .ideas, refresh: {
                await store.resource.refresh()
                await store.loadProjectsIfMissing()
            }) { _ in
                CaptureBox(store: store)
                FilterChips(store: store)
                LoadView(resource: store.resource) { answer in
                    list(answer)
                }
            }
            .poll(store.resource, on: .ideas)
            .task { await store.loadProjects() }
        }
    }

    @ViewBuilder private func list(_ answer: IdeasResponse) -> some View {
        if !answer.errors.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("These idea notes could not be read:")
                ForEach(answer.errors, id: \.self) { Text("• \($0)") }
            }
            .font(.helmSmall)
            .foregroundStyle(Palette.warn)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.warn.opacity(0.3), lineWidth: 1))
        }
        let pending = store.filter == .open ? store.pending : []
        let ideas = store.writer.apply(answer.ideas, filter: store.filter)
        ForEach(pending) { p in
            IdeaRow(idea: Idea(id: "pending-\(p.id)", title: p.title, created: HelmTime.localDate(Date()),
                               department: p.project == nil ? "Life" : "Projects", project: p.project, due: p.due),
                    pending: true)
        }
        if ideas.isEmpty, pending.isEmpty {
            EmptyLine(text: store.filter.emptySentence)
        }
        ForEach(ideas) { idea in
            IdeaRow(idea: idea, writer: store.writer, promoteProject: store.project(titled: idea.project),
                    projectTitles: store.projectTitles)
        }
    }
}

/// "Throw an idea in", with an optional project and due date (spec 3.1).
struct CaptureBox: View {
    let store: IdeasStore
    @State private var text = ""
    @State private var project = ""
    @State private var due: Date?
    @FocusState private var focused: Bool

    private var canAdd: Bool { !IdeasStore.cleanTitle(text).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Throw an idea in", text: $text)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { add() }
                    .inputBox(focused: focused)
                    .onChange(of: text) { _, t in if t.count > 200 { text = String(t.prefix(200)) } }
                Button("Add") { add() }
                    .buttonStyle(.helmPrimary)
                    .disabled(!canAdd)
            }
            if !store.projects.isEmpty {
                HStack(spacing: 8) {
                    Menu {
                        Picker("Project", selection: $project) {
                            Text("No project").tag("")
                            ForEach(store.projectTitles, id: \.self) { Text($0).tag($0) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(project.isEmpty ? "No project" : project).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
                        }
                        .font(.helmSmall)
                        .foregroundStyle(Palette.dim)
                        .frame(minHeight: 40)
                    }
                    .accessibilityLabel("Project")
                    .accessibilityValue(project.isEmpty ? "No project" : project)
                    Spacer(minLength: 0)
                    if let d = due {
                        DatePicker("Due", selection: Binding(get: { d }, set: { due = $0 }), displayedComponents: .date)
                            .labelsHidden()
                            .tint(Palette.accent)
                        Button("No due date") { due = nil }
                            .buttonStyle(.helmText)
                    } else {
                        Button("Due") { due = Date() }
                            .buttonStyle(.helmText)
                    }
                }
                .font(.helmSmall)
            }
            if let e = store.addError { Notice(text: e) }
        }
        .padding(.bottom, 4)
    }

    private func add() {
        guard canAdd else { return }
        let title = text
        let chosenProject = project.isEmpty ? nil : project
        let chosenDue = due.map { HelmTime.localDate($0) }
        text = ""
        Task {
            let ok = await store.add(title: title, project: chosenProject, due: chosenDue)
            if ok {
                due = nil
            } else {
                if text.isEmpty { text = title }
                focused = true
            }
        }
    }
}

struct FilterChips: View {
    let store: IdeasStore

    var body: some View {
        HStack(spacing: 6) {
            ForEach(IdeaFilter.allCases) { f in
                let on = store.filter == f
                Button {
                    store.select(f)
                } label: {
                    Text(f.title)
                        .font(.system(size: 12))
                        .foregroundStyle(on ? Palette.accent : Palette.dim)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(on ? Palette.accentWash : Palette.surface2, in: Capsule())
                        .overlay(Capsule().strokeBorder(on ? Palette.accentLine : Palette.line, lineWidth: 1))
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }
}
