import SwiftUI
import WiredSwift
import UniformTypeIdentifiers

enum ServerSettingsCategory: String, CaseIterable, Identifiable {
    case dashboard
    case general
    case monitor
    case events
    case log
    case accounts
    case bans

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return NSLocalizedString("Dashboard", comment: "")
        case .general: return NSLocalizedString("Settings", comment: "")
        case .monitor: return NSLocalizedString("Monitor", comment: "")
        case .events: return NSLocalizedString("Events", comment: "")
        case .log: return NSLocalizedString("Log", comment: "")
        case .accounts: return NSLocalizedString("Accounts", comment: "")
        case .bans: return NSLocalizedString("Bans", comment: "")
        }
    }

    var iconName: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .general: return "slider.horizontal.3"
        case .monitor: return "gauge.with.dots.needle.50percent"
        case .events: return "flag"
        case .log: return "doc.text"
        case .accounts: return "person.2"
        case .bans: return "minus.circle.fill"
        }
    }
}

struct ServerSettingsView: View {
    @Environment(ConnectionController.self) private var connectionController
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let connectionID: UUID

    @AppStorage("serverSettingsSelectedCategory") private var selectedCategoryRaw: String = ServerSettingsCategory.dashboard.rawValue

    private var selectedCategory: ServerSettingsCategory? {
        ServerSettingsCategory(rawValue: selectedCategoryRaw)
    }

    private var selectedCategoryBinding: Binding<ServerSettingsCategory?> {
        Binding(
            get: { ServerSettingsCategory(rawValue: selectedCategoryRaw) },
            set: { selectedCategoryRaw = $0?.rawValue ?? ServerSettingsCategory.dashboard.rawValue }
        )
    }

    private var runtime: ConnectionRuntime? {
        connectionController.runtime(for: connectionID)
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        HSplitView {
            categorySidebar
            .frame(minWidth: 170, idealWidth: 210, maxWidth: 260)

            detailContent
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .layoutPriority(1)
        }
        #else
        if horizontalSizeClass == .compact {
            NavigationStack {
                List(ServerSettingsCategory.allCases) { category in
                    NavigationLink(value: category) {
                        Label(category.title, systemImage: category.iconName)
                    }
                }
                .navigationTitle("Settings")
                .navigationDestination(for: ServerSettingsCategory.self) { category in
                    detailContent(for: category)
                        .navigationTitle(category.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .onAppear {
                            selectedCategoryRaw = category.rawValue
                        }
                }
            }
        } else {
            NavigationSplitView {
                categorySidebar
                    .navigationTitle("Settings")
            } detail: {
                detailContent
            }
        }
        #endif
    }

    private var categorySidebar: some View {
        List(ServerSettingsCategory.allCases, selection: selectedCategoryBinding) { category in
            Label(category.title, systemImage: category.iconName)
                .tag(category)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        detailContent(for: selectedCategory ?? .dashboard)
    }

    @ViewBuilder
    private func detailContent(for category: ServerSettingsCategory) -> some View {
        switch category {
        case .dashboard:
            if let runtime {
                ServerDashboardView(runtime: runtime) { section in
                    selectedCategoryRaw = section.rawValue
                }
            } else {
                PlaceholderCategoryView(title: "Dashboard")
            }
        case .general:
            if let runtime {
                GeneralServerSettingsView(runtime: runtime)
            } else {
                PlaceholderCategoryView(title: "Settings")
            }
        case .monitor:
            if let runtime {
                ServerMonitorSettingsView(runtime: runtime)
            } else {
                PlaceholderCategoryView(title: "Monitor")
            }
        case .events:
            if let runtime {
                ServerEventsSettingsView(runtime: runtime)
            } else {
                PlaceholderCategoryView(title: "Events")
            }
        case .log:
            if let runtime {
                ServerLogSettingsView(runtime: runtime)
            } else {
                PlaceholderCategoryView(title: "Log")
            }
        case .accounts:
            if let runtime {
                AccountsSettingsView(runtime: runtime)
            } else {
                PlaceholderCategoryView(title: "Accounts")
            }
        case .bans:
            if let runtime {
                BansSettingsView(runtime: runtime)
            } else {
                PlaceholderCategoryView(title: "Bans")
            }
        }
    }
}

/// In place of a section the account may not see, in the middle of the room it would take.
struct AccessDeniedView: View {
    let requirement: LocalizedStringKey

    init(_ requirement: LocalizedStringKey) { self.requirement = requirement }

    var body: some View {
        ContentUnavailableView("Access Denied", systemImage: "lock", description: Text(requirement))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum ServerMonitorTransferFilter: String, CaseIterable, Identifiable {
    case all
    case downloading
    case uploading

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return NSLocalizedString("Everyone", comment: "")
        case .downloading: return NSLocalizedString("Downloading", comment: "")
        case .uploading: return NSLocalizedString("Uploading", comment: "")
        }
    }
}

private struct ServerMonitorSettingsView: View {
    let runtime: ConnectionRuntime

    @State private var users: [MonitoredUser] = []
    @State private var selectedUserID: UInt32?
    @State private var filter: ServerMonitorTransferFilter = .all
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var permissionDeniedByServer = false
    @State private var lastError: Error?
    @State private var moderation: UserModerationSheet?

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter
    }()

    private var canViewMonitor: Bool {
        runtime.hasPrivilege("wired.account.user.get_users")
    }

    private var canDisconnectUsers: Bool {
        runtime.hasPrivilege("wired.account.user.disconnect_users")
    }

    private var canKickUsers: Bool {
        runtime.hasPrivilege("wired.account.chat.kick_users")
    }

    private var canBanUsers: Bool {
        runtime.hasPrivilege("wired.account.user.ban_users")
    }

    /// One's own connection is not offered to be cut from here.
    private func isSelf(_ user: MonitoredUser) -> Bool {
        user.id == runtime.userID
    }

    private func moderate(_ kind: UserModerationActionKind, _ user: MonitoredUser) {
        selectedUserID = user.id
        // A kick from the monitor removes the person from the public chat.
        moderation = UserModerationSheet(kind: kind, userID: user.id, nick: user.nick, chatID: 1)
    }

    @ViewBuilder
    private func moderationMenu(for user: MonitoredUser) -> some View {
        Button("Disconnect…") { moderate(.disconnect, user) }
            .disabled(isSelf(user) || !canDisconnectUsers)
        Button("Kick from Public Chat…") { moderate(.kick, user) }
            .disabled(isSelf(user) || !canKickUsers)
        Divider()
        Button("Ban…") { moderate(.ban, user) }
            .disabled(isSelf(user) || !canBanUsers)
    }

    private var selectedUser: MonitoredUser? {
        users.first(where: { $0.id == selectedUserID })
    }

    private var filteredUsers: [MonitoredUser] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return users.filter { user in
            let matchesFilter: Bool
            switch filter {
            case .all:
                matchesFilter = true
            case .downloading:
                matchesFilter = user.isDownloading
            case .uploading:
                matchesFilter = user.isUploading
            }

            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }

            let haystack = [
                user.nick,
                user.status ?? "",
                user.activeTransfer?.path ?? ""
            ].joined(separator: "\n")

            return haystack.localizedCaseInsensitiveContains(query)
        }
    }

    private var totalDownloadSpeed: UInt64 {
        users.reduce(into: UInt64(0)) { partialResult, user in
            guard user.isDownloading else { return }
            partialResult += user.transferSpeed
        }
    }

    private var totalUploadSpeed: UInt64 {
        users.reduce(into: UInt64(0)) { partialResult, user in
            guard user.isUploading else { return }
            partialResult += user.transferSpeed
        }
    }

    var body: some View {
        Group {
            if !canViewMonitor || permissionDeniedByServer {
                AccessDeniedView("Required permission: wired.account.user.get_users")
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    summaryView
                    controlsView
                    listView
                }
                .padding()
            }
        }
        .overlay {
            if isLoading && users.isEmpty {
                ProgressView()
            }
        }
        .task(id: runtime.id) {
            await pollMonitor()
        }
        .sheet(item: $moderation) { sheet in
            UserModerationSheetView(runtime: runtime, sheet: sheet) {
                moderation = nil
                Task { await loadUsers(showSpinner: false) }
            } onError: { error in
                moderation = nil
                lastError = error
            }
        }
        .errorAlert(
            error: $lastError,
            source: "Server Monitor",
            serverName: nil,
            connectionID: runtime.id
        )
    }

    private var summaryView: some View {
        HStack(spacing: 12) {
            summaryCard(
                title: "Connected Now",
                value: "\(users.count)",
                systemImage: "person.3.fill"
            )
            summaryCard(
                title: "Downloads",
                value: speedString(totalDownloadSpeed),
                systemImage: "arrow.down.circle.fill"
            )
            summaryCard(
                title: "Uploads",
                value: speedString(totalUploadSpeed),
                systemImage: "arrow.up.circle.fill"
            )
        }
    }

    private var controlsView: some View {
        HStack(spacing: 12) {
            Picker("Filter", selection: $filter) {
                ForEach(ServerMonitorTransferFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            TextField("Search by nick, status or file", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 180, maxWidth: 320)

            Spacer(minLength: 8)

            Text(String(format: NSLocalizedString("%lld shown", comment: "People in the monitor"), filteredUsers.count))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()

#if os(iOS)
            Button {
                Task { await loadUsers(showSpinner: true) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }

            Button {
                guard let selectedUser else { return }
                moderate(.disconnect, selectedUser)
            } label: {
                Label("Disconnect", systemImage: "plug.circle.fill")
            }
            .disabled(selectedUser == nil || !canDisconnectUsers)
#endif
        }
#if os(macOS)
        .toolbar {
            ToolbarItemGroup {
                ToolbarAction("Disconnect", systemImage: "bolt.horizontal.circle") {
                    guard let selectedUser else { return }
                    moderate(.disconnect, selectedUser)
                }
                .disabled(selectedUser.map(isSelf) ?? true || !canDisconnectUsers)

                ToolbarAction("Ban", systemImage: "nosign") {
                    guard let selectedUser else { return }
                    moderate(.ban, selectedUser)
                }
                .disabled(selectedUser.map(isSelf) ?? true || !canBanUsers)

                ToolbarAction("Refresh", systemImage: "arrow.clockwise") {
                    Task { await loadUsers(showSpinner: true) }
                }
            }
        }
#endif
    }

    private var listView: some View {
        Group {
            if filteredUsers.isEmpty && !isLoading {
                ContentUnavailableView(
                    "No Users",
                    systemImage: "person.crop.rectangle",
                    description: Text("No user matches the current filter.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredUsers) { user in
                    Button {
                        selectedUserID = user.id
                    } label: {
                        MonitorUserRowView(user: user, isSelected: selectedUserID == user.id)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { moderationMenu(for: user) }
                    .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
                }
                .listStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func summaryCard(title: LocalizedStringKey, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(value)
                .font(.title3.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func speedString(_ bytesPerSecond: UInt64) -> String {
        "\(Self.byteFormatter.string(fromByteCount: Int64(bytesPerSecond)))/s"
    }

    private func pollMonitor() async {
        guard canViewMonitor else { return }

        await loadUsers(showSpinner: true)

        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            guard runtime.status == .connected else { continue }
            guard !permissionDeniedByServer else { return }
            await loadUsers(showSpinner: false)
        }
    }

    @MainActor
    private func loadUsers(showSpinner: Bool) async {
        guard canViewMonitor else { return }
        guard runtime.status == .connected else {
            isLoading = false
            return
        }

        if showSpinner && users.isEmpty {
            isLoading = true
        }

        do {
            let fetchedUsers = try await runtime.fetchMonitoredUsers()
            guard !Task.isCancelled else { return }

            users = fetchedUsers
            permissionDeniedByServer = false
            isLoading = false

            if let selectedUserID, !fetchedUsers.contains(where: { $0.id == selectedUserID }) {
                self.selectedUserID = nil
            }
        } catch {
            guard !Task.isCancelled else { return }

            isLoading = false

            if isPermissionDeniedError(error) {
                permissionDeniedByServer = true
                users = []
            } else {
                lastError = error
            }
        }
    }

    private func isPermissionDeniedError(_ error: Error) -> Bool {
        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            let messageText = (message.string(forField: "wired.error.string") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let code = message.uint32(forField: "wired.error")
            return messageText.contains("permission_denied")
                || messageText.contains("permission denied")
                || code == 5
                || code == 57
        }

        if let wiredError = error as? WiredError {
            let messageText = wiredError.message
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return messageText.contains("permission_denied")
                || messageText.contains("permission denied")
        }

        return false
    }
}

private struct MonitorUserRowView: View {
    let user: MonitoredUser
    let isSelected: Bool

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()

    private var nickColor: Color {
        switch user.color {
        // "Black" is the protocol's default colour: the text colour of the theme, readable in dark mode.
        case 0: return .primary
        case 1: return .red
        case 2: return .orange
        case 3: return .green
        case 4: return .blue
        case 5: return .purple
        default: return .primary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(data: user.icon)?
                    .resizable()
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 4) {
                    Text(user.nick)
                        .foregroundStyle(nickColor)
                        .font(.headline)

                    if let status = user.status, !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if user.activeTransfer == nil {
                        Text(activityText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 0)
            }

            if let transfer = user.activeTransfer {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: transfer.type == .download ? "arrow.down.square.fill" : "arrow.up.square.fill")
                            .foregroundStyle(transfer.type == .download ? .blue : .red)

                        Text((transfer.path as NSString).lastPathComponent)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(transfer.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 0)
                    }

                    TransferProgressSummaryView(snapshot: transfer.displaySnapshot)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .opacity(user.idle ? 0.72 : 1.0)
        .contentShape(Rectangle())
    }

    private var activityText: String {
        if let transfer = user.activeTransfer {
            return transfer.displaySnapshot.statusText
        }

        guard let idleTime = user.idleTime else {
            return NSLocalizedString(user.idle ? "Idle" : "Connected", comment: "")
        }

        let elapsed = max(0, Date().timeIntervalSince(idleTime))
        let duration = Self.durationFormatter.string(from: elapsed) ?? "00:00"
        let formattedDate = Self.dateFormatter.string(from: idleTime)

        if user.idle {
            return String(format: NSLocalizedString("Idle for %@, since %@", comment: ""), duration, formattedDate)
        }

        return String(format: NSLocalizedString("Active, last action %@", comment: ""), formattedDate)
    }
}

private struct GeneralServerSettingsView: View {
    let runtime: ConnectionRuntime

    @State private var serverName: String = ""
    @State private var serverDescription: String = ""
    @State private var bannerData: Data?
    @State private var maxDownloads: Int = 10
    @State private var maxUploads: Int = 10
    @State private var downloadSpeedLimit = SpeedLimit()
    @State private var uploadSpeedLimit = SpeedLimit()
    @State private var registerWithTrackers: Bool = false
    @State private var trackers: [TrackerRow] = [TrackerRow(host: "wired.read-write.fr")]
    @State private var trackerEnabled: Bool = false
    @State private var trackerCategories: [String] = []
    @State private var selectedCategoryIndex: Int?
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var isApplyingSettings = false
    @State private var isBootstrapping = false
    @State private var didLoadSettings = false
    /// The page opens even when they do not come: saving then would replace them with nothing.
    @State private var hasReceivedSettings = false
    @State private var permissionDeniedByServer = false
    @State private var lastError: Error?
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var bootstrapTask: Task<Void, Never>?
    @State private var isPickingBanner = false

    private var canSetSettings: Bool {
        runtime.hasPrivilege("wired.account.settings.set_settings")
    }

    var body: some View {
        Group {
            if permissionDeniedByServer {
                AccessDeniedView("Required permission: wired.account.settings.get_settings")
            } else if isBootstrapping && !didLoadSettings && !isLoading {
                ContentUnavailableView(
                    "Loading Settings",
                    systemImage: "gearshape",
                    description: Text("Retrieving server permissions and settings…")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                settingsContent
            }
        }
    }

    private var settingsContent: some View {
        settingsPresentationView
    }

    private var settingsPresentationView: some View {
        settingsLifecycleView
            .overlay {
                if isLoading || isSaving {
                    ProgressView()
                }
            }
            .fileImporter(
                isPresented: $isPickingBanner,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                guard case let .success(urls) = result, let url = urls.first else { return }
                do {
                    let data = try Data(contentsOf: url)
                    bannerData = data
                } catch {
                    lastError = error
                }
            }
            .errorAlert(
                error: $lastError,
                source: "Server Settings",
                serverName: nil,
                connectionID: runtime.id
            )
    }

    private var settingsLifecycleView: some View {
        settingsBaseView
            .task {
                bootstrapTask?.cancel()
                bootstrapTask = Task { await bootstrapLoadSettings() }
            }
            .onChange(of: runtime.joined) { _, joined in
                guard joined else { return }
                guard !didLoadSettings else { return }
                bootstrapTask?.cancel()
                bootstrapTask = Task { await bootstrapLoadSettings() }
            }
            .onChange(of: runtime.userID) { _, userID in
                guard userID > 0 else { return }
                guard !didLoadSettings else { return }
                bootstrapTask?.cancel()
                bootstrapTask = Task { await bootstrapLoadSettings() }
            }
            .onChange(of: runtime.status) { _, status in
                guard status == .connected else { return }
                guard !didLoadSettings else { return }
                bootstrapTask?.cancel()
                bootstrapTask = Task { await bootstrapLoadSettings() }
            }
            .onDisappear {
                autoSaveTask?.cancel()
                autoSaveTask = nil
                bootstrapTask?.cancel()
                bootstrapTask = nil
            }
            .onChange(of: serverName) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: serverDescription) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: maxDownloads) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: maxUploads) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: downloadSpeedLimit) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: uploadSpeedLimit) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: registerWithTrackers) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: trackers) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: trackerEnabled) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: trackerCategories) { _, _ in
                scheduleAutoSave()
            }
            .onChange(of: bannerData) { _, _ in
                scheduleAutoSave()
            }
    }

    private var settingsBaseView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                basicSettingsSection
                limitsSection

                Divider()

                directorySection

#if os(iOS)
                HStack {
                    Button("Reload") {
                        Task { await loadSettings() }
                    }
                    .disabled(isLoading || isSaving)

                    Spacer()
                }
                .padding(.top, 4)
#endif
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
#if os(macOS)
        .toolbar {
            ToolbarItem {
                ToolbarAction("Reload", systemImage: "arrow.clockwise") {
                    Task { await loadSettings() }
                }
                .disabled(isLoading || isSaving)
            }
        }
#endif
    }

    private var basicSettingsSection: some View {
        Group {
            settingsFieldRow("Server Name") {
                TextField("", text: $serverName)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!canSetSettings)
            }

            settingsFieldRow("Description") {
                TextField("", text: $serverDescription)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!canSetSettings)
            }

            settingsFieldRow("Banner", alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    if let data = currentBannerData,
                       let bannerImage = Image(data: data) {
                        bannerImage
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 400, maxHeight: 64, alignment: .leading)
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.quaternary.opacity(0.5))
                            .frame(width: 400, height: 64)
                            .overlay {
                                Text("Max size 400x64")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                    }

                    Text("Max size 400x64")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if canSetSettings {
                        Button("Choose an image…") {
                            isPickingBanner = true
                        }
                        .disabled(isSaving || isLoading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var limitsSection: some View {
        Grid(horizontalSpacing: 16, verticalSpacing: 10) {
            GridRow {
                settingsNumericRow("Concurrent Downloads", value: $maxDownloads)
                speedLimitRow("DL Speed", value: $downloadSpeedLimit.kilobytesPerSecond)
            }
            GridRow {
                settingsNumericRow("Concurrent Uploads", value: $maxUploads)
                speedLimitRow("UL Speed", value: $uploadSpeedLimit.kilobytesPerSecond)
            }
        }
    }

    private var directorySection: some View {
        settingsFieldRow("", labelWidth: 0, alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                trackerRegistrationSection

                Divider()
                    .padding(.vertical, 4)

                trackerDirectorySection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var trackerRegistrationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            registerWithTrackersToggle

            Text("Each directory is registered as a `wired://host[:port]/Category` URL. The interface edits the parts and serializes them automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(trackers.indices), id: \.self) { index in
                    trackerCard(index: index, tracker: $trackers[index])
                }
            }

            Button {
                trackers.append(TrackerRow())
                scheduleAutoSave()
            } label: {
                Label("Add Directory", systemImage: "plus")
            }
            .disabled(!canSetSettings || isSaving)
        }
    }

    private var trackerDirectorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            trackerEnabledToggle

            Text("When enabled, this server responds to `wired.tracker.*` messages and exposes the categories below.")
                .font(.caption)
                .foregroundStyle(.secondary)

            settingsFieldRow("Directory Categories", labelWidth: 0, alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    List(selection: $selectedCategoryIndex) {
                        ForEach(Array(trackerCategories.indices), id: \.self) { index in
                            TextField(
                                "New Category",
                                text: Binding(
                                    get: { trackerCategories[index] },
                                    set: { trackerCategories[index] = $0 }
                                )
                            )
                            .tag(index)
                            .disabled(!canSetSettings)
                        }
                    }
                    .frame(height: 150)

                    HStack(spacing: 8) {
                        Button {
                            trackerCategories.append("New Category")
                            selectedCategoryIndex = trackerCategories.count - 1
                            scheduleAutoSave()
                        } label: {
                            Image(systemName: "plus")
                        }
                        .disabled(!canSetSettings || isSaving)

                        Button {
                            guard let index = selectedCategoryIndex else { return }
                            guard trackerCategories.indices.contains(index) else { return }
                            trackerCategories.remove(at: index)
                            if trackerCategories.isEmpty {
                                selectedCategoryIndex = nil
                            } else {
                                selectedCategoryIndex = min(index, trackerCategories.count - 1)
                            }
                            scheduleAutoSave()
                        } label: {
                            Image(systemName: "minus")
                        }
                        .disabled(!canSetSettings || isSaving || selectedCategoryIndex == nil)
                    }
                }
                .frame(maxWidth: 460, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var registerWithTrackersToggle: some View {
        #if os(macOS)
        Toggle("Register server with the following directories", isOn: $registerWithTrackers)
            .toggleStyle(.checkbox)
        #else
        Toggle("Register server with the following directories", isOn: $registerWithTrackers)
        #endif
    }

    @ViewBuilder
    private var trackerEnabledToggle: some View {
        #if os(macOS)
        Toggle("Enable Directory", isOn: $trackerEnabled)
            .toggleStyle(.checkbox)
        #else
        Toggle("Enable Directory", isOn: $trackerEnabled)
        #endif
    }

    private func trackerCard(index: Int, tracker: Binding<TrackerRow>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Directory \(index + 1)")
                    .font(.headline)

                Spacer()

                if trackers.count > 1 {
                    Button(role: .destructive) {
                        trackers.removeAll { $0.id == tracker.wrappedValue.id }
                        if trackers.isEmpty {
                            trackers = [TrackerRow()]
                        }
                        scheduleAutoSave()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canSetSettings || isSaving)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    trackerField("Host") {
                        TextField("wired.read-write.fr", text: tracker.host)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!canSetSettings)
                    }
                    trackerField("Port") {
                        TextField("4871", text: tracker.port)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!canSetSettings)
                    }
                }

                GridRow {
                    trackerField("Login") {
                        TextField("guest", text: tracker.login)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!canSetSettings)
                    }
                    trackerField("Password") {
                        SecureField("", text: tracker.password)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!canSetSettings)
                    }
                }

                GridRow {
                    trackerField("Category") {
                        TextField("Chat", text: tracker.category)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!canSetSettings)
                    }
                    Color.clear
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Registered URL")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(tracker.wrappedValue.serializedValue)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary.opacity(0.18))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .stroke(.quaternary, lineWidth: 1)
        }
    }

    private func trackerField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(title))
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func settingsNumericRow(_ label: String, value: Binding<Int>) -> some View {
        HStack(spacing: 8) {
            Text("\(NSLocalizedString(label, comment: "")) :")
                .frame(width: 170, alignment: .trailing)
                .foregroundStyle(.secondary)
            TextField("", value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func speedLimitRow(_ label: String, value: Binding<Int>) -> some View {
        HStack(spacing: 8) {
            Text("\(NSLocalizedString(label, comment: "")) :")
                .frame(width: 140, alignment: .trailing)
                .foregroundStyle(.secondary)
            TextField("", value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
            Text("KB/s")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func settingsFieldRow<Content: View>(
        _ label: String,
        labelWidth: CGFloat = 140,
        alignment: VerticalAlignment = .center,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: alignment, spacing: 10) {
            if labelWidth > 0 {
                Text(label.isEmpty ? " " : "\(NSLocalizedString(label, comment: "")) :")
                    .frame(width: labelWidth, alignment: .trailing)
                    .foregroundStyle(.secondary)
            }
            content()
        }
    }

    private func loadSettings() async {
        guard let connection = runtime.connection as? AsyncConnection else { return }

        autoSaveTask?.cancel()
        autoSaveTask = nil
        permissionDeniedByServer = false
        isLoading = true
        defer { isLoading = false }

        do {
            let message = P7Message(withName: "wired.settings.get_settings", spec: spec)
            guard let response = try await connection.sendAsync(message) else { return }

            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            guard response.name == "wired.settings.settings" else { return }
            applySettings(from: response)
            didLoadSettings = true
        } catch {
            if isPermissionDeniedError(error) {
                permissionDeniedByServer = true
                return
            }

            lastError = error
        }
    }

    private func bootstrapLoadSettings() async {
        if didLoadSettings || permissionDeniedByServer {
            return
        }

        isBootstrapping = true
        defer { isBootstrapping = false }

        for _ in 0..<16 {
            guard !Task.isCancelled else { return }

            if let serverInfo = runtime.serverInfo {
                if serverName.isEmpty {
                    serverName = serverInfo.serverName
                }
                if serverDescription.isEmpty {
                    serverDescription = serverInfo.serverDescription
                }
            }

            await loadSettings()

            if didLoadSettings || permissionDeniedByServer {
                return
            }

            try? await Task.sleep(for: .milliseconds(350))
        }

        // Do not block the UI forever if connection/permissions arrive late.
        didLoadSettings = true
    }

    private func saveSettings() async {
        guard let connection = runtime.connection as? AsyncConnection else { return }
        guard hasReceivedSettings else {
            lastError = WiredError(
                withTitle: NSLocalizedString("Server Settings", comment: ""),
                message: NSLocalizedString("The settings of the server have not been received: nothing was saved. Open this page again.", comment: "")
            )
            return
        }

        isSaving = true
        defer { isSaving = false }

        do {
            let message = P7Message(withName: "wired.settings.set_settings", spec: spec)
            message.addParameter(field: "wired.info.name", value: serverName)
            message.addParameter(field: "wired.info.description", value: serverDescription)
            message.addParameter(field: "wired.info.downloads", value: UInt32(clamping: maxDownloads))
            message.addParameter(field: "wired.info.uploads", value: UInt32(clamping: maxUploads))
            message.addParameter(field: "wired.info.download_speed", value: downloadSpeedLimit.bytesPerSecond)
            message.addParameter(field: "wired.info.upload_speed", value: uploadSpeedLimit.bytesPerSecond)
            message.addParameter(field: "wired.settings.register_with_trackers", value: registerWithTrackers)
            message.addParameter(
                field: "wired.settings.trackers",
                value: trackers
                    .map(\.serializedValue)
                    .filter { !$0.isEmpty }
            )
            message.addParameter(field: "wired.tracker.tracker", value: trackerEnabled)
            message.addParameter(
                field: "wired.tracker.categories",
                value: trackerCategories
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )

            if let bannerData = currentBannerData, !bannerData.isEmpty {
                message.addParameter(field: "wired.info.banner", value: bannerData)
            }

            if let response = try await connection.sendAsync(message), response.name == "wired.error" {
                throw WiredError(message: response)
            }
        } catch {
            lastError = error
        }
    }

    private func applySettings(from message: P7Message) {
        isApplyingSettings = true
        hasReceivedSettings = true
        defer { isApplyingSettings = false }

        if let value = message.string(forField: "wired.info.name") {
            serverName = value
        }
        if let value = message.string(forField: "wired.info.description") {
            serverDescription = value
        }
        if let value = message.data(forField: "wired.info.banner"), !value.isEmpty {
            bannerData = value
        } else if bannerData == nil, let serverInfo = runtime.serverInfo, !serverInfo.serverBanner.isEmpty {
            bannerData = serverInfo.serverBanner
        }
        if let value = message.uint32(forField: "wired.info.downloads") {
            maxDownloads = Int(value)
        }
        if let value = message.uint32(forField: "wired.info.uploads") {
            maxUploads = Int(value)
        }
        if let value = message.uint32(forField: "wired.info.download_speed") {
            downloadSpeedLimit = SpeedLimit(bytesPerSecond: value)
        }
        if let value = message.uint32(forField: "wired.info.upload_speed") {
            uploadSpeedLimit = SpeedLimit(bytesPerSecond: value)
        }
        if let value = message.bool(forField: "wired.settings.register_with_trackers") {
            registerWithTrackers = value
        }
        if let value = message.bool(forField: "wired.tracker.tracker") {
            trackerEnabled = value
        }
        if let value = message.stringList(forField: "wired.settings.trackers") {
            trackers = value.map(TrackerRow.init(serializedValue:))
            if trackers.isEmpty {
                trackers = [TrackerRow()]
            }
        }
        if let value = message.stringList(forField: "wired.tracker.categories") {
            trackerCategories = value
            selectedCategoryIndex = trackerCategories.isEmpty ? nil : 0
        }
    }

    private var currentBannerData: Data? {
        if let bannerData, !bannerData.isEmpty {
            return bannerData
        }

        if let serverInfo = runtime.serverInfo, !serverInfo.serverBanner.isEmpty {
            return serverInfo.serverBanner
        }

        return nil
    }

    private func scheduleAutoSave() {
        guard canSetSettings else { return }
        guard !isLoading else { return }
        guard !isApplyingSettings else { return }

        autoSaveTask?.cancel()
        autoSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            await saveSettings()
        }
    }

    private func isPermissionDeniedError(_ error: Error) -> Bool {
        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            let messageText = (message.string(forField: "wired.error.string") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let code = message.uint32(forField: "wired.error")
            return messageText.contains("permission_denied")
                || messageText.contains("permission denied")
                || code == 5
                || code == 57
        }

        if let wiredError = error as? WiredError {
            let messageText = wiredError.message
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return messageText.contains("permission_denied")
                || messageText.contains("permission denied")
        }

        return false
    }
}

private struct TrackerRow: Identifiable, Equatable {
    let id = UUID()
    var host: String = ""
    var port: String = ""
    var login: String = ""
    var password: String = ""
    var category: String = ""

    init(
        host: String = "",
        port: String = "",
        login: String = "",
        password: String = "",
        category: String = ""
    ) {
        self.host = host
        self.port = port
        self.login = login
        self.password = password
        self.category = category
    }

    init(serializedValue: String) {
        let trimmed = serializedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            self.init()
            return
        }

        let normalized = trimmed.contains("://") ? trimmed : "wired://\(trimmed)"
        guard let components = URLComponents(string: normalized) else {
            self.init(host: trimmed)
            return
        }

        let host = components.host ?? trimmed
        let port = components.port.map(String.init) ?? ""
        let login = components.user ?? ""
        let password = components.password ?? ""
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        self.init(
            host: host,
            port: port,
            login: login,
            password: password,
            category: path
        )
    }

    var serializedValue: String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return "" }

        var components = URLComponents()
        components.scheme = "wired"
        components.host = trimmedHost

        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsedPort = Int(trimmedPort), parsedPort > 0 {
            components.port = parsedPort
        }

        let trimmedLogin = login.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLogin.isEmpty {
            components.user = trimmedLogin
        }

        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPassword.isEmpty {
            components.password = trimmedPassword
        }

        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        components.path = trimmedCategory.isEmpty ? "/" : "/\(trimmedCategory)"

        return components.string ?? "wired://\(trimmedHost)/"
    }
}

private struct BansSettingsView: View {
    let runtime: ConnectionRuntime

    @State private var bans: [BanListEntry] = []
    @State private var selectedBanIDs: Set<BanListEntry.ID> = []
    @State private var isLoading = false
    @State private var isMutating = false
    @State private var lastError: Error?
    @State private var showAddSheet = false

    private var canListBans: Bool {
        runtime.hasPrivilege("wired.account.banlist.get_bans")
    }

    private var canAddBans: Bool {
        runtime.hasPrivilege("wired.account.banlist.add_bans")
    }

    private var canDeleteBans: Bool {
        runtime.hasPrivilege("wired.account.banlist.delete_bans")
    }

    private var selectedEntries: [BanListEntry] {
        bans.filter { selectedBanIDs.contains($0.id) }
    }

    var body: some View {
        Group {
            if !canListBans {
                AccessDeniedView("Required permission: wired.account.banlist.get_bans")
            } else {
                content
            }
        }
        .task(id: "\(runtime.userID)-\(canListBans)") {
            guard runtime.userID > 0 else { return }
            await reloadBans()
        }
        .errorAlert(
            error: $lastError,
            source: "Ban List",
            serverName: nil,
            connectionID: runtime.id
        )
        .sheet(isPresented: $showAddSheet) {
            BanListEditorSheet(runtime: runtime) {
                showAddSheet = false
                Task {
                    await reloadBans()
                }
            } onDismiss: {
                showAddSheet = false
            } onError: { error in
                lastError = error
            }
        }
    }

    private var content: some View {
        VStack(spacing: 12) {
#if os(iOS)
            HStack(spacing: 10) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(!canAddBans || isMutating)

                Button {
                    deleteSelectedBans()
                } label: {
                    Label("Delete", systemImage: "minus")
                }
                .disabled(!canDeleteBans || selectedEntries.isEmpty || isMutating)

                Spacer()

                Button {
                    Task { await reloadBans() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading || isMutating)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
#endif

            if bans.isEmpty, !isLoading {
                ContentUnavailableView("No Bans", systemImage: "minus.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                bansTable
            }
        }
#if os(macOS)
        .toolbar {
            ToolbarItemGroup {
                ToolbarAction("Add Ban", systemImage: "plus") {
                    showAddSheet = true
                }
                .disabled(!canAddBans || isMutating)

                ToolbarAction("Delete Ban", systemImage: "minus") {
                    deleteSelectedBans()
                }
                .disabled(!canDeleteBans || selectedEntries.isEmpty || isMutating)
            }

            ToolbarItem {
                ToolbarAction("Refresh", systemImage: "arrow.clockwise") {
                    Task { await reloadBans() }
                }
                .disabled(isLoading || isMutating)
            }
        }
#endif
        .overlay {
            if isLoading || isMutating {
                ProgressView()
            }
        }
    }

    @ViewBuilder
    private var bansTable: some View {
#if os(macOS)
        Table(bans, selection: $selectedBanIDs) {
            TableColumn("IP", value: \.ipPattern)
                .width(min: 220, ideal: 280, max: .infinity)

            TableColumn("Expiration Date") { entry in
                Text(Self.expirationText(for: entry.expirationDate))
                    .foregroundStyle(entry.expirationDate == nil ? .secondary : .primary)
            }
            .width(min: 160, ideal: 220)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
#else
        List(bans, selection: $selectedBanIDs) { entry in
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.ipPattern)
                Text(Self.expirationText(for: entry.expirationDate))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
#endif
    }

    private func reloadBans() async {
        guard canListBans else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            bans = try await runtime.fetchBans()
            let currentIDs = Set(bans.map(\.id))
            selectedBanIDs = selectedBanIDs.intersection(currentIDs)
        } catch {
            lastError = error
        }
    }

    private func deleteSelectedBans() {
        guard !selectedEntries.isEmpty else { return }

        isMutating = true

        Task {
            do {
                for entry in selectedEntries {
                    try await runtime.deleteBan(ipPattern: entry.ipPattern, expirationDate: entry.expirationDate)
                }

                await MainActor.run {
                    selectedBanIDs.removeAll()
                }

                await reloadBans()
            } catch {
                await MainActor.run {
                    lastError = error
                }
            }

            await MainActor.run {
                isMutating = false
            }
        }
    }

    private static func expirationText(for date: Date?) -> String {
        guard let date else { return "Never" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct BanListEditorSheet: View {
    let runtime: ConnectionRuntime
    let onSaved: () -> Void
    let onDismiss: () -> Void
    let onError: (Error) -> Void

    @State private var ipPattern = ""
    @State private var hasExpirationDate = false
    @State private var expirationDate = Date().addingTimeInterval(3600)
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Ban")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 8) {
                Text("IP")
                    .font(.headline)

                TextField("192.168.* or 192.168.0.0/16", text: $ipPattern)
                    .textFieldStyle(.roundedBorder)

                Text("Exact IPs, wildcards, CIDR and network masks are supported.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Expires")
                    .font(.headline)

                Picker("Expires", selection: $hasExpirationDate) {
                    Text("Never").tag(false)
                    Text("Date").tag(true)
                }
                .pickerStyle(.segmented)

                if hasExpirationDate {
                    DatePicker(
                        "Expiration date",
                        selection: $expirationDate,
                        in: Date()...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.graphical)
                }
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    onDismiss()
                }
                .disabled(isSaving)

                Button("OK") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving || ipPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 360, idealWidth: 420)
    }

    private func save() {
        guard !isSaving else { return }

        isSaving = true

        Task {
            do {
                try await runtime.addBan(
                    ipPattern: ipPattern,
                    expirationDate: hasExpirationDate ? expirationDate : nil
                )

                await MainActor.run {
                    isSaving = false
                    onSaved()
                }
            } catch {
                await MainActor.run {
                    isSaving = false
                    onError(error)
                }
            }
        }
    }
}

private enum EventArchiveScope: Hashable, Identifiable {
    case current
    case archive(Date)

    var id: String {
        switch self {
        case .current:
            return "current"
        case .archive(let date):
            return "archive-\(date.timeIntervalSince1970)"
        }
    }

    func title(calendar: Calendar) -> String {
        switch self {
        case .current:
            return NSLocalizedString("Latest Events", comment: "")
        case .archive(let date):
            let weekStart = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
            return String(format: NSLocalizedString("Week of %@", comment: ""),
                          weekStart.formatted(date: .abbreviated, time: .omitted))
        }
    }

    var fromDate: Date? {
        switch self {
        case .current:
            return nil
        case .archive(let date):
            return date
        }
    }
}

@MainActor
private final class ServerEventsSettingsViewModel: ObservableObject {
    @Published var selectedScope: EventArchiveScope = .current
    @Published var currentEvents: [WiredServerEventRecord] = []
    @Published var archivedEventsByScope: [Date: [WiredServerEventRecord]] = [:]
    @Published var selectedNick: String?
    @Published var selectedLogin: String?
    @Published var selectedIP: String?
    @Published var selectedCategory: WiredServerEventCategory?
    /// Looking at a folder, a board or the log: hidden unless asked for, they drown what happened.
    @Published var showsConsultations = false
    @Published var searchText = ""
    @Published var firstEventDate: Date?
    @Published var isLoading = false
    @Published var error: Error?

    private weak var runtime: ConnectionRuntime?
    private var hasLoadedInitialData = false
    private var isSubscribedToEvents = false
    private let calendar = Calendar.current

    func configure(runtime: ConnectionRuntime) {
        self.runtime = runtime
    }

    var canViewEvents: Bool {
        runtime?.hasPrivilege("wired.account.events.view_events") ?? false
    }

    var availableScopes: [EventArchiveScope] {
        var scopes: [EventArchiveScope] = [.current]
        guard let firstEventDate else { return scopes }

        var cursor = calendar.dateInterval(of: .weekOfYear, for: firstEventDate)?.start ?? firstEventDate
        let currentWeek = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        var archiveScopes: [EventArchiveScope] = []

        while cursor <= currentWeek {
            archiveScopes.append(.archive(cursor))
            guard let next = calendar.date(byAdding: .day, value: 7, to: cursor) else { break }
            cursor = next
        }

        scopes.append(contentsOf: archiveScopes.reversed())
        return scopes
    }

    var filteredEvents: [WiredServerEventRecord] {
        activeEvents
            .filter { event in
                if let selectedNick, event.nick != selectedNick { return false }
                if let selectedLogin, event.login != selectedLogin { return false }
                if let selectedIP, event.ip != selectedIP { return false }
                if let selectedCategory, event.category != selectedCategory { return false }
                if !showsConsultations, event.isConsultation { return false }

                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty {
                    let haystack = [
                        event.nick,
                        event.login,
                        event.ip,
                        event.localizedText,
                        event.messageText
                    ]
                    .joined(separator: " ")
                    if !haystack.localizedStandardContains(query) {
                        return false
                    }
                }

                return true
            }
            .sorted { lhs, rhs in
                if lhs.time != rhs.time {
                    return lhs.time > rhs.time
                }
                return lhs.id > rhs.id
            }
    }

    var availableNicks: [String] {
        uniqueValues(\.nick)
    }

    var availableLogins: [String] {
        uniqueValues(\.login)
    }

    var availableIPs: [String] {
        uniqueValues(\.ip)
    }

    var availableCategories: [WiredServerEventCategory] {
        Array(Set(activeEvents.map(\.category))).sorted {
            $0.localizedTitle.localizedStandardCompare($1.localizedTitle) == .orderedAscending
        }
    }

    func loadIfNeeded() async {
        if !hasLoadedInitialData {
            let didAttemptLoad = await refresh(forceScopeReload: true)
            hasLoadedInitialData = didAttemptLoad
        }

        await subscribeToEventsIfNeeded()
    }

    @discardableResult
    func refresh(forceScopeReload: Bool) async -> Bool {
        guard let runtime, canViewEvents else { return false }

        isLoading = true
        defer { isLoading = false }

        do {
            firstEventDate = try await runtime.fetchFirstEventTime()
            currentEvents = try await runtime.fetchCurrentEvents()
            if forceScopeReload, case .archive(let fromDate) = selectedScope {
                archivedEventsByScope[fromDate] = try await runtime.fetchArchivedEvents(from: fromDate)
            }
            normalizeFilters()
        } catch {
            self.error = error
        }

        return true
    }

    func loadSelectedScopeIfNeeded() async {
        guard let runtime, canViewEvents else { return }

        if case .archive(let fromDate) = selectedScope, archivedEventsByScope[fromDate] == nil {
            isLoading = true
            defer { isLoading = false }

            do {
                archivedEventsByScope[fromDate] = try await runtime.fetchArchivedEvents(from: fromDate)
            } catch {
                self.error = error
            }
        }

        normalizeFilters()
    }

    func subscribeToEventsIfNeeded() async {
        guard let runtime, canViewEvents, !isSubscribedToEvents else { return }

        do {
            try await runtime.subscribeToEvents()
            isSubscribedToEvents = true
        } catch let wiredError as WiredError {
            if wiredError.message.contains("already_subscribed") {
                isSubscribedToEvents = true
            } else {
                self.error = wiredError
            }
        } catch {
            self.error = error
        }
    }

    func unsubscribeFromEventsIfNeeded() async {
        guard let runtime, isSubscribedToEvents else { return }

        do {
            try await runtime.unsubscribeFromEvents()
            isSubscribedToEvents = false
        } catch let wiredError as WiredError {
            if wiredError.message.contains("not_subscribed") {
                isSubscribedToEvents = false
            } else {
                self.error = wiredError
            }
        } catch {
            self.error = error
        }
    }

    func handleLiveEvent(_ event: WiredServerEventRecord) {
        guard currentEvents.contains(where: { $0.id == event.id }) == false else { return }
        currentEvents.append(event)
        normalizeFilters()
    }

    private var activeEvents: [WiredServerEventRecord] {
        switch selectedScope {
        case .current:
            return currentEvents
        case .archive(let fromDate):
            return archivedEventsByScope[fromDate] ?? []
        }
    }

    private func uniqueValues(_ keyPath: KeyPath<WiredServerEventRecord, String>) -> [String] {
        let values = activeEvents.map { $0[keyPath: keyPath] }
        let nonEmptyValues = values.filter { !$0.isEmpty }
        let uniqueValues = Set(nonEmptyValues)
        return uniqueValues.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Whether a filter of the bar is set, to offer clearing them all at once.
    var hasFilters: Bool {
        selectedNick != nil || selectedLogin != nil || selectedIP != nil || selectedCategory != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func clearFilters() {
        selectedNick = nil
        selectedLogin = nil
        selectedIP = nil
        selectedCategory = nil
        searchText = ""
    }

    private func normalizeFilters() {
        if let selectedNick, !availableNicks.contains(selectedNick) {
            self.selectedNick = nil
        }
        if let selectedLogin, !availableLogins.contains(selectedLogin) {
            self.selectedLogin = nil
        }
        if let selectedIP, !availableIPs.contains(selectedIP) {
            self.selectedIP = nil
        }
        if let selectedCategory, !availableCategories.contains(selectedCategory) {
            self.selectedCategory = nil
        }
    }
}

private struct ServerEventsSettingsView: View {
    let runtime: ConnectionRuntime

    @StateObject private var viewModel = ServerEventsSettingsViewModel()
    @State private var addressToBan: String?
    @State private var selectedEventIDs = Set<WiredServerEventRecord.ID>()

    private var hasResolvedPrivileges: Bool {
        !runtime.privileges.isEmpty
    }

    private var canViewEvents: Bool {
        runtime.hasPrivilege("wired.account.events.view_events")
    }

    var body: some View {
        Group {
            if !hasResolvedPrivileges {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !canViewEvents {
                AccessDeniedView("Required permission: wired.account.events.view_events")
            } else {
                content
            }
        }
        .task(id: "\(runtime.userID)-\(runtime.status)-\(canViewEvents)") {
            viewModel.configure(runtime: runtime)
            await viewModel.loadIfNeeded()
            await viewModel.loadSelectedScopeIfNeeded()
        }
        .onChange(of: viewModel.selectedScope) { _, _ in
            Task { await viewModel.loadSelectedScopeIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wiredServerEventReceived)) { notification in
            guard let payload = notification.object as? RemoteServerEvent else { return }
            guard payload.connectionID == runtime.id else { return }
            viewModel.handleLiveEvent(payload.event)
        }
        .onDisappear {
            Task {
                await viewModel.unsubscribeFromEventsIfNeeded()
            }
        }
        .errorAlert(
            error: Binding(
                get: { viewModel.error },
                set: { viewModel.error = $0 }
            ),
            source: "Events Settings",
            serverName: nil,
            connectionID: runtime.id
        )
        .confirmationDialog(
            String(format: NSLocalizedString("Ban %@?", comment: ""), addressToBan ?? ""),
            isPresented: Binding(get: { addressToBan != nil }, set: { if !$0 { addressToBan = nil } }),
            presenting: addressToBan
        ) { address in
            Button("Ban for 1 Day") { ban(address, for: 86_400) }
            Button("Ban for 1 Week") { ban(address, for: 7 * 86_400) }
            Button("Ban Permanently", role: .destructive) { ban(address, for: nil) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Nobody will be able to connect from this address until the ban ends. You can lift it in Bans.")
        }
    }

    private func ban(_ address: String, for duration: TimeInterval?) {
        Task {
            do {
                try await runtime.addBan(ipPattern: address, expirationDate: duration.map { Date().addingTimeInterval($0) })
            } catch {
                viewModel.error = error
            }
        }
    }

    private var content: some View {
        VStack(spacing: 12) {
            filtersBar

            if viewModel.filteredEvents.isEmpty, !viewModel.isLoading {
                ContentUnavailableView("No Events", systemImage: "flag")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                eventsTable
            }
        }
        .overlay {
            if viewModel.isLoading {
                ProgressView()
            }
        }
    }

    private var filtersBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Every control on one line, the same height, labels hidden: what is chosen says what it is.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { filterControls }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { periodAndCategory }
                    HStack(spacing: 8) { personAndAddress }
                }
            }
            HStack(spacing: 12) {
                TextField("Search the events", text: $viewModel.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 180, maxWidth: 320)
                Toggle("Show consultations", isOn: $viewModel.showsConsultations)
                    .checkboxOnMac()
                    .help("Opening a folder, a board, the log… Hidden by default: they drown what happened.")
                Spacer(minLength: 8)
                Text(String(format: NSLocalizedString("%lld events", comment: ""), viewModel.filteredEvents.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if viewModel.hasFilters {
                    Button("Clear Filters") { viewModel.clearFilters() }
                }
            }
        }
        .controlSize(.regular)
        .padding(.horizontal, 16)
        .padding(.top, 14)
#if os(macOS)
        .toolbar {
            ToolbarItem {
                ToolbarAction("Refresh", systemImage: "arrow.clockwise") {
                    Task {
                        await viewModel.refresh(forceScopeReload: true)
                        await viewModel.loadSelectedScopeIfNeeded()
                    }
                }
                .disabled(viewModel.isLoading)
            }
        }
#endif
    }

    @ViewBuilder
    private var filterControls: some View {
        periodAndCategory
        personAndAddress
        Spacer(minLength: 0)
    }

    @ViewBuilder
    private var periodAndCategory: some View {
        Picker("Period", selection: $viewModel.selectedScope) {
            ForEach(viewModel.availableScopes) { scope in
                Text(scope.title(calendar: .current)).tag(scope)
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("Period")

        Picker("Category", selection: $viewModel.selectedCategory) {
            Text("All Categories").tag(Optional<WiredServerEventCategory>.none)
            Divider()
            ForEach(viewModel.availableCategories, id: \.self) { category in
                Label(category.localizedTitle, systemImage: category.systemImageName).tag(Optional(category))
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("Category")
    }

    @ViewBuilder
    private var personAndAddress: some View {
        Picker("Account", selection: $viewModel.selectedLogin) {
            Text("All Accounts").tag(Optional<String>.none)
            Divider()
            ForEach(viewModel.availableLogins, id: \.self) { login in
                Text(login).tag(Optional(login))
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("Account")

        Picker("Address", selection: $viewModel.selectedIP) {
            Text("All Addresses").tag(Optional<String>.none)
            Divider()
            ForEach(viewModel.availableIPs, id: \.self) { ip in
                Text(ip).tag(Optional(ip))
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("IP Address")
    }

    @ViewBuilder
    private func eventMenu(for event: WiredServerEventRecord) -> some View {
        if !event.login.isEmpty {
            Button(String(format: NSLocalizedString("Only “%@”", comment: ""), event.login)) {
                viewModel.selectedLogin = event.login
            }
        }
        if !event.ip.isEmpty {
            Button(String(format: NSLocalizedString("Only %@", comment: ""), event.ip)) {
                viewModel.selectedIP = event.ip
            }
        }
        Divider()
        Button("Copy") {
            let line = [event.time.formatted(date: .abbreviated, time: .standard), event.login, event.ip, event.localizedText]
                .filter { !$0.isEmpty }
                .joined(separator: "\t")
#if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
#else
            UIPasteboard.general.string = line
#endif
        }
        if !event.ip.isEmpty, runtime.hasPrivilege("wired.account.banlist.add_bans") {
            Divider()
            Button(String(format: NSLocalizedString("Ban %@…", comment: ""), event.ip)) {
                addressToBan = event.ip
            }
        }
    }

    @ViewBuilder
    private var eventsTable: some View {
#if os(macOS)
        Table(viewModel.filteredEvents, selection: $selectedEventIDs) {
            TableColumn("") { event in
                Image(systemName: event.category.systemImageName)
                    .foregroundStyle(.secondary)
                    .help(event.category.localizedTitle)
            }
            .width(32)
            .alignment(.center)

            TableColumn("Event") { event in
                Text(event.localizedText)
                    .lineLimit(2)
                    .foregroundStyle(event.eventCode == WiredServerEvent.userLoginFailed.rawValue ? Color.red : Color.primary)
                    .help(event.localizedText)
            }
            .width(min: 220, ideal: 380)

            TableColumn("Date & Time") { event in
                Text(event.time.formatted(date: .abbreviated, time: .shortened))
                    .monospacedDigit()
            }
            .width(min: 130, ideal: 150)

            TableColumn("Nick") { event in
                Text(event.nick.isEmpty ? " " : event.nick)
            }
            .width(min: 90, ideal: 120, max: 160)

            TableColumn("Account") { event in
                Text(event.login.isEmpty ? " " : event.login)
            }
            .width(min: 90, ideal: 120, max: 160)

            TableColumn("IP Address") { event in
                Text(event.ip)
                    .monospaced()
            }
            .width(min: 100, ideal: 120)
        }
        .contextMenu(forSelectionType: WiredServerEventRecord.ID.self) { ids in
            if let id = ids.first, let event = viewModel.filteredEvents.first(where: { $0.id == id }) {
                eventMenu(for: event)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
#else
        List(viewModel.filteredEvents) { event in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: event.category.systemImageName)
                    Text(event.localizedText)
                }
                Text("\(event.nick) · \(event.login) · \(event.ip)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(event.time.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
#endif
    }
}

private struct PlaceholderCategoryView: View {
    let title: String

    var body: some View {
        VStack {
            Spacer()
            Text(title)
                .font(.title3.weight(.semibold))
            Text("Section under development")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Server Log

/// The lines of the log an administrator asks for: a period, the least serious level shown, words.
struct ServerLogFilter: Equatable {
    enum Period: String, CaseIterable, Identifiable {
        case lastHour, today, last24Hours, last7Days, all, custom

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .lastHour: return "Last Hour"
            case .today: return "Today"
            case .last24Hours: return "Last 24 Hours"
            case .last7Days: return "Last 7 Days"
            case .all: return "All Lines"
            case .custom: return "Between Two Dates…"
            }
        }
    }

    /// The least serious level shown: errors only, warnings and errors, and so on.
    enum Threshold: Int, CaseIterable, Identifiable {
        case errors = 3, warnings = 2, information = 1, everything = 0

        var id: Int { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .errors: return "Errors Only"
            case .warnings: return "Warnings and Errors"
            case .information: return "Information and Above"
            case .everything: return "Everything, Debug Too"
            }
        }
    }

    var period: Period = .all
    var from = Date().addingTimeInterval(-3600)
    var to = Date()
    var threshold: Threshold = .information
    var searchText = ""

    func interval(now: Date, calendar: Calendar = .current) -> ClosedRange<Date>? {
        switch period {
        case .lastHour: return now.addingTimeInterval(-3600)...now.addingTimeInterval(60)
        case .today: return calendar.startOfDay(for: now)...now.addingTimeInterval(60)
        case .last24Hours: return now.addingTimeInterval(-86_400)...now.addingTimeInterval(60)
        case .last7Days: return now.addingTimeInterval(-7 * 86_400)...now.addingTimeInterval(60)
        case .all: return nil
        case .custom: return min(from, to)...max(from, to)
        }
    }

    func matches(_ entry: WiredLogEntry, now: Date) -> Bool {
        guard entry.level.rawValue >= threshold.rawValue else { return false }
        if let interval = interval(now: now), !interval.contains(entry.time) { return false }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || entry.message.localizedStandardContains(query)
    }

    /// Five minutes either side of a line, to see what led to it.
    mutating func around(_ date: Date) {
        period = .custom
        from = date.addingTimeInterval(-300)
        to = date.addingTimeInterval(300)
        threshold = .everything
        searchText = ""
    }

    var isDefault: Bool { self.period == .all && threshold == .information && searchText.isEmpty }
}

@MainActor
private final class ServerLogSettingsViewModel: ObservableObject {
    @Published var entries: [WiredLogEntry] = []
    @Published var filter = ServerLogFilter()
    @Published var isLoading = false
    @Published var error: Error?

    private weak var runtime: ConnectionRuntime?
    private var hasLoadedInitialData = false
    private var isSubscribedToLog = false

    func configure(runtime: ConnectionRuntime) {
        self.runtime = runtime
    }

    var canViewLog: Bool {
        runtime?.hasPrivilege("wired.account.log.view_log") ?? false
    }

    var filteredEntries: [WiredLogEntry] {
        let now = Date()
        return entries
            .filter { filter.matches($0, now: now) }
            .sorted { $0.time > $1.time }
    }

    func loadIfNeeded() async {
        if !hasLoadedInitialData {
            let didLoad = await refresh()
            hasLoadedInitialData = didLoad
        }
        await subscribeToLogIfNeeded()
    }

    @discardableResult
    func refresh() async -> Bool {
        guard let runtime, canViewLog else { return false }

        isLoading = true
        defer { isLoading = false }

        do {
            entries = try await runtime.fetchLog()
        } catch {
            self.error = error
        }

        return true
    }

    func subscribeToLogIfNeeded() async {
        guard let runtime, canViewLog, !isSubscribedToLog else { return }

        do {
            try await runtime.subscribeToLog()
            isSubscribedToLog = true
        } catch let wiredError as WiredError {
            if wiredError.message.contains("already_subscribed") {
                isSubscribedToLog = true
            } else {
                self.error = wiredError
            }
        } catch {
            self.error = error
        }
    }

    func unsubscribeFromLogIfNeeded() async {
        guard let runtime, isSubscribedToLog else { return }

        do {
            try await runtime.unsubscribeFromLog()
            isSubscribedToLog = false
        } catch let wiredError as WiredError {
            if wiredError.message.contains("not_subscribed") {
                isSubscribedToLog = false
            } else {
                self.error = wiredError
            }
        } catch {
            self.error = error
        }
    }

    func handleLiveEntry(_ entry: WiredLogEntry) {
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.append(entry)
    }
}

private struct ServerLogSettingsView: View {
    let runtime: ConnectionRuntime

    @StateObject private var viewModel = ServerLogSettingsViewModel()
    @State private var selectedLineIDs = Set<WiredLogEntry.ID>()

    private var hasResolvedPrivileges: Bool {
        !runtime.privileges.isEmpty
    }

    private var canViewLog: Bool {
        runtime.hasPrivilege("wired.account.log.view_log")
    }

    var body: some View {
        Group {
            if !hasResolvedPrivileges {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !canViewLog {
                AccessDeniedView("Required permission: wired.account.log.view_log")
            } else {
                content
            }
        }
        .task(id: "\(runtime.userID)-\(runtime.status)-\(canViewLog)") {
            viewModel.configure(runtime: runtime)
            await viewModel.loadIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .wiredServerLogMessageReceived)) { notification in
            guard let payload = notification.object as? RemoteServerLogEntry else { return }
            guard payload.connectionID == runtime.id else { return }
            viewModel.handleLiveEntry(payload.entry)
        }
        .onDisappear {
            Task { await viewModel.unsubscribeFromLogIfNeeded() }
        }
        .errorAlert(
            error: Binding(
                get: { viewModel.error },
                set: { viewModel.error = $0 }
            ),
            source: "Log Settings",
            serverName: nil,
            connectionID: runtime.id
        )
    }

    private var content: some View {
        VStack(spacing: 0) {
            filtersBar

            if viewModel.filteredEntries.isEmpty, !viewModel.isLoading {
                ContentUnavailableView("No Entries", systemImage: "doc.text")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                logTable
            }
        }
        .overlay {
            if viewModel.isLoading {
                ProgressView()
            }
        }
    }

    private var filtersBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("Period", selection: $viewModel.filter.period) {
                    ForEach(ServerLogFilter.Period.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("Period")

                Picker("Level", selection: $viewModel.filter.threshold) {
                    ForEach(ServerLogFilter.Threshold.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("Level")

                if viewModel.filter.period == .custom {
                    DatePicker("From", selection: $viewModel.filter.from, displayedComponents: [.date, .hourAndMinute])
                        .fixedSize()
                    DatePicker("To", selection: $viewModel.filter.to, displayedComponents: [.date, .hourAndMinute])
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                TextField("Search the log", text: $viewModel.filter.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 180, maxWidth: 320)
                Spacer(minLength: 8)
                Text(String(format: NSLocalizedString("%lld lines", comment: ""), viewModel.filteredEntries.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if !viewModel.filter.isDefault {
                    Button("Clear Filters") { viewModel.filter = ServerLogFilter() }
                }
#if os(iOS)
                Button {
                    Task { await viewModel.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isLoading)
#endif
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
#if os(macOS)
        .toolbar {
            ToolbarItem {
                ToolbarAction("Refresh", systemImage: "arrow.clockwise") {
                    Task { await viewModel.refresh() }
                }
                .disabled(viewModel.isLoading)
            }
        }
#endif
    }

    @ViewBuilder
    private func lineMenu(for entry: WiredLogEntry) -> some View {
        Button("Show What Happened Around") { viewModel.filter.around(entry.time) }
        Button("Copy") {
            let line = "\(entry.time.formatted(date: .numeric, time: .standard))\t\(entry.level.title)\t\(entry.message)"
#if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
#else
            UIPasteboard.general.string = line
#endif
        }
    }

    @ViewBuilder
    private var logTable: some View {
#if os(macOS)
        Table(viewModel.filteredEntries, selection: $selectedLineIDs) {
            TableColumn("") { entry in
                Image(systemName: entry.level.systemImageName)
                    .foregroundStyle(levelColor(entry.level))
                    .help(LocalizedStringKey(entry.level.title))
            }
            .width(28)
            .alignment(.center)

            TableColumn("Date & Time") { entry in
                Text(entry.time.formatted(date: .abbreviated, time: .standard))
                    .monospacedDigit()
            }
            .width(170)

            TableColumn("Level") { entry in
                Text(LocalizedStringKey(entry.level.title))
                    .foregroundStyle(levelColor(entry.level))
            }
            .width(110)

            TableColumn("Message") { entry in
                Text(entry.message)
                    .lineLimit(2)
                    .font(.system(.body, design: .monospaced))
                    .help(entry.message)
            }
            .width(min: 300, ideal: 700)
        }
        .contextMenu(forSelectionType: WiredLogEntry.ID.self) { ids in
            if let id = ids.first, let entry = viewModel.filteredEntries.first(where: { $0.id == id }) {
                lineMenu(for: entry)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
#else
        List(viewModel.filteredEntries) { entry in
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: entry.level.systemImageName)
                        .foregroundStyle(levelColor(entry.level))
                    Text(entry.message)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(4)
                }
                Text(entry.time.formatted(date: .abbreviated, time: .standard))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
#endif
    }

    private func levelColor(_ level: WiredLogLevel) -> Color {
        switch level {
        case .debug:   return .secondary
        case .info:    return .primary
        case .warning: return .orange
        case .error:   return .red
        }
    }
}
