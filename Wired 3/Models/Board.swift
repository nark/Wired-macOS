//
//  Board.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 01/03/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI
import WiredSwift

@Observable
@MainActor
final class Board: Identifiable, Equatable, Hashable {
    let id: UUID = UUID()

    nonisolated static func == (lhs: Board, rhs: Board) -> Bool { lhs.id == rhs.id }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var path: String
    var readable: Bool
    var writable: Bool
    /// The linked server it comes from, by name; nil for a board of this server.
    var origin: String?
    /// The linked servers that can read this board of ours, by name.
    var sharedWith: [String] = []
    /// That server can be reached.
    var isAvailable = true

    // Permissions (from board_info)
    var owner: String = ""
    var group: String = ""
    var ownerRead: Bool = false
    var ownerWrite: Bool = false
    var groupRead: Bool = false
    var groupWrite: Bool = false
    var everyoneRead: Bool = false
    var everyoneWrite: Bool = false

    var threads: [BoardThread] = []
    /// Without those of people the user hides.
    var visibleThreads: [BoardThread] { threads.filter { !$0.isHidden } }
    var threadsLoaded: Bool = false
    var children: [Board]?  // nil = leaf, [] = loaded empty, [...] = sub-boards

    var unreadPostsCount: Int {
        let threadsUnread = threads.reduce(0) { $0 + ($1.isHidden ? 0 : $1.unreadPostsCount + $1.unreadReactionCount) }
        let childrenUnread = (children ?? []).reduce(0) { $0 + $1.unreadPostsCount }
        return threadsUnread + childrenUnread
    }

    /// Threads with something new that names the user.
    var unreadMentionsCount: Int {
        threads.reduce(0) { $0 + ($1.hasUnreadMention && !$1.isHidden ? 1 : 0) } + (children ?? []).reduce(0) { $0 + $1.unreadMentionsCount }
    }

    var isFromLinkedServer: Bool { origin != nil }
    /// The board that holds all that a linked server shares.
    var isLinkedRoot: Bool { isFromLinkedServer && !path.contains("/") }

    /// Its name on screen. The server names in English what a linked server shares: in the user's
    /// language here, unless the administrator chose another name.
    var displayName: String {
        guard isLinkedRoot, let origin else { return name }
        let given = "Shared by " + origin.replacingOccurrences(of: "/", with: "-")
        guard name == given || name.hasPrefix(given + " (") else { return name }
        return String(format: String(localized: "Shared by %@"), origin) + name.dropFirst(given.count)
    }

    var name: String { (path as NSString).lastPathComponent }
    var parentPath: String { (path as NSString).deletingLastPathComponent }

    init(path: String, readable: Bool = true, writable: Bool = false) {
        self.path     = path
        self.readable = readable
        self.writable = writable
    }

    /// The permissions, for everyone: what this user may do is said elsewhere.
    func apply(_ message: P7Message) {
        if let v = message.string(forField: "wired.board.owner") { owner       = v }
        if let v = message.string(forField: "wired.board.group") { group       = v }
        if let v = message.bool(forField: "wired.board.owner.read") { ownerRead   = v }
        if let v = message.bool(forField: "wired.board.owner.write") { ownerWrite  = v }
        if let v = message.bool(forField: "wired.board.group.read") { groupRead   = v }
        if let v = message.bool(forField: "wired.board.group.write") { groupWrite  = v }
        if let v = message.bool(forField: "wired.board.everyone.read") { everyoneRead  = v }
        if let v = message.bool(forField: "wired.board.everyone.write") { everyoneWrite = v }
    }
}
