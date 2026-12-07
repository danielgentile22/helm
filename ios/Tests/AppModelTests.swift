import XCTest
@testable import Helm

/// AppModel's phases and link routing, with a fake keychain and a stubbed network.
@MainActor
final class AppModelTests: XCTestCase {
    private let first = Credentials(baseURL: URL(string: "https://studio.tailnet.example:8643")!, token: "fictional-token-one")
    private let second = Credentials(baseURL: URL(string: "https://studio.tailnet.example:8643")!, token: "fictional-token-two")

    private var stored: Result<Credentials?, KeychainError> = .success(nil)
    private var saved: [Credentials] = []
    private var clears = 0
    private var reloads = 0
    private var deleteError: KeychainError?

    override func setUp() async throws {
        stored = .success(nil)
        saved = []
        clears = 0
        reloads = 0
        deleteError = nil
        let health = try Fixture.data("health.json")
        // Health answers; every other read says the token is wrong.
        StubProtocol.reset { r in r.url?.path == "/api/health" ? (200, health) : (401, StubProtocol.unauthorized) }
    }

    private func makeApp() -> AppModel {
        AppModel(deps: AppDeps(
            loadCredentials: { [unowned self] in stored },
            saveCredentials: { [unowned self] c in
                saved.append(c)
                stored = .success(c)
                return nil
            },
            clearCredentials: { [unowned self] in
                clears += 1
                if let deleteError { return deleteError }
                stored = .success(nil)
                return nil
            },
            reloadWidgets: { [unowned self] in reloads += 1 },
            protocolClasses: [StubProtocol.self]
        ))
    }

    func testALinkOpenedBeforeStartIsFollowed() {
        stored = .success(first)
        let app = makeApp()
        app.open(URL(string: "helm://routine/backup")!)
        XCTAssertEqual(app.phase, .starting)
        XCTAssertEqual(app.pendingLink, .card(.routine, name: "backup"))
        app.start()
        XCTAssertEqual(app.phase, .signedIn)
        XCTAssertEqual(app.tab, .background)
        XCTAssertEqual(app.focus?.kind, .routine)
        XCTAssertEqual(app.focus?.name, "backup")
        XCTAssertNil(app.pendingLink)
    }

    func testASignedOutLinkIsFollowedAfterSignIn() async {
        let app = makeApp()
        app.start()
        XCTAssertEqual(app.phase, .signedOut)
        app.open(URL(string: "helm://service/dashboard")!)
        XCTAssertEqual(app.pendingLink, .card(.service, name: "dashboard"))
        XCTAssertEqual(app.tab, .projects)

        let error = await app.signIn(first)
        XCTAssertNil(error)
        XCTAssertEqual(app.phase, .signedIn)
        XCTAssertEqual(saved, [first])
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(app.tab, .background)
        XCTAssertEqual(app.focus?.name, "dashboard")
        XCTAssertNil(app.pendingLink)
    }

    func testSignInRefusesAHealthWithoutOkAndReach() async {
        StubProtocol.reset { _ in (200, Data(#"{"now": "2026-12-07T17:00:00Z"}"#.utf8)) }
        let app = makeApp()
        app.start()
        let error = await app.signIn(first)
        XCTAssertEqual(error, .unreadable)
        XCTAssertEqual(app.phase, .signedOut)
        XCTAssertTrue(saved.isEmpty)
    }

    func testARejectedTokenKeepsTheServer() async throws {
        stored = .success(first)
        let app = makeApp()
        app.start()
        let client = try XCTUnwrap(app.session?.client)
        _ = try? await client.alerts()
        try await waitFor { app.phase == .tokenRejected(self.first.baseURL) }
        XCTAssertNil(app.session)
        XCTAssertEqual(app.serverURL, first.baseURL)
        XCTAssertEqual(clears, 0, "a rejected token keeps the stored server")
    }

    func testSignOut() {
        stored = .success(first)
        let app = makeApp()
        app.start()
        app.tab = .devices
        app.signOut()
        XCTAssertEqual(app.phase, .signedOut)
        XCTAssertNil(app.session)
        XCTAssertEqual(app.tab, .projects)
        XCTAssertEqual(clears, 1)
        XCTAssertEqual(reloads, 1)
        XCTAssertNil(app.serverURL)
    }

    func testALate401FromAnOldSessionIsIgnored() async throws {
        stored = .success(first)
        let app = makeApp()
        app.start()
        let old = try XCTUnwrap(app.session?.client)

        let error = await app.signIn(second)
        XCTAssertNil(error)
        let current = try XCTUnwrap(app.session?.client)
        XCTAssertFalse(current === old)

        _ = try? await old.alerts()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(app.phase, .signedIn)
        XCTAssertTrue(app.session?.client === current)

        // The current session's own 401 still counts.
        _ = try? await current.alerts()
        try await waitFor { app.phase == .tokenRejected(self.second.baseURL) }
    }

    func testAnUnreadableKeychainIsNotSignedOut() {
        stored = .failure(KeychainError(status: errSecInteractionNotAllowed))
        let app = makeApp()
        app.start()
        guard case .credentialsUnreadable(let error) = app.phase else { return XCTFail("\(app.phase)") }
        XCTAssertTrue(error.message.contains("unlocked"), error.message)
        XCTAssertFalse(error.undecodable)
        app.open(URL(string: "helm://ideas")!)
        XCTAssertEqual(app.pendingLink, .tab(.ideas))

        stored = .success(first)
        app.retryCredentials()
        XCTAssertEqual(app.phase, .signedIn)
        XCTAssertEqual(app.tab, .ideas)
    }

    func testAnUndecodableItemOffersAPasteOrASignOut() async {
        stored = .failure(.undecodableItem)
        let app = makeApp()
        app.start()
        XCTAssertEqual(app.phase, .credentialsUnreadable(.undecodableItem))
        app.replaceUnreadableCredentials()
        XCTAssertEqual(app.phase, .signedOut, "the paste screen")
        let error = await app.signIn(first)
        XCTAssertNil(error)
        XCTAssertEqual(saved, [first])

        stored = .failure(.undecodableItem)
        let other = makeApp()
        other.start()
        other.signOut()
        XCTAssertEqual(other.phase, .signedOut)
    }

    func testALateHealthCheckCannotSignBackInAfterSignOut() async throws {
        StubProtocol.delay = 0.3
        let app = makeApp()
        app.start()
        let attempt = Task { await app.signIn(first) }
        try await Task.sleep(for: .milliseconds(50))
        app.signOut()
        let error = await attempt.value
        XCTAssertEqual(error, .cancelled)
        XCTAssertEqual(app.phase, .signedOut)
        XCTAssertTrue(saved.isEmpty, "a stale attempt never saves")
        XCTAssertNil(app.session)
    }

    func testANewerSignInMakesTheOlderOneStale() async throws {
        StubProtocol.delay = 0.2
        let app = makeApp()
        app.start()
        let older = Task { await app.signIn(first) }
        try await Task.sleep(for: .milliseconds(50))
        let newer = await app.signIn(second)
        let olderError = await older.value
        XCTAssertNil(newer)
        XCTAssertEqual(olderError, .cancelled)
        XCTAssertEqual(saved, [second])
    }

    func testAFailedDeleteDoesNotSignOut() {
        stored = .success(first)
        let app = makeApp()
        app.start()
        deleteError = KeychainError(status: errSecInteractionNotAllowed)
        app.signOut()
        XCTAssertEqual(app.phase, .signedIn)
        XCTAssertNotNil(app.session)
        XCTAssertNotNil(app.signOutError)
        XCTAssertEqual(reloads, 0)

        deleteError = nil
        app.signOut()
        XCTAssertEqual(app.phase, .signedOut)
        XCTAssertNil(app.signOutError)
        XCTAssertEqual(clears, 2)
    }

    func testSignOutForgetsAPendingLink() {
        let app = makeApp()
        app.start()
        app.open(URL(string: "helm://routine/backup")!)
        XCTAssertNotNil(app.pendingLink)
        app.signOut()
        XCTAssertNil(app.pendingLink)
    }

    func testASignInClosesSettings() async {
        stored = .success(first)
        let app = makeApp()
        app.start()
        app.showSettings = true
        let error = await app.signIn(second)
        XCTAssertNil(error)
        XCTAssertFalse(app.showSettings)
    }

    func testWritesQueuedBehindAnotherAreNeverSentOnceTheSessionEnds() async throws {
        stored = .success(first)
        let app = makeApp()
        app.start()
        let writer = try XCTUnwrap(app.session?.ideas.writer)
        StubProtocol.reset { _ in (200, Data("{}".utf8)) }
        StubProtocol.delay = 0.4
        let idea = Idea(id: "2026-12-07-pack-the-lisbon-adapters", title: "Pack the Lisbon adapters", created: "2026-12-07")
        writer.setStatus(idea, to: "done", offerUndo: false)
        writer.setDue(idea, to: "2026-12-20")
        writer.setStatus(idea, to: "open", offerUndo: false)
        let posts = { StubProtocol.seen.filter { $0.httpMethod == "POST" } }
        try await waitFor { posts().count == 1 }
        app.signOut()
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(posts().count, 1, "the queued writes were sent after the session ended")
        XCTAssertEqual(posts().first?.url?.path, "/api/ideas/2026-12-07-pack-the-lisbon-adapters/status")
    }

    // MARK: Background links through the store

    func testALinkMissingFromTheCachedListWaitsForOneIdenticalRefresh() async throws {
        stored = .success(first)
        let app = makeApp()
        app.start()
        let background = try XCTUnwrap(app.session?.background)
        let list = try Fixture.data("background.json")
        StubProtocol.reset { r in r.url?.path == "/api/background" ? (200, list) : (404, Data()) }
        let gets = { StubProtocol.seen.filter { $0.url?.path == "/api/background" }.count }

        await background.resource.refresh()
        let cached = try XCTUnwrap(background.resource.value)
        try await Task.sleep(for: .milliseconds(20))

        // An unknown name: one refresh, identical rows, then the top.
        var started = background.resource.valueStartedAt
        app.open(URL(string: "helm://routine/lisbon-sync")!)
        XCTAssertEqual(app.tab, .background)
        for _ in 0 ..< 3 { XCTAssertNil(background.follow(app), "waits for a refresh") }
        try await waitFor { background.resource.valueStartedAt != started }
        XCTAssertEqual(background.resource.value, cached, "the refresh brought back the same rows")
        XCTAssertEqual(gets(), 2, "one refresh per link, however often it is followed")
        XCTAssertEqual(background.follow(app), .top)
        XCTAssertNil(app.focus)
        XCTAssertNil(background.follow(app), "used up")

        // The wrong kind: one refresh, identical rows, then the other list's card.
        try await Task.sleep(for: .milliseconds(20))
        started = background.resource.valueStartedAt
        app.open(URL(string: "helm://routine/dashboard")!)
        XCTAssertNil(background.follow(app))
        XCTAssertNil(background.follow(app))
        try await waitFor { background.resource.valueStartedAt != started }
        XCTAssertEqual(background.resource.value, cached)
        XCTAssertEqual(gets(), 3)
        XCTAssertEqual(background.follow(app), .card(.service, "dashboard"))
        XCTAssertNil(app.focus)

        // A name the cached list has lands at once, with no refresh.
        app.open(URL(string: "helm://routine/backup")!)
        XCTAssertEqual(background.follow(app), .card(.routine, "backup"))
        XCTAssertEqual(gets(), 3)
    }

    func testSignOutClearsTheFocusAndToastAndASignInClearsTheToast() async {
        stored = .success(first)
        let app = makeApp()
        app.start()
        app.open(URL(string: "helm://routine/backup")!)
        app.toast = ToastItem(text: "Marked done")
        let error = await app.signIn(second)
        XCTAssertNil(error)
        XCTAssertNil(app.toast)
        app.toast = ToastItem(text: "Marked done")
        app.open(URL(string: "helm://routine/backup")!)
        XCTAssertNotNil(app.focus)
        app.signOut()
        XCTAssertNil(app.focus)
        XCTAssertNil(app.toast)
    }

    private func waitFor(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Refreshes coalesce and never drop an answer someone waits for.
@MainActor
final class ResourceTests: XCTestCase {
    func testARefreshDuringAFetchWaitsForOneThatStartsAfterIt() async throws {
        var starts = 0
        let resource = Resource<Int> {
            starts += 1
            let n = starts
            try await Task.sleep(for: .milliseconds(150))
            return n
        }
        async let first: Void = resource.refresh()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(starts, 1)
        async let second: Void = resource.refresh()
        async let third: Void = resource.refresh()
        _ = await (first, second, third)
        XCTAssertEqual(starts, 2, "the two calls made during the first fetch share one more")
        XCTAssertEqual(resource.value, 2, "the answer kept is the one fetched after the later calls")
    }

    func testStopThenComingBackFetchesAtOnce() async throws {
        var starts = 0
        let resource = Resource<Int> {
            starts += 1
            try await Task.sleep(for: .milliseconds(300))
            return starts
        }
        let first = Task { await resource.refresh() }
        try await Task.sleep(for: .milliseconds(30))
        resource.stop()
        XCTAssertNil(resource.lastAttempt)
        XCTAssertFalse(resource.showSkeleton)
        await resource.refresh(unlessStartedWithin: 2)
        XCTAssertEqual(starts, 2, "the first load was stopped, so coming back fetches")
        XCTAssertEqual(resource.value, 2)
        await first.value
        XCTAssertEqual(resource.value, 2, "the stopped fetch's answer is dropped")
    }

    func testARecentFetchServesTheAlertsPing() async {
        var starts = 0
        let resource = Resource<Int> {
            starts += 1
            return starts
        }
        await resource.refresh()
        await resource.refresh(unlessStartedWithin: 2)
        XCTAssertEqual(starts, 1)
        await resource.refresh()
        XCTAssertEqual(starts, 2)
    }
}
