import XCTest
@testable import Helm

final class DecodingTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ file: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Fixture.data(file))
    }

    private func decode<T: Decodable>(_ type: T.Type, json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testEveryFixtureDecodes() throws {
        let names = Fixture.names()
        XCTAssertGreaterThan(names.count, 35)
        var covered = 0
        for name in names {
            let data = try Fixture.data(name)
            switch name {
            case "health.json": _ = try JSONDecoder().decode(Health.self, from: data)
            case "projects.json": _ = try JSONDecoder().decode(ProjectsResponse.self, from: data)
            case "project-keel.json", "project-compiler.json": _ = try JSONDecoder().decode(ProjectDetail.self, from: data)
            case _ where name.hasPrefix("ideas-") && !name.contains("400"): _ = try JSONDecoder().decode(IdeasResponse.self, from: data)
            case "background.json": _ = try JSONDecoder().decode(BackgroundResponse.self, from: data)
            case "devices.json": _ = try JSONDecoder().decode(DevicesResponse.self, from: data)
            case "alerts.json", "alerts-after-dismiss.json": _ = try JSONDecoder().decode(AlertsResponse.self, from: data)
            case "pulse.json": _ = try JSONDecoder().decode(Pulse.self, from: data)
            case "money.json": _ = try JSONDecoder().decode(MoneyAnswer.self, from: data)
            case "write-alert-dismiss-200.json": _ = try JSONDecoder().decode(AlertWrite.self, from: data)
            case _ where name.hasPrefix("write-idea-") && (name.contains("200") || name.contains("201")):
                _ = try JSONDecoder().decode(IdeaWrite.self, from: data)
            default:
                // Every other sample is an error answer: it must read as helm's error shape.
                let body = try JSONDecoder().decode(ErrorBody.self, from: data)
                XCTAssertNotNil(body.code, name)
                XCTAssertNotNil(body.detail, name)
            }
            covered += 1
        }
        XCTAssertEqual(covered, names.count)
    }

    func testProjects() throws {
        let a = try decode(ProjectsResponse.self, "projects.json")
        XCTAssertEqual(a.projects.map(\.slug), ["keel", "compiler", "team-wiki", "scratchpad"])
        let keel = a.projects[0]
        XCTAssertTrue(keel.pinned)
        XCTAssertEqual(keel.issues?.open, 2)
        XCTAssertEqual(keel.pullRequests.first?.ci, "fail")
        XCTAssertEqual(keel.trackerLabel, "GitHub Issues")
        XCTAssertTrue(keel.canPromote)
        XCTAssertFalse(keel.isQuiet)
        XCTAssertTrue(a.projects[2].isQuiet)
        XCTAssertEqual(a.projects[2].problems.count, 1)
        XCTAssertNil(a.projects[3].note)
        XCTAssertNil(a.projects[3].lastCommit)
        XCTAssertEqual(a.projects[1].issues?.orderedStatuses.first?.status, "ready-for-agent")
    }

    func testProjectDetail() throws {
        let keel = try decode(ProjectDetail.self, "project-keel.json")
        XCTAssertEqual(keel.project.title, "Keel")
        XCTAssertEqual(keel.issuesList.map(\.id), ["keel#12", "keel#9"])
        XCTAssertEqual(keel.ideas.count, 1)
        let compiler = try decode(ProjectDetail.self, "project-compiler.json")
        XCTAssertNil(compiler.issuesList.first?.url)
        XCTAssertNotNil(compiler.issuesList.first?.path)
        XCTAssertTrue(compiler.project.onlyMine)
    }

    func testIdeas() throws {
        let open = try decode(IdeasResponse.self, "ideas-open.json")
        XCTAssertEqual(open.ideas.count, 15)
        XCTAssertEqual(open.ideas[1].notes, "Keep it to one screen. Priya has the numbers.")
        XCTAssertEqual(try decode(IdeasResponse.self, "ideas-done.json").ideas, [])
        let write = try decode(IdeaWrite.self, "write-idea-edit-200.json")
        XCTAssertEqual(write.idea.notes, "Two of them.\nOne for the laptop.")
        XCTAssertFalse(try decode(IdeaWrite.self, "write-idea-status-same-unchanged-200.json").changed)
    }

    func testBackgroundGroupsAndCards() throws {
        let b = try decode(BackgroundResponse.self, "background.json")
        XCTAssertEqual(b.groups.map(\.title), ["helm", "keel", "Not in models.json"])
        XCTAssertEqual(b.groups[0].routines.map(\.name), ["integrity-check", "capture", "backup"])
        XCTAssertEqual(b.groups[0].services.map(\.name), ["dashboard"])
        XCTAssertEqual(b.groups[1].services.map(\.name), ["keel-sync", "keel-test"])
        XCTAssertEqual(b.groups[2].services.map(\.name), ["caffeinate"])
        let backup = try XCTUnwrap(b.routines.first { $0.name == "backup" })
        XCTAssertEqual(backup.resultKind, .fail)
        XCTAssertEqual(backup.resultText, "volume absent")
        XCTAssertEqual(backup.logTail.count, 2)
        XCTAssertTrue(b.routines.first { $0.name == "keel-digest" }!.isPaused)
        XCTAssertEqual(b.services.first { $0.name == "dashboard" }?.lastExit, -15)
    }

    func testDevices() throws {
        let d = try decode(DevicesResponse.self, "devices.json")
        XCTAssertEqual(d.groups.map(\.title), ["Desktops", "Laptops", "Displays"])
        XCTAssertEqual(d.devices.first { $0.t3 == "host" }?.orderedSpecs.map(\.key), ["chip", "memory", "storage"])
        XCTAssertNil(d.tailnetError)
    }

    func testAlertsAndLocalDismissCounts() throws {
        let a = try decode(AlertsResponse.self, "alerts.json")
        XCTAssertEqual(a.total, 2)
        XCTAssertEqual(a.count(for: .background), 1)
        XCTAssertEqual(a.alerts[1].sessionLine, .link(URL(string: "https://t3.example/thread/1")!))
        XCTAssertNil(a.alerts[0].sessionLine)
        let hidden = a.hiding(["routine:backup"])
        XCTAssertEqual(hidden.total, 1)
        XCTAssertEqual(hidden.count(for: .background), 0)
        XCTAssertEqual(hidden.count(for: .projects), 1)
    }

    // MARK: Tolerance

    func testUnknownEnumValuesAndMissingFieldsDoNotBreakATab() throws {
        let b = try decode(BackgroundResponse.self, json: """
        {"routines": [{"name": "nightly", "result": "exploded", "new_field": {"x": 1}},
                      {"name": "tidy", "kind": "routine", "schedule": 5, "log_tail": "not a list"}],
         "services": [{"label": "com.helm.watcher"}],
         "extra": true}
        """)
        XCTAssertEqual(b.routines.map(\.name), ["nightly", "tidy"])
        XCTAssertEqual(b.routines[0].resultKind, .unknown)
        XCTAssertEqual(b.routines[1].schedule, "")
        XCTAssertEqual(b.routines[1].logTail, [])
        XCTAssertEqual(b.services.first?.name, "watcher")
    }

    func testOneBadItemDoesNotBlankAList() throws {
        let ideas = try decode(IdeasResponse.self, json: """
        {"ideas": [{"id": "2026-12-07-a", "title": "Pack for Lisbon"}, {"title": "no id"}, 42, null,
                   {"id": "2026-12-07-b", "title": "Call Sam", "status": "someday", "department": "Hobbies"}]}
        """)
        XCTAssertEqual(ideas.ideas.map(\.id), ["2026-12-07-a", "2026-12-07-b"])
        XCTAssertEqual(ideas.ideas[1].status, "someday")
        XCTAssertEqual(ideas.errors, [])

        let devices = try decode(DevicesResponse.self, json: """
        {"devices": [{"slug": "a", "kind": "drone", "usage": {"history": [{"at": "bad"}, {"at": "2026-12-07T10:00:00Z", "cpu": 0.5}]}},
                     {"kind": "phone"}]}
        """)
        XCTAssertEqual(devices.devices.count, 1)
        XCTAssertEqual(devices.groups.map(\.title), ["Other"])
        XCTAssertEqual(devices.devices[0].usage?.history.count, 1)

        let projects = try decode(ProjectsResponse.self, json: """
        {"projects": [{"slug": "keel", "tracker": "jira", "pull_requests": [{"number": 1}, {"title": "no number"}]}, {"title": "no slug"}]}
        """)
        XCTAssertEqual(projects.projects.count, 1)
        XCTAssertEqual(projects.projects[0].trackerLabel, "jira")
        XCTAssertEqual(projects.projects[0].pullRequests.count, 1)
        XCTAssertFalse(projects.refreshing)
    }

    func testEmptyObjectsDecodeToEmptyTabs() throws {
        XCTAssertEqual(try decode(BackgroundResponse.self, json: "{}").routines, [])
        XCTAssertEqual(try decode(AlertsResponse.self, json: "{}").total, 0)
        XCTAssertEqual(try decode(DevicesResponse.self, json: "{}").devices, [])
    }
}
