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
