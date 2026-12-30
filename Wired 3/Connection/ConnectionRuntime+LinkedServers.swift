//
//  ConnectionRuntime+LinkedServers.swift
//  Wired 3
//
//  The servers linked with this one, as its administrators manage them, and the boards they share.
//

import Foundation
import WiredSwift

extension Notification.Name {
    /// A server accepted an invitation of this one: `object` is the `LinkedServer`, `connectionID` says where.
    static let wiredInvitationAccepted = Notification.Name("wiredInvitationAccepted")
}

extension ConnectionRuntime {
    // MARK: - Administration

    /// Wired 3.6, and an account that may change the settings.
    var canManageLinkedServers: Bool {
        status == .connected && hasPrivilege("wired.account.settings.set_settings") && serverSupports("wired.federation.list_links")
    }

    /// Asks for the links and the invitations again.
    func refreshLinkedServers() async {
        guard canManageLinkedServers else {
            linkedServers = nil
            pendingInvitations = []
            return
        }
        linkedServersRequest += 1
        let request = linkedServersRequest
        do {
            let links = try await linkedServerReplies("wired.federation.list_links").compactMap(LinkedServer.init)
            let invitations = try await linkedServerReplies("wired.federation.list_invitations").compactMap(PendingInvitation.init)
            // A later request has a later answer.
            guard request == linkedServersRequest, status == .connected else { return }
            let left = Set(invitations.map(\.id))
            let accepted = LinkedServer.justAccepted(before: linkedServers, after: links,
                                                     usedInvitation: pendingInvitations.contains { !left.contains($0.id) })
            linkedServers = links.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            pendingInvitations = invitations.sorted { $0.created > $1.created }
            for server in accepted {
                NotificationCenter.default.post(name: .wiredInvitationAccepted, object: server, userInfo: ["connectionID": id])
            }
        } catch {
            // What was known stays; asked again at the next change, or when the page is shown.
        }
    }

    private func linkedServerReplies(_ name: String, _ fill: (P7Message) -> Void = { _ in }) async throws -> [P7Message] {
        let message = P7Message(withName: name, spec: spec)
        fill(message)
        var replies: [P7Message] = []
        for try await reply in try requireAsyncConnection().sendAndWaitMany(message) {
            replies.append(reply)
            // It is alone, and does not say it is the last one.
            if ["wired.federation.invitation", "wired.federation.board_shares", "wired.federation.chat_shares", "wired.federation.folder_shares"].contains(reply.name) { break }
        }
        return replies
    }

    func createInvitation(address: ServerAddress) async throws -> NewInvitation {
        let replies = try await linkedServerReplies("wired.federation.create_invitation") {
            $0.addParameter(field: "wired.federation.address", value: address.description)
        }
        guard let invitation = replies.first.flatMap(NewInvitation.init) else { throw AsyncConnectionError.notConnected }
        Task { await refreshLinkedServers() }
        return invitation
    }

    func cancelInvitation(_ invitation: PendingInvitation) async throws {
        defer { Task { await refreshLinkedServers() } }
        _ = try await linkedServerReplies("wired.federation.cancel_invitation") {
            $0.addParameter(field: "wired.federation.invitation", value: invitation.id)
        }
    }

    /// May take more than a minute: the other server calls this one back.
    func acceptInvitation(_ text: String, address: ServerAddress) async throws {
        _ = try await linkedServerReplies("wired.federation.accept_invitation") {
            $0.addParameter(field: "wired.federation.code", value: text)
            $0.addParameter(field: "wired.federation.address", value: address.description)
        }
        await refreshLinkedServers()
    }

    func unlink(_ server: LinkedServer) async throws {
        defer { Task { await refreshLinkedServers() } }
        _ = try await linkedServerReplies("wired.federation.unlink") { $0.addParameter(field: "wired.federation.link", value: server.id) }
    }

    /// Shows what it shares to the users of this server, or no longer.
    func show(_ server: LinkedServer, _ isShown: Bool = true) async throws {
        defer { Task { await refreshLinkedServers() } }
        _ = try await linkedServerReplies("wired.federation.show_link") {
            $0.addParameter(field: "wired.federation.link", value: server.id)
            $0.addParameter(field: "wired.federation.shown", value: isShown)
        }
    }

    // MARK: - Sharing a board

    /// The boards of this server can be shared once another one is linked.
    func canShareWithLinkedServers(_ board: Board?) -> Bool {
        guard canManageLinkedServers, linkedServers?.isEmpty == false else { return false }
        return board.map { !$0.isFromLinkedServer } ?? true
    }

    /// The links a board or a chat is itself shared with, and whether their users may write in it.
    func shares(of place: SharedPlace) async throws -> (links: Set<String>, writable: Bool) {
        let replies = try await linkedServerReplies("wired.federation.get_shares") { place.write(to: $0) }
        let links = Set((replies.first?.stringList(forField: "wired.federation.links") ?? []).filter { !$0.isEmpty }.map { $0.uppercased() })
        return (links, replies.first?.bool(forField: "wired.federation.writable") ?? false)
    }

    func setShares(of place: SharedPlace, with links: Set<String>, writable: Bool) async throws {
        _ = try await linkedServerReplies("wired.federation.set_shares") {
            place.write(to: $0)
            $0.addParameter(field: "wired.federation.links", value: links.sorted())
            if case .folder = place { return }
            $0.addParameter(field: "wired.federation.writable", value: writable)
        }
        await refreshLinkedServers()
    }

    var canShareFolders: Bool { canShareWithLinkedServers(nil) && serverSupports("wired.federation.folder_shares") }

    /// The server allows it to nobody, for this place.
    func isRefused(_ error: Error) -> Bool {
        guard case AsyncConnectionError.serverError(let message) = error else { return false }
        return message.enumeration(forField: "wired.error").flatMap { spec.errorsByID[Int($0)]?.name } == "wired.error.permission_denied"
    }

    /// Who may read a folder here, when the account may ask.
    func readers(of folder: FileItem) async -> FolderReaders {
        guard folder.type.isManagedAccessType, let connection = try? requireAsyncConnection(),
              let info = try? await FileService().getFileInfo(path: folder.path, connection: connection) else { return .everyone }
        return FolderReaders(info)
    }

    /// Whether every user may read each of these boards; those the account may not ask about are left out.
    func areReadableByAll(_ paths: [String]) async -> [String: Bool] {
        guard hasPrivilege("wired.account.board.get_board_info") else { return [:] }
        for path in paths { try? await getBoardInfo(path: path) }
        // The answers are applied as they come, just after these requests end.
        try? await Task.sleep(for: .milliseconds(50))
        return Dictionary(paths.compactMap { path in board(path: path).map { (path, $0.everyoneRead) } }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Reading what is shared

    func isFromLinkedServer(_ thread: BoardThread) -> Bool {
        board(path: thread.boardPath)?.isFromLinkedServer ?? (thread.authorServer != nil)
    }

    /// A path as people read it: what comes from another server is named in their language.
    func displayPath(_ path: String) -> String {
        let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
        guard let first = parts.first, let root = boardsByPath[first], root.isFromLinkedServer else { return path }
        return ([root.displayName] + parts.dropFirst()).joined(separator: "/")
    }

    /// A board given by the server: in the first list, or later.
    func receiveBoard(from message: P7Message) {
        guard let path = message.string(forField: "wired.board.board") else { return }
        let sharedWith = message.stringList(forField: "wired.federation.shared_with")?.filter { !$0.isEmpty } ?? []
        if let board = boardsByPath[path] {
            // Said again: what may have changed since.
            board.readable = message.bool(forField: "wired.board.readable") ?? board.readable
            board.writable = message.bool(forField: "wired.board.writable") ?? board.writable
            board.sharedWith = sharedWith
            board.isAvailable = message.bool(forField: "wired.federation.available") ?? board.isAvailable
            return
        }
        let board = Board(path: path, readable: message.bool(forField: "wired.board.readable") ?? true,
                          writable: message.bool(forField: "wired.board.writable") ?? false)
        board.sharedWith = sharedWith
        board.origin = message.string(forField: "wired.federation.origin")
        board.isAvailable = message.bool(forField: "wired.federation.available") ?? true
        appendBoard(board)
        guard board.isFromLinkedServer else { return }
        if board.isLinkedRoot { rootArrived(board) }
        // The threads of a new board of this server come one by one; those of a shared one are there already.
        if boardsLoaded {
            board.threadsLoaded = board.isLinkedRoot
            loadThreadsOfNewSharedBoards()
        }
    }

    /// Asks for the boards again without emptying the page: what is being read or written stays. For
    /// a change of permissions, or of the servers that read them.
    func refreshBoards() async {
        guard boardsLoaded else {
            await reloadBoardsAndThreads()
            return
        }
        refreshesOfBoards += 1
        let refresh = refreshesOfBoards
        let known = Set(boardsByPath.keys)
        var listed: Set<String> = []
        do {
            let message = P7Message(withName: "wired.board.get_boards", spec: spec)
            for try await reply in try requireAsyncConnection().sendAndWaitMany(message) where reply.name == "wired.board.board_list" {
                guard let path = reply.string(forField: "wired.board.board") else { continue }
                receiveBoard(from: reply)
                listed.insert(path)
            }
        } catch {
            return
        }
        // A later request has a later answer.
        guard refresh == refreshesOfBoards else { return }
        for path in known.subtracting(listed).sorted().reversed() { removeBoard(path) }
        // The threads of a board this account may read from now on are there already.
        for path in listed.subtracting(known).sorted() {
            guard let board = boardsByPath[path], !board.isLinkedRoot else { continue }
            board.threadsLoaded = false
            await ensureThreadsLoaded(for: board)
        }
    }

    /// A shared board that is renamed goes and comes back under its new name.
    private func rootArrived(_ root: Board) {
        linkedRootPaths.insert(root.path)
        guard let origin = root.origin, let former = departedRoots.removeValue(forKey: origin), former != root.path else { return }
        pendingLinkedRootRemaps.append((from: former, to: root.path))
    }

    func removeBoard(_ path: String) {
        if let board = boardsByPath[path], board.isLinkedRoot, let origin = board.origin { departedRoots[origin] = path }
        for below in boardsByPath.keys where below == path || below.hasPrefix(path + "/") { boardsByPath.removeValue(forKey: below) }
        boards.removeAll { $0.path == path }
        for board in boardsByPath.values where board.children?.contains(where: { $0.path == path }) == true {
            board.children?.removeAll { $0.path == path }
        }
        connectionController.updateNotificationsBadge()
    }

    /// Several boards arrive at once: their threads are asked for together, a moment later.
    private func loadThreadsOfNewSharedBoards() {
        guard sharedThreadsTask == nil else { return }
        sharedThreadsTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self else { return }
            self.sharedThreadsTask = nil
            let waiting = self.boardsByPath.values.filter { $0.isFromLinkedServer && !$0.threadsLoaded }.sorted { $0.path < $1.path }
            for board in waiting where self.boardsByPath[board.path] === board { await self.ensureThreadsLoaded(for: board) }
        }
    }

    /// `wired.board.board_info_changed` about what a linked server shares: it speaks for all its boards.
    func applySharedBoardsChange(_ message: P7Message) {
        guard let path = message.string(forField: "wired.board.board") else { return }
        if message.bool(forField: "wired.board.readable") == false {
            removeBoard(path)
            return
        }
        guard let root = boardsByPath[path] else {
            // The account may read it from now on.
            Task { try? await getBoards() }
            return
        }
        let isAvailable = message.bool(forField: "wired.federation.available") ?? true
        let wasAvailable = root.isAvailable
        let branch = boardsByPath.values.filter { $0.path == path || $0.path.hasPrefix(path + "/") }
        for board in branch { board.isAvailable = isAvailable }
        guard isAvailable else { return }
        if !wasAvailable {
            // What was said during the cut was missed.
            for thread in branch.flatMap(\.threads) where thread.postsLoaded || thread.isUnreachable { thread.isStale = true }
        }
        Task {
            // Whether one may write there may have changed too.
            await self.refreshBoards()
            for board in branch where !board.isLinkedRoot { await self.refreshThreads(ofSharedBoard: board) }
        }
    }

    /// Brings the list of threads up to date without emptying it: what is being read stays on screen.
    private func refreshThreads(ofSharedBoard board: Board) async {
        guard boardsByPath[board.path] === board, let connection = try? requireAsyncConnection() else { return }
        let message = P7Message(withName: "wired.board.get_threads", spec: spec)
        message.addParameter(field: "wired.board.board", value: board.path)
        var listed: [String: P7Message] = [:]
        do {
            // Those that are new are added as the replies come, like any other.
            for try await reply in try connection.sendAndWaitMany(message) where reply.name == "wired.board.thread_list" {
                if let uuid = reply.uuid(forField: "wired.board.thread") { listed[uuid] = reply }
            }
        } catch {
            return
        }
        board.threads.removeAll { listed[$0.uuid] == nil }
        for thread in board.threads {
            guard let reply = listed[thread.uuid] else { continue }
            thread.apply(reply)
            refreshThreadUnreadState(for: thread, updateBadge: false)
        }
        board.threadsLoaded = true
        connectionController.updateNotificationsBadge()
    }

    // MARK: - Writing in what is shared

    enum PostChange: String { case edit, delete }

    func canOpenThread(in board: Board?) -> Bool { canWrite(in: board, "wired.account.board.add_threads") }

    func canAnswer(in board: Board?) -> Bool { canWrite(in: board, "wired.account.board.add_posts") }

    /// The server counts the rights of the account for its own boards; for those of another one it only says that
    /// writing is allowed there.
    private func canWrite(in board: Board?, _ privilege: String) -> Bool {
        guard let board, board.writable else { return false }
        return !board.isFromLinkedServer || hasPrivilege(privilege)
    }

    /// In a board of another server one only changes what is one's own: it is moderated there.
    func canChange(_ change: PostChange, isOwn: Bool, in thread: BoardThread) -> Bool {
        let mayChangeOwn = isOwn && hasPrivilege("wired.account.board.\(change.rawValue)_own_threads_and_posts")
        if isFromLinkedServer(thread) { return mayChangeOwn && board(path: thread.boardPath)?.writable == true }
        return mayChangeOwn || hasPrivilege("wired.account.board.\(change.rawValue)_all_threads_and_posts")
    }

    /// Sends what somebody writes, and says in words why another server did not take it.
    /// - Parameter holdsText: Something was written, which stays in its window.
    func sendToBoard(_ message: P7Message, _ board: Board?, holdsText: Bool = true) async throws {
        guard let origin = board?.origin else {
            if let response = try await send(message), response.name == "wired.error" { throw WiredError(message: response) }
            return
        }
        do {
            // Not through `send`, which only keeps the text of an error.
            if let response = try await connectionController.socketClient.send(message, on: id), response.name == "wired.error" {
                throw AsyncConnectionError.serverError(response)
            }
        } catch AsyncConnectionError.serverError(let response) {
            throw WiredError(withTitle: origin, message: sentence(for: response, from: origin, holdsText: holdsText))
        }
    }

    func sentence(for error: P7Message, from origin: String, holdsText: Bool) -> String {
        switch LinkedServerError(error) {
        case .unreachable:
            return String(format: holdsText ? String(localized: "%@ cannot be reached. Your text is kept.")
                : String(localized: "%@ cannot be reached at the moment."), origin)
        case .busy: return String(localized: "Too much was sent at once. Try again in a minute.")
        default: break
        }
        switch error.enumeration(forField: "wired.error").flatMap({ spec.errorsByID[Int($0)]?.name }) {
        case "wired.error.permission_denied": return String(format: String(localized: "%@ no longer allows this."), origin)
        case "wired.error.board_not_found", "wired.error.thread_not_found", "wired.error.post_not_found":
            return String(format: String(localized: "This was deleted on %@, or is no longer shared."), origin)
        default: return error.string(forField: "wired.error.string") ?? String(format: String(localized: "%@ did not accept it."), origin)
        }
    }

    // MARK: Publishing for the first time

    private static let publishedKey = "boards.publishedOn"

    /// What a board of another server is called in the settings: the name of its branch may change here.
    private func publishedName(of board: Board) -> String? {
        guard let origin = board.origin, let serverKey else { return nil }
        return [serverKey, origin, board.path.split(separator: "/").dropFirst().joined(separator: "/")].joined(separator: "|")
    }

    /// The server that will publish what is about to be written, when it has not been said yet for this board.
    func serverToConfirm(for board: Board?) -> String? {
        guard let board, let name = publishedName(of: board) else { return nil }
        return defaults.stringArray(forKey: Self.publishedKey)?.contains(name) == true ? nil : board.origin
    }

    func confirmPublishing(in board: Board?) {
        guard let board, let name = publishedName(of: board), serverToConfirm(for: board) != nil else { return }
        defaults.set((defaults.stringArray(forKey: Self.publishedKey) ?? []) + [name], forKey: Self.publishedKey)
    }

    // MARK: - Reactions

    /// The reactions of a thread of another server changed: it says so of the thread, not of each reaction.
    func refreshReactions(of thread: BoardThread, isOnScreen: Bool) {
        let posts = thread.posts.filter(\.reactionsLoaded)
        guard isOnScreen else {
            for post in posts { post.reactionsLoaded = false }
            return
        }
        Task { for post in posts { try? await getReactions(forPost: post) } }
    }
}

extension ConnectionController {
    /// The connected servers this user may link with others.
    @MainActor
    var runtimesThatCanLink: [ConnectionRuntime] { runtimeStores.filter(\.canManageLinkedServers) }

    /// Shows an invitation in Administration › Linked Servers, on a server.
    @MainActor
    func showInvitation(_ text: String, on runtime: ConnectionRuntime) {
        UserDefaults.standard.set(ServerSettingsCategory.linkedServers.rawValue, forKey: "serverSettingsSelectedCategory")
        requestedSelectionID = runtime.id
        activeConnectionID = runtime.id
        runtime.selectedTab = .settings
        runtime.invitationToAccept = text
    }
}

private extension SharedPlace {
    @MainActor func write(to message: P7Message) {
        switch self {
        case .board(let board): message.addParameter(field: "wired.board.board", value: board.path)
        case .chat(let chat): message.addParameter(field: "wired.chat.id", value: chat.id)
        case .folder(let folder): message.addParameter(field: "wired.file.path", value: folder.path)
        }
    }
}
