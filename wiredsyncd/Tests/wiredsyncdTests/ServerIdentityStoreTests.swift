import XCTest
@testable import wiredsyncd

/// The daemon holds passwords and files: it must only talk to the servers it knows. The decisions
/// themselves are tested with `KnownServerIdentities`, in WiredSwift.
final class ServerIdentityStoreTests: XCTestCase {
    private var folder: URL!
    private var fileURL: URL { folder.appendingPathComponent("known-servers.json") }
    private var lines: [String] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lines = []
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func store(acceptedInApp: @escaping (String, Int) -> ServerIdentityStore.AcceptedIdentities? = { _, _ in nil }) -> ServerIdentityStore {
        ServerIdentityStore(fileURL: fileURL, acceptedInApp: acceptedInApp, log: { self.lines.append($0) })
    }

    /// One connection, as the socket makes it: the post-quantum identity first, then the other.
    private func connects(_ store: ServerIdentityStore, _ classical: String, _ postQuantum: String?,
                          verdict: IdentityVerdict? = nil) -> Bool {
        let trust = store.handlers(host: "example.org", port: 4871, verdict: verdict)
        return trust.postQuantum(postQuantum) && trust.identity(classical, false, true)
    }

    func testIdentitiesAreRememberedAcrossRestarts() throws {
        XCTAssertTrue(connects(store(), "aa11", "pq11"))
        XCTAssertEqual(lines.filter { $0.hasPrefix("identity.recorded") }.count, 2)

        let restarted = store()
        XCTAssertTrue(connects(restarted, "aa11", "pq11"))
        XCTAssertFalse(connects(restarted, "bb22", "pq11"))
        XCTAssertTrue(lines.last?.contains("kind=classical reason=changed") == true)
        XCTAssertFalse(connects(restarted, "aa11", nil))
        XCTAssertTrue(lines.last?.contains("kind=post_quantum reason=no_identity") == true)
    }

    /// The file written by the previous versions of the daemon is read as it is.
    func testTheFileOfEarlierVersionsIsUnderstood() throws {
        try Data(#"{"example.org:4871":"aa11","example.org:4871#pq":"pq11"}"#.utf8).write(to: fileURL)
        XCTAssertTrue(connects(store(), "aa11", "pq11"))
        XCTAssertFalse(connects(store(), "bb22", "pq11"))
    }

    func testARefusedConnectionRecordsNothing() throws {
        XCTAssertTrue(connects(store(), "aa11", nil))
        XCTAssertFalse(connects(store(), "bb22", "pq22"))
        XCTAssertTrue(connects(store(), "aa11", "pq11"))
    }

    func testChangeAcceptedInWiredClientIsFollowed() {
        var accepted: ServerIdentityStore.AcceptedIdentities?
        let store = store(acceptedInApp: { _, _ in accepted })
        XCTAssertTrue(connects(store, "aa11", "pq11"))
        XCTAssertFalse(connects(store, "bb22", "pq22"))

        accepted = .init(classical: "bb22", postQuantum: "pq22")
        XCTAssertTrue(connects(store, "bb22", "pq22"))
        XCTAssertTrue(lines.last?.contains("identity.updated") == true)
        XCTAssertFalse(connects(store, "aa11", "pq11"))
    }

    /// A damaged file must not turn into "never met anyone": whoever answers would get the password.
    func testAnUnreadableFileOnlyLeavesTheServersAcceptedInTheApp() throws {
        try Data("{\"example.org".utf8).write(to: fileURL)
        XCTAssertFalse(connects(store(), "aa11", "pq11"))
        XCTAssertTrue(lines.first?.hasPrefix("identity.store_unreadable") == true)
        XCTAssertTrue(lines.last?.contains("reason=store_unreadable") == true)

        XCTAssertTrue(connects(store(acceptedInApp: { _, _ in .init(classical: "aa11", postQuantum: "pq11") }), "aa11", "pq11"))
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "{\"example.org")
    }

    func testARefusalIsReportedToTheConnectionThatAsked() {
        let store = store()
        let accepted = IdentityVerdict()
        XCTAssertTrue(connects(store, "aa11", "pq11", verdict: accepted))
        XCTAssertFalse(accepted.wasRefused)

        for (classical, postQuantum) in [("bb22", "pq11"), ("aa11", "pq22")] {
            let refused = IdentityVerdict()
            XCTAssertFalse(connects(store, classical, postQuantum, verdict: refused))
            XCTAssertTrue(refused.wasRefused)
        }

        let message = ServerIdentityStore.refusalDescription(host: "example.org", port: 4871)
        XCTAssertTrue(message.contains("example.org:4871"))
        XCTAssertTrue(message.contains("Wired Client"))
    }
}

final class DaemonVersionTests: XCTestCase {
    /// Wired Client replaces the installed daemon when its version is not the one it expects. If
    /// the two numbers differed, it would replace it at every launch.
    func testTheAppExpectsThisVersionOfTheDaemon() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repository.appendingPathComponent("Wired 3/Features/Files/FileSyncSupport.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("expectedDaemonVersion = \"\(kDaemonVersion)\""))
    }
}
