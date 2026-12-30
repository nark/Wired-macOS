//
//  ChatUsersList.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 27/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI

// MARK: - Moderation helpers

enum UserModerationActionKind: String {
    case disconnect
    case kick
    case ban

    var title: String {
        switch self {
        case .disconnect: return "Disconnect User"
        case .kick: return "Kick User"
        case .ban: return "Ban User"
        }
    }

    var buttonTitle: String {
        switch self {
        case .disconnect: return "Disconnect"
        case .kick: return "Kick"
        case .ban: return "Ban"
        }
    }

    /// What the action does, said before it is done, so that nobody is surprised by it.
    var explanation: LocalizedStringKey {
        switch self {
        case .disconnect:
            return "Closes the connection of this person. They can connect again at once."
        case .kick:
            return "Removes this person from the chat. They stay connected and may join it again."
        case .ban:
            return "Disconnects this person and refuses their address until the ban ends. You can lift it in Administration › Bans."
        }
    }

    /// Somebody of a linked server is only in the chats.
    func explanation(from origin: String?) -> LocalizedStringKey {
        guard self == .ban, origin != nil else { return explanation }
        return "Removes this person from the shared chats until the ban ends. You can lift it in Administration › Bans."
    }
}

struct UserModerationSheet: Identifiable {
    let kind: UserModerationActionKind
    let userID: UInt32
    let nick: String
    /// The chat a kick removes the person from: the public chat, 1, from the monitor.
    let chatID: UInt32
    /// The linked server they are of.
    var origin: String?

    @MainActor
    init(kind: UserModerationActionKind, user: User, chatID: UInt32) {
        self.init(kind: kind, userID: user.id, nick: user.name, chatID: chatID)
        origin = user.origin
    }

    init(kind: UserModerationActionKind, userID: UInt32, nick: String, chatID: UInt32) {
        self.kind = kind
        self.userID = userID
        self.nick = nick
        self.chatID = chatID
    }

    var id: String {
        "\(kind.rawValue)-\(chatID)-\(userID)"
    }
}

/// How long a ban lasts, chosen among usual lengths or up to a date.
enum BanDuration: String, CaseIterable, Identifiable {
    case hour, day, week, permanent, until

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .hour: return "1 Hour"
        case .day: return "1 Day"
        case .week: return "1 Week"
        case .permanent: return "Permanently"
        case .until: return "Until…"
        }
    }

    func expirationDate(from now: Date, until date: Date) -> Date? {
        switch self {
        case .hour: return now.addingTimeInterval(3600)
        case .day: return now.addingTimeInterval(86_400)
        case .week: return now.addingTimeInterval(7 * 86_400)
        case .permanent: return nil
        case .until: return date
        }
    }
}

// MARK: - View

struct ChatUsersList: View {
    @Environment(ConnectionRuntime.self) private var runtime
    @State private var selectedOnlineID: UInt32?
    @State private var selectedOfflineLogin: String?
    @State private var infosAskedHere = false
    @State private var moderationSheet: UserModerationSheet?
    @State private var moderationError: Error?

    var chat: Chat

    private var offlineUsers: [OfflineUser] {
        // Hide the panel entirely if the user lost the privilege mid-session;
        // the server stops pushing entries but the cached list stays in memory
        // until the privileges-update handler clears it.
        guard runtime.hasPrivilege("wired.account.user.list_offline_users") else {
            return []
        }
        // Absent accounts belong to the server, not to a private chat between a few people.
        guard !chat.isPrivate else { return [] }
        // Prefer matching by login (precise) but fall back to nick: user_join
        // broadcasts include the nick but not the login (the wired.user.info
        // collection deliberately omits login to avoid leaking auth credentials),
        // so login on chat.users is empty for users we never queried via
        // get_info. Nick covers the common case of a user reconnecting with a
        // stable nick; collisions or post-disconnect nick changes are rare
        // enough that a temporary duplicate row is acceptable.
        let onlineLogins = Set(chat.users.compactMap { $0.login.isEmpty ? nil : $0.login })
        let onlineNicks = Set(chat.users.filter { $0.origin == nil }.map { $0.nick }.filter { !$0.isEmpty })
        return runtime.offlineUsers.filter { offline in
            !onlineLogins.contains(offline.login) && !onlineNicks.contains(offline.nick)
        }
    }

    private var selectedOnlineUser: User? {
        guard let id = selectedOnlineID else { return nil }
        return chat.users.first(where: { $0.id == id })
    }

    private func openPrivateMessage(for selection: Set<UInt32>) {
        guard let id = selection.first,
              let user = chat.users.first(where: { $0.id == id }) else { return }
        guard runtime.hasPrivilege("wired.account.message.send_messages"),
              user.id != runtime.userID, user.origin == nil, !runtime.isHidden(user) else { return }
        _ = runtime.openPrivateMessageConversation(with: user)
    }

    private func openOfflinePrivateMessage(login: String) {
        guard runtime.hasPrivilege("wired.account.message.send_offline_messages") else { return }
        guard let offlineUser = runtime.offlineUsers.first(where: { $0.login == login }), !runtime.isHidden(offlineUser) else { return }
        _ = runtime.openOfflineMessageConversation(with: offlineUser)
    }

    private func canModerate(_ user: User?) -> Bool {
        guard let user else { return false }
        return user.id != runtime.userID
    }

    private func canKick(_ user: User?) -> Bool {
        guard let user, canModerate(user) else { return false }
        // In the chat of another server, it is done there.
        return chat.origin == nil && (chat.isPrivate || runtime.hasPrivilege("wired.account.chat.kick_users"))
    }

    private func canDisconnect(_ user: User?) -> Bool {
        guard let user, canModerate(user) else { return false }
        return runtime.hasPrivilege("wired.account.user.disconnect_users")
    }

    private func canBan(_ user: User?) -> Bool {
        guard let user, canModerate(user) else { return false }
        return (user.origin == nil || chat.origin == nil) && runtime.hasPrivilege("wired.account.user.ban_users")
    }

    var body: some View {
        @Bindable var runtime = runtime

        Group {
#if os(macOS)
            if offlineUsers.isEmpty {
                onlineList
            } else {
                VSplitView {
                    onlineList
                        .frame(minHeight: 60)
                    offlineList
                        .frame(minHeight: 40)
                }
            }
#else
            List {
                ForEach(chat.users) { user in
                    UserListRowView(user: user)
                        .environment(runtime)
                }
            }
#endif
        }
        .popover(isPresented: Binding(
            // Only the window where the infos were asked for shows them.
            get: { runtime.showInfos && infosAskedHere },
            set: { shown in
                runtime.showInfos = shown
                if !shown { infosAskedHere = false }
            }
        )) {
            if let user = chat.users.first(where: { u in u.id == Int(runtime.showInfosUserID) }) {
                UserInfosView(user: user)
                    .environment(runtime)
            }
        }
        .sheet(item: $moderationSheet) { sheet in
            UserModerationSheetView(
                runtime: runtime,
                sheet: sheet
            ) {
                moderationSheet = nil
            } onError: { error in
                moderationError = error
            }
        }
        .errorAlert(
            error: $moderationError,
            source: "Chat Moderation",
            serverName: nil,
            connectionID: runtime.id
        )
    }

    // MARK: - Sub-views

    @ViewBuilder
    private var onlineList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Online")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                Spacer()
            }
            .background(.bar)

            List(selection: $selectedOnlineID) {
                ForEach(chat.usersInOrder) { user in
                    UserListRowView(user: user, isHidden: runtime.isHidden(user))
                        .environment(runtime)
                        .tag(user.id)
                }
            }
            .contextMenu(forSelectionType: UInt32.self) { selection in
                let user = selection.first.flatMap { id in chat.users.first(where: { $0.id == id }) }

                Button("Get Infos") {
                    guard let user else { return }
                    infosAskedHere = true
                    runtime.getUserInfo(user.id)
                }
                .disabled(!runtime.hasPrivilege("wired.account.user.get_info") || user == nil)

                if user?.origin == nil {
                    Divider()

                    Button("Send Private Message") {
                        openPrivateMessage(for: selection)
                    }
                    .disabled({
                        guard let user else { return true }
                        return !runtime.hasPrivilege("wired.account.message.send_messages")
                            || user.id == runtime.userID || runtime.isHidden(user)
                    }())

                    Button("Invite to Private Chat") {
                        guard let user else { return }
                        Task {
                            do {
                                if chat.isPrivate {
                                    try await runtime.inviteUserToPrivateChat(userID: user.id, chatID: chat.id)
                                } else {
                                    try await runtime.createPrivateChat(inviting: user.id)
                                }
                            } catch {
                                runtime.lastError = error
                            }
                        }
                    }
                    .disabled({
                        guard let user else { return true }
                        return !runtime.hasPrivilege("wired.account.chat.create_chats")
                            || user.id == runtime.userID || runtime.isHidden(user)
                    }())
                }

                if let user { PersonMenuItems(.user(user), hasItemsBefore: true) }

                if let user, user.origin == nil || chat.origin == nil {
                    Divider()

                    if user.origin == nil {
                        Button("Disconnect") { moderationSheet = UserModerationSheet(kind: .disconnect, user: user, chatID: chat.id) }
                            .disabled(!canDisconnect(user))
                    }

                    Button("Kick") { moderationSheet = UserModerationSheet(kind: .kick, user: user, chatID: chat.id) }
                        .disabled(!canKick(user))

                    Button("Ban") { moderationSheet = UserModerationSheet(kind: .ban, user: user, chatID: chat.id) }
                        .disabled(!canBan(user))
                }
            } primaryAction: { selection in
                openPrivateMessage(for: selection)
            }
        }
    }

    @ViewBuilder
    private var offlineList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Offline")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                Spacer()
            }
            .background(.bar)

            List(selection: $selectedOfflineLogin) {
                ForEach(offlineUsers) { offlineUser in
                    HStack {
                        Text(offlineUser.nick)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .opacity(runtime.isHidden(offlineUser) ? 0.5 : 1)
                        if runtime.isHidden(offlineUser) { HiddenMark() }
                    }
                        .tag(offlineUser.login)
                }
            }
            .contextMenu(forSelectionType: String.self) { selection in
                let user = selection.first.flatMap { login in runtime.offlineUsers.first { $0.login == login } }

                Button("Send Private Message") {
                    guard let login = selection.first else { return }
                    openOfflinePrivateMessage(login: login)
                }
                .disabled(!runtime.hasPrivilege("wired.account.message.send_offline_messages")
                          || user.map { runtime.isHidden($0) } ?? true)

                if let user { PersonMenuItems(.offlineUser(user), hasItemsBefore: true) }
            } primaryAction: { selection in
                guard let login = selection.first else { return }
                openOfflinePrivateMessage(login: login)
            }
        }
        .errorAlert(
            error: $moderationError,
            source: "Chat Moderation",
            serverName: nil,
            connectionID: runtime.id
        )
    }
}

// MARK: - Moderation sheet view

struct UserModerationSheetView: View {
    let runtime: ConnectionRuntime
    let sheet: UserModerationSheet
    let onDismiss: () -> Void
    let onError: (Error) -> Void

    @State private var reason: String = ""
    @State private var duration: BanDuration = .day
    @State private var expirationDate = Date().addingTimeInterval(3600)
    @State private var isSubmitting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedStringKey(sheet.kind.title))
                .font(.title3.weight(.semibold))

            Text(sheet.nick)
                .font(.headline)

            Text(sheet.kind.explanation(from: sheet.origin))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                Text("Message")
                    .font(.headline)

                TextField("Optional message", text: $reason, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(3...6)
                Text("The person sees this message.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if sheet.kind == .ban {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Duration")
                        .font(.headline)

                    Picker("Duration", selection: $duration) {
                        ForEach(BanDuration.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if duration == .until {
                        DatePicker(
                            "Expiration date",
                            selection: $expirationDate,
                            in: Date()...,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .datePickerStyle(.graphical)
                    }
                }
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    onDismiss()
                }
                .disabled(isSubmitting)

                Button(LocalizedStringKey(sheet.kind.buttonTitle), role: sheet.kind == .ban ? .destructive : nil) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSubmitting)
            }
        }
        .padding(20)
        .frame(minWidth: 360, idealWidth: 420)
    }

    private func submit() {
        guard !isSubmitting else { return }

        isSubmitting = true

        Task {
            do {
                switch sheet.kind {
                case .disconnect:
                    try await runtime.disconnectUser(userID: sheet.userID, reason: reason)
                case .kick:
                    try await runtime.kickUser(chatID: sheet.chatID, userID: sheet.userID, reason: reason)
                case .ban:
                    try await runtime.banUser(
                        userID: sheet.userID,
                        reason: reason,
                        expirationDate: duration.expirationDate(from: Date(), until: expirationDate)
                    )
                }

                await MainActor.run {
                    isSubmitting = false
                    onDismiss()
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    onError(error)
                }
            }
        }
    }
}
