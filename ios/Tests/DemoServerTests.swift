import XCTest
@testable import Helm

/// Writes through the app's own stores against a demo dashboard on loopback (a copy of the demo
/// vault and a throwaway state folder). Skipped unless HELM_DEMO_URL is set, for example:
///   TEST_RUNNER_HELM_DEMO_URL=http://127.0.0.1:8771 xcodebuild ... test
/// Never point this at the real server: it adds ideas and dismisses alerts.
@MainActor
final class DemoServerTests: XCTestCase {
    private var client: HelmClient!
    private var app: AppModel!

    override func setUp() async throws {
        guard let raw = ProcessInfo.processInfo.environment["HELM_DEMO_URL"],
              case .success(let url) = SetupText.validateURL(raw, allowLoopbackHTTP: true),
              ["127.0.0.1", "localhost"].contains(url.host() ?? "") else {
            throw XCTSkip("set HELM_DEMO_URL to a loopback demo server to run these")
        }
        client = HelmClient(credentials: Credentials(baseURL: url, token: "loopback"))
        app = AppModel()
    }

    func testIdeaWritesRoundTrip() async throws {
        let store = IdeasStore(client: client, app: app)
        let title = "Pack the Lisbon adapters \(Int(Date().timeIntervalSince1970))"
        let added = await store.add(title: "  \(title)  ", project: nil, due: "2026-12-20")
        XCTAssertTrue(added, store.addError ?? "")
        var idea = try XCTUnwrap(store.resource.value?.ideas.first { $0.title == title })
        XCTAssertEqual(idea.due, "2026-12-20")
        XCTAssertTrue(store.pending.isEmpty)

        let writer = store.writer!
        writer.setDue(idea, to: "2026-12-24")
        XCTAssertEqual(writer.apply([idea], filter: .open).first?.due, "2026-12-24", "optimistic before the answer")
        try await waitFor { store.resource.value?.ideas.first { $0.id == idea.id }?.due == "2026-12-24" }

        idea = try XCTUnwrap(store.resource.value?.ideas.first { $0.id == idea.id })
        let saved = await writer.edit(idea, title: title, notes: "Two of them.\nOne for the laptop.", project: "Keel")
        XCTAssertTrue(saved, writer.rowErrors[idea.id] ?? "")
        idea = try XCTUnwrap(store.resource.value?.ideas.first { $0.id == idea.id })
        XCTAssertEqual(idea.notes, "Two of them.\nOne for the laptop.")
        XCTAssertEqual(idea.project, "Keel")

        // Done leaves the Open list at once, and Undo puts it back.
        writer.setStatus(idea, to: "done")
        XCTAssertTrue(writer.apply(store.resource.value!.ideas, filter: .open).allSatisfy { $0.id != idea.id })
        XCTAssertEqual(app.toast?.text, "Marked done")
        try await waitFor { store.resource.value?.ideas.contains { $0.id == idea.id } == false && writer.overrides.isEmpty }
        app.toast?.onUndo?()
        try await waitFor { store.resource.value?.ideas.contains { $0.id == idea.id } == true && writer.overrides.isEmpty }

        // Promote never files anything here: an idea without a project is refused, under its row.
        writer.setDue(idea, to: nil)
        try await waitFor { writer.overrides.isEmpty }
        let saved2 = await writer.edit(idea, title: title, notes: "", project: nil)
        XCTAssertTrue(saved2)
        let outcome = await writer.promote(idea, repo: nil, confirm: false)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(writer.rowErrors[idea.id], "only an idea that belongs to a project can be promoted")

        writer.setStatus(idea, to: "dropped", offerUndo: false)
        try await waitFor { store.resource.value?.ideas.contains { $0.id == idea.id } == false && writer.overrides.isEmpty }
    }

    func testAddRefusalShowsTheDetailAndKeepsNothing() async {
        let store = IdeasStore(client: client, app: app)
        let ok = await store.add(title: "x", project: "Nope", due: nil)
        XCTAssertFalse(ok)
        XCTAssertEqual(store.addError, "no project note titled 'Nope' (a note with `type: project` in Atlas)")
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testDismissAnAlertWhoseKeyHasAHashAndAColon() async throws {
        let alerts = AlertsStore(client: client, app: app)
        await alerts.resource.refresh()
        guard let ci = alerts.shown.alerts.first(where: { $0.key == "ci:keel#7" }) else {
            throw XCTSkip("the seeded ci:keel#7 alert was already dismissed; reseed the demo state")
        }
        await alerts.dismiss(ci, on: .projects)
        XCTAssertNil(alerts.dismissError[.projects])
        XCTAssertFalse(alerts.shown.alerts.contains { $0.key == "ci:keel#7" })
        XCTAssertEqual(alerts.shown.count(for: .projects), 0)
    }

    func testUnknownAlertIsANotFound() async throws {
        do {
            _ = try await client.dismissAlert("routine:nope")
            XCTFail("expected a 404")
        } catch let e as HelmError {
            XCTAssertEqual(e, .http(status: 404, code: "not_found", detail: "no alert has that key"))
        }
    }

    private func waitFor(_ condition: @escaping () -> Bool, timeout: TimeInterval = 10) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
