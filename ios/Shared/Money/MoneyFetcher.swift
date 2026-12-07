import Foundation
import os

/// What `/api/money` answered, or that nothing did.
enum MoneyReply: Equatable, Sendable {
    case answer(status: Int, body: Data)
    case noAnswer
}

/// Asks helm for the balances with the app's own credentials from the shared keychain (the app
/// token opens `/api/money`, ADR 0049), and keeps the last good answer in this process's own
/// defaults, keyed to the sign-in, so a failure shows it as stale. The token is never logged; a
/// Debug build logs the status code only.
enum MoneyFetcher {
    static let timeout: TimeInterval = 12
    static let memoryKey = "money.last.v1"
    /// The sign-in ID of the last successful keychain read, so a locked keychain shows only the
    /// answer that belongs to the sign-in seen last.
    static let lastSeenKey = "money.signin.v1"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "helm", category: "money")

    struct Memory: Codable, Equatable {
        var signIn: String
        var answer: MoneyAnswer
    }

    /// Fetches, decides, remembers. Never throws. `load` and `ask` are the keychain and the
    /// network, swapped by tests.
    static func current(defaults: UserDefaults = .standard,
                        load: () -> Result<SignIn?, KeychainError> = CredentialStore.loadSignIn,
                        ask: (Credentials) async -> MoneyReply = { await reply(for: $0) }) async -> MoneyState {
        var loaded = note(load(), defaults: defaults)
        // A sign-in that changes while the request is out is asked again once, with the new one.
        for _ in 0 ..< 2 {
            let signIn: SignIn
            switch loaded {
            case .failure(let e): return .keychain(e, last: last(for: loaded, defaults: defaults))
            case .success(nil):
                defaults.removeObject(forKey: memoryKey)
                return .signedOut
            case .success(let s?): signIn = s
            }
            let reply = await ask(signIn.credentials)
            // Read again after the network: a sign out or a new sign-in while the request was out
            // must not save this answer or show it.
            let after = note(load(), defaults: defaults)
            if after != .success(signIn) {
                loaded = after
                continue
            }
            return decide(reply, signIn: signIn, defaults: defaults)
        }
        // Changed twice during one fetch: nothing is kept, and the newest sign-in's last answer
        // shows as stale.
        switch loaded {
        case .success(nil):
            defaults.removeObject(forKey: memoryKey)
            return .signedOut
        case .failure(let e): return .keychain(e, last: last(for: loaded, defaults: defaults))
        case .success: return .unreachable(last: last(for: loaded, defaults: defaults))
        }
    }

    private static func decide(_ reply: MoneyReply, signIn: SignIn, defaults: UserDefaults) -> MoneyState {
        let last = last(for: .success(signIn), defaults: defaults)
        let state: MoneyState
        switch reply {
        case .noAnswer:
            state = .unreachable(last: last)
        case .answer(let status, let body):
            let answer = try? JSONDecoder().decode(MoneyAnswer.self, from: body)
            switch status {
            case 200:
                if let answer, answer.fetchedDate != nil {
                    if let data = try? JSONEncoder().encode(Memory(signIn: signIn.id, answer: answer)) {
                        defaults.set(data, forKey: memoryKey)
                    }
                    state = .answered(answer)
                } else if let answer, answer.fetchedAt == nil {
                    state = .waiting(lastError: answer.lastError, last: last)
                } else {
                    state = .serverError(0, last: last)
                }
            case 503: state = .waiting(lastError: answer?.lastError, last: last)
            case 401: state = .rejected(last: last)
            default: state = .serverError(status, last: last)
            }
            #if DEBUG
            log.notice("money: answered \(status, privacy: .public)")
            #endif
        }
        return state
    }

    /// Remembers which sign-in a successful keychain read found (none when signed out).
    private static func note(_ loaded: Result<SignIn?, KeychainError>, defaults: UserDefaults) -> Result<SignIn?, KeychainError> {
        switch loaded {
        case .success(let signIn?): defaults.set(signIn.id, forKey: lastSeenKey)
        case .success(nil): defaults.removeObject(forKey: lastSeenKey)
        case .failure: break
        }
        return loaded
    }

    /// The remembered answer only for the sign-in made now. When the keychain cannot be read,
    /// only an answer from the sign-in seen last counts.
    private static func last(for loaded: Result<SignIn?, KeychainError>, defaults: UserDefaults) -> MoneyAnswer? {
        guard let stored = defaults.data(forKey: memoryKey).flatMap({ try? JSONDecoder().decode(Memory.self, from: $0) }) else { return nil }
        switch loaded {
        case .success(let signIn?): return stored.signIn == signIn.id ? stored.answer : nil
        case .success(nil): return nil
        case .failure:
            guard let seen = defaults.string(forKey: lastSeenKey), stored.signIn == seen else { return nil }
            return stored.answer
        }
    }

    static func reply(for credentials: Credentials) async -> MoneyReply {
        let client = HelmClient(credentials: credentials, timeout: timeout)
        do {
            let (status, body) = try await client.raw("/api/money")
            return .answer(status: status, body: body)
        } catch {
            return .noAnswer
        }
    }

    /// The accounts the edit menu offers: a fresh answer's, or the last good one's.
    static func accounts(defaults: UserDefaults = .standard) async -> [MoneyAccount] {
        await current(defaults: defaults).answer?.accounts ?? []
    }
}
