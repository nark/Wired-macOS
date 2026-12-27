//
//  DashboardSummaryTests.swift
//  Wired 3Tests
//

import Foundation
import Testing
import WiredSwift
@testable import Wired_Client

struct DashboardSummaryTests {
    private let now = Date(timeIntervalSince1970: 1_798_400_000)

    private func event(_ kind: WiredServerEvent, hoursAgo: Double, login: String = "alice",
                       ip: String = "192.0.2.1", parameters: [String] = []) -> WiredServerEventRecord {
        WiredServerEventRecord(eventCode: kind.rawValue, time: now.addingTimeInterval(-hoursAgo * 3600),
                               parameters: parameters, nick: login, login: login, ip: ip)
    }

    @Test
    func repeatedFailuresFromOneAddressAreOfferedToBeBanned() {
        var summary = DashboardSummary()
        let failures = (0..<6).map { event(.userLoginFailed, hoursAgo: Double($0), login: "root", ip: "203.0.113.42") }
        summary.apply(events: failures + [event(.userLoginFailed, hoursAgo: 1, ip: "198.51.100.7")], now: now)

        #expect(summary.failuresLast24h == 7)
        let items = summary.attentionItems(checkedEvents: true, checkedLog: true)
        #expect(items.first?.severity == .security)
        #expect(items.first?.addressToBan == "203.0.113.42")
        #expect(!items.contains { $0.addressToBan == "198.51.100.7" })
    }

    @Test
    func oldFailuresDoNotAlarm() {
        var summary = DashboardSummary()
        summary.apply(events: (0..<10).map { event(.userLoginFailed, hoursAgo: 30 + Double($0)) }, now: now)

        #expect(summary.failuresLast24h == 0)
        let items = summary.attentionItems(checkedEvents: true, checkedLog: true)
        #expect(items.map(\.severity) == [.ok])
    }

    @Test
    func theWeekIsCountedPerDayAndPerAccount() {
        var summary = DashboardSummary()
        summary.apply(events: [
            event(.userLoggedIn, hoursAgo: 1),
            event(.userLoggedIn, hoursAgo: 2),
            event(.userLoggedIn, hoursAgo: 50, login: "bob"),
            event(.transferCompletedFileUpload, hoursAgo: 1, parameters: ["/a", "1000"]),
            event(.transferStoppedFileUpload, hoursAgo: 1, login: "bob", parameters: ["/b", "400"]),
            event(.transferCompletedFileDownload, hoursAgo: 3, login: "bob", parameters: ["/c", "5000"]),
            event(.fileListedDirectory, hoursAgo: 0.5, parameters: ["/"])
        ], now: now)

        #expect(summary.logins.count == 7)
        #expect(summary.logins.map(\.logins).reduce(0, +) == 3)
        #expect(summary.accountsSeen == 2)
        #expect(summary.mostActive?.login == "alice")
        #expect(summary.topUploader?.login == "alice")
        #expect(summary.topDownloader?.login == "bob")
        #expect(summary.uploadedBytes == 1400)
        #expect(summary.downloadedBytes == 5000)
        // Looking at a folder is not news.
        #expect(!summary.recentEvents.contains { $0.eventCode == WiredServerEvent.fileListedDirectory.rawValue })
    }

    @Test
    func errorsOfTheLogAreToCheckAndNothingIsClaimedUnchecked() {
        var summary = DashboardSummary()
        summary.apply(log: [
            WiredLogEntry(time: now.addingTimeInterval(-60), level: .error, message: "disk full"),
            WiredLogEntry(time: now.addingTimeInterval(-48 * 3600), level: .error, message: "old")
        ], now: now)

        #expect(summary.logErrorsLast24h == 1)
        #expect(summary.attentionItems(checkedEvents: false, checkedLog: true).map(\.severity) == [.warning])
        #expect(DashboardSummary().attentionItems(checkedEvents: false, checkedLog: false).isEmpty)
    }
}

struct DashboardWrongPasswordTests {
    @Test
    func wrongPasswordsOfTheKeyExchangeAreReadFromTheLog() {
        let now = Date()
        let line = "Password mismatch for 'root' during key exchange, ECDSA validation failed"
        #expect(DashboardSummary.loginOfWrongPassword(line) == "root")
        #expect(DashboardSummary.loginOfWrongPassword("Cannot listen on port 4871") == nil)

        var summary = DashboardSummary()
        summary.apply(log: (0..<6).map { _ in WiredLogEntry(time: now, level: .error, message: line) }, now: now)
        #expect(summary.logErrorsLast24h == 0)
        let items = summary.attentionItems(checkedEvents: true, checkedLog: true)
        #expect(items.first?.id == "wrong-passwords")
        #expect(items.first?.section == .log)
    }
}

struct DashboardNewerServerTests {
    @Test
    func failuresRecordedAsEventsAreNotCountedTwice() {
        let now = Date()
        let line = "Password mismatch for 'root' during key exchange, ECDSA validation failed"
        var summary = DashboardSummary()
        summary.apply(log: (0..<6).map { _ in WiredLogEntry(time: now, level: .error, message: line) }, now: now)
        summary.apply(events: (0..<6).map { _ in
            WiredServerEventRecord(eventCode: WiredServerEvent.userLoginFailed.rawValue, time: now,
                                   parameters: [], nick: "", login: "root", ip: "203.0.113.42")
        }, now: now)
        let items = summary.attentionItems(checkedEvents: true, checkedLog: true)
        #expect(items.map(\.id) == ["failures-203.0.113.42"])
    }
}
