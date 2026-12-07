import XCTest
@testable import Helm

/// The widget's state decision and its tap links (helm docs/pulse.md, ADR 0045).
final class PulseTests: XCTestCase {
    private let now = HelmTime.instant("2026-12-07T17:00:00Z")!

    private func body(_ json: String) -> Data { Data(json.utf8) }

    private let healthy = """
    {"ok": true, "checkedAt": "2026-12-07T16:59:30Z", "failing": [],
     "routines": [{"name": "capture", "lastRun": "2026-12-07T16:50:00Z", "ok": true, "state": "pass"}]}
    """

    private func decide(_ reply: PulseReply, last: PulseMemory? = nil) -> PulseState {
        PulseDecision.decide(reply, last: last, now: now)
    }

    private func memory(_ json: String, minutesAgo: Double) -> PulseMemory {
        PulseMemory(body: body(json), receivedAt: now.addingTimeInterval(-minutesAgo * 60))
    }

    // MARK: Decision

    func testFreshOkIsGreen() {
        let state = decide(.answer(status: 200, body: body(healthy)))
        XCTAssertEqual(state, .healthy(receivedAt: now))
        XCTAssertEqual(state.tone, .green)
        XCTAssertNotNil(PulseDecision.memory(from: .answer(status: 200, body: body(healthy)), now: now))
    }

    func testFailingCountsDistinctNamesAndKeepsTheFirst() throws {
        let state = decide(.answer(status: 200, body: try Fixture.data("pulse.json")))
        guard case .failing(let f, _) = state else { return XCTFail("\(state)") }
        XCTAssertEqual(state.tone, .red)
        XCTAssertEqual(f.names, ["integrity-check", "backup"])
        XCTAssertEqual(f.first, "integrity-check")
        XCTAssertEqual(f.more, 1)
        XCTAssertEqual(f.detail, "failed: 2 problems")
        let face = PulseFace(state, now: now)
        XCTAssertEqual(face.headline, "integrity-check")
        XCTAssertEqual(face.more, "+1")
    }

    func testDuplicatesAloneAreNotAMore() {
        let json = """
        {"ok": false, "checkedAt": "2026-12-07T16:59:30Z",
         "failing": [{"name": "backup", "detail": "failed"}, {"name": "backup", "detail": "has gone quiet"}],
         "routines": [{"name": "backup", "ok": false, "state": "fail"}]}
        """
        guard case .failing(let f, _) = decide(.answer(status: 200, body: body(json))) else { return XCTFail() }
        XCTAssertEqual(f.names, ["backup"])
        XCTAssertNil(PulseFace(.failing(f, receivedAt: now), now: now).more)
    }

    func testOkWithFailuresListedIsStillRed() {
        let json = #"{"ok": true, "failing": [{"name": "capture", "detail": "failed"}]}"#
        XCTAssertEqual(decide(.answer(status: 200, body: body(json))).tone, .red)
    }

    func testNotOkWithNothingNamedIsABadAnswer() {
        XCTAssertEqual(decide(.answer(status: 200, body: body(#"{"ok": false, "failing": []}"#))), .badAnswer(status: 200))
        XCTAssertEqual(decide(.answer(status: 200, body: body("{}"))), .badAnswer(status: 200))
    }

    func testRejectedTokenIsRed() {
        let state = decide(.answer(status: 401, body: body(#"{"error": {"code": "unauthorized", "detail": "no"}}"#)))
        XCTAssertEqual(state, .rejected)
        XCTAssertEqual(state.tone, .red)
        XCTAssertEqual(state.tapURL.absoluteString, "helm://")
    }

    func testOtherStatusesAndUnreadableBodiesAreRed() {
        XCTAssertEqual(decide(.answer(status: 500, body: Data())), .badAnswer(status: 500))
        XCTAssertEqual(decide(.answer(status: 403, body: Data())), .badAnswer(status: 403))
        XCTAssertEqual(decide(.answer(status: 204, body: Data())), .badAnswer(status: 204))
        XCTAssertEqual(decide(.answer(status: 200, body: body("<html>"))), .badAnswer(status: 200))
        XCTAssertEqual(decide(.answer(status: 200, body: body("[]"))), .badAnswer(status: 200))
        XCTAssertNil(PulseDecision.memory(from: .answer(status: 500, body: Data()), now: now))
        XCTAssertNil(PulseDecision.memory(from: .answer(status: 200, body: body("<html>")), now: now))
    }

    func testTimeoutShowsALastStateHalfAnHourOld() {
        let state = decide(.noAnswer(timedOut: true), last: memory(healthy, minutesAgo: 30))
        XCTAssertEqual(state, .unreachable(timedOut: true, last: .init(failing: nil, at: now.addingTimeInterval(-1800))))
        XCTAssertEqual(state.tone, .red)
        let face = PulseFace(state, now: now, locale: Locale(identifier: "en_US_POSIX"))
        XCTAssertEqual(face.kicker, "UNREACHABLE")
        XCTAssertTrue(face.footer?.hasPrefix("Last: all good, ") == true, face.footer ?? "")
    }

    func testTimeoutHidesALastStateTwoHoursOld() {
        let state = decide(.noAnswer(timedOut: true), last: memory(healthy, minutesAgo: 120))
        XCTAssertEqual(state, .unreachable(timedOut: true, last: nil))
        XCTAssertEqual(PulseFace(state, now: now).footer, "No recent answer")
    }

    func testALastFailingStateKeepsItsNameAndCount() throws {
        let json = String(decoding: try Fixture.data("pulse.json"), as: UTF8.self)
        let state = decide(.noAnswer(timedOut: false), last: memory(json, minutesAgo: 10))
        guard case .unreachable(false, let last?) = state else { return XCTFail("\(state)") }
        XCTAssertEqual(last.failing?.first, "integrity-check")
        XCTAssertTrue(PulseFace(state, now: now).footer?.hasPrefix("Last: integrity-check +1, ") == true)
    }

    func testALastStateFromTheFutureIsIgnored() {
        XCTAssertEqual(decide(.noAnswer(timedOut: false), last: memory(healthy, minutesAgo: -5)),
                       .unreachable(timedOut: false, last: nil))
    }

    func testSignedOutIsGrey() {
        let state = decide(.signedOut, last: memory(healthy, minutesAgo: 1))
        XCTAssertEqual(state, .signedOut)
        XCTAssertEqual(state.tone, .grey)
        XCTAssertEqual(state.tapURL.absoluteString, "helm://")
    }

    func testNoWordHasADash() throws {
        let fixture = try Fixture.data("pulse.json")
        let states: [PulseState] = [
            .signedOut, decide(.answer(status: 200, body: body(healthy))), decide(.answer(status: 200, body: fixture)),
            .rejected, .badAnswer(status: 200), .badAnswer(status: 502),
            decide(.noAnswer(timedOut: true), last: memory(healthy, minutesAgo: 30)), .unreachable(timedOut: false, last: nil), .stale(last: nil), .stale(last: .init(failing: nil, at: now)),
            .noCredentials(locked: true, last: nil), .noCredentials(locked: false, last: nil),
        ]
        for state in states {
            let face = PulseFace(state, now: now)
            for text in [face.kicker, face.headline, face.more, face.detail, face.footer, face.short].compactMap({ $0 }) {
                XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), text)
            }
        }
    }

    func testAnUnreadableKeychainIsRedNeverGrey() {
        let state = decide(.keychainUnreadable(KeychainError(status: errSecInteractionNotAllowed)), last: memory(healthy, minutesAgo: 20))
        XCTAssertEqual(state, .noCredentials(locked: true, last: .init(failing: nil, at: now.addingTimeInterval(-1200))))
        XCTAssertEqual(state.tone, .red)
        let face = PulseFace(state, now: now)
        XCTAssertEqual(face.headline, "Unlock this phone once")
        XCTAssertEqual(face.symbol, "lock.fill")
        XCTAssertTrue(face.footer?.hasPrefix("Last: all good") == true)
        XCTAssertEqual(decide(.keychainUnreadable(KeychainError(status: errSecMissingEntitlement)), last: memory(healthy, minutesAgo: 90)),
                       .noCredentials(locked: false, last: nil))
        let broken = decide(.keychainUnreadable(.undecodableItem))
        XCTAssertEqual(broken, .noCredentials(locked: false, last: nil))
        XCTAssertEqual(broken.tone, .red)
        XCTAssertEqual(PulseFace(broken, now: now).headline, "Sign-in unreadable")
        XCTAssertEqual(broken.tapURL.absoluteString, "helm://")
    }

    func testALockedStateDropsItsLastAnswerAfterAnHour() {
        let state = PulseState.noCredentials(locked: true, last: .init(failing: nil, at: now.addingTimeInterval(-15 * 60)))
        let entries = PulseTimeline.entries(state, now: now)
        XCTAssertEqual(dates(entries), [0, 45])
        XCTAssertEqual(entries.last?.state, .noCredentials(locked: true, last: nil))
    }

    // MARK: Malformed answers

    func testGreenNeedsAnEmptyFailingArrayAndAReadableTime() {
        for json in [
            #"{"ok": true, "checkedAt": "2026-12-07T16:59:30Z", "failing": "unreadable"}"#,
            #"{"ok": true, "checkedAt": "2026-12-07T16:59:30Z"}"#,
            #"{"ok": true, "checkedAt": "2026-12-07T16:59:30Z", "failing": null}"#,
            #"{"ok": true, "checkedAt": "2026-12-07T16:59:30Z", "failing": [{"detail": "no name"}]}"#,
            #"{"ok": true, "failing": []}"#,
            #"{"ok": true, "checkedAt": "soon", "failing": []}"#,
        ] {
            XCTAssertEqual(decide(.answer(status: 200, body: body(json))), .badAnswer(status: 200), json)
            XCTAssertNil(PulseDecision.memory(from: .answer(status: 200, body: body(json)), now: now), json)
        }
        XCTAssertEqual(PulseFace(.badAnswer(status: 200), now: now).headline, "Bad answer")
    }

    func testGreenStaysTolerantOfWhatItDoesNotNeed() {
        let json = #"{"ok": true, "checkedAt": "2026-12-07T16:59:30Z", "failing": [], "newField": {"x": 1}, "routines": [{"name": "capture", "state": "someNewState"}, {"bad": true}]}"#
        XCTAssertEqual(decide(.answer(status: 200, body: body(json))), .healthy(receivedAt: now))
    }

    func testNamesAreDistinctInOrderAndTheHeadlineIsTheFirstNonEmpty() {
        let json = #"{"ok": false, "checkedAt": "2026-12-07T16:59:30Z", "failing": [{"name": "", "detail": "blank"}, {"name": "backup", "detail": "failed: volume absent"}, {"name": "", "detail": "blank again"}, {"name": "capture", "detail": "quiet"}, {"name": "backup", "detail": "quiet"}]}"#
        guard case .failing(let f, _) = decide(.answer(status: 200, body: body(json))) else { return XCTFail() }
        XCTAssertEqual(f.names, ["backup", "capture"])
        XCTAssertEqual(f.detail, "failed: volume absent")
    }

    func testMemoryNamesItsSignIn() {
        let m = PulseDecision.memory(from: .answer(status: 200, body: body(healthy)), signIn: "sign-in-a", now: now)
        XCTAssertEqual(m?.signIn, "sign-in-a")
    }

    // MARK: Timeline

    private func dates(_ entries: [(date: Date, state: PulseState)]) -> [TimeInterval] {
        entries.map { $0.date.timeIntervalSince(now) / 60 }
    }

    func testGreenTurnsStaleThenDropsTheLastAnswer() {
        let checked = now.addingTimeInterval(-2 * 60)
        let entries = PulseTimeline.entries(.healthy(receivedAt: checked), now: now)
        XCTAssertEqual(dates(entries), [0, 28, 58])
        XCTAssertEqual(entries.map { $0.state }, [
            .healthy(receivedAt: checked),
            .stale(last: .init(failing: nil, at: checked)),
            .stale(last: nil),
        ])
    }

    func testAnAgedGreenStartsStale() {
        let checked = now.addingTimeInterval(-40 * 60)
        let entries = PulseTimeline.entries(.healthy(receivedAt: checked), now: now)
        XCTAssertEqual(dates(entries), [0, 20])
        XCTAssertEqual(entries.first?.state, .stale(last: .init(failing: nil, at: checked)))
        XCTAssertEqual(PulseTimeline.entries(.healthy(receivedAt: now.addingTimeInterval(-2 * 3600)), now: now).map { $0.state },
                       [.stale(last: nil)])
    }

    func testALastAnswerIsDroppedAnHourAfterItArrived() {
        let f = PulseFailing(names: ["backup"], detail: "failed", since: nil, routineNames: ["backup"])
        let state = PulseState.unreachable(timedOut: true, last: .init(failing: f, at: now.addingTimeInterval(-10 * 60)))
        let entries = PulseTimeline.entries(state, now: now)
        XCTAssertEqual(dates(entries), [0, 50])
        XCTAssertEqual(entries.map { $0.state }, [state, .unreachable(timedOut: true, last: nil)])
    }

    func testStaleIsWordedApartFromATimeout() {
        let stale = PulseFace(.stale(last: .init(failing: nil, at: now.addingTimeInterval(-31 * 60))), now: now)
        XCTAssertEqual(stale.headline, "No fresh answer")
        XCTAssertEqual(stale.kicker, "STALE")
        XCTAssertEqual(stale.tone, .red)
        XCTAssertTrue(stale.footer?.hasPrefix("Last: all good") == true)
        XCTAssertEqual(stale.lastShort, "was OK")
        XCTAssertEqual(PulseFace(.unreachable(timedOut: true, last: nil), now: now).headline, "No answer")
        XCTAssertNil(PulseFace(.unreachable(timedOut: true, last: nil), now: now).lastShort)
        let f = PulseFailing(names: ["backup", "capture"], detail: "failed", since: nil, routineNames: ["backup"])
        XCTAssertEqual(PulseFace(.unreachable(timedOut: false, last: .init(failing: f, at: now)), now: now).lastShort, "was backup")
        XCTAssertNil(PulseFace(.healthy(receivedAt: now), now: now).lastShort)
    }

    func testFailingAgesLikeGreen() {
        let f = PulseFailing(names: ["backup"], detail: "failed", since: nil, routineNames: ["backup"])
        let checked = now.addingTimeInterval(-5 * 60)
        let entries = PulseTimeline.entries(.failing(f, receivedAt: checked), now: now)
        XCTAssertEqual(dates(entries), [0, 25, 55])
        XCTAssertEqual(entries.map { $0.state }, [
            .failing(f, receivedAt: checked),
            .stale(last: .init(failing: f, at: checked)),
            .stale(last: nil),
        ])
    }

    // MARK: Clock skew

    private func answer(checkedAt: Date) -> Data {
        body(#"{"ok": true, "checkedAt": "\#(ISO8601DateFormatter().string(from: checkedAt))", "failing": []}"#)
    }

    func testAnOrdinaryFreshAnswerIsGreenForHalfAnHourFromReceipt() {
        let state = decide(.answer(status: 200, body: answer(checkedAt: now.addingTimeInterval(-60))))
        XCTAssertEqual(state, .healthy(receivedAt: now))
        XCTAssertEqual(dates(PulseTimeline.entries(state, now: now)), [0, 30, 60])
    }

    func testAMacClockAheadNeverStretchesGreen() {
        let state = decide(.answer(status: 200, body: answer(checkedAt: now.addingTimeInterval(2 * 3600))))
        XCTAssertEqual(state, .healthy(receivedAt: now), "aged from when it arrived")
        XCTAssertEqual(dates(PulseTimeline.entries(state, now: now)), [0, 30, 60])
    }

    func testAMacClockBehindIsGreenAndItsLastAnswerAgesFromReceipt() {
        let reply = PulseReply.answer(status: 200, body: answer(checkedAt: now.addingTimeInterval(-2 * 3600)))
        let state = decide(reply)
        XCTAssertEqual(state, .healthy(receivedAt: now), "a fresh answer is green whatever the Mac's clock says")
        XCTAssertEqual(state.tone, .green)
        XCTAssertEqual(dates(PulseTimeline.entries(state, now: now)), [0, 30, 60])
        let memory = PulseDecision.memory(from: reply, now: now)
        XCTAssertNotNil(memory)
        // A timeout 40 minutes later shows it as Last; 61 minutes later it is gone.
        XCTAssertEqual(PulseDecision.decide(.noAnswer(timedOut: true), last: memory, now: now.addingTimeInterval(40 * 60)),
                       .unreachable(timedOut: true, last: .init(failing: nil, at: now)))
        XCTAssertEqual(PulseDecision.decide(.noAnswer(timedOut: true), last: memory, now: now.addingTimeInterval(61 * 60)),
                       .unreachable(timedOut: true, last: nil))
    }

    func testStatesWithoutALastAnswerHaveOneEntry() {
        for state in [PulseState.signedOut, .rejected, .badAnswer(status: 500), .unreachable(timedOut: false, last: nil)] {
            let entries = PulseTimeline.entries(state, now: now)
            XCTAssertEqual(dates(entries), [0], "\(state)")
            XCTAssertEqual(entries.first?.state, state)
        }
    }

    // MARK: Taps

    private func failing(_ names: [String], routines: [String]) -> PulseState {
        .failing(PulseFailing(names: names, detail: "failed", since: nil, routineNames: routines), receivedAt: now)
    }

    func testHealthyAndUnreachableOpenHelm() {
        XCTAssertEqual(decide(.answer(status: 200, body: body(healthy))).tapURL.absoluteString, "helm://")
        XCTAssertEqual(PulseState.unreachable(timedOut: true, last: nil).tapURL.absoluteString, "helm://")
        XCTAssertEqual(PulseState.badAnswer(status: 500).tapURL.absoluteString, "helm://")
    }

    func testAFailingRoutineOpensItsCard() throws {
        let state = decide(.answer(status: 200, body: try Fixture.data("pulse.json")))
        XCTAssertEqual(state.tapURL.absoluteString, "helm://routine/integrity-check")
        XCTAssertEqual(HelmLink(url: state.tapURL), .card(.routine, name: "integrity-check"))
    }

    func testANameOutsideRoutinesIsAService() {
        XCTAssertEqual(failing(["dashboard"], routines: ["capture"]).tapURL.absoluteString, "helm://service/dashboard")
    }

    func testPulseOpensHelm() {
        let state = failing(["pulse", "backup"], routines: ["backup"])
        XCTAssertEqual(state.tapURL.absoluteString, "helm://")
        XCTAssertEqual(PulseFace(state, now: now).headline, "Check error")
    }

    func testNamesArePercentEncoded() {
        let state = failing(["keel sync/beta#1"], routines: [])
        XCTAssertEqual(state.tapURL.absoluteString, "helm://service/keel%20sync%2Fbeta%231")
        XCTAssertEqual(HelmLink(url: state.tapURL), .card(.service, name: "keel sync/beta#1"))
    }
}
