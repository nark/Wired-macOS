//
//  OfflineMessageKeyManager.swift
//  Wired 3
//
//  Manages X25519 keypairs for E2E encrypted offline messages.
//  Private keys are stored in the macOS Keychain and never leave the device.
//

import CryptoKit
import Foundation
import Security
import WiredSwift

final class OfflineMessageKeyManager {
    static let shared = OfflineMessageKeyManager()

    private let service = "fr.read-write.Wired3"
    private let accountPrefix = "offline-key-"
    /// The post-quantum key of the same account, stored as its 64-byte seed. It is a key of
    /// its own, not derived from the X25519 one: whoever recovers that one must not get both.
    private let kemAccountPrefix = "offline-kem-key-"

    struct KeychainError: Error {
        let status: OSStatus
    }

    private init() {}

    /// Returns the existing keypair for the given account or generates a new one.
    ///
    /// `accountID` MUST disambiguate the user across servers — typically
    /// `"<host>|<login>"`. A bare login is unsafe because the same login on
    /// two different Wired servers would collide and overwrite each other.
    ///
    /// `legacyUsername`, when set, lets us upgrade users who previously stored
    /// a key under just their login. If a legacy key is found, it is copied to
    /// the new account-scoped slot so older messages remain decryptable.
    func loadOrCreateKeyPair(forAccount accountID: String,
                             legacyUsername: String? = nil) throws -> Curve25519.KeyAgreement.PrivateKey {
        // A read error is not a missing key: replacing the key would make older messages unreadable.
        if let existing = try privateKey(forAccount: accountID) {
            return existing
        }
        if let legacy = legacyUsername,
           let migrated = try privateKey(forAccount: legacy) {
            try save(migrated, forAccount: accountID)
            return migrated
        }
        let newKey = Curve25519.KeyAgreement.PrivateKey()
        try save(newKey, forAccount: accountID)
        return newKey
    }

    /// Returns the stored keypair without creating a new one, or `nil` if there is none.
    func privateKey(forAccount accountID: String) throws -> Curve25519.KeyAgreement.PrivateKey? {
        guard let data = try storedData(account: accountPrefix + accountID) else { return nil }
        return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    private func save(_ key: Curve25519.KeyAgreement.PrivateKey, forAccount accountID: String) throws {
        try store(key.rawRepresentation, account: accountPrefix + accountID)
    }

    /// Returns the post-quantum key of the given account, or generates one.
    func loadOrCreateKEMKey(forAccount accountID: String) throws -> WiredMLKEM768.PrivateKey {
        // As above, a read error is not a missing key.
        if let existing = try kemKey(forAccount: accountID) {
            return existing
        }
        let newKey = try WiredMLKEM768.PrivateKey()
        try store(newKey.seedRepresentation, account: kemAccountPrefix + accountID)
        return newKey
    }

    /// Returns the stored post-quantum key without creating one, or `nil` if there is none.
    func kemKey(forAccount accountID: String) throws -> WiredMLKEM768.PrivateKey? {
        guard let seed = try storedData(account: kemAccountPrefix + accountID) else { return nil }
        return try WiredMLKEM768.PrivateKey(seed: seed)
    }

    private func storedData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return data
    }

    private func store(_ data: Data, account: String) throws {
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
