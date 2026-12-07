import Foundation
import os

/// Asks helm for its pulse with the app's own credentials from the shared keychain, and keeps the
/// last readable answer in this process's own defaults (the widget extension shares nothing with
/// the app but the keychain). The token is never logged; a Debug build logs the status code only.
enum PulseFetcher {
    static let timeout: TimeInterval = 10
    static let memoryKey = "pulse.last.v3"
    /// The sign-in ID of the last successful keychain read, so a locked keychain shows only the
    /// answer that belongs to the sign-in seen last.
    static let lastSeenKey = "pulse.signin.v1"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "helm", category: "pulse")

    /// Fetches, decides, remembers. Never throws. `load` and `ask` are the keychain and the network,
    /// swapped by tests.
    static func current(defaults: UserDefaults = .standard,
                        load: () -> Result<SignIn?, KeychainError> = CredentialStore.loadSignIn,
                        ask: (Credentials) async -> PulseReply = { await reply(for: $0) }) async -> PulseState {
        var loaded = note(load(), defaults: defaults)
        // A sign-in that changes while the request is out is asked again once, with the new one.
        for attempt in 0 ..< 2 {
            let reply: PulseReply
            switch loaded {
            case .failure(let e): reply = .keychainUnreadable(e)
            case .success(nil): reply = .signedOut
            case .success(let signIn?): reply = await ask(signIn.credentials)
            }
            // The credential is read again after the network: a sign out or a new sign-in while
            // the request was out must not save an answer or show it.
            let now = note(load(), defaults: defaults)
            if case .success(let before?) = loaded, now != .success(before) {
                if case .success(nil) = now {
                    defaults.removeObject(forKey: memoryKey)
                    return .signedOut
                }
                loaded = now
                if attempt == 0 { continue }
                return decideWithoutSaving(loaded: now, defaults: defaults)
            }
            return decide(reply, loaded: loaded, defaults: defaults)
        }
        return .signedOut
    }

    /// Decides and remembers a readable answer under the sign-in it was asked with.
    private static func decide(_ reply: PulseReply, loaded: Result<SignIn?, KeychainError>, defaults: UserDefaults) -> PulseState {
        let now = Date()
        let state = PulseDecision.decide(reply, last: last(for: loaded, defaults: defaults), now: now)
        if case .success(let signIn?) = loaded,
           let memory = PulseDecision.memory(from: reply, signIn: signIn.id, now: now),
           let data = try? JSONEncoder().encode(memory) {
            defaults.set(data, forKey: memoryKey)
        }
        #if DEBUG
        switch reply {
        case .signedOut: log.notice("pulse: signed out")
        case .keychainUnreadable(let e): log.notice("pulse: keychain unreadable (\(e.status, privacy: .public), undecodable: \(e.undecodable, privacy: .public))")
        case .answer(let status, _): log.notice("pulse: answered \(status, privacy: .public), tone \(String(describing: state.tone), privacy: .public)")
        case .noAnswer(let timedOut): log.notice("pulse: no answer (timed out: \(timedOut, privacy: .public))")
        }
        #endif
        return state
    }

    /// The sign-in changed twice while asking. No request failed, so never "No answer": signed
    /// out, the keychain state, or stale with the new sign-in's last answer. Nothing is kept.
    private static func decideWithoutSaving(loaded: Result<SignIn?, KeychainError>, defaults: UserDefaults) -> PulseState {
        let last = last(for: loaded, defaults: defaults)
        switch loaded {
        case .success(nil): return .signedOut
        case .failure(let e): return PulseDecision.decide(.keychainUnreadable(e), last: last, now: Date())
        case .success: return .stale(last: PulseDecision.recent(last, now: Date()))
        }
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

    /// The remembered answer only for the sign-in made now. Signed out forgets it. When the
    /// keychain cannot be read, only an answer from the sign-in seen last counts.
    private static func last(for loaded: Result<SignIn?, KeychainError>, defaults: UserDefaults) -> PulseMemory? {
        let stored = defaults.data(forKey: memoryKey).flatMap { try? JSONDecoder().decode(PulseMemory.self, from: $0) }
        switch loaded {
        case .success(let signIn?): return stored?.signIn == signIn.id ? stored : nil
        case .success(nil):
            defaults.removeObject(forKey: memoryKey)
            return nil
        case .failure:
            guard let seen = defaults.string(forKey: lastSeenKey), stored?.signIn == seen else { return nil }
            return stored
        }
    }

    static func reply(for credentials: Credentials) async -> PulseReply {
        let client = HelmClient(credentials: credentials, timeout: timeout)
        do {
            let (status, body) = try await client.raw("/api/pulse")
            return .answer(status: status, body: body)
        } catch HelmError.unreachable(.timedOut) {
            return .noAnswer(timedOut: true)
        } catch {
            return .noAnswer(timedOut: false)
        }
    }
}
