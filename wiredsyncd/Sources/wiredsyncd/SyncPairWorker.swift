import Foundation
import Darwin
import WiredSwift

/// One file or folder could not be handled. The others still can.
struct ItemFailure: Error {
    let reason: String
    var serverCode: UInt32?
    /// The item changed while it was being handled: the next cycle will deal with it.
    var isTemporary = false

    init(_ reason: String, serverCode: UInt32? = nil, isTemporary: Bool = false) {
        self.reason = reason
        self.serverCode = serverCode
        self.isTemporary = isTemporary
    }
}

private enum ServerErrorCode {
    static let permissionDenied: UInt32 = 5
    static let fileNotFound: UInt32 = 14
    static let fileExists: UInt32 = 15
}

/// Brings a local folder and a remote one to the same state.
///
/// - Nothing is deleted unless both sides were known to hold it before (see `SyncRules`).
/// - A version replaced because of a conflict is kept next to the file, as a conflict copy.
/// - Local files deleted on the server go to the Trash, if the disk has one.
/// - An unreadable file or folder is left alone, on both sides.
final class SyncPairWorker {
    /// The server truncates longer lists without saying so.
    private static let maxListedEntries = 10_000
    private static let controlTimeout: Double = 30
    private static let transferTimeout: TimeInterval = 120

    fileprivate let pair: SyncPair
    fileprivate let store: SQLiteStore
    private let secrets: SecretStore
    private let specPath: String
    fileprivate let log: (String) -> Void
    private let clientInfoDelegate = DaemonClientInfoDelegate()

    init(pair: SyncPair, store: SQLiteStore, secrets: SecretStore, specPath: String, log: @escaping (String) -> Void) {
        self.pair = pair
        self.store = store
        self.secrets = secrets
        self.specPath = specPath
        self.log = log
    }

    private func withTimeout<T>(seconds: Double, label: String, operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let ns = UInt64(max(0.1, seconds) * 1_000_000_000)
                try await Task.sleep(nanoseconds: ns)
                throw NSError(
                    domain: "wiredsyncd.sync",
                    code: 901,
                    userInfo: [NSLocalizedDescriptionKey: "Timeout (\(Int(seconds))s) during \(label)"]
                )
            }
            guard let first = try await group.next() else {
                throw NSError(domain: "wiredsyncd.sync", code: 902, userInfo: [NSLocalizedDescriptionKey: "Timeout group failed for \(label)"])
            }
            group.cancelAll()
            return first
        }
    }

    private func syncError(_ code: Int, _ message: String, underlying: Error? = nil) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: message]
        if let underlying { info[NSUnderlyingErrorKey] = underlying }
        return NSError(domain: "wiredsyncd.sync", code: code, userInfo: info)
    }

    // MARK: - Cycle

    func runCycle(connection control: AsyncConnection, spec: P7Spec, url: Url) async throws -> Bool {
        let synced = try store.syncedItems(pairID: pair.id)
        try prepareLocalRoot(hasHistory: !synced.isEmpty)

        let remote = try await fetchRemoteInventory(connection: control)
        try Task.checkCancellation()
        let local = try scanLocalTree()
        log("sync.inventory pair=\(pair.id) local=\(local.entries.count) remote=\(remote.map { String($0.entries.count) } ?? "unknown")")

        let failures = try await Reconciliation(
            worker: self,
            control: control,
            spec: spec,
            url: url,
            local: local,
            remote: remote,
            synced: try checkedHistory(synced, local: local)
        ).run()

        if !failures.isEmpty {
            let details = failures.prefix(3).map { "\($0.path): \($0.reason)" }.joined(separator: "; ")
            throw syncError(904, "\(failures.count) item(s) not synchronised. \(details)")
        }
        return remote != nil
    }

    // MARK: - Local folder

    /// Tells the paired folder from an empty one found at the same place, such as the mount
    /// point of a disk that is not connected.
    private var markerPath: String {
        localAbsolute(relativePath: ".wiredsync-\(pair.id.prefix(8).lowercased())")
    }

    private func missingFolderError() -> NSError {
        syncError(952, "The local folder \(pair.localPath) is missing or was replaced by an empty one. Nothing is synchronised, "
            + "to protect the files on the server. Put the folder back, or turn its synchronisation off and on again.")
    }

    func prepareLocalRoot(hasHistory: Bool) throws {
        var isDirectory: ObjCBool = false
        let localExists = FileManager.default.fileExists(atPath: pair.localPath, isDirectory: &isDirectory)
        if localExists && !isDirectory.boolValue {
            throw syncError(951, "Local sync path is not a directory: \(pair.localPath)")
        }
        if !localExists {
            if pair.mode == .clientToServer {
                throw syncError(950, "Local sync path missing for client_to_server pair: \(pair.localPath)")
            }
            guard !hasHistory else { throw missingFolderError() }
            try FileManager.default.createDirectory(atPath: pair.localPath, withIntermediateDirectories: true)
            log("sync.local_created pair=\(pair.id) path=\(pair.localPath)")
        }
    }

    /// Returns `synced` if it describes this very folder, and nothing otherwise.
    private func checkedHistory(_ synced: [String: SyncedItem], local: LocalInventory) throws -> [String: SyncedItem] {
        guard !FileManager.default.fileExists(atPath: markerPath) else { return synced }
        if !synced.isEmpty && local.entries.isEmpty { throw missingFolderError() }

        let isWritable = access(pair.localPath, W_OK) == 0
        let isFromOlderVersion = synced.values.allSatisfy(\.isLegacy)
        if isWritable {
            let note = "Wired uses this file to recognise this synchronised folder. Please keep it.\n"
            try note.write(toFile: markerPath, atomically: true, encoding: .utf8)
        }
        if isFromOlderVersion || !isWritable { return synced }

        log("sync.history_reset pair=\(pair.id) reason=local_folder_replaced")
        try store.clearSyncedItems(pairID: pair.id)
        return [:]
    }

    fileprivate struct LocalInventory {
        var entries: [String: LocalEntry] = [:]
        var skipped = SkippedPaths()
    }

    private func scanLocalTree() throws -> LocalInventory {
        var inventory = LocalInventory()
        var folders = [""]
        while let folder = folders.popLast() {
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: localAbsolute(relativePath: folder))
            } catch {
                guard !folder.isEmpty else { throw error }
                inventory.skipped.insert(folder, reason: "folder not readable")
                continue
            }
            for name in names {
                let relativePath = folder.isEmpty ? name : "\(folder)/\(name)"
                if shouldIgnore(relativePath: relativePath) { continue }
                switch localState(relativePath) {
                case .missing: continue
                case .unusable: inventory.skipped.insert(relativePath, reason: nil)
                case .present(let entry):
                    inventory.entries[relativePath] = entry
                    if entry.isDirectory { folders.append(relativePath) }
                }
            }
        }
        return inventory
    }

    fileprivate enum LocalState: Equatable {
        case missing
        case present(LocalEntry)
        /// A link, a device… or something that cannot be examined.
        case unusable

        init(_ entry: LocalEntry?) { self = entry.map { .present($0) } ?? .missing }
    }

    fileprivate func localState(_ relativePath: String) -> LocalState {
        var info = stat()
        guard lstat(localAbsolute(relativePath: relativePath), &info) == 0 else { return errno == ENOENT ? .missing : .unusable }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else { return .unusable }
        return .present(LocalEntry(
            relativePath: relativePath,
            isDirectory: kind == S_IFDIR,
            size: kind == S_IFDIR ? 0 : UInt64(max(0, info.st_size)),
            modificationTime: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
        ))
    }

    // MARK: - Connections

    func connectControlIfNeeded(connection control: AsyncConnection) async throws -> Url {
        log("sync.connect pair=\(pair.id) kind=control endpoint=\(pair.endpoint.serverURL)")

        let url = try makeURL(endpoint: resolvedEndpoint())
        let verdict = IdentityVerdict()
        let trust = ServerIdentityStore.shared?.handlers(host: url.hostname, port: url.port, verdict: verdict)
        control.serverTrustHandler = trust?.identity
        control.postQuantumTrustHandler = trust?.postQuantum
        do {
            try await withTimeout(seconds: 10, label: "connect") {
                try control.connect(withUrl: url, compression: .LZ4)
            }
        } catch _ where verdict.wasRefused {
            // Otherwise the user only reads that the key exchange failed.
            throw syncError(960, ServerIdentityStore.refusalDescription(host: url.hostname, port: url.port))
        }
        log("sync.connected pair=\(pair.id) kind=control")
        return url
    }

    func disconnectControl(connection control: AsyncConnection) {
        log("sync.disconnect pair=\(pair.id) kind=control")
        control.disconnect()
    }

    /// Sends a request and returns its reply; a refusal throws an `ItemFailure`.
    @discardableResult
    fileprivate func request(_ name: String, path: String, connection: AsyncConnection) async throws -> P7Message {
        let message = P7Message(withName: name, spec: connection.spec)
        message.addParameter(field: "wired.file.path", value: path)
        do {
            return try await withTimeout(seconds: Self.controlTimeout, label: name) {
                // The stream ends without a reply when the task is cancelled.
                guard let reply = try await connection.sendAsync(message) else { throw CancellationError() }
                return reply
            }
        } catch let AsyncConnectionError.serverError(message) {
            let code = message.enumeration(forField: "wired.error") ?? 0
            throw ItemFailure("refused by the server (\(message.string(forField: "wired.error.string") ?? "?"), code \(code))", serverCode: code)
        }
    }

    private func connectForTransfer(spec: P7Spec, url: Url) throws -> AsyncConnection {
        let connection = AsyncConnection(withSpec: spec)
        connection.clientInfoDelegate = clientInfoDelegate
        connection.nick = DaemonIdentity.nick(forRemotePath: pair.remotePath)
        connection.icon = DaemonIdentity.folderIconBase64()
        connection.interactive = false
        let trust = ServerIdentityStore.shared?.handlers(host: url.hostname, port: url.port)
        connection.serverTrustHandler = trust?.identity
        connection.postQuantumTrustHandler = trust?.postQuantum
        // LZ4 costs almost nothing on data that does not compress, unlike DEFLATE, the default,
        // which held transfers to a fraction of what the link allows.
        try connection.connect(withUrl: url, compression: .LZ4)
        return connection
    }

    private func makeURL(endpoint: SyncEndpoint) throws -> Url {
        let trimmed = endpoint.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "wiredsyncd.sync", code: 100, userInfo: [NSLocalizedDescriptionKey: "Missing server URL"])
        }

        // Build URL with just host/port so that special chars in login/password
        // never enter the URL string and are not subject to percent-encoding round-trips.
        let normalized = trimmed.hasPrefix("wired://") ? trimmed : "wired://\(trimmed)"
        guard let components = URLComponents(string: normalized) else {
            throw NSError(domain: "wiredsyncd.sync", code: 101, userInfo: [NSLocalizedDescriptionKey: "Invalid server URL"])
        }

        guard let final = components.string else {
            throw NSError(domain: "wiredsyncd.sync", code: 102, userInfo: [NSLocalizedDescriptionKey: "Invalid server URL components"])
        }
        let url = Url(withString: final)
        if !endpoint.login.isEmpty {
            url.login = endpoint.login
        }
        if !endpoint.password.isEmpty {
            url.password = endpoint.password
        }
        return url
    }

    private func resolvedEndpoint() throws -> SyncEndpoint {
        var endpoint = pair.endpoint
        endpoint.password = try secrets.readPassword(pairID: pair.id) ?? ""
        return endpoint
    }

    // MARK: - Remote folder

    fileprivate struct RemoteInventory {
        var entries: [String: RemoteEntry] = [:]
        var skipped = SkippedPaths()
    }

    /// Returns `nil` when the account may write to the folder but not list it.
    private func fetchRemoteInventory(connection control: AsyncConnection) async throws -> RemoteInventory? {
        do {
            return try await listRemoteTree(connection: control)
        } catch let AsyncConnectionError.serverError(message)
            where pair.mode == .clientToServer && message.enumeration(forField: "wired.error") == ServerErrorCode.permissionDenied {
            log("sync.list_remote_unavailable pair=\(pair.id) reason=permission_denied")
            return nil
        } catch {
            log("sync.list_remote_failed pair=\(pair.id) reason=\(describeSyncError(error))")
            throw syncError(903, "Remote listing failed; nothing is synchronised", underlying: error)
        }
    }

    private func listRemoteTree(connection: AsyncConnection) async throws -> RemoteInventory {
        var inventory = RemoteInventory()
        var folders = [pair.remotePath]
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            for response in try await listRemoteFolder(folder, connection: connection) {
                let absolutePath = response.string(forField: "wired.file.path") ?? ""
                let relativePath = normalizedRelative(path: absolutePath, root: pair.remotePath)
                if relativePath.isEmpty || shouldIgnore(relativePath: relativePath) { continue }

                let isDirectory = (1...4).contains(response.uint32(forField: "wired.file.type") ?? 0)
                if isDirectory && response.bool(forField: "wired.file.link") == true {
                    // Following it could lead out of the folder, or never end.
                    inventory.skipped.insert(relativePath, reason: nil)
                    continue
                }
                inventory.entries[relativePath] = RemoteEntry(
                    relativePath: relativePath,
                    absolutePath: absolutePath,
                    isDirectory: isDirectory,
                    size: response.uint64(forField: "wired.file.data_size") ?? 0,
                    modificationTime: response.date(forField: "wired.file.modification_time")?.timeIntervalSince1970 ?? 0
                )
                if isDirectory { folders.append(absolutePath) }
            }
        }
        return inventory
    }

    /// Returns a complete list or throws: a missing entry would look like a deleted file.
    fileprivate func listRemoteFolder(_ path: String, connection: AsyncConnection) async throws -> [P7Message] {
        try await withTimeout(seconds: Self.controlTimeout, label: "list \(path)") {
            let message = P7Message(withName: "wired.file.list_directory", spec: connection.spec)
            message.addParameter(field: "wired.file.path", value: path)
            var entries: [P7Message] = []
            var isComplete = false
            for try await response in try connection.sendAndWaitMany(message) {
                if response.name == "wired.file.file_list" { entries.append(response) }
                if response.name == "wired.file.file_list.done" { isComplete = true }
            }
            guard isComplete else { throw AsyncConnectionError.notConnected }
            guard entries.count < Self.maxListedEntries else {
                throw self.syncError(905, "\(path) has more than \(Self.maxListedEntries) items, which is not supported")
            }
            return entries
        }
    }

    /// Current state on the server. Throws an `ItemFailure` if the account may not ask.
    private func remoteState(_ relativePath: String, connection: AsyncConnection) async throws -> RemoteEntry? {
        let absolutePath = remoteAbsolute(relativePath: relativePath)
        do {
            let info = try await request("wired.file.get_info", path: absolutePath, connection: connection)
            return RemoteEntry(
                relativePath: relativePath,
                absolutePath: absolutePath,
                isDirectory: (1...4).contains(info.uint32(forField: "wired.file.type") ?? 0),
                size: info.uint64(forField: "wired.file.data_size") ?? 0,
                modificationTime: info.date(forField: "wired.file.modification_time")?.timeIntervalSince1970 ?? 0
            )
        } catch let failure as ItemFailure where failure.serverCode == ServerErrorCode.fileNotFound {
            return nil
        }
    }

    /// Another client may have written since the list was received.
    private func checkRemoteUnchanged(_ relativePath: String, expected: RemoteEntry?, connection: AsyncConnection) async throws {
        let current: RemoteEntry?
        do {
            current = try await remoteState(relativePath, connection: connection)
        } catch let failure as ItemFailure where failure.serverCode == ServerErrorCode.permissionDenied {
            return
        }
        let isUnchanged = current?.size == expected?.size && current?.isDirectory == expected?.isDirectory
            && abs((current?.modificationTime ?? 0) - (expected?.modificationTime ?? 0)) < 0.001
        guard isUnchanged else { throw ItemFailure("changed on the server meanwhile", isTemporary: true) }
    }

    fileprivate func createRemoteDirectory(_ relativePath: String, connection: AsyncConnection) async throws {
        do {
            try await request("wired.transfer.upload_directory", path: remoteAbsolute(relativePath: relativePath), connection: connection)
        } catch let failure as ItemFailure where failure.serverCode == ServerErrorCode.fileExists {}
    }

    fileprivate func deleteRemoteFile(_ entry: RemoteEntry, connection: AsyncConnection) async throws {
        try await checkRemoteUnchanged(entry.relativePath, expected: entry, connection: connection)
        try await request("wired.file.delete", path: entry.absolutePath, connection: connection)
    }

    /// Deletes a folder only if it is empty: the server would delete its content too.
    fileprivate func deleteRemoteDirectoryIfEmpty(_ relativePath: String, connection: AsyncConnection) async throws -> Bool {
        let path = remoteAbsolute(relativePath: relativePath)
        guard try await listRemoteFolder(path, connection: connection).isEmpty else { return false }
        try await request("wired.file.delete", path: path, connection: connection)
        return true
    }

    // MARK: - Local changes

    /// Runs an operation on the local disk; its failure only concerns the current item.
    fileprivate func onDisk<T>(_ operation: () throws -> T) throws -> T {
        do {
            return try operation()
        } catch let failure as ItemFailure {
            throw failure
        } catch {
            throw ItemFailure(error.localizedDescription)
        }
    }

    private func checkLocalUnchanged(_ relativePath: String, expected: LocalEntry?) throws {
        guard localState(relativePath) == LocalState(expected) else {
            throw ItemFailure("changed on this computer meanwhile", isTemporary: true)
        }
    }

    fileprivate func deleteLocalFile(_ entry: LocalEntry) throws {
        try checkLocalUnchanged(entry.relativePath, expected: entry)
        let file = URL(fileURLWithPath: localAbsolute(relativePath: entry.relativePath))
        try onDisk {
            if let folder = ProcessInfo.processInfo.environment["WIREDSYNCD_TRASH_DIR"] {
                let destination = URL(fileURLWithPath: folder).appendingPathComponent("\(UUID().uuidString)-\(file.lastPathComponent)")
                try FileManager.default.moveItem(at: file, to: destination)
            } else {
                do {
                    try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                } catch {
                    // Some disks have no Trash.
                    try FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    /// Deletes a folder that holds nothing but what Finder adds.
    fileprivate func deleteLocalDirectoryIfEmpty(_ relativePath: String) -> Bool {
        let path = localAbsolute(relativePath: relativePath)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path),
              Set(names).isSubset(of: [".DS_Store"]) else { return false }
        if !names.isEmpty { unlink((path as NSString).appendingPathComponent(".DS_Store")) }
        return rmdir(path) == 0
    }

    fileprivate func createLocalDirectory(_ relativePath: String) throws {
        try onDisk {
            try FileManager.default.createDirectory(atPath: localAbsolute(relativePath: relativePath), withIntermediateDirectories: true)
        }
    }

    /// Puts a received file in place at once, so that no incomplete version is ever visible.
    fileprivate func install(_ temporaryPath: String, from remote: RemoteEntry, replacing local: LocalEntry?, keepingReplaced: Bool) throws -> SyncedItem {
        let relativePath = remote.relativePath
        let path = localAbsolute(relativePath: relativePath)
        return try onDisk {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: remote.modificationTime)], ofItemAtPath: temporaryPath)
            try checkLocalUnchanged(relativePath, expected: local)
            try exchange(temporaryPath, with: relativePath, expected: local, keepingReplaced: keepingReplaced)
            guard case .present(let installed) = localState(relativePath) else {
                throw ItemFailure("changed on this computer meanwhile", isTemporary: true)
            }
            return SyncedItem(isDirectory: false, size: installed.size, localModificationTime: installed.modificationTime,
                              remoteModificationTime: remote.modificationTime)
        }
    }

    /// Puts the new file in place in one step, so that a version written here at the same moment
    /// is not replaced without being seen: it is kept as a conflict copy.
    private func exchange(_ temporaryPath: String, with relativePath: String, expected local: LocalEntry?, keepingReplaced: Bool) throws {
        let path = localAbsolute(relativePath: relativePath)
        func keepReplaced(at replaced: String) throws {
            try FileManager.default.moveItem(atPath: replaced, toPath: conflictPath(for: path))
            log("sync.conflict pair=\(pair.id) path=\(relativePath) kept=remote")
        }

        if local == nil {
            if renamex_np(temporaryPath, path, UInt32(RENAME_EXCL)) == 0 { return }
            if errno == EEXIST { throw ItemFailure("changed on this computer meanwhile", isTemporary: true) }
        } else if renamex_np(temporaryPath, path, UInt32(RENAME_SWAP)) == 0 {
            // The previous file is now at the temporary path.
            var info = stat()
            let found = lstat(temporaryPath, &info) == 0
            let time = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
            let isExpected = found && UInt64(max(0, info.st_size)) == local?.size && time == local?.modificationTime
            if keepingReplaced || !isExpected { try keepReplaced(at: temporaryPath) }
            return
        } else if errno == ENOENT {
            throw ItemFailure("changed on this computer meanwhile", isTemporary: true)
        }

        // Volumes that cannot exchange two files.
        if keepingReplaced { try keepReplaced(at: path) }
        guard rename(temporaryPath, path) == 0 else { throw ItemFailure(String(cString: strerror(errno))) }
    }

    fileprivate func keepAsConflictCopy(_ temporaryPath: String, of relativePath: String) throws {
        try onDisk {
            try FileManager.default.moveItem(atPath: temporaryPath, toPath: conflictPath(for: localAbsolute(relativePath: relativePath)))
        }
        log("sync.conflict pair=\(pair.id) path=\(relativePath) kept=local")
    }

    fileprivate func hasSameContent(_ temporaryPath: String, as local: LocalEntry) -> Bool {
        FileManager.default.contentsEqual(atPath: temporaryPath, andPath: localAbsolute(relativePath: local.relativePath))
    }

    // MARK: - Transfers

    /// Downloads to a temporary file next to the destination and returns its path.
    fileprivate func download(_ entry: RemoteEntry, spec: P7Spec, url: Url) throws -> String {
        let path = localAbsolute(relativePath: entry.relativePath)
        let temporaryPath = ((path as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent(syncTemporaryDownloadName(for: (path as NSString).lastPathComponent))
        try onDisk {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        }

        let connection = try connectForTransfer(spec: spec, url: url)
        defer { connection.disconnect() }

        let message = P7Message(withName: "wired.transfer.download_file", spec: spec)
        message.addParameter(field: "wired.file.path", value: entry.absolutePath)
        message.addParameter(field: "wired.transfer.data_offset", value: UInt64(0))
        message.addParameter(field: "wired.transfer.rsrc_offset", value: UInt64(0))
        guard connection.send(message: message) else { throw syncError(200, "Unable to request remote download") }

        let start = try waitForTransferMessage(connection: connection, expected: "wired.transfer.download")
        guard start.uint64(forField: "wired.transfer.data") == entry.size else {
            throw ItemFailure("changed on the server meanwhile", isTemporary: true)
        }

        do {
            let file = try onDisk { () -> FileHandle in
                guard FileManager.default.createFile(atPath: temporaryPath, contents: nil) else {
                    throw ItemFailure("cannot write in the local folder: \(String(cString: strerror(errno)))")
                }
                return try FileHandle(forWritingTo: URL(fileURLWithPath: temporaryPath))
            }
            defer { try? file.close() }

            var remaining = entry.size
            while remaining > 0 {
                try Task.checkCancellation()
                // Without a pool, the whole file would stay in memory until the end.
                try autoreleasepool {
                    let data = try connection.socket.readOOB(timeout: Self.transferTimeout)
                    guard UInt64(data.count) <= remaining else { throw ItemFailure("the server sent more data than announced") }
                    try onDisk { try file.write(contentsOf: data) }
                    remaining -= UInt64(data.count)
                }
            }
            try onDisk { try file.synchronize() }
        } catch {
            unlink(temporaryPath)
            throw error
        }
        return temporaryPath
    }

    /// Uploads a file and waits until the server confirms that it has it.
    fileprivate func upload(_ entry: LocalEntry, replacing remote: RemoteEntry?, remoteIsKnown: Bool,
                            control: AsyncConnection, spec: P7Spec, url: Url) async throws -> SyncedItem {
        let relativePath = entry.relativePath
        let path = remoteAbsolute(relativePath: relativePath)
        let file = try onDisk { try FileHandle(forReadingFrom: URL(fileURLWithPath: localAbsolute(relativePath: relativePath))) }
        defer { try? file.close() }
        try checkLocalUnchanged(relativePath, expected: entry)

        var (connection, offset) = try startUpload(entry, path: path, spec: spec, url: url)
        defer { connection.disconnect() }
        if offset > 0 {
            let isOurs = try store.isPendingUpload(pairID: pair.id, relativePath: relativePath, size: entry.size, modificationTime: entry.modificationTime)
            if !isOurs {
                // Left by another version of the file: continuing it would mix both.
                connection.disconnect()
                try await request("wired.file.delete", path: "\(path).WiredTransfer", connection: control)
                (connection, offset) = try startUpload(entry, path: path, spec: spec, url: url)
                guard offset == 0 else { throw ItemFailure("an incomplete upload of another version is in the way") }
            }
        }
        // The server now reserves this name for us: what is checked here stays true until the end.
        if remoteIsKnown { try await checkRemoteUnchanged(relativePath, expected: remote, connection: control) }
        try store.setPendingUpload(pairID: pair.id, relativePath: relativePath, size: entry.size, modificationTime: entry.modificationTime)

        let message = P7Message(withName: "wired.transfer.upload", spec: spec)
        message.addParameter(field: "wired.file.path", value: path)
        message.addParameter(field: "wired.transfer.data", value: entry.size - offset)
        message.addParameter(field: "wired.transfer.rsrc", value: UInt64(0))
        message.addParameter(field: "wired.transfer.finderinfo", value: Data(count: 32).base64EncodedData())
        guard connection.send(message: message) else { throw syncError(202, "Unable to start remote upload") }

        try onDisk { try file.seek(toOffset: offset) }
        var remaining = entry.size - offset
        while remaining > 0 {
            try Task.checkCancellation()
            try autoreleasepool {
                let data = try onDisk { try file.read(upToCount: Int(min(65_536, remaining))) ?? Data() }
                remaining -= UInt64(data.count)
                // Checked before the last part, so that the server never publishes a mix of two versions.
                if data.isEmpty || remaining == 0 {
                    do {
                        try checkLocalUnchanged(relativePath, expected: entry)
                        if data.isEmpty { throw ItemFailure("changed on this computer meanwhile", isTemporary: true) }
                    } catch {
                        try store.removePendingUpload(pairID: pair.id, relativePath: relativePath)
                        throw error
                    }
                }
                do {
                    try connection.socket.writeOOB(data: data, timeout: Self.transferTimeout)
                } catch {
                    // The server may have explained why it stopped reading.
                    if let reply = try? connection.readMessage(), reply.name == "wired.error" {
                        throw ItemFailure("refused by the server (\(reply.string(forField: "wired.error.string") ?? "?"))")
                    }
                    throw error
                }
            }
        }

        guard connection.send(message: P7Message(withName: "wired.send_ping", spec: spec)) else { throw syncError(202, "Upload not confirmed") }
        _ = try waitForTransferMessage(connection: connection, expected: "wired.ping")
        try store.removePendingUpload(pairID: pair.id, relativePath: relativePath)

        var synced = SyncedItem(isDirectory: false, size: entry.size, localModificationTime: entry.modificationTime, remoteModificationTime: nil)
        if remoteIsKnown, let state = try? await remoteState(relativePath, connection: control), state.size == entry.size {
            synced.remoteModificationTime = state.modificationTime
        }
        return synced
    }

    private func startUpload(_ entry: LocalEntry, path: String, spec: P7Spec, url: Url) throws -> (AsyncConnection, UInt64) {
        let connection = try connectForTransfer(spec: spec, url: url)
        do {
            let message = P7Message(withName: "wired.transfer.upload_file", spec: spec)
            message.addParameter(field: "wired.file.path", value: path)
            message.addParameter(field: "wired.transfer.data_size", value: entry.size)
            message.addParameter(field: "wired.transfer.rsrc_size", value: UInt64(0))
            guard connection.send(message: message) else { throw syncError(201, "Unable to request remote upload") }

            let ready = try waitForTransferMessage(connection: connection, expected: "wired.transfer.upload_ready")
            // The server proposes another name while someone else is sending the same file.
            if let proposed = ready.string(forField: "wired.file.path"), proposed != path {
                throw ItemFailure("being sent by another client", isTemporary: true)
            }
            let offset = ready.uint64(forField: "wired.transfer.data_offset") ?? 0
            guard offset <= entry.size else { throw ItemFailure("an incomplete upload of another version is in the way") }
            return (connection, offset)
        } catch {
            connection.disconnect()
            throw error
        }
    }

    private func waitForTransferMessage(connection: AsyncConnection, expected: String) throws -> P7Message {
        try Self.awaitTransferMessage(expected, reading: { try connection.readMessage() }, answering: { _ = connection.send(message: $0) })
    }

    /// Reads until `expected` comes. The server may first make the transfer wait for its turn, for hours if it
    /// must: it then tells a position from time to time, which is also when a cancellation is noticed.
    static func awaitTransferMessage(_ expected: String, reading: () throws -> P7Message, answering: (P7Message) -> Void) throws -> P7Message {
        while true {
            try Task.checkCancellation()
            let message = try reading()

            if message.name == expected {
                return message
            }

            if message.name == "wired.send_ping" || message.name == "wired.transfer.send_ping" {
                let reply = P7Message(withName: "wired.ping", spec: message.spec)
                if let transaction = message.uint32(forField: "wired.transaction") {
                    reply.addParameter(field: "wired.transaction", value: transaction)
                }
                answering(reply)
                continue
            }

            if message.name == "wired.transfer.queue" {
                continue
            }

            if message.name == "wired.error" {
                let code = message.enumeration(forField: "wired.error") ?? 0
                let text = message.string(forField: "wired.error.string") ?? "No error message"
                throw ItemFailure("refused by the server (\(text), code \(code))", serverCode: code)
            }
        }
    }

    // MARK: - Paths

    private func localAbsolute(relativePath: String) -> String {
        (pair.localPath as NSString).appendingPathComponent(relativePath)
    }

    private func remoteAbsolute(relativePath: String) -> String {
        normalizedJoin(base: pair.remotePath, relative: relativePath)
    }

    private func normalizedRelative(path: String, root: String) -> String {
        let p = NSString(string: path).standardizingPath
        let r = NSString(string: root).standardizingPath
        if p == r { return "" }
        guard p.hasPrefix(r) else { return p.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        var rel = String(p.dropFirst(r.count))
        while rel.hasPrefix("/") {
            rel.removeFirst()
        }
        return rel
    }

    private func normalizedJoin(base: String, relative: String) -> String {
        if relative.isEmpty { return base }
        if base == "/" {
            return "/\(relative)"
        }
        return (base as NSString).appendingPathComponent(relative)
    }

    private func shouldIgnore(relativePath: String) -> Bool {
        shouldIgnoreSyncRelativePath(relativePath, excludePatterns: pair.excludePatterns)
    }

    private func conflictPath(for path: String) -> String {
        let timestamp = Int(Date().timeIntervalSince1970)
        let username = pair.endpoint.login.isEmpty ? "user" : pair.endpoint.login
        let folder = (path as NSString).deletingLastPathComponent as NSString
        let name = (path as NSString).lastPathComponent
        return (0...).lazy
            .map { folder.appendingPathComponent(syncConflictName(for: name, username: username, timestamp: timestamp + $0)) }
            .first { !FileManager.default.fileExists(atPath: $0) }!
    }
}

/// Paths left alone on both sides, with everything below them.
private struct SkippedPaths {
    private(set) var reasons: [String: String?] = [:]

    mutating func insert(_ path: String, reason: String?) { reasons[path] = .some(reason) }

    func contains(_ path: String) -> Bool {
        guard !reasons.isEmpty else { return false }
        var current = path
        while !current.isEmpty {
            if reasons.keys.contains(current) { return true }
            current = (current as NSString).deletingLastPathComponent
        }
        return false
    }
}

/// One pass over every path known by either side.
private final class Reconciliation {
    private let worker: SyncPairWorker
    private let control: AsyncConnection
    private let spec: P7Spec
    private let url: Url
    private let local: SyncPairWorker.LocalInventory
    private let remote: SyncPairWorker.RemoteInventory?
    private let synced: [String: SyncedItem]
    private let rules: SyncRules

    private var failures: [(path: String, reason: String)] = []
    private var knownRemoteFolders: Set<String> = []
    private var foldersToDeleteLocally: [String] = []
    private var foldersToDeleteRemotely: [String] = []
    private var lostConnections = 0

    init(worker: SyncPairWorker, control: AsyncConnection, spec: P7Spec, url: Url,
         local: SyncPairWorker.LocalInventory, remote: SyncPairWorker.RemoteInventory?, synced: [String: SyncedItem]) {
        self.worker = worker
        self.control = control
        self.spec = spec
        self.url = url
        self.local = local
        self.remote = remote
        self.synced = synced
        rules = SyncRules(mode: worker.pair.mode, mayDeleteRemote: worker.pair.deleteRemoteEnabled, remoteIsKnown: remote != nil)
    }

    func run() async throws -> [(path: String, reason: String)] {
        for (path, reason) in local.skipped.reasons { if let reason { failures.append((path, reason)) } }

        let remoteEntries = remote?.entries ?? [:]
        let remoteSkipped = remote?.skipped ?? SkippedPaths()
        let sameNames = Set(namesOnlyDifferingByCase(remoteEntries.keys))

        // Sorted, a folder comes before its content.
        for path in Set(remoteEntries.keys).union(local.entries.keys).union(synced.keys).sorted() {
            if local.skipped.contains(path) || remoteSkipped.contains(path) { continue }
            if sameNames.contains(path) {
                failures.append((path, "another item has the same name with a different case"))
                continue
            }
            // Here its content would land in the other folder, and then look deleted from this one.
            if syncPath(path, liesBelowOneOf: sameNames) { continue }
            try await handle(path) {
                try await self.reconcile(path, local: self.local.entries[path], remote: remoteEntries[path], synced: self.synced[path])
            }
        }

        for path in foldersToDeleteLocally.reversed() {
            // If something is left inside, the folder will be created again on the server.
            if worker.deleteLocalDirectoryIfEmpty(path) { log("delete_local", path) }
            try remember(nil, path)
        }
        for path in foldersToDeleteRemotely.reversed() {
            try await handle(path) {
                if try await self.worker.deleteRemoteDirectoryIfEmpty(path, connection: self.control) { self.log("delete_remote", path) }
                try self.remember(nil, path)
            }
        }
        return failures
    }

    /// A failure on one item does not prevent handling the others, unless the server is gone.
    private func handle(_ path: String, _ operation: () async throws -> Void) async throws {
        try Task.checkCancellation()
        do {
            try await operation()
            lostConnections = 0
        } catch let failure as ItemFailure {
            worker.log("sync.item_failed pair=\(worker.pair.id) path=\(path) reason=\(failure.reason)")
            if !failure.isTemporary { failures.append((path, failure.reason)) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            lostConnections += 1
            guard lostConnections < 3, (try? await worker.request("wired.file.get_info", path: worker.pair.remotePath, connection: control)) != nil else {
                throw error
            }
            worker.log("sync.item_failed pair=\(worker.pair.id) path=\(path) reason=\(describeSyncError(error))")
            failures.append((path, describeSyncError(error)))
        }
    }

    private func reconcile(_ path: String, local: LocalEntry?, remote: RemoteEntry?, synced: SyncedItem?) async throws {
        if local?.isDirectory == true || remote?.isDirectory == true || (local == nil && remote == nil && synced?.isDirectory == true) {
            return try await reconcileFolder(path, local: local, remote: remote, synced: synced)
        }

        switch rules.action(local: local, remote: remote, synced: synced) {
        case .none:
            break

        case .forget:
            try remember(nil, path)

        case .adopt:
            guard let local, let remote else { return }
            try remember(SyncedItem(isDirectory: false, size: local.size, localModificationTime: local.modificationTime,
                                    remoteModificationTime: remote.modificationTime), path)

        case .pull:
            guard let remote else { return }
            let file = try worker.download(remote, spec: spec, url: url)
            defer { unlink(file) }
            try remember(try worker.install(file, from: remote, replacing: local, keepingReplaced: false), path)
            log("pull", path)

        case .push:
            guard let local else { return }
            try await push(local, replacing: remote)

        case .resolve(let keepLocal):
            guard let local, let remote else { return }
            try await resolve(local: local, remote: remote, keepLocal: keepLocal)

        case .deleteLocal:
            guard let local else { return }
            try worker.deleteLocalFile(local)
            try remember(nil, path)
            log("delete_local", path)

        case .deleteRemote:
            guard let remote else { return }
            try await worker.deleteRemoteFile(remote, connection: control)
            try remember(nil, path)
            log("delete_remote", path)
        }
    }

    private func push(_ entry: LocalEntry, replacing remote: RemoteEntry?) async throws {
        try await createRemoteParents(of: entry.relativePath)
        let item = try await worker.upload(entry, replacing: remote, remoteIsKnown: rules.remoteIsKnown, control: control, spec: spec, url: url)
        try remember(item, entry.relativePath)
        log("push", entry.relativePath)
    }

    /// Both sides have a version: nothing is lost, the one that is not kept becomes a conflict copy.
    private func resolve(local: LocalEntry, remote: RemoteEntry, keepLocal: Bool) async throws {
        let file: String
        do {
            file = try worker.download(remote, spec: spec, url: url)
        } catch let failure as ItemFailure where failure.serverCode == ServerErrorCode.permissionDenied && rules.mode == .clientToServer {
            // Files that the account may not read cannot be kept.
            return try await push(local, replacing: remote)
        }
        defer { unlink(file) }

        if local.size == remote.size, worker.hasSameContent(file, as: local), worker.localState(local.relativePath) == .present(local) {
            try remember(SyncedItem(isDirectory: false, size: local.size, localModificationTime: local.modificationTime,
                                    remoteModificationTime: remote.modificationTime), local.relativePath)
        } else if keepLocal {
            try worker.keepAsConflictCopy(file, of: local.relativePath)
            // The other version is now safe here: known as such, it is not copied again if the upload fails.
            try remember(SyncedItem(isDirectory: false, size: remote.size, localModificationTime: 0,
                                    remoteModificationTime: remote.modificationTime), local.relativePath)
            try await push(local, replacing: remote)
        } else {
            try remember(try worker.install(file, from: remote, replacing: local, keepingReplaced: true), local.relativePath)
        }
    }

    private func reconcileFolder(_ path: String, local: LocalEntry?, remote: RemoteEntry?, synced: SyncedItem?) async throws {
        switch (local, remote) {
        case (nil, nil):
            try remember(nil, path)

        case let (local?, remote?):
            guard local.isDirectory && remote.isDirectory else {
                throw ItemFailure("is a folder on one side and a file on the other")
            }
            knownRemoteFolders.insert(path)
            if synced != .directory { try remember(.directory, path) }

        case (_?, nil):
            if !rules.remoteIsKnown {
                if synced == nil { try await createRemoteFolder(path) }
            } else if synced != nil && rules.mode != .clientToServer {
                foldersToDeleteLocally.append(path)
            } else if rules.mode != .serverToClient {
                try await createRemoteFolder(path)
            }

        case (nil, _?):
            knownRemoteFolders.insert(path)
            if synced != nil && rules.mode != .serverToClient {
                if rules.mayDeleteRemote { foldersToDeleteRemotely.append(path) }
            } else if rules.mode != .clientToServer {
                try worker.createLocalDirectory(path)
                try remember(.directory, path)
            }
        }
    }

    private func createRemoteFolder(_ path: String) async throws {
        try await createRemoteParents(of: path)
        try await worker.createRemoteDirectory(path, connection: control)
        knownRemoteFolders.insert(path)
        try remember(.directory, path)
    }

    /// A parent may have been deleted on the server while something new was added inside here.
    private func createRemoteParents(of path: String) async throws {
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty, !knownRemoteFolders.contains(parent) else { return }
        try await createRemoteParents(of: parent)
        try await worker.createRemoteDirectory(parent, connection: control)
        knownRemoteFolders.insert(parent)
    }

    /// On most Macs, two such names designate the same file.
    private func namesOnlyDifferingByCase<Names: Sequence>(_ names: Names) -> [String] where Names.Element == String {
        let values = try? URL(fileURLWithPath: worker.pair.localPath).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        guard values?.volumeSupportsCaseSensitiveNames != true else { return [] }
        return syncPathsOnlyDifferingByCase(names)
    }

    private func remember(_ item: SyncedItem?, _ path: String) throws {
        try worker.store.setSynced(item, pairID: worker.pair.id, relativePath: path)
    }

    private func log(_ event: String, _ path: String) {
        worker.log("sync.\(event) pair=\(worker.pair.id) path=\(path)")
    }
}
