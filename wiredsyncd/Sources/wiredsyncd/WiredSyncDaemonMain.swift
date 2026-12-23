import Foundation
import Darwin

@main
struct WiredSyncDaemonMain {
    static func main() {
        // Before anything is opened: an option that is not known used to be ignored, and the daemon ran.
        switch LaunchRequest(arguments: Array(CommandLine.arguments.dropFirst())) {
        case .run: break
        case .version:
            print("wiredsyncd \(kDaemonVersion)")
            exit(0)
        case .refused(let argument):
            fputs("wiredsyncd: unknown argument \(argument). It takes none but --version: Wired Client starts it.\n", stderr)
            exit(64)
        }
        signal(SIGPIPE, SIG_IGN)
        // The library hands work to the main queue: the end of each connection, the watch of a
        // silent server. Waiting for commands on the main thread, the daemon never ran any of it,
        // and every connection it had made stayed in memory.
        runOffMainThread(name: "wiredsyncd.control", { try runServer() }, completion: { error in
            if let error {
                fputs("wiredsyncd: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            exit(0)
        })
        // A run loop without any source returns at once.
        let keepAlive = Timer(timeInterval: 3600, repeats: true) { _ in }
        RunLoop.main.add(keepAlive, forMode: .common)
        RunLoop.main.run()
    }
}

/// Runs `work` on a thread of its own, so that the calling thread stays free, and reports how it ended.
func runOffMainThread(name: String, _ work: @escaping () throws -> Void, completion: @escaping (Error?) -> Void) {
    let thread = Thread {
        do {
            try work()
            completion(nil)
        } catch {
            completion(error)
        }
    }
    thread.name = name
    // As much as the main thread, where this work used to run.
    thread.stackSize = 8 * 1024 * 1024
    thread.start()
}
