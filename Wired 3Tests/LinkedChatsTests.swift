//
//  LinkedChatsTests.swift
//  Wired 3Tests
//
//  The public chats shared between linked servers, and the people of these servers in them.
//

import Foundation
import SwiftData
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
@Suite(.serialized)
struct LinkedChatsTests {
    private final class Told { var all: [ConnectionController.Telling] = [] }

    private let lounge: UInt32 = 0x4000_0001

    private func message(_ name: String, _ fields: [String: Any]) -> P7Message {
        let message = P7Message(withName: name, spec: spec)
        for (field, value) in fields { message.addParameter(field: field, value: value) }
        return message
    }

    private func receive(_ name: String, _ fields: [String: Any], _ runtime: ConnectionRuntime) async {
        await runtime.connectionController.handleMessage(message(name, fields), connection: Connection(withSpec: spec), from: runtime.id)
    }

    private func shared(_ available: Bool = true, writable: Bool = true, name: String = "Lounge") -> [String: Any] {
        ["wired.chat.id": lounge, "wired.chat.name": name, "wired.federation.origin": "The Workshop",
         "wired.federation.available": available, "wired.chat.writable": writable]
    }

    private func person(_ id: UInt32, _ nick: String, in chat: UInt32, from server: String? = nil) -> [String: Any] {
        var fields: [String: Any] = ["wired.chat.id": chat, "wired.user.id": id, "wired.user.nick": nick, "wired.user.icon": Data(),
                                     "wired.user.idle": false, "wired.user.status": ""]
        if let server { fields["wired.federation.author"] = server }
        return fields
    }

    /// The public chat of this server, with Nark and Paul, and that of The Workshop with another Paul.
    private func withLounge() async throws -> (ConnectionRuntime, Told, Chat) {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        let connection = AsyncConnection(withSpec: spec)
        connection.url = Url(withString: "wired://nark@\(UUID().uuidString.lowercased()).test")
        runtime.connection = connection
        runtime.status = .connected
        runtime.userID = 1
        controller.runtimeStores = [runtime]
        let told = Told()
        controller.tells = { told.all.append($0) }
        runtime.appendChat(Chat(id: 1, name: "Public Chat"))
        await receive("wired.chat.chat_list", shared(), runtime)
        for chat in [1, lounge] { await receive("wired.chat.user_list", person(1, "Nark", in: chat), runtime) }
        await receive("wired.chat.user_list", person(2, "Paul", in: 1), runtime)
        await receive("wired.chat.user_list", person(70, "Paul", in: lounge, from: "The Workshop"), runtime)
        await receive("wired.chat.user_list", person(2, "Paul", in: lounge), runtime)
        for chat in [1, lounge] { await receive("wired.chat.user_list.done", ["wired.chat.id": chat], runtime) }
        told.all = []
        return (runtime, told, try #require(runtime.chat(withID: lounge)))
    }

    @Test
    func eachLinkedServerHasItsSection() async throws {
        let (runtime, _, chat) = try await withLounge()
        let sections = ConnectionRuntime.linkedSections(of: runtime.chats)
        #expect(sections.map(\.origin) == ["The Workshop"] && sections.first?.chats.map(\.id) == [lounge])
        #expect(chat.fullName == "Lounge · The Workshop" && runtime.chat(withID: 1)?.origin == nil)
        #expect(chat.usersInOrder.map(\.name) == ["Nark", "Paul", "Paul · The Workshop"])
    }

    @Test
    func aCutLeavesTheChatOpenWithItsDraft() async throws {
        let (runtime, told, chat) = try await withLounge()
        chat.messages = [ChatEvent(chat: chat, user: chat.users[0], type: .say, text: "Hello")]
        runtime.chatDrafts[lounge] = "Half a senten"
        runtime.selectedChatID = lounge
        await receive("wired.chat.public_chat_changed", shared(false), runtime)
        await receive("wired.chat.user_leave", ["wired.chat.id": lounge, "wired.user.id": UInt32(70)], runtime)
        #expect(runtime.chat(withID: lounge) === chat && !chat.isAvailable && !chat.canWrite && chat.joined)
        #expect(runtime.selectedChatID == lounge && runtime.chatDrafts[lounge] == "Half a senten" && chat.messages.count == 1)
        #expect(chat.linkedLine?.contains("The Workshop") == true)
        await receive("wired.chat.public_chat_changed", shared(name: "Bench talk"), runtime)
        await receive("wired.chat.user_join", person(71, "Paul", in: lounge, from: "The Workshop"), runtime)
        #expect(chat.canWrite && chat.name == "Bench talk" && chat.users.count == 3)
        #expect(told.all.isEmpty, "a cut is not told person by person")
        await receive("wired.chat.public_chat_changed", shared(writable: false), runtime)
        #expect(chat.isAvailable && !chat.canWrite)
    }

    @Test
    func somebodyOfALinkedServerIsNotMixedWithSomebodyHere() async throws {
        let (runtime, _, chat) = try await withLounge()
        #expect(Set(runtime.peopleHere.map(\.id)) == [1, 2])
        #expect(runtime.otherOnlineUsers.map(\.id) == [2])
        let conversation = MessageConversation(kind: .direct, title: "Paul", participantNick: "Paul")
        #expect(runtime.candidates(for: conversation).map(\.id) == [2])

        let theirs = try #require(chat.users.first { $0.id == 70 }), ours = try #require(chat.users.first { $0.id == 2 })
        runtime.hide(nick: "Paul", origin: "The Workshop", userID: 70)
        defer { runtime.show(nick: "Paul", origin: "The Workshop") }
        #expect(runtime.isHidden(theirs) && !runtime.isHidden(ours) && !runtime.isHidden(nick: "Paul"))
        #expect(runtime.isHidden(nick: "Paul · The Workshop"), "as a reaction names them")
        await receive("wired.chat.say", ["wired.chat.id": lounge, "wired.user.id": UInt32(70), "wired.chat.say": "Look at me"], runtime)
        await receive("wired.chat.say", ["wired.chat.id": lounge, "wired.user.id": UInt32(2), "wired.chat.say": "Hello"], runtime)
        #expect(chat.visibleMessages.map(\.text) == ["Hello"] && chat.messages.count == 2)
        // Another nickname does not bring them back.
        await receive("wired.chat.user_status", person(70, "Pablo", in: lounge, from: "The Workshop"), runtime)
        #expect(runtime.isHidden(theirs) && !runtime.isHidden(ours))
    }

    @Test
    func whatTheySayIsToldAndReportedWithTheirServer() async throws {
        let (runtime, told, chat) = try await withLounge()
        await receive("wired.chat.say", ["wired.chat.id": lounge, "wired.user.id": UInt32(70), "wired.chat.say": "Nark: come and see"], runtime)
        let event = try #require(chat.messages.last)
        #expect(event.user.name == "Paul · The Workshop" && event.mentionedNick == "Nark")
        #expect(told.all.count == 1)
        let subject = try #require(runtime.reportSubject(for: event))
        let report = runtime.reportMessage(about: subject, reason: .spam, comment: "")
        #expect(report.string(forField: "wired.federation.author") == "The Workshop" && report.uint32(forField: "wired.chat.id") == lounge)
        #expect(report.string(forField: "wired.user.nick") == "Paul")
    }

    @Test
    func theHistoryKeepsTheirServer() async throws {
        let (runtime, _, chat) = try await withLounge()
        let container = try ModelContainer(for: StoredChatMessage.self, StoredPrivateConversation.self, StoredPrivateMessage.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        runtime.attach(modelContext: container.mainContext)
        let theirs = try #require(chat.users.first { $0.id == 70 }), ours = try #require(chat.users.first { $0.id == 2 })
        for user in [theirs, ours] {
            runtime.archiveChatMessage(ChatEvent(chat: chat, user: user, type: .say, text: "From \(user.id)"), chatID: chat.id, chatName: chat.fullName)
        }
        let stored = try container.mainContext.fetch(FetchDescriptor<StoredChatMessage>())
        #expect(Set(stored.map(\.senderName)) == ["Paul · The Workshop", "Paul"])
        runtime.hide(nick: "Paul", origin: "The Workshop")
        defer { runtime.show(nick: "Paul", origin: "The Workshop") }
        #expect(runtime.searchArchivedMessages(for: chat, matching: "From").map(\.text) == ["From 2"])
        let before = runtime.loadArchivedChatMessages(for: chat, before: Date().addingTimeInterval(60)).messages
        #expect(before.filter { !$0.isHidden }.map(\.text) == ["From 2"])
    }

    @Test
    func beingPutOutOfASharedChatIsNotBeingPutOutOfTheServer() async throws {
        let (runtime, _, chat) = try await withLounge()
        await receive("wired.chat.user_ban", ["wired.chat.id": lounge, "wired.user.disconnected_id": UInt32(1), "wired.user.disconnect_message": ""], runtime)
        #expect(!chat.joined && runtime.status == .connected && runtime.chat(withID: 1)?.joined == true)
    }

    @Test
    func whatStaysHereIsSaidBeforeItIsSent() {
        let chat = Chat(id: 1, name: "Public Chat")
        #expect(chat.staysHere(files: 1, text: "") == nil && chat.linkedLine == nil)
        chat.sharedWith = ["Garden Exchange"]
        #expect(chat.staysHere(files: 0, text: "Hello") == nil)
        #expect(chat.staysHere(files: 1, text: "")?.contains("Garden Exchange") == true)
        #expect(chat.staysHere(files: 0, text: String(repeating: "é", count: 17_000))?.contains("Garden Exchange") == true)
        #expect(chat.linkedLine?.contains("Garden Exchange") == true)
    }

    @Test
    func aRefusalIsSaidInWords() async throws {
        let (runtime, _, _) = try await withLounge()
        func said(_ code: String, joining: Bool = false) -> String {
            runtime.chatSentence(for: message("wired.error", ["wired.error": UInt32(5)]), code: code, isJoining: joining, from: "The Workshop")
        }
        let all = [said("wired.error.permission_denied"), said("wired.error.permission_denied", joining: true),
                   said("wired.error.not_on_chat"), said("wired.error.chat_not_found")]
        #expect(Set(all).count == 4)
    }
}
