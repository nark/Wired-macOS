//
//  ServerDashboardSummary.swift
//  Wired 3
//
//  What the dashboard of the administration shows, computed from the answers of the server.
//

import Foundation
import WiredSwift

/// One thing the administrator may want to look at, with where to go to do something about it.
struct DashboardAttentionItem: Identifiable, Equatable {
    enum Severity: Int, Comparable {
        case ok, info, warning, security
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let id: String
    let severity: Severity
    let text: String
    let section: ServerSettingsCategory?
    /// An address seen failing to log in again and again, offered to be banned.
    let addressToBan: String?
}

/// One day of the activity chart.
struct DashboardDay: Identifiable, Equatable {
    var id: Date { day }
    let day: Date
    let logins: Int
    let failures: Int
}

/// What the dashboard shows, computed from the answers of the server: kept apart from the view to be tested.
struct DashboardSummary: Equatable {
    static let failedLoginThreshold = 5

    var logins: [DashboardDay] = []
    var failuresLast24h = 0
    var failingAddresses: [(address: String, count: Int)] = []
    var logErrorsLast24h = 0
    /// Wrong passwords the server turns away during the key exchange: it logs them, with the login
    /// but without the address, and records no event for them.
    var wrongPasswordsLast24h: [(login: String, count: Int)] = []
    var logWarningsLast24h = 0
    var recentEvents: [WiredServerEventRecord] = []
    /// The week seen from the events: who came, who sent and fetched the most.
    var accountsSeen = 0
    var mostActive: (login: String, count: Int)?
    var topUploader: (login: String, bytes: Int64)?
    var topDownloader: (login: String, bytes: Int64)?
    var uploadedBytes: Int64 = 0
    var downloadedBytes: Int64 = 0
    var hasGuestAccount = false
    var bansExpiringSoon = 0

    static func == (lhs: DashboardSummary, rhs: DashboardSummary) -> Bool {
        lhs.logins == rhs.logins && lhs.failuresLast24h == rhs.failuresLast24h
            && lhs.failingAddresses.map(\.address) == rhs.failingAddresses.map(\.address)
            && lhs.logErrorsLast24h == rhs.logErrorsLast24h
            && lhs.wrongPasswordsLast24h.map(\.login) == rhs.wrongPasswordsLast24h.map(\.login) && lhs.logWarningsLast24h == rhs.logWarningsLast24h
            && lhs.recentEvents == rhs.recentEvents && lhs.accountsSeen == rhs.accountsSeen
            && lhs.mostActive?.login == rhs.mostActive?.login && lhs.topUploader?.login == rhs.topUploader?.login
            && lhs.topDownloader?.login == rhs.topDownloader?.login
            && lhs.uploadedBytes == rhs.uploadedBytes && lhs.downloadedBytes == rhs.downloadedBytes
            && lhs.hasGuestAccount == rhs.hasGuestAccount
            && lhs.bansExpiringSoon == rhs.bansExpiringSoon
    }

    /// Events that only say someone looked at something: they would drown what happened.
    static let quietEvents: Set<WiredServerEvent> = [
        .userGotInfo, .userGotUsers, .fileListedDirectory, .fileGotInfo, .fileSearched, .filePreviewedFile,
        .accountListedUsers, .accountListedGroups, .accountReadUser, .accountReadGroup,
        .boardGotBoards, .boardGotThreads, .boardGotThread, .boardGotBoardInfo, .boardSearched,
        .logGotLog, .eventsGotEvents, .settingsGotSettings, .banlistGotBans,
        .trackerGotCategories, .trackerGotServers
    ]

    mutating func apply(events: [WiredServerEventRecord], now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        var logins: [Date: Int] = [:]
        var failures: [Date: Int] = [:]
        var addresses: [String: Int] = [:]
        var loginsByAccount: [String: Int] = [:]
        var uploads: [String: Int64] = [:]
        var downloads: [String: Int64] = [:]
        let dayAgo = now.addingTimeInterval(-24 * 3600)
        failuresLast24h = 0

        for event in events {
            guard let kind = WiredServerEvent(rawValue: event.eventCode) else { continue }
            let day = calendar.startOfDay(for: event.time)
            switch kind {
            case .userLoggedIn:
                logins[day, default: 0] += 1
                if !event.login.isEmpty { loginsByAccount[event.login, default: 0] += 1 }
            // The bytes sent, whole or until stopped, are the second parameter.
            case .transferCompletedFileUpload, .transferStoppedFileUpload:
                uploads[event.login, default: 0] += Self.bytes(of: event)
            case .transferCompletedFileDownload, .transferStoppedFileDownload:
                downloads[event.login, default: 0] += Self.bytes(of: event)
            case .userLoginFailed:
                failures[day, default: 0] += 1
                if event.time >= dayAgo {
                    failuresLast24h += 1
                    if !event.ip.isEmpty { addresses[event.ip, default: 0] += 1 }
                }
            default:
                break
            }
        }

        self.logins = (0..<7).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DashboardDay(day: day, logins: logins[day] ?? 0, failures: failures[day] ?? 0)
        }
        accountsSeen = loginsByAccount.count
        mostActive = loginsByAccount.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { (login: $0.key, count: $0.value) }
        topUploader = uploads.filter { $0.value > 0 }.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { (login: $0.key, bytes: $0.value) }
        topDownloader = downloads.filter { $0.value > 0 }.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { (login: $0.key, bytes: $0.value) }
        uploadedBytes = uploads.values.reduce(0, +)
        downloadedBytes = downloads.values.reduce(0, +)
        failingAddresses = addresses
            .filter { $0.value >= Self.failedLoginThreshold }
            .sorted { $0.value > $1.value }
            .map { (address: $0.key, count: $0.value) }
        recentEvents = Array(events
            .filter { event in
                guard let kind = WiredServerEvent(rawValue: event.eventCode) else { return false }
                return !Self.quietEvents.contains(kind)
            }
            .sorted { $0.time > $1.time }
            .prefix(6))
    }

    private static func bytes(of event: WiredServerEventRecord) -> Int64 {
        guard event.parameters.count >= 2 else { return 0 }
        return max(Int64(event.parameters[1]) ?? 0, 0)
    }

    mutating func apply(log: [WiredLogEntry], now: Date) {
        let dayAgo = now.addingTimeInterval(-24 * 3600)
        let recent = log.filter { $0.time >= dayAgo }
        var wrongPasswords: [String: Int] = [:]
        var errors = 0
        for entry in recent where entry.level == .error {
            if let login = Self.loginOfWrongPassword(entry.message) {
                wrongPasswords[login, default: 0] += 1
            } else {
                errors += 1
            }
        }
        logErrorsLast24h = errors
        wrongPasswordsLast24h = wrongPasswords
            .sorted { $0.value > $1.value }
            .map { (login: $0.key, count: $0.value) }
        logWarningsLast24h = recent.filter { $0.level == .warning }.count
    }

    /// The list of accounts carries a last login and transfer totals, but the server never fills them in:
    /// the week is read from the events instead.
    /// "Password mismatch for 'root' during key exchange, ECDSA validation failed", as written by the server.
    static func loginOfWrongPassword(_ message: String) -> String? {
        let prefix = "Password mismatch for '"
        guard let start = message.range(of: prefix),
              let end = message.range(of: "' during key exchange", range: start.upperBound..<message.endIndex)
        else { return nil }
        return String(message[start.upperBound..<end.lowerBound])
    }

    mutating func apply(accounts: [AccountSummary]) {
        hasGuestAccount = accounts.contains { $0.name == "guest" }
    }

    mutating func apply(bans: [BanListEntry], now: Date) {
        bansExpiringSoon = bans.filter {
            guard let end = $0.expirationDate else { return false }
            return end > now && end < now.addingTimeInterval(24 * 3600)
        }.count
    }

    /// What to look at, the most serious first; an all-clear line when there is nothing.
    func attentionItems(checkedEvents: Bool, checkedLog: Bool) -> [DashboardAttentionItem] {
        var items: [DashboardAttentionItem] = []

        for entry in failingAddresses.prefix(3) {
            items.append(DashboardAttentionItem(
                id: "failures-\(entry.address)",
                severity: .security,
                text: String(format: NSLocalizedString("%lld failed logins in 24 hours from %@", comment: ""),
                             entry.count, entry.address),
                section: .events,
                addressToBan: entry.address
            ))
        }

        // Servers from beta 30 record these as failed logins, with the address: the log is read
        // only for older ones, which record nothing.
        let wrongPasswords = wrongPasswordsLast24h.reduce(0) { $0 + $1.count }
        if failuresLast24h == 0 && wrongPasswords >= Self.failedLoginThreshold {
            let logins = wrongPasswordsLast24h.prefix(3).map(\.login)
            items.append(DashboardAttentionItem(
                id: "wrong-passwords",
                severity: .security,
                text: String(format: NSLocalizedString("%lld wrong passwords in 24 hours, for %@", comment: ""),
                             wrongPasswords, ListFormatter.localizedString(byJoining: logins)),
                section: .log,
                addressToBan: nil
            ))
        }

        if failingAddresses.isEmpty && failuresLast24h >= Self.failedLoginThreshold {
            items.append(DashboardAttentionItem(
                id: "failures",
                severity: .warning,
                text: String(format: NSLocalizedString("%lld failed logins in 24 hours", comment: ""), failuresLast24h),
                section: .events,
                addressToBan: nil
            ))
        }

        if logErrorsLast24h > 0 {
            items.append(DashboardAttentionItem(
                id: "log-errors",
                severity: .warning,
                text: String(format: NSLocalizedString("%lld errors in the server log in 24 hours", comment: ""), logErrorsLast24h),
                section: .log,
                addressToBan: nil
            ))
        }

        if hasGuestAccount {
            items.append(DashboardAttentionItem(
                id: "guest",
                severity: .info,
                text: NSLocalizedString("The guest account exists: anyone may log in without an account of their own", comment: ""),
                section: .accounts,
                addressToBan: nil
            ))
        }

        if bansExpiringSoon > 0 {
            items.append(DashboardAttentionItem(
                id: "bans",
                severity: .info,
                text: String(format: NSLocalizedString("%lld bans end within 24 hours", comment: ""), bansExpiringSoon),
                section: .bans,
                addressToBan: nil
            ))
        }

        if !items.contains(where: { $0.severity >= .warning }) {
            var checked: [String] = []
            if checkedEvents { checked.append(NSLocalizedString("no repeated failed logins", comment: "")) }
            if checkedLog { checked.append(NSLocalizedString("no error in the log in 24 hours", comment: "")) }
            if !checked.isEmpty {
                items.append(DashboardAttentionItem(
                    id: "ok",
                    severity: .ok,
                    text: ListFormatter.localizedString(byJoining: checked).capitalizedFirstLetter,
                    section: nil,
                    addressToBan: nil
                ))
            }
        }

        return items.sorted { $0.severity > $1.severity }
    }
}

private extension String {
    var capitalizedFirstLetter: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
