//
//  ServerLogFilterTests.swift
//  Wired 3Tests
//

import Foundation
import Testing
import WiredSwift
@testable import Wired_Client

struct ServerLogFilterTests {
    private let now = Date(timeIntervalSince1970: 1_798_400_000)

    private func line(_ level: WiredLogLevel, minutesAgo: Double, _ text: String = "line") -> WiredLogEntry {
        WiredLogEntry(time: now.addingTimeInterval(-minutesAgo * 60), level: level, message: text)
    }

    @Test
    func theLevelIsAThresholdNotAnExactMatch() {
        var filter = ServerLogFilter()
        filter.threshold = .warnings
        #expect(filter.matches(line(.error, minutesAgo: 1), now: now))
        #expect(filter.matches(line(.warning, minutesAgo: 1), now: now))
        #expect(!filter.matches(line(.info, minutesAgo: 1), now: now))
    }

    @Test
    func aPeriodKeepsOnlyItsLines() {
        var filter = ServerLogFilter()
        filter.period = .lastHour
        #expect(filter.matches(line(.info, minutesAgo: 30), now: now))
        #expect(!filter.matches(line(.info, minutesAgo: 90), now: now))
        filter.period = .last7Days
        #expect(filter.matches(line(.info, minutesAgo: 90), now: now))
    }

    @Test
    func aroundALineShowsEverythingNearIt() {
        var filter = ServerLogFilter()
        filter.searchText = "disk"
        filter.around(now)
        #expect(filter.matches(line(.debug, minutesAgo: 4, "anything"), now: now))
        #expect(!filter.matches(line(.error, minutesAgo: 6), now: now))
        #expect(!filter.isDefault)
    }
}
