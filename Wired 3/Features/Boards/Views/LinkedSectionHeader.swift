//
//  LinkedSectionHeader.swift
//  Wired 3
//
//  The title of what a linked server shares, the same above its boards and above its chats.
//

import SwiftUI

struct LinkedSectionHeader<Items: View>: View {
    let title: String
    let isOpen: Bool
    let isAvailable: Bool
    let mentions: Int
    let unread: Int
    /// Whether the menu is worth a button.
    let hasMenu: Bool
    let toggle: () -> Void
    @ViewBuilder let menu: Items

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Text(title).textCase(.uppercase).lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))

            Spacer(minLength: 8)

            if !isOpen {
                MentionBadge(count: mentions)
                UnreadCountBadge(count: unread)
            }
            if hasMenu {
                Menu { menu } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More")
            }
        }
        .opacity(isAvailable ? 1 : 0.45)
        .contentShape(Rectangle())
        .contextMenu { menu }
    }
}

extension View {
    /// Before what a linked server shares, boards and chats, goes from the lists of everybody.
    func stopShowingConfirmation<Item>(_ item: Binding<Item?>, title: @escaping (Item) -> String, hide: @escaping (Item) -> Void) -> some View {
        confirmationDialog(
            "Stop showing what this server shares?",
            isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: item.wrappedValue
        ) { item in
            Button("Stop Showing") { hide(item) }
        } message: { item in
            Text(String(format: String(localized: """
                “%@” will no longer appear for the users of this server, neither its boards, its chats nor its folders. You can \
                show it again in Administration › Linked Servers.
                """), title(item)))
        }
    }
}
