//
//  BoardReplyTests.swift
//  Wired 3Tests
//
//  A reply that arrives while its thread is not on screen.
//

import AppKit
import Foundation
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
struct BoardReplyTests {
    private let threadUUID = UUID().uuidString.lowercased(), other = UUID().uuidString.lowercased()

    private func makeController() -> (ConnectionController, ConnectionRuntime, BoardThread) {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        runtime.status = .connected
        controller.runtimeStores = [runtime]
        let board = Board(path: "Help")
        let thread = BoardThread(uuid: threadUUID, boardPath: "Help", subject: "A question", nick: "Léa", postDate: Date())
        thread.posts = [BoardPost(uuid: "thread-root-\(threadUUID)", threadUUID: threadUUID, text: "How?", nick: "Léa", postDate: Date(), isThreadBody: true)]
        thread.postsLoaded = true
        board.threads = [thread, BoardThread(uuid: other, boardPath: "Help", subject: "Another", nick: "Hugo", postDate: Date())]
        board.threadsLoaded = true
        runtime.boardsByPath["Help"] = board
        runtime.selectedTab = .boards
        runtime.selectedBoardPath = "Help"
        return (controller, runtime, thread)
    }

    /// What the server broadcasts when somebody else replies.
    private func reply(to uuid: String) -> P7Message {
        let message = P7Message(withName: "wired.board.thread_changed", spec: spec)
        message.addParameter(field: "wired.board.thread", value: uuid)
        message.addParameter(field: "wired.board.subject", value: "A question")
        message.addParameter(field: "wired.board.replies", value: UInt32(1))
        message.addParameter(field: "wired.board.latest_reply", value: UUID().uuidString.lowercased())
        message.addParameter(field: "wired.board.latest_reply_date", value: Date())
        return message
    }

    @Test
    func aReplyToAThreadOutOfSightMakesItLoadAgain() async throws {
        let (controller, runtime, thread) = makeController()
        runtime.selectedThreadUUID = other
        await controller.handleMessage(reply(to: threadUUID), connection: Connection(withSpec: spec), from: runtime.id)
        #expect(thread.replies == 1)
        #expect(thread.isStale)

        // The thread is opened: it does not stay with the posts it had.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        runtime.selectedThreadUUID = threadUUID
        window.contentView = NSHostingView(rootView: PostsDetailView(boardPath: "Help", threadUUID: threadUUID, highlightQuery: nil)
            .environment(runtime).environment(controller).environment(ErrorLogStore()).environment(ErrorToastCenter()))
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(30)); window.layoutIfNeeded() }
        #expect(!thread.isStale, "asked for again")
        #expect(thread.posts.count == 1, "and still readable while the answer comes")
    }

    /// A notification clicked while the boards are not on screen, or show another board or none.
    @Test(arguments: [nil, "Garden", "Help"] as [String?])
    func aNotificationOpensItsThread(from shown: String?) async throws {
        let (controller, runtime, thread) = makeController()
        let garden = Board(path: "Garden"), old = BoardThread(uuid: UUID().uuidString.lowercased(), boardPath: "Garden", subject: "Seeds", nick: "Hugo", postDate: Date())
        old.postsLoaded = true
        garden.threads = [old]
        garden.threadsLoaded = true
        runtime.boardsByPath["Garden"] = garden
        runtime.boards = [garden, try #require(runtime.boardsByPath["Help"])]
        runtime.boardsLoaded = true
        runtime.selectedBoardPath = shown
        runtime.selectedThreadUUID = shown.map { $0 == "Garden" ? old.uuid : other }
        runtime.selectedTab = .chats

        controller.open(NotificationTarget(connectionID: runtime.id, boardPath: "Help", threadUUID: threadUUID))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: BoardsView().environment(runtime).environment(controller).environment(ErrorLogStore()).environment(ErrorToastCenter()))
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(30)); window.layoutIfNeeded() }
        #expect(runtime.selectedBoardPath == "Help")
        #expect(runtime.selectedThreadUUID == thread.uuid)

        // The same with the boards already on screen.
        runtime.requestedBoardPost = BoardPostRequest(boardPath: "Garden", threadUUID: old.uuid, postUUID: nil)
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(30)); window.layoutIfNeeded() }
        #expect(runtime.selectedBoardPath == "Garden" && runtime.selectedThreadUUID == old.uuid)
    }

    /// Looked at in the boards, but another section of the window is shown.
    @Test
    func aReplyWhileAnotherSectionShowsIsNotMissed() async {
        let (controller, runtime, thread) = makeController()
        runtime.selectedThreadUUID = threadUUID
        runtime.selectedTab = .chats
        await controller.handleMessage(reply(to: threadUUID), connection: Connection(withSpec: spec), from: runtime.id)
        #expect(thread.isStale)
    }

    private func answer(_ controller: ConnectionController, _ runtime: ConnectionRuntime, body: String, posts: [(String, String)]) async {
        let head = P7Message(withName: "wired.board.thread", spec: spec)
        head.addParameter(field: "wired.board.thread", value: threadUUID)
        head.addParameter(field: "wired.board.text", value: body)
        await controller.handleMessage(head, connection: Connection(withSpec: spec), from: runtime.id)
        for (uuid, text) in posts {
            let post = P7Message(withName: "wired.board.post_list", spec: spec)
            post.addParameter(field: "wired.board.thread", value: threadUUID)
            post.addParameter(field: "wired.board.post", value: uuid)
            post.addParameter(field: "wired.board.text", value: text)
            post.addParameter(field: "wired.user.nick", value: "Hugo")
            post.addParameter(field: "wired.board.post_date", value: Date())
            await controller.handleMessage(post, connection: Connection(withSpec: spec), from: runtime.id)
        }
    }

    private func end(_ controller: ConnectionController, _ runtime: ConnectionRuntime) async {
        let done = P7Message(withName: "wired.board.post_list.done", spec: spec)
        done.addParameter(field: "wired.board.thread", value: threadUUID)
        await controller.handleMessage(done, connection: Connection(withSpec: spec), from: runtime.id)
    }

    /// The thread was emptied each time, and the list went back to its end.
    @Test
    func aThreadLoadedAgainKeepsItsPostsAndTheirReactions() async throws {
        let (controller, runtime, thread) = makeController()
        let kept = UUID().uuidString.lowercased(), gone = UUID().uuidString.lowercased(), new = UUID().uuidString.lowercased()
        await answer(controller, runtime, body: "How?", posts: [(kept, "Like this"), (gone, "No")])
        await end(controller, runtime)
        #expect(thread.posts.map(\.text) == ["How?", "Like this", "No"])
        let post = thread.posts[1]
        post.reactions = [BoardReactionSummary(emoji: "👍", count: 1, isOwn: false)]
        post.reactionsLoaded = true

        await answer(controller, runtime, body: "How, please?", posts: [(kept, "Like that"), (new, "Yes")])
        #expect(thread.posts.map(\.text) == ["How?", "Like this", "No"], "until all has arrived")
        #expect(thread.postsLoaded)
        await end(controller, runtime)
        #expect(thread.posts.map(\.text) == ["How, please?", "Like that", "Yes"])
        #expect(thread.posts[1] === post)
        #expect(post.reactions.count == 1)
    }

    /// A reply deleted by somebody else stayed on screen, and its deletion was announced as a reply.
    @Test
    func aDeletedReplyIsNotANewOne() async {
        let (controller, runtime, thread) = makeController()
        runtime.selectedThreadUUID = other
        await controller.handleMessage(reply(to: threadUUID), connection: Connection(withSpec: spec), from: runtime.id)
        runtime.markThreadAsRead(thread)
        thread.isStale = false
        let message = P7Message(withName: "wired.board.thread_changed", spec: spec)
        message.addParameter(field: "wired.board.thread", value: threadUUID)
        message.addParameter(field: "wired.board.subject", value: "A question")
        message.addParameter(field: "wired.board.replies", value: UInt32(0))
        await controller.handleMessage(message, connection: Connection(withSpec: spec), from: runtime.id)
        #expect(thread.isStale)
        #expect(thread.lastReplyUUID == nil)
        #expect(!thread.isUnreadThread)
    }
}
