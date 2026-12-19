//
//  OfflineMessageTests.swift
//  Wired 3Tests
//

import CryptoKit
import Foundation
import SwiftData
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
struct OfflineMessageTests {
    private static let models: [any PersistentModel.Type] = [
        StoredPrivateConversation.self, StoredPrivateMessage.self,
        StoredBroadcastConversation.self, StoredBroadcastMessage.self, StoredMessageSelection.self
    ]

    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: Schema(Self.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func makeRuntime(container: ModelContainer? = nil, users: [User] = []) -> ConnectionRuntime {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        let connection = AsyncConnection(withSpec: spec)
        connection.url = Url(withString: "wired://alice@example.org")
        runtime.connection = connection
        runtime.userID = 1
        let chat = Chat(id: 1, name: "Public")
        chat.users = users
        runtime.chats = [chat]
        if let container { runtime.attach(modelContext: ModelContext(container)) }
        return runtime
    }

    private func user(_ id: UInt32, _ nick: String) -> User {
        User(id: id, nick: nick, icon: Data(), idle: false)
    }

    // MARK: - Recipient

    @Test
    func someoneTakingTheNickDoesNotReceiveMessagesOfTheAccount() {
        let runtime = makeRuntime(users: [user(7, "Bob")])
        let conversation = runtime.ensureDirectConversation(nick: "Bob", userID: nil, login: "bob")

        #expect(runtime.resolvedRecipientUserID(for: conversation) == nil)
        #expect(runtime.onlineUser(for: conversation) == nil)

        let other = runtime.ensureDirectConversation(nick: "Bob", userID: 7, login: nil)
        #expect(other.id != conversation.id)
        #expect(conversation.participantUserID == nil)
    }

    @Test
    func offlineMessageDoesNotLinkItsLoginToAConversationWithTheSameNick() {
        let runtime = makeRuntime(users: [user(7, "Bob")])
        let online = runtime.ensureDirectConversation(nick: "Bob", userID: 7, login: nil)

        runtime.receiveOfflineMessage(fromLogin: "mallory", senderNick: "Bob", text: "hi", date: .now, isEncrypted: false)

        #expect(online.participantLogin == nil)
        #expect(online.messages.isEmpty)
        #expect(runtime.messageConversations.count == 2)
    }

    @Test
    func nickSharedByTwoUsersIsNotResolved() {
        let runtime = makeRuntime(users: [user(7, "Bob"), user(8, "Bob")])
        let conversation = runtime.ensureDirectConversation(nick: "Bob", userID: nil, login: nil)

        #expect(runtime.resolvedRecipientUserID(for: conversation) == nil)
    }

    @Test
    func userIDIsForgottenAfterDisconnection() {
        let runtime = makeRuntime(users: [user(7, "Bob")])
        let conversation = runtime.ensureDirectConversation(nick: "Bob", userID: 7, login: "bob")
        #expect(runtime.resolvedRecipientUserID(for: conversation) == 7)

        runtime.disconnect()

        #expect(conversation.participantUserID == nil)
    }

    // MARK: - Reception

    @Test
    func messageReceivedTwiceIsAddedOnceAndReportedAsSaved() throws {
        let runtime = makeRuntime(container: try makeContainer())
        let id = UUID()

        let first = runtime.receiveOfflineMessage(id: id, fromLogin: "bob", senderNick: "Bob", text: "hi", date: .now, isEncrypted: false)
        let second = runtime.receiveOfflineMessage(id: id, fromLogin: "bob", senderNick: "Bob", text: "hi", date: .now, isEncrypted: false)

        #expect(first.isNew && first.isSaved)
        #expect(!second.isNew && second.isSaved)
        #expect(runtime.messageConversations.flatMap(\.messages).count == 1)
        #expect(runtime.messageConversations.first?.unreadMessagesCount == 1)
    }

    @Test
    func messageIsNotReportedAsSavedWithoutStorage() {
        let result = makeRuntime().receiveOfflineMessage(fromLogin: "bob", senderNick: nil, text: "hi", date: .now, isEncrypted: false)

        #expect(result.isNew && !result.isSaved)
    }

    @Test
    func unencryptedMessageIsMarked() throws {
        let runtime = makeRuntime()
        runtime.receiveOfflineMessage(fromLogin: "bob", senderNick: nil, text: "hi", date: .now, isEncrypted: false)

        let text = try #require(runtime.messageConversations.first?.messages.first?.text)
        #expect(text.hasPrefix("⚠️") && text.hasSuffix("hi"))
    }

    @Test
    func loginAndMessagesSurviveARestartButNotTheUserID() throws {
        let container = try makeContainer()
        let id = UUID()
        let before = makeRuntime(container: container)
        before.receiveOfflineMessage(id: id, fromLogin: "bob", senderNick: "Bob", text: "hi", date: .now, isEncrypted: false)
        _ = before.ensureDirectConversation(nick: "Bob", userID: 7, login: "bob")

        let after = makeRuntime(container: container)
        let conversation = try #require(after.messageConversations.first)
        #expect(conversation.participantLogin == "bob")
        #expect(conversation.participantUserID == nil)
        #expect(conversation.messages.map(\.id) == [id])

        let again = after.receiveOfflineMessage(id: id, fromLogin: "bob", senderNick: "Bob", text: "hi", date: .now, isEncrypted: false)
        #expect(!again.isNew)
    }

    // MARK: - Sending

    @Test
    func attachmentsAreRefusedForAnOfflineRecipient() async throws {
        let runtime = makeRuntime()
        runtime.privileges = [
            "wired.account.message.send_messages": true,
            "wired.account.message.send_offline_messages": true
        ]
        let conversation = runtime.ensureDirectConversation(nick: "Bob", userID: nil, login: "bob")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let attachment = try ChatDraftAttachment(fileURL: file)

        await #expect(throws: WiredError.self) {
            try await runtime.sendPrivateMessage("hi", in: conversation, attachments: [attachment])
        }
        #expect(conversation.messages.isEmpty)
    }

    // MARK: - Encryption

    @Test
    func eachDeviceCanOnlyReadItsOwnCopy() throws {
        let devices = [Curve25519.KeyAgreement.PrivateKey(), Curve25519.KeyAgreement.PrivateKey()]
        let copies = try OfflineMessageCrypto.copies(of: "hello 🙂", for: devices.map(\.publicKey.rawRepresentation))

        #expect(copies.map(\.key) == devices.map(\.publicKey.rawRepresentation))
        for (device, copy) in zip(devices, copies) {
            #expect(try OfflineMessageCrypto.decrypt(blob: copy.body, privateKey: device) == "hello 🙂")
        }
        #expect(throws: (any Error).self) {
            try OfflineMessageCrypto.decrypt(blob: copies[1].body, privateKey: devices[0])
        }
    }

    @Test
    func invalidKeysAndTooLongMessagesAreRejected() throws {
        let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation

        #expect(try OfflineMessageCrypto.copies(of: "hi", for: [Data([1]), key]).map(\.key) == [key])
        #expect(throws: (any Error).self) { try OfflineMessageCrypto.copies(of: "hi", for: [Data([1])]) }
        #expect(throws: (any Error).self) {
            try OfflineMessageCrypto.copies(of: String(repeating: "a", count: OfflineMessageCrypto.maxBodyBytes), for: [key])
        }
    }

    // MARK: - Update from beta 24

    @Test
    func storeOfBeta24IsOpenedWithItsConversations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.store")

        do {
            let schema = Schema([Beta24.StoredPrivateConversation.self, Beta24.StoredPrivateMessage.self])
            let old = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none))
            let context = ModelContext(old)
            let conversation = Beta24.StoredPrivateConversation(title: "Bob")
            context.insert(conversation)
            context.insert(Beta24.StoredPrivateMessage(text: "hi", conversation: conversation))
            try context.save()
        }

        let schema = Schema(Self.models)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none))
        let conversations = try ModelContext(container).fetch(FetchDescriptor<StoredPrivateConversation>())
        #expect(conversations.map(\.title) == ["Bob"])
        #expect(conversations.first?.participantLogin == nil)
        #expect(conversations.first?.messages.map(\.text) == ["hi"])
    }
}

/// Models as they were in beta 24.
private enum Beta24 {
    @Model
    final class StoredPrivateConversation {
        @Attribute(.unique) var storageID: UUID
        var conversationID: UUID
        var connectionKey: String
        var title: String
        var participantNick: String?
        var participantUserID: UInt32?
        var unreadMessagesCount: Int
        var lastUpdatedAt: Date
        @Relationship(deleteRule: .cascade, inverse: \StoredPrivateMessage.conversation)
        var messages: [StoredPrivateMessage] = []

        init(title: String) {
            storageID = UUID()
            conversationID = UUID()
            connectionKey = "example.org|alice"
            self.title = title
            participantNick = title
            participantUserID = 7
            unreadMessagesCount = 0
            lastUpdatedAt = .now
        }
    }

    @Model
    final class StoredPrivateMessage {
        @Attribute(.unique) var eventID: UUID
        var senderNick: String
        var senderUserID: UInt32?
        var senderIcon: Data?
        var text: String
        var date: Date
        var isFromCurrentUser: Bool
        var attachmentDescriptorsData: Data?
        var conversation: StoredPrivateConversation?

        init(text: String, conversation: StoredPrivateConversation) {
            eventID = UUID()
            senderNick = "Bob"
            self.text = text
            date = .now
            isFromCurrentUser = false
            self.conversation = conversation
        }
    }
}
