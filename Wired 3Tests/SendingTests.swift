//
//  SendingTests.swift
//  Wired 3Tests
//

import Foundation
import Testing
import WiredSwift
@testable import Wired_Client

/// What happens to a request when there is no connection to carry it.
@MainActor
struct SendingTests {
    /// Nothing listens on this address: the connection never gets past its first moments, when
    /// it has no socket yet.
    @Test
    func sendingWithoutAConnectionFailsInsteadOfLosingTheMessage() async {
        let client = SocketClient()
        let id = UUID()
        func send() async throws { _ = try await client.send(P7Message(withName: "wired.send_ping", spec: spec), on: id) }

        await #expect(throws: AsyncConnectionError.self) { try await send() }
        _ = await client.connect(configuration: ConnectionConfiguration(id: id, name: "", hostname: "127.0.0.1:1", login: "a", password: ""))
        await #expect(throws: AsyncConnectionError.self) { try await send() }
        await client.disconnect(id: id)
    }

    @Test
    func requestsTheUserDidNotMakeStaySilentWithoutAConnection() async {
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        runtime.connection = AsyncConnection(withSpec: spec)

        await runtime.refreshUserInfo(7)
        #expect(runtime.lastError == nil)

        runtime.reportUnlessDisconnected(AsyncConnectionError.writeFailed)
        #expect(runtime.lastError != nil)
    }
}

@MainActor
struct GivenBackDraftTests {
    @Test
    func whatCouldNotBeSentComesBackWithoutErasingWhatWasWrittenSince() {
        #expect(ConnectionRuntime.draft(givenBack: "Hello", before: nil) == "Hello")
        #expect(ConnectionRuntime.draft(givenBack: "Hello", before: "And then") == "Hello\nAnd then")
        #expect(ConnectionRuntime.draft(givenBack: "", before: "And then") == "And then")
        #expect(ConnectionRuntime.draft(givenBack: "", before: nil) == nil)
    }

    @Test
    func theFilesLeaveTheFieldAtOnceAndComeBackAfterAFailure() throws {
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let conversation = UUID()
        try runtime.addMessageDraftAttachment(file, for: conversation)
        let taken = runtime.takeMessageDraftAttachments(for: conversation)
        #expect(taken.count == 1)
        #expect(runtime.takeMessageDraftAttachments(for: conversation).isEmpty, "Return pressed twice")
        runtime.giveBackDraft("Hello", files: taken, to: conversation)
        #expect(runtime.messageDraftAttachments[conversation]?.count == 1)
        #expect(runtime.messageDrafts[conversation] == "Hello")
    }
}

struct EmojiLibraryTests {
    /// Fire, sparkles, books and three hundred others could not be chosen nor found.
    @Test
    func everyEmojiIsThereOnce() {
        let known = Set(EmojiLibrary.categories.flatMap(\.emojis).map { $0.replacingOccurrences(of: "\u{FE0F}", with: "") })
        let missing = (0x203C...0x1FAFF).compactMap(Unicode.Scalar.init).filter { scalar in
            let properties = scalar.properties
            guard properties.isEmoji, !properties.isEmojiModifier, let age = properties.age, age.major < 15 || (age.major == 15 && age.minor == 0) else { return false }
            // Letters of flags, and hair that only serves to make others.
            return !(0x1F1E6...0x1F1FF).contains(scalar.value) && !(0x1F9B0...0x1F9B3).contains(scalar.value)
        }.map { String(Character($0)) }.filter { !known.contains($0) }
        #expect(missing == [])
        for section in EmojiLibrary.categories {
            #expect(Set(section.emojis).count == section.emojis.count, "\(section.id): the list draws each once")
        }
        #expect("🔥".emojiSearchTerms.contains("fire"))
    }
}
