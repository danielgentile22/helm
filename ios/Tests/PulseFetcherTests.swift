import XCTest
@testable import Helm

/// The widget's fetch with a fake keychain and network: a sign-in that changes while the request
/// is out, and a remembered answer bound to one sign-in.
final class PulseFetcherTests: XCTestCase {
    private let url = URL(string: "https://studio.tailnet.example:8643")!
    private var defaults: UserDefaults!
    private let suite = "PulseFetcherTests"

    private var healthy: PulseReply {
        let at = ISO8601DateFormatter().string(from: Date())
        return .answer(status: 200, body: Data(#"{"ok": true, "checkedAt": "\#(at)", "failing": []}"#.utf8))
    }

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

    private var remembered: Data? { defaults.data(forKey: PulseFetcher.memoryKey) }

    func testASignOutDuringTheRequestSavesNothingAndIsSignedOut() async {
        var keychain: Result<SignIn?, KeychainError> = .success(signIn("a"))
        let state = await PulseFetcher.current(defaults: defaults, load: { keychain }, ask: { _ in
            keychain = .success(nil)
            return self.healthy
        })
        XCTAssertEqual(state, .signedOut)
        XCTAssertNil(remembered)
    }

    func testANewSignInDuringTheRequestIsAskedAgainAndTheOldAnswerIsNotKept() async {
        var keychain: Result<SignIn?, KeychainError> = .success(signIn("a"))
        var asked: [String] = []
        let state = await PulseFetcher.current(defaults: defaults, load: { keychain }, ask: { creds in
            asked.append(creds.token)
            if asked.count == 1 {
                keychain = .success(self.signIn("b", token: "fictional-token-two"))
                return self.healthy
            }
            return .noAnswer(timedOut: true)
        })
        XCTAssertEqual(asked, ["fictional-token", "fictional-token-two"])
        XCTAssertEqual(state, .unreachable(timedOut: true, last: nil), "the first sign-in's green is not the new one's")
        XCTAssertNil(remembered)
    }

    func testASignInAtTheSameAddressStartsFresh() async {
        let first = signIn("a")
        var state = await PulseFetcher.current(defaults: defaults, load: { .success(first) }, ask: { _ in self.healthy })
        XCTAssertEqual(state.tone, .green)
        XCTAssertNotNil(remembered)

        // The same sign-in times out: its own last answer shows.
        state = await PulseFetcher.current(defaults: defaults, load: { .success(first) }, ask: { _ in .noAnswer(timedOut: true) })
        guard case .unreachable(true, let last?) = state else { return XCTFail("\(state)") }
        XCTAssertNil(last.failing)

        // Signed out and in again at the same address: a new ID, so nothing from before.
        let again = signIn("b")
        state = await PulseFetcher.current(defaults: defaults, load: { .success(again) }, ask: { _ in .noAnswer(timedOut: true) })
        XCTAssertEqual(state, .unreachable(timedOut: true, last: nil))
    }

    func testSignedOutForgetsTheLastAnswer() async {
        let first = signIn("a")
        _ = await PulseFetcher.current(defaults: defaults, load: { .success(first) }, ask: { _ in self.healthy })
        XCTAssertNotNil(remembered)
        let state = await PulseFetcher.current(defaults: defaults, load: { .success(nil) }, ask: { _ in self.healthy })
        XCTAssertEqual(state, .signedOut)
        XCTAssertNil(remembered)
    }

    func testALockedKeychainShowsOnlyTheLastSeenSignInsAnswer() async {
        let a = signIn("a"), b = signIn("b", token: "fictional-token-two")
        _ = await PulseFetcher.current(defaults: defaults, load: { .success(a) }, ask: { _ in self.healthy })
        // Replaced by B, which times out: A's green is not B's.
        var state = await PulseFetcher.current(defaults: defaults, load: { .success(b) }, ask: { _ in .noAnswer(timedOut: true) })
        XCTAssertEqual(state, .unreachable(timedOut: true, last: nil))
        // Then the keychain locks: still nothing from A.
        let locked = KeychainError(status: errSecInteractionNotAllowed)
        state = await PulseFetcher.current(defaults: defaults, load: { .failure(locked) }, ask: { _ in self.healthy })
        XCTAssertEqual(state, .noCredentials(locked: true, last: nil))
        XCTAssertNil(PulseFace(state, now: Date()).lastShort, "no was OK from A")

        // Once B has its own answer, a locked keychain shows it.
        _ = await PulseFetcher.current(defaults: defaults, load: { .success(b) }, ask: { _ in self.healthy })
        state = await PulseFetcher.current(defaults: defaults, load: { .failure(locked) }, ask: { _ in self.healthy })
        XCTAssertEqual(PulseFace(state, now: Date()).lastShort, "was OK")
    }

    func testASignInChangingTwiceDuringOneFetchIsNeverNoAnswer() async {
        let c = signIn("c", token: "fictional-third")
        _ = await PulseFetcher.current(defaults: defaults, load: { .success(c) }, ask: { _ in self.healthy })

        // A, then B during the first request, then C during the second: stale, with C's answer.
        var keychain: Result<SignIn?, KeychainError> = .success(signIn("a"))
        var asks = 0
        var state = await PulseFetcher.current(defaults: defaults, load: { keychain }, ask: { _ in
            asks += 1
            keychain = .success(asks == 1 ? self.signIn("b", token: "fictional-token-two") : c)
            return self.healthy
        })
        guard case .stale(let last?) = state else { return XCTFail("\(state)") }
        XCTAssertNil(last.failing)

        // The second change locks the keychain instead: the keychain state, not No answer.
        keychain = .success(signIn("a"))
        asks = 0
        state = await PulseFetcher.current(defaults: defaults, load: { keychain }, ask: { _ in
            asks += 1
            keychain = asks == 1 ? .success(self.signIn("b", token: "fictional-token-two")) : .failure(KeychainError(status: errSecInteractionNotAllowed))
            return self.healthy
        })
        XCTAssertEqual(state, .noCredentials(locked: true, last: nil))

        // A new sign-in with no answer of its own: stale with nothing.
        keychain = .success(signIn("a"))
        asks = 0
        state = await PulseFetcher.current(defaults: defaults, load: { keychain }, ask: { _ in
            asks += 1
            keychain = .success(self.signIn(asks == 1 ? "b" : "d", token: "fictional-token-two"))
            return .noAnswer(timedOut: true)
        })
        XCTAssertEqual(state, .stale(last: nil))
    }
}
