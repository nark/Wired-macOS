//
//  ChatHistoryWindow.swift
//  Wired-macOS
//

import SwiftUI
import SwiftData

struct ChatHistoryWindow: View {
    @Environment(\.modelContext) private var modelContext
    @State private var selectedConnectionKey: String?
    @State private var selectedDayKey: String?
    @State private var searchText = ""
    /// The line Search Everywhere asked for.
    @State private var shownEventID: UUID?
    private let navigation = ChatHistoryNavigation.shared

    var body: some View {
        NavigationSplitView {
            ChatHistoryConnectionList(
                selectedConnectionKey: $selectedConnectionKey,
                searchText: searchText
            )
        } content: {
            if let selectedConnectionKey {
                ChatHistoryDayList(
                    connectionKey: selectedConnectionKey,
                    selectedDayKey: $selectedDayKey,
                    searchText: searchText
                )
            } else {
                ContentUnavailableView(
                    "Select a Connection",
                    systemImage: "server.rack",
                    description: Text("Choose a connection to browse its chat history.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } detail: {
            if let selectedConnectionKey, let selectedDayKey {
                ChatHistoryMessagesView(
                    connectionKey: selectedConnectionKey,
                    dayKey: selectedDayKey,
                    searchText: searchText,
                    shownEventID: shownEventID
                )
            } else {
                ContentUnavailableView(
                    "Select a Day",
                    systemImage: "calendar",
                    description: Text("Choose a day to view its messages.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .searchable(text: $searchText, prompt: "Search messages...")
        .wiredSearchFieldFocus()
        .onChange(of: selectedConnectionKey) { _, _ in
            selectedDayKey = nil
        }
        .onChange(of: navigation.request, initial: true) { _, request in
            guard let request else { return }
            navigation.request = nil
            searchText = ""
            selectedConnectionKey = request.connectionKey
            Task { @MainActor in
                // After the change of connection, which forgets the day.
                await Task.yield()
                selectedDayKey = request.dayKey
                shownEventID = request.eventID
            }
        }
    }
}
