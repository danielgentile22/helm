import XCTest
@testable import Helm

/// Answers every request in front of the network, and keeps what was asked. Tests run one at a
/// time, so the handler is shared.
final class StubProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) -> (status: Int, body: Data))?
    private static var _seen: [URLRequest] = []

    static var handler: ((URLRequest) -> (status: Int, body: Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    static var seen: [URLRequest] { lock.withLock { _seen } }

    /// Seconds every answer waits, for races.
    private static var _delay: TimeInterval?
    static var delay: TimeInterval? {
        get { lock.withLock { _delay } }
        set { lock.withLock { _delay = newValue } }
    }

    static let elsewhere = URL(string: "https://elsewhere.example/collect")!

    static func reset(_ handler: ((URLRequest) -> (status: Int, body: Data))? = nil) {
        lock.withLock {
            _handler = handler
            _seen = []
            _delay = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self._seen.append(request) }
        let (status, body) = Self.handler?(request) ?? (404, Data())
        if let delay = Self.delay { Thread.sleep(forTimeInterval: delay) }
        var headers = ["Content-Type": "application/json"]
        if (300 ..< 400).contains(status) { headers["Location"] = Self.elsewhere.absoluteString }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        if (300 ..< 400).contains(status) {
            // As a server would: offer the redirect, then the 3xx answer if it is refused.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: Self.elsewhere), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static let unauthorized = Data(#"{"error": {"code": "unauthorized", "detail": "sign in"}}"#.utf8)
}

/// Counts calls from any thread.
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func hit() { lock.withLock { n += 1 } }
}

final class ClientTests: XCTestCase {
    private let creds = Credentials(baseURL: URL(string: "https://studio.tailnet.example:8643")!, token: "fictional-client")

    override func setUp() {
        StubProtocol.reset()
    }

    private func client(onUnauthorized: (@Sendable () -> Void)? = nil) -> HelmClient {
        HelmClient(credentials: creds, onUnauthorized: onUnauthorized, protocolClasses: [StubProtocol.self])
    }

    func testReadsAndWritesSendTheBearerTokenAndNoOrigin() async throws {
        let health = try Fixture.data("health.json")
        StubProtocol.reset { r in r.url?.path == "/api/health" ? (200, health) : (201, Data(#"{"id": "x"}"#.utf8)) }
        let c = client()
        _ = try await c.health()
        _ = try? await c.addIdea(title: "Pack the Lisbon adapters", project: nil, due: nil)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.count, 2)
        for r in seen {
            XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer fictional-client")
            XCTAssertNil(r.value(forHTTPHeaderField: "Origin"))
            XCTAssertNil(r.value(forHTTPHeaderField: "Sec-Fetch-Site"))
            XCTAssertNil(r.url?.query, "the token never rides in the URL")
        }
        XCTAssertEqual(seen[1].httpMethod, "POST")
        XCTAssertEqual(seen[1].value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testPercentEncodedPathSegmentsArriveAsSent() async {
        StubProtocol.reset { _ in (404, Data()) }
        let c = client()
        _ = try? await c.dismissAlert("ci:keel#7")
        _ = try? await c.project("keel#2")
        _ = try? await c.routine("integrity:check", .run)
        let paths = StubProtocol.seen.compactMap { $0.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath } }
        XCTAssertEqual(paths, ["/api/alerts/ci%3Akeel%237/dismiss", "/api/projects/keel%232", "/api/routines/integrity%3Acheck/run"])
        XCTAssertTrue(StubProtocol.seen.allSatisfy { $0.url?.fragment == nil })
    }

    func testA401CallsTheCallbackAndOtherErrorsDoNot() async {
        let counter = CallCounter()
        let c = client(onUnauthorized: { counter.hit() })
        StubProtocol.reset { _ in (401, StubProtocol.unauthorized) }
        do {
            _ = try await c.alerts()
            XCTFail("expected a 401")
        } catch {
            XCTAssertEqual(HelmError.from(error), .tokenRejected)
        }
        XCTAssertEqual(counter.count, 1)

        StubProtocol.reset { _ in (500, Data()) }
        _ = try? await c.alerts()
        XCTAssertEqual(counter.count, 1, "a 500 is not a rejected token")
    }

    func testAnInvalidatedClientSendsNothing() async {
        StubProtocol.reset { _ in (200, Data("{}".utf8)) }
        let c = client()
        c.invalidate()
        do {
            _ = try await c.setIdeaStatus("2026-12-07-a", "done")
            XCTFail("an invalidated client must not send")
        } catch {
            XCTAssertEqual(HelmError.from(error), .cancelled)
        }
        XCTAssertTrue(StubProtocol.seen.isEmpty)
    }

    func testARedirectIsNeverFollowed() async {
        StubProtocol.reset { r in r.url?.host == StubProtocol.elsewhere.host ? (200, Data("{}".utf8)) : (302, Data()) }
        let counter = CallCounter()
        let c = client(onUnauthorized: { counter.hit() })
        do {
            _ = try await c.alerts()
            XCTFail("a redirect must not succeed")
        } catch {
            XCTAssertEqual(HelmError.from(error), .http(status: 302, code: "redirect",
                                                        detail: "helm answered with a redirect (302), which this app never follows."))
        }
        // The widget's raw read sees the 3xx as it came.
        let raw = try? await c.raw("/api/pulse")
        XCTAssertEqual(raw?.status, 302)
        XCTAssertFalse(StubProtocol.seen.contains { $0.url?.host == StubProtocol.elsewhere.host }, "the token went elsewhere")
        XCTAssertEqual(counter.count, 0)
    }
}
