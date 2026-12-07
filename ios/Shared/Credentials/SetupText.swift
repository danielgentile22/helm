import Foundation

/// The text `serve.py --app-token` copies to the Mac clipboard: line 1 the base URL
/// (https://host:port), line 2 the token. Pure, so it is unit tested.
enum SetupText {
    enum Problem: Error, Equatable {
        case empty
        case missingToken
        case missingURL
        case badURL(String)
        case badToken

        var message: String {
            switch self {
            case .empty:
                "The clipboard is empty. Run serve.py --app-token on the Mac, then paste again."
            case .missingToken:
                "That has the address but no token. Copy both lines from serve.py --app-token."
            case .missingURL:
                "That is only the token. Type the server address first, or copy both lines from serve.py --app-token."
            case .badURL(let why):
                why
            case .badToken:
                "The token should be one line with no spaces. Copy it again from serve.py --app-token."
            }
        }
    }

    /// Both lines, trimmed and checked. Blank lines are skipped.
    static func parse(_ text: String, allowLoopbackHTTP: Bool = false) -> Result<Credentials, Problem> {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return .failure(.empty) }
        let url: URL
        switch validateURL(first, allowLoopbackHTTP: allowLoopbackHTTP) {
        case .success(let u): url = u
        case .failure(let p): return .failure(p)
        }
        guard lines.count >= 2 else { return .failure(.missingToken) }
        switch validateToken(lines[1]) {
        case .success(let token): return .success(Credentials(baseURL: url, token: token))
        case .failure(let p): return .failure(p)
        }
    }

    /// What the sign-in screen checks after a paste. A lone token (one line, no `://`) goes with
    /// the server already known, or else the address typed in the field, and that address is
    /// checked exactly as line 1 of the setup text is. Anything else is the two-line setup text.
    static func resolve(paste text: String, typedURL: String, knownURL: URL?,
                        allowLoopbackHTTP: Bool = false) -> Result<Credentials, Problem> {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count == 1, !lines[0].contains("://") else {
            return parse(text, allowLoopbackHTTP: allowLoopbackHTTP)
        }
        let address = knownURL?.absoluteString ?? typedURL
        guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.missingURL) }
        let url: URL
        switch validateURL(address, allowLoopbackHTTP: allowLoopbackHTTP) {
        case .success(let u): url = u
        case .failure(let p): return .failure(p)
        }
        return validateToken(lines[0]).map { Credentials(baseURL: url, token: $0) }
    }

    /// The base URL: https, a host, an optional port, nothing else. A trailing slash is dropped.
    /// Plain http is allowed only for loopback, and only when the caller says so (debug builds).
    static func validateURL(_ raw: String, allowLoopbackHTTP: Bool = false) -> Result<URL, Problem> {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .failure(.badURL("Enter the server address from line 1 of the setup text.")) }
        while s.hasSuffix("/") { s.removeLast() }
        guard let parts = URLComponents(string: s), let scheme = parts.scheme?.lowercased() else {
            return .failure(.badURL("That address is not a URL. It should look like https://your-mac.your-tailnet.example:8643."))
        }
        guard let host = parts.host, !host.isEmpty else {
            return .failure(.badURL("That address has no host. It should look like https://your-mac.your-tailnet.example:8643."))
        }
        let loopback = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased())
        guard scheme == "https" || (scheme == "http" && loopback && allowLoopbackHTTP) else {
            return .failure(.badURL("The address must start with https://. Copy line 1 of the setup text as it is."))
        }
        guard parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty else {
            return .failure(.badURL("The address should be only https://host:port, with no path after it."))
        }
        var clean = URLComponents()
        clean.scheme = scheme
        clean.host = host.lowercased()
        clean.port = parts.port
        guard let url = clean.url else { return .failure(.badURL("That address is not a URL.")) }
        return .success(url)
    }

    static func validateToken(_ raw: String) -> Result<String, Problem> {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .failure(.missingToken) }
        guard !t.contains(where: { $0.isWhitespace || $0.isNewline }), !t.contains("://") else {
            return .failure(.badToken)
        }
        return .success(t)
    }
}
