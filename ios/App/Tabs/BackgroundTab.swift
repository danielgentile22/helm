import SwiftUI

struct BackgroundTab: View {
    let store: BackgroundStore
    @Environment(AppModel.self) private var app
    @State private var highlighted: String?
    /// The delayed scroll of the last link, cancelled when another link arrives.
    @State private var scrolling: Task<Void, Never>?

    static func cardID(_ kind: CardKind, _ name: String) -> String { "\(kind.rawValue):\(name)" }

    var body: some View {
        NavigationStack {
            TabScreen(tab: .background, refresh: { await store.resource.refresh() }) { proxy in
                LoadView(resource: store.resource) { answer in
                    list(answer)
                }
                .onAppear { land(proxy) }
                .onChange(of: app.focus) { _, _ in land(proxy) }
                // Every finished fetch, even one whose rows did not change: a link waiting on a
                // refresh must hear that it came back.
                .onChange(of: store.resource.valueStartedAt) { _, _ in land(proxy) }
                .onChange(of: store.resource.errorStartedAt) { _, _ in land(proxy) }
            }
            .poll(store.resource, on: .background)
        }
    }

    /// Follows a `helm://routine|service/<name>` link (`BackgroundStore.follow`): scroll to the
    /// card and highlight it briefly, or scroll to the top. A newer link cancels the older one's
    /// delayed scroll.
    private func land(_ proxy: TabScroller) {
        guard let target = store.follow(app) else { return }
        scrolling?.cancel()
        highlighted = nil
        guard case .card(let kind, let name) = target else {
            proxy.toTop()
            return
        }
        let id = Self.cardID(kind, name)
        scrolling = Task { @MainActor in
            // Let a fresh list lay out before scrolling into it.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            proxy.to(id)
            highlighted = id
            // Once more after a fresh list (a cold launch) has settled its layout.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            proxy.to(id)
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            if highlighted == id { withAnimation(.easeOut(duration: 0.6)) { highlighted = nil } }
        }
    }

    private enum Row: Identifiable {
        case header(String, first: Bool)
        case routine(Routine)
        case service(Service)

        var id: String {
            switch self {
            case .header(let t, _): "header:\(t)"
            case .routine(let r): BackgroundTab.cardID(.routine, r.name)
            case .service(let s): BackgroundTab.cardID(.service, s.name)
            }
        }
    }

    /// One flat list, so every card is a direct child of the scroll target layout and a link
    /// can scroll to it by id.
    private func rows(_ answer: BackgroundResponse) -> [Row] {
        var out: [Row] = []
        for (i, group) in answer.groups.enumerated() {
            out.append(.header(group.title, first: i == 0))
            out += group.routines.map(Row.routine) + group.services.map(Row.service)
        }
        return out
    }

    @ViewBuilder private func list(_ answer: BackgroundResponse) -> some View {
        if answer.routines.isEmpty, answer.services.isEmpty {
            EmptyLine(text: "No routines or services are set up.")
        }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows(answer)) { row in
                switch row {
                case .header(let title, let first):
                    SectionHeader(title: title, first: first)
                case .routine(let r):
                    RoutineCard(routine: r, store: store, highlighted: highlighted == row.id)
                case .service(let s):
                    ServiceCard(service: s, store: store, highlighted: highlighted == row.id)
                }
            }
        }
        .scrollTargetLayout()
    }
}

struct HighlightCard: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        content
            .card(border: on ? Palette.accent : Palette.line, fill: on ? Palette.accentWash : Palette.surface)
            .animation(.easeOut(duration: 0.3), value: on)
    }
}

struct RoutineCard: View {
    let routine: Routine
    let store: BackgroundStore
    var highlighted = false
    @State private var confirmPause = false

    private var logOpen: Bool { store.logOpen[key] ?? (routine.resultKind == .fail) }
    private var key: String { BackgroundTab.cardID(.routine, routine.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                dot
                Text(routine.name).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Pill(text: "routine")
                if routine.resultKind == .paused {
                    Pill(text: "paused")
                } else if let text = routine.resultText {
                    Pill(text: text, tone: routine.resultKind == .fail ? .bad : .plain)
                }
            }
            if let does = routine.does {
                Text(does).foregroundStyle(Palette.ink).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
            }
            Facts(rows: facts).padding(.top, 8)
            bottomBar.padding(.top, 8)
            if logOpen, !routine.logTail.isEmpty {
                LogTail(lines: routine.logTail, updated: routine.logUpdated)
            }
            if let error = store.errors[routine.name] { Notice(text: error).padding(.top, 4) }
        }
        .modifier(HighlightCard(on: highlighted))
        .confirmationDialog("Pause \(routine.name) until you resume it?", isPresented: $confirmPause, titleVisibility: .visible) {
            Button("Pause") { Task { await store.act(routine, .pause) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var dot: some View {
        switch routine.resultKind {
        case .pass: Dot(tone: .ok, label: "last run passed")
        case .fail: Dot(tone: .bad, label: "last run failed")
        case .paused: Dot(tone: .off, label: "paused")
        case .unknown: Dot(tone: .off, hollow: true, label: "no run recorded")
        }
    }

    private var facts: [(String, String?)] {
        let r = routine
        let schedule: String = r.isPaused ? "\(r.schedule) · paused"
            : r.nextRun.map { "\(r.schedule) · next \(HelmTime.age($0))" } ?? "\(r.schedule) · no next run"
        var lastRun = r.lastRun.map { HelmTime.age($0) } ?? "never run"
        if let f = r.failures { lastRun += " · \(f) failure\(f == 1 ? "" : "s")" }
        let model = r.model.map { m in r.effort.map { "\(m), \($0) effort" } ?? m } ?? "none, plain code"
        return [
            ("Schedule", schedule),
            ("Last run", lastRun),
            ("Last success", r.lastSuccess.map { HelmTime.age($0) } ?? "none recorded yet"),
            ("Model", model),
            ("Writes", r.writes),
            ("Runs", r.command),
            ("launchd", launchd(label: r.label, loaded: r.loaded, pid: r.pid, lastExit: r.lastExit)),
            ("Why", r.why),
        ]
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if let action = store.pending[routine.name] {
                Button(action.pendingTitle) {}.buttonStyle(.helm).disabled(true)
            } else if routine.isPaused {
                Button("Resume") { Task { await store.act(routine, .resume) } }.buttonStyle(.helmPrimary)
            } else {
                Button(routine.running ? "Running" : "Run now") { Task { await store.act(routine, .run) } }
                    .buttonStyle(.helm)
                    .disabled(routine.running)
                Button("Pause") { confirmPause = true }
                    .buttonStyle(.helm)
                    .disabled(routine.running)
            }
            Spacer(minLength: 0)
            LogToggle(store: store, key: key, hasLog: !routine.logTail.isEmpty, open: logOpen)
        }
    }
}

struct ServiceCard: View {
    let service: Service
    let store: BackgroundStore
    var highlighted = false

    private var key: String { BackgroundTab.cardID(.service, service.name) }
    private var logOpen: Bool { store.logOpen[key] ?? false }

    private var state: (Tone, String) {
        if service.running { return (.ok, "running") }
        if service.loaded { return (.warn, "loaded but not running") }
        return (.off, "not loaded")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Dot(tone: state.0, label: state.1)
                Text(service.name).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Pill(text: "service")
                if let exit = service.lastExit, exit != 0 { Pill(text: "last exit \(exit)", tone: .warn) }
            }
            if let does = service.does {
                Text(does).foregroundStyle(Palette.ink).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
            }
            Facts(rows: [
                ("State", state.1),
                ("Lifecycle", service.listed ? "starts at login, restarted if it exits"
                    : "installed outside helm, so models.json does not describe it"),
                ("Writes", service.writes),
                ("Runs", service.command),
                ("launchd", launchd(label: service.label, loaded: service.loaded, pid: service.pid, lastExit: service.lastExit)),
                ("Why", service.why),
            ])
            .padding(.top, 8)
            HStack {
                Spacer()
                LogToggle(store: store, key: key, hasLog: !service.logTail.isEmpty, open: logOpen)
            }
            .padding(.top, 8)
            if logOpen, !service.logTail.isEmpty {
                LogTail(lines: service.logTail, updated: service.logUpdated)
            }
        }
        .modifier(HighlightCard(on: highlighted))
    }
}

private func launchd(label: String, loaded: Bool, pid: Int?, lastExit: Int?) -> String {
    var s = loaded ? label : "\(label), not loaded"
    if let pid { s += " · process \(pid)" }
    if let lastExit { s += " · last exit \(lastExit)" }
    return s
}

struct LogToggle: View {
    let store: BackgroundStore
    let key: String
    let hasLog: Bool
    let open: Bool

    var body: some View {
        if hasLog {
            Button(open ? "Hide log" : "Show log") { store.logOpen[key] = !open }
                .buttonStyle(.helmText)
        } else {
            Text("No log yet").font(.helmSmall).foregroundStyle(Palette.faint)
        }
    }
}

/// The last lines of a job's log, scrolled to the bottom on show and on each update.
struct LogTail: View {
    let lines: [String]
    let updated: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(lines.joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 10)
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line, lineWidth: 1))
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: lines) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let updated {
                Text("log updated \(HelmTime.age(updated))").font(.helmSmall).foregroundStyle(Palette.faint)
            }
        }
        .padding(.top, 8)
    }
}
