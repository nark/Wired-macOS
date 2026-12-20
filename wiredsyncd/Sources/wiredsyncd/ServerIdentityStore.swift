import Foundation

/// Remembers the identity of each server the daemon synchronises with (trust on first use).
///
/// The first connection to a server records its identity. Afterwards a server that shows another
/// identity, or none, is refused: nothing is sent to it, neither password nor files. The user
/// reviews such a change in Wired Client; once accepted there, the daemon follows.
final class ServerIdentityStore {
    /// Set once when the daemon starts; connections made before that are not checked.
    static var shared: ServerIdentityStore?

    private let fileURL: URL
    private let acceptedInApp: (String, Int) -> String?
    private let postQuantumAcceptedInApp: (String, Int) -> String?
    private let log: (String) -> Void
    private let lock = NSLock()
    private var known: [String: String]

    /// - Parameter acceptedInApp: the identity Wired Client holds for a server, if any.
    init(fileURL: URL, acceptedInApp: @escaping (String, Int) -> String? = { _, _ in nil },
         postQuantumAcceptedInApp: @escaping (String, Int) -> String? = { _, _ in nil },
         log: @escaping (String) -> Void = { _ in }) {
        self.fileURL = fileURL
        self.acceptedInApp = acceptedInApp
        self.postQuantumAcceptedInApp = postQuantumAcceptedInApp
        self.log = log
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            self.known = decoded
        } else {
            self.known = [:]
        }
    }

    /// What Wired Client stores when the user accepts a server identity.
    static func identityAcceptedInWiredClient(host: String, port: Int) -> String? {
        UserDefaults(suiteName: "fr.read-write.Wired3.TrustStore")?.string(forKey: "serverIdentity.\(host):\(port)")
    }

    /// The decision for one connection, in the form the connection expects.
    func handler(host: String, port: Int) -> (String, Bool, Bool) -> Bool {
        return { [self] fingerprint, _, _ in accepts(fingerprint: fingerprint, host: host, port: port) }
    }

    /// For `Connection.postQuantumTrustHandler`.
    func postQuantumHandler(host: String, port: Int) -> (String?) -> Bool {
        return { [self] fingerprint in acceptsPostQuantum(fingerprint: fingerprint, host: host, port: port) }
    }

    /// The post-quantum identity the user accepted for this server in Wired Client.
    static func postQuantumIdentityAcceptedInWiredClient(host: String, port: Int) -> String? {
        UserDefaults(suiteName: "fr.read-write.Wired3.TrustStore")?.string(forKey: "serverPostQuantumIdentity.\(host):\(port)")
    }

    /// Decides for the post-quantum identity a server proved while connecting, `nil` when it
    /// proved none. Once a server has shown one it is expected every time: a server that
    /// comes without it could be someone posing as an older version of it.
    func acceptsPostQuantum(fingerprint: String?, host: String, port: Int) -> Bool {
        let key = "\(host):\(port)#pq"
        lock.lock()
        defer { lock.unlock() }

        guard let stored = known[key] else {
            if let fingerprint, !fingerprint.isEmpty {
                known[key] = fingerprint
                save()
                log("identity.recorded server=\(host):\(port) kind=post_quantum")
            }
            return true
        }
        if stored == fingerprint { return true }

        if let fingerprint, !fingerprint.isEmpty, postQuantumAcceptedInApp(host, port) == fingerprint {
            known[key] = fingerprint
            save()
            log("identity.updated server=\(host):\(port) kind=post_quantum reason=accepted_in_wired_client")
            return true
        }
        log("identity.refused server=\(host):\(port) kind=post_quantum reason=\(fingerprint == nil ? "no_identity" : "changed") "
            + "hint=connect to this server with Wired Client to review the change")
        return false
    }

    func accepts(fingerprint: String, host: String, port: Int) -> Bool {
        let key = "\(host):\(port)"
        lock.lock()
        defer { lock.unlock() }

        guard let stored = known[key] else {
            // A server without identity cannot be remembered: there is nothing to compare later.
            if !fingerprint.isEmpty {
                known[key] = fingerprint
                save()
                log("identity.recorded server=\(key)")
            }
            return true
        }
        if stored == fingerprint { return true }

        if !fingerprint.isEmpty, acceptedInApp(host, port) == fingerprint {
            known[key] = fingerprint
            save()
            log("identity.updated server=\(key) reason=accepted_in_wired_client")
            return true
        }
        log("identity.refused server=\(key) reason=\(fingerprint.isEmpty ? "no_identity" : "changed") "
            + "hint=connect to this server with Wired Client to review the change")
        return false
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(known) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
