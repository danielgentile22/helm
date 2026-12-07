import XCTest
@testable import Helm

final class SetupTextTests: XCTestCase {
    private let fictionalToken = "Zm9vYmFyLWZpY3Rpb25hbC10b2tlbi1mb3ItdGVzdHM"
    private var token: String { fictionalToken }

    private func creds(_ text: String, loopback: Bool = false) -> Credentials? {
        if case .success(let c) = SetupText.parse(text, allowLoopbackHTTP: loopback) { return c }
        return nil
    }

    private func problem(_ text: String, loopback: Bool = false) -> SetupText.Problem? {
        if case .failure(let p) = SetupText.parse(text, allowLoopbackHTTP: loopback) { return p }
        return nil
    }

    func testTheTwoLinesFromServePy() {
        let c = creds("https://studio.tailnet.example:8643\n\(token)\n")
        XCTAssertEqual(c?.baseURL.absoluteString, "https://studio.tailnet.example:8643")
        XCTAssertEqual(c?.token, token)
    }

    func testWhitespaceBlankLinesAndCRLFAreForgiven() {
        let c = creds("  \r\n https://Studio.tailnet.Example:8643/ \r\n\r\n  \(token)  \r\n")
        XCTAssertEqual(c?.baseURL.absoluteString, "https://studio.tailnet.example:8643")
        XCTAssertEqual(c?.token, token)
    }

    func testDefaultPortIsKeptOut() {
        XCTAssertEqual(creds("https://studio.tailnet.example\n\(token)")?.baseURL.absoluteString, "https://studio.tailnet.example")
    }

    func testRefusals() {
        XCTAssertEqual(problem(""), .empty)
        XCTAssertEqual(problem("   \n  "), .empty)
        XCTAssertEqual(problem("https://studio.tailnet.example:8643"), .missingToken)
        XCTAssertEqual(problem("https://studio.tailnet.example:8643\nhas spaces in it"), .badToken)
        XCTAssertEqual(problem("https://studio.tailnet.example:8643\nhttps://again.example"), .badToken)
        for bad in ["http://studio.tailnet.example:8643", "studio.tailnet.example:8643", "https://", "ftp://x.example",
                    "https://studio.tailnet.example:8643/api/health", "https://user:pw@studio.tailnet.example",
                    "https://studio.tailnet.example?x=1"] {
            guard case .badURL = problem("\(bad)\n\(token)") else { return XCTFail("accepted \(bad)") }
        }
    }

    func testLoopbackHTTPOnlyWhenAllowed() {
        XCTAssertNil(creds("http://127.0.0.1:8761\n\(token)"))
        XCTAssertEqual(creds("http://127.0.0.1:8761\n\(token)", loopback: true)?.baseURL.absoluteString, "http://127.0.0.1:8761")
        XCTAssertNil(creds("http://studio.tailnet.example\n\(token)", loopback: true))
    }

    // MARK: A lone token

    private let known = URL(string: "https://studio.tailnet.example:8643")!

    private func resolve(_ paste: String, typed: String = "", known: URL? = nil, loopback: Bool = false) -> Result<Credentials, SetupText.Problem> {
        SetupText.resolve(paste: paste, typedURL: typed, knownURL: known, allowLoopbackHTTP: loopback)
    }

    func testALoneTokenGoesWithTheKnownServer() {
        let r = resolve("  \(token) \n", typed: "https://ignored.tailnet.example", known: known)
        XCTAssertEqual(try? r.get(), Credentials(baseURL: known, token: token))
    }

    func testALoneTokenGoesWithTheTypedAddressCheckedLikeLineOne() {
        XCTAssertEqual(try? resolve(token, typed: " https://Studio.tailnet.Example:8643/ ").get(), Credentials(baseURL: known, token: token))
        for bad in ["http://studio.tailnet.example:8643", "https://studio.tailnet.example:8643/api/health",
                    "https://user:pw@studio.tailnet.example:8643", "studio.tailnet.example:8643", "studio.tailnet.example"] {
            guard case .failure(.badURL) = resolve(token, typed: bad) else { return XCTFail("accepted \(bad)") }
        }
    }

    func testALoneTokenWithoutAnyAddressSaysSo() {
        XCTAssertEqual(resolve(token), .failure(.missingURL))
        XCTAssertEqual(resolve(token, typed: "   "), .failure(.missingURL))
    }

    func testALoneTokenOverLoopbackHTTPOnlyWhenAllowed() {
        guard case .failure(.badURL) = resolve(token, typed: "http://127.0.0.1:8771") else { return XCTFail() }
        XCTAssertEqual(try? resolve(token, typed: "http://127.0.0.1:8771", loopback: true).get().baseURL.absoluteString, "http://127.0.0.1:8771")
    }

    func testALoneBadTokenIsRefused() {
        XCTAssertEqual(resolve("two words", known: known), .failure(.badToken))
    }

    func testTwoLinesStillParseAsTheSetupText() {
        XCTAssertEqual(try? resolve("https://studio.tailnet.example:8643\n\(token)", typed: "https://other.tailnet.example", known: nil).get(),
                       Credentials(baseURL: known, token: token))
        // A lone address is the setup text without its token.
        XCTAssertEqual(resolve("https://studio.tailnet.example:8643", known: known), .failure(.missingToken))
        XCTAssertEqual(resolve(""), .failure(.empty))
    }

    // MARK: Health

    func testSignInNeedsOkAndReach() throws {
        func health(_ json: String) throws -> Health { try JSONDecoder().decode(Health.self, from: Data(json.utf8)) }
        XCTAssertTrue(try JSONDecoder().decode(Health.self, from: Fixture.data("health.json")).confirmsSignIn)
        XCTAssertFalse(try health(#"{"reach": "tailnet"}"#).ok, "a missing ok is false")
        XCTAssertFalse(try health(#"{"reach": "tailnet"}"#).confirmsSignIn)
        XCTAssertFalse(try health(#"{"ok": true}"#).confirmsSignIn)
        XCTAssertFalse(try health(#"{"ok": false, "reach": "tailnet"}"#).confirmsSignIn)
        XCTAssertFalse(try health(#"{"ok": true, "reach": ""}"#).confirmsSignIn)
        XCTAssertTrue(try health(#"{"ok": true, "reach": "tailnet"}"#).confirmsSignIn)
    }

    func testCredentialsNeverPrintTheToken() {
        let c = Credentials(baseURL: URL(string: "https://studio.tailnet.example:8643")!, token: token)
        XCTAssertFalse(String(describing: c).contains(token))
        XCTAssertFalse(String(reflecting: c).contains(token))
        XCTAssertFalse("\(c)".contains(token))
    }
}

final class ErrorMappingTests: XCTestCase {
    func testStatusMapping() throws {
        XCTAssertEqual(HelmError.from(status: 401, body: Data(#"{"error":{"code":"unauthorized","detail":"sign in"}}"#.utf8)), .tokenRejected)
        XCTAssertEqual(HelmError.from(status: 401, body: nil), .tokenRejected)
        XCTAssertEqual(HelmError.from(status: 403, body: try Fixture.data("csrf-cross-site-403.json")),
                       .forbidden(detail: "a POST marked cross-site by the browser is refused; writes are only taken from this dashboard's own page"))
        XCTAssertEqual(HelmError.from(status: 403, body: Data("<html>".utf8)), .forbidden(detail: nil))
        XCTAssertEqual(HelmError.from(status: 404, body: try Fixture.data("project-unknown-404.json")),
                       .http(status: 404, code: "not_found", detail: "no project with the slug 'nope'"))
        XCTAssertEqual(HelmError.from(status: 409, body: try Fixture.data("write-idea-promote-not-open-409.json")).message,
                       "only an open idea can be promoted, and this one is done")
        XCTAssertEqual(HelmError.from(status: 400, body: try Fixture.data("write-idea-add-empty-title-400.json")).message,
                       "a title is 1 to 200 characters, and this one is 0")
    }

    func testNeedsConfirmCarriesTheRepo() {
        let body = #"{"needs_confirm": true, "repo": "example/keel", "error": {"code": "needs_confirm", "detail": "example/keel is not yours, so other people will read this issue"}}"#
        XCTAssertEqual(HelmError.from(status: 409, body: Data(body.utf8)),
                       .needsConfirm(repo: "example/keel", detail: "example/keel is not yours, so other people will read this issue"))
    }

    func testNonJSONErrorSaysTheStatus() {
        XCTAssertEqual(HelmError.from(status: 502, body: Data("Bad Gateway".utf8)).message, "helm answered 502 bad gateway")
        XCTAssertEqual(HelmError.from(status: 500, body: nil).message, "helm answered 500 internal server error")
    }

    func testNetworkFailures() {
        XCTAssertEqual(HelmError.from(URLError(.notConnectedToInternet)), .unreachable(.offline))
        XCTAssertEqual(HelmError.from(URLError(.timedOut)), .unreachable(.timedOut))
        XCTAssertEqual(HelmError.from(URLError(.cannotFindHost)), .unreachable(.hostNotFound))
        XCTAssertEqual(HelmError.from(URLError(.cannotConnectToHost)), .unreachable(.cannotConnect))
        XCTAssertEqual(HelmError.from(URLError(.serverCertificateUntrusted)), .unreachable(.secureConnection))
        XCTAssertEqual(HelmError.from(URLError(.cancelled)), .cancelled)
        XCTAssertEqual(HelmError.from(CancellationError()), .cancelled)
        XCTAssertTrue(HelmError.unreachable(.offline).message.hasPrefix("Could not reach helm (this phone is offline)."))
    }

    func testSignInMessagesNameTheCase() {
        XCTAssertTrue(HelmError.tokenRejected.signInMessage.hasPrefix("Token rejected."))
        XCTAssertTrue(HelmError.forbidden(detail: "x").signInMessage.hasPrefix("Wrong host."))
        XCTAssertTrue(HelmError.unreachable(.timedOut).signInMessage.hasPrefix("Cannot reach the Mac"))
        XCTAssertTrue(HelmError.http(status: 500, code: "internal", detail: "KeyError").signInMessage.contains("500"))
    }

    func testNoMessageUsesADash() {
        let all: [HelmError] = [.tokenRejected, .forbidden(detail: nil), .unreachable(.offline), .unreachable(.hostNotFound),
                                .http(status: 500, code: nil, detail: "x"), .unreadable, .cancelled]
        for e in all {
            XCTAssertFalse(e.message.contains("\u{2014}") || e.message.contains("\u{2013}"), e.message)
            XCTAssertFalse(e.signInMessage.contains("\u{2014}") || e.signInMessage.contains("\u{2013}"), e.signInMessage)
        }
    }
}

final class TimeTests: XCTestCase {
    private let now = HelmTime.instant("2026-12-07T17:00:00Z")!

    func testParsesEveryOffsetForm() {
        let a = HelmTime.instant("2026-12-07T12:00:00-05:00")
        XCTAssertEqual(a, HelmTime.instant("2026-12-07T17:00:00Z"))
        XCTAssertEqual(a, HelmTime.instant("2026-12-07T17:00:00+00:00"))
        XCTAssertEqual(a, HelmTime.instant("2026-12-07T17:00:00.000Z"))
        XCTAssertNil(HelmTime.instant("yesterday"))
    }

    func testAgeWording() {
        XCTAssertEqual(HelmTime.age("2026-12-07T16:59:30Z", now: now), "just now")
        XCTAssertEqual(HelmTime.age("2026-12-07T16:59:00Z", now: now), "1 minute ago")
        XCTAssertEqual(HelmTime.age("2026-12-07T14:00:00Z", now: now), "3 hours ago")
        XCTAssertEqual(HelmTime.age("2026-12-06T17:00:00Z", now: now), "1 day ago")
        XCTAssertEqual(HelmTime.age("2026-11-20T17:00:00Z", now: now), "2 weeks ago")
        XCTAssertEqual(HelmTime.age("2025-12-07T07:00:00+00:00", now: now), "12 months ago")
        XCTAssertEqual(HelmTime.age("2023-12-07T07:00:00+00:00", now: now), "3 years ago")
        XCTAssertEqual(HelmTime.age("2026-12-07T20:00:00Z", now: now), "in 3 hours")
        XCTAssertEqual(HelmTime.age("garbage", now: now), "at an unreadable time")
    }

    func testCalendarWording() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(HelmTime.daysAgo("2026-12-07", today: "2026-12-07"), "today")
        XCTAssertEqual(HelmTime.daysAgo("2026-12-06", today: "2026-12-07"), "yesterday")
        XCTAssertEqual(HelmTime.daysAgo("2026-09-26", today: "2026-12-07"), "72 days ago")
        XCTAssertEqual(HelmTime.dueLabel("2026-12-01", today: "2026-12-07", locale: us), "overdue")
        XCTAssertEqual(HelmTime.dueLabel("2026-12-07", today: "2026-12-07", locale: us), "due today")
        XCTAssertEqual(HelmTime.dueLabel("2026-12-20", today: "2026-12-07", locale: us), "due Dec 20")
        XCTAssertEqual(HelmTime.shortDate("2027-01-05", today: "2026-12-07", locale: us), "Jan 5, 2027")
    }

    func testAPIDatesAreGregorianWhateverTheCalendarShown() {
        let day = HelmTime.day("2026-12-07")!
        XCTAssertEqual(HelmTime.localDate(day), "2026-12-07")
        XCTAssertEqual(HelmTime.apiCalendar.identifier, .gregorian)
        XCTAssertEqual(HelmTime.apiCalendar.timeZone, TimeZone.current)
        // A Buddhist calendar would write this day as 2569; the API never sees that.
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = .current
        XCTAssertEqual(buddhist.component(.year, from: day), 2569)
        XCTAssertEqual(HelmTime.localDate(day), "2026-12-07")
        // Display keeps the user's calendar.
        let thai = Locale(identifier: "th_TH@calendar=buddhist")
        XCTAssertTrue(HelmTime.shortDate("2027-01-05", today: "2026-12-07", locale: thai).contains("2570"))
        XCTAssertEqual(HelmTime.dueLabel("2026-12-01", today: "2026-12-07", locale: thai), "overdue")
    }

    func testBytes() {
        XCTAssertEqual(ByteText.gb(68_719_476_736, base: 1024), "64 GB")
        XCTAssertEqual(ByteText.gb(19_756_849_561, base: 1024), "18.4 GB")
        XCTAssertEqual(ByteText.gb(2_000_000_000_000, base: 1000), "2 TB")
        XCTAssertEqual(ByteText.gb(512_000_000_000, base: 1000), "512 GB")
    }

    func testEditSendsOnlyWhatChanged() {
        let idea = Idea(id: "2026-12-07-a", title: "Pack for Lisbon", created: "2026-12-07", notes: "Adapters")
        XCTAssertEqual(IdeaWriter.editFields(idea, title: " Pack  for Lisbon ", notes: "Adapters\n", project: nil), [:])
        XCTAssertEqual(IdeaWriter.editFields(idea, title: "Pack for Lisbon", notes: "  ", project: ""), ["notes": .null])
        XCTAssertEqual(IdeaWriter.editFields(idea, title: "Pack the bags", notes: "Adapters", project: "Keel"),
                       ["title": .string("Pack the bags"), "project": .string("Keel")])
    }
}
