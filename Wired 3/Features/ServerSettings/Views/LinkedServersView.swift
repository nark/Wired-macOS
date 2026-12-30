//
//  LinkedServersView.swift
//  Wired 3
//
//  Administration › Linked Servers: the servers this one is linked with, what they share, and the
//  invitations not used yet.
//

import SwiftUI
import WiredSwift

struct LinkedServersView: View {
    let runtime: ConnectionRuntime

    @State private var isInviting = false
    @State private var serverToUnlink: LinkedServer?
    @State private var lastError: Error?

    private var servers: [LinkedServer] { runtime.linkedServers ?? [] }

    var body: some View {
        // One container whatever it shows: a window opened on the empty page stays when the list replaces it.
        ZStack { content }
            .task(id: runtime.userID) { await runtime.refreshLinkedServers() }
            .sheet(isPresented: $isInviting) { InviteServerSheet(runtime: runtime) }
            .sheet(isPresented: Binding(
                get: { runtime.invitationToAccept != nil },
                set: { if !$0 { runtime.invitationToAccept = nil } }
            )) {
                AcceptInvitationSheet(runtime: runtime, text: runtime.invitationToAccept ?? "")
                    // Another invitation clicked meanwhile takes its place.
                    .id(runtime.invitationToAccept)
            }
            .confirmationDialog(
                String(format: String(localized: "Unlink %@?"), serverToUnlink?.name ?? ""),
                isPresented: Binding(get: { serverToUnlink != nil }, set: { if !$0 { serverToUnlink = nil } }),
                titleVisibility: .visible,
                presenting: serverToUnlink
            ) { server in
                Button("Unlink", role: .destructive) { perform { try await runtime.unlink(server) } }
            } message: { _ in
                Text("What the two servers share with each other will no longer be shown. No post is deleted.")
            }
            .errorAlert(error: $lastError, source: "Linked Servers", serverName: nil, connectionID: runtime.id)
    }

    @ViewBuilder
    private var content: some View {
        if runtime.linkedServers == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if servers.isEmpty, runtime.pendingInvitations.isEmpty {
            ContentUnavailableView {
                Label("No Linked Servers", systemImage: "link")
            } description: {
                Text("Two linked servers can share boards, public chats and folders with each other.")
            } actions: {
                HStack {
                    acceptButton
                    inviteButton
                }
                .fixedSize()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    acceptButton
                    inviteButton
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

                List {
                    ForEach(servers) { server in
                        LinkedServerRow(
                            server: server,
                            show: { perform { try await runtime.show(server) } },
                            unlink: { serverToUnlink = server }
                        )
                    }
                    if !runtime.pendingInvitations.isEmpty {
                        Section("Pending Invitations") {
                            ForEach(runtime.pendingInvitations) { invitation in
                                PendingInvitationRow(invitation: invitation) {
                                    perform { try await runtime.cancelInvitation(invitation) }
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var inviteButton: some View {
        Button("Invite a Server…") { isInviting = true }
    }

    private var acceptButton: some View {
        Button("Accept an Invitation…") { runtime.invitationToAccept = "" }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                switch LinkedServerError(error) {
                // Done already, by another administrator or by the other server: the list says so.
                case .linkNotFound, .invitationUsed, .invitationExpired, .invitationCancelled: break
                default: lastError = error
                }
            }
        }
    }
}

struct LinkedServerRow: View {
    let server: LinkedServer
    let show: () -> Void
    let unlink: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(server.name).font(.headline)
                        Text(verbatim: "· \(server.address)").foregroundStyle(.secondary)
                    }
                    Text(Self.sharedText(server))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                HStack(spacing: 6) {
                    Circle().fill(stateColor).frame(width: 7, height: 7)
                    Text(stateTitle).foregroundStyle(.secondary)
                }
                Button("Unlink", action: unlink)
            }
            if let explanation {
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if server.waitsToBeShown {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(Self.offerText(server))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("links.show", action: show)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var stateColor: Color {
        switch server.state {
        case .connected: return .green
        case .unreachable: return .secondary
        case .refused, .identityChanged: return .orange
        }
    }

    private var stateTitle: String {
        switch server.state {
        case .connected: return String(localized: "Connected")
        case .unreachable: return String(localized: "Unreachable")
        case .refused: return String(localized: "Link refused")
        case .identityChanged: return String(localized: "Identity changed")
        }
    }

    /// What to do, when there is something to do.
    private var explanation: String? {
        switch server.state {
        case .connected, .unreachable:
            return nil
        case .refused:
            return String(format: String(localized: "%@ refuses the link. Ask its administrator, or unlink it."), server.name)
        case .identityChanged:
            return String(format: String(localized: """
                Another identity answers at the address of %@: the link is suspended. If its administrator expected this \
                change, unlink it, then link it again.
                """), server.name)
        }
    }

    static func sharedText(_ server: LinkedServer) -> String {
        let names = server.sharedBoards + server.sharedChats.map(chatName) + server.sharedFolders.map { folderName(($0 as NSString).lastPathComponent) }
        guard !names.isEmpty else { return String(localized: "Nothing is shared with it yet.") }
        return String(format: String(localized: "Shared with it: %@"), names.joined(separator: ", "))
    }

    /// Among boards.
    private static func chatName(_ name: String) -> String { String(format: String(localized: "%@ (public chat)"), name) }

    private static func folderName(_ name: String) -> String { String(format: String(localized: "%@ (folder)"), name) }

    static func offerText(_ server: LinkedServer) -> String {
        guard server.offeredChats.isEmpty, server.offeredFolderCount == 0 else {
            let names = server.offeredBoards + server.offeredChats.map(chatName) + server.offeredFolders.map(folderName)
            // Until it is back after a restart, how many folders is all that is known.
            guard !names.isEmpty else { return String(format: String(localized: "%1$@ shares %2$lld folders with you."), server.name, server.offeredFolderCount) }
            return String(format: String(localized: "%1$@ shares with you: %2$@."), server.name, names.joined(separator: ", "))
        }
        let names = server.offeredBoards.isEmpty ? "" : " " + server.offeredBoards.joined(separator: ", ")
        // Its sub-boards are not counted: they are not named either.
        let count = server.offeredBoards.isEmpty ? server.offered : server.offeredBoards.count
        let text = count == 1
            ? String(format: String(localized: "%@ shares a board with you:"), server.name)
            : String(format: String(localized: "%1$@ shares %2$lld boards with you:"), server.name, count)
        return names.isEmpty ? text.trimmingCharacters(in: CharacterSet(charactersIn: ": \u{A0}\u{202F}")) + "." : text + names + "."
    }
}

private struct PendingInvitationRow: View {
    let invitation: PendingInvitation
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(String(format: String(localized: "Created on %1$@, expires on %2$@"), Self.text(invitation.created), Self.text(invitation.expires)))
            Spacer(minLength: 12)
            Button("Cancel", action: cancel)
        }
        .padding(.vertical, 6)
    }

    private static func text(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
}

/// The address of this server, as the other one can reach it. The server does not know it itself:
/// the one this user came by is proposed.
private struct OwnAddressField: View {
    @Binding var address: String
    /// The other server is on this network too: a local address does.
    var isLocalFine = false

    static func proposal(for runtime: ConnectionRuntime) -> String { runtime.sharedLinkServer ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Address of this server:")
                TextField("server.example", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
            if let warning {
                Text(warning)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var warning: LocalizedStringKey? {
        guard !address.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let parsed = ServerAddress(address) else { return "Write a name or an IPv4 address, with its port if needed: server.example:4871." }
        return parsed.isLocal && !isLocalFine ? "This address only works on this network: the other server may not reach it." : nil
    }
}

struct InviteServerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let runtime: ConnectionRuntime

    @State private var address: String
    @State private var invitation: NewInvitation?
    @State private var isCreating = false
    @State private var hasFailed = false
    @State private var copied: Copied?

    private enum Copied { case code, link }

    init(runtime: ConnectionRuntime) {
        self.runtime = runtime
        _address = State(initialValue: OwnAddressField.proposal(for: runtime))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("links.invite.title").font(.headline)
            if let invitation {
                created(invitation)
            } else {
                Text("The other server will use this address to reach yours.")
                    .foregroundStyle(.secondary)
                OwnAddressField(address: $address)
                if hasFailed {
                    Text("The invitation could not be created. Try again.").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Continue") { create() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isCreating || ServerAddress(address) == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    @ViewBuilder
    private func created(_ invitation: NewInvitation) -> some View {
        Text("Send this code to the administrator of the other server. They paste it in Linked Servers › Accept an Invitation, and the two servers are linked.")
            .fixedSize(horizontal: false, vertical: true)
        Text(invitation.code)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .truncationMode(.middle)
            .textSelection(.enabled)
        HStack {
            Button(copied == .code ? "links.copied" : "Copy Code") { copy(invitation.code, as: .code) }
            Button(copied == .link ? "links.copied" : "Copy as Link") { copy(invitation.url, as: .link) }
        }
        Text("It is shown only once, and is valid for 24 hours, for a single server. Linking shares nothing yet: you choose the boards afterwards.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("links.done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func copy(_ text: String, as what: Copied) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = what
    }

    private func create() {
        guard let address = ServerAddress(address) else { return }
        isCreating = true
        hasFailed = false
        Task {
            defer { isCreating = false }
            do { invitation = try await runtime.createInvitation(address: address) } catch { hasFailed = true }
        }
    }
}

/// Goes on when its window is closed: the other server may take minutes to answer.
@MainActor
@Observable
final class InvitationAcceptance {
    private(set) var isLinking = false
    private(set) var failure: String?
    /// Its sheet is on screen; otherwise a failure is said like any other error of the server.
    @ObservationIgnored var isAttended = true

    func accept(_ invitation: ServerInvitation, address: ServerAddress, on runtime: ConnectionRuntime) async -> Bool {
        isLinking = true
        failure = nil
        defer { isLinking = false }
        do {
            try await runtime.acceptInvitation(invitation.code, address: address)
            return true
        } catch {
            let sentence = LinkedServerError(error)?.sentence(for: invitation, ownAddress: address.description)
                ?? String(localized: "The link could not be made. Try again.")
            failure = sentence
            if !isAttended { runtime.lastError = WiredError(withTitle: String(localized: "Linked Servers"), message: sentence) }
            return false
        }
    }
}

struct AcceptInvitationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let runtime: ConnectionRuntime

    @State private var text: String
    @State private var address: String
    @State private var showsDetails = false
    @State private var acceptance = InvitationAcceptance()

    init(runtime: ConnectionRuntime, text: String) {
        self.runtime = runtime
        _text = State(initialValue: text)
        _address = State(initialValue: OwnAddressField.proposal(for: runtime))
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var invitation: ServerInvitation? { ServerInvitation(trimmed) }

    /// Pasted on the server that made it.
    private func isOwn(_ invitation: ServerInvitation) -> Bool {
        runtime.pendingInvitations.contains { $0.id == invitation.number.uuidString.uppercased() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.headline)

            if let invitation, !isOwn(invitation) {
                // What the code says takes its place.
                details(of: invitation)
            } else {
                TextField("Paste the code or the link you received", text: $text, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(2...3)
                    .autocorrectionDisabled()
                if invitation != nil {
                    Text("This invitation comes from this server: send it to the administrator of the other one.")
                        .foregroundStyle(.secondary)
                } else if !trimmed.isEmpty {
                    Text("This code is incomplete or damaged. Copy it again in full.")
                        .foregroundStyle(.secondary)
                }
            }

            if let failure = acceptance.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if acceptance.isLinking {
                    ProgressView().controlSize(.small)
                    Text("Linking… This can take a minute or two.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // Closing does not stop what is under way.
                Button(acceptance.isLinking ? "Close" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("links.link") { accept() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAccept)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onDisappear { acceptance.isAttended = false }
    }

    private var title: String {
        guard let invitation, !isOwn(invitation) else { return String(localized: "links.accept.title", defaultValue: "Accept an Invitation") }
        let own = runtime.serverInfo?.serverName ?? ""
        return String(format: String(localized: "Link %1$@ to %2$@?"), own, invitation.serverName)
    }

    @ViewBuilder
    private func details(of invitation: ServerInvitation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(invitation.serverName).bold()
                Text(verbatim: "· \(invitation.address)").foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("Identity verified by the invitation", systemImage: "checkmark.shield")
                    .foregroundStyle(.secondary)
                Button("links.details") { showsDetails.toggle() }.buttonStyle(.link)
            }
            .font(.callout)
            if showsDetails {
                Text(verbatim: "\(invitation.fingerprints.identity)\n\(invitation.fingerprints.postQuantum)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Text(String(format: String(localized: """
            What %1$@ shares will appear to your users, under “Shared by %1$@”. You can unlink at any time.
            """), invitation.serverName))
            .fixedSize(horizontal: false, vertical: true)
        OwnAddressField(address: $address, isLocalFine: invitation.address.isLocal)
            .disabled(acceptance.isLinking)
    }

    private var canAccept: Bool {
        guard let invitation, !acceptance.isLinking else { return false }
        return !isOwn(invitation) && ServerAddress(address) != nil
    }

    private func accept() {
        guard let invitation, let address = ServerAddress(address) else { return }
        Task {
            if await acceptance.accept(invitation, address: address, on: runtime), acceptance.isAttended { dismiss() }
        }
    }
}

/// An invitation clicked in a page, a mail or a chat: shown on a server this user administers.
@MainActor
enum InvitationOpener {
    static func open(_ url: URL, with controller: ConnectionController) {
        let text = url.absoluteString
        let origin = ServerInvitation(text)?.address.description
        // Not on the server that invites, which would only refuse it.
        let runtimes = controller.runtimesThatCanLink.filter { $0.sharedLinkServer.flatMap { ServerAddress($0) }?.description != origin }
        if let only = runtimes.first, runtimes.count == 1 {
            controller.showInvitation(text, on: only)
        } else if runtimes.isEmpty {
            let alert = NSAlert()
            alert.messageText = String(localized: "This link invites a server you administer.")
            alert.informativeText = String(localized: "Connect to it with an administrator account, then open the link again. It must run Wired 3.6 or later.")
            alert.runModal()
        } else if let chosen = choose(among: runtimes, controller, inviter: ServerInvitation(text)?.serverName) {
            controller.showInvitation(text, on: chosen)
        }
    }

    private static func choose(among runtimes: [ConnectionRuntime], _ controller: ConnectionController, inviter: String?) -> ConnectionRuntime? {
        let alert = NSAlert()
        alert.messageText = inviter.map { String(format: String(localized: "Which server do you want to link to %@?"), $0) }
            ?? String(localized: "Which server is this invitation for?")
        let choice = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 230, height: 26))
        for runtime in runtimes {
            // Added one by one through the menu: two servers may have the same name.
            choice.menu?.addItem(NSMenuItem(title: controller.runtimeDisplayName(runtime), action: nil, keyEquivalent: ""))
        }
        if let active = runtimes.firstIndex(where: { $0.id == controller.activeConnectionID }) { choice.selectItem(at: active) }
        alert.accessoryView = choice
        alert.addButton(withTitle: String(localized: "Continue"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn, runtimes.indices.contains(choice.indexOfSelectedItem) else { return nil }
        return runtimes[choice.indexOfSelectedItem]
    }
}
