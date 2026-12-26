//
//  FilesViewModel.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 11/01/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI
import WiredSwift

extension Notification.Name {
    static let revealRemoteTransferPath = Notification.Name("revealRemoteTransferPath")
    static let wiredFileDirectoryChanged = Notification.Name("wiredFileDirectoryChanged")
    static let wiredFileDirectoryDeleted = Notification.Name("wiredFileDirectoryDeleted")
}

struct RemoteTransferPathRequest {
    let connectionID: UUID
    let path: String
}

struct RemoteDirectoryEvent {
    let connectionID: UUID
    let path: String
}

struct RemoteTreeNode: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let level: Int
    let item: FileItem
}

@MainActor
final class FilesViewModel: ObservableObject {

    @Published var columns: [FileColumn] = []
    @Published var selectedFileViewType: FileViewType = .columns
    @Published var treeChildrenByPath: [String: [FileItem]] = [:]
    @Published var treeRootPath: String = "/"
    @Published var expandedTreePaths: Set<String> = ["/"]
    @Published var treeSelectionPath: String?
    @Published var treeViewRevision: Int = 0

    // Scroll-position persistence across tab switches (not published — no UI depends on them)
    var treeScrollOffset: CGPoint = .zero
    var columnScrollOffsets: [UUID: CGFloat] = [:]

    @Published var showFilesBrowser: Bool = false
    @Published var showCreateFolderSheet: Bool = false
    @Published var showDeleteConfirmation: Bool = false

    @Published var isSearchMode: Bool = false
    @Published var isSearching: Bool = false
    @Published var searchText: String = ""
    /// Kept from one search to the next, as long as the window shows these files.
    @Published var searchesFolderOnly = false
    /// The folder that was shown, or selected, when the search began. Nil at the top, where it is the whole server.
    @Published private(set) var searchFolder: String?
    @Published private(set) var searchLimit: SearchLimit?
    private var searchCount = 0

    /// The server gave as many items as it can.
    enum SearchLimit { case reached, reachedElsewhere }
    @Published private(set) var fileNetworkActivityCount: Int = 0

    @Published var error: Error? {
        didSet {
            if let error, isPermissionDeniedError(error) {
                self.error = nil
            }
        }
    }

    var fileService: FileServiceProtocol?
    private var runtime: ConnectionRuntime?
    private var root = FileItem("/", path: "/")
    private var subscribedDirectoryPaths: Set<String> = []
    private var deniedDirectoryPaths: Set<String> = []
    private var pendingDirectoryReloadTasks: [String: Task<Void, Never>] = [:]

    private struct SavedBrowseState {
        let columns: [FileColumn]
        let childrenByPath: [String: [FileItem]]
        let rootPath: String
        let expandedPaths: Set<String>
        let selectionPath: String?
    }
    private var savedBrowseState: SavedBrowseState?

    // MARK: -

    static func empty() -> FilesViewModel {
        FilesViewModel()
    }

    func configure(
        fileService: FileServiceProtocol,
        runtime: ConnectionRuntime
    ) {
        self.fileService = fileService
        self.runtime = runtime
    }

    var activeConnection: AsyncConnection? {
        runtime?.connection as? AsyncConnection
    }

    var isPerformingFileNetworkActivity: Bool {
        fileNetworkActivityCount > 0
    }

    @MainActor
    func search(query: String, from shownFolder: String? = nil) async {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        if !isSearchMode {
            savedBrowseState = SavedBrowseState(
                columns: columns,
                childrenByPath: treeChildrenByPath,
                rootPath: treeRootPath,
                expandedPaths: expandedTreePaths,
                selectionPath: treeSelectionPath
            )
            isSearchMode = true
            searchFolder = FileSearch.prefix(ofFolder: shownFolder).map { String($0.dropLast()) }
        }

        isSearching = true
        searchCount += 1
        let number = searchCount
        let folder = searchesFolderOnly ? searchFolder : nil
        var results: [FileItem] = []
        var received = 0

        do {
            try await withFileNetworkActivity {
                for try await file in fileService.searchFiles(query: query, in: folder, connection: connection) {
                    received += 1
                    if FileSearch.keeps(file.path, query: query, in: folder) { results.append(file) }
                }
            }
        } catch is CancellationError {
            if number == searchCount { isSearching = false }
            return
        } catch {
            guard number == searchCount else { return }
            self.error = error
            isSearching = false
            return
        }

        // Another search has begun since, or was cancelled: what came is not its answer.
        guard isSearchMode, number == searchCount, !Task.isCancelled else { return }

        searchLimit = received < FileSearch.maximumResults ? nil : received == results.count ? .reached : .reachedElsewhere
        columns = [FileColumn(path: "/", items: results)]
        treeChildrenByPath = ["/": results]
        treeRootPath = "/"
        expandedTreePaths = ["/"]
        treeSelectionPath = nil
        treeViewRevision &+= 1
        isSearching = false
    }

    @MainActor
    func clearSearch() async {
        isSearchMode = false
        isSearching = false
        searchCount += 1
        searchLimit = nil
        searchFolder = nil

        if let saved = savedBrowseState {
            columns = saved.columns
            treeChildrenByPath = saved.childrenByPath
            treeRootPath = saved.rootPath
            expandedTreePaths = saved.expandedPaths
            treeSelectionPath = saved.selectionPath
            treeViewRevision &+= 1
            savedBrowseState = nil
        }

        if columns.isEmpty {
            await loadRoot()
        }
    }

    func clearDirectorySubscriptions() async {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else {
            subscribedDirectoryPaths.removeAll()
            return
        }

        let previous = subscribedDirectoryPaths
        subscribedDirectoryPaths.removeAll()

        await withFileNetworkActivity {
            for path in previous {
                do {
                    try await fileService.unsubscribeDirectory(path: path, connection: connection)
                } catch {
                    if isFileNotFoundError(error) {
                        continue
                    }

                    self.error = error
                }
            }
        }
    }

    // MARK: -

    var selectedItem: FileItem? {
        guard let lastColumn = columns.last else {
            return nil
        }

        guard let selectedID = lastColumn.selection else {
            return FileItem(lastColumn.path.lastPathComponent, path: lastColumn.path, type: .directory)
        }

        guard let item = lastColumn.items.first(where: { $0.id == selectedID }) else {
            return nil
        }

        return item
    }

    func selectionBinding(
            column index: Int,
            onColumnAppended: @escaping (FileColumn) -> Void
        ) -> Binding<UUID?> {

            Binding(
                get: {
                    self.columns.indices.contains(index) ? self.columns[index].selection : nil
                },
                set: { newID in
                    self.handleSelection(
                        newID,
                        in: index,
                        onColumnAppended: onColumnAppended
                    )
                }
            )
        }

    // MARK: -

    func loadRoot() async {
        _ = await loadColumn(for: root)
        await loadTreeRoot()
        await syncDirectorySubscriptions()
    }

    /// `isStillWanted` is asked once the listing is there: the user may have gone elsewhere meanwhile.
    func loadColumn(for item: FileItem, isStillWanted: ((FileColumn) -> Bool)? = nil) async -> FileColumn? {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else {
            return nil
        }

        var files: [FileItem] = []

        do {
            try await withFileNetworkActivity {
                for try await file in fileService.listDirectory(
                    path: item.path,
                    recursive: false,
                    connection: connection
                ) {
                    files.append(file)
                }
            }
            deniedDirectoryPaths.remove(normalizedRemotePath(item.path))

            let column = FileColumn(
                path: item.path,
                items: files
            )

            if let isStillWanted, !isStillWanted(column) { return nil }
            columns.append(column)
            await syncDirectorySubscriptions()
            return column

        } catch {
            if isPermissionDeniedError(error) {
                deniedDirectoryPaths.insert(normalizedRemotePath(item.path))
                return nil
            }

            print("loadColumn error:", error)
            self.error = error
            return nil
        }
    }

    /// Index of the column showing `path` now; `hint` is where it was before a suspension.
    @MainActor
    private func currentColumnIndex(forPath path: String, hint: Int) -> Int? {
        if columns.indices.contains(hint), columns[hint].path == path { return hint }
        return columns.firstIndex(where: { $0.path == path })
    }

    @MainActor
    func reloadColumn(at index: Int) async {
        guard
            columns.indices.contains(index),
            let connection = runtime?.connection as? AsyncConnection,
            let fileService = fileService
        else { return }

        let path = columns[index].path
        let previousSelection = columns[index].selection

        var files: [FileItem] = []

        do {
            try await withFileNetworkActivity {
                for try await file in fileService.listDirectory(
                    path: path,
                    recursive: false,
                    connection: connection
                ) {
                    files.append(file)
                }
            }
            deniedDirectoryPaths.remove(normalizedRemotePath(path))

            // The columns may have changed while the listing was in flight
            // (navigation, another reload): find this directory again.
            guard let index = currentColumnIndex(forPath: path, hint: index) else { return }

            files = FileItem.keepingIdentities(of: columns[index].items, in: files)
            // Nothing changed for this column: leave the view alone.
            if files == columns[index].items { return }
            // The user may have picked another row while the listing was in flight.
            let previousSelection = columns[index].selection
            columns[index].items = files

            // 🔁 restaurer la sélection si possible
            if
                let selectedID = previousSelection,
                files.contains(where: { $0.id == selectedID }) {
                columns[index].selection = selectedID
            } else {
                columns[index].selection = nil
            }

        } catch {
            if isFileNotFoundError(error) {
                await remoteDirectoryDeleted(path)
                return
            }
            if isPermissionDeniedError(error) {
                deniedDirectoryPaths.insert(normalizedRemotePath(path))
                guard let index = currentColumnIndex(forPath: path, hint: index) else { return }
                columns[index].items = []
                columns[index].selection = nil
                return
            }

            print("reloadColumn error:", error)
            self.error = error
        }
    }

    @MainActor
    func reloadSelectedColumn() async {
        guard let index = columns.indices.last else { return }
        await reloadColumn(at: index)
    }

    @MainActor
    func reloadAll() async {
        if columns.isEmpty {
            await loadRoot()
            return
        }
        for idx in columns.indices {
            await reloadColumn(at: idx)
        }
        await loadTreeRoot()
        await syncDirectorySubscriptions()
    }

    @MainActor
    func deleteFile(_ path: String) async {
        guard   let connection = runtime?.connection as? AsyncConnection,
                let fileService = fileService else {
            return
        }

        do {
            try await withFileNetworkActivity {
                try await fileService.deleteFile(path: path, connection: connection)
            }
            await remoteDirectoryDeleted(path)
        } catch {
            if isPermissionDeniedError(error) {
                treeChildrenByPath[treeRootPath] = []
                treeViewRevision &+= 1
                return
            }
            self.error = error
        }
    }

    @MainActor
    func createDirectory(
        name: String,
        in parentDirectory: FileItem,
        type: FileType
    ) async -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }

        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else {
            return false
        }

        let parentPath = normalizedRemotePath(parentDirectory.path)
        let fullPath = (parentPath as NSString).appendingPathComponent(trimmedName)

        do {
            try await withFileNetworkActivity {
                try await fileService.createDirectory(path: fullPath, type: type, connection: connection)
            }
            await reloadVisibleDirectory(parentPath)
            await syncDirectorySubscriptions()
            return true
        } catch {
            if isPermissionDeniedError(error) {
                deniedDirectoryPaths.insert(parentPath)
            }
            self.error = error
            return false
        }
    }

    @MainActor
    func getFileInfo(path: String) async throws -> FileItem {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else {
            throw WiredError(withTitle: "File Info Error", message: "Not connected")
        }

        return try await withFileNetworkActivity {
            try await fileService.getFileInfo(path: path, connection: connection)
        }
    }

    func currentItem(path: String) -> FileItem? {
        for column in columns {
            if let match = column.items.first(where: { $0.path == path }) {
                return match
            }
        }
        for children in treeChildrenByPath.values {
            if let match = children.first(where: { $0.path == path }) {
                return match
            }
        }
        return nil
    }

    @MainActor
    func loadTreeRoot() async {
        let rootPath = normalizedRemotePath(treeRootPath)
        treeRootPath = rootPath

        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        do {
            var items: [FileItem] = []
            try await withFileNetworkActivity {
                for try await file in fileService.listDirectory(path: rootPath, recursive: false, connection: connection) {
                    items.append(file)
                }
            }
            treeChildrenByPath[rootPath] = items
            expandedTreePaths.insert("/")
            expandedTreePaths.insert(rootPath)
            treeViewRevision &+= 1
            await syncDirectorySubscriptions()
        } catch {
            if isPermissionDeniedError(error) {
                treeChildrenByPath[rootPath] = []
                treeViewRevision &+= 1
                return
            }
            self.error = error
        }
    }

    @MainActor
    func ensureTreeChildren(for directoryPath: String) async {
        if treeChildrenByPath[directoryPath] != nil { return }
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        do {
            var items: [FileItem] = []
            try await withFileNetworkActivity {
                for try await file in fileService.listDirectory(path: directoryPath, recursive: false, connection: connection) {
                    items.append(file)
                }
            }
            deniedDirectoryPaths.remove(normalizedRemotePath(directoryPath))
            treeChildrenByPath[directoryPath] = items
            treeViewRevision &+= 1
            await syncDirectorySubscriptions()
        } catch {
            if isPermissionDeniedError(error) {
                deniedDirectoryPaths.insert(normalizedRemotePath(directoryPath))
                treeChildrenByPath[directoryPath] = []
                treeViewRevision &+= 1
                return
            }
            self.error = error
        }
    }

    @MainActor
    func toggleTreeExpansion(for path: String) async {
        if expandedTreePaths.contains(path) {
            expandedTreePaths.remove(path)
        } else {
            expandedTreePaths.insert(path)
            await ensureTreeChildren(for: path)
        }
    }

    @MainActor
    func setTreeExpansion(for path: String, expanded: Bool) async {
        if expanded {
            if !expandedTreePaths.contains(path) {
                expandedTreePaths.insert(path)
            }
            await ensureTreeChildren(for: path)
        } else {
            expandedTreePaths.remove(path)
        }
    }

    @MainActor
    func visibleTreeNodes() -> [RemoteTreeNode] {
        var nodes: [RemoteTreeNode] = []

        func appendChildren(for path: String, level: Int) {
            guard let children = treeChildrenByPath[path] else { return }

            let sortedChildren = children.sorted {
                if ($0.type.isDirectoryLike) != ($1.type.isDirectoryLike) {
                    return ($0.type.isDirectoryLike)
                }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }

            for child in sortedChildren {
                nodes.append(RemoteTreeNode(path: child.path, level: level, item: child))
                if expandedTreePaths.contains(child.path) {
                    appendChildren(for: child.path, level: level + 1)
                }
            }
        }

        appendChildren(for: treeRootPath, level: 0)
        return nodes
    }

    @MainActor
    func selectTreeItem(_ item: FileItem) async {
        treeSelectionPath = item.path
        if item.type.isDirectoryLike {
            await ensureTreeChildren(for: item.path)
        }
        let includeSelf = (item.type.isDirectoryLike)
        await expandTreeAncestors(for: item.path, includeSelf: includeSelf)
        _ = await revealRemotePath(item.path)
    }

    @MainActor
    func selectedTreeItem() -> FileItem? {
        guard let selection = treeSelectionPath else { return nil }
        for (_, items) in treeChildrenByPath {
            if let found = items.first(where: { $0.path == selection }) {
                return found
            }
        }
        if selection == treeRootPath {
            let name = selection == "/" ? "/" : (selection as NSString).lastPathComponent
            return FileItem(name, path: selection, type: .directory)
        }
        return nil
    }

    @MainActor
    @discardableResult
    func setTreeRoot(_ path: String) async -> Bool {
        let normalized = normalizedRemotePath(path)

        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return false }

        do {
            var items: [FileItem] = []
            try await withFileNetworkActivity {
                for try await file in fileService.listDirectory(path: normalized, recursive: false, connection: connection) {
                    items.append(file)
                }
            }

            deniedDirectoryPaths.remove(normalized)
            treeRootPath = normalized
            treeChildrenByPath[normalized] = items
            expandedTreePaths.insert("/")
            expandedTreePaths.insert(normalized)
            treeSelectionPath = normalized
            treeViewRevision &+= 1
            await expandTreeAncestors(for: normalized, includeSelf: true)
            await syncDirectorySubscriptions()
            return true
        } catch {
            if isPermissionDeniedError(error) {
                deniedDirectoryPaths.insert(normalized)
                return false
            }

            self.error = error
            return false
        }
    }

    @MainActor
    func preselectColumnItem(id: UUID, at index: Int) {
        guard columns.indices.contains(index) else { return }
        columns[index].selection = id
    }

    @MainActor
    func selectColumnItem(
        id: UUID?,
        at index: Int,
        onColumnAppended: @escaping (FileColumn) -> Void
    ) {
        handleSelection(id, in: index, onColumnAppended: onColumnAppended)
    }

    /// The keyboard goes back to the column on the left: this one stays, without a selection.
    @MainActor
    func leaveColumn(at index: Int) {
        guard columns.indices.contains(index), index > 0 else { return }
        columns[index].selection = nil
        columns = Array(columns.prefix(index + 1))
        treeSelectionPath = columns[index].path
        Task { @MainActor in await self.syncDirectorySubscriptions() }
    }

    @MainActor
    func renameItem(at path: String, newName: String, isSyncFolder: Bool) async throws -> String {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return path }

        let parentDir = (path as NSString).deletingLastPathComponent
        let newPath   = (parentDir as NSString).appendingPathComponent(newName)

        guard normalizedRemotePath(path) != normalizedRemotePath(newPath) else { return path }

        try await withFileNetworkActivity {
            try await fileService.moveFile(from: path, to: newPath, connection: connection)
        }

        // Reload before the daemon IPC so subscriptions on the old path are dropped
        // and the UI reflects the rename regardless of what happens next.
        await reloadAll()

        if isSyncFolder, let url = connection.url {
            let serverURL = "\(url.hostname):\(url.port)"
            let login     = url.login.trimmingCharacters(in: .whitespacesAndNewlines)
            let oldPath   = path
            let renamedTo = newPath
            Task.detached(priority: .userInitiated) {
                do {
                    try WiredSyncDaemonIPC.renamePairForRemote(
                        oldPath: oldPath,
                        newPath: renamedTo,
                        serverURL: serverURL,
                        login: login
                    )
                } catch {
                    print("[Files] rename sync pair failed: \(error.localizedDescription)")
                }
            }
        }

        return newPath
    }

    @MainActor
    func moveRemoteItem(from sourcePath: String, to targetDirectoryPath: String, link: Bool = false) async throws {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }
        let sourceName = (sourcePath as NSString).lastPathComponent
        let destinationPath = (targetDirectoryPath as NSString).appendingPathComponent(sourceName)

        if normalizedRemotePath(sourcePath) == normalizedRemotePath(destinationPath) {
            return
        }

        try await withFileNetworkActivity {
            if link {
                try await fileService.linkFile(from: sourcePath, to: destinationPath, connection: connection)
            } else {
                try await fileService.moveFile(from: sourcePath, to: destinationPath, connection: connection)
            }
        }
        await reloadAll()
    }

    @MainActor
    func setFileType(path: String, type: FileType) async throws {
        guard type != .file else { return }
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        try await withFileNetworkActivity {
            try await fileService.setFileType(path: path, type: type, connection: connection)
        }
        await reloadAll()
    }

    @MainActor
    func setFileComment(path: String, comment: String) async throws {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        try await withFileNetworkActivity {
            try await fileService.setFileComment(path: path, comment: comment, connection: connection)
        }
        await reloadAll()
    }

    @MainActor
    func setFileLabel(path: String, label: FileLabelValue) async throws {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        try await withFileNetworkActivity {
            try await fileService.setFileLabel(path: path, label: label, connection: connection)
        }
        await reloadAll()
    }

    @MainActor
    func setFilePermissions(path: String, permissions: DropboxPermissions) async throws {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        try await withFileNetworkActivity {
            try await fileService.setFilePermissions(path: path, permissions: permissions, connection: connection)
        }
        await reloadAll()
    }

    @MainActor
    func setFileSyncPolicy(path: String, policy: SyncPolicyPayload) async throws {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        try await withFileNetworkActivity {
            try await fileService.setFileSyncPolicy(path: path, policy: policy, connection: connection)
        }
        await reloadAll()
    }

    @MainActor
    func listUserNames() async throws -> [String] {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return [] }

        return try await withFileNetworkActivity {
            try await fileService.listUserNames(connection: connection)
        }
    }

    @MainActor
    func listGroupNames() async throws -> [String] {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return [] }

        return try await withFileNetworkActivity {
            try await fileService.listGroupNames(connection: connection)
        }
    }

    @MainActor
    func revealRemotePath(_ path: String) async -> Bool {
        let normalizedPath = normalizedRemotePath(path)
        if normalizedPath.isEmpty { return false }

        if columns.isEmpty {
            await loadRoot()
        }
        guard !columns.isEmpty else { return false }

        if normalizedPath == "/" {
            columns = Array(columns.prefix(1))
            columns[0].selection = nil
            await syncDirectorySubscriptions()
            return true
        }

        let components = normalizedPath
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }

        guard !components.isEmpty else { return false }

        var currentPath = ""
        var columnIndex = 0

        for (idx, component) in components.enumerated() {
            if !columns.indices.contains(columnIndex) {
                return false
            }

            currentPath += "/" + component

            if columns[columnIndex].items.isEmpty {
                await reloadColumn(at: columnIndex)
            }

            var item = columns[columnIndex].items.first(where: { normalizedRemotePath($0.path) == currentPath })

            if item == nil {
                await reloadColumn(at: columnIndex)
                item = columns[columnIndex].items.first(where: { normalizedRemotePath($0.path) == currentPath })
            }

            guard let matched = item else {
                return false
            }

            columns[columnIndex].selection = matched.id
            columns = Array(columns.prefix(columnIndex + 1))

            let isLastComponent = idx == components.count - 1
            if !isLastComponent && (matched.type.isDirectoryLike) {
                _ = await loadColumn(for: matched)
                columnIndex += 1
            }
        }

        await syncDirectorySubscriptions()
        return true
    }

    @MainActor
    func remoteDirectoryChanged(_ path: String) {
        let normalized = normalizedRemotePath(path)

        // One reload per directory and per half second, however many change
        // events arrive: a busy folder must not redraw the view continuously.
        guard pendingDirectoryReloadTasks[normalized] == nil else { return }
        pendingDirectoryReloadTasks[normalized] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            // Cleared before the listing, so a change during it schedules the next one.
            self.pendingDirectoryReloadTasks[normalized] = nil
            await self.reloadVisibleDirectory(normalized)
        }
    }

    @MainActor
    func remoteDirectoryDeleted(_ path: String) async {
        let normalized = normalizedRemotePath(path)
        cancelPendingReloads(under: normalized)

        if normalized == "/" {
            columns.removeAll()
            treeChildrenByPath.removeAll()
            treeRootPath = "/"
            expandedTreePaths = ["/"]
            treeSelectionPath = nil
            await loadRoot()
            return
        }

        if let deletedColumnIndex = columns.firstIndex(where: { isSameOrDescendant($0.path, of: normalized) }) {
            let kept = max(1, deletedColumnIndex)
            columns = Array(columns.prefix(kept))

            if columns.indices.contains(kept - 1) {
                let parentPath = columns[kept - 1].path
                treeSelectionPath = parentPath
            }
        }

        treeChildrenByPath = treeChildrenByPath.filter { !isSameOrDescendant($0.key, of: normalized) }
        expandedTreePaths = Set(expandedTreePaths.filter { !isSameOrDescendant($0, of: normalized) })

        if isSameOrDescendant(treeRootPath, of: normalized) {
            treeRootPath = parentPath(of: normalized) ?? "/"
            expandedTreePaths.insert(treeRootPath)
            treeSelectionPath = treeRootPath
            await ensureTreeChildren(for: treeRootPath)
        }

        if let selected = treeSelectionPath, isSameOrDescendant(selected, of: normalized) {
            treeSelectionPath = parentPath(of: normalized) ?? treeRootPath
        }
        treeViewRevision &+= 1

        if let parent = parentPath(of: normalized) {
            await reloadVisibleDirectory(parent)
        }

        await syncDirectorySubscriptions()
    }
}

extension FilesViewModel {
    @MainActor
    func syncDirectorySubscriptions() async {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else {
            subscribedDirectoryPaths.removeAll()
            return
        }

        var desired: Set<String> = ["/"]
        desired.formUnion(columns.map { normalizedRemotePath($0.path) })
        desired.formUnion(treeChildrenByPath.keys.map { normalizedRemotePath($0) })

        let toSubscribe = desired.subtracting(subscribedDirectoryPaths)
        let toUnsubscribe = subscribedDirectoryPaths.subtracting(desired)

        await withFileNetworkActivity {
            for path in toSubscribe.sorted() {
                do {
                    try await fileService.subscribeDirectory(path: path, connection: connection)
                    subscribedDirectoryPaths.insert(path)
                } catch {
                    if isPermissionDeniedError(error) {
                        continue
                    }
                    self.error = error
                }
            }

            for path in toUnsubscribe.sorted() {
                do {
                    try await fileService.unsubscribeDirectory(path: path, connection: connection)
                    subscribedDirectoryPaths.remove(path)
                } catch {
                    if isIgnorableUnsubscribeError(error) {
                        // Directory already removed (or no longer subscribed) server-side:
                        // treat as successful unsubscribe.
                        subscribedDirectoryPaths.remove(path)
                        continue
                    }
                    if isPermissionDeniedError(error) {
                        continue
                    }

                    self.error = error
                }
            }
        }
    }

    @MainActor
    func reloadVisibleDirectory(_ path: String) async {
        let normalized = normalizedRemotePath(path)

        if let columnIndex = columns.firstIndex(where: { normalizedRemotePath($0.path) == normalized }) {
            await reloadColumn(at: columnIndex)
        }

        if treeChildrenByPath[normalized] != nil || expandedTreePaths.contains(normalized) || normalized == "/" {
            await reloadTreeDirectory(normalized)
        }
    }

    @MainActor
    func reloadTreeDirectory(_ path: String) async {
        guard let connection = runtime?.connection as? AsyncConnection,
              let fileService else { return }

        do {
            var items: [FileItem] = []
            try await withFileNetworkActivity {
                for try await file in fileService.listDirectory(path: path, recursive: false, connection: connection) {
                    items.append(file)
                }
            }
            items = FileItem.keepingIdentities(of: treeChildrenByPath[path] ?? [], in: items)
            if let shown = treeChildrenByPath[path], shown == items { return }
            treeChildrenByPath[path] = items
            treeViewRevision &+= 1
        } catch {
            if isFileNotFoundError(error) {
                treeChildrenByPath.removeValue(forKey: path)
                expandedTreePaths.remove(path)
                if let selected = treeSelectionPath, isSameOrDescendant(selected, of: path) {
                    treeSelectionPath = parentPath(of: path) ?? treeRootPath
                }
                treeViewRevision &+= 1
                await syncDirectorySubscriptions()
                return
            }
            if isPermissionDeniedError(error) {
                treeChildrenByPath[path] = []
                treeViewRevision &+= 1
                return
            }

            self.error = error
        }
    }

    @MainActor
    func cancelPendingReloads(under path: String) {
        let keys = pendingDirectoryReloadTasks.keys.filter { isSameOrDescendant($0, of: path) }
        for key in keys {
            pendingDirectoryReloadTasks[key]?.cancel()
            pendingDirectoryReloadTasks[key] = nil
        }
    }

    func parentPath(of path: String) -> String? {
        let normalized = normalizedRemotePath(path)
        guard normalized != "/" else { return nil }
        let parent = (normalized as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    func isSameOrDescendant(_ path: String, of ancestor: String) -> Bool {
        let normalizedPath = normalizedRemotePath(path)
        let normalizedAncestor = normalizedRemotePath(ancestor)

        if normalizedAncestor == "/" {
            return true
        }

        return normalizedPath == normalizedAncestor || normalizedPath.hasPrefix(normalizedAncestor + "/")
    }

    func isFileNotFoundError(_ error: Error) -> Bool {
        if let errorName = wiredErrorName(error), errorName.contains("file_not_found") {
            return true
        }

        if let errorCode = wiredErrorCode(error), errorCode == 14 {
            return true
        }

        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            let messageText = (message.string(forField: "wired.error.string") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return messageText.contains("file_not_found") || messageText.contains("file not found")
        }

        if let wiredError = error as? WiredError {
            let messageText = wiredError.message
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return messageText.contains("file_not_found") || messageText.contains("file not found")
        }

        return false
    }

    func isIgnorableUnsubscribeError(_ error: Error) -> Bool {
        if isFileNotFoundError(error) {
            return true
        }

        if let errorName = wiredErrorName(error), errorName.contains("not_subscribed") {
            return true
        }

        if let errorCode = wiredErrorCode(error), errorCode == 6 {
            return true
        }

        return false
    }

    func isPermissionDeniedError(_ error: Error) -> Bool {
        if let errorName = wiredErrorName(error), errorName.contains("permission_denied") {
            return true
        }

        if let errorCode = wiredErrorCode(error), errorCode == 57 {
            return true
        }

        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            let messageText = (message.string(forField: "wired.error.string") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return messageText.contains("permission_denied") || messageText.contains("permission denied")
        }

        if let wiredError = error as? WiredError {
            let messageText = wiredError.message
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return messageText.contains("permission_denied") || messageText.contains("permission denied")
        }

        return false
    }

    func wiredErrorName(_ error: Error) -> String? {
        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            return message.string(forField: "wired.error.string")?.lowercased()
        }

        if let wiredError = error as? WiredError {
            return wiredError.message.lowercased()
        }

        return nil
    }

    func wiredErrorCode(_ error: Error) -> UInt32? {
        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            return message.uint32(forField: "wired.error")
        }

        return nil
    }

    func normalizedRemotePath(_ path: String) -> String {
        if path == "/" { return "/" }
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return "/" }
        return "/" + trimmed
    }

    func isInsideSyncTree(_ path: String) -> Bool {
        let normalizedPath = normalizedRemotePath(path)
        let items = columns.flatMap(\.items) + treeChildrenByPath.values.flatMap { $0 }

        for item in items where item.type == .sync {
            let syncPath = normalizedRemotePath(item.path)
            if syncPath == "/" {
                if normalizedPath != "/" { return true }
                continue
            }
            if normalizedPath != syncPath && normalizedPath.hasPrefix(syncPath + "/") {
                return true
            }
        }

        return false
    }

    func withFileNetworkActivity<T>(_ operation: () async throws -> T) async rethrows -> T {
        fileNetworkActivityCount += 1
        defer {
            fileNetworkActivityCount = max(0, fileNetworkActivityCount - 1)
        }
        return try await operation()
    }

    func isDeniedPath(_ path: String) -> Bool {
        deniedDirectoryPaths.contains(normalizedRemotePath(path))
    }

    func handleSelection(
        _ newID: UUID?,
        in index: Int,
        onColumnAppended: @escaping (FileColumn) -> Void
    ) {
        guard columns.indices.contains(index) else { return }

        // 1️⃣ mettre à jour la sélection
        columns[index].selection = newID

        // 2️⃣ supprimer les colonnes à droite
        columns = Array(columns.prefix(index + 1))
        Task { @MainActor in
            await self.syncDirectorySubscriptions()
        }

        guard
            let id = newID,
            let item = columns[index].items.first(where: { $0.id == id }),
            item.type.isDirectoryLike
        else {
            if let id = newID,
               let selected = columns[index].items.first(where: { $0.id == id }) {
                treeSelectionPath = selected.path
                Task { @MainActor in
                    await self.expandTreeAncestors(for: selected.path, includeSelf: false)
                }
            } else {
                treeSelectionPath = columns[index].path
                Task { @MainActor in
                    await self.expandTreeAncestors(for: columns[index].path, includeSelf: true)
                }
            }
            return
        }

        treeSelectionPath = item.path

        Task {
            let columnID = columns[index].id
            let newColumn = await loadColumn(for: item) { [weak self] column in
                guard let self, columns.count == index + 1, columns[index].id == columnID, columns[index].selection == id else { return false }
                // Nothing beside for an empty folder: the preview stays next to the column in use.
                return !column.items.isEmpty
            }

            if let column = newColumn { onColumnAppended(column) }
            await self.expandTreeAncestors(for: item.path, includeSelf: true)
        }
    }

    @MainActor
    func expandTreeAncestors(for path: String, includeSelf: Bool) async {
        let normalized = normalizedRemotePath(path)
        expandedTreePaths.insert("/")
        guard normalized != "/" else { return }

        let components = normalized
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }

        var current = ""
        let maxIndex = includeSelf ? components.count - 1 : max(components.count - 2, -1)
        guard maxIndex >= 0 else { return }

        for (idx, component) in components.enumerated() where idx <= maxIndex {
            current += "/" + component
            expandedTreePaths.insert(current)
            await ensureTreeChildren(for: current)
        }
    }
}
