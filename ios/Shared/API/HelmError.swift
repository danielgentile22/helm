import Foundation

/// Everything that can go wrong talking to helm, mapped once (spec 0.4). Messages carry the
/// server's `detail` verbatim and never a request header, a token or a full request URL.
enum HelmError: Error, Equatable {
    enum Unreachable: Equatable {
        case offline
        case timedOut
        case hostNotFound
        case cannotConnect
        case secureConnection
        case other(String)

        var why: String {
            switch self {
            case .offline: "this phone is offline"
            case .timedOut: "it took too long to answer"
            case .hostNotFound: "the name did not resolve, so this phone may not be on the tailnet"
            case .cannotConnect: "the Mac did not answer, so it may be asleep or off the tailnet"
            case .secureConnection: "the secure connection failed"
            case .other(let s): s
            }
        }
    }

    /// 401: the app token is wrong or was rotated.
    case tokenRejected
    /// 403: on a read this is a wrong host; the server's words are kept.
    case forbidden(detail: String?)
    case unreachable(Unreachable)
    /// Any other answer outside 2xx. `code` is nil when the body was not helm's error shape.
    case http(status: Int, code: String?, detail: String)
    /// 409 from promote: the repo is not the owner's, and the write waits for `confirm: true`.
    case needsConfirm(repo: String, detail: String)
    /// A 2xx whose body this app could not read.
    case unreadable
    case cancelled

    /// What the tabs show, as the web does.
    var message: String {
        switch self {
        case .tokenRejected:
            "The app token was refused. Paste new setup text."
        case .forbidden(let detail):
            detail ?? "helm refused this request (403 forbidden)."
        case .unreachable(let u):
            "Could not reach helm (\(u.why)). Check the connection and try again."
        case .http(_, _, let detail):
            detail
        case .needsConfirm(_, let detail):
            detail
        case .unreadable:
            "helm answered in a shape this app cannot read."
        case .cancelled:
            "The request was cancelled."
        }
    }

    /// What the sign-in screen shows: one sentence that says what to do next.
    var signInMessage: String {
        switch self {
        case .tokenRejected:
            "Token rejected. The Mac does not know this token; it may have been rotated. Run serve.py --app-token on the Mac and paste the new setup text."
        case .forbidden:
            "Wrong host. The Mac only answers its own tailnet name and port; paste line 1 of the setup text as it is."
        case .unreachable(let u):
            "Cannot reach the Mac (\(u.why)). Check that Tailscale is on and the Mac is awake, then try again."
        case .http(let status, _, let detail):
            "helm answered \(status): \(detail)"
        case .needsConfirm, .unreadable, .cancelled:
            "Something went wrong: \(message)"
        }
    }

    /// Maps an answer outside 2xx from its status and body.
    static func from(status: Int, body: Data?) -> HelmError {
        let parsed = body.flatMap { try? JSONDecoder().decode(ErrorBody.self, from: $0) }
        if status == 401 { return .tokenRejected }
        if (300 ..< 400).contains(status) {
            return .http(status: status, code: "redirect", detail: "helm answered with a redirect (\(status)), which this app never follows.")
        }
        if status == 403 { return .forbidden(detail: parsed?.detail) }
        if status == 409, let parsed, parsed.needsConfirm == true || parsed.code == "needs_confirm" {
            return .needsConfirm(repo: parsed.repo ?? "", detail: parsed.detail ?? "")
        }
        if let parsed, let code = parsed.code {
            return .http(status: status, code: code, detail: parsed.detail ?? code)
        }
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        return .http(status: status, code: nil, detail: "helm answered \(status) \(reason)")
    }

    static func from(_ error: Error) -> HelmError {
        if let e = error as? HelmError { return e }
        if error is CancellationError { return .cancelled }
        if error is DecodingError { return .unreadable }
        guard let u = error as? URLError else { return .unreachable(.other(String(describing: type(of: error)))) }
        switch u.code {
        case .cancelled: return .cancelled
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return .unreachable(.offline)
        case .timedOut: return .unreachable(.timedOut)
        case .cannotFindHost, .dnsLookupFailed: return .unreachable(.hostNotFound)
        case .cannotConnectToHost: return .unreachable(.cannotConnect)
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
             .appTransportSecurityRequiresSecureConnection:
            return .unreachable(.secureConnection)
        default:
            return .unreachable(.other("error \(u.code.rawValue)"))
        }
    }

    var isTokenRejected: Bool { self == .tokenRejected }
}

/// `{"error": {"code", "detail"}}`, with promote's extra top-level fields.
struct ErrorBody: Decodable {
    var code: String?
    var detail: String?
    var needsConfirm: Bool?
    var repo: String?
    var issue: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.object()
        guard let inner = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("error")) else {
            throw DecodingError.keyNotFound(AnyKey("error"), .init(codingPath: [], debugDescription: "not helm's error shape"))
        }
        code = inner.optional("code")
        detail = inner.optional("detail")
        needsConfirm = c.optional("needs_confirm")
        repo = c.optional("repo")
        issue = c.optional("issue")
    }
}
