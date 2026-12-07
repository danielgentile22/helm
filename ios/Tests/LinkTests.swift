import XCTest
@testable import Helm

final class LinkTests: XCTestCase {
    private func link(_ s: String) -> HelmLink? { HelmLink(url: URL(string: s)!) }

    func testEmptyPathsOpenProjects() {
        for s in ["helm://", "helm:", "helm:///", "helm://?from=widget", "helm:#x", "HELM://"] {
            XCTAssertEqual(link(s), .tab(.projects), s)
        }
    }

    func testRoutineAndServiceCards() {
        XCTAssertEqual(link("helm://routine/backup"), .card(.routine, name: "backup"))
        XCTAssertEqual(link("helm://service/dashboard"), .card(.service, name: "dashboard"))
        XCTAssertEqual(link("helm://routine/integrity-check?x=1#y"), .card(.routine, name: "integrity-check"))
    }

    func testOtherSpellingsOfTheSameLink() {
        XCTAssertEqual(link("helm:routine/backup"), .card(.routine, name: "backup"))
        XCTAssertEqual(link("helm:///routine/backup"), .card(.routine, name: "backup"))
        XCTAssertEqual(link("helm://Routine/backup"), .card(.routine, name: "backup"))
        XCTAssertEqual(link("helm://routines/backup"), .card(.routine, name: "backup"))
        XCTAssertEqual(link("helm://routine//backup/"), .card(.routine, name: "backup"))
        XCTAssertEqual(link("helm://routine/backup/extra"), .card(.routine, name: "backup"))
    }

    func testNamesArePercentDecodedAndKeptExact() {
        XCTAssertEqual(link("helm://service/keel.sync%2Fbeta"), .card(.service, name: "keel.sync/beta"))
        XCTAssertEqual(link("helm://service/a%20b"), .card(.service, name: "a b"))
        XCTAssertEqual(link("helm://routine/Backup"), .card(.routine, name: "Backup"))
        XCTAssertEqual(link("helm://service/caf%C3%A9"), .card(.service, name: "café"))
        XCTAssertEqual(link("helm://routine/a%23b%3Ac"), .card(.routine, name: "a#b:c"))
    }

    func testUnknownPathsOpenBackground() {
        XCTAssertEqual(link("helm://nope"), .tab(.background))
        XCTAssertEqual(link("helm://nope/backup"), .tab(.background))
        XCTAssertEqual(link("helm://routine"), .tab(.background))
        XCTAssertEqual(link("helm://service/"), .tab(.background))
    }

    func testTabNames() {
        XCTAssertEqual(link("helm://ideas"), .tab(.ideas))
        XCTAssertEqual(link("helm://devices"), .tab(.devices))
        XCTAssertEqual(link("helm://background"), .tab(.background))
        XCTAssertEqual(link("helm://projects"), .tab(.projects))
    }

    func testOtherSchemesAreNotOurs() {
        XCTAssertNil(link("https://example.com/routine/backup"))
        XCTAssertNil(link("pidgets://helm/backup"))
        XCTAssertNil(HelmLink(string: "not a url at all ::"))
    }

    func testBuiltLinksRoundTrip() {
        for name in ["backup", "keel.sync", "a b", "a/b", "a#b:c", "café", "100%"] {
            for kind in [CardKind.routine, .service] {
                let l = HelmLink.card(kind, name: name)
                XCTAssertEqual(HelmLink(url: l.url), l, l.url.absoluteString)
            }
        }
        XCTAssertEqual(HelmLink.card(.routine, name: "backup").url.absoluteString, "helm://routine/backup")
        XCTAssertEqual(HelmLink.card(.service, name: "a b").url.absoluteString, "helm://service/a%20b")
        for tab in HelmTab.allCases { XCTAssertEqual(HelmLink(url: HelmLink.tab(tab).url), .tab(tab)) }
    }

    func testPulseNamesResolveToTheRightKind() throws {
        let pulse = try JSONDecoder().decode(Pulse.self, from: Fixture.data("pulse.json"))
        let names = pulse.routines.map(\.name)
        XCTAssertEqual(HelmLink.forPulse(name: "backup", routineNames: names), .card(.routine, name: "backup"))
        XCTAssertEqual(HelmLink.forPulse(name: "keel-sync", routineNames: names), .card(.service, name: "keel-sync"))
        // pulse (or no name) is no card: the home link, as helm docs/pulse.md says.
        XCTAssertEqual(HelmLink.forPulse(name: "pulse", routineNames: names).url.absoluteString, "helm://")
        XCTAssertEqual(HelmLink.forPulse(name: "", routineNames: names).url.absoluteString, "helm://")
        XCTAssertEqual(HelmLink(url: HelmLink.forPulse(name: "pulse", routineNames: names).url), .tab(.projects))
        // backup is failing twice (failed, then quiet): linked once, the first.
        XCTAssertEqual(pulse.failingLinks.map(\.failure.name), ["integrity-check", "backup"])
        XCTAssertEqual(pulse.failingLinks.map(\.failure.detail), ["failed: 2 problems", "failed: volume absent"])
    }

    func testResolveForgivesTheWrongKind() {
        let routines = ["backup", "capture"], services = ["dashboard"]
        XCTAssertTrue(HelmLink.resolve(kind: .routine, name: "backup", routines: routines, services: services)! == (.routine, "backup"))
        XCTAssertTrue(HelmLink.resolve(kind: .routine, name: "dashboard", routines: routines, services: services)! == (.service, "dashboard"))
        XCTAssertTrue(HelmLink.resolve(kind: .service, name: "capture", routines: routines, services: services)! == (.routine, "capture"))
        XCTAssertNil(HelmLink.resolve(kind: .routine, name: "gone", routines: routines, services: services))
        XCTAssertNil(HelmLink.resolve(kind: .routine, name: "Backup", routines: routines, services: services))
    }

    func testAPIPathSegmentsEscapeHashAndColon() {
        XCTAssertEqual(HelmLink.pathSegment("ci:keel#7"), "ci%3Akeel%237")
        XCTAssertEqual(HelmLink.pathSegment("routine:backup"), "routine%3Abackup")
        XCTAssertEqual(HelmLink.pathSegment("2026-12-07-pack-the-lisbon-adapter-plugs"), "2026-12-07-pack-the-lisbon-adapter-plugs")
    }

    func testCopilotLinkRoundTrips() {
        XCTAssertEqual(link("helm://copilot"), .copilot)
        XCTAssertEqual(HelmLink.copilot.url.absoluteString, "helm://copilot")
        XCTAssertEqual(HelmLink.copilot.tab, .projects)
        XCTAssertEqual(HelmLink.copilotApp.host(), "copilot.money")
    }
}


enum Fixture {
    static func data(_ name: String) throws -> Data {
        let bundle = Bundle(for: LinkTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "Fixtures/\(name)", withExtension: nil)
            ?? bundle.url(forResource: name, withExtension: nil), "missing fixture \(name)")
        return try Data(contentsOf: url)
    }

    static func names() -> [String] {
        let bundle = Bundle(for: LinkTests.self)
        guard let dir = bundle.url(forResource: "Fixtures", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return files.filter { $0.hasSuffix(".json") }.sorted()
    }
}
