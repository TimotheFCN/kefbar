import Foundation
import Synchronization

/// Persists the API username provisioned on each speaker (keyed by ``SpeakerIdentity/id``).
///
/// The password is derived from the username, so nothing stored here is secret.
/// A stored username also records that the speaker has the secure API: the client
/// then never falls back to plain HTTP for it.
public protocol CredentialStore: Sendable {
    func username(forSpeaker id: String) -> String?
    func setUsername(_ username: String?, forSpeaker id: String)
}

/// ``CredentialStore`` in `UserDefaults`, under `<prefix><speaker id>`.
public final class UserDefaultsCredentialStore: CredentialStore {
    private let suiteName: String?
    private let prefix: String

    /// - Parameter suiteName: `nil` for the standard defaults.
    public init(suiteName: String? = nil, keyPrefix: String = "KEFKit.apiUser.") {
        self.suiteName = suiteName
        self.prefix = keyPrefix
    }

    public func username(forSpeaker id: String) -> String? {
        defaults.string(forKey: prefix + id)
    }

    public func setUsername(_ username: String?, forSpeaker id: String) {
        defaults.set(username, forKey: prefix + id)
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}

/// ``CredentialStore`` in memory (tests, one-shot tools).
public final class InMemoryCredentialStore: CredentialStore {
    private let usernames = Mutex<[String: String]>([:])

    public init() {}

    public func username(forSpeaker id: String) -> String? {
        usernames.withLock { $0[id] }
    }

    public func setUsername(_ username: String?, forSpeaker id: String) {
        usernames.withLock { $0[id] = username }
    }
}
