import SwiftUI
import UserNotifications
import WidgetKit

/// A request to land on a Background card, made by a `helm://` link.
struct CardFocus: Equatable {
    var kind: CardKind
    var name: String
    var id = UUID()
    /// When the link arrived: only an error from a fetch started after this ends the wait.
    var at = Date()
}

struct ToastItem: Identifiable, Equatable {
    enum Action: Equatable {
        case none
        case undo
        case link(title: String, url: URL)
    }

    var id = UUID()
    var text: String
    var action: Action = .none
    var onUndo: (() -> Void)?

    static func == (a: ToastItem, b: ToastItem) -> Bool { a.id == b.id }
}

/// Where the app keeps its credentials and how it reaches helm. Tests swap in fakes.
struct AppDeps {
    var loadCredentials: () -> Result<Credentials?, KeychainError> = CredentialStore.load
    /// Nil once stored; otherwise the keychain's error.
    var saveCredentials: (Credentials) -> KeychainError? = { CredentialStore.save($0) }
    /// Nil once the item is gone (deleted, or never there); any other keychain error otherwise.
    var clearCredentials: () -> KeychainError? = CredentialStore.clear
    var reloadWidgets: () -> Void = { WidgetCenter.shared.reloadAllTimelines() }
    /// URL protocols put in front of the network by tests.
    var protocolClasses: [AnyClass] = []
}

/// The app's state: who is signed in, which tab shows, where a link wants to go.
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case starting
        case signedOut
        case signedIn
        /// A 401 arrived: the server is kept, the token must be pasted again.
        case tokenRejected(URL)
        /// The keychain answered with an error other than "not found" (locked since boot, an
        /// entitlement problem): the stored sign-in may be fine, so it can be retried. An item this
        /// build cannot decode is offered a new paste or a sign out instead.
        case credentialsUnreadable(KeychainError)
    }

    var phase: Phase = .starting
    var tab: HelmTab = .projects
    var projectPath: [String] = []
    private(set) var session: Session?
    /// A link that arrived while signed out, followed after sign-in.
    private(set) var pendingLink: HelmLink?
    var focus: CardFocus?
    var toast: ToastItem?
    var showSettings = false
    /// Sign out could not delete the keychain item: shown with a retry, still signed in.
    var signOutError: String?

    var badgeOnIcon: Bool {
        didSet { UserDefaults.standard.set(badgeOnIcon, forKey: "badgeOnIcon"); Task { await updateIconBadge() } }
    }

    private let deps: AppDeps
    /// Counts sessions. Each client's 401 callback carries the generation that made it, so a late
    /// 401 from an old client never rejects a newer sign-in.
    private var generation = 0
    /// Counts sign-in attempts. A newer attempt or a sign out makes an older one stale, and a
    /// stale attempt never saves, however late its health check succeeds.
    private var signInAttempt = 0

    init(deps: AppDeps = AppDeps()) {
        self.deps = deps
        badgeOnIcon = UserDefaults.standard.bool(forKey: "badgeOnIcon")
    }

    func start() {
        guard phase == .starting else { return }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-signout") { _ = deps.clearCredentials() }
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count, let t = HelmTab(rawValue: args[i + 1]) { tab = t }
        if let i = args.firstIndex(of: "-project"), i + 1 < args.count { projectPath = [args[i + 1]] }
        if debugSignIn() { return }
        #endif
        resume()
    }

    /// From the keychain error screen: read the keychain again.
    func retryCredentials() {
        guard case .credentialsUnreadable = phase else { return }
        resume()
    }

    /// From the undecodable item screen: paste new setup text, which overwrites the item.
    func replaceUnreadableCredentials() {
        guard case .credentialsUnreadable(let e) = phase, e.undecodable else { return }
        phase = .signedOut
    }

    /// Only "no item" means signed out; any other keychain error is shown and can be retried.
    private func resume() {
        switch deps.loadCredentials() {
        case .success(let creds?): begin(creds)
        case .success(nil): phase = .signedOut
        case .failure(let e): phase = .credentialsUnreadable(e)
        }
    }

    #if DEBUG
    /// A sign-in shortcut for the simulator: HELM_DEBUG_URL and HELM_DEBUG_TOKEN, passed with
    /// SIMCTL_CHILD_. Goes through the same check as a paste. Compiled out of Release.
    private func debugSignIn() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["HELM_DEBUG_URL"], case .success(let url) = SetupText.validateURL(raw, allowLoopbackHTTP: true) else { return false }
        let token = env["HELM_DEBUG_TOKEN"].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? "loopback"
        phase = .signedOut
        Task {
            if let error = await signIn(Credentials(baseURL: url, token: token)) {
                print("debug sign-in failed: \(error.signInMessage)")
            }
        }
        return true
    }
    #endif

    /// Checks the credentials with GET /api/health and keeps them only after a 200 that says
    /// `ok: true` and carries `reach`. Returns the error to show, or nil once signed in, or
    /// `.cancelled` when a sign out or a newer attempt came first.
    func signIn(_ credentials: Credentials) async -> HelmError? {
        signInAttempt += 1
        let attempt = signInAttempt
        let probe = HelmClient(credentials: credentials, protocolClasses: deps.protocolClasses)
        do {
            guard try await probe.health().confirmsSignIn else { return .unreadable }
        } catch {
            return HelmError.from(error)
        }
        guard attempt == signInAttempt else { return .cancelled }
        if let error = deps.saveCredentials(credentials) {
            return .http(status: 0, code: nil, detail: "The keychain would not store the token (error \(error.status)).")
        }
        // A first sign-in and a replaced token both land here: the widget reads the new pair now.
        deps.reloadWidgets()
        begin(credentials)
        return nil
    }

    private func begin(_ credentials: Credentials) {
        // A replaced token ends the old session: its queued writes are never sent.
        session?.client.invalidate()
        showSettings = false
        toast = nil
        generation += 1
        let mine = generation
        let client = HelmClient(credentials: credentials, onUnauthorized: { [weak self] in
            Task { @MainActor in self?.tokenWasRejected(generation: mine) }
        }, protocolClasses: deps.protocolClasses)
        session = Session(client: client, app: self)
        phase = .signedIn
        if let link = pendingLink {
            pendingLink = nil
            route(link)
        }
    }

    /// Finished only once the keychain item is gone; any other keychain error is shown with a
    /// retry and the app stays as it was.
    func signOut() {
        signInAttempt += 1
        if let error = deps.clearCredentials() {
            signOutError = error.message
            return
        }
        signOutError = nil
        deps.reloadWidgets()
        generation += 1
        session?.client.invalidate()
        session = nil
        pendingLink = nil
        focus = nil
        toast = nil
        showSettings = false
        projectPath = []
        tab = .projects
        phase = .signedOut
        Task { await updateIconBadge(total: 0) }
    }

    /// Any 401 on the current session: keep the server, ask for the new token.
    func tokenWasRejected() { tokenWasRejected(generation: generation) }

    /// Ignored unless the 401 came from a client of the session signed in now.
    private func tokenWasRejected(generation from: Int) {
        guard from == generation, case .signedIn = phase, let session else { return }
        let url = session.client.credentials.baseURL
        session.client.invalidate()
        self.session = nil
        showSettings = false
        phase = .tokenRejected(url)
    }

    var serverURL: URL? {
        if let session { return session.client.credentials.baseURL }
        if case .tokenRejected(let url) = phase { return url }
        return (try? deps.loadCredentials().get())?.baseURL
    }

    // MARK: Links

    func open(_ url: URL) {
        guard let link = HelmLink(url: url) else { return }
        guard phase == .signedIn else {
            pendingLink = link
            return
        }
        route(link)
    }

    func route(_ link: HelmLink) {
        showSettings = false
        switch link {
        case .tab(let t):
            if t == .projects { projectPath = [] }
            tab = t
        case .card(let kind, let name):
            tab = .background
            focus = CardFocus(kind: kind, name: name)
        case .copilot:
            break
        }
    }

    // MARK: Toast

    func show(_ item: ToastItem) {
        withAnimation(.easeOut(duration: 0.16)) { toast = item }
        let id = item.id
        Task {
            try? await Task.sleep(for: .seconds(6))
            if toast?.id == id { withAnimation(.easeIn(duration: 0.16)) { toast = nil } }
        }
    }

    func withdraw(_ id: UUID) {
        if toast?.id == id { withAnimation { toast = nil } }
    }

    // MARK: App icon badge

    func updateIconBadge(total: Int? = nil) async {
        let count = badgeOnIcon ? (total ?? session?.alerts.shown.total ?? 0) : 0
        let center = UNUserNotificationCenter.current()
        if badgeOnIcon {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.badge])
            }
        }
        try? await center.setBadgeCount(count)
    }
}

/// Everything that lives while signed in: the client and each tab's data.
@MainActor @Observable
final class Session {
    let client: HelmClient
    let projects: ProjectsStore
    let ideas: IdeasStore
    let background: BackgroundStore
    let devices: Resource<DevicesResponse>
    let alerts: AlertsStore

    init(client: HelmClient, app: AppModel) {
        self.client = client
        let alerts = AlertsStore(client: client, app: app)
        self.alerts = alerts
        projects = ProjectsStore(client: client)
        ideas = IdeasStore(client: client, app: app)
        background = BackgroundStore(client: client)
        devices = Resource(interval: { _ in 10 }) { try await client.devices() }
        // Every new answer on a tab refetches the alerts too (spec 4), once: a foreground return
        // already fetched them, so a fetch started in the last 2 s serves.
        let ping = { [weak alerts] in Task { await alerts?.resource.refresh(unlessStartedWithin: 2) }; return }
        projects.resource.onAnswer = ping
        ideas.onAnswer = ping
        background.resource.onAnswer = ping
        devices.onAnswer = ping
    }

    func updatedAt(for tab: HelmTab) -> Date? {
        switch tab {
        case .projects: projects.resource.updatedAt
        case .ideas: ideas.resource.updatedAt
        case .background: background.resource.updatedAt
        case .devices: devices.updatedAt
        }
    }
}

/// GET /api/alerts, app wide, plus dismiss with an optimistic hide.
@MainActor @Observable
final class AlertsStore {
    let resource: Resource<AlertsResponse>
    private(set) var hidden: Set<String> = []
    var dismissError: [HelmTab: String] = [:]
    private let client: HelmClient
    private weak var app: AppModel?

    init(client: HelmClient, app: AppModel) {
        self.client = client
        self.app = app
        resource = Resource { try await client.alerts() }
        resource.onAnswer = { [weak app] in Task { await app?.updateIconBadge() } }
    }

    /// The answer with local dismissals already taken out, counts recomputed.
    var shown: AlertsResponse { (resource.value ?? AlertsResponse()).hiding(hidden) }

    func alerts(for tab: HelmTab) -> [HelmAlert] { shown.alerts.filter { $0.tab == tab.rawValue } }

    func dismiss(_ alert: HelmAlert, on tab: HelmTab) async {
        hidden.insert(alert.key)
        dismissError[tab] = nil
        do {
            _ = try await client.dismissAlert(alert.key)
            await resource.refresh()
        } catch {
            dismissError[tab] = HelmError.from(error).message
        }
        hidden.remove(alert.key)
    }
}
