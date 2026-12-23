import Foundation
import Darwin

/// One daemon at a time for a data folder: two would work on the same pairs, and the second
/// used to take the socket of the first, which nobody could talk to any more.
final class SingleInstance {
    private let descriptor: Int32

    struct AlreadyRunning: LocalizedError {
        var errorDescription: String? { "another wiredsyncd already runs for this folder" }
    }

    /// Waits a little: when the daemon is replaced by a newer one, the former may still be leaving.
    init(paths: PathLayout, patience: TimeInterval = 8) throws {
        let path = paths.runDir.appendingPathComponent("wiredsyncd.lock", isDirectory: false).path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw NSError(domain: "wiredsyncd", code: 13, userInfo: [NSLocalizedDescriptionKey: "cannot open \(path)"])
        }
        let end = Date().addingTimeInterval(patience)
        while true {
            // A daemon up to version 31 holds no lock: it is known by its answer.
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                if !Self.isAnswered(paths.socketPath.path) { break }
                flock(descriptor, LOCK_UN)
            }
            guard Date() < end else {
                close(descriptor)
                throw AlreadyRunning()
            }
            usleep(200_000)
        }
        self.descriptor = descriptor
    }

    /// The system gives the lock back by itself when the daemon ends, however it ends.
    deinit { close(descriptor) }

    /// Whether somebody listens behind a socket; the file alone may be left from a daemon that died.
    static func isAnswered(_ path: String) -> Bool {
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        guard client >= 0 else { return false }
        defer { close(client) }
        var address = socketAddr(path: path)
        let length = socklen_t(MemoryLayout<sa_family_t>.size + MemoryLayout.size(ofValue: address.sun_path))
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, length) }
        } == 0
    }
}

/// What the daemon was started with. launchd gives it no argument.
enum LaunchRequest: Equatable {
    case run
    case version
    case refused(String)

    init(arguments: [String]) {
        switch arguments.first {
        case nil: self = .run
        case "--version" where arguments.count == 1: self = .version
        case let argument?: self = .refused(argument)
        }
    }
}
