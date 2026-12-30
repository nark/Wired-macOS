//
//  BoardThread.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 01/03/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI
import WiredSwift

struct BoardSearchResult: Identifiable, Hashable {
    let boardPath: String
    let threadUUID: String
    let postUUID: String?
    let subject: String
    let nick: String
    /// The linked server its author is on; nil for somebody of this one.
    let authorServer: String?
    let postDate: Date
    let editDate: Date?
    let snippet: String

    var id: String {
        threadUUID + "|" + (postUUID ?? "thread")
    }

    init?(_ message: P7Message) {
        guard
            let boardPath = message.string(forField: "wired.board.board"),
            let threadUUID = message.uuid(forField: "wired.board.thread"),
            let subject = message.string(forField: "wired.board.subject"),
            let nick = message.string(forField: "wired.user.nick"),
            let postDate = message.date(forField: "wired.board.post_date"),
            let snippet = message.string(forField: "wired.board.snippet")
        else {
            return nil
        }

        self.boardPath = boardPath
        self.threadUUID = threadUUID
        self.postUUID = message.uuid(forField: "wired.board.post")
        self.subject = subject
        self.nick = nick
        self.authorServer = message.string(forField: "wired.federation.author")
        self.postDate = postDate
        self.editDate = message.date(forField: "wired.board.edit_date")
        self.snippet = snippet
    }
}

@Observable
@MainActor
final class BoardThread: Identifiable, Equatable, Hashable {
    let id: UUID = UUID()

    nonisolated static func == (lhs: BoardThread, rhs: BoardThread) -> Bool { lhs.id == rhs.id }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var uuid: String
    var boardPath: String
    var subject: String
    var nick: String
    /// The linked server its author is on; nil for somebody of this one.
    var authorServer: String?
    var postDate: Date
    var editDate: Date?
    var lastReplyDate: Date?
    var lastReplyUUID: String?
    var replies: Int
    var isOwn: Bool
    var isUnreadThread: Bool = false
    var unreadPostsCount: Int = 0
    /// Number of new reactions received from other users since this thread was last marked read.
    var unreadReactionCount: Int = 0
    /// Among what came since the thread was last read, something names the user.
    var hasUnreadMention = false

    /// Started by somebody the user hides: kept, but neither shown nor counted.
    var isHidden = false
    /// Who sent the replies that came during this session, and what was the last one before each.
    @ObservationIgnored var replyOrigins: [String: (nick: String, server: String?, before: String?)] = [:]
    @ObservationIgnored private var unreadReactionNicks: [String] = []

    var posts: [BoardPost] = []
    var visiblePosts: [BoardPost] { posts.filter { !$0.isHidden } }
    var postsLoaded: Bool = false
    /// The posts being received. Those on screen stay until all have arrived.
    @ObservationIgnored private var incoming: [BoardPost]?
    /// How many times the posts have been received whole.
    private(set) var loadCount = 0
    /// Something changed while nobody was looking: the posts are asked for again when it shows.
    var isStale = false
    /// The server it comes from did not answer when it was last asked for.
    var isUnreachable = false

    /// Emoji list of the thread-body's reactions — populated lazily after first open.
    var topReactionEmojis: [String] = []

    init(uuid: String,
         boardPath: String,
         subject: String,
         nick: String,
         postDate: Date,
         replies: Int = 0,
         isOwn: Bool = false) {
        self.uuid          = uuid
        self.boardPath     = boardPath
        self.subject       = subject
        self.nick          = nick
        self.postDate      = postDate
        self.replies       = replies
        self.isOwn         = isOwn
    }

    var author: String { LinkedAuthor.name(nick, from: authorServer) }

    var body: BoardPost? { posts.first { $0.isThreadBody } }

    func addUnreadReaction(by nick: String, isHidden: Bool) {
        unreadReactionNicks.append(nick)
        if !isHidden { unreadReactionCount += 1 }
    }

    func removeUnreadReaction(by nick: String, isHidden: Bool) {
        if let index = unreadReactionNicks.lastIndex(of: nick) { unreadReactionNicks.remove(at: index) }
        if !isHidden, unreadReactionCount > 0 { unreadReactionCount -= 1 }
    }

    func markReactionsRead(isHidden: (String) -> Bool) {
        unreadReactionNicks.removeAll { !isHidden($0) }
        unreadReactionCount = 0
    }

    func countUnreadReactions(isHidden: (String) -> Bool) {
        let count = unreadReactionNicks.reduce(0) { $0 + (isHidden($1) ? 0 : 1) }
        if unreadReactionCount != count { unreadReactionCount = count }
    }

    func beginReceiving(_ body: BoardPost) { incoming = [body] }

    /// One more post of the answer under way, or one that arrives by itself.
    func receive(_ post: BoardPost) {
        guard incoming?.contains(where: { $0.uuid == post.uuid }) == false else { return }
        incoming?.append(post)
    }

    /// Puts what has arrived on screen. A post already there is changed rather than replaced: the
    /// list keeps its place, and the post its reactions.
    func endReceiving() {
        if let incoming {
            let known = Dictionary(posts.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
            posts = incoming.map { new in
                guard let old = known[new.uuid] else { return new }
                old.update(from: new)
                return old
            }
        }
        incoming = nil
        postsLoaded = true
        loadCount += 1
    }

    func apply(_ message: P7Message) {
        if let v = message.string(forField: "wired.board.subject") { subject       = v }
        if let v = message.uint32(forField: "wired.board.replies") { replies       = Int(v) }
        if let v = message.date(forField: "wired.board.edit_date") { editDate      = v }
        if let v = message.date(forField: "wired.board.latest_reply_date") { lastReplyDate = v }
        if let v = message.uuid(forField: "wired.board.latest_reply") { lastReplyUUID = v }
    }
}
