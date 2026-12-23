//
//  ChatsJoinedAgainTests.swift
//  Wired 3Tests
//
//  The public chats joined by hand, once the connection has come back.
//

import Foundation
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
struct ChatsJoinedAgainTests {
    private func makeRuntime(joined: Set<UInt32>) -> ConnectionRuntime {
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        open(runtime, joined: joined)
        return runtime
    }

    private func open(_ runtime: ConnectionRuntime, joined: Set<UInt32>) {
        runtime.status = .connected
        runtime.chats = [UInt32](1...4).map { id in
            let chat = Chat(id: id, name: "Chat \(id)")
            chat.joined = joined.contains(id)
            return chat
        }
    }

    @Test
    func aLostConnectionRemembersTheChatsJoinedByHand() {
        let runtime = makeRuntime(joined: [1, 3])
        runtime.disconnect(error: AsyncConnectionError.notConnected)
        #expect(runtime.shouldJoinPublicChatAtLogin(1))
        #expect(runtime.shouldJoinPublicChatAtLogin(3))
        #expect(!runtime.shouldJoinPublicChatAtLogin(2))
        // It is no preference: another session of the application knows nothing of it.
        #expect(!runtime.isAutoJoinEnabled(forPublicChatID: 3))
    }

    @Test
    func aReturnCutInTheMiddleForgetsNothing() {
        let runtime = makeRuntime(joined: [1, 2, 3])
        runtime.disconnect(error: AsyncConnectionError.notConnected)
        // Back in the main chat and in the second one only, then cut again.
        open(runtime, joined: [1, 2])
        runtime.forgetReturn(to: 2)
        runtime.disconnect(error: AsyncConnectionError.notConnected)
        #expect(runtime.shouldJoinPublicChatAtLogin(2))
        #expect(runtime.shouldJoinPublicChatAtLogin(3))
    }

    @Test
    func aChatLeftOrDeletedDoesNotComeBack() {
        let runtime = makeRuntime(joined: [1, 2, 3])
        runtime.disconnect(error: AsyncConnectionError.notConnected)
        open(runtime, joined: [1, 2, 3])
        runtime.forgetReturn(to: 2)
        runtime.chats.first { $0.id == 2 }?.joined = false
        runtime.removePublicChat(3)
        runtime.disconnect(error: AsyncConnectionError.notConnected)
        #expect(!runtime.shouldJoinPublicChatAtLogin(2))
        #expect(!runtime.shouldJoinPublicChatAtLogin(3))
    }

    @Test
    func aDisconnectionAskedByTheUserStartsAfresh() {
        let runtime = makeRuntime(joined: [1, 2])
        runtime.disconnect()
        runtime.forgetReturns()
        #expect(!runtime.shouldJoinPublicChatAtLogin(2))
    }

    /// The server lifts a ban only for the date it kept, which is to the second.
    @Test
    func theEndOfABanHasNoFractionOfASecond() {
        let end = ConnectionRuntime.wholeSeconds(Date(timeIntervalSince1970: 1_800_000_000.7))
        #expect(end.timeIntervalSince1970 == 1_800_000_000)
    }
}
