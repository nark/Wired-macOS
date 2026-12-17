import Foundation

/// State of a path when both sides were last known to hold the same content.
///
/// Comparing each side with this state, rather than both sides with each other, tells which of
/// them changed. Deleting, in particular, is only allowed for a path that has such a state.
struct SyncedItem: Equatable {
    var isDirectory: Bool
    var size: UInt64
    var localModificationTime: TimeInterval
    /// `nil` when the server could not tell.
    var remoteModificationTime: TimeInterval?
    /// Written by a version that only kept whole seconds.
    var isLegacy = false

    static let directory = SyncedItem(isDirectory: true, size: 0, localModificationTime: 0, remoteModificationTime: 0)

    func matches(_ local: LocalEntry) -> Bool {
        guard !isDirectory, !local.isDirectory, size == local.size else { return false }
        return abs(localModificationTime - local.modificationTime) < (isLegacy ? 1.001 : 0.000_01)
    }

    func matches(_ remote: RemoteEntry) -> Bool {
        guard !isDirectory, !remote.isDirectory, size == remote.size else { return false }
        // Unknown: another client may have sent a version of the same size since.
        guard let remoteModificationTime else { return isLegacy }
        return abs(remoteModificationTime - remote.modificationTime) < 0.001
    }
}

enum SyncAction: Equatable {
    case none
    /// Both sides already hold the same content.
    case adopt
    case pull
    case push
    /// Both sides have their own version: the other one is kept as a conflict copy.
    case resolve(keepLocal: Bool)
    case deleteLocal
    case deleteRemote
    /// Nothing to do any more for this path, except forgetting its state.
    case forget
}

struct SyncRules {
    var mode: SyncMode
    var mayDeleteRemote: Bool
    /// `false` for a folder where the account may write but not list.
    var remoteIsKnown = true

    /// What to do for a file, given its current state on each side and the last common one.
    func action(local: LocalEntry?, remote: RemoteEntry?, synced: SyncedItem?) -> SyncAction {
        let localChanged = local.map { synced?.matches($0) != true } ?? (synced != nil)
        let remoteChanged = remote.map { synced?.matches($0) != true } ?? (synced != nil)

        switch (local, remote) {
        case (nil, nil):
            return synced == nil ? .none : .forget

        case (_?, nil):
            guard remoteIsKnown else { return localChanged ? .push : .none }
            switch mode {
            case .clientToServer: return .push
            case .bidirectional: return localChanged ? .push : .deleteLocal
            case .serverToClient: return synced == nil ? .none : (localChanged ? .forget : .deleteLocal)
            }

        case (nil, _?):
            switch mode {
            case .serverToClient: return .pull
            case .bidirectional where remoteChanged: return .pull
            case .clientToServer where synced == nil: return .none
            case .clientToServer where remoteChanged: return .forget
            default: return mayDeleteRemote ? .deleteRemote : .none
            }

        case let (local?, remote?):
            guard synced != nil else {
                if local.size == remote.size, abs(local.modificationTime - remote.modificationTime) <= 1 { return .adopt }
                return .resolve(keepLocal: keepsLocal(local, remote))
            }
            switch (localChanged, remoteChanged) {
            case (false, false):
                return synced?.isLegacy == true ? .adopt : .none
            case (true, false):
                return mode == .serverToClient ? .resolve(keepLocal: false) : .push
            case (false, true):
                // Pushing again would never end if another client does the same with its own version.
                return mode == .clientToServer ? .none : .pull
            case (true, true):
                return .resolve(keepLocal: keepsLocal(local, remote))
            }
        }
    }

    private func keepsLocal(_ local: LocalEntry, _ remote: RemoteEntry) -> Bool {
        switch mode {
        case .clientToServer: return true
        case .serverToClient: return false
        case .bidirectional: return local.modificationTime >= remote.modificationTime
        }
    }
}
