import Foundation
import Security

/// A keychain read or write that failed for any reason but "no such item": the phone has not been
/// unlocked since it started (errSecInteractionNotAllowed), a missing entitlement, and so on.
struct KeychainError: Error, Equatable {
    var status: OSStatus
    /// The item is there but its bytes are not credentials this build can read.
    var undecodable = false

    static let undecodableItem = KeychainError(status: errSecSuccess, undecodable: true)

    /// Before the first unlock since the phone started, after-first-unlock items cannot be read.
    var isLocked: Bool { !undecodable && status == errSecInteractionNotAllowed }

    var message: String {
        if undecodable {
            return "The stored sign-in cannot be read by this version of Helm. Paste the setup text again, or sign out."
        }
        return switch status {
        case errSecInteractionNotAllowed:
            "The keychain is locked until this phone is unlocked once. Unlock it and try again."
        case errSecMissingEntitlement:
            "This build is not allowed to read the shared keychain (error \(status))."
        default:
            "The keychain could not be read (error \(status)). Try again."
        }
    }
}

/// Storage shared by the app and its widget extension.
///
/// A keychain access group, not an App Group: every provisioning profile on the team already
/// allows `<team>.*` keychain groups, while App Groups need hand registration in the developer
/// portal. Items are readable after first unlock so a widget can refresh on a locked phone, and
/// never leave this device (no backup, no iCloud Keychain).
///
/// The group and the service are never written in code: both targets' Info.plist carry them
/// from build settings (`HelmKeychainGroup`, `HelmKeychainService`, set from the team and
/// `HELM_BUNDLE_PREFIX` in Local.xcconfig), so the same values reach the entitlements.
enum SharedKeychain {
    static let groupKey = "HelmKeychainGroup"
    static let serviceKey = "HelmKeychainService"

    static let accessGroup = setting(groupKey, suffix: ".helm.shared")
    static let service = setting(serviceKey, suffix: ".helm.credentials")

    /// A bundle's value for `key`, or nil when it is missing, empty or not expanded by the build.
    static func setting(_ key: String, suffix: String, in bundle: Bundle = .main) -> String? {
        usable(bundle.object(forInfoDictionaryKey: key), suffix: suffix)
    }

    /// `value` when it is a string with something before `suffix` and no unexpanded `$(`.
    static func usable(_ value: Any?, suffix: String) -> String? {
        guard let value = value as? String, value.hasSuffix(suffix), value.count > suffix.count,
              !value.contains("$(") else { return nil }
        return value
    }

    /// Nil when this build carries no usable group or service: every call then fails as a
    /// missing entitlement, never as signed out.
    private static func query(_ account: String) -> [String: Any]? {
        guard let accessGroup, let service else { return nil }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// The item's bytes; nil only when there is no such item. Any other failure is an error.
    static func data(for account: String) -> Result<Data?, KeychainError> {
        guard var q = query(account) else { return .failure(KeychainError(status: errSecMissingEntitlement)) }
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        switch status {
        case errSecSuccess: return .success(result as? Data)
        case errSecItemNotFound: return .success(nil)
        default: return .failure(KeychainError(status: status))
        }
    }

    /// One update, or one add when the item is new, so a reader sees the old bytes or the new.
    /// Nil once stored; otherwise the keychain's error.
    @discardableResult
    static func set(_ value: Data, for account: String) -> KeychainError? {
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        guard let base = query(account) else { return KeychainError(status: errSecMissingEntitlement) }
        let status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add.merge(attributes) { $1 }
            let added = SecItemAdd(add as CFDictionary, nil)
            return added == errSecSuccess ? nil : KeychainError(status: added)
        }
        return status == errSecSuccess ? nil : KeychainError(status: status)
    }

    /// Nil once the item is gone: deleted now, or never there.
    static func remove(_ account: String) -> KeychainError? {
        guard let base = query(account) else { return KeychainError(status: errSecMissingEntitlement) }
        let status = SecItemDelete(base as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound ? nil : KeychainError(status: status)
    }
}

/// The two things the app and the widget need to reach helm. The token is never logged,
/// printed, shown, or put in a URL.
struct Credentials: Equatable {
    var baseURL: URL
    var token: String
}

extension Credentials: CustomStringConvertible, CustomDebugStringConvertible {
    /// Printing credentials never prints the token.
    var description: String { "Credentials(\(baseURL.absoluteString), token: \(token.count) characters)" }
    var debugDescription: String { description }
}

/// Credentials as stored, with a random ID made fresh at each save, so the widget can tell one
/// sign-in from the next even at the same address.
struct SignIn: Equatable {
    var credentials: Credentials
    var id: String
}

/// The base URL and the token as ONE keychain item (a small JSON object), so replacing them is a
/// single write and the widget can never read a new address paired with an old token.
enum CredentialStore {
    private static let account = "helm.credentials"

    private struct Stored: Codable {
        var url: String
        var token: String
        var id: String
    }

    /// `.success(nil)` means signed out: there is no item. A failure to read is not signed out,
    /// and neither is an item this build cannot decode (`KeychainError.undecodableItem`).
    static func load() -> Result<Credentials?, KeychainError> {
        loadSignIn().map { $0?.credentials }
    }

    static func loadSignIn() -> Result<SignIn?, KeychainError> {
        SharedKeychain.data(for: account).flatMap { data in
            guard let data else { return .success(nil) }
            guard let stored = try? JSONDecoder().decode(Stored.self, from: data),
                  let url = URL(string: stored.url), !stored.token.isEmpty, !stored.id.isEmpty else { return .failure(.undecodableItem) }
            return .success(SignIn(credentials: Credentials(baseURL: url, token: stored.token), id: stored.id))
        }
    }

    /// Nil once stored; otherwise the keychain's error. Every save is a new sign-in ID.
    @discardableResult
    static func save(_ credentials: Credentials) -> KeychainError? {
        let stored = Stored(url: credentials.baseURL.absoluteString, token: credentials.token, id: UUID().uuidString)
        guard let data = try? JSONEncoder().encode(stored) else {
            return KeychainError(status: errSecParam)
        }
        return SharedKeychain.set(data, for: account)
    }

    /// Nil once the item is gone; any other keychain error means it is still there.
    static func clear() -> KeychainError? {
        SharedKeychain.remove(account)
    }
}
