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
        #expect(!thread.postsLoaded, "and waiting for the answer")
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
}
