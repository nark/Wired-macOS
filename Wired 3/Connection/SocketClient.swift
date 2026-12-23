//
//  SocketClient.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 18/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI
import Foundation
import KeychainSwift
@preconcurrency import WiredSwift
import SocketSwift

/// Thread-safe wrapper around a `DispatchWorkItem` so the TOFU trust handler
/// (called from the network thread) can cancel the connection timeout while
/// the user interacts with the trust dialog.
final class AtomicWorkItemRef: @unchecked Sendable {
    private let lock = NSLock()
    var workItem: DispatchWorkItem? {
        get { lock.lock(); defer { lock.unlock() }; return _workItem }
        set { lock.lock(); defer { lock.unlock() }; _workItem = newValue }
    }
    private var _workItem: DispatchWorkItem?

    func cancel() { workItem?.cancel() }
}

actor SocketClient {
    @AppStorage("UserNick") var userNick: String = "Wired Swift"
    @AppStorage("UserStatus") var userStatus = ""
    @AppStorage("UserIcon") var userIcon: String?
    @AppStorage("ConnectionAttemptTimeout") var connectionAttemptTimeout: Double = 12.0

    private var connections: [UUID: WiredSwift.AsyncConnection] = [:]
    private var continuations: [UUID: AsyncThrowingStream<SocketEvent, Error>.Continuation] = [:]
    private var delegates: [UUID: DelegateProxy] = [:] // 🔑 rétention

    // MARK: - Connect

    func connect(
        configuration: ConnectionConfiguration
    ) -> AsyncThrowingStream<SocketEvent, Error> {

        let id = configuration.id
        let baseURL = configuration.url

        return AsyncThrowingStream { continuation in
            continuations[id] = continuation

            // Yielded here rather than in a `Task`: tasks may run in any order, and events must
            // keep the order in which the server sent them.
            let proxy = DelegateProxy(
                id: id
            ) { event in
                continuation.yield(event)
            }

            let connection = WiredSwift.AsyncConnection(
                withSpec: spec,
                delegate: proxy
            )

            if configuration.usesCustomIdentity {
                connection.nick = configuration.customNick.isEmpty ? userNick : configuration.customNick
                connection.status = configuration.customStatus
            } else {
                connection.nick = userNick
                connection.status = userStatus
            }
            connection.clientInfoDelegate = proxy
            connection.serverInfoDelegate = proxy
            if let userIcon = userIcon {
                connection.icon = userIcon
            }

            // Shared reference so the trust handler can suspend the connection timeout
            // while the user interacts with the TOFU dialog.
            let timeoutRef = AtomicWorkItemRef()

            // SECURITY (A_009): TOFU — verify server identity fingerprint
            let host = configuration.hostname
            let port = configuration.url.port
            // A changed identity is put to the user, unless the server is in strict mode.
            let trust = ServerTrustStore.askingHandlers(
                host: host, port: port, beforeAsking: { timeoutRef.cancel() })
            connection.postQuantumTrustHandler = trust.postQuantum
            connection.serverTrustHandler = trust.identity

            connections[id] = connection
            delegates[id] = proxy

            continuation.onTermination = { @Sendable _ in
                Task { await self.disconnect(id: id) }
            }

            let cipher      = configuration.cipher
            let compression = configuration.compression
            let checksum    = configuration.checksum
            let password    = configuration.password
            let timeoutSeconds = max(3.0, connectionAttemptTimeout)

            DispatchQueue.global().async {
                let stateLock = NSLock()
                var didFinish = false

                func finishOnce(_ error: Error) {
                    stateLock.lock()
                    defer { stateLock.unlock() }
                    guard !didFinish else { return }
                    didFinish = true
                    continuation.finish(throwing: error)
                }

                let timeoutWorkItem = DispatchWorkItem {
                    connection.disconnect()
                    finishOnce(NSError(
                        domain: NSURLErrorDomain,
                        code: NSURLErrorTimedOut,
                        userInfo: [NSLocalizedDescriptionKey: "Connection timed out"]
                    ))
                }
                timeoutRef.workItem = timeoutWorkItem
                DispatchQueue.global().asyncAfter(
                    deadline: .now() + timeoutSeconds,
                    execute: timeoutWorkItem
                )

                let url = baseURL
                if let password {
                    // Explicit password (including empty string from on-the-fly with no password typed).
                    // Only nil triggers keychain lookup — nil means this is a bookmark connection.
                    url.password = password
                } else {
                    // Try "login@host:port" first (legacy format), then "login@host".
                    let keychain = KeychainSwift()
                    url.password = keychain.get("\(url.login)@\(url.hostname):\(url.port)")
                        ?? keychain.get("\(url.login)@\(url.hostname)")
                        ?? ""
                }

                do {
                    try connection.connect(
                        withUrl: url,
                        cipher: cipher,
                        compression: compression,
                        checksum: checksum
                    )
                    stateLock.lock()
                    didFinish = true
                    stateLock.unlock()
                    timeoutWorkItem.cancel()
                } catch {
                    timeoutWorkItem.cancel()
                    finishOnce(error)
                }
            }
        }
    }

    // MARK: - Send

    func send(_ message: P7Message, on id: UUID) async throws -> P7Message? {
        // While a server is being connected to again, its new connection has no socket yet: sending
        // then stopped the app. And without a connection the message was lost without a word.
        guard let connection = connections[id], connection.isConnected() else {
            throw AsyncConnectionError.notConnected
        }
        let response: P7Message? = try await connection.sendAsync(message)
        return response
    }

    /// For what the server acknowledges without saying which request it answers, such as a new
    /// status: waiting for the reply would never end.
    func post(_ message: P7Message, on id: UUID) async throws {
        guard let connection = connections[id], connection.isConnected() else {
            throw AsyncConnectionError.notConnected
        }
        guard await Task.detached(operation: { connection.send(message: message) }).value else {
            throw AsyncConnectionError.writeFailed
        }
    }

    // MARK: - Disconnect

    func disconnect(id: UUID) {
        connections[id]?.disconnect()
        connections[id] = nil
        delegates[id] = nil          // 🔥 libération delegate
        continuations[id]?.finish()
        continuations[id] = nil
    }
}
