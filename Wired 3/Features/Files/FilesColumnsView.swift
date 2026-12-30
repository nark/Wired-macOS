import SwiftUI
import WiredSwift

struct FilesColumnsView: View {
    let connectionID: UUID
    let selectedItem: FileItem?

    @ObservedObject var filesViewModel: FilesViewModel
    @EnvironmentObject private var transfers: TransferManager
    @Environment(\.colorScheme) private var colorScheme

    let onRequestCreateFolder: (FileItem) -> Void
    let onPrimarySelectionChange: (String?) -> Void
    let onSelectionItemsChange: ([FileItem]) -> Void
    let onRequestUploadInDirectory: (FileItem) -> Void
    let onRequestDeleteSelection: ([FileItem]) -> Void
    let onRequestDownloadSelection: ([FileItem]) -> Void
    let onRequestGetInfo: (FileItem) -> Void
    /// Talks about a file or a folder in a chat or a private message.
    var onRequestChat: ((FileItem) -> Void)? = nil
    var onRequestCopyLink: ((FileItem) -> Void)? = nil
    let onRequestSyncNow: (FileItem) -> Void
    let onRequestActivateSync: (FileItem) -> Void
    let onRequestDeactivateSync: (FileItem) -> Void
    let syncPairStatusForItem: (FileItem) -> SyncPairStatusDisplay
    let syncPairExistsForItem: (FileItem) -> Bool
    let syncPairStatusVersion: Int
    let canSetFileType: Bool
    let canGetInfoForItem: (FileItem) -> Bool
    let canDownloadForItem: (FileItem) -> Bool
    let canDeleteForItem: (FileItem) -> Bool
    let canUploadToDirectory: (FileItem) -> Bool
    let canCreateFolderInDirectory: (FileItem) -> Bool
    let canDropRemoteItem: (String, FileItem, Bool) -> Bool
    let canSetLabel: Bool
    var linkedActionsForItem: (FileItem) -> [FileMenuAction] = { _ in [] }
    var isSharedFolder: (FileItem) -> Bool = { _ in false }
    let onRequestSetLabel: ([FileItem], FileLabelValue) -> Void
    let onUploadURLs: ([URL], FileItem) -> Void
    let onMoveRemoteItem: (_ sourcePath: String, _ destinationDirectory: FileItem, _ link: Bool) async throws -> Void

    @State private var columnWidths: [UUID: CGFloat] = [:]
    @State private var multiSelectionPathsByColumn: [UUID: Set<String>] = [:]
    @State private var previewWidth: CGFloat = 320
#if os(macOS)
    @State private var navigator = ColumnsNavigator()
    @State private var activeColumnID: UUID?
#endif

    private var platformBackgroundColor: Color {
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color(.secondarySystemBackground)
        #endif
    }

    var body: some View {
        ScrollView(.horizontal) {
            ScrollViewReader { proxy in
                HStack(spacing: 0) {
                    ForEach(Array(filesViewModel.columns.enumerated()), id: \.element.id) { index, column in
                        columnView(column, at: index, proxy: proxy)
                        ColumnResizeHandle(width: binding(for: column.id))
                    }

                    FilePreviewColumn(
                        selectedItem: selectedItem,
                        syncPairStatusForItem: syncPairStatusForItem,
                        syncPairExistsForItem: syncPairExistsForItem
                    )
                    .frame(width: previewWidth)

                    ColumnResizeHandle(width: $previewWidth)
                }
                .onAppear {
                    previewWidth = min(max(previewWidth, 240), 620)
                }
                .onChange(of: filesViewModel.columns.count) { _, _ in
                    syncColumnSelections()
                    notifySelectionItemsChanged()
#if !os(macOS)
                    guard let last = filesViewModel.columns.last else { return }
                    Task { @MainActor in
                        await Task.yield()
                        withAnimation(.smooth) {
                            proxy.scrollTo(last.id, anchor: .trailing)
                        }
                    }
#endif
                }
#if os(macOS)
                // The last column itself, not how many there are: one may take the place of another.
                .onChange(of: filesViewModel.columns.last?.id, initial: true) {
                    revealActiveColumn()
                }
                .onChange(of: columnWidths) { revealActiveColumn() }
#endif
            }
        }
        .background(colorScheme == .light ? Color.white : platformBackgroundColor)
        .onAppear {
            notifySelectionItemsChanged()
        }
    }

#if os(macOS)
    /// Shows the column in use, and what its selection opens.
    private func revealActiveColumn() {
        // Once laid out: a column that has just been added has no place yet.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(20))
            let columns = filesViewModel.columns
            guard !columns.isEmpty else { return }
            // Without a column in use (a path opened from elsewhere), the one that holds the last selection.
            let index = columns.firstIndex { $0.id == activeColumnID }
                ?? columns.lastIndex { $0.selection != nil } ?? columns.count - 1
            navigator.reveal(columns[index].id, next: columns.indices.contains(index + 1) ? columns[index + 1].id : nil)
        }
    }

    private func move(from columnID: UUID, by step: Int) {
        let columns = filesViewModel.columns
        guard let index = columns.firstIndex(where: { $0.id == columnID }), columns.indices.contains(index + step) else { return }
        let target = columns[index + step]
        if step < 0 {
            // The folder on the left is the selection again, and what it holds stays in sight.
            filesViewModel.leaveColumn(at: index)
            multiSelectionPathsByColumn[columnID] = nil
            let selected = target.items.first { $0.id == target.selection }
            onPrimarySelectionChange(selected?.path)
            notifySelectionItemsChanged()
        }
        activeColumnID = target.id
        navigator.focus(target.id)
        if step > 0 { navigator.selectFirstRow(of: target.id) }
        revealActiveColumn()
    }
#endif

    private func columnView(_ column: FileColumn, at index: Int, proxy: ScrollViewProxy) -> some View {
#if os(macOS)
        return AppKitFileColumnTableView(
            bookmarkID: connectionID,
            quickLookConnection: filesViewModel.activeConnection,
            transferManager: transfers,
            onDownloadTransferError: { item, message in
                filesViewModel.error = WiredError(
                    withTitle: "Download Error",
                    message: "Unable to download \"\(item.name)\":\n\(message)"
                )
            },
            column: column,
            selectedPaths: selectionPaths(for: column),
            onSelectionChange: { paths, primaryPath in
                activeColumnID = column.id
                multiSelectionPathsByColumn[column.id] = paths
                onPrimarySelectionChange(primaryPath)
                // One item opens beside; none, or several, close what the previous one had opened.
                let opened = paths.count == 1 ? column.items.first(where: { $0.path == primaryPath }) : nil
                filesViewModel.selectColumnItem(id: opened?.id, at: index, onColumnAppended: { _ in })
                notifySelectionItemsChanged()
                revealActiveColumn()
            },
            onDownloadSingleFile: { item in
                guard canDownloadForItem(item) else { return }
                onRequestDownloadSelection([item])
            },
            onUploadURLs: onUploadURLs,
            onMoveRemoteItem: onMoveRemoteItem,
            onRequestCreateFolder: onRequestCreateFolder,
            onRequestUploadInDirectory: onRequestUploadInDirectory,
            onRequestDeleteSelection: onRequestDeleteSelection,
            onRequestDownloadSelection: onRequestDownloadSelection,
            onRequestGetInfo: onRequestGetInfo,
            onRequestChat: onRequestChat,
            onRequestCopyLink: onRequestCopyLink,
            onRequestSyncNow: onRequestSyncNow,
            onRequestActivateSync: onRequestActivateSync,
            onRequestDeactivateSync: onRequestDeactivateSync,
            syncPairStatusForItem: syncPairStatusForItem,
            syncPairExistsForItem: syncPairExistsForItem,
            syncPairStatusVersion: syncPairStatusVersion,
            canSetFileType: canSetFileType,
            canGetInfoForItem: canGetInfoForItem,
            canDownloadForItem: canDownloadForItem,
            canDeleteForItem: canDeleteForItem,
            canUploadToDirectory: canUploadToDirectory,
            canCreateFolderInDirectory: canCreateFolderInDirectory,
            canDropRemoteItem: canDropRemoteItem,
            canSetLabel: canSetLabel,
            linkedActionsForItem: linkedActionsForItem,
            isSharedFolder: isSharedFolder,
            isFromLinkedServer: { filesViewModel.isFromLinkedServer($0) },
            onRequestSetLabel: onRequestSetLabel,
            savedScrollOffset: filesViewModel.columnScrollOffsets[column.id] ?? 0,
            onScrollOffsetChange: { filesViewModel.columnScrollOffsets[column.id] = $0 },
            onDesiredWidthChange: { desired in
                let clamped = min(max(desired, 180), 620)
                if abs((columnWidths[column.id] ?? 240) - clamped) > 2 {
                    columnWidths[column.id] = clamped
                }
            },
            navigator: navigator,
            onMove: { move(from: column.id, by: $0) },
            onActivate: {
                activeColumnID = column.id
                revealActiveColumn()
            }
        )
        .frame(width: width(for: column))
        .background(Color.clear)
        .id(column.id)
#else
        let onAppend: (FileColumn) -> Void = { appended in
            proxy.scrollTo(appended.id, anchor: .trailing)
        }
        return List(column.items, id: \.path) { item in
            Button {
                let paths: Set<String> = [item.path]
                multiSelectionPathsByColumn[column.id] = paths
                onPrimarySelectionChange(item.path)
                notifySelectionItemsChanged()

                if item.type.isDirectoryLike {
                    filesViewModel.selectColumnItem(
                        id: item.id,
                        at: index,
                        onColumnAppended: onAppend
                    )
                }
            } label: {
                HStack(spacing: 8) {
                    FinderFileIconView(item: item, size: 16)
                    Text(item.name)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
        .frame(width: width(for: column))
        .background(Color.clear)
        .id(column.id)
#endif
    }

    private func width(for column: FileColumn) -> CGFloat {
        min(max(columnWidths[column.id] ?? 240, 180), 620)
    }

    private func binding(for id: UUID) -> Binding<CGFloat> {
        Binding(
            get: { min(max(columnWidths[id] ?? 240, 180), 620) },
            set: { columnWidths[id] = min(max($0, 180), 620) }
        )
    }

    private func syncColumnSelections() {
        var next: [UUID: Set<String>] = [:]
        for column in filesViewModel.columns {
            let existing = multiSelectionPathsByColumn[column.id] ?? []
            let validPaths = Set(column.items.map(\.path))
            let kept = existing.intersection(validPaths)
            if !kept.isEmpty {
                next[column.id] = kept
            } else if let selection = column.selection,
                      let selected = column.items.first(where: { $0.id == selection }) {
                next[column.id] = [selected.path]
            }
        }
        multiSelectionPathsByColumn = next
    }

    private func notifySelectionItemsChanged() {
        onSelectionItemsChange(Self.selectedItems(in: filesViewModel.columns, paths: selectionPaths(for:)))
    }

    /// What is selected, for the toolbar: the selection of the last column that has one. The items
    /// selected before it are only the folders that lead there.
    static func selectedItems(in columns: [FileColumn], paths: (FileColumn) -> Set<String>) -> [FileItem] {
        for column in columns.reversed() {
            let selected = paths(column)
            let items = column.items.filter { selected.contains($0.path) }
            if !items.isEmpty { return items }
        }
        return []
    }

    private func selectionPaths(for column: FileColumn) -> Set<String> {
        if let stored = multiSelectionPathsByColumn[column.id], !stored.isEmpty {
            return stored
        }
        guard let selection = column.selection,
              let selected = column.items.first(where: { $0.id == selection }) else {
            return []
        }
        return [selected.path]
    }
}
