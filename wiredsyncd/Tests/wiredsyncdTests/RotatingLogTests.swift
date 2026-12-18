import XCTest
@testable import wiredsyncd

final class RotatingLogTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("wiredsyncd-log-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func totalSize() throws -> Int {
        try files().reduce(0) { total, name in
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)
            return total + ((attributes[.size] as? Int) ?? 0)
        }
    }

    func testLogNeverExceedsItsBudget() throws {
        let log = RotatingLog(directory: directory, name: "d.log", maxBytes: 1_000, keep: 2)
        for index in 0..<2_000 { log.write("line \(index) " + String(repeating: "x", count: 40)) }

        XCTAssertEqual(try files(), ["d.log", "d.log.1", "d.log.2"])
        XCTAssertLessThanOrEqual(try totalSize(), 3_000)
    }

    func testNewestLinesAreKeptInOrder() throws {
        let log = RotatingLog(directory: directory, name: "d.log", maxBytes: 200, keep: 1)
        for index in 0..<100 { log.write("line \(index)") }

        let current = try String(contentsOf: directory.appendingPathComponent("d.log"), encoding: .utf8)
        let previous = try String(contentsOf: directory.appendingPathComponent("d.log.1"), encoding: .utf8)
        XCTAssertTrue(current.hasSuffix("line 99\n"))
        let lines = (previous + current).split(separator: "\n").map(String.init)
        let last = try XCTUnwrap(lines.first.flatMap { Int($0.dropFirst(5)) })
        XCTAssertEqual(lines, (last..<100).map { "line \($0)" })
    }

    func testAnOversizedFileFromAnEarlierRunIsRotatedAtOnce() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: 5_000).write(to: directory.appendingPathComponent("d.log"))

        let log = RotatingLog(directory: directory, name: "d.log", maxBytes: 1_000, keep: 1)
        log.write("after restart")

        let current = try String(contentsOf: directory.appendingPathComponent("d.log"), encoding: .utf8)
        XCTAssertEqual(current, "after restart\n")
    }

    func testKeepingNoOlderFileStillBoundsTheLog() throws {
        let log = RotatingLog(directory: directory, name: "d.log", maxBytes: 300, keep: 0)
        for index in 0..<500 { log.write("line \(index)") }

        XCTAssertEqual(try files(), ["d.log"])
        XCTAssertLessThanOrEqual(try totalSize(), 300)
    }
}
