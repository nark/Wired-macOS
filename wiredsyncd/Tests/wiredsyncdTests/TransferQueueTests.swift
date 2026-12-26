import WiredSwift
import XCTest
@testable import wiredsyncd

/// A server that limits its transfers makes the daemon wait: nothing of it is an error.
final class TransferQueueTests: XCTestCase {
    private let spec = P7Spec()

    private func message(_ name: String, _ fields: [String: Any] = [:]) -> P7Message {
        let message = P7Message(withName: name, spec: spec)
        for (field, value) in fields { message.addParameter(field: field, value: value) }
        return message
    }

    func testWaitsForItsTurnHoweverLongAndAnswersPings() throws {
        var incoming = (1...2_000).reversed().map { message("wired.transfer.queue", ["wired.file.path": "/a", "wired.transfer.queue_position": UInt32($0)]) }
        incoming.append(message("wired.send_ping", ["wired.transaction": UInt32(7)]))
        incoming.append(message("wired.transfer.download", ["wired.transfer.data": UInt64(12)]))
        var answers: [P7Message] = []
        let start = try SyncPairWorker.awaitTransferMessage("wired.transfer.download", reading: { incoming.removeFirst() }, answering: { answers.append($0) })
        XCTAssertEqual(start.uint64(forField: "wired.transfer.data"), 12)
        XCTAssertEqual(answers.map(\.name), ["wired.ping"])
        XCTAssertEqual(answers.first?.uint32(forField: "wired.transaction"), 7)
    }

    func testARefusalAfterWaitingIsReported() {
        var incoming = [message("wired.transfer.queue", ["wired.transfer.queue_position": UInt32(1)]),
                        message("wired.error", ["wired.error.string": "wired.error.file_exists"])]
        XCTAssertThrowsError(try SyncPairWorker.awaitTransferMessage("wired.transfer.upload_ready", reading: { incoming.removeFirst() }, answering: { _ in }))
    }

    func testACancellationIsNoticedAtTheNextPosition() async {
        let position = message("wired.transfer.queue", ["wired.transfer.queue_position": UInt32(1)])
        let task = Task {
            try SyncPairWorker.awaitTransferMessage("wired.transfer.download", reading: { usleep(5_000); return position }, answering: { _ in })
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("it went on")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
