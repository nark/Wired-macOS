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
import WiredSwift

/// Persistent store for server identity fingerprints (TOFU).
///
/// Keyed by "host:port" → SHA-256 hex fingerprint string.
/// Backed by UserDefaults under a dedicated suite so it is isolated
/// from the general app preferences.
struct ServerTrustStore {

    /// The suite the identities are kept in. Tests bind another one for their duration
    /// (`$suiteName.withValue`), so that they never touch the user's.
    @TaskLocal static var suiteName = "fr.read-write.Wired3.TrustStore"
    private static let keyPrefix = "serverIdentity."

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    // MARK: - Storage key

    static func storageKey(host: String, port: Int) -> String {
        return keyPrefix + address(host: host, port: port)
    }

    /// One address per server, whoever asks. A bookmark's host may carry its port
    /// ("example.org:4871") while a transfer passes the bare host: both must name the
    /// same entry, or a transfer would not find the identity the main connection accepted.
    static func address(host: String, port: Int) -> String {
        let suffix = ":\(port)"
        let bare = host.hasSuffix(suffix) ? String(host.dropLast(suffix.count)) : host
        return bare + suffix
    }

    /// Entries written before the address was made unique, when the host carried its port.
    private static func legacyAddress(host: String, port: Int) -> String {
        address(host: host, port: port) + ":\(port)"
    }

    /// Reads an entry, moving it to its unique address if it was stored under the old one.
    private static func string(prefix: String, host: String, port: Int) -> String? {
        let store = defaults
        let key = prefix + address(host: host, port: port)
        let legacyKey = prefix + legacyAddress(host: host, port: port)
        guard let legacy = store.string(forKey: legacyKey) else { return store.string(forKey: key) }
        // The old entry is the one the main connection kept up to date.
        store.set(legacy, forKey: key)
        store.removeObject(forKey: legacyKey)
        return legacy
    }

    private static func remove(prefix: String, host: String, port: Int) {
        defaults.removeObject(forKey: prefix + address(host: host, port: port))
        defaults.removeObject(forKey: prefix + legacyAddress(host: host, port: port))
    }

    // MARK: - CRUD

    /// Returns the stored fingerprint for this host:port, or nil if unknown.
    static func storedFingerprint(host: String, port: Int) -> String? {
        string(prefix: keyPrefix, host: host, port: port)
    }

    /// Stores (or updates) the fingerprint for this host:port.
    static func storeFingerprint(_ fingerprint: String, host: String, port: Int) {
        remove(prefix: keyPrefix, host: host, port: port)
        defaults.set(fingerprint, forKey: storageKey(host: host, port: port))
    }

    /// Removes the stored fingerprint for this host:port (forces re-trust on next connect).
    static func removeFingerprint(host: String, port: Int) {
        remove(prefix: keyPrefix, host: host, port: port)
    }

    /// Forgets everything recorded about this server's identity, classical and post-quantum:
    /// the next connection records whatever the server presents. Only ever done on the user's
    /// explicit request.
    static func forgetIdentity(host: String, port: Int) {
        remove(prefix: keyPrefix, host: host, port: port)
        remove(prefix: postQuantumKeyPrefix, host: host, port: port)
    }

    /// Whether an identity, of either kind, is recorded for this server.
    static func hasStoredIdentity(host: String, port: Int) -> Bool {
        storedFingerprint(host: host, port: port) != nil
            || storedPostQuantumFingerprint(host: host, port: port) != nil
    }

    // MARK: - Trust decision

    /// Evaluate whether to trust the server with the given fingerprint. Changes nothing: a new
    /// identity is stored once the whole connection is accepted.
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
            return .newKey(fingerprint: fingerprint)
        }
    }

    /// What to do with an identity that is not the one recorded.
    enum ChangedIdentityAction: Equatable {
        /// Put the change to the user, who may trust the new identity.
        case ask
        /// Refuse the connection and say why; nothing is offered.
        case refuse
    }

    /// A server in strict mode asks clients to refuse a changed identity: the user is then
    /// told, not asked.
    static func actionForChangedIdentity(strict: Bool) -> ChangedIdentityAction {
        strict ? .refuse : .ask
    }

    /// How a changed identity is put to the user. Replaced in tests.
    struct TrustPrompt {
        /// Asks whether to trust the new identity. Returns `true` when the user accepts.
        var ask: (_ host: String, _ port: Int, _ stored: String, _ received: String, _ postQuantum: Bool) -> Bool
        /// Tells the user the connection is refused. Offers nothing.
        var refuse: (_ host: String, _ port: Int, _ stored: String, _ received: String, _ postQuantum: Bool) -> Void

        static let alerts = TrustPrompt(
            ask: { host, port, stored, received, postQuantum in
                askUserTrustDecision(host: host, port: port, storedFingerprint: stored,
                                     receivedFingerprint: received, postQuantum: postQuantum)
            },
            refuse: { host, port, stored, received, postQuantum in
                showStrictRefusal(host: host, port: port, storedFingerprint: stored,
                                  receivedFingerprint: received, postQuantum: postQuantum)
            })
    }

    /// A new or changed post-quantum identity, kept until the classical one is judged.
    private final class PendingPostQuantumChange: @unchecked Sendable {
        /// `stored` is nil at the first contact, `received` when the server shows none any more.
        typealias Change = (stored: String?, received: String?)
        private let lock = NSLock()
        private var change: Change?

        func set(_ change: Change?) {
            lock.lock(); defer { lock.unlock() }
            self.change = change
        }

        func take() -> Change? {
            lock.lock(); defer { lock.unlock() }
            defer { change = nil }
            return change
        }
    }

    /// The two trust handlers of a connection the user is watching (a server window, a tracker).
    /// The first identity of each kind is remembered. A change is put to the user, unless the
    /// server is in strict mode: the connection is then refused and the user told why.
    ///
    /// The socket calls `postQuantum` first and `identity` right after, and only `identity`
    /// receives the strict mode. A new or changed post-quantum identity is therefore only noted
    /// by `postQuantum`, and decided at the start of `identity`, before anything else. Both are
    /// stored together, at the end: a connection refused for either leaves the records as they
    /// were. Both handlers must be set on the connection.
    ///
    /// - Parameter beforeAsking: called before the user is asked or told, to suspend a timeout.
    static func askingHandlers(host: String, port: Int,
                               beforeAsking: (() -> Void)? = nil,
                               prompt: TrustPrompt = .alerts)
    -> (identity: (String, Bool, Bool) -> Bool, postQuantum: (String?) -> Bool) {
        let pending = PendingPostQuantumChange()

        let postQuantum: (String?) -> Bool = { fingerprint in
            let stored = storedPostQuantumFingerprint(host: host, port: port)
            // Coming without it, as an older version of the server would, is a change too.
            pending.set(stored == fingerprint ? nil : (stored: stored, received: fingerprint))
            return true
        }

        let identity: (String, Bool, Bool) -> Bool = { fingerprint, _, strictIdentity in
            let postQuantumChange = pending.take()
            /// Everything is accepted: what was learnt is stored, all at once.
            func accept(storing newFingerprint: String? = nil) -> Bool {
                if let postQuantumChange {
                    storePostQuantumFingerprint(postQuantumChange.received, host: host, port: port)
                }
                if let newFingerprint, newFingerprint.isEmpty {
                    removeFingerprint(host: host, port: port)
                } else if let newFingerprint {
                    storeFingerprint(newFingerprint, host: host, port: port)
                }
                return true
            }

            if let change = postQuantumChange, let stored = change.stored {
                Logger.warning("TOFU: server post-quantum identity changed for \(host)!")
                beforeAsking?()
                switch actionForChangedIdentity(strict: strictIdentity) {
                case .refuse:
                    Logger.warning("TOFU: \(host) is in strict mode, connection refused.")
                    prompt.refuse(host, port, stored, change.received ?? "", true)
                    return false
                case .ask:
                    guard prompt.ask(host, port, stored, change.received ?? "", true) else {
                        Logger.warning("TOFU: user rejected new post-quantum identity for \(host).")
                        return false
                    }
                }
            }

            switch evaluate(fingerprint: fingerprint, host: host, port: port, strictIdentity: strictIdentity) {
            case .allow:
                return accept()

            case .newKey(let fingerprint):
                Logger.info("TOFU: stored new server identity for \(host) — \(fingerprint)")
                return accept(storing: fingerprint)

            case .changed(let stored, let received, let strict):
                Logger.warning("TOFU: server identity changed for \(host)!")
                Logger.warning("  Expected : \(stored)")
                Logger.warning("  Received : \(received)")
                beforeAsking?()

                switch actionForChangedIdentity(strict: strict) {
                case .refuse:
                    Logger.warning("TOFU: \(host) is in strict mode, connection refused.")
                    prompt.refuse(host, port, stored, received, false)
                    return false
                case .ask:
                    guard prompt.ask(host, port, stored, received, false) else {
                        Logger.warning("TOFU: user rejected new identity for \(host).")
                        return false
                    }
                    Logger.info("TOFU: user accepted \(host) \(received.isEmpty ? "without" : "with a new") identity.")
                    return accept(storing: received)
                }
            }
        }

        return (identity, postQuantum)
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
        string(prefix: postQuantumKeyPrefix, host: host, port: port)
    }

    static func storePostQuantumFingerprint(_ fingerprint: String?, host: String, port: Int) {
        remove(prefix: postQuantumKeyPrefix, host: host, port: port)
        let key = postQuantumKeyPrefix + address(host: host, port: port)
        if let fingerprint {
            defaults.set(fingerprint, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// The post-quantum identity for connections opened without the user watching (transfers):
    /// never asks, never changes what is stored.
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

    /// Shows a modal alert on the main thread telling the user that the connection is refused:
    /// the identity changed and the server is in strict mode. Called from a background thread —
    /// blocks until the user dismisses it. Nothing is offered: the way out is to forget the
    /// identity on purpose.
    static func showStrictRefusal(
        host: String, port: Int,
        storedFingerprint stored: String,
        receivedFingerprint received: String,
        postQuantum: Bool = false
    ) {
        let semaphore = DispatchSemaphore(value: 0)

        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = NSLocalizedString("Server Identity Changed", comment: "TOFU alert title when server key changed")
            alert.informativeText = strictRefusalText(host: host, port: port, stored: stored,
                                                      received: received, postQuantum: postQuantum)
            alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            alert.runModal()
            semaphore.signal()
        }

        semaphore.wait()
    }

    static func strictRefusalText(host: String, port: Int, stored: String, received: String,
                                  postQuantum: Bool) -> String {
        let address = displayAddress(host: host, port: port)
        var paragraphs: [String] = []
        if received.isEmpty {
            paragraphs.append(String(format: NSLocalizedString(
                """
                %@ no longer proves its identity, and the connection must be refused in that case. This may mean the \
                server was reinstalled with an older version, or it could indicate a man-in-the-middle attack.

                Previous fingerprint:
                %@
                """,
                comment: "Strict TOFU alert body when a known server presents no identity"),
                address, formatted(stored)))
        } else {
            paragraphs.append(String(format: NSLocalizedString(
                """
                The identity of %@ has changed since the last connection, and this server asks clients to refuse the \
                connection in that case. This may mean the server was reinstalled, or it could indicate a \
                man-in-the-middle attack.

                Previous fingerprint:
                %@

                New fingerprint:
                %@
                """,
                comment: "Strict TOFU alert body with old/new fingerprints"),
                address, formatted(stored), formatted(received)))
        }
        if postQuantum {
            paragraphs.append(NSLocalizedString("This concerns the server's post-quantum identity.",
                                                comment: "Strict TOFU alert, post-quantum note"))
        }
        paragraphs.append(NSLocalizedString(
            "The connection was refused. If the change is expected and the operator of the server confirmed it, choose “Forget Identity…” in the server's context menu, then connect again.",
            comment: "Strict TOFU alert, what to do"))
        return paragraphs.joined(separator: "\n\n")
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
