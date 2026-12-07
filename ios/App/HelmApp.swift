import SwiftUI

@main
struct HelmApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .onAppear { app.start() }
                // Cold launch, running and signed out all arrive here; signed out, the link waits.
                .onOpenURL { url in
                    // The Money widget's tap: forward to Copilot, signed in or not.
                    if HelmLink(url: url) == .copilot {
                        UIApplication.shared.open(HelmLink.copilotApp, options: [.universalLinksOnly: true]) { opened in
                            if !opened { UIApplication.shared.open(HelmLink.copilotAppStore) }
                        }
                    } else {
                        app.open(url)
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            switch app.phase {
            case .starting:
                Color.clear
            case .signedOut:
                SignInView(mode: .first)
            case .tokenRejected(let url):
                SignInView(mode: .rejected(url))
            case .credentialsUnreadable(let error):
                KeychainErrorView(error: error)
            case .signedIn:
                if let session = app.session {
                    // A new session is a new tree, so no pushed view keeps the old client.
                    MainTabs(session: session)
                        .id(ObjectIdentifier(session))
                }
            }
        }
        .tint(Palette.accent)
        .modifier(SignOutErrorAlert(shown: !app.showSettings))
        // Here, outside the per session tree, so a replaced token cannot strand the sheet's state.
        .sheet(isPresented: Bindable(app).showSettings) {
            SettingsSheet()
        }
    }
}

/// The keychain failed with something other than "not found": not signed out, so no sign-in
/// screen. A read error offers a retry; an item this build cannot decode offers a new paste or a
/// sign out.
struct KeychainErrorView: View {
    let error: KeychainError
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cannot read the sign-in").font(.helmTitle).foregroundStyle(Palette.ink)
            Text(error.message).font(.helmBody).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            if error.undecodable {
                Button("Paste new setup text") { app.replaceUnreadableCredentials() }
                    .buttonStyle(.helmPrimary)
                Button("Sign out") { app.signOut() }
                    .buttonStyle(.helmText)
            } else {
                Button("Try again") { app.retryCredentials() }
                    .buttonStyle(.helmPrimary)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: 520, maxHeight: .infinity)
    }
}

/// Sign out could not delete the keychain item: say why, and offer to try again. Shown by the
/// root, or by the settings sheet while it is up.
struct SignOutErrorAlert: ViewModifier {
    var shown: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.alert("Could not sign out", isPresented: Binding(
            get: { shown && app.signOutError != nil },
            set: { if !$0 { app.signOutError = nil } }
        )) {
            // After the alert has closed, so a new error can show it again.
            Button("Try again") { Task { @MainActor in app.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(app.signOutError ?? "")
        }
    }
}

struct MainTabs: View {
    let session: Session
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        let shown = session.alerts.shown
        TabView(selection: $app.tab) {
            Tab(HelmTab.projects.title, systemImage: HelmTab.projects.systemImage, value: HelmTab.projects) {
                ProjectsTab(store: session.projects)
            }
            .badge(shown.count(for: .projects))
            Tab(HelmTab.ideas.title, systemImage: HelmTab.ideas.systemImage, value: HelmTab.ideas) {
                IdeasTab(store: session.ideas)
            }
            .badge(shown.count(for: .ideas))
            Tab(HelmTab.background.title, systemImage: HelmTab.background.systemImage, value: HelmTab.background) {
                BackgroundTab(store: session.background)
            }
            .badge(shown.count(for: .background))
            Tab(HelmTab.devices.title, systemImage: HelmTab.devices.systemImage, value: HelmTab.devices) {
                DevicesTab(resource: session.devices)
            }
            .badge(shown.count(for: .devices))
        }
        .poll(session.alerts.resource)
    }
}

/// Scrolls a tab's screen to a view by its `.id`, or to the top.
struct TabScroller {
    var scroll: (String) -> Void
    var top: () -> Void
    func to(_ id: String) { scroll(id) }
    func toTop() { top() }
}

/// One tab's screen: the header, the tab's alerts, then its content (spec 1.2).
struct TabScreen<Content: View>: View {
    let tab: HelmTab
    var refresh: () async -> Void
    @ViewBuilder var content: (TabScroller) -> Content
    @Environment(AppModel.self) private var app
    @State private var position = ScrollPosition(idType: String.self)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                AlertList(tab: tab)
                // By edge, not by id: only views inside a .scrollTargetLayout() can be scrolled to
                // by id, and the top of the screen is outside Background's.
                content(TabScroller(
                    scroll: { id in withAnimation(.easeInOut(duration: 0.3)) { position.scrollTo(id: id, anchor: .top) } },
                    top: { withAnimation(.easeInOut(duration: 0.3)) { position.scrollTo(edge: .top) } }
                ))
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .scrollPosition($position)
        .refreshable { await refresh() }
        .font(.helmBody)
        .foregroundStyle(Palette.ink)
        .background(Palette.bg)
        .safeAreaInset(edge: .top, spacing: 0) { Header(tab: tab) }
        .overlay(alignment: .bottom) { ToastView() }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct Header: View {
    let tab: HelmTab
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 8) {
            Text(tab.title)
                .font(.helmTitle)
                .tracking(-0.2)
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let at = app.session?.updatedAt(for: tab) {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    Text("updated \(HelmTime.age(of: at, now: ctx.date))")
                        .font(.helmSmall)
                        .foregroundStyle(Palette.faint)
                }
            }
            Badge(count: app.session?.alerts.shown.total ?? 0)
            Button {
                app.showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.dim)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Settings")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.top, 4)
        .background(Palette.bg)
    }
}

/// The tab's open alerts, at the top of every tab (spec 1.4).
struct AlertList: View {
    let tab: HelmTab
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let store = app.session?.alerts {
            let alerts = store.alerts(for: tab)
            if !alerts.isEmpty || store.dismissError[tab] != nil {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(alerts) { alert in
                        row(alert, store: store)
                    }
                    if let error = store.dismissError[tab] { Notice(text: error) }
                }
                .padding(.bottom, 4)
            }
        }
    }

    private func row(_ alert: HelmAlert, store: AlertsStore) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Dot(tone: .bad, label: "alert").padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title).font(.system(size: 14, weight: .semibold))
                if let opened = alert.opened {
                    Text("opened \(HelmTime.age(opened))").font(.helmSmall).foregroundStyle(Palette.faint)
                }
                switch alert.sessionLine {
                case .link(let url):
                    Button("Claude is on it") { openURL(url) }
                        .font(.helmSmall)
                        .foregroundStyle(Palette.accent)
                case .headless(let path):
                    Text("Claude ran headless, notes in \(path)").font(.helmSmall).foregroundStyle(Palette.faint)
                case .inT3:
                    Text("Claude is on it in T3").font(.helmSmall).foregroundStyle(Palette.faint)
                case nil:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss") { Task { await store.dismiss(alert, on: tab) } }
                .buttonStyle(.helm)
        }
        .card(border: Palette.alertBorder)
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let toast = app.toast {
            HStack(spacing: 8) {
                Text(toast.text)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.bg)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                switch toast.action {
                case .none:
                    EmptyView()
                case .undo:
                    Button("Undo") {
                        toast.onUndo?()
                        app.withdraw(toast.id)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.accentLine)
                    .frame(minHeight: 40)
                    .padding(.horizontal, 12)
                case .link(let title, let url):
                    Button(title) { openURL(url) }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.accentLine)
                        .frame(minHeight: 40)
                        .padding(.horizontal, 12)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .frame(maxWidth: 360)
            .background(Palette.ink, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
        }
    }
}
