//
//  ServerDashboardView.swift
//  Wired 3
//
//  The first page of the administration: how the server is doing, at a glance, and what to look at.
//  Everything comes from messages the server already answers; nothing is asked without its right.
//

import SwiftUI
import Charts
import WiredSwift

struct ServerDashboardView: View {
    let runtime: ConnectionRuntime
    let open: (ServerSettingsCategory) -> Void

    @State private var users: [MonitoredUser] = []
    @State private var accountCount: Int?
    @State private var groupCount: Int?
    @State private var bansCount: Int?
    @State private var summary = DashboardSummary()
    @State private var checkedEvents = false
    @State private var checkedLog = false
    @State private var isLoading = false
    @State private var lastRefresh: Date?
    @State private var addressPendingBan: String?
    @State private var lastError: Error?

    private var canViewMonitor: Bool { runtime.hasPrivilege("wired.account.user.get_users") }
    private var canViewEvents: Bool { runtime.hasPrivilege("wired.account.events.view_events") }
    private var canViewLog: Bool { runtime.hasPrivilege("wired.account.log.view_log") }
    private var canListAccounts: Bool { runtime.hasPrivilege("wired.account.account.list_accounts") }
    private var canListBans: Bool { runtime.hasPrivilege("wired.account.banlist.get_bans") }
    private var canAddBans: Bool { runtime.hasPrivilege("wired.account.banlist.add_bans") }

    private static let bytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private var attentionItems: [DashboardAttentionItem] {
        summary.attentionItems(checkedEvents: checkedEvents, checkedLog: checkedLog)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                tiles
                attentionCard
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        activityCard.frame(minWidth: 380)
                        connectedCard.frame(width: 260)
                    }
                    VStack(spacing: 12) {
                        activityCard
                        connectedCard
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        eventsCard.frame(minWidth: 380)
                        weekCard.frame(width: 260)
                    }
                    VStack(spacing: 12) {
                        eventsCard
                        weekCard
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task(id: runtime.id) { await refreshLoop() }
        .confirmationDialog(
            banDialogTitle,
            isPresented: Binding(get: { addressPendingBan != nil }, set: { if !$0 { addressPendingBan = nil } }),
            presenting: addressPendingBan
        ) { address in
            Button("Ban for 1 Day") { ban(address, for: 86_400) }
            Button("Ban for 1 Week") { ban(address, for: 7 * 86_400) }
            Button("Ban Permanently", role: .destructive) { ban(address, for: nil) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Nobody will be able to connect from this address until the ban ends. You can lift it in Bans.")
        }
        .errorAlert(error: $lastError, source: "Dashboard", serverName: nil, connectionID: runtime.id)
    }

    private var banDialogTitle: String {
        String(format: NSLocalizedString("Ban %@?", comment: ""), addressPendingBan ?? "")
    }

    // MARK: - Parts

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(runtime.serverInfo?.serverName ?? "")
                    .font(.title2.weight(.bold))
                Text(serverLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            if isLoading {
                ProgressView().controlSize(.small)
            } else if let lastRefresh {
                Text(String(format: NSLocalizedString("Updated %@", comment: ""),
                            lastRefresh.formatted(date: .omitted, time: .shortened)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await refreshAll() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(isLoading)
        }
    }

    private var serverLine: String {
        guard let info = runtime.serverInfo else { return "" }
        var parts: [String] = []
        if !info.applicationName.isEmpty { parts.append(info.applicationName) }
        if !info.applicationVersion.isEmpty { parts.append(info.serverVersion) }
        if !info.osName.isEmpty { parts.append(info.hostInfo) }
        let uptime = Date().timeIntervalSince(info.startTime)
        if uptime > 0, let duration = Self.uptimeFormatter.string(from: uptime) {
            parts.append(String(format: NSLocalizedString("online for %@", comment: ""), duration))
        }
        return parts.joined(separator: " · ")
    }

    private static let uptimeFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .full
        return formatter
    }()

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
            DashboardTile(
                title: "Connected Now",
                value: canViewMonitor ? "\(users.count)" : nil,
                detail: canViewMonitor ? connectedDetail : nil,
                missingPrivilege: "wired.account.user.get_users"
            ) { open(.monitor) }
            DashboardTile(
                title: "Transfers in Progress",
                value: canViewMonitor ? "\(users.filter { $0.activeTransfer != nil }.count)" : nil,
                detail: canViewMonitor ? transfersDetail : nil,
                missingPrivilege: "wired.account.user.get_users"
            ) { open(.monitor) }
            DashboardTile(
                title: "Shared Files",
                value: runtime.serverInfo.map { $0.filesCount.formatted() },
                detail: runtime.serverInfo.map { Self.bytes.string(fromByteCount: Int64(clamping: $0.filesSize)) },
                missingPrivilege: nil,
                action: nil
            )
            DashboardTile(
                title: "Accounts",
                value: accountCount.map { "\($0)" },
                detail: accountsDetail,
                missingPrivilege: canListAccounts ? nil : "wired.account.account.list_accounts"
            ) { open(.accounts) }
        }
    }

    private var connectedDetail: String {
        let idle = users.filter(\.idle).count
        return idle > 0
            ? String(format: NSLocalizedString("%lld idle", comment: ""), idle)
            : NSLocalizedString("everyone active", comment: "")
    }

    private var transfersDetail: String {
        let downloads = users.filter(\.isDownloading)
        let uploads = users.filter(\.isUploading)
        if downloads.isEmpty && uploads.isEmpty { return NSLocalizedString("none", comment: "") }
        let down = downloads.reduce(UInt64(0)) { $0 + $1.transferSpeed }
        let up = uploads.reduce(UInt64(0)) { $0 + $1.transferSpeed }
        let downSpeed = Self.bytes.string(fromByteCount: Int64(clamping: down))
        let upSpeed = Self.bytes.string(fromByteCount: Int64(clamping: up))
        return "↓ \(downloads.count) · \(downSpeed)/s   ↑ \(uploads.count) · \(upSpeed)/s"
    }

    private var accountsDetail: String? {
        guard let accountCount else { return nil }
        let users = String(format: NSLocalizedString("%lld users", comment: ""), accountCount)
        guard let groupCount else { return users }
        return users + " · " + String(format: NSLocalizedString("%lld groups", comment: ""), groupCount)
    }

    private var attentionCard: some View {
        DashboardCard(title: "To Look At") {
            if attentionItems.isEmpty {
                Text(checkedEvents || checkedLog ? "Nothing to report." : "Not checked: this account may not read the events or the log.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(attentionItems) { item in
                    HStack(spacing: 10) {
                        DashboardBadge(severity: item.severity)
                        Text(item.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let address = item.addressToBan, canAddBans {
                            Button("Ban Address…") { addressPendingBan = address }
                        }
                        if let section = item.section {
                            Button(section.dashboardActionTitle) { open(section) }
                        }
                    }
                    .padding(.vertical, 6)
                    if item.id != attentionItems.last?.id { Divider() }
                }
            }
            if !checkedEvents || !checkedLog {
                Text(notCheckedText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }

    private var notCheckedText: String {
        var missing: [String] = []
        if !canViewEvents { missing.append("wired.account.events.view_events") }
        if !canViewLog { missing.append("wired.account.log.view_log") }
        guard !missing.isEmpty else { return "" }
        return String(format: NSLocalizedString("Some checks need %@.", comment: ""),
                      ListFormatter.localizedString(byJoining: missing))
    }

    private var activityCard: some View {
        DashboardCard(title: "Logins, Last 7 Days") {
            if canViewEvents {
                Chart {
                    ForEach(summary.logins) { day in
                        BarMark(x: .value("Day", day.day, unit: .day), y: .value("Logins", day.logins))
                            .foregroundStyle(by: .value("Kind", NSLocalizedString("Logins", comment: "")))
                        BarMark(x: .value("Day", day.day, unit: .day), y: .value("Failures", day.failures))
                            .foregroundStyle(by: .value("Kind", NSLocalizedString("Failed logins", comment: "")))
                    }
                }
                .chartForegroundStyleScale([
                    NSLocalizedString("Logins", comment: ""): Color.accentColor,
                    NSLocalizedString("Failed logins", comment: ""): Color.red
                ])
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
                    }
                }
                .frame(height: 160)
                .accessibilityLabel(Text("Logins and failed logins per day over the last 7 days"))
                Text("Counted from the events the server keeps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                DashboardMissingPrivilege(privilege: "wired.account.events.view_events")
            }
        }
    }

    private var connectedCard: some View {
        DashboardCard(title: "Online", link: DashboardLink(title: "Monitor", perform: { open(.monitor) })) {
            if !canViewMonitor {
                DashboardMissingPrivilege(privilege: "wired.account.user.get_users")
            } else if users.isEmpty {
                Text("Nobody else is connected.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(users.prefix(8)) { user in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(user.idle ? Color.secondary.opacity(0.5) : Color.green)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(user.nick)
                            .lineLimit(1)
                            .foregroundStyle(user.idle ? .secondary : .primary)
                        Spacer(minLength: 4)
                        if let transfer = user.activeTransfer {
                            Text(verbatim: "\(transfer.type == .download ? "↓" : "↑") \(Self.bytes.string(fromByteCount: Int64(transfer.speed)))/s")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else if user.idle {
                            Text("idle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if users.count > 8 {
                    Text(String(format: NSLocalizedString("and %lld more", comment: ""), users.count - 8))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var eventsCard: some View {
        DashboardCard(title: "Latest Events", link: DashboardLink(title: "All Events", perform: { open(.events) })) {
            if !canViewEvents {
                DashboardMissingPrivilege(privilege: "wired.account.events.view_events")
            } else if summary.recentEvents.isEmpty {
                Text("No event in the last 7 days.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(summary.recentEvents) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(event.time.formatted(date: Calendar.current.isDateInToday(event.time) ? .omitted : .abbreviated,
                                                  time: .shortened))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 92, alignment: .leading)
                        Text(eventText(event))
                            .lineLimit(2)
                            .foregroundStyle(event.eventCode == WiredServerEvent.userLoginFailed.rawValue ? Color.red : Color.primary)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func eventText(_ event: WiredServerEventRecord) -> String {
        let who = event.nick.isEmpty ? event.login : event.nick
        let what = WiredServerEvent(rawValue: event.eventCode)?.formattedMessage(parameters: event.parameters) ?? ""
        if event.eventCode == WiredServerEvent.userLoginFailed.rawValue {
            return "\(what) · \(event.login) · \(event.ip)"
        }
        return who.isEmpty ? what : "\(who) — \(what)"
    }

    private var weekCard: some View {
        DashboardCard(title: "This Week", link: DashboardLink(title: "Accounts", perform: { open(.accounts) })) {
            if !canViewEvents {
                DashboardMissingPrivilege(privilege: "wired.account.events.view_events")
            } else {
                DashboardFact(label: "Accounts seen", value: accountCount.map {
                    String(format: NSLocalizedString("%lld of %lld", comment: ""), summary.accountsSeen, $0)
                } ?? "\(summary.accountsSeen)")
                DashboardFact(label: "Most often here", value: summary.mostActive.map {
                    "\($0.login) · \($0.count)×"
                } ?? "—")
                DashboardFact(label: "Most uploaded", value: summary.topUploader.map {
                    "\($0.login) · \(Self.bytes.string(fromByteCount: $0.bytes))"
                } ?? "—")
                DashboardFact(label: "Most downloaded", value: summary.topDownloader.map {
                    "\($0.login) · \(Self.bytes.string(fromByteCount: $0.bytes))"
                } ?? "—")
                DashboardFact(label: "Sent and received", value:
                    "↑ \(Self.bytes.string(fromByteCount: summary.uploadedBytes))   ↓ \(Self.bytes.string(fromByteCount: summary.downloadedBytes))")
            }
            if canListBans, let bansCount {
                DashboardFact(label: "Bans", value: "\(bansCount)")
            }
        }
    }

    // MARK: - Loading

    private func refreshLoop() async {
        await refreshAll()
        // The people and transfers move; the rest is fetched again on request.
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, runtime.status == .connected, canViewMonitor else { continue }
            if let fetched = try? await runtime.fetchMonitoredUsers() { users = fetched }
        }
    }

    @MainActor
    private func refreshAll() async {
        guard runtime.status == .connected else { return }
        isLoading = true
        defer {
            isLoading = false
            lastRefresh = Date()
        }
        let now = Date()
        var next = DashboardSummary()

        if canViewMonitor, let fetched = try? await runtime.fetchMonitoredUsers() {
            users = fetched
        }
        if canViewEvents {
            do {
                let events = try await runtime.fetchArchivedEvents(
                    from: Calendar.current.startOfDay(for: now.addingTimeInterval(-6 * 86_400)),
                    numberOfDays: 8
                )
                next.apply(events: events, now: now)
                checkedEvents = true
            } catch {
                checkedEvents = false
            }
        }
        if canViewLog {
            do {
                next.apply(log: try await runtime.fetchLog(), now: now)
                checkedLog = true
            } catch {
                checkedLog = false
            }
        }
        if canListAccounts {
            if let accounts = try? await runtime.fetchUserAccountSummaries() {
                accountCount = accounts.count
                next.apply(accounts: accounts)
            }
            groupCount = (try? await runtime.listAccountGroupNames())?.count
        }
        if canListBans, let bans = try? await runtime.fetchBans() {
            bansCount = bans.count
            next.apply(bans: bans, now: now)
        }
        summary = next
    }

    private func ban(_ address: String, for duration: TimeInterval?) {
        Task {
            do {
                try await runtime.addBan(ipPattern: address, expirationDate: duration.map { Date().addingTimeInterval($0) })
                await refreshAll()
            } catch {
                lastError = error
            }
        }
    }
}

extension ServerSettingsCategory {
    /// The button of the dashboard that leads to this section.
    var dashboardActionTitle: LocalizedStringKey {
        switch self {
        case .events: return "Show Events"
        case .log: return "Show Log"
        case .accounts: return "Show Accounts"
        case .bans: return "Show Bans"
        case .monitor: return "Monitor"
        default: return "Open"
        }
    }
}

// MARK: - Pieces

/// The link at the top right of a card, to the section that tells more.
private struct DashboardLink {
    let title: LocalizedStringKey
    let perform: () -> Void
}

private struct DashboardCard<Content: View>: View {
    let title: LocalizedStringKey
    var link: DashboardLink?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let link {
                    Button(link.title, action: link.perform)
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }
}

private struct DashboardTile: View {
    let title: LocalizedStringKey
    let value: String?
    let detail: String?
    let missingPrivilege: String?
    var action: (() -> Void)?

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let value {
                Text(value)
                    .font(.system(size: 26, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            } else if let missingPrivilege {
                Image(systemName: "lock")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .help(String(format: NSLocalizedString("Required permission: %@", comment: ""), missingPrivilege))
            } else {
                Text("—").font(.system(size: 26, weight: .semibold))
            }
            Text(detail ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .contentShape(RoundedRectangle(cornerRadius: 12))

        if let action, value != nil {
            Button(action: action) { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }
}

private struct DashboardBadge: View {
    let severity: DashboardAttentionItem.Severity

    var body: some View {
        let (title, tint): (LocalizedStringKey, Color) = switch severity {
        case .security: ("Security", .red)
        case .warning: ("To Check", .orange)
        case .info: ("Info", .secondary)
        case .ok: ("OK", .green)
        }
        Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
            .frame(minWidth: 70, alignment: .leading)
    }
}

private struct DashboardFact: View {
    let label: LocalizedStringKey
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2)
    }
}

private struct DashboardMissingPrivilege: View {
    let privilege: String

    var body: some View {
        Label(String(format: NSLocalizedString("Required permission: %@", comment: ""), privilege), systemImage: "lock")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 60)
    }
}
