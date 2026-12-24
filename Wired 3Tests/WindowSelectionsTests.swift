//
//  WindowSelectionsTests.swift
//  Wired 3Tests
//

import AppKit
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
struct WindowSelectionsTests {
    private final class Count { var renders = 0 }

    private struct Shown: View {
        let runtime: ConnectionRuntime
        let selections: WindowSelections
        let count: Count
        var body: some View {
            count.renders += 1
            return Text("\(selections.chatID ?? 0) \(runtime.selectedChatID ?? 0)")
        }
    }

    /// The application stopped answering: the window and the connection, changed at the same moment
    /// to two different chats, handed each other their old value without end.
    @Test
    func twoSelectionsMadeAtOnceSettle() async throws {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        let selections = WindowSelections(runtime: runtime)
        let count = Count()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Shown(runtime: runtime, selections: selections, count: count)
            .windowSelections(selections, runtime: runtime, isFrontWindow: { true }, frontToken: 0)
            .environment(controller))
        func wait() async throws {
            for _ in 0..<10 { try await Task.sleep(for: .milliseconds(30)); window.layoutIfNeeded() }
        }
        try await wait()

        let before = count.renders
        selections.chatID = 2
        runtime.selectedChatID = 3
        try await wait()
        #expect(count.renders - before < 10, "\(count.renders - before) renders")
        #expect(selections.chatID == runtime.selectedChatID)

        // Each still follows the other.
        selections.chatID = 4
        try await wait()
        #expect(runtime.selectedChatID == 4)
        runtime.selectedChatID = 5
        try await wait()
        #expect(selections.chatID == 5)
    }

    /// The two ways it was met in beta 26: a click on a public chat not joined, and the deletion of
    /// the chat on screen. The view itself, with its list.
    @Test(arguments: ["click", "delete", "deleteAndClick"])
    func theChatsStillAnswer(gesture: String) async throws {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        runtime.userID = 1
        runtime.status = .connected
        let user = User(id: 2, nick: "Hugo", icon: Data(), idle: false)
        runtime.chats = (1...3 as ClosedRange<UInt32>).map { id in
            let chat = Chat(id: id, name: "Salon \(id)")
            chat.joined = id != 3
            chat.users = [user]
            chat.messages = (0..<60).map { ChatEvent(chat: chat, user: user, type: .say, text: "message \($0)") }
            return chat
        }
        let selections = WindowSelections(runtime: runtime)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ChatsView()
            .windowSelections(selections, runtime: runtime, isFrontWindow: { true }, frontToken: 0)
            .environment(runtime).environment(controller).environment(ErrorLogStore()).environment(ErrorToastCenter()).frame(width: 900, height: 500))
        func wait() async throws {
            for _ in 0..<20 { try await Task.sleep(for: .milliseconds(30)); window.layoutIfNeeded() }
        }
        try await wait()
        selections.chatID = gesture == "click" ? 3 : 2
        try await wait()
        if gesture != "click" {
            print("GESTURE \(gesture)")
            runtime.removePublicChat(2)
            if gesture == "deleteAndClick" { selections.chatID = 3 }
            try await wait()
            #expect(selections.chatID == runtime.selectedChatID)
            #expect(runtime.chat(withID: selections.chatID ?? 0) != nil)
        } else {
            #expect(selections.chatID == 3)
            #expect(runtime.selectedChatID == 3)
        }
    }
}
