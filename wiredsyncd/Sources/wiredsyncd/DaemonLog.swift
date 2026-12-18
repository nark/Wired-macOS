import Foundation
import Darwin
import WiredSwift

/// A log file that never grows without bound.
///
/// When the file reaches `maxBytes` it becomes `name.1`, the previous `name.1` becomes
/// `name.2`, and so on; files beyond `keep` are deleted.
final class RotatingLog {
    let url: URL
    private let maxBytes: UInt64
    private let keep: Int
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var size: UInt64 = 0

    init(directory: URL, name: String, maxBytes: UInt64, keep: Int) {
        self.url = directory.appendingPathComponent(name, isDirectory: false)
        self.maxBytes = max(1, maxBytes)
        self.keep = max(0, keep)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    func write(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        lock.lock()
        defer { lock.unlock() }
        if descriptor >= 0, size > 0, size + UInt64(bytes.count) > maxBytes { rotate() }
        if descriptor < 0, !open() { return }
        let written = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        if written > 0 { size += UInt64(written) }
    }

    private func open() -> Bool {
        descriptor = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        var info = stat()
        size = fstat(descriptor, &info) == 0 ? UInt64(max(0, info.st_size)) : 0
        if size >= maxBytes { rotate() }
        if descriptor < 0 {
            descriptor = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
            size = 0
        }
        return descriptor >= 0
    }

    private func rotate() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
        size = 0
        let fm = FileManager.default
        func path(_ index: Int) -> String { index == 0 ? url.path : "\(url.path).\(index)" }
        try? fm.removeItem(atPath: path(keep))
        if keep > 0 {
            for index in stride(from: keep - 1, through: 0, by: -1) {
                _ = rename(path(index), path(index + 1))
            }
        }
    }
}

/// Where the daemon writes what it does, and how much of it.
enum DaemonLog {
    static let directoryEnv = "WIREDSYNCD_LOG_DIR"
    /// Also print every line, and every protocol message, on standard output.
    static let debugEnv = "WIREDSYNCD_DEBUG"

    /// At most 2 MB per file and three older files: 8 MB in all.
    static let maxBytes: UInt64 = 2 * 1024 * 1024
    static let keptFiles = 3
    /// Standard output used to receive everything, in a file launchd never trims.
    static let maxInheritedOutputBytes: Int64 = 1024 * 1024

    private static var file: RotatingLog?
    private static var echo = false
    private static let libraryRelay = LibraryLogRelay()

    static func start(paths: PathLayout, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let directory: URL
        if let custom = environment[directoryEnv] {
            directory = URL(fileURLWithPath: custom, isDirectory: true)
        } else if environment[PathLayout.appSupportDirEnv] != nil {
            directory = paths.baseDir.appendingPathComponent("logs", isDirectory: true)
        } else {
            directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/WiredSync", isDirectory: true)
        }
        file = RotatingLog(directory: directory, name: "wiredsyncd.log", maxBytes: maxBytes, keep: keptFiles)
        echo = environment[debugEnv] == "1"

        truncateInheritedOutput(STDOUT_FILENO)
        truncateInheritedOutput(STDERR_FILENO)
        // Nothing but a crash report should reach the files launchd appends to.
        if !echo { _ = freopen("/dev/null", "a", stdout) }

        // The library reports every protocol message at debug level.
        Logger.setMaxLevel(echo ? .DEBUG : .WARNING)
        Logger.setDestinations(echo ? [.Stdout] : [])
        Logger.delegate = libraryRelay
    }

    static func write(_ line: String) {
        file?.write(line)
        if echo {
            fputs("wiredsyncd: \(line)\n", stdout)
            fflush(stdout)
        }
    }

    /// Empties a regular file inherited from launchd once it is too large.
    private static func truncateInheritedOutput(_ descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
        guard info.st_size > maxInheritedOutputBytes else { return }
        _ = ftruncate(descriptor, 0)
    }
}

private final class LibraryLogRelay: LoggerDelegate {
    func loggerDidLog(level: Logger.LogLevel, message: String, date: Date) {
        guard level.rawValue <= Logger.LogLevel.WARNING.rawValue else { return }
        DaemonLog.write("\(ISO8601DateFormatter().string(from: date)) library.\(level.description.lowercased()) \(message)")
    }
}
