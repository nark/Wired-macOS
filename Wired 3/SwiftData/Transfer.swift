//
//  Transfer.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 09/01/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import Foundation
import SwiftData
import WiredSwift

enum TransferType: String, Codable {
    case download
    case upload
}

enum TransferState: String, Codable {
    case waiting
    case locallyQueued
    case queued
    case listing
    case creatingDirectories
    case running
    case pausing
    case paused
    case stopping
    case stopped
    case disconnecting
    case disconnected
    case removing
    case finished
}

@Model
public final class Transfer {
    @Attribute(.unique) public var id: UUID
    /// Creation date used to restore a stable order across launches.
    var createdDate: Date = Date()
    var name: String = ""
    var uri: String?
    /// Persisted identifier of the control connection used to start this transfer.
    /// Used to resolve `connection` again after app relaunch.
    var connectionID: UUID?
    var isFolder: Bool = false
    var localPath: String?
    var remotePath: String?
    /// The linked server it comes from, by name.
    var origin: String?
    var dataTransferred: Int64 = 0
    var rsrcTransferred: Int64 = 0
    var actualTransferred: Int64 = 0
    /// Position reported by the server via `wired.transfer.queue`.
    /// 0 means "ready" (slot acquired server-side).
    var queuePosition: Int = 0

    /// Folder progress
    var totalFiles: Int = 1
    var transferredFiles: Int = 0
    var createdDirectories: Int = 0
    var startDate: Date?
    var accumulatedTime: Double = 0
    var percent: Double = 0
    var speed: Double = 0
    var size: Int64 = 0
    var type: TransferType = TransferType.download
    var state: TransferState = TransferState.waiting
    var error: String = ""

    /// The place given is the one in the queue of that server.
    @Transient var isQueuedAtOrigin = false
    @Transient var connection: AsyncConnection?
    @Transient var transferConnection: TransferConnection?
    @Transient var file: FileItem?
    /// For folder transfers, the worker updates this to point to the currently processed local file.
    @Transient var currentLocalFilePath: String?
    @Transient var speedCalculator: SpeedCalculator = SpeedCalculator(length: Transfer.speedSamples)

    /// A sample is taken every third of a second: the speed shown is that of the last five seconds.
    static let speedSamples = 15

    init(name: String, type: TransferType, connection: AsyncConnection? = nil) {
        self.id = UUID()
        self.createdDate = Date()
        self.name = name
        self.type = type
        self.connection = connection
    }

    public func isWorking() -> Bool {
        return (state == .waiting || state == .queued ||
                state == .listing || state == .creatingDirectories ||
                state == .running)
    }

    public func isTerminating() -> Bool {
        return (state == .pausing || state == .stopping ||
                state == .disconnecting || state == .removing)
    }

    public func isStopped() -> Bool {
        return (state == .paused || state == .stopped ||
                state == .disconnected || state == .finished)
    }

    /// What the worker does next. It does not undo a pause or a stop asked for meanwhile: messages of the
    /// server, such as a new position in its queue, may still arrive after it.
    func advance(to next: TransferState, queuePosition position: Int = 0) {
        guard isWorking() else { return }
        // It waits here first, then there: only there can its place go up again.
        if next != .queued { isQueuedAtOrigin = false } else if origin != nil, state == .queued, position > queuePosition { isQueuedAtOrigin = true }
        state = next
        queuePosition = position
    }

    public func transferStatus() -> String {
        // WCTransfers-like status formatting
        let transferredBytes = dataTransferred + rsrcTransferred
        let sizeBytes = max(size, 0)
        let remaining = transferredBytes < sizeBytes ? sizeBytes - transferredBytes : 0
        let etaSeconds: Double = (speed > 0) ? Double(remaining) / speed : 0

        let transferredString = byteCountFormatter.string(fromByteCount: transferredBytes)
        let sizeString = byteCountFormatter.string(fromByteCount: sizeBytes)
        let speedString = byteCountFormatter.string(fromByteCount: Int64(speed.rounded()))
        let etaString = TimeInterval(etaSeconds).stringFromTimeInterval()
        let tookString = TimeInterval(accumulatedTime).stringFromTimeInterval()

        func folderPrefix() -> String {
            if isFolder && totalFiles > 1 {
                return String(format: NSLocalizedString("%lld of %lld files, ", comment: ""), transferredFiles, totalFiles)
            }
            return ""
        }

        switch state {
        case .locallyQueued:
            return NSLocalizedString("Queued", comment: "")

        case .waiting:
            return origin.map { String(format: String(localized: "Waiting for %@"), $0) } ?? NSLocalizedString("Waiting", comment: "")

        case .queued:
            if isQueuedAtOrigin, let origin { return String(format: String(localized: "Waiting for %1$@, position %2$lld"), origin, queuePosition) }
            return queuePosition > 0
                ? String(format: NSLocalizedString("Queued at position %lld", comment: ""), queuePosition)
                : NSLocalizedString("Queued", comment: "")

        case .listing:
            return String(format: NSLocalizedString("Listing directory… %lld files", comment: ""), totalFiles)

        case .creatingDirectories:
            return String(format: NSLocalizedString("Creating directories… %lld", comment: ""), createdDirectories)

        case .running:
            return folderPrefix() + String(format: NSLocalizedString("%@ of %@, %@/s, %@ left", comment: ""), transferredString, sizeString, speedString, etaString)

        case .pausing:
            return NSLocalizedString("Pausing…", comment: "")

        case .stopping:
            return NSLocalizedString("Stopping…", comment: "")

        case .disconnecting:
            return NSLocalizedString("Disconnecting…", comment: "")

        case .removing:
            return NSLocalizedString("Removing…", comment: "")

        case .paused, .stopped, .disconnected:
            let verb = NSLocalizedString((state == .paused) ? "Paused" : (state == .stopped ? "Stopped" : "Disconnected"), comment: "")
            if isFolder && totalFiles > 1 {
                return String(format: NSLocalizedString("%@ at %lld of %lld files, %@ of %@", comment: ""), verb, transferredFiles, totalFiles, transferredString, sizeString)
            } else {
                return String(format: NSLocalizedString("%@ at %@ of %@", comment: ""), verb, transferredString, sizeString)
            }

        case .finished:
            // User request: show total transfer time when finished.
            let avgSpeed: Double = accumulatedTime > 0 ? Double(actualTransferred) / accumulatedTime : 0
            let avgSpeedString = byteCountFormatter.string(fromByteCount: Int64(avgSpeed.rounded()))
            if isFolder && totalFiles > 1 {
                return String(format: NSLocalizedString("Finished %lld files, average %@/s, took %@", comment: ""), transferredFiles, avgSpeedString, tookString)
            } else {
                return String(format: NSLocalizedString("Finished %@, average %@/s, took %@", comment: ""), transferredString, avgSpeedString, tookString)
            }
        }
    }
}

extension Transfer {
    var displaySnapshot: TransferDisplaySnapshot {
        let trimmedError = error.trimmingCharacters(in: .whitespacesAndNewlines)
        let isErrorStatus = !trimmedError.isEmpty && (state == .stopped || state == .disconnected)

        return TransferDisplaySnapshot(
            typeTitle: type == .download ? "Download" : "Upload",
            path: remotePath ?? localPath ?? name,
            transferredBytes: UInt64(max(0, dataTransferred + rsrcTransferred)),
            totalBytes: UInt64(max(0, size)),
            speedBytesPerSecond: speed,
            queuePosition: queuePosition,
            statusText: isErrorStatus ? trimmedError : transferStatus(),
            isErrorStatus: isErrorStatus
        )
    }
}
