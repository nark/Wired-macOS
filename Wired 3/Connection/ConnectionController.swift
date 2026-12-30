//
//  ConnectionController.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 18/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//
// swiftlint:disable file_length type_body_length function_body_length cyclomatic_complexity

import SwiftUI
import SwiftData
import KeychainSwift
import WiredSwift
import UserNotifications
#if os(macOS)
import AppKit
#endif

extension Notification.Name {
    static let wiredAccountAccountsChanged = Notification.Name("wiredAccountAccountsChanged")
    static let wiredServerEventReceived = Notification.Name("wiredServerEventReceived")
    static let wiredServerLogMessageReceived = Notification.Name("wiredServerLogMessageReceived")
    /// Posted on the main queue right after a successful connect when the
    /// client and server advertise different Wired protocol versions. The
    /// userInfo contains `connectionID: UUID` and `info: ProtocolVersionInfo`.
    static let wiredConnectionVersionMismatch = Notification.Name("wiredConnectionVersionMismatch")
}

struct RemoteServerEvent {
    let connectionID: UUID
    let event: WiredServerEventRecord
}

struct RemoteServerLogEntry {
    let connectionID: UUID
    let entry: WiredLogEntry
}

enum WiredEventTag: Int, CaseIterable, Codable, Identifiable {
    case serverConnected = 1
    case serverDisconnected = 2
    case error = 3
    case userJoined = 4
    case userChangedNick = 5
    case userChangedStatus = 13
    case userLeft = 6
    case chatReceived = 7
    case chatSent = 16
    case chatReactionReceived = 18
    /// A message that holds one of the words coloured in Settings, Chat, Highlights.
    case highlightedChatReceived = 14
    /// Named in a chat.
    case mentioned = 19
    /// Named on a board.
    case mentionedOnBoard = 20
    case chatInvitationReceived = 15
    case messageReceived = 8
    case broadcastReceived = 10
    case boardPostAdded = 9
    case boardReactionReceived = 17
    case transferStarted = 11
    case transferFinished = 12

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .serverConnected: return "Server Connected"
        case .serverDisconnected: return "Server Disconnected"
        case .error: return "Error"
        case .userJoined: return "User Joined"
        case .userChangedNick: return "User Changed Nick"
        case .userLeft: return "User Left"
        case .chatReceived: return "Chat Received"
        case .chatReactionReceived: return "Chat Reaction Received"
        case .messageReceived: return "Message Received"
        case .boardPostAdded: return "Board Post Added"
        case .boardReactionReceived: return "Board Reaction Received"
        case .broadcastReceived: return "Broadcast Received"
        case .transferStarted: return "Transfer Started"
        case .transferFinished: return "Transfer Finished"
        case .userChangedStatus: return "User Changed Status"
        case .highlightedChatReceived: return "Highlighted Chat Received"
        case .mentioned: return "Mentioned in a Chat"
        case .mentionedOnBoard: return "Mentioned on a Board"
        case .chatInvitationReceived: return "Private Chat Invitation Received"
        case .chatSent: return "Chat Sent"
        }
    }

    static let menuOrder: [WiredEventTag] = [
        .serverConnected,
        .serverDisconnected,
        .error,
        .userJoined,
        .userChangedNick,
        .userChangedStatus,
        .userLeft,
        .mentioned,
        .mentionedOnBoard,
        .chatReceived,
        .chatSent,
        .chatReactionReceived,
        .highlightedChatReceived,
        .chatInvitationReceived,
        .messageReceived,
        .broadcastReceived,
        .boardPostAdded,
        .boardReactionReceived,
        .transferStarted,
        .transferFinished
    ]
}

struct WiredEventConfiguration: Codable, Sendable, Equatable {
    var tag: WiredEventTag
    var playSound: Bool
    var sound: String?
    var bounceInDock: Bool
    var postInChat: Bool
    var showAlert: Bool
    var notificationCenter: Bool

    init(
        tag: WiredEventTag,
        playSound: Bool = false,
        sound: String? = nil,
        bounceInDock: Bool = false,
        postInChat: Bool = false,
        showAlert: Bool = false,
        notificationCenter: Bool = false
    ) {
        self.tag = tag
        self.playSound = playSound
        self.sound = sound
        self.bounceInDock = bounceInDock
        self.postInChat = postInChat
        self.showAlert = showAlert
        self.notificationCenter = notificationCenter
    }
}

enum WiredEventsStore {
    static let configurationsKey = "WiredEventsConfigurations"
    /// Those of beta 29. Apart from the others: an earlier version, met with an event it does not know, forgets
    /// every setting.
    static let mentionsKey = "WiredEventsMentions"
    private static let mentionTags: Set<WiredEventTag> = [.mentioned, .mentionedOnBoard]
    static let volumeKey = "WiredEventsVolume"
    static let defaultSoundName = "Basso"
    static let availableSounds: [String] = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
        "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"
    ]

    static func defaultConfigurations() -> [WiredEventConfiguration] {
        WiredEventTag.menuOrder.map { tag in
            switch tag {
            case .userJoined, .userChangedNick, .userLeft:
                return WiredEventConfiguration(tag: tag, postInChat: true)
            case .userChangedStatus:
                return WiredEventConfiguration(tag: tag, postInChat: false)
            case .mentioned, .mentionedOnBoard:
                // With the sound the system gives to notifications, which is quiet when the user asks for quiet.
                return WiredEventConfiguration(tag: tag, notificationCenter: true)
            default:
                return WiredEventConfiguration(tag: tag)
            }
        }
    }

    static func loadConfigurations(defaults: UserDefaults = .standard) -> [WiredEventConfiguration] {
        func stored(_ key: String) -> [WiredEventConfiguration]? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([WiredEventConfiguration].self, from: $0) }
        }
        var byTag = Dictionary(uniqueKeysWithValues: defaultConfigurations().map { ($0.tag, $0) })
        let known = stored(configurationsKey) ?? []
        for config in known { byTag[config.tag] = config }

        if let mentions = stored(mentionsKey) {
            for config in mentions where mentionTags.contains(config.tag) { byTag[config.tag] = config }
        } else if let former = known.first(where: { $0.tag == .highlightedChatReceived }),
                  former.playSound || former.bounceInDock || former.notificationCenter {
            // Until beta 28, this event was the one that told of a nickname in a chat: what was chosen for it goes on.
            for tag in mentionTags {
                byTag[tag] = WiredEventConfiguration(tag: tag, playSound: former.playSound, sound: former.sound, bounceInDock: former.bounceInDock,
                                                     postInChat: former.postInChat, notificationCenter: former.notificationCenter)
            }
        }
        return WiredEventTag.menuOrder.compactMap { byTag[$0] }
    }

    static func saveConfigurations(_ configurations: [WiredEventConfiguration], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(configurations.filter { !mentionTags.contains($0.tag) }),
              let mentions = try? JSONEncoder().encode(configurations.filter { mentionTags.contains($0.tag) }) else { return }
        defaults.set(data, forKey: configurationsKey)
        defaults.set(mentions, forKey: mentionsKey)
    }

    static func configuration(for tag: WiredEventTag, defaults: UserDefaults = .standard) -> WiredEventConfiguration {
        loadConfigurations(defaults: defaults).first(where: { $0.tag == tag }) ?? WiredEventConfiguration(tag: tag)
    }

    static func saveConfiguration(_ configuration: WiredEventConfiguration, defaults: UserDefaults = .standard) {
        var all = loadConfigurations(defaults: defaults)
        if let index = all.firstIndex(where: { $0.tag == configuration.tag }) {
            all[index] = configuration
        } else {
            all.append(configuration)
        }
        saveConfigurations(all, defaults: defaults)
    }

    static func loadVolume(defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: volumeKey) != nil else { return 1.0 }
        let value = defaults.float(forKey: volumeKey)
        return min(max(value, 0.0), 1.0)
    }

    static func saveVolume(_ volume: Float, defaults: UserDefaults = .standard) {
        defaults.set(min(max(volume, 0.0), 1.0), forKey: volumeKey)
    }
}

enum SocketEvent {
    case connected(UUID, Connection)
    case received(UUID, Connection, P7Message)
    case serverInfoChanged(UUID, Connection)
    case disconnected(UUID, Connection?, Error?)
    /// Fired when the server signals that a legacy SHA1 account (migrated from Wired 2.5)
    /// has logged in and must set a new password immediately.
    case requiresPasswordChange(UUID)

    var id: UUID {
        switch self {
        case .connected(let id, _): return id
        case .received(let id, _, _): return id
        case .serverInfoChanged(let id, _): return id
        case .disconnected(let id, _, _): return id
        case .requiresPasswordChange(let id): return id
        }
    }
}

struct NewConnectionDraft: Identifiable, Equatable {
    var id = UUID()
    var hostname: String = ""
    var login: String = ""
    var password: String = ""
    /// Set when the form corrects a connection that is not a favorite: it keeps its place in the rail.
    var editedConnectionID: UUID?
}

struct TemporaryConnection: Identifiable, Hashable {
    let id: UUID
    var name: String
    var hostname: String
    var login: String
}

struct IncomingURLAction {
    let connectionID: UUID
    let remotePath: String?
}

struct BookmarkMenuItem: Identifiable, Hashable {
    let id: UUID
    let name: String
}

struct ConnectionConfiguration: Identifiable, @unchecked Sendable {
    let id: UUID
    let name: String
    let hostname: String
    let login: String
    let password: String?
    let autoReconnect: Bool
    let usesCustomIdentity: Bool
    let customNick: String
    let customStatus: String
    let cipher: P7Socket.CipherType
    let compression: P7Socket.Compression
    let checksum: P7Socket.Checksum

    var url: Url {
        Url(withString: "wired://\(login)@\(hostname)")
    }

    init(bookmark: Bookmark, password: String? = nil) {
        self.id = bookmark.id
        self.name = bookmark.name
        self.hostname = bookmark.hostname
        self.login = bookmark.login
        self.password = password
        self.autoReconnect = bookmark.autoReconnect
        self.usesCustomIdentity = bookmark.useCustomIdentity
        self.customNick = bookmark.customNick.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customStatus = bookmark.customStatus
        self.cipher = bookmark.cipher
        self.compression = bookmark.compression
        self.checksum = bookmark.checksum
    }

    init(
        id: UUID = UUID(),
        name: String,
        hostname: String,
        login: String,
        password: String?,
        autoReconnect: Bool = false,
        usesCustomIdentity: Bool = false,
        customNick: String = "",
        customStatus: String = "",
        cipher: P7Socket.CipherType = .ECDH_CHACHA20_POLY1305,
        compression: P7Socket.Compression = .LZ4,
        checksum: P7Socket.Checksum = .HMAC_256
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.login = login
        self.password = password
        self.autoReconnect = autoReconnect
        self.usesCustomIdentity = usesCustomIdentity
        self.customNick = customNick
        self.customStatus = customStatus
        self.cipher = cipher
        self.compression = compression
        self.checksum = checksum
    }
}

@Observable
final class ConnectionController {
    private enum AutoReconnectBlockReason {
        case explicitDisconnect
        case kicked
        case banned
        case serverForcedDisconnect
        case loginRejected
    }

    // MARK: - Dependencies

    let socketClient: SocketClient
    var runtimeStores: [ConnectionRuntime] = []
    var connectionEvents: [SocketEvent] = []
    var temporaryConnections: [TemporaryConnection] = []
    var presentedNewConnection: NewConnectionDraft?
    #if os(macOS)
    var presentedNewConnectionWindowNumber: Int?
    #endif
    var suppressPresentedNewConnectionSheet: Bool = false
    var presentChangePassword: UUID?
    var presentChangePasswordWindowNumber: Int?
    /// `true` when the change-password sheet was triggered by a mandatory legacy-auth upgrade
    /// (migrated Wired 2.5 account).  The view uses this to hide the Cancel button.
    var presentChangePasswordIsMandatory: Bool = false
    var requestedSelectionID: UUID?
    /// The requested connection is meant for a window being opened, not for the one in front.
    var requestedSelectionOpensWindow: Bool = false
    /// Takes the place of the sounds and the notifications, for the tests.
    @ObservationIgnored var tells: ((Telling) -> Void)?
    /// The chat to show with the connection asked for, by the window that takes it.
    @ObservationIgnored var requestedChat: (connectionID: UUID, chatID: UInt32)?
    var activeConnectionID: UUID?
    var didPerformInitialLaunchFlow: Bool = false
    var connectionIssueRevision: UInt64 = 0
    var notificationsRevision: UInt64 = 0
    @ObservationIgnored private var badgeRefreshScheduled = false
    @ObservationIgnored private var lastBadgeCounts: [Int]?
    private var connectionIssueIDs: Set<UUID> = []

    // MARK: - Runtime

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var autoReconnectTasks: [UUID: Task<Void, Never>] = [:]
    private var autoReconnectAttempts: [UUID: Int] = [:]
    private var autoReconnectBlockedReasons: [UUID: AutoReconnectBlockReason] = [:]
    private var suppressNextDisconnectErrorForID: Set<UUID> = []
    private let suppressDisconnectErrorLock = NSLock()
    private var configurationsByID: [UUID: ConnectionConfiguration] = [:]
    private var modelContext: ModelContext?
    /// A main context does not keep its container, and a fetch without it stops the app: the
    /// reconnections fetch for as long as this controller lives.
    @ObservationIgnored private var modelContainer: ModelContainer?
    private let autoReconnectInterval: Duration = .seconds(10)
    private let stateLock = NSLock()
#if os(macOS)
    private final class WeakWindowBox {
        weak var window: NSWindow?

        init(window: NSWindow) {
            self.window = window
        }
    }

    /// The connection each main window shows. Several windows may show the same connection.
    private var shownConnectionByWindow: [ObjectIdentifier: (box: WeakWindowBox, connectionID: UUID?)] = [:]
#endif

    private func markSuppressNextDisconnectError(for id: UUID) {
        suppressDisconnectErrorLock.lock()
        suppressNextDisconnectErrorForID.insert(id)
        suppressDisconnectErrorLock.unlock()
    }

    private func consumeSuppressNextDisconnectError(for id: UUID) -> Bool {
        suppressDisconnectErrorLock.lock()
        let shouldSuppress = suppressNextDisconnectErrorForID.remove(id) != nil
        suppressDisconnectErrorLock.unlock()
        return shouldSuppress
    }

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func setConnectionIssue(_ id: UUID, isIssue: Bool) {
        let changed = withStateLock {
            if isIssue {
                return connectionIssueIDs.insert(id).inserted
            } else {
                return connectionIssueIDs.remove(id) != nil
            }
        }

        if changed {
            connectionIssueRevision &+= 1
        }
    }

#if os(macOS)
    @MainActor
    func registerWindow(_ window: NSWindow, for connectionID: UUID?) {
        cleanupWindowRegistry()
        shownConnectionByWindow[ObjectIdentifier(window)] = (WeakWindowBox(window: window), connectionID)
    }

    /// Asked from the menu: the window in front moves this many places along its rail.
    var railStepRequest: Int?

    /// Counts the requests, from the menu, to show or hide the column of sections.
    var sectionColumnToggleRequest = 0

    /// Asked from the menu: the window in front adds its server to the favourites.
    var bookmarkRequest: UUID?

    /// A text field or text view of the key window is being typed in: shortcuts that typing
    /// uses (Space, ⌘⌫…) are left to it.
    var textHasFocus = false

    private var lastColumnPick: (connectionID: UUID, section: MainTab, time: Date)?

    /// A window's column was used to pick a section: other windows must not follow it.
    @MainActor
    func notePickedInAColumn(_ section: MainTab, for connectionID: UUID) {
        lastColumnPick = (connectionID, section, Date())
    }

    @MainActor
    func wasJustPickedInAColumn(_ section: MainTab, for connectionID: UUID) -> Bool {
        guard let pick = lastColumnPick else { return false }
        return pick.connectionID == connectionID && pick.section == section
            && Date().timeIntervalSince(pick.time) < 0.5
    }

    /// The main window in front, else any open one. Nil when no main window is open.
    @MainActor
    func frontMainWindowNumber() -> Int? {
        cleanupWindowRegistry()
        let windows = shownConnectionByWindow.values.compactMap { $0.box.window }.filter { $0.isVisible }
        let front = windows.first { $0.isKeyWindow } ?? windows.first { $0.isMainWindow } ?? windows.first
        return front?.windowNumber
    }

    /// Puts the main window in front on screen, when something asked from another window
    /// (transfers, history) is shown there.
    @MainActor
    func bringFrontMainWindowForward() {
        cleanupWindowRegistry()
        let windows = shownConnectionByWindow.values.compactMap { $0.box.window }.filter { $0.isVisible }
        guard let number = frontMainWindowNumber(),
              let window = windows.first(where: { $0.windowNumber == number }) else { return }
        window.makeKeyAndOrderFront(nil)
    }

    /// True when a main window is the one in front.
    @MainActor
    func hasFrontMainWindow() -> Bool {
        cleanupWindowRegistry()
        return shownConnectionByWindow.values.contains { ($0.box.window?.isKeyWindow ?? false) || ($0.box.window?.isMainWindow ?? false) }
    }

    @MainActor
    func unregisterWindow(_ window: NSWindow) {
        shownConnectionByWindow[ObjectIdentifier(window)] = nil
        cleanupWindowRegistry()
    }

    /// True when a window in front shows this connection: what arrives there is seen at once.
    @MainActor
    func isShownInForegroundWindow(_ connectionID: UUID) -> Bool {
        windows(showing: connectionID).contains { $0.isKeyWindow || $0.isMainWindow }
    }

    @MainActor
    private func windows(showing connectionID: UUID) -> [NSWindow] {
        cleanupWindowRegistry()
        return shownConnectionByWindow.values.compactMap { entry in
            entry.connectionID == connectionID ? entry.box.window : nil
        }
    }

    @MainActor
    private func cleanupWindowRegistry() {
        for (key, entry) in shownConnectionByWindow where entry.box.window == nil {
            shownConnectionByWindow[key] = nil
        }
    }
#endif

    /// True when some main window, in front or not, shows this connection.
    @MainActor
    func isShownInAWindow(_ connectionID: UUID) -> Bool {
#if os(macOS)
        return !windows(showing: connectionID).isEmpty
#else
        return activeConnectionID == connectionID
#endif
    }

    /// True when the app is in front and its front window shows this connection.
    @MainActor
    func isBeingLookedAt(_ connectionID: UUID) -> Bool {
#if os(macOS)
        return NSApp.isActive && isShownInForegroundWindow(connectionID)
#else
        return activeConnectionID == connectionID
#endif
    }

    @MainActor
    private func shouldIncrementUnreadForChatMessage(in runtime: ConnectionRuntime, chatID: UInt32) -> Bool {
#if os(macOS)
        guard NSApp.isActive else { return true }
        guard runtime.selectedTab == .chats else { return true }
        guard runtime.selectedChatID == chatID else { return true }

        return !isShownInForegroundWindow(runtime.id)
#else
        return true
#endif
    }

    @MainActor
    func shouldAutoMarkBoardThreadAsRead(in runtime: ConnectionRuntime, thread: BoardThread) -> Bool {
#if os(macOS)
        guard NSApp.isActive else { return false }
        guard runtime.selectedTab == .boards else { return false }
        guard runtime.selectedThreadUUID == thread.uuid else { return false }
        guard runtime.selectedBoardPath == thread.boardPath else { return false }

        return isShownInForegroundWindow(runtime.id)
#else
        return true
#endif
    }

    // MARK: - Init

    init(
        socketClient: SocketClient
    ) {
        self.socketClient = socketClient

        NotificationCenter.default.addObserver(self, selector: #selector(wiredUserNickDidChange), name: .wiredUserNickDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wiredUserStatusDidChange), name: .wiredUserStatusDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wiredUserIconDidChange), name: .wiredUserIconDidChange, object: nil)
    }

    func runtime(for id: UUID) -> ConnectionRuntime? {
        runtimeStores.first { $0.id == id }
    }

    func configuration(for id: UUID) -> ConnectionConfiguration? {
        withStateLock { configurationsByID[id] }
    }

    func refreshStoredConfiguration(for bookmark: Bookmark, password: String?) {
        let trimmedPassword = password?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPassword: String? = {
            guard let trimmedPassword, !trimmedPassword.isEmpty else { return nil }
            return trimmedPassword
        }()

        withStateLock {
            guard configurationsByID[bookmark.id] != nil else { return }
            configurationsByID[bookmark.id] = ConnectionConfiguration(
                bookmark: bookmark,
                password: normalizedPassword
            )
        }
    }

    func hasConnectionIssue(_ id: UUID) -> Bool {
        withStateLock { connectionIssueIDs.contains(id) }
    }

    func firstActiveConnectionID() -> UUID? {
        if let activeConnectionID, withStateLock({ tasks[activeConnectionID] != nil }) {
            return activeConnectionID
        }

        return withStateLock { tasks.keys.first }
    }

    @MainActor
    func activeConnectedConnectionIDs() -> [UUID] {
        let activeTaskIDs = withStateLock { Set(tasks.keys) }
        return runtimeStores
            .filter { activeTaskIDs.contains($0.id) && $0.status == .connected }
            .map(\.id)
    }

    @MainActor
    var canChangePassword: Bool {
        guard let id = activeConnectionID, let r = runtime(for: id), r.status == .connected else { return false }
        return r.hasPrivilege("wired.account.account.change_password")
    }

    @MainActor
    var canDisconnect: Bool {
        guard let id = activeConnectionID, let r = runtime(for: id) else { return false }
        return r.status == .connected || r.status == .connecting
    }

    /// What the Chat command would share: the thread or the file selected in the page on screen.
    @MainActor
    var chatAboutCandidate: SharedItem? {
        guard let id = activeConnectionID, let runtime = runtime(for: id) else { return nil }
        switch runtime.selectedTab {
        case .boards: return runtime.boardsChatAboutCandidate
        case .files: return runtime.filesChatAboutCandidate
        default: return nil
        }
    }

    @MainActor
    func chatAboutSelection() {
        guard let item = chatAboutCandidate, let id = activeConnectionID else { return }
        runtime(for: id)?.chatAboutItem = item
    }

    /// Copy Link: the link, with the server in it, of what Chat would share.
    @MainActor
    func copyLinkOfSelection() {
        guard let item = chatAboutCandidate, let id = activeConnectionID else { return }
        runtime(for: id)?.copyLink(of: item)
    }

    @MainActor
    var canReconnect: Bool {
        activeConnectionID != nil
    }

    @MainActor
    var canShowServerInfo: Bool {
        guard let id = activeConnectionID, let r = runtime(for: id) else { return false }
        return r.status == .connected && r.joined
    }

    @MainActor
    var canSetTopic: Bool {
        guard let id = activeConnectionID, let r = runtime(for: id), r.status == .connected, r.joined else { return false }
        return r.hasPrivilege("wired.account.chat.set_topic")
    }

    @MainActor
    var canBroadcast: Bool {
        guard let id = activeConnectionID, let r = runtime(for: id), r.status == .connected, r.joined else { return false }
        return r.hasPrivilege("wired.account.message.broadcast")
    }

    @MainActor
    func reconnectActiveConnection() {
        guard let id = activeConnectionID, let r = runtime(for: id) else { return }
        if r.status != .disconnected {
            withStateLock {
                autoReconnectBlockedReasons.removeValue(forKey: id)
                tasks[id]?.cancel()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                if let config = self.configuration(for: id) {
                    self.connect(config)
                }
            }
        } else {
            withStateLock {
                autoReconnectBlockedReasons.removeValue(forKey: id)
            }
            if let config = configuration(for: id) {
                connect(config)
            }
        }
    }

    func activeBookmarkedConnectionID() -> UUID? {
        guard let id = activeConnectionID else { return nil }
        guard let modelContext else { return nil }

        do {
            let descriptor = FetchDescriptor<Bookmark>()
            return try modelContext.fetch(descriptor).first(where: { $0.id == id })?.id
        } catch {
            return nil
        }
    }

    func bookmarkMenuItems() -> [BookmarkMenuItem] {
        guard let modelContext else { return [] }

        do {
            var descriptor = FetchDescriptor<Bookmark>(
                sortBy: [SortDescriptor(\.name, order: .forward)]
            )
            descriptor.includePendingChanges = true
            return try modelContext.fetch(descriptor).map {
                BookmarkMenuItem(id: $0.id, name: $0.name)
            }
        } catch {
            return []
        }
    }

    /// What the user calls a server, from its key in `HiddenPeopleStore`.
    @MainActor
    func name(ofServer key: String) -> String {
        let bookmarks = modelContext.flatMap { try? $0.fetch(FetchDescriptor<Bookmark>(sortBy: [SortDescriptor(\.name)])) } ?? []
        let name = bookmarks.first { HiddenPeopleStore.key(forAddress: $0.hostname) == key }?.name ?? ""
        return name.isEmpty ? key : name
    }

    func connectBookmark(withID id: UUID) {
        guard let modelContext else { return }

        do {
            let descriptor = FetchDescriptor<Bookmark>()
            guard let bookmark = try modelContext.fetch(descriptor).first(where: { $0.id == id }) else { return }
            connect(bookmark)
        } catch {
            return
        }
    }

    func temporaryConnection(for id: UUID) -> TemporaryConnection? {
        temporaryConnections.first(where: { $0.id == id })
    }

    func presentNewConnection(prefill: NewConnectionDraft = NewConnectionDraft()) {
        #if os(macOS)
        if presentedNewConnectionWindowNumber == nil {
            // A main window only: Settings or the Error Log cannot show the sheet.
            // With none open, the next main window to appear takes it.
            presentedNewConnectionWindowNumber = MainActor.assumeIsolated { frontMainWindowNumber() }
        }
        #endif
        presentedNewConnection = prefill
    }

    func connectTemporary(_ draft: NewConnectionDraft, requestSelection: Bool = true) -> UUID? {
        let hostname = draft.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = draft.login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hostname.isEmpty, !login.isEmpty else { return nil }

        let id = UUID()
        let displayName = hostname
        let configuration = ConnectionConfiguration(
            id: id,
            name: displayName,
            hostname: hostname,
            login: login,
            password: draft.password
        )

        let temporary = TemporaryConnection(
            id: id,
            name: displayName,
            hostname: hostname,
            login: login
        )
        temporaryConnections.append(temporary)
        connect(configuration)
        if requestSelection {
            requestedSelectionID = id
        }
        return id
    }

    /// A connection that is not a favorite, opened again in the form to correct it (a mistyped
    /// password, for one). Only while it is not connected.
    @MainActor
    func presentEditTemporaryConnection(_ id: UUID) {
        guard let configuration = configuration(for: id), runtime(for: id)?.status ?? .disconnected == .disconnected else { return }
        presentNewConnection(prefill: NewConnectionDraft(
            hostname: configuration.hostname,
            login: configuration.login,
            password: configuration.password ?? "",
            editedConnectionID: id
        ))
    }

    func canEditTemporaryConnection(_ id: UUID) -> Bool {
        temporaryConnections.contains { $0.id == id } && configuration(for: id) != nil
    }

    /// Connects again with what the form corrected, in the same place.
    func reconnectTemporary(_ id: UUID, with draft: NewConnectionDraft) -> UUID? {
        let hostname = draft.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = draft.login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hostname.isEmpty, !login.isEmpty,
              let index = temporaryConnections.firstIndex(where: { $0.id == id }) else { return nil }
        let isBusy = withStateLock { tasks[id] != nil }
        guard !isBusy else { return nil }

        temporaryConnections[index].name = hostname
        temporaryConnections[index].hostname = hostname
        temporaryConnections[index].login = login
        connect(ConnectionConfiguration(id: id, name: hostname, hostname: hostname, login: login, password: draft.password))
        return id
    }

    func connectOrReuseTemporary(_ draft: NewConnectionDraft) -> UUID? {
        let hostname = draft.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = draft.login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hostname.isEmpty, !login.isEmpty else { return nil }

        if let existing = configurationsByID.values.first(where: {
            $0.hostname.caseInsensitiveCompare(hostname) == .orderedSame &&
            $0.login.caseInsensitiveCompare(login) == .orderedSame
        }) {
            connect(existing)
            requestedSelectionID = existing.id
            return existing.id
        }

        return connectTemporary(draft)
    }

    func markConnectionAsBookmarked(_ id: UUID) {
        temporaryConnections.removeAll { $0.id == id }
    }

    func disconnect(connectionID: UUID, runtime: ConnectionRuntime) {
        withStateLock {
            autoReconnectBlockedReasons[connectionID] = .explicitDisconnect
        }
        cancelAutoReconnect(for: connectionID, clearUI: true)
        setConnectionIssue(connectionID, isIssue: false)
        let task = withStateLock { tasks.removeValue(forKey: connectionID) }
        task?.cancel()

        Task {
            await socketClient.disconnect(id: connectionID)

            await MainActor.run {
                runtime.disconnect(error: nil)
                runtime.forgetReturns()
            }
        }
    }

    func securityOptions(for connectionID: UUID?) -> (
        cipher: P7Socket.CipherType,
        compression: P7Socket.Compression,
        checksum: P7Socket.Checksum
    )? {
        guard let connectionID, let configuration = configurationsByID[connectionID] else {
            return nil
        }
        return (
            cipher: configuration.cipher,
            compression: configuration.compression,
            checksum: configuration.checksum
        )
    }

    @MainActor
    func applyIdentityUpdateIfConnected(
        connectionID: UUID,
        usesCustomIdentity: Bool,
        customNick: String,
        customStatus: String,
        fallbackNick: String,
        fallbackStatus: String
    ) {
        let trimmedCustomNick = customNick.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNick = usesCustomIdentity
            ? (trimmedCustomNick.isEmpty ? fallbackNick.trimmingCharacters(in: .whitespacesAndNewlines) : trimmedCustomNick)
            : fallbackNick.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveStatus = usesCustomIdentity ? customStatus : fallbackStatus

        withStateLock {
            guard let existing = configurationsByID[connectionID] else { return }
            configurationsByID[connectionID] = ConnectionConfiguration(
                id: existing.id,
                name: existing.name,
                hostname: existing.hostname,
                login: existing.login,
                password: existing.password,
                autoReconnect: existing.autoReconnect,
                usesCustomIdentity: usesCustomIdentity,
                customNick: trimmedCustomNick,
                customStatus: usesCustomIdentity ? customStatus : "",
                cipher: existing.cipher,
                compression: existing.compression,
                checksum: existing.checksum
            )
        }

        guard let runtime = runtime(for: connectionID), runtime.status == .connected else { return }

        Task {
            if !effectiveNick.isEmpty, let nickMessage = runtime.setNickMessage(effectiveNick) {
                _ = try? await runtime.send(nickMessage)
            }

            if let statusMessage = runtime.setStatusMessage(effectiveStatus) {
                _ = try? await runtime.send(statusMessage)
            }
        }
    }

    // MARK: - Notifications

    @MainActor @objc func wiredUserNickDidChange(_ notification: Notification) {
        if let nick = notification.object as? String {
            for r in runtimeStores {
                let hasCustomIdentity = withStateLock { configurationsByID[r.id]?.usesCustomIdentity ?? false }
                if hasCustomIdentity { continue }
                if let message = r.setNickMessage(nick) {
                    Task {
                        try? await r.send(message)
                    }
                }
            }
        }
    }

    @MainActor @objc func wiredUserStatusDidChange(_ notification: Notification) {
        if let status = notification.object as? String {
            for r in runtimeStores {
                let hasCustomIdentity = withStateLock { configurationsByID[r.id]?.usesCustomIdentity ?? false }
                if hasCustomIdentity { continue }
                if let message = r.setStatusMessage(status) {
                    Task {
                        _ = try? await r.send(message)
                    }
                }
            }
        }
    }

    @MainActor @objc func wiredUserIconDidChange(_ notification: Notification) {
        if let icon = notification.object as? String {
            if let data = Data(base64Encoded: icon, options: .ignoreUnknownCharacters) {
                for r in runtimeStores {
                    if let message = r.setIconMessage(data) {
                        Task {
                            try? await r.send(message)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Public API

    func connect(_ bookmark: Bookmark) {
        let credentialKey = "\(bookmark.login)@\(bookmark.hostname)"
        let password = KeychainSwift().get(credentialKey)
        connect(
            ConnectionConfiguration(bookmark: bookmark, password: password),
            initiatedByAutoReconnect: false
        )
    }

    func connect(_ configuration: ConnectionConfiguration) {
        connect(configuration, initiatedByAutoReconnect: false)
    }

    private func connect(_ configuration: ConnectionConfiguration, initiatedByAutoReconnect: Bool) {
        let id = configuration.id
        let canStart = withStateLock {
            guard tasks[id] == nil else { return false }
            configurationsByID[id] = configuration
            autoReconnectBlockedReasons[id] = nil
            return true
        }
        guard canStart else { return }
        if initiatedByAutoReconnect {
            markSuppressNextDisconnectError(for: id)
        } else {
            cancelAutoReconnect(for: id, clearUI: true)
        }

        Task { @MainActor in
            let runtime =
                runtimeStores.first(where: { $0.id == id })
                ?? ConnectionRuntime(id: id, connectionController: self)

            if !runtimeStores.contains(where: { $0.id == id }) {
                runtimeStores.append(runtime)
            }
            if let modelContext {
                runtime.attach(modelContext: modelContext)
            }
            runtime.connect()
        }

        let task = Task {
            let maxConnectAttempts = 3

            for attempt in 1...maxConnectAttempts {
                do {
                    let stream = await socketClient.connect(configuration: configuration)

                    for try await event in stream {
                        await handle(event)
                    }

                    break

                } catch {
                    let shouldRetry =
                        attempt < maxConnectAttempts &&
                        isTransientConnectError(error) &&
                        !Task.isCancelled

                    if shouldRetry {
                        await socketClient.disconnect(id: id)
                        try? await Task.sleep(for: .milliseconds(500))
                        continue
                    }

                    if Task.isCancelled {
                        break
                    }

                    let shouldSuppressError = initiatedByAutoReconnect || consumeSuppressNextDisconnectError(for: id)
                    let isExplicitDisconnect = withStateLock {
                        autoReconnectBlockedReasons[id] == .explicitDisconnect
                    }

                    await MainActor.run {
                        if !isExplicitDisconnect {
                            self.setConnectionIssue(id, isIssue: true)
                        }
                        if let runtime = runtimeStores.first(where: { $0.id == id }) {
                            runtime.disconnect(error: shouldSuppressError ? nil : error)
                        }
                    }

                    withStateLock {
                        tasks[id] = nil
                    }
                    await scheduleAutoReconnectIfNeeded(for: id, error: error)
                    break
                }
            }

            // cleanup commun (success OU error)
            await MainActor.run {
                if let runtime = runtimeStores.first(where: { $0.id == id }) {
                    runtime.disconnect()
                }
            }

            withStateLock {
                tasks[id] = nil
            }
        }

        withStateLock {
            tasks[id] = task
        }
    }

    func disconnectAll() {
        let allTaskIDs = withStateLock { Array(tasks.keys) }
        for id in allTaskIDs {
            withStateLock {
                autoReconnectBlockedReasons[id] = .explicitDisconnect
            }
            cancelAutoReconnect(for: id, clearUI: true)
            setConnectionIssue(id, isIssue: false)
        }
        let runningTasks = withStateLock { tasks }
        for (id, task) in runningTasks {
            task.cancel()
            Task { await socketClient.disconnect(id: id) }
        }
        withStateLock {
            tasks.removeAll()
        }
    }

    @MainActor
    func attach(modelContext: ModelContext) {
        guard self.modelContext == nil else { return }
        self.modelContext = modelContext
        modelContainer = modelContext.container
        for runtime in runtimeStores {
            runtime.attach(modelContext: modelContext)
        }
    }

    func isConnected(_ bookmark: Bookmark) -> Bool {
        withStateLock { tasks[bookmark.id] != nil }
    }

    func isConnected(_ id: UUID) -> Bool {
        withStateLock { tasks[id] != nil }
    }

    func disconnect(_ bookmark: Bookmark, runtime: ConnectionRuntime) {
        disconnect(connectionID: bookmark.id, runtime: runtime)
    }

    @MainActor
    func handleIncomingURL(_ url: URL) -> IncomingURLAction? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "wired3" || scheme == "wired" else {
            return nil
        }
        // It would be taken for the address of a server.
        guard !InvitationLink.isInvitation(url) else { return nil }

        // A thread or a post shared in a chat: shown on the server it was said on, or on the
        // connected server it names.
        if let link = WiredLink(url.absoluteString), case .thread = link.target {
            let runtime: ConnectionRuntime? = {
                guard let server = link.server else { return activeConnectionID.flatMap { self.runtime(for: $0) } }
                return runtimeStores.first { $0.status == .connected && $0.sharedLinkServer?.caseInsensitiveCompare(server) == .orderedSame }
            }()
            if let runtime {
                requestedSelectionID = runtime.id
                activeConnectionID = runtime.id
                MainActor.assumeIsolated { runtime.show(link.onItsServer) }
                return nil
            }
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hostWithPort: String = {
            guard !host.isEmpty else { return "" }
            if let port = components.port {
                return "\(host):\(port)"
            }
            return host
        }()

        let loginFromQuery = components.queryItems?.first(where: {
            $0.name.lowercased() == "login" || $0.name.lowercased() == "user"
        })?.value

        let passwordFromQuery = components.queryItems?.first(where: {
            $0.name.lowercased() == "password" || $0.name.lowercased() == "pass"
        })?.value

        let login = (components.user ?? loginFromQuery ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let password = components.password ?? passwordFromQuery ?? ""
        let normalizedRemotePath: String? = {
            let path = components.percentEncodedPath.removingPercentEncoding ?? components.path
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "/" else { return nil }
            return trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        }()

        if hostWithPort.isEmpty {
            guard let remotePath = normalizedRemotePath else {
                presentNewConnection()
                return nil
            }

            if let activeConnectionID {
                return IncomingURLAction(connectionID: activeConnectionID, remotePath: remotePath)
            }

            if let connected = runtimeStores.first(where: { $0.status == .connected }) {
                requestedSelectionID = connected.id
                activeConnectionID = connected.id
                return IncomingURLAction(connectionID: connected.id, remotePath: remotePath)
            }

            return nil
        }

        if login.isEmpty {
            presentNewConnection(prefill: NewConnectionDraft(hostname: hostWithPort))
            return nil
        }

        let draft = NewConnectionDraft(
            hostname: hostWithPort,
            login: login,
            password: password
        )
        guard let connectionID = connectOrReuseTemporary(draft) else {
            return nil
        }
        return IncomingURLAction(connectionID: connectionID, remotePath: normalizedRemotePath)
    }

    // MARK: - Event handling

    private func handle(_ event: SocketEvent) async {
        switch event {

        case .connected(let id, let connection):
            await MainActor.run {
                self.setConnectionIssue(id, isIssue: false)
                if let runtime = self.runtimeStores.first(where: { $0.id == id }) {
                    runtime.resetAutoReconnectState()
                    runtime.connected(connection)
                    let serverName = self.runtimeDisplayName(runtime)
                    self.triggerEvent(.serverConnected, runtime: runtime, subtitle: serverName, body: "\(serverName) connected.", chatText: "\(serverName) connected.")
                }
            }
            cancelAutoReconnect(for: id, clearUI: false)
            withStateLock {
                autoReconnectAttempts[id] = 0
            }

        case .disconnected(let id, _, let error):
            let shouldSuppressError = consumeSuppressNextDisconnectError(for: id)
            let isExplicitDisconnect = withStateLock {
                autoReconnectBlockedReasons[id] == .explicitDisconnect
            }
            await MainActor.run {
                if !isExplicitDisconnect {
                    self.setConnectionIssue(id, isIssue: true)
                }
                if let runtime = self.runtimeStores.first(where: { $0.id == id }) {
                    let serverName = self.runtimeDisplayName(runtime)
                    self.triggerEvent(.serverDisconnected, runtime: runtime, subtitle: serverName, body: "\(serverName) disconnected.", chatText: "\(serverName) disconnected.")
                    if let error, !shouldSuppressError {
                        self.triggerEvent(.error, runtime: runtime, subtitle: serverName, body: error.localizedDescription, chatText: "Error: \(error.localizedDescription)")
                    }
                    runtime.disconnect(error: shouldSuppressError ? nil : error)
                }
            }
            withStateLock {
                tasks[id] = nil
            }
            await scheduleAutoReconnectIfNeeded(for: id, error: error)

        case .received(let id, let connection, let message):
            await MainActor.run {
                guard let runtime = self.runtimeStores.first(where: { $0.id == id }) else { return }
                if runtime.serverInfo == nil, let serverInfo = connection.serverInfo {
                    runtime.serverInfo = serverInfo
                }
            }
            await handleMessage(message, connection: connection, from: id)

        case .serverInfoChanged(let id, let connection):
            await MainActor.run {
                guard let runtime = self.runtimeStores.first(where: { $0.id == id }) else { return }
                runtime.serverInfo = connection.serverInfo
            }

        case .requiresPasswordChange(let id):
            // The server flagged this account as migrated from Wired 2.5 (SHA1 password).
            // Open the change-password sheet immediately so the user can set a proper password.
            await MainActor.run {
                self.presentChangePasswordIsMandatory = true
                self.presentChangePassword = id
            }
        }
    }

    private func isTransientConnectError(_ error: Error) -> Bool {
        let description = error.localizedDescription.lowercased()
        let transientMarkers = [
            "is unreachable",
            "network is unreachable",
            "host is down",
            "no route to host",
            "connection refused"
        ]

        return transientMarkers.contains { description.contains($0) }
    }

    private func cancelAutoReconnect(for id: UUID, clearUI: Bool) {
        let taskToCancel = withStateLock {
            let task = autoReconnectTasks[id]
            autoReconnectTasks[id] = nil
            if clearUI {
                autoReconnectAttempts[id] = 0
            }
            return task
        }
        taskToCancel?.cancel()
        if clearUI {
            Task { @MainActor in
                self.runtime(for: id)?.resetAutoReconnectState()
            }
        }
    }

    private func scheduleAutoReconnectIfNeeded(for id: UUID, error: Error?) async {
        if let reason = autoReconnectBlockReason(from: error) {
            withStateLock {
                autoReconnectBlockedReasons[id] = reason
            }
        }

        guard await shouldAutoReconnect(for: id) else {
            cancelAutoReconnect(for: id, clearUI: true)
            return
        }

        let alreadyScheduled = withStateLock { autoReconnectTasks[id] != nil }
        guard !alreadyScheduled else { return }

        let reconnectTask = Task { [weak self] in
            guard let self else { return }
            let intervalSeconds = 10.0

            while !Task.isCancelled {
                guard await self.shouldAutoReconnect(for: id) else { break }

                let attempt = self.withStateLock {
                    let next = (self.autoReconnectAttempts[id] ?? 0) + 1
                    self.autoReconnectAttempts[id] = next
                    return next
                }
                let nextAttemptAt = Date().addingTimeInterval(intervalSeconds)

                await MainActor.run {
                    self.runtime(for: id)?.setAutoReconnectState(
                        isScheduled: true,
                        attempt: attempt,
                        interval: intervalSeconds,
                        nextAttemptAt: nextAttemptAt
                    )
                }

                try? await Task.sleep(for: self.autoReconnectInterval)
                guard !Task.isCancelled else { break }

                await MainActor.run {
                    self.runtime(for: id)?.setAutoReconnectState(isScheduled: false)
                }

                guard await self.shouldAutoReconnect(for: id) else { break }

                let hasRunningTask = self.withStateLock { self.tasks[id] != nil }
                if hasRunningTask { continue }

                guard let configuration = self.withStateLock({ self.configurationsByID[id] }) else {
                    continue
                }

                self.connect(configuration, initiatedByAutoReconnect: true)
            }

            self.withStateLock {
                self.autoReconnectTasks[id] = nil
            }
            await MainActor.run {
                self.runtime(for: id)?.setAutoReconnectState(isScheduled: false)
            }
        }
        withStateLock {
            autoReconnectTasks[id] = reconnectTask
        }
    }

    private func shouldAutoReconnect(for id: UUID) async -> Bool {
        guard await isAutoReconnectEnabled(for: id) else {
            return false
        }

        let blocked = withStateLock { autoReconnectBlockedReasons[id] != nil }
        guard !blocked else {
            return false
        }

        return true
    }

    private func isAutoReconnectEnabled(for id: UUID) async -> Bool {
        let fallback = withStateLock { configurationsByID[id]?.autoReconnect ?? false }

        guard let modelContext else { return fallback }
        return await MainActor.run { [modelContext] in
            do {
                let descriptor = FetchDescriptor<Bookmark>()
                let bookmark = try modelContext.fetch(descriptor).first(where: { $0.id == id })
                return bookmark?.autoReconnect ?? fallback
            } catch {
                return fallback
            }
        }
    }

    private func autoReconnectBlockReason(from error: Error?) -> AutoReconnectBlockReason? {
        guard let error else { return nil }

        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            if let reason = autoReconnectBlockReason(from: message) {
                return reason
            }
        }

        let lowered = error.localizedDescription.lowercased()
        if lowered.contains("banned") {
            return .banned
        }
        if lowered.contains("kicked") {
            return .kicked
        }

        return nil
    }

    private func autoReconnectBlockReason(from message: P7Message) -> AutoReconnectBlockReason? {
        let name = (message.name ?? "").lowercased()
        if name == "wired.banned" {
            return .banned
        }

        if name == "wired.error" {
            let errorString = (message.string(forField: "wired.error.string") ?? "").lowercased()
            if errorString.contains("banned") {
                return .banned
            }
            if errorString.contains("kicked") {
                return .kicked
            }
        }

        return nil
    }

    func handleMessage(_ message: P7Message, connection: Connection, from id: UUID) async {
        guard let runtime = runtimeStores.first(where: { $0.id == id }) else { return }

        switch message.name {
        case "wired.banned":
            withStateLock {
                autoReconnectBlockedReasons[id] = .banned
            }

        // The page that asked says what to do. A shared board whose server is away would tell of an
        // error for each post on screen.
        case "wired.error" where LinkedServerError(message) != nil:
            break

        case "wired.federation.links_changed":
            Task { @MainActor in await runtime.refreshLinkedServers() }

        case "wired.error":
            if let reason = autoReconnectBlockReason(from: message) {
                withStateLock {
                    autoReconnectBlockedReasons[id] = reason
                }
            }
            let errorText = message.string(forField: "wired.error.string") ?? "Unknown server error"
            await MainActor.run {
                self.triggerEvent(
                    .error,
                    runtime: runtime,
                    subtitle: self.runtimeDisplayName(runtime),
                    body: errorText,
                    chatText: "Error: \(errorText)"
                )
            }

        case "wired.chat.user_kick":
            let runtimeUserID = await MainActor.run { runtime.userID }
            if let targetUserID = message.uint32(forField: "wired.user.disconnected_id"), targetUserID == runtimeUserID {
                withStateLock {
                    autoReconnectBlockedReasons[id] = .kicked
                }
            }
            await MainActor.run {
                self.handleModerationBroadcast(message, kind: "kicked", in: runtime)
            }

        case "wired.chat.user_ban":
            let runtimeUserID = await MainActor.run { runtime.userID }
            if let targetUserID = message.uint32(forField: "wired.user.disconnected_id"), targetUserID == runtimeUserID {
                withStateLock {
                    autoReconnectBlockedReasons[id] = .banned
                }
            }
            await MainActor.run {
                self.handleModerationBroadcast(message, kind: "banned", in: runtime)
            }

        case "wired.chat.user_disconnect":
            let runtimeUserID = await MainActor.run { runtime.userID }
            if let targetUserID = message.uint32(forField: "wired.user.disconnected_id"), targetUserID == runtimeUserID {
                withStateLock {
                    autoReconnectBlockedReasons[id] = .serverForcedDisconnect
                }
            }
            await MainActor.run {
                self.handleModerationBroadcast(message, kind: "disconnected", in: runtime)
            }

//        case "wired.error":
//            await MainActor.run {
//                runtime.lastError = WiredError(message: message)
//            }

        case "wired.login":
            await MainActor.run {
                runtime.userID = message.uint32(forField: "wired.user.id") ?? 0
                runtime.resetBoards()
            }
            await runtime.uploadPublicKey()

            let request = P7Message(withName: "wired.chat.get_chats", spec: spec)
            _ = try? await runtime.send(request)

            // Keep board bootstrap off the main message-processing path:
            // some servers may never answer these requests, which would stall
            // chat join events and leave the UI on "Connecting...".
            Task {
                try? await runtime.subscribeBoards()
                try? await runtime.getBoards()
                await runtime.bootstrapBoardThreads()
            }
        case "wired.account.privileges":
            var parsedPrivileges: [String: Any] = [:]

            for fieldName in spec.accountPrivileges ?? [] {
                if let field = spec.fieldsByName[fieldName] {
                    if field.type == .bool {
                        if let val = message.bool(forField: fieldName) {
                            parsedPrivileges[fieldName] = val
                        }
                    } else if field.type == .enum32 || field.type == .uint32 {
                        if let val = message.uint32(forField: fieldName) {
                            parsedPrivileges[fieldName] = val
                        }
                    }
                }
            }

            if let color = message.enumeration(forField: "wired.account.color")
                ?? message.uint32(forField: "wired.account.color") {
                parsedPrivileges["wired.account.color"] = color
            }

            let privileges = parsedPrivileges
            await MainActor.run {
                let previouslyHadOfflineList = runtime.hasPrivilege("wired.account.user.list_offline_users")
                runtime.privileges = privileges
                // If the offline-list privilege was just revoked, clear any cached
                // entries so the panel disappears immediately. Otherwise the user
                // would keep seeing a stale snapshot from their previous login.
                let stillHasOfflineList = runtime.hasPrivilege("wired.account.user.list_offline_users")
                if previouslyHadOfflineList && !stillHasOfflineList {
                    runtime.offlineUsers = []
                }
            }

            // Account or group privilege changes can alter board/thread/post visibility.
            // Re-sync the boards tree from server so UI stays in sync without reconnect.
            Task { @MainActor in
                await runtime.reloadBoardsAndThreads()
            }
            Task { @MainActor in await runtime.refreshLinkedServers() }
        case "wired.account.accounts_changed":
            await MainActor.run {
                NotificationCenter.default.post(
                    name: .wiredAccountAccountsChanged,
                    object: nil,
                    userInfo: ["runtimeID": id]
                )
            }
        case "wired.event.event":
            if let event = WiredServerEventRecord(message: message) {
                await MainActor.run {
                    NotificationCenter.default.post(
                        name: .wiredServerEventReceived,
                        object: RemoteServerEvent(connectionID: id, event: event)
                    )
                }
            }

        case "wired.log.message":
            if let entry = WiredLogEntry(message: message) {
                await MainActor.run {
                    NotificationCenter.default.post(
                        name: .wiredServerLogMessageReceived,
                        object: RemoteServerLogEntry(connectionID: id, entry: entry)
                    )
                }
            }

//        case "wired.user.info":
//            await updateUserInfo(from: message, in: runtime)
//            await MainActor.run {
//                runtime.showInfos.toggle()
//            }
        case "wired.server_info":
            await MainActor.run {
                runtime.serverInfo = connection.serverInfo
            }

        case "wired.chat.chat_list":
            if let chat = await parseChat(from: message) {
                await runtime.appendChat(chat)

                if await runtime.shouldJoinPublicChatAtLogin(chat.id) {
                    do {
                        try await runtime.joinChat(chat.id)
                    } catch {
                        await runtime.reportUnlessDisconnected(error)
                    }
                }
            }
        case "wired.chat.chat_created":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                await MainActor.run {
                    if runtime.chat(withID: chatID) == nil {
                        runtime.appendPrivateChat(
                            Chat(id: chatID, name: "Private Chat", isPrivate: true)
                        )
                    }
                    runtime.selectedChatID = chatID
                }
            }
        case "wired.chat.invitation":
            if let chatID = message.uint32(forField: "wired.chat.id"),
               let inviterUserID = message.uint32(forField: "wired.user.id") {
                await MainActor.run {
                    let inviterNick =
                        runtime.chats
                        .flatMap(\.users)
                        .first(where: { $0.id == inviterUserID })?
                        .nick

                    let invitation = ChatInvitation(chatID: chatID, inviterUserID: inviterUserID, inviterNick: inviterNick)
                    guard runtime.receive(invitation) else { return }
                    let inviter = inviterNick ?? "User"
                    self.triggerEvent(
                        .chatInvitationReceived,
                        runtime: runtime,
                        subtitle: inviter,
                        body: "Invitation to a private chat.",
                        chatText: "\(inviter) invited you to a private chat."
                    )
                }
            }

        case "wired.chat.public_chat_created":
            if let chat = await parseChat(from: message) {
                await runtime.appendChat(chat)

                if await runtime.shouldJoinPublicChatAtLogin(chat.id) {
                    do {
                        try await runtime.joinChat(chat.id)
                    } catch {
                        await runtime.reportUnlessDisconnected(error)
                    }
                }
            }

        case "wired.chat.public_chat_deleted":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                await MainActor.run {
                    runtime.removePublicChat(chatID)
                }
            }

        case "wired.chat.user_list":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                if let chat = await runtime.chat(withID: chatID) {
                    if let user = await parseUser(from: message) {
                        await MainActor.run {
                            _ = self.upsertUser(user, in: chat)
                            runtime.follow(user)
                            runtime.refreshPrivateChatName(chat)
                        }
                    }
                }
            }
        case "wired.chat.user_list.done":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                await MainActor.run {
                    if let chat = runtime.chat(withID: chatID) {
                        chat.joined = true
                        runtime.forgetReturn(to: chatID)
                        runtime.refreshPrivateChatName(chat)
                        runtime.checkArchiveAvailability(for: chat)
                    }
                }

                if chatID == 1 {
                    await MainActor.run {
                        runtime.joined = true
                    }
                }
            }
        case "wired.chat.topic":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                if let chat = await runtime.chat(withID: chatID) {
                    if let topic = message.string(forField: "wired.chat.topic.topic"),
                       let nick = message.string(forField: "wired.user.nick"),
                       let time = message.date(forField: "wired.chat.topic.time") {
                        await MainActor.run {
                            chat.topic = Topic(topic: topic, nick: nick, time: time)
                        }
                    }
                }
            }

        case "wired.chat.user_join":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                if let chat = await runtime.chat(withID: chatID) {
                    if let user = await parseUser(from: message) {
                        await MainActor.run {
                            runtime.clearIncomingChatTyping(chatID: chatID, userID: user.id)
                            let wasInserted = self.upsertUser(user, in: chat)
                            runtime.follow(user)
                            if wasInserted {
                                // chat.messages.append(ChatEvent(chat: chat, user: user, type: .join, text: ""))
                                if user.id != runtime.userID, !runtime.isHidden(user) {
                                    self.triggerEvent(
                                        .userJoined,
                                        runtime: runtime,
                                        chat: chat,
                                        subtitle: user.nick,
                                        body: "\(user.nick) joined \(chat.name).",
                                        chatText: "\(user.nick) joined \(chat.name)."
                                    )
                                }
                            }
                            runtime.refreshPrivateChatName(chat)
                        }
                    }
                }
            }
        case "wired.chat.user_leave":
            if  let chatID = message.uint32(forField: "wired.chat.id"),
                let userID = message.uint32(forField: "wired.user.id") {
                if let chat = await runtime.chat(withID: chatID) {
                    await MainActor.run {
                        runtime.clearIncomingChatTyping(chatID: chatID, userID: userID)
                        if let user = chat.users.first(where: { $0.id == userID }) {
                            let nick = user.nick
                            // chat.messages.append(ChatEvent(chat: chat, user: user, type: .leave, text: ""))
                            let isHidden = runtime.isHidden(user)
                            chat.users.removeAll { $0.id == user.id }
                            runtime.forgetIfGone(userID: userID)
                            if userID != runtime.userID, !isHidden {
                                self.triggerEvent(
                                    .userLeft,
                                    runtime: runtime,
                                    chat: chat,
                                    subtitle: nick,
                                    body: "\(nick) left \(chat.name).",
                                    chatText: "\(nick) left \(chat.name)."
                                )
                            }
                        }
                        runtime.refreshPrivateChatName(chat)

                        // Keep local joined state authoritative when our own user leaves.
                        if userID == runtime.userID {
                            if chat.isPrivate {
                                runtime.removePrivateChat(chat.id)
                            } else {
                                chat.joined = false
                                if runtime.selectedChatID == chat.id {
                                    runtime.selectedChatID = 1
                                }
                            }
                        }
                    }
                }
            }
        case "wired.chat.user_decline_invitation":
            if let chatID = message.uint32(forField: "wired.chat.id"),
               let userID = message.uint32(forField: "wired.user.id"),
               let chat = await runtime.chat(withID: chatID) {
                await MainActor.run {
                    runtime.declinedChatInvitations[chatID, default: []].insert(userID)
                    if let user = chat.users.first(where: { $0.id == userID }) {
                        let event = ChatEvent(chat: chat, user: user, type: .leave, text: "")
                        runtime.markIfHidden(event)
                        appendChatMessage(event, to: chat)
                    }
                }
            }
        case "wired.chat.user_status":
            if let userID = message.uint32(forField: "wired.user.id") {
                let targetChatID = message.uint32(forField: "wired.chat.id")
                let incomingNick = message.string(forField: "wired.user.nick")
                let incomingStatus = message.string(forField: "wired.user.status")

                await MainActor.run {
                    let targetChats: [Chat]
                    if let targetChatID {
                        targetChats = (runtime.chats + runtime.private_chats).filter { $0.id == targetChatID }
                    } else {
                        targetChats = runtime.chats + runtime.private_chats
                    }

                    var hiddenChanged = false
                    for chat in targetChats {
                        guard let user = chat.users.first(where: { $0.id == userID }) else { continue }
                        let previousNick = user.nick
                        let previousStatus = user.status
                        // A server repeats the status of every session of an account when one
                        // of them starts or ends a transfer: most of these messages change
                        // nothing. Writing a value, even the same one, redraws every view that
                        // reads it, so only what differs is written.
                        let nick = message.string(forField: "wired.user.nick") ?? user.nick
                        if user.nick != nick {
                            let wasHidden = runtime.isHidden(user)
                            runtime.rememberHiddenNick(of: user)
                            user.nick = nick
                            runtime.follow(user)
                            hiddenChanged = hiddenChanged || wasHidden || runtime.isHidden(user)
                        }
                        if user.status != incomingStatus { user.status = incomingStatus }
                        if let icon = message.data(forField: "wired.user.icon"), user.icon != icon { user.icon = icon }
                        if let idle = message.bool(forField: "wired.user.idle"), user.idle != idle { user.idle = idle }
                        let color = message.enumeration(forField: "wired.account.color")
                            ?? message.uint32(forField: "wired.account.color")
                            ?? user.color
                        if user.color != color { user.color = color }
                        let activeTransfer = parseActiveTransfer(from: message)
                        if user.activeTransfer != activeTransfer { user.activeTransfer = activeTransfer }
                        if nick != previousNick { runtime.refreshPrivateChatName(chat) }

                        guard user.id != runtime.userID, !runtime.isHidden(user) else { continue }

                        if let incomingNick, incomingNick != previousNick {
                            self.triggerEvent(
                                .userChangedNick,
                                runtime: runtime,
                                chat: chat,
                                subtitle: previousNick,
                                body: "\(previousNick) is now \(incomingNick).",
                                chatText: "\(previousNick) is now \(incomingNick)."
                            )

                            // Propagate nick change to any open direct message conversation
                            if let conv = runtime.messageConversations.first(where: {
                                $0.kind == .direct && $0.participantUserID == userID
                            }) {
                                conv.participantNick = incomingNick
                                conv.title = incomingNick
                            }
                        }

                        if incomingStatus != previousStatus {
                            self.triggerEvent(
                                .userChangedStatus,
                                runtime: runtime,
                                chat: chat,
                                subtitle: user.nick,
                                body: "\(user.nick) changed status.",
                                chatText: "\(user.nick) changed status."
                            )
                        }
                    }
                    if hiddenChanged { runtime.refreshHidden() }
                }
            }
        case "wired.chat.say":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                if let userID = message.uint32(forField: "wired.user.id") {
                    if let chat = await runtime.chat(withID: chatID) {
                        if let user = await chat.users.first(where: { $0.id == userID }) {
                            if let say = message.string(forField: "wired.chat.say") {
                                let attachments = ChatAttachmentDescriptor.descriptors(from: message)
                                let serverMessageID = message.string(forField: "wired.chat.message.id")
                                await MainActor.run {
                                    runtime.clearIncomingChatTyping(chatID: chatID, userID: userID)
                                    let event = ChatEvent(chat: chat, user: user, type: .say, text: say, attachments: attachments)
                                    event.serverMessageID = serverMessageID
                                    if userID != runtime.userID { event.mentionedNick = runtime.nickNamed(in: say, by: user.nick, among: chat.users) }
                                    runtime.markIfHidden(event)
                                    appendChatMessage(
                                        event,
                                        to: chat,
                                        runtime: runtime
                                    )

                                    if userID != runtime.userID {
                                        self.tell(of: event, in: chat, runtime: runtime, chatText: "[\(chat.name)] <\(user.nick)> \(say)")
                                    } else {
                                        self.triggerEvent(
                                            .chatSent,
                                            runtime: runtime,
                                            subtitle: user.nick,
                                            body: say,
                                            chatText: "[\(chat.name)] <\(user.nick)> \(say)"
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        case "wired.chat.me":
            if let chatID = message.uint32(forField: "wired.chat.id") {
                if let userID = message.uint32(forField: "wired.user.id") {
                    if let chat = await runtime.chat(withID: chatID) {
                        if let user = await chat.users.first(where: { $0.id == userID }) {
                            if let say = message.string(forField: "wired.chat.me") {
                                let attachments = ChatAttachmentDescriptor.descriptors(from: message)
                                let serverMessageID = message.string(forField: "wired.chat.message.id")
                                await MainActor.run {
                                    runtime.clearIncomingChatTyping(chatID: chatID, userID: userID)
                                    let event = ChatEvent(chat: chat, user: user, type: .me, text: say, attachments: attachments)
                                    event.serverMessageID = serverMessageID
                                    if userID != runtime.userID { event.mentionedNick = runtime.nickNamed(in: say, by: user.nick, among: chat.users) }
                                    runtime.markIfHidden(event)
                                    appendChatMessage(
                                        event,
                                        to: chat,
                                        runtime: runtime
                                    )

                                    if userID != runtime.userID {
                                        self.tell(of: event, in: chat, runtime: runtime, chatText: "[\(chat.name)] * \(user.nick) \(say)")
                                    } else {
                                        self.triggerEvent(
                                            .chatSent,
                                            runtime: runtime,
                                            subtitle: user.nick,
                                            body: say,
                                            chatText: "[\(chat.name)] * \(user.nick) \(say)"
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        case "wired.chat.typing":
            if let chatID = message.uint32(forField: "wired.chat.id"),
               let userID = message.uint32(forField: "wired.user.id"),
               let isTyping = message.bool(forField: "wired.chat.typing") {
                await MainActor.run {
                    runtime.applyIncomingChatTyping(chatID: chatID, userID: userID, isTyping: isTyping)
                }
            }
        case "wired.chat.reaction_added", "wired.chat.reaction_removed":
            if let chatID = message.uint32(forField: "wired.chat.id"),
               let messageID = message.string(forField: "wired.chat.message.id"),
               let emoji = message.string(forField: "wired.chat.reaction.emoji"),
               let count = message.uint32(forField: "wired.chat.reaction.count") {
                let added = (message.name == "wired.chat.reaction_added")
                let nick = message.string(forField: "wired.chat.reaction.nick")
                await MainActor.run {
                    let event = runtime.applyChatReactionBroadcast(
                        ConnectionRuntime.ChatReactionBroadcast(
                            chatID: chatID,
                            messageID: messageID,
                            emoji: emoji,
                            count: Int(count),
                            added: added,
                            nick: nick,
                            countAsUnread: self.shouldIncrementUnreadForChatMessage(in: runtime, chatID: chatID)
                        )
                    )

                    if added, let reactorNick = nick, reactorNick != runtime.currentNick, event?.isHidden != true, !runtime.isHidden(nick: reactorNick) {
                        let subject = event?.reactionNotificationSubject ?? "a chat message"
                        self.triggerEvent(
                            .chatReactionReceived,
                            runtime: runtime,
                            subtitle: reactorNick,
                            body: "\(reactorNick) reacted with \(emoji) to \(subject)",
                            chatText: nil
                        )
                    }
                }
            }
        case "wired.message.message":
            if let senderUserID = message.uint32(forField: "wired.user.id"),
               let body = message.string(forField: "wired.message.message") {
                let attachments = ChatAttachmentDescriptor.descriptors(from: message)
                await MainActor.run {
                    guard senderUserID != runtime.userID else { return }
                    runtime.receivePrivateMessage(from: senderUserID, text: body, attachments: attachments)
                    let conversation = runtime.messageConversations.first(where: {
                        $0.kind == .direct && $0.participantUserID == senderUserID
                    })
                    guard conversation?.isHidden != true else { return }
                    let sender = conversation?.title ?? "User"
                    self.triggerEvent(
                        .messageReceived,
                        runtime: runtime,
                        subtitle: sender,
                        body: body.withSharedItemsByTitle,
                        chatText: "Private message from \(sender): \(body.withSharedItemsByTitle)",
                        quoting: User(id: senderUserID, nick: sender, icon: Data(), idle: false)
                    )
                }
            }
        case "wired.message.broadcast":
            if let body = message.string(forField: "wired.message.broadcast") {
                let senderUserID = message.uint32(forField: "wired.user.id")
                await MainActor.run {
                    // Filter own echo: skip only if senderUserID is clearly our own ID.
                    // Some servers put the recipient's ID in wired.user.id (not the sender's),
                    // so we only skip when senderUserID == runtime.userID AND runtime.userID != 0.
                    if let sid = senderUserID, sid == runtime.userID, runtime.userID != 0 { return }
                    runtime.receiveBroadcastMessage(from: senderUserID ?? 0, text: body)

                    // Announced unless the user is reading the messages of that very server.
                    if runtime.selectedTab != .messages || !self.isBeingLookedAt(runtime.id) {
                        let resolvedSenderID = senderUserID ?? 0
                        let nick =
                            runtime.messageConversations
                            .first(where: { $0.kind == .broadcast })?
                            .messages
                            .last(where: { $0.senderUserID == resolvedSenderID })?
                            .senderNick ?? "User"
                        self.triggerEvent(
                            .broadcastReceived,
                            runtime: runtime,
                            subtitle: nick,
                            body: body,
                            chatText: "Broadcast from \(nick): \(body)"
                        )
                    }
                }
            }

        case "wired.message.offline_message":
            if let senderLogin = message.string(forField: "wired.message.offline.sender_login"),
               let body = message.string(forField: "wired.message.message"),
               let date = message.date(forField: "wired.message.offline.date") {
                let senderNick = message.string(forField: "wired.message.offline.sender_nick")
                let isEncrypted = message.bool(forField: "wired.message.offline.encrypted") ?? false
                let displayName = senderNick ?? senderLogin
                let messageID = message.string(forField: "wired.message.offline.id")
                let isSaved = await MainActor.run {
                    let result = runtime.receiveOfflineMessage(
                        id: messageID.flatMap(UUID.init(uuidString:)),
                        fromLogin: senderLogin, senderNick: senderNick, text: body, date: date, isEncrypted: isEncrypted
                    )
                    guard result.isNew, !result.isHidden else { return result.isSaved }
                    self.triggerEvent(
                        .messageReceived,
                        runtime: runtime,
                        subtitle: displayName,
                        body: "New private message from \(displayName)",
                        chatText: "Offline message from \(displayName)"
                    )
                    return result.isSaved
                }
                // Not awaited here: the reply is handled by this same message loop.
                if isSaved, let messageID {
                    Task { await runtime.confirmOfflineMessage(messageID) }
                }
            }

        case "wired.user.offline_list":
            if let login = message.string(forField: "wired.message.offline.recipient_login") {
                let nick = message.string(forField: "wired.user.nick")
                await MainActor.run {
                    runtime.receiveOfflineUserList(login: login, nick: nick)
                }
            }

        case "wired.user.offline_list.done":
            break

        case "wired.file.directory_changed":
            if let path = message.string(forField: "wired.file.path") {
                NotificationCenter.default.post(
                    name: .wiredFileDirectoryChanged,
                    object: RemoteDirectoryEvent(connectionID: id, path: path)
                )
            }

        case "wired.file.directory_deleted":
            if let path = message.string(forField: "wired.file.path") {
                NotificationCenter.default.post(
                    name: .wiredFileDirectoryDeleted,
                    object: RemoteDirectoryEvent(connectionID: id, path: path)
                )
            }

        // MARK: - Board list (initial load)

        case "wired.board.board_list":
            await MainActor.run { runtime.receiveBoard(from: message) }

        case "wired.board.board_list.done":
            await MainActor.run { runtime.boardsLoaded = true }

        // MARK: - Thread list

        case "wired.board.thread_list":
            guard
                let boardPath = message.string(forField: "wired.board.board"),
                let uuid      = message.uuid(forField: "wired.board.thread"),
                let subject   = message.string(forField: "wired.board.subject"),
                let nick      = message.string(forField: "wired.user.nick"),
                let postDate  = message.date(forField: "wired.board.post_date")
            else { break }
            let replies = Int(message.uint32(forField: "wired.board.replies") ?? 0)
            let isOwn   = message.bool(forField: "wired.board.own_thread") ?? false
            let lastReplyDate = message.date(forField: "wired.board.latest_reply_date")
            await MainActor.run {
                if let board = runtime.boardsByPath[boardPath] {
                    guard !board.threads.contains(where: { $0.uuid == uuid }) else { return }
                    let thread = BoardThread(uuid: uuid, boardPath: boardPath,
                                            subject: subject, nick: nick,
                                            postDate: postDate, replies: replies, isOwn: isOwn)
                    thread.authorServer = message.string(forField: "wired.federation.author")
                    thread.lastReplyDate = lastReplyDate
                    thread.lastReplyUUID = message.uuid(forField: "wired.board.latest_reply")
                    if let emojisStr = message.string(forField: "wired.board.reaction.emojis"),
                       !emojisStr.isEmpty {
                        thread.topReactionEmojis = emojisStr.components(separatedBy: "|")
                    }
                    runtime.applyBoardThreadListState(to: thread)
                    board.threads.append(thread)
                }
            }

        case "wired.board.thread_list.done":
            break

        // MARK: - Thread content (first post + replies)

        case "wired.board.thread":
            guard
                let threadUUID = message.uuid(forField: "wired.board.thread"),
                let text = message.string(forField: "wired.board.text")
            else { break }
            let attachments = ChatAttachmentDescriptor.descriptors(from: message)
            await MainActor.run {
                if let thread = runtime.thread(uuid: threadUUID) {
                    let rootPost = BoardPost(
                        uuid: "thread-root-\(threadUUID)",
                        threadUUID: threadUUID,
                        text: text,
                        nick: thread.nick,
                        postDate: thread.postDate,
                        icon: message.data(forField: "wired.user.icon"),
                        isOwn: thread.isOwn,
                        isThreadBody: true,
                        attachments: attachments
                    )
                    rootPost.authorServer = thread.authorServer
                    thread.beginReceiving(rootPost)
                }
            }

        case "wired.board.post_list":
            guard
                let postUUID   = message.uuid(forField: "wired.board.post"),
                let threadUUID = message.uuid(forField: "wired.board.thread"),
                let text       = message.string(forField: "wired.board.text"),
                let nick       = message.string(forField: "wired.user.nick"),
                let postDate   = message.date(forField: "wired.board.post_date")
            else { break }
            let isOwn = message.bool(forField: "wired.board.own_post") ?? false
            let icon = message.data(forField: "wired.user.icon")
            let editDate = message.date(forField: "wired.board.edit_date")
            let attachments = ChatAttachmentDescriptor.descriptors(from: message)
            await MainActor.run {
                if let thread = runtime.thread(uuid: threadUUID) {
                    let post = BoardPost(uuid: postUUID, threadUUID: threadUUID,
                                        text: text, nick: nick, postDate: postDate,
                                        icon: icon,
                                        isOwn: isOwn,
                                        attachments: attachments)
                    post.authorServer = message.string(forField: "wired.federation.author")
                    if let editDate {
                        post.editDate = editDate
                    }
                    thread.receive(post)
                }
            }

        case "wired.board.post_list.done":
            if let threadUUID = message.uuid(forField: "wired.board.thread") {
                await MainActor.run {
                    guard let thread = runtime.thread(uuid: threadUUID) else { return }
                    thread.endReceiving()
                    runtime.refreshThreadUnreadState(for: thread)
                    if self.shouldAutoMarkBoardThreadAsRead(in: runtime, thread: thread) {
                        runtime.markThreadAsRead(thread)
                    }
                }
            }

        // MARK: - Live board events

        case "wired.board.board_added":
            await MainActor.run { runtime.receiveBoard(from: message) }

        case "wired.board.board_deleted":
            guard let path = message.string(forField: "wired.board.board") else { break }
            await MainActor.run { runtime.removeBoard(path) }

        case "wired.board.board_renamed", "wired.board.board_moved":
            guard
                let oldPath = message.string(forField: "wired.board.board"),
                let newPath = message.string(forField: "wired.board.new_board")
            else { break }
            await MainActor.run {
                runtime.moveBoardInTree(from: oldPath, to: newPath)
            }

        case "wired.board.board_info":
            guard let path = message.string(forField: "wired.board.board") else { break }
            await MainActor.run {
                runtime.boardsByPath[path]?.apply(message)
            }

        case "wired.board.board_info_changed":
            guard let path = message.string(forField: "wired.board.board") else { break }
            if message.string(forField: "wired.federation.origin") != nil {
                await MainActor.run { runtime.applySharedBoardsChange(message) }
                break
            }
            await MainActor.run {
                if let board = runtime.boardsByPath[path] {
                    if let r = message.bool(forField: "wired.board.readable") { board.readable = r }
                    if let w = message.bool(forField: "wired.board.writable") { board.writable = w }
                }
            }

            // Permissions can hide or show boards for this account. And one message speaks for every
            // board that linked servers read, or no longer read.
            Task { @MainActor in await runtime.refreshBoards() }

        // MARK: - Live thread events

        case "wired.board.thread_added":
            guard
                let boardPath = message.string(forField: "wired.board.board"),
                let uuid      = message.uuid(forField: "wired.board.thread"),
                let subject   = message.string(forField: "wired.board.subject"),
                let nick      = message.string(forField: "wired.user.nick"),
                let postDate  = message.date(forField: "wired.board.post_date")
            else { break }
            await MainActor.run {
                if let board = runtime.boardsByPath[boardPath] {
                    guard !board.threads.contains(where: { $0.uuid == uuid }) else { return }
                    let ownThread = message.bool(forField: "wired.board.own_thread") ?? false
                    let thread = BoardThread(uuid: uuid, boardPath: boardPath,
                                            subject: subject, nick: nick,
                                            postDate: postDate,
                                            isOwn: ownThread)
                    thread.authorServer = message.string(forField: "wired.federation.author")
                    thread.lastReplyDate = message.date(forField: "wired.board.latest_reply_date")
                    thread.lastReplyUUID = message.uuid(forField: "wired.board.latest_reply")
                    if ownThread {
                        runtime.markOwnThreadAsRead(thread)
                    } else if thread.authorServer != nil {
                        runtime.applyBoardThreadListState(to: thread)
                        // Without its text, it was written while the other server could not be reached:
                        // counted, but not told one by one.
                        if let text = message.string(forField: "wired.board.text"), !text.isEmpty {
                            self.tellOfPost(in: thread, by: nick, from: thread.authorServer, text: text,
                                            chatText: "Board post added in \(runtime.displayPath(boardPath)): \(subject) by \(thread.author)", runtime: runtime)
                        }
                    } else {
                        runtime.applyBoardThreadListState(to: thread)
                        // Servers before beta 29 do not say the text: the subject may still name somebody.
                        self.tellOfPost(in: thread, by: nick, text: [subject, message.string(forField: "wired.board.text") ?? ""].joined(separator: "\n"),
                                        chatText: "Board post added in \(runtime.displayPath(boardPath)): \(subject) by \(nick)", runtime: runtime)
                    }
                    board.threads.append(thread)
                }
            }

        case "wired.board.thread_changed":
            guard let uuid = message.uuid(forField: "wired.board.thread") else { break }
            let threadNeedingReload: BoardThread? = await MainActor.run {
                guard let thread = runtime.thread(uuid: uuid) else {
                    if let boardPath = message.string(forField: "wired.board.board"),
                       let board = runtime.boardsByPath[boardPath] {
                        // Thread may not be loaded yet on this connection; materialize it so unread badges stay correct.
                        let subject = message.string(forField: "wired.board.subject") ?? "Thread"
                        let nick = message.string(forField: "wired.user.nick") ?? ""
                        // With a post, this is the nickname of who replied, not of who started the thread.
                        let server = message.string(forField: "wired.federation.author")
                            ?? (message.uuid(forField: "wired.board.post") == nil ? board.origin : nil)
                        let isFromHidden = message.uuid(forField: "wired.board.post") != nil && runtime.isHidden(nick: nick, origin: server)
                        let postDate =
                            message.date(forField: "wired.board.latest_reply_date")
                            ?? message.date(forField: "wired.board.post_date")
                            ?? Date()

                        let thread = BoardThread(
                            uuid: uuid,
                            boardPath: boardPath,
                            subject: subject,
                            nick: isFromHidden ? "" : nick,
                            postDate: postDate,
                            replies: Int(message.uint32(forField: "wired.board.replies") ?? 0),
                            isOwn: false
                        )
                        thread.authorServer = server
                        thread.apply(message)
                        runtime.noteOrigin(of: message, in: thread, after: nil)
                        runtime.applyBoardThreadListState(to: thread)
                        board.threads.append(thread)
                        let isOwnPostEvent = message.bool(forField: "wired.board.own_post") ?? false
                        let latestReplyChanged = thread.lastReplyUUID != nil

                        if isOwnPostEvent {
                            runtime.markOwnThreadAsRead(
                                thread,
                                postUUID: message.uuid(forField: "wired.board.post")
                            )
                        } else if latestReplyChanged {
                            runtime.refreshThreadUnreadState(for: thread)
                        }

                        if self.shouldAutoMarkBoardThreadAsRead(in: runtime, thread: thread) {
                            runtime.markThreadAsRead(thread)
                        } else if latestReplyChanged && !isOwnPostEvent && (board.origin == nil || !nick.isEmpty) {
                            self.tellOfPost(in: thread, by: nick, from: thread.authorServer, text: message.string(forField: "wired.board.text") ?? "",
                                            postUUID: message.uuid(forField: "wired.board.post"),
                                            chatText: "Board activity in \(boardPath): \(subject)", runtime: runtime)
                        }
                    }
                    return nil
                }

                let previousLatestReplyUUID = thread.lastReplyUUID
                let previousEditDate = thread.editDate
                let previousReplies = thread.replies
                thread.apply(message)
                // The server names no last reply when the only one has been deleted.
                if thread.replies == 0 { thread.lastReplyUUID = nil; thread.lastReplyDate = nil }
                let hasLostReplies = thread.replies < previousReplies
                runtime.noteOrigin(of: message, in: thread, after: previousLatestReplyUUID)
                let latestReplyChanged = thread.lastReplyUUID != previousLatestReplyUUID
                let threadEdited = thread.editDate != previousEditDate

                let isOwnPostEvent = message.bool(forField: "wired.board.own_post") ?? false
                let shouldAutoRead = self.shouldAutoMarkBoardThreadAsRead(in: runtime, thread: thread)

                if isOwnPostEvent {
                    runtime.markOwnThreadAsRead(
                        thread,
                        postUUID: message.uuid(forField: "wired.board.post")
                    )
                } else {
                    runtime.refreshThreadUnreadState(for: thread)
                }

                if shouldAutoRead {
                    runtime.markThreadAsRead(thread)
                } else if latestReplyChanged && !isOwnPostEvent && !hasLostReplies {
                    let boardPath = message.string(forField: "wired.board.board") ?? thread.boardPath
                    let isShared = runtime.isFromLinkedServer(thread)
                    // Without the post, it came while the other server could not be reached.
                    if !isShared || message.uuid(forField: "wired.board.post") != nil {
                        self.tellOfPost(in: thread, by: message.string(forField: "wired.user.nick") ?? thread.nick,
                                        from: runtime.writerServer(of: message, in: thread),
                                        text: message.string(forField: "wired.board.text") ?? "", postUUID: message.uuid(forField: "wired.board.post"),
                                        chatText: "Board activity in \(runtime.displayPath(boardPath)): \(thread.subject)", runtime: runtime)
                    }
                }

                let isViewingThread =
                    runtime.selectedTab == .boards &&
                    runtime.selectedThreadUUID == thread.uuid &&
                    runtime.selectedBoardPath == thread.boardPath

                if thread.postsLoaded, latestReplyChanged, !hasLostReplies {
                    if let latestReplyUUID = thread.lastReplyUUID,
                       let pendingLocalUUID = runtime.pendingLocalPostUUID(forThread: thread.uuid),
                       let localPost = thread.posts.first(where: { $0.uuid == pendingLocalUUID }) {
                        // Reconcile optimistic local post with server-issued UUID/date.
                        localPost.uuid = latestReplyUUID
                        if let latestReplyDate = thread.lastReplyDate {
                            localPost.postDate = latestReplyDate
                        }
                        // Ensure the reconciled post stays at the very end.
                        if let index = thread.posts.firstIndex(where: { $0 === localPost }) {
                            let post = thread.posts.remove(at: index)
                            thread.posts.append(post)
                        }
                        runtime.clearPendingLocalPostUUID(forThread: thread.uuid)
                        if shouldAutoRead {
                            runtime.markThreadAsRead(thread)
                        }
                    } else if isViewingThread,
                              let postUUID = message.uuid(forField: "wired.board.post"),
                              let text = message.string(forField: "wired.board.text"),
                              let nick = message.string(forField: "wired.user.nick"),
                              let postDate = message.date(forField: "wired.board.post_date") {
                        let attachments = ChatAttachmentDescriptor.descriptors(from: message)
                        // Remote reply while viewing: append incrementally to avoid full reload.
                        if let existing = thread.posts.first(where: { $0.uuid == postUUID }) {
                            existing.text = text
                            existing.nick = nick
                            existing.authorServer = message.string(forField: "wired.federation.author")
                            runtime.markIfHidden(existing)
                            existing.postDate = postDate
                            existing.icon = message.data(forField: "wired.user.icon")
                            existing.isOwn = message.bool(forField: "wired.board.own_post") ?? false
                            existing.editDate = message.date(forField: "wired.board.edit_date")
                            existing.attachments = attachments
                            if let index = thread.posts.firstIndex(where: { $0 === existing }) {
                                let post = thread.posts.remove(at: index)
                                thread.posts.append(post)
                            }
                        } else {
                            let post = BoardPost(
                                uuid: postUUID,
                                threadUUID: thread.uuid,
                                text: text,
                                nick: nick,
                                postDate: postDate,
                                icon: message.data(forField: "wired.user.icon"),
                                isOwn: message.bool(forField: "wired.board.own_post") ?? false,
                                attachments: attachments
                            )
                            post.authorServer = message.string(forField: "wired.federation.author")
                            post.editDate = message.date(forField: "wired.board.edit_date")
                            runtime.markIfHidden(post)
                            thread.posts.append(post)
                            thread.receive(post)
                        }
                        runtime.clearPendingLocalPostUUID(forThread: thread.uuid)
                        if shouldAutoRead {
                            runtime.markThreadAsRead(thread)
                        }
                        return nil
                    } else if isViewingThread {
                        // Pending local post was not found; drop stale marker then fallback reload.
                        runtime.clearPendingLocalPostUUID(forThread: thread.uuid)
                        // If another user replied while this thread is visible, refresh posts.
                        return thread
                    } else {
                        // The count and the notification told of a reply that opening the thread
                        // did not show: its posts were kept from the first time.
                        thread.isStale = true
                    }
                } else if thread.postsLoaded, threadEdited || hasLostReplies {
                    // Thread/post edits should refresh the currently visible post list.
                    if isViewingThread { return thread }
                    thread.isStale = true
                } else if thread.postsLoaded, runtime.isFromLinkedServer(thread) {
                    runtime.refreshReactions(of: thread, isOnScreen: isViewingThread)
                }
                return nil
            }
            if let threadNeedingReload {
                Task { @MainActor in
                    try? await runtime.getPosts(forThread: threadNeedingReload)
                }
            }

        case "wired.board.thread_moved":
            guard
                let uuid        = message.uuid(forField: "wired.board.thread"),
                let newBoardPath = message.string(forField: "wired.board.new_board")
            else { break }
            await MainActor.run {
                if let thread = runtime.thread(uuid: uuid) {
                    runtime.boardsByPath[thread.boardPath]?.threads.removeAll { $0.uuid == uuid }
                    thread.boardPath = newBoardPath
                    runtime.boardsByPath[newBoardPath]?.threads.append(thread)
                }
            }

        case "wired.board.thread_deleted":
            guard let uuid = message.uuid(forField: "wired.board.thread") else { break }
            await MainActor.run {
                if let thread = runtime.thread(uuid: uuid) {
                    runtime.boardsByPath[thread.boardPath]?.threads.removeAll { $0.uuid == uuid }
                    runtime.connectionController.updateNotificationsBadge()
                }
            }

        case "wired.board.reaction_added", "wired.board.reaction_removed":
            guard
                let threadUUID = message.uuid(forField: "wired.board.thread"),
                let emoji      = message.string(forField: "wired.board.reaction.emoji"),
                let count      = message.uint32(forField: "wired.board.reaction.count")
            else { break }
            let postUUID = message.uuid(forField: "wired.board.post")
            let nick     = message.string(forField: "wired.board.reaction.nick")
            let added    = message.name == "wired.board.reaction_added"
            await MainActor.run {
                runtime.applyReactionBroadcast(
                    threadUUID: threadUUID,
                    postUUID: postUUID,
                    emoji: emoji,
                    count: Int(count),
                    added: added,
                    nick: nick
                )

                // Fire event notification only for incoming reactions (not our own).
                if added, let reactorNick = nick, reactorNick != runtime.currentNick, !runtime.isHidden(nick: reactorNick),
                   runtime.thread(uuid: threadUUID)?.isHidden != true {
                    let subject = runtime.thread(uuid: threadUUID)?.subject ?? "a thread"
                    self.triggerEvent(
                        .boardReactionReceived,
                        runtime: runtime,
                        subtitle: reactorNick,
                        body: "\(reactorNick) reacted with \(emoji) to \(subject)",
                        chatText: nil
                    )
                }
            }

        default:
            break
        }
    }

    // MARK: -
    @MainActor private func parseChat(from message: P7Message) -> Chat? {
        guard
            let id = message.uint32(forField: "wired.chat.id"),
            let name = message.string(forField: "wired.chat.name")
        else {
            return nil
        }

        return .init(
            id: id,
            name: name
        )
    }

    @MainActor private func parseUser(from message: P7Message) -> User? {
        guard
            let id = message.uint32(forField: "wired.user.id"),
            let nick = message.string(forField: "wired.user.nick"),
            let icon = message.data(forField: "wired.user.icon"),
            let idle = message.bool(forField: "wired.user.idle")
        else {
            return nil
        }

        let user = User(
            id: id,
            nick: nick,
            status: message.string(forField: "wired.user.status"),
            icon: icon,
            idle: idle
        )

        user.color = message.enumeration(forField: "wired.account.color")
            ?? message.uint32(forField: "wired.account.color")
            ?? 0
        user.activeTransfer = parseActiveTransfer(from: message)

        return user
    }

    @MainActor
    @discardableResult
    private func upsertUser(_ user: User, in chat: Chat) -> Bool {
        if let existing = chat.users.first(where: { $0.id == user.id }) {
            existing.nick = user.nick
            existing.status = user.status
            existing.icon = user.icon
            existing.idle = user.idle
            existing.color = user.color
            existing.activeTransfer = user.activeTransfer
            return false
        }

        chat.users.append(user)
        return true
    }

    @MainActor public func updateUserInfo(from message: P7Message, in runtime: ConnectionRuntime) async {
        if let userID = message.uint32(forField: "wired.user.id") {
            for chat in runtime.chats {
                if let user = chat.users.first(where: { $0.id == userID }) {
                    let activeTransfer = parseActiveTransfer(from: message)
                    await MainActor.run {
                        user.activeTransfer = activeTransfer
                    }

                    if let login = message.string(forField: "wired.user.login") {
                        await MainActor.run {
                            guard user.login != login else { return }
                            user.login = login
                            if runtime.hidesSomebody { runtime.refreshHidden() }
                        }
                    }

                    if let ip = message.string(forField: "wired.user.ip") {
                        await MainActor.run {
                            user.ipAddress = ip
                        }
                    }

                    if let host = message.string(forField: "wired.user.host") {
                        await MainActor.run {
                            user.host = host
                        }
                    }

                    if let cipherName = message.string(forField: "wired.user.cipher.name") {
                        await MainActor.run {
                            user.cipherName = cipherName
                        }
                    }

                    if let cipherBits = message.string(forField: "wired.user.cipher.bits") {
                        await MainActor.run {
                            user.cipherBits = cipherBits
                        }
                    }

                    if let appVersion = message.string(forField: "wired.info.application.version") {
                        await MainActor.run {
                            user.appVersion = appVersion
                        }
                    }

                    if let appBuild = message.string(forField: "wired.info.application.build") {
                        await MainActor.run {
                            user.appBuild = appBuild
                        }
                    }

                    if let osName = message.string(forField: "wired.info.os.name") {
                        await MainActor.run {
                            user.osName = osName
                        }
                    }

                    if let osVersion = message.string(forField: "wired.info.os.version") {
                        await MainActor.run {
                            user.osVersion = osVersion
                        }
                    }

                    if let arch = message.string(forField: "wired.info.arch") {
                        await MainActor.run {
                            user.arch = arch
                        }
                    }

                    if let loginTime = message.date(forField: "wired.user.login_time") {
                        await MainActor.run {
                            user.loginTime = loginTime
                        }
                    }

                    if let idleTime = message.date(forField: "wired.user.idle_time") {
                        await MainActor.run {
                            user.idleTime = idleTime
                        }
                    }
                }
            }
        }
    }

    @MainActor
    private func parseActiveTransfer(from message: P7Message) -> UserActiveTransfer? {
        guard let rawType = message.enumeration(forField: "wired.transfer.type")
                ?? message.uint32(forField: "wired.transfer.type"),
              let type = UserActiveTransferType(rawValue: rawType),
              let path = message.string(forField: "wired.file.path")
        else {
            return nil
        }

        return UserActiveTransfer(
            type: type,
            path: path,
            dataSize: message.uint64(forField: "wired.transfer.data_size") ?? 0,
            rsrcSize: message.uint64(forField: "wired.transfer.rsrc_size") ?? 0,
            transferred: message.uint64(forField: "wired.transfer.transferred") ?? 0,
            speed: message.uint32(forField: "wired.transfer.speed") ?? 0,
            queuePosition: Int(message.uint32(forField: "wired.transfer.queue_position") ?? 0)
        )
    }

    // MARK: -

    @MainActor
    func triggerTransferStartedEvent(for transfer: Transfer) {
        let name = transfer.name
        let associatedRuntime: ConnectionRuntime?
        if let connectionID = transfer.connectionID {
            associatedRuntime = runtime(for: connectionID)
        } else {
            associatedRuntime = nil
        }
        triggerEvent(
            .transferStarted,
            runtime: associatedRuntime,
            subtitle: name,
            body: "Transfer started.",
            chatText: "Transfer started: \(name)"
        )
    }

    @MainActor
    func triggerTransferFinishedEvent(for transfer: Transfer) {
        let name = transfer.name
        let associatedRuntime: ConnectionRuntime?
        if let connectionID = transfer.connectionID {
            associatedRuntime = runtime(for: connectionID)
        } else {
            associatedRuntime = nil
        }
        triggerEvent(
            .transferFinished,
            runtime: associatedRuntime,
            subtitle: name,
            body: "Transfer finished.",
            chatText: "Transfer finished: \(name)"
        )
    }

    @MainActor
    private func triggerEvent(
        _ tag: WiredEventTag,
        runtime: ConnectionRuntime?,
        chat: Chat? = nil,
        subtitle: String? = nil,
        body: String? = nil,
        chatText: String? = nil,
        quoting: User? = nil
    ) {
        triggerEvents([ToldEvent(tag: tag, subtitle: subtitle ?? runtimeDisplayName(runtime), body: body ?? tag.title, chatText: chatText)],
                      runtime: runtime, chat: chat, quoting: quoting)
    }

    /// One way of telling something: the same message may be a mention, hold a coloured word, and be a message.
    struct ToldEvent {
        let tag: WiredEventTag
        var title: String?
        var subtitle: String
        var body: String
        var chatText: String?
        var target: NotificationTarget?
        var showsInFront = false
    }

    /// What is to be done for one thing that happened: each way of telling it once, as the first event that wants it says.
    struct Telling {
        var sound: String?
        var bounces = false
        var notification: ToldEvent?
        var lines: [String] = []

        init(_ events: [ToldEvent], configuration: (WiredEventTag) -> WiredEventConfiguration) {
            for event in events {
                let config = configuration(event.tag)
                if config.playSound, sound == nil { sound = config.sound ?? WiredEventsStore.defaultSoundName }
                if config.bounceInDock { bounces = true }
                if config.notificationCenter, notification == nil { notification = event }
                if config.postInChat, let line = event.chatText { lines.append(line) }
            }
        }
    }

    @MainActor
    private func triggerEvents(_ events: [ToldEvent], runtime: ConnectionRuntime?, chat: Chat? = nil, quoting: User? = nil) {
        let telling = Telling(events) { WiredEventsStore.configuration(for: $0) }
        if let tells { return tells(telling) }
        if let sound = telling.sound { playConfiguredSound(name: sound, volume: WiredEventsStore.loadVolume()) }
#if os(macOS)
        if telling.bounces { NSApp.requestUserAttention(.informationalRequest) }
#endif
        // The sound chosen for the event takes the place of that of the notification.
        if let event = telling.notification { sendNotification(event, isSilent: telling.sound != nil) }
        // An alert for each event (`showAlert`) was never written; the stored value is kept.
        if let runtime { for line in telling.lines { postEventInChat(text: line, chat: chat, runtime: runtime, quoting: quoting) } }
    }

    /// A message of somebody else has come in a chat.
    @MainActor
    private func tell(of event: ChatEvent, in chat: Chat, runtime: ConnectionRuntime, chatText: String) {
        // On screen in the window in front: the user sees it.
        let isAway = shouldIncrementUnreadForChatMessage(in: runtime, chatID: chat.id)
        if isAway {
            chat.addUnread(event)
            updateNotificationsBadge()
        }
        if event.mentionedNick != nil { chat.addMentionToSee(event) }
        guard !event.isHidden else { return }

        let target = NotificationTarget(connectionID: runtime.id, chatID: chat.id, messageID: event.id)
        let nick = event.user.nick
        // What it shares is told by its title.
        let shown = event.text.withSharedItemsByTitle
        var events: [ToldEvent] = []
        if event.mentionedNick != nil, isAway {
            events.append(ToldEvent(tag: .mentioned, title: String(format: String(localized: "%@ mentioned you"), nick),
                                    subtitle: "\(chat.name) · \(runtimeDisplayName(runtime))", body: shown,
                                    chatText: chat.id == 1 ? nil : String(format: String(localized: "%1$@ mentioned you in “%2$@”: %3$@"), nick, chat.name, shown),
                                    target: target, showsInFront: true))
        }
        if ChatHighlightRule.stored().first(matching: event.text) != nil {
            events.append(ToldEvent(tag: .highlightedChatReceived, subtitle: nick, body: shown, target: target))
        }
        events.append(ToldEvent(tag: .chatReceived, subtitle: nick, body: shown, chatText: chatText, target: target))
        triggerEvents(events, runtime: runtime, quoting: event.user)
    }

    /// Something of somebody else has come on the boards, and its thread is not on screen.
    @MainActor
    private func tellOfPost(in thread: BoardThread, by nick: String, from server: String? = nil, text: String,
                            postUUID: String? = nil, chatText: String, runtime: ConnectionRuntime) {
        let target = NotificationTarget(connectionID: runtime.id, boardPath: thread.boardPath, threadUUID: thread.uuid, postUUID: postUUID)
        var events: [ToldEvent] = []
        let isHidden = thread.isHidden || runtime.isHidden(nick: nick, origin: server)
        // A name written on another server is that of somebody there.
        if server == nil, runtime.nickNamed(in: text.withoutQuotedLines, by: nick, among: runtime.chat(withID: 1)?.users ?? []) != nil {
            runtime.markMention(in: thread, by: nick)
            // The text of a new thread begins with its subject, which the notification already shows.
            let isNewThread = text.hasPrefix(thread.subject + "\n") && text.count > thread.subject.count + 1
            let body = isNewThread ? String(text.dropFirst(thread.subject.count + 1)) : text
            events.append(ToldEvent(tag: .mentionedOnBoard, title: String(format: String(localized: "%@ mentioned you"), nick),
                                    subtitle: "\(thread.subject) · \(runtimeDisplayName(runtime))", body: body.withoutQuotedLines.trimmingCharacters(in: .whitespacesAndNewlines),
                                    chatText: String(format: String(localized: "%1$@ mentioned you on the boards, in “%2$@”."), nick, thread.subject),
                                    target: target, showsInFront: true))
        }
        guard !isHidden else { return }
        events.append(ToldEvent(tag: .boardPostAdded, subtitle: LinkedAuthor.name(nick, from: server),
                                body: "\(thread.subject) (\(runtime.displayPath(thread.boardPath)))", chatText: chatText, target: target))
        let writer = User(id: 0, nick: nick, icon: Data(), idle: false)
        writer.origin = server
        triggerEvents(events, runtime: runtime, quoting: writer)
    }

    @MainActor
    private func postEventInChat(text: String, chat: Chat?, runtime: ConnectionRuntime, quoting: User? = nil) {
        guard let chat = chat ?? runtime.chat(withID: 1) else { return }
        let user = User(id: 0, nick: "Events", icon: Data(), idle: false)
        let event = ChatEvent(chat: chat, user: user, type: .event, text: text)
        event.quotedUser = quoting
        appendChatMessage(event, to: chat)
    }

    @MainActor
    private func appendChatMessage(_ message: ChatEvent, to chat: Chat, runtime: ConnectionRuntime? = nil) {
        chat.messages.append(message)
        if let runtime,
           message.type == .say || message.type == .me,
           UserDefaults.standard.bool(forKey: "ArchiveChatHistory") {
            runtime.archiveChatMessage(message, chatID: chat.id, chatName: chat.name)
        }
    }

    @MainActor
    private func handleModerationBroadcast(_ message: P7Message, kind: String, in runtime: ConnectionRuntime) {
        guard let chatID = message.uint32(forField: "wired.chat.id"),
              let targetUserID = message.uint32(forField: "wired.user.disconnected_id"),
              let chat = runtime.chat(withID: chatID) else {
            return
        }

        runtime.clearIncomingChatTyping(chatID: chatID, userID: targetUserID)
        let currentNick = runtime.currentNick
        let removedUser = removeUser(withID: targetUserID, from: chat)
        runtime.forgetIfGone(userID: targetUserID)
        let displayName: String
        let eventUser: User

        if let removedUser {
            displayName = removedUser.nick
            eventUser = User(
                id: removedUser.id,
                nick: removedUser.nick,
                status: removedUser.status,
                icon: removedUser.icon,
                idle: removedUser.idle
            )
            eventUser.color = removedUser.color
        } else {
            displayName = targetUserID == runtime.userID ? (currentNick ?? "You") : "User \(targetUserID)"
            eventUser = User(id: targetUserID, nick: displayName, icon: Data(), idle: false)
        }

        let reason = (message.string(forField: "wired.user.disconnect_message") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isMe = targetUserID == runtime.userID
        let prefix: String
        switch kind {
        case "kicked":
            prefix = isMe ? NSLocalizedString("You were kicked", comment: "")
                : String(format: NSLocalizedString("%@ was kicked", comment: ""), displayName)
        case "banned":
            prefix = isMe ? NSLocalizedString("You were banned", comment: "")
                : String(format: NSLocalizedString("%@ was banned", comment: ""), displayName)
        default:
            prefix = isMe ? NSLocalizedString("You were disconnected", comment: "")
                : String(format: NSLocalizedString("%@ was disconnected", comment: ""), displayName)
        }
        let text = reason.isEmpty ? "\(prefix)." : "\(prefix): \(reason)"

        appendChatMessage(
            ChatEvent(chat: chat, user: eventUser, type: .event, text: text),
            to: chat
        )

        runtime.refreshPrivateChatName(chat)

        if targetUserID == runtime.userID {
            let title: String
            switch kind {
            case "kicked":
                title = NSLocalizedString("Kicked", comment: "")
            case "banned":
                title = NSLocalizedString("Banned", comment: "")
            default:
                title = NSLocalizedString("Disconnected", comment: "")
            }

            runtime.moderationNotice = ModerationNotice(title: title, message: text)
            chat.joined = false
            chat.users.removeAll()

            if !chat.isPrivate, runtime.selectedChatID == chat.id {
                runtime.selectedChatID = 1
            }
        }
    }

    @MainActor
    private func removeUser(withID userID: UInt32, from chat: Chat) -> User? {
        guard let index = chat.users.firstIndex(where: { $0.id == userID }) else {
            return nil
        }

        let user = chat.users.remove(at: index)
        return user
    }

    private func playConfiguredSound(name: String?, volume: Float) {
#if os(macOS)
        let soundName = name ?? WiredEventsStore.defaultSoundName
        guard let sound = NSSound(named: NSSound.Name(soundName)) else { return }
        sound.volume = volume
        sound.play()
#endif
    }

    private func sendNotification(_ event: ToldEvent, isSilent: Bool) {
        let content = UNMutableNotificationContent()
        content.title = event.title ?? NSLocalizedString(event.tag.title, comment: "")
        content.subtitle = event.subtitle
        content.body = event.body
        content.sound = isSilent ? nil : .default
        content.userInfo = event.target?.userInfo ?? [:]
#if os(macOS)
        if event.showsInFront { content.userInfo[NotificationRouter.showsInFrontKey] = true }
#endif
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func runtimeDisplayName(_ runtime: ConnectionRuntime?) -> String {
        guard let runtime else { return "Server" }
        return withStateLock {
            configurationsByID[runtime.id]?.name ?? "Server"
        }
    }

    /// Asks for the badges to be brought up to date. Callers fire this for every message
    /// received; under a busy chat that was a full recount, a redraw of the window and a
    /// call to the system per message. Requests are grouped: one refresh shortly after the
    /// first, and nothing is touched when no count has changed.
    @MainActor public func updateNotificationsBadge() {
        guard !badgeRefreshScheduled else { return }
        badgeRefreshScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            self.badgeRefreshScheduled = false
            self.applyNotificationsBadge()
        }
    }

    @MainActor private func applyNotificationsBadge() {
        let counts = runtimeStores.map { $0.totalUnreadNotifications }
        guard counts != lastBadgeCounts else { return }
        lastBadgeCounts = counts
        let count = counts.reduce(0, +)
        notificationsRevision &+= 1

        UNUserNotificationCenter.current().setBadgeCount(count)

        #if os(macOS)
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        #endif
    }
}

// MARK: - IncomingLink

/// What a `wired://` link opened from outside the app would do on its own.
///
/// Such a link can come from any web page or document. One that names a login connects at once,
/// and one that names a path starts a download: neither happens without the user agreeing.
struct IncomingLink: Equatable {
    let host: String
    let login: String
    let path: String?

    /// nil when the link only opens the connection window, which asks nothing of the user.
    init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "wired" || scheme == "wired3",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }

        var host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !host.isEmpty, let port = components.port { host += ":\(port)" }
        let queryLogin = components.queryItems?.first { ["login", "user"].contains($0.name.lowercased()) }?.value
        let login = (components.user ?? queryLogin ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = (components.percentEncodedPath.removingPercentEncoding ?? components.path)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let path = rawPath.isEmpty || rawPath == "/" ? nil : (rawPath.hasPrefix("/") ? rawPath : "/" + rawPath)

        let connects = !host.isEmpty && !login.isEmpty
        let downloads = path != nil && (host.isEmpty || connects)
        guard connects || downloads else { return nil }

        self.host = host
        self.login = login
        self.path = downloads ? path : nil
    }

    /// The question put to the user, in plain words.
    var question: String {
        switch (host.isEmpty, path) {
        case (true, let path?):
            return String(format: String(localized: "A link asks to download “%@” from the connected server."), path)
        case (false, let path?):
            return String(format: String(localized: "A link asks to connect to %@ as “%@” and to download “%@”."), host, login, path)
        default:
            return String(format: String(localized: "A link asks to connect to %@ as “%@”."), host, login)
        }
    }

    /// Asks the user; a link that does nothing on its own is accepted without a question.
    @MainActor
    static func userAccepts(_ url: URL) -> Bool {
        guard let link = IncomingLink(url) else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Open this Wired link?")
        alert.informativeText = link.question + "\n\n"
            + String(localized: "Only continue if you trust where this link comes from.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Continue"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
