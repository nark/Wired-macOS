import Foundation
import Testing
import WiredSwift
@testable import Wired_Client

struct TransferLimitTests {
    @Test
    func aLimitOfSpeedIsTypedInThousandsOfBytes() {
        var limit = SpeedLimit()
        limit.kilobytesPerSecond = 100
        #expect(limit.bytesPerSecond == 100_000)
        #expect(SpeedLimit(bytesPerSecond: 100_000).kilobytesPerSecond == 100)
        limit.kilobytesPerSecond = 0
        #expect(limit.bytesPerSecond == 0)
    }

    @Test
    func showingALimitDoesNotChangeIt() {
        // Set by an earlier version, where a KB was 1024 bytes, or by hand in the configuration.
        for value: UInt32 in [102_400, 500, 1, 1_499, .max] {
            var limit = SpeedLimit(bytesPerSecond: value)
            #expect(limit.kilobytesPerSecond > 0)
            limit.kilobytesPerSecond = limit.kilobytesPerSecond
            #expect(limit.bytesPerSecond == value)
        }
    }

    @Test
    func aLimitStaysWithinWhatTheProtocolHolds() {
        var limit = SpeedLimit()
        limit.kilobytesPerSecond = .max
        #expect(limit.bytesPerSecond == 4_294_967_000)
        limit.kilobytesPerSecond = -5
        #expect(limit.bytesPerSecond == 0)
    }

    @Test @MainActor
    func aPlaceInTheQueueDoesNotUndoAPause() {
        let transfer = Transfer(name: "a.bin", type: .download)
        transfer.advance(to: .queued, queuePosition: 4)
        #expect(transfer.state == .queued)
        #expect(transfer.queuePosition == 4)
        transfer.advance(to: .running)
        #expect(transfer.queuePosition == 0)

        for asked: TransferState in [.pausing, .stopping, .removing] {
            transfer.state = asked
            transfer.advance(to: .queued, queuePosition: 2)
            transfer.advance(to: .running)
            #expect(transfer.state == asked)
        }
    }
}
