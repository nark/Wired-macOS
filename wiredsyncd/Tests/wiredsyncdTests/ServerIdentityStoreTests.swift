import XCTest
@testable import wiredsyncd

/// The daemon holds passwords and files: it must only talk to the servers it knows.
final class ServerIdentityStoreTests: XCTestCase {
    private var folder: URL!
    private var fileURL: URL { folder.appendingPathComponent("known-servers.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// A damaged file must not turn into "never met anyone": whoever answers would get the password.
    func testAnUnreadableFileOnlyLeavesTheServersAcceptedInTheApp() throws {
        try Data("{\"example.org".utf8).write(to: fileURL)
        var lines: [String] = []
        let store = ServerIdentityStore(fileURL: fileURL, acceptedInApp: { host, _ in host == "example.org" ? "aa11" : nil },
                                        postQuantumAcceptedInApp: { host, _ in host == "example.org" ? "pq11" : nil },
                                        log: { lines.append($0) })
        XCTAssertTrue(store.accepts(fingerprint: "aa11", host: "example.org", port: 4871))
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: "pq11", host: "example.org", port: 4871))
        XCTAssertFalse(store.accepts(fingerprint: "bb22", host: "example.org", port: 4871))
        XCTAssertFalse(store.acceptsPostQuantum(fingerprint: nil, host: "example.org", port: 4871))
        XCTAssertFalse(store.accepts(fingerprint: "aa11", host: "other.example.org", port: 4871))
        XCTAssertFalse(store.accepts(fingerprint: "", host: "other.example.org", port: 4871))
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "{\"example.org")
        XCTAssertTrue(lines.contains { $0.hasPrefix("identity.store_unreadable") })
    }

    func testFirstIdentityIsRememberedAcrossRestarts() throws {
        XCTAssertTrue(ServerIdentityStore(fileURL: fileURL).accepts(fingerprint: "aa11", host: "example.org", port: 4871))

        let restarted = ServerIdentityStore(fileURL: fileURL)
        XCTAssertTrue(restarted.accepts(fingerprint: "aa11", host: "example.org", port: 4871))
        XCTAssertFalse(restarted.accepts(fingerprint: "bb22", host: "example.org", port: 4871))
        // Another server, even on the same host, has its own identity.
        XCTAssertTrue(restarted.accepts(fingerprint: "bb22", host: "example.org", port: 4872))

        let mode = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testKnownServerThatShowsNoIdentityIsRefused() {
        let store = ServerIdentityStore(fileURL: fileURL)
        XCTAssertTrue(store.accepts(fingerprint: "aa11", host: "example.org", port: 4871))

        XCTAssertFalse(store.accepts(fingerprint: "", host: "example.org", port: 4871))
        XCTAssertTrue(store.accepts(fingerprint: "aa11", host: "example.org", port: 4871))
    }

    func testServerWithoutIdentityIsServedButNotRemembered() {
        let store = ServerIdentityStore(fileURL: fileURL)

        XCTAssertTrue(store.accepts(fingerprint: "", host: "old.example.org", port: 4871))
        XCTAssertTrue(store.accepts(fingerprint: "aa11", host: "old.example.org", port: 4871))
        XCTAssertFalse(store.accepts(fingerprint: "", host: "old.example.org", port: 4871))
    }

    func testChangeAcceptedInWiredClientIsFollowed() {
        var acceptedInApp: String?
        var lines: [String] = []
        let store = ServerIdentityStore(fileURL: fileURL, acceptedInApp: { _, _ in acceptedInApp }, log: { lines.append($0) })
        XCTAssertTrue(store.accepts(fingerprint: "aa11", host: "example.org", port: 4871))

        XCTAssertFalse(store.accepts(fingerprint: "bb22", host: "example.org", port: 4871))
        XCTAssertTrue(lines.last?.contains("identity.refused") == true)

        acceptedInApp = "bb22"
        XCTAssertTrue(store.accepts(fingerprint: "bb22", host: "example.org", port: 4871))
        XCTAssertFalse(store.accepts(fingerprint: "aa11", host: "example.org", port: 4871))
        // What the app accepted says nothing about a server that shows no identity at all.
        acceptedInApp = ""
        XCTAssertFalse(store.accepts(fingerprint: "", host: "example.org", port: 4871))
    }

    // MARK: - Post-quantum identity

    func testPostQuantumIdentityIsExpectedOnceSeen() {
        var lines: [String] = []
        let store = ServerIdentityStore(fileURL: fileURL, log: { lines.append($0) })

        // A server that never showed one may keep coming without.
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: nil, host: "example.org", port: 4871))
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: "pq11", host: "example.org", port: 4871))
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: "pq11", host: "example.org", port: 4871))
        // Once seen, neither its absence nor another one is accepted.
        XCTAssertFalse(store.acceptsPostQuantum(fingerprint: nil, host: "example.org", port: 4871))
        XCTAssertFalse(store.acceptsPostQuantum(fingerprint: "pq22", host: "example.org", port: 4871))
        XCTAssertTrue(lines.contains { $0.contains("identity.refused") && $0.contains("no_identity") })
        XCTAssertTrue(lines.contains { $0.contains("identity.refused") && $0.contains("changed") })

        // The classical identity of the same server is a separate entry.
        XCTAssertTrue(store.accepts(fingerprint: "aa11", host: "example.org", port: 4871))
        XCTAssertTrue(ServerIdentityStore(fileURL: fileURL).acceptsPostQuantum(fingerprint: "pq11", host: "example.org", port: 4871))
        XCTAssertFalse(ServerIdentityStore(fileURL: fileURL).acceptsPostQuantum(fingerprint: nil, host: "example.org", port: 4871))
    }

    func testPostQuantumIdentityAcceptedInTheAppIsFollowed() {
        var acceptedInApp: String?
        let store = ServerIdentityStore(fileURL: fileURL, postQuantumAcceptedInApp: { _, _ in acceptedInApp })
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: "pq11", host: "example.org", port: 4871))

        acceptedInApp = "pq33"
        XCTAssertFalse(store.acceptsPostQuantum(fingerprint: "pq22", host: "example.org", port: 4871))
        acceptedInApp = "pq22"
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: "pq22", host: "example.org", port: 4871))
        acceptedInApp = nil
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: "pq22", host: "example.org", port: 4871))
        // Going without is never taken from the app: its absence there says nothing.
        XCTAssertFalse(store.acceptsPostQuantum(fingerprint: nil, host: "example.org", port: 4871))
    }

    func testARefusalIsReportedToTheConnectionThatAsked() {
        let store = ServerIdentityStore(fileURL: fileURL)
        XCTAssertTrue(store.accepts(fingerprint: "aa11", host: "example.org", port: 4871))
        XCTAssertTrue(store.acceptsPostQuantum(fingerprint: "pq11", host: "example.org", port: 4871))

        let accepted = IdentityVerdict()
        XCTAssertTrue(store.handler(host: "example.org", port: 4871, verdict: accepted)("aa11", false, true))
        XCTAssertTrue(store.postQuantumHandler(host: "example.org", port: 4871, verdict: accepted)("pq11"))
        XCTAssertFalse(accepted.wasRefused)

        let changed = IdentityVerdict()
        XCTAssertFalse(store.handler(host: "example.org", port: 4871, verdict: changed)("bb22", false, true))
        XCTAssertTrue(changed.wasRefused)

        let changedPostQuantum = IdentityVerdict()
        XCTAssertFalse(store.postQuantumHandler(host: "example.org", port: 4871, verdict: changedPostQuantum)("pq22"))
        XCTAssertTrue(changedPostQuantum.wasRefused)

        let message = ServerIdentityStore.refusalDescription(host: "example.org", port: 4871)
        XCTAssertTrue(message.contains("example.org:4871"))
        XCTAssertTrue(message.contains("Wired Client"))
    }
}
