//
//  ChatsView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 19/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI
import SwiftData
import KeychainSwift
import WiredSwift

enum MainTab: Hashable {
    case chats, messages, boards, files, settings, infos
}

struct TabsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ConnectionController.self) private var connectionController
    @EnvironmentObject private var transfers: TransferManager
    @ObservedObject var filesViewModel: FilesViewModel
    /// The section the window shows for this server.
    var selectedTab: MainTab = .chats
    /// What this window has selected on this server; nil where the connection holds it (iOS).
    var selections: WindowSelections?
    var isFrontWindow: () -> Bool = { true }
    /// Changes each time the window comes forward.
    var frontToken = 0

    let connectionID: UUID
    let connectionName: String
    let bookmark: Bookmark?

    @State private var askDisconnect = false

    private var isBookmarked: Bool {
        bookmark != nil
    }

    private var connectionTitle: String {
        guard let runtime = connectionController.runtime(for: connectionID) else {
            return connectionName
        }

        if runtime.status == .disconnected {
            return "⚠︎ \(connectionName)"
        }

        return connectionName
    }

    var body: some View {
#if os(macOS)
        VStack {
            if let runtime = connectionController.runtime(for: connectionID) {
                @Bindable var runtime = runtime

                VStack {
                    if runtime.status == .connected {
                        if runtime.joined {
                            switch selectedTab {
                            case .chats:
                                ChatsView()
                                    .environment(connectionController)
                                    .environment(runtime)
                            case .messages:
                                MessagesView()
                                    .environment(runtime)
                            case .boards:
                                BoardsView()
                                    .environment(runtime)
                            case .files:
                                FilesView(connectionID: connectionID, filesViewModel: filesViewModel)
                                    .environment(connectionController)
                                    .environmentObject(transfers)
                                    .environment(runtime)
                            case .settings:
                                ServerSettingsView(connectionID: connectionID)
                                    .environment(connectionController)
                                    .environment(runtime)
                            case .infos:
                                ServerInfoView()
                                    .environment(connectionController)
                                    .environment(runtime)
                            }
                        } else {
#if os(macOS)
                            ServerStandbyView(
                                name: connectionName, address: bookmark?.hostname,
                                banner: BannerCache.banner(for: connectionID), state: .connecting
                            )
#else
                            ProgressView()
                            Text("Connecting…")
                                .font(.caption)
                                .foregroundColor(.gray)
                                .padding(.top, 5)
#endif
                        }
                    } else if runtime.status == .connecting {
#if os(macOS)
                        ServerStandbyView(
                            name: connectionName, address: bookmark?.hostname,
                            banner: BannerCache.banner(for: connectionID), state: .connecting
                        )
#else
                        Image(systemName: "cable.connector.slash")
                            .font(.system(size: 72))
                            .foregroundColor(.gray)
                            .padding(10)

                        ProgressView()
                            .padding(.top, 4)

                        Text("Connecting…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 5)
                            .padding(.bottom, 5)
                            .foregroundColor(.gray)
#endif
                    } else {
#if os(macOS)
                        ServerStandbyView(
                            name: connectionName, address: bookmark?.hostname,
                            banner: BannerCache.banner(for: connectionID),
                            state: runtime.isAutoReconnectScheduled
                                ? .waitingToReconnect(at: runtime.autoReconnectNextAttemptAt, attempt: runtime.autoReconnectAttempt)
                                : .disconnected,
                            connect: connect,
                            edit: editConnection
                        )
#else
                        Image(systemName: "cable.connector.slash")
                            .font(.system(size: 72))
                            .foregroundColor(.gray)
                            .padding(10)

                        Text("Disconnected")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 5)
                            .padding(.bottom, 5)
                            .foregroundColor(.gray)

                        Button("Connect") {
                            connect()
                        }

                        if runtime.isAutoReconnectScheduled {
                            ProgressView()
                                .padding(.top, 6)
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                Text(autoReconnectLabel(for: runtime, now: timeline.date))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(.top, 6)
                            }
                        }
#endif
                    }
                }
#if os(macOS)
                .windowSelections(selections, runtime: runtime, isFrontWindow: isFrontWindow, frontToken: frontToken)
#endif
                .reportSheet(for: runtime)
                .errorAlert(
                    error: $runtime.lastError,
                    source: "Connection",
                    serverName: connectionName,
                    connectionID: runtime.id
                )
                .alert(item: $runtime.moderationNotice) { notice in
                    Alert(
                        title: Text(notice.title),
                        message: Text(notice.message),
                        dismissButton: .default(Text("OK"))
                    )
                }
                .sheet(item: $runtime.chatAboutItem) { item in
                    ChatAboutSheet(item: item)
                        .environment(runtime)
                        .environmentObject(transfers)
                }
                .task(id: "\(runtime.status)-\(runtime.joined)-\(connectionID.uuidString)") {
                    guard runtime.status == .connected, runtime.joined else { return }
                    filesViewModel.configure(
                        fileService: FileService(),
                        runtime: runtime
                    )

                    if filesViewModel.columns.isEmpty {
                        await filesViewModel.loadRoot()
                    } else {
                        await filesViewModel.reloadAll()
                    }
                }
            } else {
#if os(macOS)
                ServerStandbyView(
                    name: connectionName, address: bookmark?.hostname,
                    banner: BannerCache.banner(for: connectionID), state: .disconnected, connect: connect,
                    edit: editConnection
                )
#else
                Image(systemName: "cable.connector.slash")
                    .font(.system(size: 72))
                    .foregroundColor(.gray)
                    .padding(10)

                Text("Disconnected")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 5)
                    .padding(.bottom, 5)
                    .foregroundColor(.gray)

                Button("Connect") {
                    connect()
                }
#endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(connectionTitle)
        .iPadInlineNavigationTitle()
        .toolbarTitleDisplayMode(.inline)
#elseif os(iOS)
        VStack {
            if let runtime = connectionController.runtime(for: connectionID) {
                @Bindable var runtime = runtime

                TabView {
                    Tab("Chat", systemImage: "text.bubble.fill") {
                        ChatsView()
                            .environment(connectionController)
                            .environment(runtime)
                            .navigationTitle(connectionName)
                            .iPadInlineNavigationTitle()
                    }

                    Tab("Messages", systemImage: "ellipsis.message.fill") {
                        MessagesView()
                            .environment(runtime)
                            .iPadInlineNavigationTitle()
                    }

                    Tab("Boards", systemImage: "newspaper.fill") {
                        BoardsView()
                            .environment(runtime)
                            .iPadInlineNavigationTitle()
                    }

                    Tab("Files", systemImage: "folder.fill") {
                        FilesView(connectionID: connectionID, filesViewModel: filesViewModel)
                            .environment(connectionController)
                            .environmentObject(transfers)
                            .environment(runtime)
                            .iPadInlineNavigationTitle()
                    }

                    Tab("Settings", systemImage: "gearshape.fill") {
                        ServerSettingsView(connectionID: connectionID)
                            .environment(connectionController)
                            .environment(runtime)
                            .iPadInlineNavigationTitle()
                    }

                    Tab("Info", systemImage: "info.circle.fill") {
                        ServerInfoView()
                            .environment(connectionController)
                            .environment(runtime)
                            .navigationTitle(connectionName)
                            .iPadInlineNavigationTitle()
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .navigationTitle("")
                .iPadInlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        if let serverInfo = runtime.serverInfo {
                            Image(data: serverInfo.serverBanner)
                        }
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if !isBookmarked {
                            Button {
                                bookmarkCurrentConnection()
                            } label: {
                                Image(systemName: "bookmark")
                            }
                        }

                        if runtime.status == .connected {
                            Button {
                                askDisconnect = true
                            } label: {
                                VStack {
                                    Image(systemName: "rectangle.portrait.and.arrow.right")
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.red)
                            .disabled(runtime.status == .connecting)
                            .modifier(
                                DisconnectAlert(askDisconnect: $askDisconnect, onConfirm: {
                                    connectionController.disconnect(connectionID: connectionID, runtime: runtime)
                                })
                            )
                        }
                    }
                }
                .reportSheet(for: runtime)
                .errorAlert(
                    error: $runtime.lastError,
                    source: "Connection",
                    serverName: connectionName,
                    connectionID: runtime.id
                )
                .alert(item: $runtime.moderationNotice) { notice in
                    Alert(
                        title: Text(notice.title),
                        message: Text(notice.message),
                        dismissButton: .default(Text("OK"))
                    )
                }
            } else {
                ContentUnavailableView("Connection unavailable", systemImage: "exclamationmark.triangle")
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
#endif
    }

    /// Only for a connection that is not a favorite: a favorite is edited from the rail.
    private var editConnection: (() -> Void)? {
        guard bookmark == nil, connectionController.canEditTemporaryConnection(connectionID) else { return nil }
        return { connectionController.presentEditTemporaryConnection(connectionID) }
    }

    private func connect() {
        if let bookmark {
            connectionController.connect(bookmark)
            return
        }

        if let configuration = connectionController.configuration(for: connectionID) {
            connectionController.connect(configuration)
        }
    }

    private func autoReconnectLabel(for runtime: ConnectionRuntime, now: Date) -> String {
        let fallback = max(0, Int(runtime.autoReconnectInterval.rounded()))
        let remaining = max(
            0,
            Int((runtime.autoReconnectNextAttemptAt?.timeIntervalSince(now) ?? TimeInterval(fallback)).rounded(.up))
        )

        if remaining > 0 {
            return "Auto-reconnect in \(remaining)s (attempt \(runtime.autoReconnectAttempt))"
        }

        return "Auto-reconnecting..."
    }

#if os(iOS)
    private func bookmarkCurrentConnection() {
        print("bookmarkCurrentConnection")

        guard bookmark == nil else { return }
        guard let configuration = connectionController.configuration(for: connectionID) else { return }

        let newBookmark = Bookmark(
            id: configuration.id,
            name: configuration.name,
            hostname: configuration.hostname,
            login: configuration.login
        )
        newBookmark.cipherRawValue = configuration.cipher.rawValue
        newBookmark.compressionRawValue = configuration.compression.rawValue
        newBookmark.checksumRawValue = configuration.checksum.rawValue

        if let runtime = connectionController.runtime(for: configuration.id) {
            print("runtime \(runtime)")
            if let serverName = runtime.serverInfo?.serverName {
                print("serverName \(serverName)")
                newBookmark.name = serverName
            }
        }

        modelContext.insert(newBookmark)
        try? modelContext.save()

        if let password = configuration.password, !password.isEmpty {
            KeychainSwift().set(password, forKey: "\(configuration.login)@\(configuration.hostname)")
        }

        connectionController.markConnectionAsBookmarked(configuration.id)
    }
#endif
}

private extension View {
    @ViewBuilder
    func iPadInlineNavigationTitle() -> some View {
#if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            self.navigationBarTitleDisplayMode(.inline)
        } else {
            self
        }
#else
        self
#endif
    }
}

struct DisconnectAlert: ViewModifier {
    @Binding var askDisconnect: Bool

    let onConfirm: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("Disconnect", isPresented: $askDisconnect) {
                Button("OK", role: .destructive) {
                    onConfirm()
                }

                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Are you sure you want to disconnect from this server?")
            }
    }
}

/// Keeps the file browser of each server for the life of a window.
@MainActor
final class FilesViewModelStore {
    private var models: [UUID: FilesViewModel] = [:]

    func model(for connectionID: UUID) -> FilesViewModel {
        if let model = models[connectionID] { return model }
        let model = FilesViewModel.empty()
        models[connectionID] = model
        return model
    }
}


/// What one window has selected on one server. Two windows on the same server each
/// keep their own; the window in front is the one the connection counts as seen.
@MainActor
@Observable
final class WindowSelections {
    var chatID: UInt32?
    var conversationID: UUID?

    init(runtime: ConnectionRuntime?) {
        chatID = runtime?.selectedChatID ?? 1
        conversationID = runtime?.selectedMessageConversationID
    }
}

/// Reads and writes a selection where it lives: in the window when there is one to
/// ask (macOS), else in the connection itself.
@MainActor
struct SelectionScope {
    let runtime: ConnectionRuntime
    let window: WindowSelections?

    var chatID: UInt32? {
        get { window != nil ? window!.chatID : runtime.selectedChatID }
        nonmutating set {
            if let window { window.chatID = newValue } else { runtime.selectedChatID = newValue }
        }
    }

    var conversationID: UUID? {
        get { window != nil ? window!.conversationID : runtime.selectedMessageConversationID }
        nonmutating set {
            if let window { window.conversationID = newValue } else { runtime.selectedMessageConversationID = newValue }
        }
    }

    var chatIDBinding: Binding<UInt32?> {
        Binding(get: { chatID }, set: { chatID = $0 })
    }
}

#if os(macOS)
/// Keeps a window's selections and the connection's in step: the window in front
/// writes its own to the connection; a selection asked for from elsewhere (a
/// notification, an invitation, a new private message) goes to the window in front.
private struct WindowSelectionsSync: ViewModifier {
    @Environment(ConnectionController.self) private var connectionController
    let runtime: ConnectionRuntime
    let selections: WindowSelections
    let isFrontWindow: () -> Bool
    let frontToken: Int

    private func publish() {
        guard isFrontWindow() else { return }
        if runtime.selectedChatID != selections.chatID { runtime.selectedChatID = selections.chatID }
        if runtime.selectedMessageConversationID != selections.conversationID {
            runtime.selectedMessageConversationID = selections.conversationID
        }
    }

    private var adopts: Bool {
        isFrontWindow() || !connectionController.isShownInForegroundWindow(runtime.id)
    }

    func body(content: Content) -> some View {
        content
            .environment(selections)
            .onAppear { publish() }
            .onChange(of: frontToken) { _, _ in publish() }
            .onChange(of: selections.chatID) { _, _ in publish() }
            .onChange(of: selections.conversationID) { _, _ in publish() }
            // What the connection holds now, never the value the change came with: when both sides
            // change at once, publish() has just replaced it. Taking the old one made the two hand
            // each other their previous value for ever, and the application stopped answering.
            .onChange(of: runtime.selectedChatID) { _, _ in
                guard runtime.selectedChatID != selections.chatID, adopts else { return }
                selections.chatID = runtime.selectedChatID
            }
            .onChange(of: runtime.selectedMessageConversationID) { _, _ in
                guard runtime.selectedMessageConversationID != selections.conversationID, adopts else { return }
                selections.conversationID = runtime.selectedMessageConversationID
            }
    }
}

extension View {
    @ViewBuilder
    func windowSelections(
        _ selections: WindowSelections?,
        runtime: ConnectionRuntime,
        isFrontWindow: @escaping () -> Bool,
        frontToken: Int
    ) -> some View {
        if let selections {
            modifier(WindowSelectionsSync(
                runtime: runtime, selections: selections,
                isFrontWindow: isFrontWindow, frontToken: frontToken
            ))
        } else {
            self
        }
    }
}
#endif

/// The selections of one window, by server. A class so that asking for one while
/// drawing changes no view state.
@MainActor
final class WindowSelectionsStore {
    private var byConnection: [UUID: WindowSelections] = [:]

    func selections(for id: UUID, runtime: ConnectionRuntime?) -> WindowSelections {
        if let existing = byConnection[id] { return existing }
        let created = WindowSelections(runtime: runtime)
        byConnection[id] = created
        return created
    }

    func forget(_ id: UUID) {
        byConnection[id] = nil
    }
}
