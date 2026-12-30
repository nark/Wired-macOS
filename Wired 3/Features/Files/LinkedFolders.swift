//
//  LinkedFolders.swift
//  Wired 3
//
//  The folders shared between linked servers: those of another one, read here, and those of this one, read there.
//

import AppKit
import SwiftUI
import WiredSwift

extension FileItem {
    /// The folder that holds all that a linked server shares.
    var isLinkedRoot: Bool { origin != nil && path.split(separator: "/").count == 1 }

    /// On screen, that folder has the name of its server, unless the administrator chose another one.
    var displayName: String {
        guard isLinkedRoot, let origin else { return name }
        let given = "Shared by " + origin.replacingOccurrences(of: "/", with: "-")
        guard name == given || name.hasPrefix(given + " (") else { return name }
        return origin + name.dropFirst(given.count)
    }

    /// Its name on this Mac, once downloaded.
    var localName: String {
        let shown = displayName.replacingOccurrences(of: "/", with: "-")
        return shown.isEmpty || shown.hasPrefix(".") ? name : shown
    }

    /// The board messages rename it, hide it and say who sees it: boards, chats and folders go together.
    @MainActor func linkedBoard(in runtime: ConnectionRuntime) -> Board {
        let path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let board = runtime.boardsByPath[path] { return board }
        let board = Board(path: path, readable: true, writable: false)
        board.origin = origin
        return board
    }

    mutating func applyFederation(_ message: P7Message) {
        origin = message.string(forField: "wired.federation.origin")
        isAvailable = message.bool(forField: "wired.federation.available") ?? true
        sharedWith = (message.stringList(forField: "wired.federation.shared_with") ?? []).filter { !$0.isEmpty }
    }
}

/// Before sharing a folder: one closed to some is shared all the same, a drop box never is.
enum FolderReaders {
    case everyone, some, dropBox

    init(_ folder: FileItem) {
        guard folder.type.isManagedAccessType else { self = .everyone; return }
        let isDropBox = (folder.everyoneWrite && !folder.everyoneRead) || (!folder.group.isEmpty && folder.groupWrite && !folder.groupRead)
        self = isDropBox ? .dropBox : folder.everyoneRead ? .everyone : .some
    }
}

/// Why another server did not give a file or a folder; nil for an error of this one.
enum LinkedFileError {
    static func isAway(_ message: P7Message) -> Bool { LinkedServerError(message) == .unreachable }

    static func sentence(for message: P7Message, from origin: String, isDownload: Bool = false) -> String? {
        if isAway(message) {
            return String(format: isDownload ? String(localized: "%@ cannot be reached. What was received is kept: start again later.")
                : String(localized: "%@ cannot be reached at the moment."), origin)
        }
        guard message.enumeration(forField: "wired.error").flatMap({ spec.errorsByID[Int($0)]?.name }) == "wired.error.file_not_found" else { return nil }
        return String(format: String(localized: "This was deleted on %@, or is no longer shared."), origin)
    }
}

extension FilesViewModel {
    private var topLevelItems: [FileItem] {
        let shown = (treeChildrenByPath["/"] ?? []) + (columns.first { $0.path == "/" }?.items ?? [])
        // The results of a search take the place of what was shown.
        return isSearchMode ? shown + topLevelItemsBeforeSearch : shown
    }

    /// The folder of the linked server something is in, or is. By its place: folders made up from a path do not know it.
    func linkedRoot(of path: String) -> FileItem? {
        guard let first = path.split(separator: "/").first else { return nil }
        let root = "/" + first
        return topLevelItems.first { $0.origin != nil && normalizedRemotePath($0.path) == root }
    }

    func isFromLinkedServer(_ item: FileItem) -> Bool { item.origin != nil || linkedRoot(of: item.path) != nil }

    /// Whether this folder of this server is the one that was shared: what it holds is read elsewhere too, and says it nowhere.
    func isSharedFolder(_ item: FileItem) -> Bool {
        guard item.type.isDirectoryLike, item.origin == nil, !item.sharedWith.isEmpty else { return false }
        return currentItem(path: (item.path as NSString).deletingLastPathComponent)?.sharedWith != item.sharedWith
    }

    /// A path as people read it.
    func displayPath(_ path: String) -> String {
        guard let root = linkedRoot(of: path) else { return path }
        return (["", root.displayName] + path.split(separator: "/").dropFirst().map(String.init)).joined(separator: "/")
    }

    /// Whose these files are, or who else reads them.
    func linkedLine(for path: String) -> (text: String, tooltip: String)? {
        if let root = linkedRoot(of: path), let origin = root.origin {
            return (String(format: root.isAvailable ? String(localized: "Shared by %@.") : String(localized: "%@ is away."), origin), "")
        }
        let servers = currentItem(path: path)?.sharedWith ?? []
        return ReadElsewhere.line(servers).map { ($0, ReadElsewhere.tooltip(servers)) }
    }

    /// The server only says of its folder that it is away, or back: what is shown of it follows.
    func spreadAvailability() {
        for root in topLevelItems where root.origin != nil {
            let isBelow = { (item: FileItem) in
                item.isAvailable != root.isAvailable && item.path != root.path && self.isSameOrDescendant(item.path, of: root.path)
            }
            for index in columns.indices where columns[index].items.contains(where: isBelow) {
                for row in columns[index].items.indices where isBelow(columns[index].items[row]) {
                    columns[index].items[row].isAvailable = root.isAvailable
                }
            }
            for (path, items) in treeChildrenByPath where items.contains(where: isBelow) {
                treeChildrenByPath[path] = items.map { item in
                    var item = item
                    if isBelow(item) { item.isAvailable = root.isAvailable }
                    return item
                }
                treeViewRevision &+= 1
            }
        }
    }

    /// An error of another server, in words that name it.
    func inWords(_ error: Error, about path: String) -> Error {
        guard case AsyncConnectionError.serverError(let message) = error, let origin = linkedRoot(of: path)?.origin,
              let sentence = LinkedFileError.sentence(for: message, from: origin) else { return error }
        return WiredError(withTitle: origin, message: sentence)
    }
}

/// In the bar below the files, which is always there: a line that comes and goes with the selection would move the list.
struct LinkedFolderLine: View {
    @ObservedObject var files: FilesViewModel
    let path: String

    var body: some View {
        if let line = files.linkedLine(for: path) {
            Label(line.text, systemImage: files.linkedRoot(of: path) == nil ? ReadElsewhereMark.symbol : "link")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(line.tooltip.isEmpty ? line.text : line.tooltip)
                .frame(maxWidth: 320, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
    }
}

// MARK: - The menu of a folder

struct FileMenuAction {
    let title: String
    let symbol: String
    let perform: () -> Void
}

private final class FileMenuActionItem: NSMenuItem {
    private let perform: () -> Void

    init(_ action: FileMenuAction) {
        perform = action.perform
        super.init(title: action.title, action: #selector(run), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func run() { perform() }
}

extension NSMenu {
    /// What concerns linked servers, at the end of the menu of the files.
    func showLinkedActions(_ actions: [FileMenuAction]) {
        for item in items where item is FileMenuActionItem || item.tag == Self.linkedSeparatorTag { removeItem(item) }
        guard !actions.isEmpty else { return }
        let separator = NSMenuItem.separator()
        separator.tag = Self.linkedSeparatorTag
        addItem(separator)
        for action in actions { addItem(FileMenuActionItem(action)) }
    }

    private static var linkedSeparatorTag: Int { 94_001 }
}

extension NSTableCellView {
    /// The discreet mark of the folder of a linked server, greyed with all it holds while that server is away; or of a
    /// folder of this one that linked servers read.
    func showLink(of item: FileItem, isShared: Bool, in icon: NSImageView?) {
        alphaValue = item.isAvailable ? 1 : 0.45
        if isShared, let line = ReadElsewhere.line(item.sharedWith) {
            toolTip = [toolTip, line, ReadElsewhere.tooltip(item.sharedWith)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            // The state of a synchronised folder keeps its place.
            guard item.type != .sync else { return }
            icon?.isHidden = false
            icon?.contentTintColor = .secondaryLabelColor
            icon?.image = NSImage(systemSymbolName: ReadElsewhereMark.symbol, accessibilityDescription: line)
        }
        guard item.isLinkedRoot, let origin = item.origin else { return }
        icon?.isHidden = false
        icon?.contentTintColor = .secondaryLabelColor
        icon?.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        toolTip = String(format: item.isAvailable ? String(localized: "Shared by %@") : String(localized: "%@ is away."), origin)
    }
}

/// The windows of that menu.
struct LinkedFolderSheets: ViewModifier {
    @Environment(ConnectionRuntime.self) private var runtime
    @Binding var toShare: FileItem?
    @Binding var toRename: FileItem?
    @Binding var toEditPermissions: FileItem?
    @Binding var toHide: FileItem?

    func body(content: Content) -> some View {
        content
            .sheet(item: $toShare) { folder in ShareBoardView(place: .folder(folder)).environment(runtime) }
            .sheet(item: $toRename) { folder in
                BoardPathActionView(title: "Rename", actionLabel: "Rename", initialPath: folder.displayName, fieldTitle: "Name") { name in
                    try await runtime.moveBoardTree(from: folder.linkedBoard(in: runtime).path, to: name, isRename: true)
                }
                .environment(runtime)
            }
            .sheet(item: $toEditPermissions) { folder in
                EditBoardPermissionsView(board: folder.linkedBoard(in: runtime)).environment(runtime)
            }
            .stopShowingConfirmation($toHide, title: \.displayName) { folder in
                Task {
                    do { try await runtime.deleteBoard(path: folder.linkedBoard(in: runtime).path) } catch { runtime.lastError = error }
                }
            }
    }
}
