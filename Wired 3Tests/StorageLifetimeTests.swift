//
//  StorageLifetimeTests.swift
//  Wired 3Tests
//

import Foundation
import SwiftData
import Testing
@testable import Wired_Client

@MainActor
struct StorageLifetimeTests {
    /// A context whose container is gone stops the app at the first fetch, and reconnections go
    /// on fetching for as long as they are tried.
    @Test
    func theControllerKeepsItsStorageAlive() throws {
        let controller = ConnectionController(socketClient: SocketClient())
        weak var kept: ModelContainer?
        do {
            let container = try ModelContainer(
                for: Schema([Bookmark.self]), configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            kept = container
            controller.attach(modelContext: container.mainContext)
        }
        #expect(kept != nil)
    }
}
