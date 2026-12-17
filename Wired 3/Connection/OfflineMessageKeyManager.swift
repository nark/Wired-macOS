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

final class OfflineMessageKeyManager {
    static let shared = OfflineMessageKeyManager()

    private let service = "fr.read-write.Wired3"
    private let accountPrefix = "offline-key-"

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
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountPrefix + accountID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    private func save(_ key: Curve25519.KeyAgreement.PrivateKey, forAccount accountID: String) throws {
        let account = accountPrefix + accountID
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: key.rawRepresentation,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
