//
//  ContentView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 18/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI
import SwiftData
import KeychainSwift
import WiredSwift
#if os(macOS)
import AppKit
#endif

struct MainView: View {
    private enum SidebarSelection: Hashable {
        case connection(UUID)
        case trackerBookmark(UUID)
        case trackerCategory(UUID, String)
        case trackerServer(UUID, String)
        case trackerStatus(UUID, String)
    }

    private struct TrackerSidebarNode: Identifiable, Hashable {
        enum Kind: Hashable {
            case bookmark(TrackerBookmark)
            case category(bookmarkID: UUID, category: TrackerCategoryNode)
            case server(bookmarkID: UUID, server: TrackerServerNode)
            case status(bookmarkID: UUID, message: String)
        }

        let id: String
        let selection: SidebarSelection
        let kind: Kind
        let children: [TrackerSidebarNode]?
    }

    private struct TrackerServerInfoPresentation: Identifiable {
        let bookmarkID: UUID
        let server: TrackerServerNode

        var id: String { "\(bookmarkID)|\(server.id)" }
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query private var bookmarks: [Bookmark]
    @Query private var trackerBookmarks: [TrackerBookmark]
    @Environment(ConnectionController.self) private var connectionController
    @Environment(TrackerBrowserController.self) private var trackerBrowser
    @EnvironmentObject private var transfers: TransferManager

    @State private var windowConnectionID: UUID?
    @State private var listSelection: SidebarSelection?
    @State private var editedBookmark: Bookmark?
    @State private var editedTrackerBookmark: TrackerBookmark?
    @State private var showingNewTrackerSheet: Bool = false

    @State private var showDeleteBookmarkConfirmation: Bool = false
    @State private var bookmarkToDelete: Bookmark?
    @State private var showDeleteTrackerConfirmation: Bool = false
    @State private var identityToForget: ServerIdentityTarget?
    @State private var trackerBookmarkToDelete: TrackerBookmark?
    @State private var inspectedTrackerServer: TrackerServerInfoPresentation?
    @AppStorage("transfersHeight") private var transfersHeight: Double = 0
    @State private var lastTransfersHeight: CGFloat = 200
    @State private var isTransfersVisible = false
    @State private var windowNumber: Int?
    @State private var filesViewModels = FilesViewModelStore()
#if os(macOS)
    @AppStorage("RailSectionColumnVisible") private var isSectionColumnVisible = true
    @State private var isWindowNarrow = false
    /// The section this window shows for each server. Other windows may show another one.
    @State private var sectionByConnection: [UUID: MainTab] = [:]
    @State private var showingTrackers = false
    @State private var showingCollapsedSections = false
    @State private var draggedRailID: UUID?
    @State private var railDragStartIndex = 0
    @State private var showingTransfers = false
    @State private var hoveredLens: UUID?
    @Namespace private var railNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectionStore = WindowSelectionsStore()
    @State private var frontToken = 0
    @State private var disconnectRequestID: UUID?
    @AppStorage("RailOrder") private var railOrder: String = ""
#endif
#if os(iOS)
    @State private var iPadSplitVisibility: NavigationSplitViewVisibility = .doubleColumn

    private var splitColumnVisibility: Binding<NavigationSplitViewVisibility> {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return $iPadSplitVisibility
        }
        return .constant(.automatic)
    }
#endif

    private var activeTransfersCount: Int {
        transfers.transfers.filter { !$0.isStopped() }.count
    }

    private var windowBookmark: Bookmark? {
        guard let id = windowConnectionID else { return nil }
        return bookmarks.first(where: { $0.id == id })
    }

    private var windowTemporaryConnection: TemporaryConnection? {
        guard let id = windowConnectionID else { return nil }
        return connectionController.temporaryConnection(for: id)
    }

    private var windowConnectionName: String? {
        windowBookmark?.name ?? windowTemporaryConnection?.name
    }

    private var windowRuntime: ConnectionRuntime? {
        guard let id = windowConnectionID else { return nil }
        return connectionController.runtime(for: id)
    }

    private var defaultAppTitle: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ??
        "Wired"
    }

    private var tabTitle: String {
        let baseTitle = windowConnectionName ?? defaultAppTitle

        guard let runtime = windowRuntime else { return baseTitle }
        let hasConnectionIssue =
            runtime.status == .disconnected &&
            (runtime.lastError != nil || runtime.isAutoReconnectScheduled)

        return hasConnectionIssue ? "⚠︎ \(baseTitle)" : baseTitle
    }

    private var newConnectionSheetBinding: Binding<NewConnectionDraft?> {
        Binding(
            get: {
                guard !connectionController.suppressPresentedNewConnectionSheet else { return nil }
                guard let draft = connectionController.presentedNewConnection else { return nil }
#if os(macOS)
                if let presenterWindowNumber = connectionController.presentedNewConnectionWindowNumber {
                    guard presenterWindowNumber == windowNumber else { return nil }
                } else {
                    guard isFrontWindow else { return nil }
                }
#endif
                return draft
            },
            set: { newValue in
                connectionController.presentedNewConnection = newValue
                if newValue == nil {
#if os(macOS)
                    connectionController.presentedNewConnectionWindowNumber = nil
#endif
                }
            }
        )
    }

    private var changePasswordSheetBinding: Binding<Bool> {
        Binding(
            get: {
                guard connectionController.presentChangePassword != nil else { return false }
                #if os(macOS)
                if let presenterWindowNumber = connectionController.presentChangePasswordWindowNumber {
                    guard presenterWindowNumber == windowNumber else { return false }
                } else {
                    // Asked for by the server: a window takes it first (see claimPasswordChangeIfNeeded).
                    return false
                }
                #endif
                return true
            },
            set: { if !$0 {
                connectionController.presentChangePassword = nil
                connectionController.presentChangePasswordWindowNumber = nil
                connectionController.presentChangePasswordIsMandatory = false
            }}
        )
    }

    private var listSelectionBinding: Binding<UUID?> {
        Binding(
            get: {
                guard case let .connection(id) = listSelection else { return nil }
                return id
            },
            set: { newValue in
                listSelection = newValue.map(SidebarSelection.connection)
            }
        )
    }

    private var sidebarSelectionBinding: Binding<SidebarSelection?> {
        Binding(
            get: { listSelection },
            set: { newValue in
                listSelection = newValue
                guard let newValue else { return }
                guard case let .connection(connectionID) = newValue else { return }

                selectConnection(connectionID)
            }
        )
    }

    var body: some View {
        @Bindable var connectionController = connectionController

        rootContent
            #if os(macOS)
            .environment(\.mainWindowNumber, windowNumber)
            .navigationTitle(tabTitle)
            .background(
                MainWindowObserver(
                    selectedConnectionID: windowConnectionID,
                    connectionController: connectionController,
                    onWindowBecameKey: {
                        if windowConnectionID != nil {
                            listSelection = windowConnectionID.map(SidebarSelection.connection)
                            connectionController.activeConnectionID = windowConnectionID
                        } else {
                            restoreWindowConnectionIfNeeded()
                        }
                        publishWindowSection()
                        consumePendingSelectionIfNeeded()
                        claimPasswordChangeIfNeeded()
                        frontToken += 1
                    },
                    onWindowChanged: { window in
                        windowNumber = window.windowNumber
                    }
                )
                .frame(width: 0, height: 0)
            )
            #endif
            .sheet(isPresented: changePasswordSheetBinding) {
                if let connectionID = connectionController.presentChangePassword {
                    ChangePasswordView(
                        connectionID: connectionID,
                        isMandatory: connectionController.presentChangePasswordIsMandatory
                    )
                    .environment(connectionController)
                }
            }
            .sheet(item: newConnectionSheetBinding) { draft in
                NewConnectionFormView(draft: draft) { id in
                    connectionController.suppressPresentedNewConnectionSheet = true
                    // The new connection shows in the window that asked for it.
                    selectConnection(id)
                    if connectionController.requestedSelectionID == id {
                        connectionController.requestedSelectionID = nil
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        connectionController.suppressPresentedNewConnectionSheet = false
                    }
                }
            }
            .onAppear {
                performInitialLaunchFlowIfNeeded()
                consumePendingSelectionIfNeeded(isNewWindow: true)
                restoreWindowConnectionIfNeeded()
                listSelection = windowConnectionID.map(SidebarSelection.connection)
                connectionController.activeConnectionID = windowConnectionID
            }
#if os(iOS)
            .onChange(of: activeTransfersCount) { oldValue, newValue in
                guard newValue > oldValue else { return }
                guard !isTransfersVisible else { return }

                withAnimation(.smooth) {
                    isTransfersVisible = true
                    transfersHeight = max(lastTransfersHeight, 200)
                }
            }
#endif
            .onChange(of: connectionController.requestedSelectionID) { _, newValue in
                _ = newValue
                consumePendingSelectionIfNeeded()
                restoreWindowConnectionIfNeeded()
            }
            .onChange(of: windowConnectionID) { _, newValue in
                connectionController.activeConnectionID = newValue
#if os(macOS)
                publishWindowSection()
#endif
            }
#if os(macOS)
            .onChange(of: shownSection, initial: true) { oldValue, newValue in
                guard let newValue else { return }
                // A server this window starts to show: from now on the window keeps its own section.
                guard oldValue?.connectionID == newValue.connectionID else {
                    if sectionByConnection[newValue.connectionID] == nil {
                        sectionByConnection[newValue.connectionID] = newValue.section
                    }
                    return
                }
                // Only a change of section on the same server is a request.
                adoptRequestedSection(newValue.section, for: newValue.connectionID)
            }
            .onChange(of: connectionController.presentChangePassword) { _, _ in
                claimPasswordChangeIfNeeded()
            }
            .onChange(of: connectionController.sectionColumnToggleRequest) { _, _ in
                guard isFrontWindow else { return }
                withAnimation(.snappy(duration: 0.22)) { isSectionColumnVisible.toggle() }
            }
            .onChange(of: connectionController.bookmarkRequest) { _, id in
                guard let id, isFrontWindow else { return }
                connectionController.bookmarkRequest = nil
                bookmarkConnection(id)
            }
            .onChange(of: connectionController.railStepRequest) { _, step in
                guard let step, isFrontWindow else { return }
                connectionController.railStepRequest = nil
                stepAlongRail(by: step)
            }
            .onChange(of: knownConnectionIDs) { _, _ in
                dropStaleSelection()
            }
            .onChange(of: editedTrackerBookmark?.id) { _, newValue in
                if newValue != nil { showingTrackers = false }
            }
            .onChange(of: showingNewTrackerSheet) { _, newValue in
                if newValue { showingTrackers = false }
            }
            .onChange(of: showDeleteTrackerConfirmation) { _, newValue in
                if newValue { showingTrackers = false }
            }
#endif
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }

    @ViewBuilder
    private var rootContent: some View {
        #if os(macOS)
        // Transfers are shown from the rail and in their own window, not under the page.
        mainContent
        #else
        VStack(spacing: 0) {
            mainContent

            if isTransfersVisible {
                transfersPanel
                    .frame(height: max(lastTransfersHeight, 200))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .animation(.smooth, value: isTransfersVisible)
        #endif
    }

    @ViewBuilder
    private var mainContent: some View {
        #if os(iOS)
        if horizontalSizeClass == .compact {
            compactMainContent
        } else {
            splitMainContent
        }
        #else
        railMainContent
        #endif
    }

    #if os(iOS)
    // The split view and its sidebar are the iPad layout. macOS has the rail (railMainContent).
    private var splitMainContent: some View {
        NavigationSplitView(
            columnVisibility: splitColumnVisibility
        ) {
            sidebarContent
        } detail: {
            detailPane(for: windowConnectionID)
                .wiredContainerBackground()
        }
        .wiredToolbarBackgroundVisible()
        .toolbar {
            mainToolbar
        }
        .sheet(item: $editedBookmark) { bookmark in
            BookmarkFormView(bookmark: bookmark)
                .id(bookmark.id)
        }
        .sheet(item: $editedTrackerBookmark) { trackerBookmark in
            TrackerBookmarkFormView(trackerBookmark: trackerBookmark)
                .id(trackerBookmark.id)
        }
        .sheet(isPresented: $showingNewTrackerSheet) {
            TrackerBookmarkFormView()
                .id("new-tracker-bookmark")
        }
        .alert("Delete Bookmark", isPresented: $showDeleteBookmarkConfirmation) {
            Button("Cancel", role: .cancel) {
            }

            Button("Delete", role: .destructive) {
                deleteBookmark()
            }
        }
        .alert("Delete Tracker", isPresented: $showDeleteTrackerConfirmation) {
            Button("Cancel", role: .cancel) {
            }

            Button("Delete", role: .destructive) {
                deleteTrackerBookmark()
            }
        }
        .modifier(ForgetIdentityConfirmation(target: $identityToForget))
    }

    private var compactMainContent: some View {
        NavigationStack {
            if let selectedID = windowConnectionID,
               bookmark(for: selectedID) != nil || temporaryConnection(for: selectedID) != nil {
                detailPane(for: selectedID)
                    .navigationTitle(connectionName(for: selectedID))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        compactDetailToolbar
                    }
            } else {
                compactSidebarList
                    .navigationTitle(defaultAppTitle)
                    .toolbar {
                        mainToolbar
                    }
            }
        }
        .sheet(item: $editedBookmark) { bookmark in
            BookmarkFormView(bookmark: bookmark)
                .id(bookmark.id)
        }
        .sheet(item: $editedTrackerBookmark) { trackerBookmark in
            TrackerBookmarkFormView(trackerBookmark: trackerBookmark)
                .id(trackerBookmark.id)
        }
        .sheet(isPresented: $showingNewTrackerSheet) {
            TrackerBookmarkFormView()
                .id("new-tracker-bookmark")
        }
        .alert("Delete Bookmark", isPresented: $showDeleteBookmarkConfirmation) {
            Button("Cancel", role: .cancel) {
            }

            Button("Delete", role: .destructive) {
                deleteBookmark()
            }
        }
        .alert("Delete Tracker", isPresented: $showDeleteTrackerConfirmation) {
            Button("Cancel", role: .cancel) {
            }

            Button("Delete", role: .destructive) {
                deleteTrackerBookmark()
            }
        }
        .modifier(ForgetIdentityConfirmation(target: $identityToForget))
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            connectionList

            Divider()

            transfersToggleBar
        }
    }

    private var connectionList: some View {
        List(selection: listSelectionBinding) {
            connectionSections
        }
    }

    private var compactSidebarList: some View {
        List {
            Section {
                ForEach(bookmarks, id: \.id) { bookmark in
                    Button {
                        handleConnectionPrimaryAction([bookmark.id])
                    } label: {
                        connectionRow(connectionID: bookmark.id, name: bookmark.name)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Favorites")
            }

            trackerSection

            if !connectionController.temporaryConnections.isEmpty {
                Section {
                    ForEach(connectionController.temporaryConnections, id: \.id) { temporary in
                        Button {
                            handleConnectionPrimaryAction([temporary.id])
                        } label: {
                            connectionRow(connectionID: temporary.id, name: temporary.name)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Connections")
                }
            }
        }
    }

    @ViewBuilder
    private var connectionSections: some View {
        Section {
            ForEach(bookmarks, id: \.id) { bookmark in
                connectionRow(connectionID: bookmark.id, name: bookmark.name)
                    .tag(SidebarSelection.connection(bookmark.id))
            }
        } header: {
            Text("Favorites")
        }

        if !connectionController.temporaryConnections.isEmpty {
            Section {
                ForEach(connectionController.temporaryConnections, id: \.id) { temporary in
                    connectionRow(connectionID: temporary.id, name: temporary.name)
                        .tag(SidebarSelection.connection(temporary.id))
                }
            } header: {
                Text("Connections")
            }
        }

        trackerSection
    }

    #endif

    private var sortedTrackerBookmarks: [TrackerBookmark] {
        trackerBookmarks.sorted {
            if $0.sortOrder != $1.sortOrder {
                return $0.sortOrder < $1.sortOrder
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private var trackerSection: some View {
        Section {
            if sortedTrackerBookmarks.isEmpty {
                Button {
                    showingNewTrackerSheet = true
                } label: {
                    Label("Add Tracker", systemImage: "plus.circle")
                }
                .buttonStyle(.plain)
            } else {
                OutlineGroup(trackerSidebarRoots, children: \.children) { node in
                    trackerSidebarNodeRow(node)
                        .tag(node.selection)
                }
            }
        } header: {
            HStack {
                Text("Trackers")
                Spacer()
                Button {
                    showingNewTrackerSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
            }
        }
    }

    #if os(iOS)
    private var transfersToggleBar: some View {
        HStack(spacing: 0) {
            Button {
                toggleTransfers()
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: isTransfersVisible ? "menubar.arrow.down.rectangle" : "menubar.arrow.up.rectangle")

                    if activeTransfersCount > 0 {
                        Text(activeTransfersCount > 99 ? "99" : "\(activeTransfersCount)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(
                                Circle()
                                    .fill(Color.red)
                            )
                            .offset(x: 10, y: -8)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.25, dampingFraction: 0.72), value: activeTransfersCount)
            }
            .foregroundStyle(isTransfersVisible ? .blue : .primary)
            .buttonStyle(.plain)
            .help("Show Transfers")

            Spacer()
        }
        .padding(9)
    }

    private func connectionRow(connectionID: UUID, name: String) -> some View {
        ConnectionRowView(connectionID: connectionID, name: name)
            .environment(connectionController)
            .contextMenu {
                connectionContextMenu(for: Set([connectionID]))
            }
            .contentShape(Rectangle())
    }
    #endif

    @ViewBuilder
    private func trackerSidebarNodeRow(_ node: TrackerSidebarNode) -> some View {
        switch node.kind {
        case .bookmark(let trackerBookmark):
            trackerBookmarkLabel(trackerBookmark)
                .contextMenu {
                    Button("Reload") {
                        trackerBrowser.refresh(trackerBookmark)
                    }

                    Divider()

                    Button("Edit") {
                        editedTrackerBookmark = trackerBookmark
                    }

                    forgetIdentityButton(for: ServerIdentityTarget(host: trackerBookmark.hostname,
                                                                   port: trackerBookmark.port))

                    Button("Delete") {
                        trackerBookmarkToDelete = trackerBookmark
                        showDeleteTrackerConfirmation = true
                    }
                }
                .task(id: trackerBookmark.id) {
                    trackerBrowser.refreshIfNeeded(trackerBookmark)
                }

        case .category(_, let category):
            Label(category.name, systemImage: "folder")

        case .server(_, let server):
            trackerServerLabel(server)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("Connect") {
                        connectToTrackerServer(server)
                    }

                    Button("Get Info") {
                        inspectedTrackerServer = TrackerServerInfoPresentation(
                            bookmarkID: bookmarkID(for: node),
                            server: server
                        )
                    }

                    Divider()

                    Button("Add to Favorites") {
                        addTrackerServerToFavorites(server)
                    }

                    if server.isTracker {
                        Button("Add to Trackers") {
                            addTrackerBookmark(from: server)
                        }
                    }
                }
                .popover(
                    isPresented: Binding(
                        get: {
                            inspectedTrackerServer?.id == TrackerServerInfoPresentation(
                                bookmarkID: bookmarkID(for: node),
                                server: server
                            ).id
                        },
                        set: { isPresented in
                            if !isPresented,
                               inspectedTrackerServer?.id == TrackerServerInfoPresentation(
                                bookmarkID: bookmarkID(for: node),
                                server: server
                               ).id {
                                inspectedTrackerServer = nil
                            }
                        }
                    ),
                    attachmentAnchor: .rect(.bounds),
                    arrowEdge: .trailing
                ) {
                    TrackerServerInfoView(server: server)
                        .frame(minWidth: 360, idealWidth: 420)
                }

        case .status(_, let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func handleSidebarPrimaryAction(_ selection: Set<SidebarSelection>) {
        guard let first = selection.first else { return }

        switch first {
        case .connection(let id):
            handleConnectionPrimaryAction([id])
        case .trackerServer(let bookmarkID, let serverID):
            guard let server = trackerServer(for: bookmarkID, serverID: serverID) else { return }
            connectToTrackerServer(server)
        case .trackerBookmark, .trackerCategory, .trackerStatus:
            break
        }
    }

    private func bookmarkID(for node: TrackerSidebarNode) -> UUID {
        switch node.kind {
        case .bookmark(let trackerBookmark):
            return trackerBookmark.id
        case .category(let bookmarkID, _):
            return bookmarkID
        case .server(let bookmarkID, _):
            return bookmarkID
        case .status(let bookmarkID, _):
            return bookmarkID
        }
    }

    private func trackerBookmarkLabel(_ trackerBookmark: TrackerBookmark) -> some View {
        let state = trackerBrowser.state(for: trackerBookmark.id)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.secondary)
                Text(trackerBookmark.name)
                if state.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Text(trackerBookmark.displayAddress)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 24)
        }
    }

    private func trackerServerLabel(_ server: TrackerServerNode) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: server.isTracker ? "point.3.connected.trianglepath.dotted" : "server.rack")
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(server.name)
                    .foregroundStyle(.primary)

                if !server.serverDescription.isEmpty {
                    Text(server.serverDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 8) {
                    Text("\(server.users) users")
                    Text("\(server.filesCount) files")
                    Text(byteCountFormatter.string(fromByteCount: clampedByteCount(server.filesSize)))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }

    private func serverPage(id: UUID, name: String, bookmark: Bookmark?) -> TabsView {
#if os(macOS)
        TabsView(
            filesViewModel: filesViewModels.model(for: id),
            selectedTab: windowSection(for: id),
            selections: selectionStore.selections(for: id, runtime: connectionController.runtime(for: id)),
            isFrontWindow: { isFrontWindow },
            frontToken: frontToken,
            connectionID: id,
            connectionName: name,
            bookmark: bookmark
        )
#else
        TabsView(
            filesViewModel: filesViewModels.model(for: id),
            selectedTab: windowSection(for: id),
            connectionID: id,
            connectionName: name,
            bookmark: bookmark
        )
#endif
    }

    private func detailPane(for connectionID: UUID?) -> some View {
        ZStack {
            if let bookmark = bookmark(for: connectionID) {
                serverPage(id: bookmark.id, name: bookmark.name, bookmark: bookmark)
                .environment(connectionController)
                .environmentObject(transfers)
                .id(bookmark.id)
            } else if let temporary = temporaryConnection(for: connectionID) {
                serverPage(id: temporary.id, name: temporary.name, bookmark: nil)
                .environment(connectionController)
                .environmentObject(transfers)
                .id(temporary.id)
            } else {
#if os(macOS)
                ContentUnavailableView {
                    Label("No Server Selected", systemImage: "network")
                } description: {
                    Text("Choose a server in the rail, or open a new connection.")
                } actions: {
                    Button("New Connection") {
                        connectionController.presentedNewConnectionWindowNumber = windowNumber
                        connectionController.presentNewConnection()
                    }
                }
#else
                Text("Select an item")
#endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
#if !os(macOS)
        .overlay(alignment: .top) {
            Divider()
        }
#endif
    }

    #if os(iOS)
    @ToolbarContentBuilder
    private var compactDetailToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                windowConnectionID = nil
                listSelection = nil
                connectionController.activeConnectionID = nil
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("Connections")
        }
        ToolbarItem(placement: .topBarTrailing) {
            NavigationLink {
                SettingsView()
            } label: {
                Image(systemName: "gear")
            }
        }
    }
    #endif

    #if os(iOS)
    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            NavigationLink {
                SettingsView()
            } label: {
                Image(systemName: "gear")
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            EditButton()
        }
        ToolbarItem {
            Button {
                connectionController.presentNewConnection()
            } label: {
                Label("New Connection", systemImage: "plus")
            }
        }
    }
    #endif

    private var transfersPanel: some View {
        Color.gray.opacity(0.15)
            .overlay(
                TransfersView()
                    .environmentObject(transfers)
            )
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onChange(of: geo.size.height) { _, newHeight in
                            guard isTransfersVisible else { return }
                            guard newHeight > 30 else { return }

                            transfersHeight = newHeight
                            lastTransfersHeight = newHeight
                        }
                }
            )
    }

    private func deleteBookmark() {
        if let bookmarkToDelete {
            // disconnect if needed
            if let runtime = connectionController.runtime(for: bookmarkToDelete.id) {
                connectionController.disconnect(connectionID: bookmarkToDelete.id, runtime: runtime)
            }

#if os(macOS)
            BannerCache.forget(bookmarkToDelete.id)
            if windowConnectionID == bookmarkToDelete.id {
                windowConnectionID = nil
                listSelection = nil
            }
#endif
            modelContext.delete(bookmarkToDelete)
            self.bookmarkToDelete = nil
        }

        showDeleteBookmarkConfirmation = false
    }

    private func deleteTrackerBookmark() {
        if let trackerBookmarkToDelete {
            KeychainSwift().delete(trackerBookmarkToDelete.credentialKey)
            modelContext.delete(trackerBookmarkToDelete)
            trackerBrowser.clear(for: trackerBookmarkToDelete.id)
            self.trackerBookmarkToDelete = nil
            try? modelContext.save()
        }

        showDeleteTrackerConfirmation = false
    }

    private func disconnect(_ id: UUID) {
        if let runtime = connectionController.runtime(for: id) {
            connectionController.disconnect(connectionID: id, runtime: runtime)
        }
    }

    private func requestDisconnect(_ id: UUID) {
#if os(macOS)
        disconnectRequestID = id
#else
        disconnect(id)
#endif
    }

    private func toggleTransfers() {
        if isTransfersVisible {
            lastTransfersHeight = transfersHeight
            transfersHeight = 0
        } else {
            transfersHeight = lastTransfersHeight
        }
        isTransfersVisible.toggle()
    }

    /// Shows the connection that was asked for: in the window opened for it, or in the one in front.
    private func consumePendingSelectionIfNeeded(isNewWindow: Bool = false) {
        guard let requested = connectionController.requestedSelectionID else { return }

        if connectionController.requestedSelectionOpensWindow {
            guard isNewWindow else { return }
            connectionController.requestedSelectionOpensWindow = false
        } else {
#if os(macOS)
            guard isFrontWindow || (windowConnectionID == nil && !connectionController.hasFrontMainWindow()) else { return }
#else
            guard windowConnectionID == nil else { return }
#endif
        }

        connectionController.requestedSelectionID = nil
#if os(macOS)
        // What asked for this server may also have asked for a section: show that one.
        if let section = connectionController.runtime(for: requested)?.selectedTab {
            sectionByConnection[requested] = section
        }
        if let chat = connectionController.requestedChat, chat.connectionID == requested {
            selectionStore.selections(for: requested, runtime: connectionController.runtime(for: requested)).chatID = chat.chatID
        }
        connectionController.requestedChat = nil
#endif
        selectConnection(requested)
    }

    private func restoreWindowConnectionIfNeeded() {
        guard windowConnectionID == nil else { return }

        if case let .connection(connectionID) = listSelection,
           hasConnectionContext(connectionID) {
            windowConnectionID = connectionID
            connectionController.activeConnectionID = connectionID
            return
        }

        // Prefer an actually-connected session. firstActiveConnectionID() may return
        // the stale activeConnectionID whose task is still winding down but whose
        // status is already .disconnected — which would show the wrong (dead) connection.
        let id = connectionController.activeConnectedConnectionIDs().first
            ?? connectionController.firstActiveConnectionID()
        guard let id else { return }
        windowConnectionID = id
        listSelection = .connection(id)
        connectionController.activeConnectionID = id
    }

    private func performInitialLaunchFlowIfNeeded() {
        guard !connectionController.didPerformInitialLaunchFlow else { return }
        connectionController.didPerformInitialLaunchFlow = true

        let startupBookmarks = bookmarks.filter { $0.connectAtStartup }
        guard !startupBookmarks.isEmpty else {
            if bookmarks.isEmpty {
                connectionController.presentNewConnection()
            }
            return
        }

        if let first = startupBookmarks.first {
            windowConnectionID = first.id
            listSelection = .connection(first.id)
            connectionController.activeConnectionID = first.id
            connectionController.connect(first)
        }

        for (index, bookmark) in startupBookmarks.dropFirst().enumerated() {
            let delay = 0.10 * Double(index + 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                connectInBackground(bookmark)
            }
        }
    }

    private func bookmark(for id: UUID) -> Bookmark? {
        bookmarks.first(where: { $0.id == id })
    }

    private func bookmark(for id: UUID?) -> Bookmark? {
        guard let id else { return nil }
        return bookmark(for: id)
    }

    private func temporaryConnection(for id: UUID?) -> TemporaryConnection? {
        guard let id else { return nil }
        return connectionController.temporaryConnection(for: id)
    }

    /// The section this window shows for a server: its own choice, else the last one used.
    private func windowSection(for id: UUID) -> MainTab {
#if os(macOS)
        if let section = sectionByConnection[id] { return section }
#endif
        return connectionController.runtime(for: id)?.selectedTab ?? .chats
    }

#if os(macOS)
    private var isFrontWindow: Bool {
        // Among main windows only: a panel, Settings or a popover in front changes nothing.
        guard let windowNumber else { return false }
        return windowNumber == connectionController.frontMainWindowNumber()
    }

    /// What the window in front shows is what the connection counts as seen.
    private func publishWindowSection() {
        guard isFrontWindow, let id = windowConnectionID,
              let runtime = connectionController.runtime(for: id) else { return }
        let section = windowSection(for: id)
        if runtime.selectedTab != section {
            runtime.selectedTab = section
        }
    }

    private struct ShownSection: Equatable {
        let connectionID: UUID
        let section: MainTab
    }

    /// The section the connection of this window counts as shown, with the connection it belongs to.
    private var shownSection: ShownSection? {
        guard let id = windowConnectionID, let runtime = connectionController.runtime(for: id) else { return nil }
        return ShownSection(connectionID: id, section: runtime.selectedTab)
    }

    private var knownConnectionIDs: [UUID] {
        bookmarks.map(\.id) + connectionController.temporaryConnections.map(\.id)
    }

    /// The server this window showed is gone (favourite deleted from another window, for example).
    private func dropStaleSelection() {
        guard let id = windowConnectionID, !knownConnectionIDs.contains(id) else { return }
        windowConnectionID = nil
        listSelection = nil
        sectionByConnection[id] = nil
        if connectionController.activeConnectionID == id {
            connectionController.activeConnectionID = nil
        }
        restoreWindowConnectionIfNeeded()
    }

    /// A password change required by a server: one window shows that server and presents the sheet.
    private func claimPasswordChangeIfNeeded() {
        guard let id = connectionController.presentChangePassword,
              connectionController.presentChangePasswordWindowNumber == nil,
              let windowNumber else { return }
        guard isFrontWindow || !connectionController.hasFrontMainWindow() else { return }
        connectionController.presentChangePasswordWindowNumber = windowNumber
        selectConnection(id)
    }

    /// A section asked for from outside the column (menu, double click on a user, a transfer):
    /// the window in front follows, or this one when no window in front shows the server.
    private func adoptRequestedSection(_ section: MainTab, for id: UUID) {
        guard sectionByConnection[id] != section else { return }
        // A click in the column of another window is that window's business, not a request.
        guard !connectionController.wasJustPickedInAColumn(section, for: id) else { return }
        guard isFrontWindow || !connectionController.isShownInForegroundWindow(id) else { return }
        sectionByConnection[id] = section
    }
#endif

    private func selectConnection(_ id: UUID) {
#if os(macOS)
        // From now on this window keeps its own section for this server.
        if sectionByConnection[id] == nil {
            sectionByConnection[id] = connectionController.runtime(for: id)?.selectedTab ?? .chats
        }
#endif
        windowConnectionID = id
        listSelection = .connection(id)
        connectionController.activeConnectionID = id
    }

    private func connectionName(for id: UUID) -> String {
        if let bookmark = bookmark(for: id) {
            return bookmark.name
        }
        if let temporary = temporaryConnection(for: id) {
            return temporary.name
        }
        return "Connection"
    }

    private func bookmarkConnection(_ id: UUID) {
        guard bookmark(for: id) == nil else { return }
        guard let configuration = connectionController.configuration(for: id) else { return }

        let newBookmark = Bookmark(
            id: configuration.id,
            name: configuration.name,
            hostname: configuration.hostname,
            login: configuration.login
        )
        newBookmark.cipherRawValue = configuration.cipher.rawValue
        newBookmark.compressionRawValue = configuration.compression.rawValue
        newBookmark.checksumRawValue = configuration.checksum.rawValue

        if let runtime = connectionController.runtime(for: id),
           let serverName = runtime.serverInfo?.serverName,
           !serverName.isEmpty {
            newBookmark.name = serverName
        }

        modelContext.insert(newBookmark)
        try? modelContext.save()

        if let password = configuration.password, !password.isEmpty {
            KeychainSwift().set(password, forKey: "\(configuration.login)@\(configuration.hostname)")
        }

        connectionController.markConnectionAsBookmarked(id)
    }

    private func draft(for server: TrackerServerNode) -> NewConnectionDraft? {
        guard !server.urlString.isEmpty else { return nil }

        let url = Url(withString: server.urlString)
        guard !url.hostname.isEmpty else { return nil }

        let hostname = url.port == Wired.wiredPort ? url.hostname : "\(url.hostname):\(url.port)"
        return NewConnectionDraft(
            hostname: hostname,
            login: url.login,
            password: url.password
        )
    }

    private func connectToTrackerServer(_ server: TrackerServerNode) {
        guard let draft = draft(for: server),
              let connectionID = connectionController.connectOrReuseTemporary(draft) else {
            return
        }

        if connectionController.requestedSelectionID == connectionID {
            connectionController.requestedSelectionID = nil
        }
        selectConnection(connectionID)
#if os(macOS)
        showingTrackers = false
#endif
    }

    private func addTrackerServerToFavorites(_ server: TrackerServerNode) {
        guard let draft = draft(for: server) else { return }

        let bookmark = Bookmark(
            name: server.name,
            hostname: draft.hostname,
            login: draft.login
        )
        modelContext.insert(bookmark)

        if !draft.password.isEmpty {
            KeychainSwift().set(draft.password, forKey: "\(draft.login)@\(draft.hostname)")
        }

        try? modelContext.save()
    }

    private func addTrackerBookmark(from server: TrackerServerNode) {
        let url = Url(withString: server.urlString)
        guard !url.hostname.isEmpty else { return }

        let bookmark = TrackerBookmark(
            name: server.name,
            hostname: url.hostname,
            port: url.port,
            login: url.login
        )
        modelContext.insert(bookmark)

        if !url.password.isEmpty {
            KeychainSwift().set(url.password, forKey: bookmark.credentialKey)
        }

        try? modelContext.save()
    }

    private func trackerServer(for bookmarkID: UUID, serverID: String) -> TrackerServerNode? {
        let state = trackerBrowser.state(for: bookmarkID)
        if let rootMatch = state.rootServers.first(where: { $0.id == serverID }) {
            return rootMatch
        }

        func search(categories: [TrackerCategoryNode]) -> TrackerServerNode? {
            for category in categories {
                if let match = category.servers.first(where: { $0.id == serverID }) {
                    return match
                }
                if let nested = search(categories: category.categories) {
                    return nested
                }
            }
            return nil
        }

        return search(categories: state.categories)
    }

    private var trackerSidebarRoots: [TrackerSidebarNode] {
        sortedTrackerBookmarks.map(makeTrackerBookmarkNode)
    }

    private func makeTrackerBookmarkNode(_ trackerBookmark: TrackerBookmark) -> TrackerSidebarNode {
        let state = trackerBrowser.state(for: trackerBookmark.id)
        let bookmarkID = trackerBookmark.id

        var children: [TrackerSidebarNode] = []
        children.append(contentsOf: state.categories.map { makeTrackerCategoryNode(bookmarkID: bookmarkID, category: $0) })
        children.append(contentsOf: state.rootServers.map { makeTrackerServerNode(bookmarkID: bookmarkID, server: $0) })

        if state.isLoading && children.isEmpty {
            children.append(
                TrackerSidebarNode(
                    id: "tracker-status-\(bookmarkID)-loading",
                    selection: .trackerStatus(bookmarkID, "loading"),
                    kind: .status(bookmarkID: bookmarkID, message: "Loading tracker…"),
                    children: nil
                )
            )
        } else if let lastError = state.lastError, children.isEmpty {
            children.append(
                TrackerSidebarNode(
                    id: "tracker-status-\(bookmarkID)-error",
                    selection: .trackerStatus(bookmarkID, "error"),
                    kind: .status(bookmarkID: bookmarkID, message: lastError),
                    children: nil
                )
            )
        } else if !state.isLoading && children.isEmpty {
            children.append(
                TrackerSidebarNode(
                    id: "tracker-status-\(bookmarkID)-empty",
                    selection: .trackerStatus(bookmarkID, "empty"),
                    kind: .status(bookmarkID: bookmarkID, message: "No servers listed"),
                    children: nil
                )
            )
        }

        return TrackerSidebarNode(
            id: "tracker-bookmark-\(bookmarkID)",
            selection: .trackerBookmark(bookmarkID),
            kind: .bookmark(trackerBookmark),
            children: children
        )
    }

    private func makeTrackerCategoryNode(bookmarkID: UUID, category: TrackerCategoryNode) -> TrackerSidebarNode {
        let nestedChildren = category.categories.map {
            makeTrackerCategoryNode(bookmarkID: bookmarkID, category: $0)
        } + category.servers.map {
            makeTrackerServerNode(bookmarkID: bookmarkID, server: $0)
        }

        return TrackerSidebarNode(
            id: "tracker-category-\(bookmarkID)-\(category.path)",
            selection: .trackerCategory(bookmarkID, category.path),
            kind: .category(bookmarkID: bookmarkID, category: category),
            children: nestedChildren
        )
    }

    private func makeTrackerServerNode(bookmarkID: UUID, server: TrackerServerNode) -> TrackerSidebarNode {
        TrackerSidebarNode(
            id: "tracker-server-\(bookmarkID)-\(server.id)",
            selection: .trackerServer(bookmarkID, server.id),
            kind: .server(bookmarkID: bookmarkID, server: server),
            children: nil
        )
    }

    @ViewBuilder
    private func connectionContextMenu(for selection: Set<UUID>) -> some View {
        if let id = selection.first {
            if let bookmark = bookmark(for: id) {
                if isConnectionActive(id) {
                    Button("Disconnect") {
                        requestDisconnect(id)
                    }
                } else {
                    Button("Connect") {
                        connectFromContextMenu(id)
                    }
                }

                Divider()

                Button("Edit") {
                    editedBookmark = bookmark
                }

                forgetIdentityButton(for: ConnectionConfiguration(bookmark: bookmark))

                Divider()

                Button("Delete") {
                    showDeleteBookmarkConfirmation = true
                    bookmarkToDelete = bookmark
                }
            } else {
                let hasConfiguration = connectionController.configuration(for: id) != nil

                if isConnectionActive(id) {
                    Button("Disconnect") {
                        requestDisconnect(id)
                    }
                } else if hasConfiguration {
                    Button("Connect") {
                        connectFromContextMenu(id)
                    }
                }

                if hasConfiguration {
                    Divider()
                    if connectionController.canEditTemporaryConnection(id) {
                        Button("Edit") {
                            connectionController.presentEditTemporaryConnection(id)
                        }
                        .disabled(isConnectionActive(id))
                    }
                    Button("Add to Favorites") {
                        bookmarkConnection(id)
                    }
                }

                if let configuration = connectionController.configuration(for: id) {
                    forgetIdentityButton(for: configuration)
                }
            }
        }
    }

    /// Forgetting the recorded identity of a server is the way out when it refuses a changed
    /// identity (strict mode): it must be reachable without being connected.
    private func forgetIdentityButton(for configuration: ConnectionConfiguration) -> some View {
        forgetIdentityButton(for: ServerIdentityTarget(host: configuration.hostname,
                                                       port: configuration.url.port))
    }

    private func forgetIdentityButton(for target: ServerIdentityTarget) -> some View {
        Button("Forget Identity…") {
            identityToForget = target
        }
        .disabled(!target.hasStoredIdentity)
    }

    /// Shows the server in this window and connects to it.
    private func connectFromContextMenu(_ id: UUID) {
        selectConnection(id)

        if let bookmark = bookmark(for: id) {
            connectionController.connect(bookmark)
        } else if let configuration = connectionController.configuration(for: id) {
            connectionController.connect(configuration)
        }
    }

    /// Double click: show the server here, and connect if it is not.
    private func handleConnectionPrimaryAction(_ selection: Set<UUID>) {
        guard let id = selection.first else { return }
        guard bookmark(for: id) != nil || hasConnectionContext(id) else { return }

        if isConnectionActive(id) {
            selectConnection(id)
#if os(macOS)
            // A double click is the way home: the public chat of that server.
            goToPublicChat(of: id)
#endif
        } else {
            connectFromContextMenu(id)
        }
    }

#if os(macOS)
    private func goToPublicChat(of id: UUID) {
        guard let runtime = connectionController.runtime(for: id), runtime.status == .connected else { return }
        sectionByConnection[id] = .chats
        connectionController.notePickedInAColumn(.chats, for: id)
        runtime.selectedTab = .chats
        selectionStore.selections(for: id, runtime: runtime).chatID = 1
        if isFrontWindow { runtime.selectedChatID = 1 }
    }
#endif

    private func isConnectionActive(_ id: UUID) -> Bool {
        guard let runtime = connectionController.runtime(for: id) else { return false }
        return runtime.status != .disconnected
    }

    private func hasConnectionContext(_ id: UUID) -> Bool {
        connectionController.runtime(for: id) != nil
    }

    private func openInNewWindow(_ id: UUID) {
#if os(macOS)
        connectionController.requestedSelectionID = id
        connectionController.requestedSelectionOpensWindow = true
        openWindow(id: "main")
#endif
    }

    /// Connects without changing what this window shows.
    private func connectInBackground(_ bookmark: Bookmark) {
        if windowConnectionID == nil {
            selectConnection(bookmark.id)
        }
        connectionController.connect(bookmark)
    }
}

#if os(macOS)
// MARK: - Rail navigation

extension MainView {
    /// Favourites in the order chosen by the user, then the ones not placed yet, by name.
    private var orderedBookmarks: [Bookmark] {
        let order = railOrder.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)

        return bookmarks.sorted { first, second in
            switch (rank[first.id], rank[second.id]) {
            case let (lhs?, rhs?): return lhs < rhs
            case (_?, nil): return true
            case (nil, _?): return false
            default: return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
        }
    }

    @ToolbarContentBuilder
    private var constantToolbarItem: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .automatic) {
                Color.clear.frame(width: 1, height: 28).accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .automatic) {
                Color.clear.frame(width: 1, height: 28).accessibilityHidden(true)
            }
        }
    }

    /// The next or previous server of the rail, going round at the ends.
    private func stepAlongRail(by step: Int) {
        let ids = orderedBookmarks.map(\.id) + connectionController.temporaryConnections.map(\.id)
        guard !ids.isEmpty else { return }
        guard let current = windowConnectionID, let index = ids.firstIndex(of: current) else {
            selectConnection(step > 0 ? ids[0] : ids[ids.count - 1])
            return
        }
        selectConnection(ids[((index + step) % ids.count + ids.count) % ids.count])
    }

    /// The height a lens takes in the rail, spacing included.
    private static let railSlot: CGFloat = 58

    private func moveInRail(_ dragged: UUID, toIndex index: Int) {
        var ids = orderedBookmarks.map(\.id)
        guard let from = ids.firstIndex(of: dragged) else { return }
        let target = min(max(index, 0), ids.count - 1)
        guard target != from else { return }

        withAnimation(.snappy(duration: 0.2)) {
            ids.move(fromOffsets: IndexSet(integer: from), toOffset: target > from ? target + 1 : target)
            railOrder = ids.map(\.uuidString).joined(separator: ",")
        }
    }

    /// Dragging a lens up or down moves it among the favourites, one place per lens passed.
    private func railReorderGesture(for id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                if draggedRailID != id {
                    draggedRailID = id
                    railDragStartIndex = orderedBookmarks.firstIndex { $0.id == id } ?? 0
                }
                let places = Int((value.translation.height / Self.railSlot).rounded())
                moveInRail(id, toIndex: railDragStartIndex + places)
            }
            .onEnded { _ in
                draggedRailID = nil
            }
    }

    private func lensStatus(for id: UUID) -> LensStatus {
        if let runtime = connectionController.runtime(for: id) {
            if runtime.status == .connecting || runtime.isAutoReconnectScheduled { return .busy }
            if runtime.status == .connected { return .connected }
        }
        return connectionController.hasConnectionIssue(id) ? .issue : .idle
    }

    private func banner(for id: UUID) -> Data? {
        if let banner = connectionController.runtime(for: id)?.serverInfo?.serverBanner, !banner.isEmpty {
            return banner
        }
        return BannerCache.banner(for: id)
    }

    /// Below this width the column of sections gives its room to the content.
    private static let widthForSectionColumn: CGFloat = 1100

    private var showsSectionColumn: Bool {
        isSectionColumnVisible && !isWindowNarrow
    }

    /// The section column is on screen: shown, wide enough, and a server to show it for.
    private var isSectionColumnOnScreen: Bool {
        guard showsSectionColumn, let id = windowConnectionID else { return false }
        return bookmark(for: id) != nil || temporaryConnection(for: id) != nil
    }

    var railMainContent: some View {
        HStack(spacing: 0) {
            serverRail
                .zIndex(1)
                // The mark of the selected server glides to the lens just chosen.
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.8), value: windowConnectionID)

            if isSectionColumnOnScreen, let id = windowConnectionID {
                sectionColumn(for: id)
                    .frame(width: 236)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            detailPane(for: windowConnectionID)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                .padding(.init(top: 4, leading: isSectionColumnOnScreen ? 0 : 12, bottom: 10, trailing: 10))
        }
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.size.width < Self.widthForSectionColumn, initial: true) { _, narrow in
                        isWindowNarrow = narrow
                    }
            }
        )
        .background(WindowGround().ignoresSafeArea())
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(
            // Servers no window shows: their errors and notices must still reach the user.
            ForEach(knownConnectionIDs.filter { $0 != windowConnectionID }, id: \.self) { id in
                if let runtime = connectionController.runtime(for: id),
                   !connectionController.isShownInAWindow(id) {
                    BackgroundServerWatcher(runtime: runtime, serverName: connectionName(for: id))
                }
            }
        )
        .toolbar {
            // Always one item: without any, the window loses its toolbar on pages that
            // have no search field and the title bar changes height from page to page.
            constantToolbarItem
        }
        .sheet(item: $editedBookmark) { bookmark in
            BookmarkFormView(bookmark: bookmark)
                .id(bookmark.id)
        }
        .sheet(item: $editedTrackerBookmark) { trackerBookmark in
            TrackerBookmarkFormView(trackerBookmark: trackerBookmark)
                .id(trackerBookmark.id)
        }
        .sheet(isPresented: $showingNewTrackerSheet) {
            TrackerBookmarkFormView()
                .id("new-tracker-bookmark")
        }
        .alert("Delete Bookmark", isPresented: $showDeleteBookmarkConfirmation) {
            Button("Cancel", role: .cancel) {
            }

            Button("Delete", role: .destructive) {
                deleteBookmark()
            }
        }
        .alert("Delete Tracker", isPresented: $showDeleteTrackerConfirmation) {
            Button("Cancel", role: .cancel) {
            }

            Button("Delete", role: .destructive) {
                deleteTrackerBookmark()
            }
        }
        .modifier(ForgetIdentityConfirmation(target: $identityToForget))
        .modifier(
            DisconnectAlert(
                askDisconnect: Binding(
                    get: { disconnectRequestID != nil },
                    set: { if !$0 { disconnectRequestID = nil } }
                ),
                onConfirm: {
                    if let id = disconnectRequestID {
                        disconnect(id)
                    }
                    disconnectRequestID = nil
                }
            )
        )
    }

    // MARK: Rail

    private var serverRail: some View {
        VStack(spacing: 6) {
            RailButton(
                systemImage: "sidebar.left",
                help: showsSectionColumn ? "Hide Sections" : "Show Sections",
                isOn: false
            ) {
                if isWindowNarrow {
                    // No room for the column: the sections open next to the lens of the server.
                    showingCollapsedSections = windowConnectionID != nil
                } else {
                    withAnimation(.snappy(duration: 0.22)) {
                        isSectionColumnVisible.toggle()
                    }
                }
            }

            // Few servers: the list takes the room it needs and "+" sits right under it.
            // A full rail: the list scrolls, and "+" stays in reach below it.
            ViewThatFits(in: .vertical) {
                railLenses

                ScrollView(.vertical, showsIndicators: false) {
                    railLenses
                }
                // A badge and the name shown on hover reach beyond the rail, so the list is
                // not clipped on its sides; but it must not spill over the buttons below it.
                .scrollClipDisabled()
                .mask(Rectangle().padding(.horizontal, -600))
            }

            railSeparator

            Menu {
                Button("New Connection") {
                    connectionController.presentedNewConnectionWindowNumber = windowNumber
                    connectionController.presentNewConnection()
                }

                Button("Trackers") {
                    showingTrackers = true
                }

                Divider()

                Button("New Window") {
                    openWindow(id: "main")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("New Connection")
            .accessibilityLabel(Text("New Connection"))

            Spacer(minLength: 0)

            // The directories of servers have their own place in the rail: they were too well
            // hidden behind the "+" menu.
            RailButton(systemImage: "globe", help: "Trackers", isOn: showingTrackers) {
                showingTrackers.toggle()
            }
            .popover(isPresented: $showingTrackers, arrowEdge: .trailing) {
                trackersPopover
            }

            TransfersRailButton(
                activeCount: activeTransfersCount,
                fraction: transfers.activeFraction,
                isOn: showingTransfers
            ) {
                showingTransfers.toggle()
            }
            .popover(isPresented: $showingTransfers, arrowEdge: .trailing) {
                TransfersPopoverView { showingTransfers = false }
                    .environment(connectionController)
                    .environmentObject(transfers)
            }

            Menu {
                Button("Chat History") {
                    openWindow(id: "chat-history")
                }

                Button("Error Log") {
                    openWindow(id: "error-log")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("More")
            .accessibilityLabel(Text("More"))

            RailButton(systemImage: "gearshape", help: "Settings") {
                openWindow(id: "settings")
            }
        }
        .padding(.vertical, 8)
        .frame(width: 64)
        .wiredGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .padding(.init(top: 4, leading: 12, bottom: 12, trailing: 0))
    }

    private var railLenses: some View {
        VStack(spacing: 6) {
            ForEach(orderedBookmarks, id: \.id) { bookmark in
                lens(id: bookmark.id, name: bookmark.name)
                    .scaleEffect(draggedRailID == bookmark.id ? 1.1 : 1)
                    .zIndex(draggedRailID == bookmark.id ? 1 : 0)
                    .gesture(railReorderGesture(for: bookmark.id))
            }

            if !connectionController.temporaryConnections.isEmpty {
                railSeparator

                ForEach(connectionController.temporaryConnections, id: \.id) { temporary in
                    lens(id: temporary.id, name: temporary.name)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var railSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.22))
            .frame(width: 28, height: 1)
            .padding(.vertical, 4)
    }

    private func lens(id: UUID, name: String) -> some View {
        let _ = connectionController.connectionIssueRevision
        let _ = connectionController.notificationsRevision
        let runtime = connectionController.runtime(for: id)
        let isSelected = windowConnectionID == id
        let liveBanner = runtime?.serverInfo?.serverBanner

        let select = {
            if isSelected, !showsSectionColumn {
                showingCollapsedSections = true
            } else {
                selectConnection(id)
            }
        }

        // Not a Button: a button keeps the mouse for itself and the lens could not be dragged.
        return ServerLens(
            name: name,
            banner: banner(for: id),
            isSelected: isSelected,
            status: lensStatus(for: id),
            unread: runtime?.totalUnreadNotifications ?? 0,
            mentions: runtime?.totalUnreadMentions ?? 0,
            selectionNamespace: reduceMotion ? nil : railNamespace
        )
        .onTapGesture(perform: select)
        .accessibilityAction(.default, select)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                handleConnectionPrimaryAction([id])
            }
        )
        .onHover { inside in
            if inside { hoveredLens = id } else if hoveredLens == id { hoveredLens = nil }
        }
        // Initials can be shared by two servers: the full name comes out beside the lens,
        // at once, where a tooltip would take a second.
        .overlay(alignment: .leading) {
            if hoveredLens == id, draggedRailID == nil, !(isSelected && showsSectionColumn) {
                Text(name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .wiredGlass(in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                    .fixedSize()
                    .offset(x: 60)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(x: -4)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveredLens)
        .zIndex(hoveredLens == id ? 2 : 0)
        .contextMenu {
            connectionContextMenu(for: Set([id]))

            Divider()

            Button("Open in New Window") {
                openInNewWindow(id)
            }
        }
        .popover(
            isPresented: Binding(
                get: { showingCollapsedSections && isSelected && !showsSectionColumn },
                set: { showingCollapsedSections = $0 }
            ),
            arrowEdge: .trailing
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if let banner = runtime?.serverInfo?.serverBanner, !banner.isEmpty {
                    BannerPlaque(banner: banner)
                }
                sectionRows(for: id)
            }
            .padding(8)
            .frame(width: 226)
        }
        .onChange(of: liveBanner, initial: true) { _, newValue in
            BannerCache.remember(newValue, for: id)
        }
    }

    private var trackersPopover: some View {
        List(selection: sidebarSelectionBinding) {
            trackerSection
        }
        .contextMenu(forSelectionType: SidebarSelection.self) { _ in
            EmptyView()
        } primaryAction: { selection in
            handleSidebarPrimaryAction(selection)
        }
        .frame(width: 380, height: 480)
    }

    // MARK: Section column

    private func sectionColumn(for id: UUID) -> some View {
        let runtime = connectionController.runtime(for: id)
        let name = connectionName(for: id)

        return VStack(alignment: .leading, spacing: 0) {
            if let banner = runtime?.serverInfo?.serverBanner, !banner.isEmpty {
                BannerPlaque(banner: banner)
                    .padding(.bottom, 10)
            }

            Menu {
                connectionContextMenu(for: Set([id]))

                if let runtime, runtime.status == .connected {
                    Divider()

                    Button("Change password...") {
                        connectionController.presentChangePasswordWindowNumber = windowNumber
                        connectionController.presentChangePassword = id
                    }
                    .disabled(!runtime.hasPrivilege("wired.account.account.change_password"))
                }

                Divider()

                Button("Open in New Window") {
                    openInNewWindow(id)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(runtime?.serverInfo?.serverName.isEmpty == false ? (runtime?.serverInfo?.serverName ?? name) : name)
                        .font(.system(size: 18, weight: .bold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .padding(.horizontal, 6)

            sectionSubtitle(for: runtime)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.top, 2)
                .padding(.bottom, 10)

            sectionRows(for: id)

            Spacer(minLength: 0)
        }
        .padding(.init(top: 6, leading: 12, bottom: 10, trailing: 10))
    }

    @ViewBuilder
    private func sectionSubtitle(for runtime: ConnectionRuntime?) -> some View {
        if let runtime {
            if runtime.status == .connected {
                let users = runtime.chats.first(where: { $0.id == 1 })?.users.count ?? 0
                Text(users == 1 ? "1 user online" : "\(users) users online")
            } else if runtime.status == .connecting || runtime.isAutoReconnectScheduled {
                Text("Connecting…")
            } else {
                Text("Disconnected")
            }
        } else {
            Text("Disconnected")
        }
    }

    @ViewBuilder
    private func sectionRows(for id: UUID) -> some View {
        let runtime = connectionController.runtime(for: id)
        let selected: MainTab? = runtime == nil ? nil : windowSection(for: id)
        let isLive = runtime?.status == .connected

        VStack(spacing: 2) {
            SectionRow(title: "Chats", systemImage: "text.bubble",
                       badge: runtime?.totalUnreadChatMessages ?? 0, mentions: runtime?.totalUnreadChatMentions ?? 0, isSelected: selected == .chats) {
                select(.chats, for: id)
            }
            SectionRow(title: "Messages", systemImage: "ellipsis.message",
                       badge: runtime?.totalUnreadPrivateMessages ?? 0, isSelected: selected == .messages) {
                select(.messages, for: id)
            }
            SectionRow(title: "Boards", systemImage: "newspaper",
                       badge: runtime?.totalUnreadBoardPosts ?? 0, mentions: runtime?.totalUnreadBoardMentions ?? 0, isSelected: selected == .boards) {
                select(.boards, for: id)
            }
            SectionRow(title: "Files", systemImage: "folder", isSelected: selected == .files) {
                select(.files, for: id)
            }
            SectionRow(title: "Administration", systemImage: "gear", isSelected: selected == .settings) {
                select(.settings, for: id)
            }
            SectionRow(title: "Info", systemImage: "info.circle", isSelected: selected == .infos) {
                select(.infos, for: id)
            }
        }
        .disabled(!isLive)
        .opacity(isLive ? 1 : 0.55)
    }

    private func select(_ tab: MainTab, for id: UUID) {
        sectionByConnection[id] = tab
        connectionController.notePickedInAColumn(tab, for: id)
        connectionController.runtime(for: id)?.selectedTab = tab
        showingCollapsedSections = false
    }
}
#endif

#if os(macOS)
/// Follows the window of a main scene: tells which connection it shows and when it comes forward.
/// Closing the window closes nothing else: connections stay open.
private struct MainWindowObserver: NSViewRepresentable {
    let selectedConnectionID: UUID?
    let connectionController: ConnectionController
    let onWindowBecameKey: () -> Void
    let onWindowChanged: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.selectedConnectionID = selectedConnectionID
        context.coordinator.onWindowBecameKey = onWindowBecameKey
        context.coordinator.onWindowChanged = onWindowChanged
        context.coordinator.attach(to: nsView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            selectedConnectionID: selectedConnectionID,
            connectionController: connectionController,
            onWindowBecameKey: onWindowBecameKey,
            onWindowChanged: onWindowChanged
        )
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        fileprivate var selectedConnectionID: UUID?
        fileprivate weak var connectionController: ConnectionController?
        fileprivate var onWindowBecameKey: () -> Void
        fileprivate var onWindowChanged: (NSWindow) -> Void

        private weak var observedWindow: NSWindow?
        private var windowObservers: [NSObjectProtocol] = []

        init(
            selectedConnectionID: UUID?,
            connectionController: ConnectionController,
            onWindowBecameKey: @escaping () -> Void,
            onWindowChanged: @escaping (NSWindow) -> Void
        ) {
            self.selectedConnectionID = selectedConnectionID
            self.connectionController = connectionController
            self.onWindowBecameKey = onWindowBecameKey
            self.onWindowChanged = onWindowChanged
        }

        func attach(to view: NSView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let window = view?.window else { return }
                if self.observedWindow !== window {
                    self.observe(window: window)
                }
                self.connectionController?.registerWindow(window, for: self.selectedConnectionID)
                self.onWindowChanged(window)
            }
        }

        func detach() {
            removeObservers()
            if let observedWindow {
                connectionController?.unregisterWindow(observedWindow)
            }
            observedWindow = nil
        }

        private func observe(window: NSWindow) {
            detach()
            observedWindow = window

            // One window shows every server through its rail: no window tabs.
            window.tabbingMode = .disallowed

            let center = NotificationCenter.default
            windowObservers = [
                center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onWindowBecameKey() }
                },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.detach() }
                }
            ]

            if window.isKeyWindow {
                onWindowBecameKey()
            }
        }

        private func removeObservers() {
            for observer in windowObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            windowObservers.removeAll()
        }
    }
}
#endif

private struct TrackerServerInfoView: View {
    let server: TrackerServerNode

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    Text(server.name)
                }

                if !server.serverDescription.isEmpty {
                    LabeledContent("Description") {
                        Text(server.serverDescription)
                            .multilineTextAlignment(.trailing)
                    }
                }

                LabeledContent("URL") {
                    Text(server.urlString)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Category") {
                    Text(server.categoryPath.isEmpty ? "None" : server.categoryPath)
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Tracker") {
                    Text(server.isTracker ? "Yes" : "No")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("Users") {
                    Text("\(server.users)")
                }

                LabeledContent("Files") {
                    Text("\(server.filesCount)")
                }

                LabeledContent("Size") {
                    Text(byteCountFormatter.string(fromByteCount: clampedByteCount(server.filesSize)))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

#if os(macOS)
/// Stands for a connected server that no window shows: reports its errors, and says when
/// it was left, kicked or invited, which only the page of that server would otherwise tell.
private struct BackgroundServerWatcher: View {
    @Environment(ErrorToastCenter.self) private var errorToastCenter
    @Bindable var runtime: ConnectionRuntime
    let serverName: String

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .errorAlert(
                error: $runtime.lastError,
                source: "Connection",
                serverName: serverName,
                connectionID: runtime.id
            )
            .onChange(of: runtime.moderationNotice?.id, initial: true) { _, _ in
                // The alert itself waits on the page of that server.
                guard let notice = runtime.moderationNotice else { return }
                errorToastCenter.present(ErrorToastPayload(
                    kind: .info, title: notice.title, message: notice.message,
                    source: "Connection", serverName: serverName
                ))
            }
            .onChange(of: runtime.pendingChatInvitation, initial: true) { _, invitation in
                guard let invitation else { return }
                let who = invitation.inviterNick ?? ""
                errorToastCenter.present(ErrorToastPayload(
                    kind: .info,
                    title: NSLocalizedString("Private Chat Invitation", comment: ""),
                    message: who.isEmpty
                        ? NSLocalizedString("You were invited to a private chat.", comment: "")
                        : String(format: NSLocalizedString("%@ invited you to a private chat.", comment: ""), who),
                    source: "Chat", serverName: serverName
                ))
            }
    }
}
#endif
