import XCTest
@testable import wiredsyncd

final class SyncRulesTests: XCTestCase {
    private let bidirectional = SyncRules(mode: .bidirectional, mayDeleteRemote: true)
    private let toServer = SyncRules(mode: .clientToServer, mayDeleteRemote: true)
    private let toClient = SyncRules(mode: .serverToClient, mayDeleteRemote: false)

    private func local(_ size: UInt64 = 10, at time: TimeInterval = 100) -> LocalEntry {
        LocalEntry(relativePath: "a", isDirectory: false, size: size, modificationTime: time)
    }

    private func remote(_ size: UInt64 = 10, at time: TimeInterval = 200) -> RemoteEntry {
        RemoteEntry(relativePath: "a", absolutePath: "/Sync/a", isDirectory: false, size: size, modificationTime: time)
    }

    private let synced = SyncedItem(isDirectory: false, size: 10, localModificationTime: 100, remoteModificationTime: 200)

    func testNothingIsDeletedWithoutACommonState() {
        for rules in [bidirectional, toServer, toClient] {
            for action in [rules.action(local: local(), remote: nil, synced: nil), rules.action(local: nil, remote: remote(), synced: nil)] {
                XCTAssertFalse([.deleteLocal, .deleteRemote].contains(action), "\(rules.mode) \(action)")
            }
        }
    }

    func testADeletionIsOnlyAppliedToAnUnchangedFile() {
        XCTAssertEqual(bidirectional.action(local: local(), remote: nil, synced: synced), .deleteLocal)
        XCTAssertEqual(bidirectional.action(local: local(11), remote: nil, synced: synced), .push)
        XCTAssertEqual(bidirectional.action(local: nil, remote: remote(), synced: synced), .deleteRemote)
        XCTAssertEqual(bidirectional.action(local: nil, remote: remote(at: 201), synced: synced), .pull)
        XCTAssertEqual(toServer.action(local: nil, remote: remote(at: 201), synced: synced), .forget)
        XCTAssertEqual(toClient.action(local: local(11), remote: nil, synced: synced), .forget)
    }

    func testDeletingOnTheServerNeedsTheRight() {
        let rules = SyncRules(mode: .bidirectional, mayDeleteRemote: false)
        XCTAssertEqual(rules.action(local: nil, remote: remote(), synced: synced), .none)
    }

    func testOnlyTheSideThatChangedIsCopied() {
        XCTAssertEqual(bidirectional.action(local: local(), remote: remote(), synced: synced), .none)
        XCTAssertEqual(bidirectional.action(local: local(at: 100.5), remote: remote(), synced: synced), .push)
        XCTAssertEqual(bidirectional.action(local: local(), remote: remote(at: 200.5), synced: synced), .pull)
        XCTAssertEqual(toServer.action(local: local(), remote: remote(at: 200.5), synced: synced), .none)
    }

    func testBothVersionsAreKeptWhenBothSidesChanged() {
        XCTAssertEqual(bidirectional.action(local: local(at: 300), remote: remote(at: 250), synced: synced), .resolve(keepLocal: true))
        XCTAssertEqual(bidirectional.action(local: local(at: 240), remote: remote(at: 250), synced: synced), .resolve(keepLocal: false))
        XCTAssertEqual(bidirectional.action(local: local(5), remote: remote(), synced: nil), .resolve(keepLocal: false))
        XCTAssertEqual(toServer.action(local: local(5), remote: remote(), synced: nil), .resolve(keepLocal: true))
        XCTAssertEqual(toClient.action(local: local(5), remote: remote(), synced: synced), .resolve(keepLocal: false))
    }

    func testStateOfOlderVersionsIsAdopted() {
        let legacy = SyncedItem(isDirectory: false, size: 10, localModificationTime: 100, remoteModificationTime: nil, isLegacy: true)
        XCTAssertEqual(bidirectional.action(local: local(at: 100.7), remote: remote(), synced: legacy), .adopt)
    }

    func testSameSizeAndDateAreNotTakenForTheSameContent() {
        XCTAssertEqual(bidirectional.action(local: local(at: 200), remote: remote(at: 200), synced: nil), .resolve(keepLocal: true))
    }

    func testAnUnknownRemoteVersionIsNotTrusted() {
        let unconfirmed = SyncedItem(isDirectory: false, size: 10, localModificationTime: 100, remoteModificationTime: nil)
        XCTAssertEqual(bidirectional.action(local: local(), remote: remote(), synced: unconfirmed), .pull)
        XCTAssertEqual(bidirectional.action(local: nil, remote: remote(), synced: unconfirmed), .pull)
    }

    func testAFolderThatCannotBeListedOnlyReceivesChanges() {
        let rules = SyncRules(mode: .clientToServer, mayDeleteRemote: true, remoteIsKnown: false)
        XCTAssertEqual(rules.action(local: local(), remote: nil, synced: nil), .push)
        XCTAssertEqual(rules.action(local: local(), remote: nil, synced: synced), .none)
        XCTAssertEqual(rules.action(local: local(11), remote: nil, synced: synced), .push)
        XCTAssertEqual(rules.action(local: nil, remote: nil, synced: synced), .forget)
    }
}
