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
}
