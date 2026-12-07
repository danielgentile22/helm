import SwiftUI

/// One polled read (spec 4): fetch on appear, again on a cadence and on return to the
/// foreground; fetches never overlap, and a refresh keeps what is on screen.
@MainActor @Observable
final class Resource<Value> {
    private(set) var value: Value?
    private(set) var error: HelmError?
    private(set) var updatedAt: Date?
    private(set) var showSkeleton = false
    private(set) var lastAttempt: Date?
    /// When the fetch that produced `error` started, so a waiting link can tell an old error from
    /// one that came after it.
    private(set) var errorStartedAt: Date?
    /// When the fetch that produced `value` started, so a waiting link can tell a cached list from
    /// one fetched after it arrived.
    private(set) var valueStartedAt: Date?

    /// Seconds until the next poll, given what is on screen.
    let interval: (Value?) -> TimeInterval
    /// Called after every fresh answer (the shell refetches alerts then).
    var onAnswer: (() -> Void)?

    private let fetch: () async throws -> Value
    /// Bumped by `stop()`, so an answer still on its way after leaving is dropped.
    @ObservationIgnored private var generation = 0
    /// The fetch on its way, and the one queued behind it.
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var queued: Task<Void, Never>?
    @ObservationIgnored private var fetchCount = 0

    init(interval: @escaping (Value?) -> TimeInterval = { _ in 60 }, fetch: @escaping () async throws -> Value) {
        self.interval = interval
        self.fetch = fetch
    }

    var isDue: Bool { untilDue <= 0 }

    /// Seconds until the next poll is due; zero when it is due now.
    var untilDue: TimeInterval {
        guard let lastAttempt else { return 0 }
        return max(0, interval(value) - Date().timeIntervalSince(lastAttempt))
    }

    /// Fetch now. Data already on screen stays visible while it runs. Calls coalesce and never
    /// drop an answer someone waits for: with a fetch on its way, this waits for one more that
    /// starts after it, shared by every call made meanwhile. So a caller that wrote something
    /// always gets an answer fetched after its write.
    func refresh() async {
        if let queued {
            await queued.value
            return
        }
        if let running {
            let next = Task { @MainActor [weak self] in
                await running.value
                // stop() cancels a queued fetch before it starts.
                guard !Task.isCancelled else { return }
                await self?.start().value
            }
            queued = next
            await next.value
            return
        }
        await start().value
    }

    /// A fetch, unless one started in the last `seconds` (it is awaited instead).
    func refresh(unlessStartedWithin seconds: TimeInterval) async {
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < seconds {
            if let pending = queued ?? running { await pending.value }
            return
        }
        await refresh()
    }

    private func start() -> Task<Void, Never> {
        queued = nil
        fetchCount += 1
        let id = fetchCount
        let task = Task { @MainActor [weak self] in
            await self?.fetchOnce()
            if let self, self.fetchCount == id { self.running = nil }
        }
        running = task
        return task
    }

    private func fetchOnce() async {
        let mine = generation
        let started = Date()
        lastAttempt = started
        if value == nil, error == nil, !showSkeleton {
            // Nothing for the first 150 ms, so a fast answer never flashes a skeleton.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, self.generation == mine, self.running != nil, self.value == nil, self.error == nil else { return }
                self.showSkeleton = true
            }
        }
        do {
            let v = try await fetch()
            guard mine == generation else { return }
            value = v
            valueStartedAt = started
            error = nil
            updatedAt = Date()
            showSkeleton = false
            onAnswer?()
        } catch {
            guard mine == generation else { return }
            let e = HelmError.from(error)
            if e == .cancelled {
                // Nothing was learned: a first load that was cancelled is not "fetched recently".
                if value == nil {
                    lastAttempt = nil
                    showSkeleton = false
                }
                return
            }
            self.error = e
            errorStartedAt = started
            showSkeleton = false
        }
    }

    /// From the error state: back to the skeleton, then fetch.
    func retry() async {
        error = nil
        value = nil
        showSkeleton = true
        await refresh()
    }

    /// Leaving the screen cancels the fetch on its way and the one queued, and drops any answer
    /// still coming. Coming back fetches again at once, even within 2 s.
    func stop() {
        generation += 1
        running?.cancel()
        queued?.cancel()
        running = nil
        queued = nil
        lastAttempt = nil
        showSkeleton = false
    }

    /// Replace what is shown without a fetch (after a write answered with the fresh record).
    func set(_ v: Value) {
        value = v
        updatedAt = Date()
    }
}

/// Polls a resource only while it can be seen: its view is on screen, its tab (if any) is the one
/// shown, and the scene is active. Becoming visible fetches at once (unless a fetch started in the
/// last 2 s); after that it sleeps until the next poll is due, never waking in the background.
struct PollModifier<Value>: ViewModifier {
    let resource: Resource<Value>
    /// The tab this view belongs to; nil for the app wide alerts.
    let tab: HelmTab?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app
    @State private var onScreen = false
    @State private var wasRunning = false

    private var running: Bool { onScreen && scenePhase == .active && (tab == nil || app.tab == tab) }

    /// A new answer restarts the wait too, since it can change the interval (Projects polls every
    /// 2 s while the server rereads its sources).
    private struct Key: Equatable {
        var resource: ObjectIdentifier
        var running: Bool
        var answer: Date?
    }

    func body(content: Content) -> some View {
        content
            .onAppear { onScreen = true }
            .onDisappear {
                onScreen = false
                wasRunning = false
                resource.stop()
            }
            .task(id: Key(resource: ObjectIdentifier(resource), running: running, answer: resource.updatedAt)) {
                guard running else {
                    wasRunning = false
                    return
                }
                if !wasRunning {
                    wasRunning = true
                    await resource.refresh(unlessStartedWithin: 2)
                }
                while !Task.isCancelled {
                    if resource.isDue { await resource.refresh() }
                    try? await Task.sleep(for: .seconds(max(0.5, resource.untilDue)))
                }
            }
    }
}

extension View {
    /// `tab` is the tab the view sits on; nil polls whenever the scene is active.
    func poll<V>(_ resource: Resource<V>, on tab: HelmTab? = nil) -> some View {
        modifier(PollModifier(resource: resource, tab: tab))
    }
}
