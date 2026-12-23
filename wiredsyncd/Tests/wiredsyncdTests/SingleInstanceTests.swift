import Darwin
import XCTest
@testable import wiredsyncd

final class SingleInstanceTests: XCTestCase {
    private var paths: PathLayout!

    override func setUpWithError() throws {
        // Short: the path of a socket has little room.
        let folder = "/tmp/wsd-\(UUID().uuidString.prefix(8))"
        paths = PathLayout(environment: [PathLayout.appSupportDirEnv: folder])
        try paths.ensureDirectories()
    }

    override func tearDown() { try? FileManager.default.removeItem(at: paths.baseDir) }

    func testASecondDaemonDoesNotStart() throws {
        var first: SingleInstance? = try SingleInstance(paths: paths, patience: 0)
        XCTAssertThrowsError(try SingleInstance(paths: paths, patience: 0.3)) { XCTAssertTrue($0 is SingleInstance.AlreadyRunning) }
        withExtendedLifetime(first) {}
        first = nil
        XCTAssertNoThrow(try SingleInstance(paths: paths, patience: 0))
    }

    func testTheNewOneWaitsForTheFormerToLeave() throws {
        var first: SingleInstance? = try SingleInstance(paths: paths, patience: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { first = nil }
        XCTAssertNoThrow(try SingleInstance(paths: paths, patience: 5))
        XCTAssertNil(first)
    }

    /// Up to version 31 a daemon holds no lock, and a dead one leaves its socket behind.
    func testAnOlderDaemonIsKnownByItsAnswer() throws {
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = socketAddr(path: paths.socketPath.path)
        let length = socklen_t(MemoryLayout<sa_family_t>.size + MemoryLayout.size(ofValue: address.sun_path))
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, length) } }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 4), 0)
        XCTAssertThrowsError(try SingleInstance(paths: paths, patience: 0.3))
        close(listener)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.socketPath.path))
        XCTAssertNoThrow(try SingleInstance(paths: paths, patience: 0))
    }

    func testUnknownArgumentsAreRefused() {
        XCTAssertEqual(LaunchRequest(arguments: []), .run)
        XCTAssertEqual(LaunchRequest(arguments: ["--version"]), .version)
        XCTAssertEqual(LaunchRequest(arguments: ["--help"]), .refused("--help"))
    }
}
