import Foundation

/// Talks to the dashboard server with the app token (ADR 0045). Every request sends
/// `Authorization: Bearer <token>`, never an `Origin` or `Sec-Fetch-Site`; writes are JSON bodies
/// with a `Content-Length`. Compiled into the widget too, so it holds no UI state.
final class HelmClient: @unchecked Sendable {
    let credentials: Credentials
    private let session: URLSession
    private let noRedirects = NoRedirects()
    /// Called on any 401, so the app can ask for a new token. Fixed when the client is made, so
    /// the app can bind it to the session that made this client. The widget leaves it nil.
    let onUnauthorized: (@Sendable () -> Void)?

    /// `protocolClasses` puts URL protocols in front of the network, for tests.
    init(credentials: Credentials, timeout: TimeInterval = 15, onUnauthorized: (@Sendable () -> Void)? = nil,
         protocolClasses: [AnyClass] = []) {
        self.credentials = credentials
        self.onUnauthorized = onUnauthorized
        let config = URLSessionConfiguration.ephemeral
        if !protocolClasses.isEmpty { config.protocolClasses = protocolClasses + (config.protocolClasses ?? []) }
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    deinit { session.invalidateAndCancel() }

    private let lock = NSLock()
    private var _invalidated = false

    /// Ends this client with its session: requests on the way are cancelled, and any made later
    /// (a write queued behind another) fail as cancelled before anything is sent.
    func invalidate() {
        lock.withLock { _invalidated = true }
        session.invalidateAndCancel()
    }

    var isInvalidated: Bool { lock.withLock { _invalidated } }

    // MARK: Reads

    func health() async throws -> Health { try await get("/api/health") }
    func projects() async throws -> ProjectsResponse { try await get("/api/projects") }
    func project(_ slug: String) async throws -> ProjectDetail { try await get("/api/projects/\(HelmLink.pathSegment(slug))") }
    func ideas(_ filter: IdeaFilter) async throws -> IdeasResponse { try await get("/api/ideas?status=\(filter.rawValue)") }
    func background() async throws -> BackgroundResponse { try await get("/api/background") }
    func devices() async throws -> DevicesResponse { try await get("/api/devices") }
    func alerts() async throws -> AlertsResponse { try await get("/api/alerts") }
    func pulse() async throws -> Pulse { try await get("/api/pulse") }

    // MARK: Writes

    func addIdea(title: String, project: String?, due: String?) async throws -> IdeaWrite {
        try await post("/api/ideas", ["title": .string(title), "project": .optional(project), "due": .optional(due)])
    }

    func setIdeaStatus(_ id: String, _ status: String) async throws -> IdeaWrite {
        try await post("/api/ideas/\(HelmLink.pathSegment(id))/status", ["status": .string(status)])
    }

    func setIdeaDue(_ id: String, _ due: String?) async throws -> IdeaWrite {
        try await post("/api/ideas/\(HelmLink.pathSegment(id))/due", ["due": .optional(due)])
    }

    /// Only the fields that changed: a missing key is unchanged, null clears.
    func editIdea(_ id: String, fields: [String: JSONValue]) async throws -> IdeaWrite {
        try await post("/api/ideas/\(HelmLink.pathSegment(id))/edit", fields)
    }

    func promoteIdea(_ id: String, repo: String?, confirm: Bool) async throws -> PromoteAnswer {
        var body: [String: JSONValue] = [:]
        if let repo { body["repo"] = .string(repo) }
        if confirm { body["confirm"] = .bool(true) }
        return try await post("/api/ideas/\(HelmLink.pathSegment(id))/promote", body)
    }

    func routine(_ name: String, _ action: RoutineAction) async throws -> RoutineWrite {
        try await post("/api/routines/\(HelmLink.pathSegment(name))/\(action.rawValue)", [:])
    }

    func dismissAlert(_ key: String) async throws -> AlertWrite {
        try await post("/api/alerts/\(HelmLink.pathSegment(key))/dismiss", [:])
    }

    func refreshProjects() async throws -> RefreshAnswer {
        try await post("/api/projects/refresh", [:])
    }

    // MARK: Plumbing

    func get<T: Decodable>(_ path: String) async throws -> T {
        try await send(request(path, method: "GET"))
    }

    func post<T: Decodable>(_ path: String, _ body: [String: JSONValue]) async throws -> T {
        var r = try request(path, method: "POST")
        let data = try JSONEncoder().encode(body)
        r.httpBody = data
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        return try await send(r)
    }

    /// A GET whose status and body come back as they arrived, for the widget, which judges every
    /// answer itself. Only a failure to get any answer at all throws.
    func raw(_ path: String) async throws -> (status: Int, body: Data) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request(path, method: "GET"), delegate: noRedirects)
        } catch {
            throw HelmError.from(error)
        }
        guard let http = response as? HTTPURLResponse else { throw HelmError.unreadable }
        return (http.statusCode, data)
    }

    private func request(_ path: String, method: String) throws -> URLRequest {
        guard !isInvalidated else { throw HelmError.cancelled }
        // The path arrives already percent-encoded; joining strings keeps %23 and %3A as they are.
        var base = credentials.baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + path) else { throw HelmError.http(status: 0, code: nil, detail: "That address cannot be used.") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        return r
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: noRedirects)
        } catch {
            throw HelmError.from(error)
        }
        guard let http = response as? HTTPURLResponse else { throw HelmError.unreadable }
        guard (200 ..< 300).contains(http.statusCode) else {
            let error = HelmError.from(status: http.statusCode, body: data)
            if error.isTokenRejected { onUnauthorized?() }
            throw error
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw HelmError.unreadable
        }
    }
}

/// Refuses every redirect, so the bearer token is only ever sent to the address signed in to.
/// The 3xx itself comes back as the answer, and maps to an error.
final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
