import Foundation
import WiredSwift

/// Tells whether the identity a server showed during one connection attempt was refused.
final class IdentityVerdict {
    private let lock = NSLock()
    private var refused = false

    var wasRefused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return refused
    }

    func noteRefusal() {
        lock.lock()
        refused = true
        lock.unlock()
    }
}

/// Remembers the identity of each server the daemon synchronises with (trust on first use).
///
/// The first connection to a server records its identity. Afterwards a server that shows another
/// identity, or none, is refused: nothing is sent to it, neither password nor files. The user
/// reviews such a change in Wired Client; once accepted there, the daemon follows.
///
/// The decisions are those of `KnownServerIdentities`, common to every program that has nobody
/// to ask; this only adds what Wired Client accepted, and the daemon's log.
final class ServerIdentityStore {
    /// Set once when the daemon starts; connections made before that are not checked.
    static var shared: ServerIdentityStore?

    typealias AcceptedIdentities = KnownServerIdentities.AcceptedIdentities

    private let identities: KnownServerIdentities
    private let log: (String) -> Void

    /// - Parameter acceptedInApp: the identities Wired Client holds for a server, if any.
    init(fileURL: URL, acceptedInApp: @escaping (String, Int) -> AcceptedIdentities? = { _, _ in nil },
         log: @escaping (String) -> Void = { _ in }) {
        self.identities = KnownServerIdentities(fileURL: fileURL, acceptedElsewhere: acceptedInApp)
        self.log = log
        if identities.isUnreadable {
            log("identity.store_unreadable path=\(fileURL.path) hint=only the servers accepted in Wired Client are; repair or remove the file")
        }
    }

    /// What Wired Client stores when the user accepts a server.
    static func identitiesAcceptedInWiredClient(host: String, port: Int) -> AcceptedIdentities? {
        let store = UserDefaults(suiteName: "fr.read-write.Wired3.TrustStore")
        return AcceptedIdentities(classical: store?.string(forKey: "serverIdentity.\(host):\(port)"),
                                  postQuantum: store?.string(forKey: "serverPostQuantumIdentity.\(host):\(port)"))
    }

    /// The trust handlers of one connection, `serverTrustHandler` and `postQuantumTrustHandler`.
    func handlers(host: String, port: Int, verdict: IdentityVerdict? = nil)
    -> (identity: (String, Bool, Bool) -> Bool, postQuantum: (String?) -> Bool) {
        identities.handlers(host: host, port: port) { [self] event in
            switch event {
            case .refused, .unreadable: verdict?.noteRefusal()
            default: break
            }
            if let line = line(for: event, server: "\(host):\(port)") { log(line) }
        }
    }

    /// What the user reads when a connection was refused because of the server's identity.
    static func refusalDescription(host: String, port: Int) -> String {
        "The server \(host):\(port) no longer shows the identity recorded for it. Nothing was sent to it, "
            + "neither password nor files. Connect to it with Wired Client to review the change."
    }

    private func line(for event: KnownServerIdentities.Event, server: String) -> String? {
        func name(_ kind: KnownServerIdentities.Kind) -> String { kind == .postQuantum ? "post_quantum" : "classical" }
        switch event {
        case .recorded(let kind, _):
            return "identity.recorded server=\(server) kind=\(name(kind))"
        case .updated(let kind, _):
            return "identity.updated server=\(server) kind=\(name(kind)) reason=accepted_in_wired_client"
        case .withoutIdentity:
            return nil
        case .refused(let kind, let shown, _):
            return "identity.refused server=\(server) kind=\(name(kind)) reason=\(shown.isEmpty ? "no_identity" : "changed") "
                + "hint=connect to this server with Wired Client to review the change"
        case .unreadable:
            return "identity.refused server=\(server) reason=store_unreadable path=\(identities.fileURL.path)"
        case .notSaved(let reason):
            return "identity.save_failed server=\(server) path=\(identities.fileURL.path) error=\(reason) "
                + "hint=accepted for now, not recognised after a restart"
        }
    }
}
