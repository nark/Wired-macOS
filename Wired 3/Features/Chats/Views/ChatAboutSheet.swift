//
//  ChatAboutSheet.swift
//  Wired-macOS
//
//  The Chat window: where to talk about a thread, a post, a file or a folder, with a few words.
//

import SwiftUI
import WiredSwift

struct ChatAboutSheet: View {
    @Environment(ConnectionRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss

    let item: SharedItem

    private enum Choice: Hashable {
        case publicChat(UInt32), privateChat(UInt32), newPrivateChat, privateMessage
    }

    @State private var choice: Choice = .publicChat(1)
    @State private var invited: [UInt32] = []
    @State private var recipient: UInt32?
    @State private var comment = ""
    @State private var isSending = false
    @FocusState private var commentFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(heading).font(.title3.weight(.semibold))
                Text(item.kind == .file || item.kind == .folder
                     ? "The file is not sent: each person sees it according to their rights."
                     : "The post is not copied: each person sees it according to their rights.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Where").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                destinations
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Your message (optional)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                TextField("", text: $comment, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .focused($commentFocused)
                    .accessibilityLabel(Text("Your message (optional)"))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Preview").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                SharedItemCard(title: item.title, link: item.link, isPreview: true)
            }

            HStack {
                Button("Copy Link") { runtime.copyLink(of: item) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(SharedItem.chatActionTitle) { send() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSend || isSending)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            // The author is the first one asked, when they are here.
            if let author = item.author, let user = others.first(where: { $0.nick == author }) {
                invited = [user.id]
                recipient = user.id
            }
            // The chat it was dropped on, or else the public chat on screen, is the likely one.
            if let id = item.preferredChatID, privateChats.contains(where: { $0.id == id }) {
                choice = .privateChat(id)
            } else if let id = item.preferredChatID ?? runtime.selectedChatID, publicChats.contains(where: { $0.id == id }) {
                choice = .publicChat(id)
            }
            commentFocused = true
        }
    }

    private var heading: String {
        switch item.kind {
        case .thread: String(localized: "Chat About This Thread")
        case .post: String(localized: "Chat About This Post")
        case .file: String(localized: "Chat About This File")
        case .folder: String(localized: "Chat About This Folder")
        }
    }

    private var others: [User] { runtime.otherOnlineUsers }

    private var privateChats: [Chat] { runtime.private_chats.filter(\.joined) }

    /// The public chats the user is in: one can only speak in those. The main one comes first.
    private var publicChats: [Chat] {
        runtime.chats.filter { ($0.joined || $0.id == 1) && $0.canWrite }.sorted { ($0.id == 1 ? 0 : 1, $0.name) < ($1.id == 1 ? 0 : 1, $1.name) }
    }

    @ViewBuilder
    private var destinations: some View {
        Picker("Where", selection: $choice) {
            ForEach(publicChats) { chat in
                Text(chat.id == 1 && publicChats.count == 1 ? String(localized: "Public Chat") : chat.fullName).tag(Choice.publicChat(chat.id))
            }
            ForEach(privateChats) { chat in
                Text(privateChatLabel(chat)).tag(Choice.privateChat(chat.id))
            }
            Text("New private chat with…").tag(Choice.newPrivateChat)
            Text("Private message to…").tag(Choice.privateMessage)
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()

        switch choice {
        case .newPrivateChat:
            HStack(spacing: 6) {
                ForEach(invited, id: \.self) { id in
                    if let user = others.first(where: { $0.id == id }) {
                        Button {
                            invited.removeAll { $0 == id }
                        } label: {
                            Label(user.nick, systemImage: "xmark.circle.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Remove from the invitation")
                    }
                }
                Menu("Invite") {
                    ForEach(others.filter { !invited.contains($0.id) }) { user in
                        Button(user.nick) { invited.append(user.id) }
                    }
                }
                .fixedSize()
                .disabled(others.allSatisfy { invited.contains($0.id) })
            }
            .padding(.leading, 20)
        case .privateMessage:
            Picker("To", selection: $recipient) {
                Text("Choose a user").tag(UInt32?.none)
                ForEach(others) { user in
                    Text(user.nick).tag(UInt32?.some(user.id))
                }
            }
            .fixedSize()
            .padding(.leading, 20)
        default:
            EmptyView()
        }
    }

    private func privateChatLabel(_ chat: Chat) -> String {
        let people = chat.users.filter { $0.id != runtime.userID }.map(\.nick)
        guard !people.isEmpty else { return chat.name }
        return String(format: String(localized: "%@ · private chat with %@"), chat.name, people.joined(separator: ", "))
    }

    private var destination: ChatAboutDestination? {
        switch choice {
        case .publicChat(let id): .publicChat(id)
        case .privateChat(let id): .privateChat(id)
        case .newPrivateChat: invited.isEmpty ? nil : .newPrivateChat(invited)
        case .privateMessage: recipient.map { .privateMessage($0) }
        }
    }

    private var canSend: Bool { destination != nil }

    private func send() {
        guard let destination else { return }
        isSending = true
        Task { @MainActor in
            do {
                try await runtime.send(item, comment: comment, to: destination)
                dismiss()
            } catch {
                isSending = false
                runtime.lastError = error
            }
        }
    }
}
