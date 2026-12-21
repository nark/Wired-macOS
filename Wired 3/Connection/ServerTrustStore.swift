//
//  ServerTrustStore.swift
//  Wired 3
//
//  Implements TOFU (Trust On First Use) for Wired server identity keys.
//  Stores the expected server fingerprint per host:port in UserDefaults.
//  On first connection: stores the fingerprint and allows the connection.
//  On subsequent connections: verifies the fingerprint and either allows
//  (match) or rejects (mismatch with strict mode) the connection.
//

import Foundation
import AppKit

/// Persistent store for server identity fingerprints (TOFU).
///
/// Keyed by "host:port" → SHA-256 hex fingerprint string.
/// Backed by UserDefaults under a dedicated suite so it is isolated
/// from the general app preferences.
struct ServerTrustStore {

    private static let suiteName = "fr.read-write.Wired3.TrustStore"
    private static let keyPrefix = "serverIdentity."

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    // MARK: - Storage key

    static func storageKey(host: String, port: Int) -> String {
        return keyPrefix + "\(host):\(port)"
    }

    // MARK: - CRUD

    /// Returns the stored fingerprint for this host:port, or nil if unknown.
    static func storedFingerprint(host: String, port: Int) -> String? {
        defaults.string(forKey: storageKey(host: host, port: port))
    }

    /// Stores (or updates) the fingerprint for this host:port.
    static func storeFingerprint(_ fingerprint: String, host: String, port: Int) {
        defaults.set(fingerprint, forKey: storageKey(host: host, port: port))
    }

    /// Removes the stored fingerprint for this host:port (forces re-trust on next connect).
    static func removeFingerprint(host: String, port: Int) {
        defaults.removeObject(forKey: storageKey(host: host, port: port))
    }

    // MARK: - Trust decision

    /// Evaluate whether to trust the server with the given fingerprint.
    ///
    /// - Parameters:
    ///   - fingerprint: hex SHA-256 of the server's identity public key
    ///   - host: server hostname
    ///   - port: server port
    ///   - strictIdentity: advertised by server — if true, a changed key is a hard failure
    ///
    /// - Returns: `.allow` to proceed, `.block(reason:)` to abort, `.newKey` on first-time trust
    enum TrustDecision {
        case allow
        case newKey(fingerprint: String)
        case changed(stored: String, received: String, strict: Bool)
    }

    static func evaluate(fingerprint: String, host: String, port: Int,
                         strictIdentity: Bool) -> TrustDecision {
        if let stored = storedFingerprint(host: host, port: port) {
            if stored == fingerprint {
                return .allow
            } else {
                // An empty fingerprint is a server that proves no identity at all: for a server
                // known by its identity, that is a change like any other.
                return .changed(stored: stored, received: fingerprint, strict: strictIdentity)
            }
        } else if fingerprint.isEmpty {
            // A server without identity cannot be remembered; there is nothing to compare later.
            return .allow
        } else {
            // First time — store and allow
            storeFingerprint(fingerprint, host: host, port: port)
            return .newKey(fingerprint: fingerprint)
        }
    }

    /// Trust decision for a connection the user started outside a server window (a tracker):
    /// the first identity is remembered, a change is put to the user.
    static func askingHandler(host: String, port: Int) -> (String, Bool, Bool) -> Bool {
        return { fingerprint, _, strictIdentity in
            switch evaluate(fingerprint: fingerprint, host: host, port: port, strictIdentity: strictIdentity) {
            case .allow, .newKey:
                return true
            case .changed(let stored, let received, _):
                let accepted = askUserTrustDecision(host: host, port: port,
                                                    storedFingerprint: stored, receivedFingerprint: received)
                if accepted && received.isEmpty {
                    removeFingerprint(host: host, port: port)
                } else if accepted {
                    storeFingerprint(received, host: host, port: port)
                }
                return accepted
            }
        }
    }

    /// Trust decision for connections opened without the user watching (transfers): the server
    /// must be the one the main connection accepted. Never asks, never changes what is stored.
    static func knownServerHandler(host: String, port: Int) -> (String, Bool, Bool) -> Bool {
        return { fingerprint, _, _ in
            guard let stored = storedFingerprint(host: host, port: port) else { return true }
            return stored == fingerprint
        }
    }

    // MARK: - Post-quantum identity

    private static let postQuantumKeyPrefix = "serverPostQuantumIdentity."

    /// The post-quantum identity this server proved before, or nil if it never proved one.
    static func storedPostQuantumFingerprint(host: String, port: Int) -> String? {
        defaults.string(forKey: postQuantumKeyPrefix + "\(host):\(port)")
    }

    static func storePostQuantumFingerprint(_ fingerprint: String?, host: String, port: Int) {
        let key = postQuantumKeyPrefix + "\(host):\(port)"
        if let fingerprint {
            defaults.set(fingerprint, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Trust decision for the post-quantum identity a server proves while connecting (`nil`
    /// when it proves none). The first one is remembered. From then on the server is expected
    /// to prove the same every time: coming without it, as an older version of itself would,
    /// is put to the user like any other change of identity.
    ///
    /// - Parameter beforeAsking: called before the user is asked, to suspend a timeout.
    static func postQuantumAskingHandler(host: String, port: Int,
                                         beforeAsking: (() -> Void)? = nil) -> (String?) -> Bool {
        return { fingerprint in
            let stored = storedPostQuantumFingerprint(host: host, port: port)
            if stored == fingerprint { return true }
            guard let stored else {
                storePostQuantumFingerprint(fingerprint, host: host, port: port)
                return true
            }
            beforeAsking?()
            let accepted = askUserTrustDecision(host: host, port: port, storedFingerprint: stored,
                                                receivedFingerprint: fingerprint ?? "", postQuantum: true)
            if accepted { storePostQuantumFingerprint(fingerprint, host: host, port: port) }
            return accepted
        }
    }

    /// The same for connections opened without the user watching (transfers): never asks,
    /// never changes what is stored.
    static func postQuantumKnownServerHandler(host: String, port: Int) -> (String?) -> Bool {
        return { fingerprint in
            guard let stored = storedPostQuantumFingerprint(host: host, port: port) else { return true }
            return stored == fingerprint
        }
    }

    // MARK: - User trust dialog

    /// Shows a modal alert on the main thread asking the user whether to trust
    /// the new server identity. Called from a background thread — blocks until
    /// the user responds.
    ///
    /// - Returns: `true` if the user accepts the new key, `false` otherwise.
    static func askUserTrustDecision(
        host: String, port: Int,
        storedFingerprint stored: String,
        receivedFingerprint received: String,
        postQuantum: Bool = false
    ) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var accepted = false

        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = String(
                localized: "Server Identity Changed",
                comment: "TOFU alert title when server key changed"
            )
            alert.informativeText = postQuantum && received.isEmpty ? String(
                localized: """
                \(Self.displayAddress(host: host, port: port)) no longer proves its post-quantum identity. This may \
                mean the server was reinstalled with an older version, or it could \
                indicate someone posing as the server.

                Previous fingerprint:
                \(Self.formatted(stored))

                Do you want to connect anyway and forget the previous identity?
                """,
                comment: "TOFU alert body when a known server presents no post-quantum identity"
            ) : received.isEmpty ? String(
                localized: """
                \(Self.displayAddress(host: host, port: port)) no longer proves its identity. This may mean \
                the server was reinstalled with an older version, or it could \
                indicate a man-in-the-middle attack.

                Previous fingerprint:
                \(Self.formatted(stored))

                Do you want to connect anyway and forget the previous identity?
                """,
                comment: "TOFU alert body when a known server presents no identity"
            ) : String(
                localized: """
                The identity of \(Self.displayAddress(host: host, port: port)) has changed since the last \
                connection. This may mean the server was reinstalled, or it \
                could indicate a man-in-the-middle attack.

                Previous fingerprint:
                \(Self.formatted(stored))

                New fingerprint:
                \(Self.formatted(received))

                Do you want to trust the new identity?
                """,
                comment: "TOFU alert body with old/new fingerprints"
            )
            alert.addButton(withTitle: String(
                localized: "Trust New Identity",
                comment: "TOFU alert accept button"
            ))
            alert.addButton(withTitle: String(
                localized: "Disconnect",
                comment: "TOFU alert reject button"
            ))

            let response = alert.runModal()
            accepted = (response == .alertFirstButtonReturn)
            semaphore.signal()
        }

        semaphore.wait()
        return accepted
    }

    // MARK: - Formatting helpers

    /// Format a hex fingerprint as "SHA256:xx:xx:xx:…" for display in alerts.
    /// The address as the user typed it. The host of a bookmark may already carry its port, and
    /// a number left to the system's formatting gets a thousands separator ("4 896").
    static func displayAddress(host: String, port: Int) -> String {
        let suffix = ":" + String(port)
        return host.hasSuffix(suffix) ? host : host + suffix
    }

    private static func formatted(_ hexFingerprint: String) -> String {
        var parts: [String] = []
        var i = hexFingerprint.startIndex
        while i < hexFingerprint.endIndex {
            let end = hexFingerprint.index(i, offsetBy: 2, limitedBy: hexFingerprint.endIndex)
                ?? hexFingerprint.endIndex
            parts.append(String(hexFingerprint[i..<end]))
            i = end
        }
        return "SHA256:" + parts.joined(separator: ":")
    }
}
