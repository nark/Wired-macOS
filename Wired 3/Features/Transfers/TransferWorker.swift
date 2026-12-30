//
//  TransferWorker.swift
//  Wired-macOS
//
//  Transfer execution (data path) and server-queue handling.
//  Inspired by WCTransfers.m behavior.
//

import SwiftUI
import WiredSwift

actor TransferWorker {
    private static let transferIOTimeout: TimeInterval = 120.0

    // All access to transfer goes through MainActor.run — safe across actor boundaries.
    nonisolated(unsafe) private let transfer: Transfer
    private let spec: P7Spec
    private let downloadRoot: String

    private let cipher: P7Socket.CipherType
    private let compression: P7Socket.Compression
    private let checksum: P7Socket.Checksum

    // Reads and writes block: running them on the shared threads of Swift concurrency would
    // freeze the rest of the app as soon as a few transfers wait for the network.
    private let executorQueue = DispatchSerialQueue(label: "fr.read-write.Wired3.transfer")
    nonisolated var unownedExecutor: UnownedSerialExecutor { executorQueue.asUnownedSerialExecutor() }

    /// The connection was lost: the transfer can be resumed where it stopped.
    private struct ConnectionLost: LocalizedError {
        let reason: String
        /// Said in place of it when a linked server is away.
        var sentence: String?
        var errorDescription: String? { sentence ?? "Connection lost (\(reason))" }
    }

    private static let retryDelays: [Duration] = [.seconds(1), .seconds(3), .seconds(10), .seconds(30)]
    private var hasConnected = false
    /// All bytes of the current file were sent, but the server has not confirmed yet.
    private var awaitsConfirmation = false
    /// Progress before the current file, so that resuming it does not count bytes twice.
    private var completedBytes: Int64 = 0

    init(
        transfer: Transfer,
        spec: P7Spec,
        downloadRoot: String,
        cipher: P7Socket.CipherType,
        compression: P7Socket.Compression,
        checksum: P7Socket.Checksum
    ) {
        self.transfer = transfer
        self.spec = spec
        self.downloadRoot = downloadRoot
        self.cipher = cipher
        self.compression = compression
        self.checksum = checksum
    }

    private func mutate(_ body: @MainActor (Transfer) -> Void) async {
        await MainActor.run { body(self.transfer) }
    }

    private func readState() async -> TransferState {
        await MainActor.run { self.transfer.state }
    }

    private enum Termination: Error {
        case paused
        case stopped
        case removing
    }

    private func terminationReason() async -> Termination? {
        await MainActor.run {
            switch self.transfer.state {
            case .pausing, .paused:
                return .paused
            case .stopping, .stopped, .disconnecting, .disconnected:
                return .stopped
            case .removing:
                return .removing
            default:
                return nil
            }
        }
    }

    private func isTerminating() async -> Bool {
        await terminationReason() != nil
    }

    /// Same as `isTerminating()`, without waiting for the thread of this transfer.
    nonisolated private func isTerminatingFromOutside() async -> Bool {
        await MainActor.run { !transfer.isWorking() }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? WiredError { return error.message }
        return (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }

    /// Runs the transfer of one file again when the connection is lost, as long as it progresses.
    private func resumingIfInterrupted(_ body: () async throws -> Void) async throws {
        completedBytes = transfer.isFolder ? await MainActor.run { transfer.actualTransferred } : 0
        awaitsConfirmation = false
        var attempt = 0
        var best: Int64 = -1

        while true {
            do {
                return try await body()
            } catch let lost as ConnectionLost {
                if let term = await terminationReason() { throw term }
                let progress = await MainActor.run { transfer.actualTransferred }
                if progress > best {
                    best = progress
                    attempt = 0
                }
                guard attempt < Self.retryDelays.count else { throw lost }

                NSLog("[WiredTransfer] %@, resuming", Self.describe(lost))
                await MainActor.run { self.transfer.transferConnection }?.disconnect()
                await mutate {
                    $0.advance(to: .waiting)
                    $0.speed = 0
                }
                let end = ContinuousClock.now + Self.retryDelays[attempt]
                attempt += 1
                while ContinuousClock.now < end {
                    if let term = await terminationReason() { throw term }
                    try await Task.sleep(for: .milliseconds(200))
                }
            }
        }
    }

    /// Opens the connection of the current file.
    private func open(_ connection: TransferConnection, url: Url) throws {
        // A transfer goes to the server the main connection accepted, and to no other.
        connection.serverTrustHandler = ServerTrustStore.knownServerHandler(host: url.hostname, port: url.port)
        connection.postQuantumTrustHandler = ServerTrustStore.postQuantumKnownServerHandler(host: url.hostname, port: url.port)
        do {
            try connection.connect(withUrl: url, cipher: cipher, compression: compression, checksum: checksum)
            hasConnected = true
        } catch {
            // Something that worked before: more likely the network than the settings.
            guard hasConnected, !(error is WiredError) else { throw error }
            throw ConnectionLost(reason: "\(error)")
        }
    }

    private func resetProgress(resumedAt offset: Int64) async {
        let completed = completedBytes
        await mutate {
            $0.dataTransferred = completed + offset
            $0.rsrcTransferred = 0
            $0.actualTransferred = completed + offset
        }
    }

    private func finalState(for term: Termination) -> TransferState {
        switch term {
        case .paused:   return .paused
        case .stopped:  return .stopped
        case .removing: return .removing
        }
    }

    // MARK: - Entry

    func run() async {
        await mutate { $0.error = "" }

        // Pausing or stopping must also end a read or a write in progress.
        let watcher = Task.detached { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await self.isTerminatingFromOutside() {
                    await MainActor.run { self.transfer.transferConnection }?.disconnect()
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { watcher.cancel() }

        do {
            // A persisted transfer may have lost its live connection; without it we cannot resume.
            // Do not treat this as "finished".
            guard transfer.connection != nil else {
                await mutate {
                    $0.error = "No active connection for transfer (please reconnect to the server)"
                    $0.state = .disconnected
                }
                return
            }

            if transfer.isFolder {
                switch transfer.type {
                case .download:
                    // Snapshot the root folder label now — runDownloadFolder overwrites transfer.file.
                    let folderLabel = await MainActor.run { self.transfer.file?.label ?? .none }
                    let localRoot   = await MainActor.run { self.transfer.localPath ?? "" }
                    try await runDownloadFolder()
                    if !localRoot.isEmpty {
                        applyFinderLabel(folderLabel, toPath: localRoot)
                    }
                case .upload:
                    try await runUploadFolder()
                }
            } else {
                switch transfer.type {
                case .download:
                    try await resumingIfInterrupted {
                        try await runDownloadSingle(remotePath: transfer.remotePath!, localPath: transfer.localPath!, expectedSize: transfer.size)
                    }
                    await mutate { $0.transferredFiles = 1 }
                case .upload:
                    try await resumingIfInterrupted {
                        try await runUploadSingle(localPath: transfer.localPath!, remotePath: transfer.remotePath!)
                    }
                    await mutate { $0.transferredFiles = 1 }
                }
            }

            if let term = await terminationReason() {
                await finish(finalState(for: term))
                return
            }

            await finish(.finished)

        } catch let term as Termination {
            // User-driven termination (pause/stop/remove) should not be treated as an error.
            await finish(finalState(for: term))

        } catch {
            // If we got an error while user asked to pause/stop, keep that intent.
            if await isTerminating() {
                await finish(nil)
            } else {
                await mutate { $0.error = Self.describe(error) }
                await finish(.stopped)
            }
        }
    }

    // MARK: - Folder download

    private struct ListedEntry {
        let path: String
        let type: FileType
        let dataSize: UInt64
        let rsrcSize: UInt64
        let label: FileLabelValue
    }

    private func runDownloadFolder() async throws {
        guard let control = transfer.connection else {
            throw WiredError(withTitle: "Download Error", message: "Missing control connection")
        }
        guard let remoteRoot = transfer.remotePath else {
            throw WiredError(withTitle: "Download Error", message: "Missing remote path")
        }
        guard let localRoot = transfer.localPath else {
            throw WiredError(withTitle: "Download Error", message: "Missing local path")
        }

        await mutate { $0.advance(to: .listing) }
        await mutate { $0.totalFiles = 0 }
        await mutate { $0.transferredFiles = 0 }
        await mutate { $0.createdDirectories = 0 }
        await mutate { $0.size = 0 }
        await mutate { $0.actualTransferred = 0 }
        await mutate { $0.dataTransferred = 0 }
        await mutate { $0.rsrcTransferred = 0 }

        // Ensure local root exists
        try FileManager.default.createDirectory(atPath: localRoot, withIntermediateDirectories: true, attributes: nil)

        let entries: [ListedEntry]
        do {
            entries = try await listRemoteDirectoryRecursive(path: remoteRoot, connection: control)
        } catch AsyncConnectionError.serverError(let message) {
            let origin = await MainActor.run { transfer.origin }
            guard let origin, let sentence = LinkedFileError.sentence(for: message, from: origin, isDownload: true) else {
                throw AsyncConnectionError.serverError(message)
            }
            throw WiredError(withTitle: origin, message: sentence)
        }

        // Build local dirs and file list
        var directories: Set<String> = []
        var files: [(remote: String, local: String, size: Int64, label: FileLabelValue)] = []

        for e in entries {
            if e.path == remoteRoot { continue }
            // The listing comes from the server: an entry that would land outside the
            // folder being downloaded stops the transfer instead of being written.
            guard let rel = DownloadPath.relative(full: e.path, root: remoteRoot) else {
                throw WiredError(withTitle: "Download Error",
                                 message: "The server listed a file outside the downloaded folder: \(e.path)")
            }
            let localPath = (localRoot as NSString).appendingPathComponent(rel)

            switch e.type {
            case .directory, .uploads, .dropbox, .sync:
                directories.insert(localPath)
            case .file:
                let s = clampedByteCount(e.dataSize, e.rsrcSize)
                files.append((remote: e.path, local: localPath, size: s, label: e.label))
            }
        }

        await mutate { $0.totalFiles = files.count }
        await mutate { $0.size = files.reduce(0) { $0 + $1.size } }

        // Create directories
        await mutate { $0.advance(to: .creatingDirectories) }
        for dir in directories.sorted() {
            if let term = await terminationReason() { throw term }
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: nil)
            await mutate { $0.createdDirectories += 1 }
        }

        // Download files sequentially
        for f in files {
            if let term = await terminationReason() { throw term }

            // Update current file (carry the label so runDownloadSingle can apply it).
            var fileItem = FileItem((f.remote as NSString).lastPathComponent, path: f.remote)
            fileItem.label = f.label
            transfer.file = fileItem
            await mutate { $0.currentLocalFilePath = f.local }

            try await resumingIfInterrupted {
                try await runDownloadSingle(remotePath: f.remote, localPath: f.local, expectedSize: f.size)
            }

            await mutate { $0.transferredFiles += 1 }
        }
    }

    // MARK: - Folder upload

    private func runUploadFolder() async throws {
        guard let control = transfer.connection else {
            throw WiredError(withTitle: "Upload Error", message: "Missing control connection")
        }
        guard let localRoot = transfer.localPath else {
            throw WiredError(withTitle: "Upload Error", message: "Missing local path")
        }
        guard transfer.remotePath != nil else {
            throw WiredError(withTitle: "Upload Error", message: "Missing remote path")
        }

        // Read the root folder Finder label upfront.
        let rootFinderLabel = readFinderLabel(atPath: localRoot)

        await mutate { $0.advance(to: .listing) }
        await mutate { $0.totalFiles = 0 }
        await mutate { $0.transferredFiles = 0 }
        await mutate { $0.createdDirectories = 0 }
        await mutate { $0.size = 0 }
        await mutate { $0.actualTransferred = 0 }
        await mutate { $0.dataTransferred = 0 }
        await mutate { $0.rsrcTransferred = 0 }

        // Enumerate local folder
        let enumeration = try enumerateLocalFolder(atPath: localRoot)
        await mutate { $0.totalFiles = enumeration.files.count }
        await mutate { $0.size = enumeration.files.reduce(0) { $0 + $1.size } }

        // Create remote directories (including the folder itself)
        await mutate { $0.advance(to: .creatingDirectories) }
        for dirRemotePath in enumeration.directories {
            if let term = await terminationReason() { throw term }
            try await uploadDirectory(remotePath: dirRemotePath, connection: control)
            await mutate { $0.createdDirectories += 1 }
        }

        // Upload files sequentially
        for file in enumeration.files {
            if let term = await terminationReason() { throw term }

            transfer.file = FileItem((file.remote as NSString).lastPathComponent, path: file.remote)
            await mutate { $0.currentLocalFilePath = file.local }

            do {
                try await resumingIfInterrupted {
                    try await runUploadSingle(localPath: file.local, remotePath: file.remote)
                }
            } catch let term as Termination {
                throw term
            } catch {
                throw WiredError(withTitle: "Upload Error", message: "Failed file '\(file.local)': \(Self.describe(error))")
            }

            await mutate { $0.transferredFiles += 1 }
        }

        // Mirror the root folder Finder color label to the server (best-effort).
        if rootFinderLabel != .none, let remoteRoot = transfer.remotePath {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await setLabelOnServer(remotePath: remoteRoot, label: rootFinderLabel)
        }

        // Clear current local file
        await mutate { $0.currentLocalFilePath = nil }
    }

    private struct LocalEnumeration {
        var directories: [String] = [] // remote paths
        var files: [(local: String, remote: String, size: Int64)] = []
    }

    private func enumerateLocalFolder(atPath localRoot: String) throws -> LocalEnumeration {
        guard let remoteRoot = transfer.remotePath else { return LocalEnumeration() }

        // remoteRoot already includes the folder name (destination/<name>)
        var result = LocalEnumeration()
        // Ensure remote root dir is created first
        result.directories.append(remoteRoot)

        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: localRoot)

        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return result
        }

        for case let url as URL in enumerator {
            let relPath = url.path.replacingOccurrences(of: rootURL.path, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if relPath.isEmpty { continue }

            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isDirectory == true {
                let remoteDir = (remoteRoot as NSString).appendingPathComponent(relPath)
                result.directories.append(remoteDir)
            } else {
                let remoteFile = (remoteRoot as NSString).appendingPathComponent(relPath)
                var size: Int64 = 0
                if let fs = values.fileSize {
                    size = Int64(fs)
                } else {
                    let attrsSize = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                    size = attrsSize ?? 0
                }
                result.files.append((local: url.path, remote: remoteFile, size: size))
            }
        }

        // Sort for deterministic behavior (WCTransfers has consistent ordering)
        result.directories = Array(Set(result.directories)).sorted()
        result.files = result.files.sorted { $0.remote < $1.remote }

        return result
    }

    // MARK: - Single file download

    private func runDownloadSingle(remotePath: String, localPath: String, expectedSize: Int64) async throws {
        func dragLog(_ message: String) {
            NSLog("[WiredTransfer] %@", message)
        }

        // Prepare a dedicated transfer connection
        let tconn = await ensureTransferConnection()
        tconn.interactive = false

        guard let url = transfer.connection?.url else {
            throw WiredError(withTitle: "Download Error", message: "Missing connection URL")
        }

        // Connect
        try open(tconn, url: url)

        transfer.speedCalculator.add(bytes: 0, time: 0)
        await mutate { $0.speed = 0 }

        // If destination is already a ".WiredTransfer" placeholder, write directly into it.
        let writesToProvidedPlaceholder = ((localPath as NSString).pathExtension.caseInsensitiveCompare(Wired.transfersFileExtension) == .orderedSame)
        let finalPath = writesToProvidedPlaceholder ? (localPath as NSString).deletingPathExtension : localPath

        // Resume support (.WiredTransfer): compute offsets from the temp file(s)
        let tmpPath = temporaryDownloadDestination(forDestination: localPath)
        let rsrcPath = FileManager.resourceForkPath(forPath: tmpPath)

        // What was received of a larger version is of no use for this one.
        if expectedSize > 0, fileSize(atPath: tmpPath) > expectedSize {
            try FileManager.default.removeItem(atPath: tmpPath)
        }

        let dataOffset: Int64 = fileSize(atPath: tmpPath)
        let rsrcOffset: Int64 = fileSize(atPath: rsrcPath)
        await resetProgress(resumedAt: dataOffset + rsrcOffset)

        // Send download request
        await mutate { $0.advance(to: .waiting) }
        if !tconn.send(message: downloadFileMessage(remotePath: remotePath, dataOffset: UInt64(clamping: dataOffset), rsrcOffset: UInt64(clamping: rsrcOffset))) {
            throw ConnectionLost(reason: "cannot send download request")
        }

        let runMessage = try await waitForMessage(on: tconn, untilReceivingMessageName: "wired.transfer.download")

        // Now we're effectively running.
        await mutate { $0.advance(to: .running) }

        var data = true
        let announcedDataLength: UInt64 = runMessage.uint64(forField: "wired.transfer.data") ?? 0
        let announcedRsrcLength: UInt64 = runMessage.uint64(forField: "wired.transfer.rsrc") ?? 0
        var dataLength: UInt64 = announcedDataLength
        var rsrcLength: UInt64 = announcedRsrcLength

        // Completing a file with the end of another version would produce a corrupted one.
        let totalSize = dataOffset + Int64(clamping: announcedDataLength)
        if dataOffset > 0, (PartialDownload.size(atPath: tmpPath) ?? (expectedSize > 0 ? expectedSize : totalSize)) != totalSize {
            tconn.disconnect()
            try FileManager.default.removeItem(atPath: tmpPath)
            try await runDownloadSingle(remotePath: remotePath, localPath: localPath, expectedSize: totalSize)
            return
        }
        if !transfer.isFolder {
            await mutate { $0.size = totalSize + Int64(clamping: announcedRsrcLength) }
        }

        // Make sure parent dir exists
        try FileManager.default.createDirectory(atPath: (tmpPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: nil)

        var time = TransfersTimeInterval()
        var speedTime = TransfersTimeInterval()
        var speedBytes = 0
        var lastUIUpdate = TransfersTimeInterval()
        let uiUpdateInterval = 0.15

        var pendingDataDelta: Int64 = 0
        var pendingRsrcDelta: Int64 = 0
        var pendingActualDelta: Int64 = 0
        var pendingSpeed: Double?

        func flushProgress(force: Bool = false) async {
            let now = TransfersTimeInterval()
            let hasPending = pendingDataDelta != 0 || pendingRsrcDelta != 0 || pendingActualDelta != 0 || pendingSpeed != nil
            guard hasPending else { return }
            if !force && now - lastUIUpdate < uiUpdateInterval && pendingSpeed == nil {
                return
            }

            let dataDelta = pendingDataDelta
            let rsrcDelta = pendingRsrcDelta
            let actualDelta = pendingActualDelta
            let speed = pendingSpeed

            pendingDataDelta = 0
            pendingRsrcDelta = 0
            pendingActualDelta = 0
            pendingSpeed = nil
            lastUIUpdate = now

            await mutate { t in
                t.dataTransferred += dataDelta
                t.rsrcTransferred += rsrcDelta
                t.actualTransferred += actualDelta
                if let speed {
                    t.speed = speed
                }
                let total = max(t.size, 1)
                t.percent = min(100.0, Double(t.actualTransferred) / Double(total) * 100.0)
            }
        }

        func openHandleForAppend(atPath path: String) throws -> FileHandle {
            let fm = FileManager.default
            if !fm.fileExists(atPath: path) {
                fm.createFile(atPath: path, contents: nil, attributes: nil)
            }
            guard let handle = FileHandle(forWritingAtPath: path) else {
                throw WiredError(withTitle: "Download Error", message: "Cannot open destination file")
            }
            try handle.seekToEnd()
            return handle
        }

        var dataHandle: FileHandle?
        var rsrcHandle: FileHandle?
        defer {
            try? dataHandle?.close()
            try? rsrcHandle?.close()
        }

        while !(await isTerminating()) {
            if data && dataLength == 0 { data = false }
            if !data && rsrcLength == 0 { break }

            var oob: Data
            do {
                oob = try tconn.socket.readOOB(timeout: Self.transferIOTimeout)
            } catch {
                throw ConnectionLost(reason: "\(error)")
            }
            // Some servers send more than announced when the file grows meanwhile.
            oob = oob.prefix(Int(clamping: data ? dataLength : rsrcLength))

            // Append data to appropriate fork
            if data {
                if dataHandle == nil {
                    dataHandle = try openHandleForAppend(atPath: tmpPath)
                    PartialDownload.setSize(totalSize, atPath: tmpPath)
                }
                try dataHandle?.write(contentsOf: oob)
            } else {
                if rsrcHandle == nil {
                    rsrcHandle = try openHandleForAppend(atPath: rsrcPath)
                }
                try rsrcHandle?.write(contentsOf: oob)
            }

            // Update counters
            if data {
                pendingDataDelta += Int64(oob.count)
                dataLength = (dataLength > UInt64(oob.count)) ? (dataLength - UInt64(oob.count)) : 0
            } else {
                pendingRsrcDelta += Int64(oob.count)
                rsrcLength = (rsrcLength > UInt64(oob.count)) ? (rsrcLength - UInt64(oob.count)) : 0
            }

            pendingActualDelta += Int64(oob.count)
            speedBytes += oob.count

            time = TransfersTimeInterval()
            if time - speedTime > 0.33 {
                transfer.speedCalculator.add(bytes: speedBytes, time: (time - speedTime))
                pendingSpeed = transfer.speedCalculator.speed()
                speedBytes = 0
                speedTime = time
            }

            await flushProgress()
        }

        // Final speed update
        time = TransfersTimeInterval()
        transfer.speedCalculator.add(bytes: speedBytes, time: max(0.001, (time - speedTime)))
        pendingSpeed = transfer.speedCalculator.speed()
        await flushProgress(force: true)

        // Disconnect transfer connection for this file
        tconn.disconnect()

        if let term = await terminationReason() { throw term }

        try dataHandle?.synchronize()
        if dataHandle != nil, fileSize(atPath: tmpPath) != totalSize {
            throw WiredError(withTitle: "Download Error", message: "The downloaded file is incomplete")
        }
        PartialDownload.forget(atPath: tmpPath)

        // Move temp into final destination
        // Remove existing file if any
        let fm = FileManager.default
        let tmpURL = URL(fileURLWithPath: tmpPath)
        let finalURL = URL(fileURLWithPath: finalPath)
        let scopeCandidates: [URL] = [
            tmpURL,
            finalURL,
            tmpURL.deletingLastPathComponent(),
            finalURL.deletingLastPathComponent()
        ]
        var startedScopes: [URL] = []
        for url in scopeCandidates {
            if startedScopes.contains(where: { $0.path == url.path }) {
                continue
            }
            if url.startAccessingSecurityScopedResource() {
                startedScopes.append(url)
                dragLog("scope start ok path=\(url.path)")
            } else {
                dragLog("scope start no-access path=\(url.path)")
            }
        }
        defer {
            for url in startedScopes {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // Zero-byte files produce no OOB payload, so the temp file may never be created.
        // Ensure a tangible source exists before moving it into place.
        if !fm.fileExists(atPath: tmpPath),
           announcedDataLength == 0,
           announcedRsrcLength == 0 {
            _ = fm.createFile(atPath: tmpPath, contents: Data(), attributes: nil)
        }

        DownloadQuarantine.mark(path: tmpPath)

        if fm.fileExists(atPath: finalPath) {
            try? fm.removeItem(atPath: finalPath)
        }

        do {
            if tmpPath != finalPath {
                dragLog("rename tmp->final tmp=\(tmpPath) final=\(finalPath)")
                try fm.moveItem(atPath: tmpPath, toPath: finalPath)
                dragLog("rename success final=\(finalPath)")
            } else if (tmpPath as NSString).pathExtension.caseInsensitiveCompare(Wired.transfersFileExtension) == .orderedSame {
                let inferredFinal = (tmpPath as NSString).deletingPathExtension
                if inferredFinal != tmpPath {
                    dragLog("fallback rename tmp->inferred tmp=\(tmpPath) final=\(inferredFinal)")
                    try fm.moveItem(atPath: tmpPath, toPath: inferredFinal)
                    dragLog("fallback rename success final=\(inferredFinal)")
                }
            }
        } catch {
            let ns = error as NSError
            dragLog(
                "rename failed domain=\(ns.domain) code=\(ns.code) " +
                "tmpExists=\(fm.fileExists(atPath: tmpPath)) " +
                "finalExists=\(fm.fileExists(atPath: finalPath)) " +
                "tmpParent=\((tmpPath as NSString).deletingLastPathComponent) " +
                "finalParent=\((finalPath as NSString).deletingLastPathComponent) " +
                "desc=\(ns.localizedDescription)"
            )
            throw error
        }

        // Apply the remote Wired label as a Finder color label on the downloaded file.
        let fileLabel = await MainActor.run { self.transfer.file?.label ?? .none }
        NSLog("[WiredTransfer] download done file=%@ wiredLabel=%d (%@)", finalPath, fileLabel.rawValue, fileLabel.title)
        applyFinderLabel(fileLabel, toPath: finalPath)
    }

    // MARK: - Single file upload

    private func runUploadSingle(localPath: String, remotePath: String) async throws {
        // The file may have changed since the transfer was created or paused.
        let original = try fileVersion(atPath: localPath)
        let expectedSize = original.size
        if !transfer.isFolder {
            await mutate { $0.size = expectedSize }
        }

        // Read the local Finder color label upfront (before any I/O changes access).
        let localFinderLabel = readFinderLabel(atPath: localPath)

        let tconn = await ensureTransferConnection()
        tconn.interactive = false

        guard let url = transfer.connection?.url else {
            throw WiredError(withTitle: "Upload Error", message: "Missing connection URL")
        }

        try open(tconn, url: url)

        transfer.speedCalculator.add(bytes: 0, time: 0)
        await mutate { $0.speed = 0 }

        await mutate { $0.advance(to: .waiting) }

        // Send upload_file
        if !tconn.send(message: uploadFileMessage(
            remotePath: remotePath,
            totalSize: UInt64(max(expectedSize, 0)),
            localPath: localPath
        )) {
            throw ConnectionLost(reason: "cannot send upload request")
        }

        let ready: P7Message
        do {
            ready = try await waitForMessage(on: tconn, untilReceivingMessageName: "wired.transfer.upload_ready")
        } catch let error as WiredError where Self.isFileExistsError(error) {
            // Everything had been sent and only the confirmation was lost.
            if awaitsConfirmation { return }
            throw WiredError(withTitle: "Upload Error", message: "Remote file already exists: \(remotePath)")
        }
        awaitsConfirmation = false

        await mutate { $0.advance(to: .running) }

        let dataOffset = ready.uint64(forField: "wired.transfer.data_offset") ?? 0

        await resetProgress(resumedAt: Int64(clamping: dataOffset))

        var remaining = UInt64(max(expectedSize, 0))
        remaining = (remaining > dataOffset) ? (remaining - dataOffset) : 0

        // Now send upload (metadata)
        if !tconn.send(message: uploadMessage(remotePath: remotePath, dataLength: remaining, localPath: localPath)) {
            throw ConnectionLost(reason: "cannot send upload")
        }

        let fileURL = URL(fileURLWithPath: localPath)
        let fileHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? fileHandle.close() }

        try fileHandle.seek(toOffset: dataOffset)

        var time = TransfersTimeInterval()
        var speedTime = TransfersTimeInterval()
        var speedBytes = 0
        var lastUIUpdate = TransfersTimeInterval()
        let uiUpdateInterval = 0.15

        var pendingDataDelta: Int64 = 0
        var pendingActualDelta: Int64 = 0
        var pendingSpeed: Double?

        func flushProgress(force: Bool = false) async {
            let now = TransfersTimeInterval()
            let hasPending = pendingDataDelta != 0 || pendingActualDelta != 0 || pendingSpeed != nil
            guard hasPending else { return }
            if !force && now - lastUIUpdate < uiUpdateInterval && pendingSpeed == nil {
                return
            }

            let dataDelta = pendingDataDelta
            let actualDelta = pendingActualDelta
            let speed = pendingSpeed

            pendingDataDelta = 0
            pendingActualDelta = 0
            pendingSpeed = nil
            lastUIUpdate = now

            await mutate { t in
                t.dataTransferred += dataDelta
                t.actualTransferred += actualDelta
                if let speed {
                    t.speed = speed
                }
                let total = max(t.size, 1)
                t.percent = min(100.0, Double(t.actualTransferred) / Double(total) * 100.0)
            }
        }

        // Small blocks on a slow link, large ones on a fast link.
        var blockSizer = TransferBlockSizer()

        while !(await isTerminating()) {
            if remaining == 0 { break }

            let chunk = try fileHandle.read(upToCount: blockSizer.size) ?? Data()
            if chunk.isEmpty {
                if remaining > 0 {
                    throw WiredError(withTitle: "Upload Error", message: "Unexpected EOF for '\(localPath)' (\(remaining) bytes remaining)")
                }
                break
            }

            let sendBytes = min(UInt64(chunk.count), remaining)
            let toSend = (sendBytes == UInt64(chunk.count)) ? chunk : chunk.prefix(Int(sendBytes))

            // The server completes the file with the last bytes: do not send them if what was sent
            // before may come from another version.
            if sendBytes == remaining, try fileVersion(atPath: localPath) != original {
                throw WiredError(withTitle: "Upload Error", message: "'\(localPath)' changed while it was being sent")
            }

            do {
                try tconn.socket.writeOOB(data: Data(toSend), timeout: Self.transferIOTimeout)
            } catch {
                throw ConnectionLost(reason: "\(error)")
            }
            blockSizer.sent(Int(sendBytes))

            remaining -= sendBytes

            pendingDataDelta += Int64(sendBytes)
            pendingActualDelta += Int64(sendBytes)
            speedBytes += Int(sendBytes)

            time = TransfersTimeInterval()
            if time - speedTime > 0.33 {
                transfer.speedCalculator.add(bytes: speedBytes, time: (time - speedTime))
                pendingSpeed = transfer.speedCalculator.speed()
                speedBytes = 0
                speedTime = time
            }

            await flushProgress()
        }

        time = TransfersTimeInterval()
        transfer.speedCalculator.add(bytes: speedBytes, time: max(0.001, (time - speedTime)))
        pendingSpeed = transfer.speedCalculator.speed()
        await flushProgress(force: true)

        if let term = await terminationReason() { throw term }

        // The server only answers once the file is complete on its disk, or reports an error.
        // When it limits uploads, it may still have some to read: nothing leaves this Mac any more.
        await mutate { $0.speed = 0 }
        awaitsConfirmation = true
        guard tconn.send(message: P7Message(withName: "wired.send_ping", spec: spec)) else {
            throw ConnectionLost(reason: "upload not confirmed")
        }
        _ = try await waitForMessage(on: tconn, untilReceivingMessageName: "wired.ping")
        awaitsConfirmation = false

        tconn.disconnect()

        // Mirror the local Finder color label to the server (best-effort).
        // Wait briefly so the server can finalize the uploaded file before we set metadata.
        if localFinderLabel != .none {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await setLabelOnServer(remotePath: remotePath, label: localFinderLabel)
        }
    }

    private static func isFileExistsError(_ error: WiredError) -> Bool {
        let lowered = error.message.lowercased()
        return lowered.contains("file_exists") || lowered.contains("already exists")
    }

    private struct FileVersion: Equatable {
        let size: Int64
        let modificationDate: Date?
    }

    private func fileVersion(atPath path: String) throws -> FileVersion {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return FileVersion(size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                           modificationDate: attributes[.modificationDate] as? Date)
    }

    // MARK: - Protocol helpers (queue, ping, errors)

    private func waitForMessage(on connection: TransferConnection, untilReceivingMessageName messageName: String) async throws -> P7Message {
        while transfer.isWorking() || transfer.isTerminating() {
            let message: P7Message
            do {
                message = try connection.readMessage()
            } catch {
                if let term = await terminationReason() { throw term }
                throw ConnectionLost(reason: "\(error)")
            }

            if message.name == messageName {
                return message
            }

            if message.name == "wired.transfer.queue" {
                let position = Int(message.uint32(forField: "wired.transfer.queue_position") ?? 0)
                // At zero, the place is ours and the transfer is about to start.
                await mutate { $0.advance(to: position > 0 ? .queued : .waiting, queuePosition: position) }
                continue
            }

            if message.name == "wired.send_ping" || message.name == "wired.transfer.send_ping" {
                // Spec uses wired.send_ping; keep wired.transfer.send_ping for compatibility.
                // Reply with wired.ping while preserving the transaction id.
                let reply = P7Message(withName: "wired.ping", spec: spec)
                if let t = message.uint32(forField: "wired.transaction") {
                    reply.addParameter(field: "wired.transaction", value: t)
                }
                _ = connection.send(message: reply)
                continue
            }

            if message.name == "wired.error" {
                if let origin = await MainActor.run(body: { transfer.origin }),
                   let sentence = LinkedFileError.sentence(for: message, from: origin, isDownload: true) {
                    // It may be back in a moment.
                    if LinkedFileError.isAway(message) { throw ConnectionLost(reason: "linked server away", sentence: sentence) }
                    throw WiredError(withTitle: origin, message: sentence)
                }
                let wiredError = WiredError(message: message)
                let errorName = connection.spec.error(forMessage: message)?.name ?? "wired.error"
                let errorMessage = wiredError.message.trimmingCharacters(in: .whitespacesAndNewlines)
                throw WiredError(withTitle: "Transfer Error",
                                 message: errorMessage.isEmpty ? errorName : "\(errorMessage) (\(errorName))")
            }
        }

        if let term = await terminationReason() { throw term }
        throw ConnectionLost(reason: "transfer ended")
    }

    // MARK: - Remote directory listing (recursive)

    private func listRemoteDirectoryRecursive(path: String, connection: AsyncConnection) async throws -> [ListedEntry] {
        let message = P7Message(withName: "wired.file.list_directory", spec: spec)
        message.addParameter(field: "wired.file.path", value: path)
        message.addParameter(field: "wired.file.recursive", value: true)

        var results: [ListedEntry] = []

        for try await response in try connection.sendAndWaitMany(message) {
            guard response.name == "wired.file.file_list" else { continue }
            let filePath = response.string(forField: "wired.file.path") ?? ""
            let typeRaw = response.uint32(forField: "wired.file.type") ?? 0
            let type = FileType(rawValue: typeRaw) ?? .file
            let dataSize = response.uint64(forField: "wired.file.data_size") ?? 0
            let rsrcSize = response.uint64(forField: "wired.file.rsrc_size") ?? 0
            let labelRaw = response.uint32(forField: "wired.file.label") ?? 0
            let label = FileLabelValue(wiredValue: labelRaw)

            results.append(ListedEntry(path: filePath, type: type, dataSize: dataSize, rsrcSize: rsrcSize, label: label))
        }

        return results
    }

    private func uploadDirectory(remotePath: String, connection: AsyncConnection) async throws {
        let message = P7Message(withName: "wired.transfer.upload_directory", spec: spec)
        message.addParameter(field: "wired.file.path", value: remotePath)
        let response = try await connection.sendAsync(message)
        if response?.name == "wired.error" {
            throw WiredError(message: response!)
        }
    }

    // MARK: - Finder label / Wired label sync

    /// Apply a Wired label as a macOS Finder color label on the local file/folder at `path`.
    /// Uses `URLResourceKey.labelNumberKey` which is locale-independent (numeric 0–7).
    private func applyFinderLabel(_ label: FileLabelValue, toPath path: String) {
        guard label != .none else { return }
        let labelNumber = label.finderLabelNumber
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.labelNumber = labelNumber
        do {
            try url.setResourceValues(values)
            NSLog("[WiredTransfer] applied Finder label %d (%@) to %@", labelNumber, label.title, path)
        } catch {
            NSLog("[WiredTransfer] failed to apply Finder label to %@: %@", path, error.localizedDescription)
        }

        if FileManager.default.setFinderUserTag(labelNumber: labelNumber, atPath: path, tagName: label.title) {
            NSLog("[WiredTransfer] applied Finder user tag %d (%@) to %@", labelNumber, label.title, path)
        } else {
            NSLog("[WiredTransfer] failed to apply Finder user tag %d (%@) to %@", labelNumber, label.title, path)
        }
    }

    /// Read the macOS Finder color label from a local file/folder.
    ///
    /// Modern macOS stores color tags in the `com.apple.metadata:_kMDItemUserTags` xattr
    /// as a plist array of `"TagName\nColorIndex"` strings. The color index (1–7) uses
    /// the same numbering as the legacy `labelNumber` and is locale-independent.
    /// We also check `labelNumberKey` as a fallback for files labelled by older tools.
    private nonisolated func readFinderLabel(atPath path: String) -> FileLabelValue {
        // 1) Try the legacy labelNumber (covers files tagged by our own download code).
        let url = URL(fileURLWithPath: path)
        if let values = try? url.resourceValues(forKeys: [.labelNumberKey]),
           let num = values.labelNumber, num != 0 {
            let result = FileLabelValue(finderLabelNumber: num)
            NSLog("[WiredTransfer] read Finder labelNumber %d (%@) from %@", num, result.title, path)
            return result
        }

        // 2) Read modern Finder color tags from _kMDItemUserTags xattr.
        let xattrName = "com.apple.metadata:_kMDItemUserTags"
        let size = getxattr(path, xattrName, nil, 0, 0, 0)
        guard size > 0 else {
            NSLog("[WiredTransfer] no Finder label found for %@", path)
            return .none
        }

        var data = Data(count: size)
        let bytesRead = data.withUnsafeMutableBytes { ptr in
            getxattr(path, xattrName, ptr.baseAddress, size, 0, 0)
        }
        guard bytesRead == size else {
            NSLog("[WiredTransfer] failed to read _kMDItemUserTags for %@", path)
            return .none
        }

        // Decode the binary plist → [String], each entry is "TagName\nColorIndex".
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let tags = plist as? [String] else {
            NSLog("[WiredTransfer] failed to decode _kMDItemUserTags plist for %@", path)
            return .none
        }

        // Pick the first tag that carries a non-zero color index.
        for tag in tags {
            let parts = tag.split(separator: "\n", maxSplits: 1)
            if parts.count == 2, let colorIndex = Int(parts[1]), colorIndex > 0 {
                let result = FileLabelValue(finderLabelNumber: colorIndex)
                NSLog("[WiredTransfer] read Finder tag '%@' colorIndex=%d (%@) from %@",
                      tag, colorIndex, result.title, path)
                return result
            }
        }

        NSLog("[WiredTransfer] _kMDItemUserTags present but no color index in %@: %@", path, tags.description)
        return .none
    }

    /// Send `wired.file.set_label` on the control connection for `remotePath`.
    /// Silently ignores errors (label sync is best-effort).
    private func setLabelOnServer(remotePath: String, label: FileLabelValue) async {
        guard label != .none else { return }
        guard let control = await MainActor.run(body: { self.transfer.connection }) else {
            NSLog("[WiredTransfer] set_label skipped: no control connection for %@", remotePath)
            return
        }
        let message = P7Message(withName: "wired.file.set_label", spec: spec)
        message.addParameter(field: "wired.file.path", value: remotePath)
        message.addParameter(field: "wired.file.label", value: label.rawValue)
        NSLog("[WiredTransfer] sending set_label=%d (%@) for %@", label.rawValue, label.title, remotePath)
        do {
            let response = try await control.sendAsync(message)
            if let response {
                NSLog("[WiredTransfer] set_label response: %@", response.name ?? "<unnamed>")
            } else {
                NSLog("[WiredTransfer] set_label: no response (nil)")
            }
        } catch {
            NSLog("[WiredTransfer] set_label failed: %@", error.localizedDescription)
        }
    }

    // MARK: - Messages

    private func downloadFileMessage(remotePath: String, dataOffset: UInt64, rsrcOffset: UInt64) -> P7Message {
        let message = P7Message(withName: "wired.transfer.download_file", spec: spec)
        message.addParameter(field: "wired.file.path", value: remotePath)
        message.addParameter(field: "wired.transfer.data_offset", value: dataOffset)
        message.addParameter(field: "wired.transfer.rsrc_offset", value: rsrcOffset)
        return message
    }

    private func uploadFileMessage(remotePath: String, totalSize: UInt64, localPath: String) -> P7Message {
        let message = P7Message(withName: "wired.transfer.upload_file", spec: spec)
        message.addParameter(field: "wired.file.path", value: remotePath)
        message.addParameter(field: "wired.transfer.data_size", value: totalSize)
        message.addParameter(field: "wired.transfer.rsrc_size", value: UInt64(0))
        if isExecutableFile(atPath: localPath) {
            message.addParameter(field: "wired.file.executable", value: true)
        }
        return message
    }

    private func uploadMessage(remotePath: String, dataLength: UInt64, localPath: String) -> P7Message {
        let finderInfo = FileManager.default.finderInfo(atPath: localPath) ?? Data(count: 32)

        let message = P7Message(withName: "wired.transfer.upload", spec: spec)
        message.addParameter(field: "wired.file.path", value: remotePath)
        message.addParameter(field: "wired.transfer.data", value: dataLength)
        message.addParameter(field: "wired.transfer.rsrc", value: UInt64(0))
        message.addParameter(field: "wired.transfer.finderinfo", value: finderInfo.base64EncodedData())
        return message
    }

    // MARK: - TransferConnection

    private func ensureTransferConnection() async -> TransferConnection {
        if let existing = await MainActor.run(body: { self.transfer.transferConnection }) {
            return existing
        }

        let connection = TransferConnection(withSpec: spec, transfer: transfer)
        if let nick = await MainActor.run(body: { self.transfer.connection?.nick }) {
            connection.nick = nick
        }
        if let status = await MainActor.run(body: { self.transfer.connection?.status }) {
            connection.status = status
        }
        if let icon = await MainActor.run(body: { self.transfer.connection?.icon }) {
            connection.icon = icon
        }
        await mutate { $0.transferConnection = connection }
        return connection
    }

// MARK: - Finish & timing

    // MARK: - Finish & timing

    private func finish(_ finalState: TransferState?) async {
        // Update accumulated time
        await mutate { t in
            if let started = t.startDate {
                t.accumulatedTime += Date().timeIntervalSince(started)
                t.startDate = nil
            }
        }

        // Disconnect and clear any per-transfer connection. When resuming transfers after an
        // app relaunch, this connection can be partially initialized; disconnect must be safe.
        if let tconn = await MainActor.run(body: { self.transfer.transferConnection }) {
            tconn.disconnect()
        }
        await mutate { $0.transferConnection = nil }

        if let finalState {
            await mutate { $0.state = finalState }
            return
        }

        // Preserve pause/stop intent
        let state = await readState()
        if state == .pausing || state == .paused {
            await mutate { $0.state = .paused }
        } else if state == .stopping || state == .stopped {
            await mutate { $0.state = .stopped }
        } else if state == .disconnecting {
            await mutate { $0.state = .disconnected }
        }
    }

    // MARK: - Local helpers

    /// Returns the size of the file at `path` in bytes, or `0` if the file does not exist.
    /// Used for resume support with partial files (".WiredTransfer").
    private func fileSize(atPath path: String) -> Int64 {
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            if let n = attrs[.size] as? NSNumber { return n.int64Value }
            if let i = attrs[.size] as? Int { return Int64(i) }
            if let i = attrs[.size] as? Int64 { return i }
        } catch {
            // Ignore and treat as missing.
        }
        return 0
    }

    private func isExecutableFile(atPath path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            if let permissions = attrs[.posixPermissions] as? NSNumber {
                return (permissions.uint16Value & 0o111) != 0
            }
        } catch {
            return false
        }
        return false
    }

    // MARK: - Destinations

    public static func temporaryDownloadDestination(forPath path: String) -> String {
        let root = UserDefaults.standard.string(forKey: "DownloadPath") ?? (NSHomeDirectory() as NSString).appendingPathComponent("Downloads")
        let fileName = (path as NSString).lastPathComponent
        return (root as NSString).appendingPathComponent(fileName).appendingFormat(".%@", Wired.transfersFileExtension)
    }

    public static func defaultDownloadDestination(forPath path: String) -> String {
        let root = UserDefaults.standard.string(forKey: "DownloadPath") ?? (NSHomeDirectory() as NSString).appendingPathComponent("Downloads")
        let fileName = (path as NSString).lastPathComponent
        return (root as NSString).appendingPathComponent(fileName)
    }

    private func temporaryDownloadDestination(forDestination dest: String) -> String {
        // If caller already provides a partial destination (".WiredTransfer"), use it as-is.
        if (dest as NSString).pathExtension.caseInsensitiveCompare(Wired.transfersFileExtension) == .orderedSame {
            return dest
        }
        // Otherwise use the standard partial extension.
        return dest.appendingFormat(".%@", Wired.transfersFileExtension)
    }
}

// MARK: - DownloadPath

/// Where an entry of a folder listing sent by a server goes inside the local folder.
enum DownloadPath {
    /// The path of `full` below `root`, or nil when it is not strictly inside it or when one of
    /// its parts would leave the local folder ("..") or cannot be a file name.
    static func relative(full: String, root: String) -> String? {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard full.hasPrefix(prefix) else { return nil }

        let parts = full.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty else { return nil }
        for part in parts where part == "." || part == ".." || part.contains("\0") {
            return nil
        }
        return parts.joined(separator: "/")
    }
}

// MARK: - Sizes sent by a server

/// Sizes come from the server: a sum or a conversion out of range must not stop the app.
func clampedByteCount<A: BinaryInteger, B: BinaryInteger>(_ data: A, _ resource: B) -> Int64 {
    let (sum, overflow) = Int64(clamping: data).addingReportingOverflow(Int64(clamping: resource))
    return overflow ? Int64.max : sum
}

func clampedByteCount<A: BinaryInteger>(_ size: A) -> Int64 {
    Int64(clamping: size)
}

// MARK: - DownloadQuarantine

/// Marks a downloaded file as coming from the network, as browsers do: macOS then checks an
/// application, script or disk image before its first opening. Documents open as usual.
enum DownloadQuarantine {
    /// Hidden setting, on unless set to false: `defaults write <app> quarantineDownloads -bool false`.
    static let settingKey = "quarantineDownloads"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    }

    static func mark(path: String) {
        guard isEnabled else { return }
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "Wired Client"
        ]
        try? url.setResourceValues(values)
    }
}

/// Full size of the file being received, kept with the partial file to recognise it when resuming.
private enum PartialDownload {
    private static let attribute = "fr.read-write.wired.download-size"

    static func size(atPath path: String) -> Int64? {
        var buffer = [UInt8](repeating: 0, count: 32)
        let count = getxattr(path, attribute, &buffer, buffer.count, 0, 0)
        guard count > 0 else { return nil }
        return Int64(String(decoding: buffer.prefix(count), as: UTF8.self))
    }

    static func setSize(_ size: Int64, atPath path: String) {
        let value = Array(String(size).utf8)
        _ = setxattr(path, attribute, value, value.count, 0, 0)
    }

    static func forget(atPath path: String) {
        _ = removexattr(path, attribute, 0)
    }
}
