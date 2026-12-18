import XCTest
@testable import Wired_Client

/// A folder listing comes from the server and must not be able to write outside the folder.
final class DownloadPathTests: XCTestCase {
    func testEntriesInsideTheFolderKeepTheirRelativePath() {
        XCTAssertEqual(DownloadPath.relative(full: "/Music/Album/01.mp3", root: "/Music"), "Album/01.mp3")
        XCTAssertEqual(DownloadPath.relative(full: "/Music//Album/01.mp3", root: "/Music/"), "Album/01.mp3")
        XCTAssertEqual(DownloadPath.relative(full: "/a..b/c\\d", root: "/"), "a..b/c\\d")
    }

    func testEntriesThatWouldLeaveTheFolderAreRefused() {
        XCTAssertNil(DownloadPath.relative(full: "/Music/../../Library/LaunchAgents/x.plist", root: "/Music"))
        XCTAssertNil(DownloadPath.relative(full: "/Music/Album/../../../x", root: "/Music"))
        XCTAssertNil(DownloadPath.relative(full: "/Music/./x", root: "/Music"))
        XCTAssertNil(DownloadPath.relative(full: "/Music/a\0b", root: "/Music"))
    }

    func testEntriesFromElsewhereAreRefused() {
        XCTAssertNil(DownloadPath.relative(full: "/Other/file", root: "/Music"))
        XCTAssertNil(DownloadPath.relative(full: "/Musical/file", root: "/Music"))
        XCTAssertNil(DownloadPath.relative(full: "../../etc/passwd", root: "/Music"))
        XCTAssertNil(DownloadPath.relative(full: "/Music", root: "/Music"))
    }
}

/// Sizes announced by a server must not be able to stop the app.
final class ClampedByteCountTests: XCTestCase {
    func testSizesOutOfRangeAreClamped() {
        XCTAssertEqual(clampedByteCount(UInt64(10), UInt64(5)), 15)
        XCTAssertEqual(clampedByteCount(UInt64.max, UInt64(1)), Int64.max)
        XCTAssertEqual(clampedByteCount(UInt64(Int64.max), UInt64(Int64.max)), Int64.max)
        XCTAssertEqual(clampedByteCount(UInt64.max), Int64.max)
    }
}

final class DownloadQuarantineTests: XCTestCase {
    func testDownloadedFileIsMarkedAsComingFromTheNetwork() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("quarantine-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertEqual(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0), -1)
        DownloadQuarantine.mark(path: file.path)
        XCTAssertGreaterThan(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0), 0)
    }
}
