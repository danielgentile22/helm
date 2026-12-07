import XCTest
@testable import Helm

/// The Money widget's decoding, figures, words and fetch, with fictional accounts only.
final class MoneyTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let fetched = HelmTime.instant("2026-12-07T13:00:12Z")!

    private func answer() throws -> MoneyAnswer {
        try JSONDecoder().decode(MoneyAnswer.self, from: Fixture.data("money.json"))
    }

    // MARK: Decoding

    func testDecodesTolerantly() throws {
        let a = try answer()
        XCTAssertEqual(a.fetchedDate, fetched)
        XCTAssertNil(a.lastError)
        XCTAssertEqual(a.accounts.map(\.id), ["acct-jordan", "acct-priya-card", "acct-lisbon"], "the account without an id drops alone")
        XCTAssertEqual(a.accounts[0].title, "Jordan Checking · 0042")
        XCTAssertEqual(a.accounts[2].title, "Lisbon Trip Savings", "no mask, no dot")
        XCTAssertTrue(a.accounts[1].isLiability)
        XCTAssertEqual(a.accounts[2].points(.week).map(\.balance), [450, 500], "a point without a number drops alone")
        XCTAssertEqual(a.accounts[2].points(.month), [])
    }

    func testA503ShapeDecodesWithNoAccounts() throws {
        let a = try JSONDecoder().decode(MoneyAnswer.self, from: Data(#"{"fetchedAt": null, "lastError": "no fetch yet", "lastAttemptAt": null, "accounts": []}"#.utf8))
        XCTAssertNil(a.fetchedDate)
        XCTAssertEqual(a.lastError, "no fetch yet")
        XCTAssertEqual(a.accounts, [])
    }

    func testTheMemoryRoundTrips() throws {
        let a = try answer()
        let back = try JSONDecoder().decode(MoneyAnswer.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back, a)
    }

    // MARK: Figures

    func testNetIsAssetsMinusLiabilities() throws {
        let (shown, missing) = try answer().shown(MoneySelection())
        let s = try XCTUnwrap(shown)
        XCTAssertFalse(missing)
        XCTAssertEqual(s.total.title, "NET")
        XCTAssertEqual(s.total.balance, 1234.5 - 200 + 500, accuracy: 0.001)
        XCTAssertTrue(s.accounts.isEmpty)
        // 12-01: 1180 - 100 + 450 (savings before its history: its first point)
        // 12-04: 1200 - 100 + 450 (card carries 12-01)
        // 12-07: 1234.5 - 200 + 500
        XCTAssertEqual(s.total.history, [1530, 1550, 1534.5])
        XCTAssertEqual(s.total.change ?? 0, 4.5, accuracy: 0.001)
    }

    func testOneChosenLiabilityKeepsCopilotsSignAndIsOwed() throws {
        let (shown, _) = try answer().shown(MoneySelection(accountIDs: ["acct-priya-card"], period: .week))
        let f = try XCTUnwrap(shown).total
        XCTAssertTrue(f.owed)
        XCTAssertEqual(f.balance, 200)
        XCTAssertEqual(f.history, [100, 200])
        XCTAssertEqual(MoneyFace.change(f), "+$100 · +100%")
    }

    func testChosenAccountsKeepTheirOrderAndAtMostThree() throws {
        let sel = MoneySelection(accountIDs: ["acct-lisbon", "acct-jordan", "acct-lisbon", "gone", "acct-priya-card"])
        XCTAssertEqual(sel.accountIDs, ["acct-lisbon", "acct-jordan", "gone"])
        let s = try XCTUnwrap(answer().shown(sel).shown)
        XCTAssertEqual(s.accounts.map(\.name), ["Lisbon Trip Savings", "Jordan Checking"], "an account helm no longer lists is left out")
        XCTAssertEqual(s.total.title, "NET · 2 ACCOUNTS")
        XCTAssertEqual(s.total.balance, 1734.5, accuracy: 0.001)
    }

    func testOnlyMissingAccountsSaySo() throws {
        let face = MoneyFace(.answered(try answer()), selection: MoneySelection(accountIDs: ["gone"]), now: fetched, timeZone: utc)
        XCTAssertNil(face.shown)
        XCTAssertEqual(face.message, "Account not found")
        XCTAssertEqual(face.footer, "CHOOSE IT AGAIN")
    }

    func testAMonthWithoutHistoryIsOnePoint() throws {
        let (shown, _) = try answer().shown(MoneySelection(accountIDs: ["acct-lisbon"], period: .month))
        let f = try XCTUnwrap(shown).total
        XCTAssertEqual(f.history, [500])
        XCTAssertNil(f.change)
        XCTAssertNil(MoneyFace.change(f))
    }

    // MARK: Words

    func testFreshIsAsOfWithNoAlarm() throws {
        let face = MoneyFace(.answered(try answer()), selection: MoneySelection(), now: fetched.addingTimeInterval(30 * 60), timeZone: utc)
        XCTAssertNotNil(face.shown)
        XCTAssertEqual(face.footer, "AS OF 1:00")
        XCTAssertFalse(face.alarm)
    }

    func testOverTwoHoursOldIsStale() throws {
        let face = MoneyFace(.answered(try answer()), selection: MoneySelection(), now: fetched.addingTimeInterval(2 * 3600 + 60), timeZone: utc)
        XCTAssertEqual(face.footer, "STALE · AS OF 1:00")
        XCTAssertTrue(face.alarm)
    }

    func testALastErrorIsStaleEvenWhenRecent() throws {
        var a = try answer()
        a.lastError = "copilot timed out"
        let face = MoneyFace(.answered(a), selection: MoneySelection(), now: fetched, timeZone: utc)
        XCTAssertEqual(face.footer, "STALE · AS OF 1:00")
    }

    func testAnotherDayShowsTheDate() throws {
        let face = MoneyFace(.unreachable(last: try answer()), selection: MoneySelection(), now: fetched.addingTimeInterval(86400), timeZone: utc)
        XCTAssertEqual(face.footer, "NO HELM · AS OF DEC 7")
    }

    func testFailuresKeepTheLastAnswer() throws {
        let a = try answer()
        let now = fetched.addingTimeInterval(60)
        func footer(_ s: MoneyState) -> String { MoneyFace(s, selection: MoneySelection(), now: now, timeZone: utc).footer }
        XCTAssertEqual(footer(.rejected(last: a)), "TOKEN REJECTED · AS OF 1:00")
        XCTAssertEqual(footer(.unreachable(last: a)), "NO HELM · AS OF 1:00")
        XCTAssertEqual(footer(.serverError(500, last: a)), "HELM ERROR · AS OF 1:00")
        XCTAssertEqual(footer(.waiting(lastError: "x", last: a)), "STALE · AS OF 1:00")
        XCTAssertEqual(footer(.keychain(KeychainError(status: errSecInteractionNotAllowed), last: a)), "LOCKED · AS OF 1:00")
    }

    func testFailuresWithoutAnAnswerSayWhatHappened() {
        func face(_ s: MoneyState) -> MoneyFace { MoneyFace(s, selection: MoneySelection(), now: fetched, timeZone: utc) }
        XCTAssertEqual(face(.signedOut).message, "Sign in to Helm")
        XCTAssertFalse(face(.signedOut).alarm)
        XCTAssertEqual(face(.rejected(last: nil)).footer, "TOKEN REJECTED")
        XCTAssertEqual(face(.unreachable(last: nil)).footer, "NO HELM · ON THE TAILNET?")
        XCTAssertEqual(face(.serverError(500, last: nil)).footer, "HELM ERROR 500")
        XCTAssertEqual(face(.serverError(0, last: nil)).footer, "HELM ERROR · BAD ANSWER")
        XCTAssertEqual(face(.waiting(lastError: "no fetch yet", last: nil)).message, "Waiting for balances")
        for s: MoneyState in [.rejected(last: nil), .unreachable(last: nil), .serverError(500, last: nil), .signedOut] {
            XCTAssertNil(face(s).shown)
        }
    }

    func testFormatting() {
        XCTAssertEqual(MoneyFace.money(5430.18), "$5,430")
        XCTAssertEqual(MoneyFace.money(42.5), "$42.50")
        XCTAssertEqual(MoneyFace.money(-1200), "\u{2212}$1,200")
        XCTAssertEqual(MoneyFace.money(-0.001), "$0.00")
        XCTAssertEqual(MoneyFace.signedMoney(-45), "\u{2212}$45.00")
        XCTAssertEqual(MoneyFace.signedMoney(0), "$0.00")
        XCTAssertEqual(MoneyFace.percent(7.44), "+7.4%")
        XCTAssertEqual(MoneyFace.percent(-12.4), "\u{2212}12%")
        XCTAssertEqual(MoneyFace.percent(0.01), "0%")
    }

    func testTheTimelineAddsTheMomentItTurnsStale() throws {
        let a = try answer()
        let soon = fetched.addingTimeInterval(2 * 3600 - 10 * 60)
        XCTAssertEqual(MoneyTimeline.dates(.answered(a), now: soon).count, 2)
        XCTAssertEqual(MoneyTimeline.dates(.answered(a), now: fetched).count, 1, "turning stale after the next refresh needs no entry")
        XCTAssertEqual(MoneyTimeline.dates(.unreachable(last: a), now: soon).count, 1)
    }

    func testTheSampleIsTheDemoCast() {
        let names = MoneyAnswer.sample().accounts.map(\.name)
        XCTAssertEqual(names, ["Jordan Checking", "Lisbon Trip Savings", "Priya Visa"])
    }
}

/// The widget's fetch with a fake keychain and network.
final class MoneyFetcherTests: XCTestCase {
    private let url = URL(string: "https://studio.tailnet.example:8643")!
    private let suite = "MoneyFetcherTests"
    private var defaults: UserDefaults!

    override func setUp() {
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private func signIn(_ id: String, token: String = "fictional-token") -> SignIn {
        SignIn(credentials: Credentials(baseURL: url, token: token), id: id)
    }

    private func ok() throws -> MoneyReply { .answer(status: 200, body: try Fixture.data("money.json")) }

    func testAGoodAnswerIsRememberedAndShownOnAFailure() async throws {
        let a = signIn("a")
        let reply = try ok()
        var state = await MoneyFetcher.current(defaults: defaults, load: { .success(a) }, ask: { _ in reply })
        guard case .answered(let fresh) = state else { return XCTFail("\(state)") }
        state = await MoneyFetcher.current(defaults: defaults, load: { .success(a) }, ask: { _ in .noAnswer })
        XCTAssertEqual(state, .unreachable(last: fresh))
        state = await MoneyFetcher.current(defaults: defaults, load: { .success(a) },
                                           ask: { _ in .answer(status: 401, body: Data(#"{"error": {"code": "unauthorized"}}"#.utf8)) })
        XCTAssertEqual(state, .rejected(last: fresh))
        state = await MoneyFetcher.current(defaults: defaults, load: { .success(a) }, ask: { _ in .answer(status: 200, body: Data("<html>".utf8)) })
        XCTAssertEqual(state, .serverError(0, last: fresh))
        state = await MoneyFetcher.current(defaults: defaults, load: { .failure(KeychainError(status: errSecInteractionNotAllowed)) }, ask: { _ in reply })
        XCTAssertEqual(state, .keychain(KeychainError(status: errSecInteractionNotAllowed), last: fresh))
    }

    func testA503IsWaiting() async {
        let state = await MoneyFetcher.current(defaults: defaults, load: { .success(self.signIn("a")) }, ask: { _ in
            .answer(status: 503, body: Data(#"{"fetchedAt": null, "lastError": "no fetch yet", "accounts": []}"#.utf8))
        })
        XCTAssertEqual(state, .waiting(lastError: "no fetch yet", last: nil))
    }

    func testANewSignInStartsFreshAndSignedOutForgets() async throws {
        let reply = try ok()
        _ = await MoneyFetcher.current(defaults: defaults, load: { .success(self.signIn("a")) }, ask: { _ in reply })
        var state = await MoneyFetcher.current(defaults: defaults, load: { .success(self.signIn("b")) }, ask: { _ in .noAnswer })
        XCTAssertEqual(state, .unreachable(last: nil))
        state = await MoneyFetcher.current(defaults: defaults, load: { .success(nil) }, ask: { _ in reply })
        XCTAssertEqual(state, .signedOut)
        XCTAssertNil(defaults.data(forKey: MoneyFetcher.memoryKey))
    }

    func testASignOutDuringTheRequestKeepsNothing() async throws {
        var keychain: Result<SignIn?, KeychainError> = .success(signIn("a"))
        let reply = try ok()
        let state = await MoneyFetcher.current(defaults: defaults, load: { keychain }, ask: { _ in
            keychain = .success(nil)
            return reply
        })
        XCTAssertEqual(state, .signedOut)
        XCTAssertNil(defaults.data(forKey: MoneyFetcher.memoryKey))
    }
}
