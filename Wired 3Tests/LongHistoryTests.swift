//
//  LongHistoryTests.swift
//  Wired 3Tests
//
//  The chat itself, with more messages than it shows at first.
//

import AppKit
import Foundation
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
@Suite(.serialized)
struct LongHistoryTests {
    private func makeRuntime() -> ConnectionRuntime {
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        runtime.userID = 1
        runtime.status = .connected
        return runtime
    }

    /// Lengths of all kinds: the list can only guess the height of what does not show.
    private func text(_ index: Int) -> String {
        "message \(index) " + String(repeating: "quelques mots de plus ", count: [0, 0, 1, 0, 30, 2, 0, 9][index % 8])
    }

    private func makeChat(_ count: Int, id: UInt32 = 1) -> Chat {
        let chat = Chat(id: id, name: "Public")
        let users = (2...4).map { User(id: $0, nick: "Personne \($0)", icon: Data(), idle: false) }
        let start = Date(timeIntervalSinceNow: -Double(count) * 60)
        chat.messages = (0..<count).map {
            ChatEvent(chat: chat, user: users[$0 / 3 % 3], type: .say, text: text($0), date: start.addingTimeInterval(Double($0) * 60))
        }
        return chat
    }

    private func show(_ view: some View, of runtime: ConnectionRuntime) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(runtime).frame(width: 700, height: 600))
        window.layoutIfNeeded()
        return window
    }

    private func wait(_ window: NSWindow, _ seconds: Double = 1.5) async throws {
        for _ in 0..<Int(seconds * 20) {
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
        }
    }

    private func scrollView(_ window: NSWindow) throws -> NSScrollView {
        func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        // The input field is one too, and much smaller.
        let content = try #require(window.contentView)
        return try #require(all(content).max { $0.frame.height < $1.frame.height })
    }

    private func distanceFromTheEnd(_ window: NSWindow) throws -> CGFloat {
        let scrollView = try scrollView(window)
        print("ENDK MEASURE doc=\(scrollView.documentView!.frame.height) clip=\(scrollView.contentView.bounds) insets=\(scrollView.contentView.contentInsets)")
        return try #require(scrollView.documentView).frame.height - scrollView.contentView.bounds.maxY
    }

    @Test(arguments: [80, 101, 250, 1_200])
    func theChatOpensAtItsEnd(count: Int) async throws {
        let runtime = makeRuntime()
        let window = show(ChatMessagesView(chat: makeChat(count), topOverlayInset: 76, bottomOverlayInset: 58), of: runtime)
        defer { window.close() }
        try await wait(window)
        let distance = try distanceFromTheEnd(window)
        #expect(distance < 3, "\(Int(distance)) points from the end")
    }

    /// Three messages begin at the top, not at the bottom of an empty view.
    @Test
    func aShortChatBeginsAtTheTop() async throws {
        guard #available(macOS 15.0, *) else { return }
        let runtime = makeRuntime()
        let window = show(ChatMessagesView(chat: makeChat(3), topOverlayInset: 76, bottomOverlayInset: 58), of: runtime)
        defer { window.close() }
        try await wait(window)
        let scrollView = try scrollView(window)
        let document = try #require(scrollView.documentView)
        let shown = document.convert(document.bounds, to: scrollView)
        #expect(document.frame.height < scrollView.frame.height)
        #expect(scrollView.isFlipped ? abs(shown.minY) < 1 : abs(shown.maxY - scrollView.bounds.maxY) < 1, "\(shown)")
    }

    @Test(arguments: [101, 1_200])
    func thePrivateMessagesOpenAtTheirEnd(count: Int) async throws {
        let runtime = makeRuntime()
        let conversation = MessageConversation(kind: .direct, title: "Personne")
        conversation.messages = (0..<count).map {
            MessageEvent(senderNick: "Personne", senderUserID: 2, senderIcon: nil, text: text($0), date: Date(timeIntervalSinceNow: Double($0 - count) * 60), isFromCurrentUser: $0 % 5 == 0)
        }
        let window = show(MessageConversationMessagesView(conversation: conversation, bottomOverlayInset: 58), of: runtime)
        defer { window.close() }
        try await wait(window)
        let distance = try distanceFromTheEnd(window)
        #expect(distance < 3, "\(Int(distance)) points from the end")
    }

    @Observable
    final class Shown { var isFirst = true }

    private struct TwoServers: View {
        let shown: Shown
        let first: (ConnectionRuntime, Chat), second: (ConnectionRuntime, Chat)
        var body: some View {
            let now = shown.isFirst ? first : second
            ChatView(chat: now.1).environment(now.0).id(now.0.id)
        }
    }

    /// From one server to another and back, as with the rail.
    @Test(arguments: [80, 250, 1_200])
    func theChatIsStillAtItsEndAfterAnotherServer(count: Int) async throws {
        let first = makeRuntime(), second = makeRuntime()
        let shown = Shown()
        let view = TwoServers(shown: shown, first: (first, makeChat(count)), second: (second, makeChat(0)))
        let window = show(view, of: first)
        defer { window.close() }
        try await wait(window)
        let distance = try distanceFromTheEnd(window)
        #expect(distance < 3, "\(Int(distance)) points from the end")
        for _ in 0..<2 {
            shown.isFirst = false
            try await wait(window, 0.5)
            shown.isFirst = true
            try await wait(window, 2)
            let distance = try distanceFromTheEnd(window)
        #expect(distance < 3, "\(Int(distance)) points from the end")
        }
    }
}
