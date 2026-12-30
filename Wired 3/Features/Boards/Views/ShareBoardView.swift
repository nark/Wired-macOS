//
//  ShareBoardView.swift
//  Wired 3
//
//  The linked servers whose users may read a board or a folder, or are in a public chat.
//

import SwiftUI
import WiredSwift

enum SharedPlace: Identifiable {
    case board(Board), chat(Chat), folder(FileItem)

    @MainActor var id: String {
        switch self {
        case .board(let board): board.path
        case .chat(let chat): "chat-\(chat.id)"
        case .folder(let folder): folder.path
        }
    }

    @MainActor var name: String {
        switch self {
        case .board(let board): board.name
        case .chat(let chat): chat.name
        case .folder(let folder): folder.name
        }
    }
}

struct ShareBoardView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConnectionRuntime.self) private var runtime

    let place: SharedPlace

    @State private var ticked: Set<String> = []
    /// nil until the server has said them.
    @State private var saved: Set<String>?
    @State private var isWritable = false
    @State private var savedWritable = false
    @State private var isPrivate = false
    @State private var privateBoards: [String] = []
    @State private var isSaving = false
    @State private var failure: String?
    /// Why a folder is never shared.
    @State private var refusal: String?

    private var servers: [LinkedServer] { runtime.linkedServers ?? [] }

    private var board: Board? { if case .board(let board) = place { board } else { nil } }

    private var folder: FileItem? { if case .folder(let folder) = place { folder } else { nil } }

    /// The sub-boards, at any depth.
    private func boards(below board: Board) -> [Board] {
        runtime.boardsByPath.values.filter { $0.path.hasPrefix(board.path + "/") }.sorted { $0.path < $1.path }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(format: String(localized: "Share “%@” with linked servers"), place.name)).font(.headline)

            if let refusal {
                Text(refusal).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                choice
            }
        }
        .padding(20)
        .frame(width: 440)
        .task { await load() }
    }

    @ViewBuilder
    private var choice: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(servers) { server in row(for: server) }
        }
        .disabled(saved == nil || isSaving)

        // A folder is only read.
        if folder == nil {
            Toggle("Their users can write", isOn: $isWritable)
                .disabled(saved == nil || isSaving || ticked.isEmpty)
        }

        VStack(alignment: .leading, spacing: 8) {
            Text(explanation)
            if isPrivate {
                Text(folder == nil ? "Not everyone can read this board here: it is shared all the same if you tick a server."
                    : "Not everyone can read this folder here: it is shared all the same if you tick a server.")
            }
            if !privateBoards.isEmpty { Text(Self.leftOutText(privateBoards)) }
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        if let failure {
            Label(failure, systemImage: "exclamationmark.triangle")
        }

        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(ticked.isEmpty && saved?.isEmpty == false ? "Stop Sharing" : "links.share") { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(!hasChanged || isSaving)
        }
    }

    @ViewBuilder
    private func row(for server: LinkedServer) -> some View {
        // A private board is not shared with the one above it.
        let above = isPrivate ? nil : board.flatMap { server.boardSharing($0.path) } ?? folder.flatMap { server.folderSharing($0.path) }
        Toggle(isOn: Binding(
            get: { ticked.contains(server.id) || above != nil },
            set: { isOn in if isOn { ticked.insert(server.id) } else { ticked.remove(server.id) } }
        )) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(server.name)
                Text(verbatim: "· " + (above.map { String(format: String(localized: "already shared with “%@”"), $0) } ?? server.address))
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(above != nil && !ticked.contains(server.id))
    }

    private var hasChanged: Bool {
        saved != nil && (ticked != saved || (isWritable != savedWritable && !ticked.isEmpty))
    }

    private var explanation: String { folder != nil ? folderExplanation : board == nil ? chatExplanation : boardExplanation }

    private var folderExplanation: String {
        guard let only = servers.first, servers.count == 1 else {
            return String(localized: """
                The users of the servers you tick will be able to read and download what this folder contains. Each server \
                decides who, among its users, has access. You can stop sharing at any time.
                """)
        }
        return String(format: String(localized: """
            The users of %1$@ will be able to read and download what this folder contains. %1$@ decides who, among its users, \
            has access. You can stop sharing at any time.
            """), only.name)
    }

    private var chatExplanation: String {
        let names = servers.count == 1 ? servers.first?.name : nil
        switch (names, isWritable) {
        case (let name?, true):
            return String(format: String(localized: """
                The users of %1$@ will be able to come into this chat and talk. %1$@ decides who, among its users, has access. \
                Files stay here. You can stop sharing at any time.
                """), name)
        case (let name?, false):
            return String(format: String(localized: """
                The users of %1$@ will be able to read this chat. %1$@ decides who, among its users, has access. Files stay \
                here. You can stop sharing at any time.
                """), name)
        case (nil, true):
            return String(localized: """
                The users of the servers you tick will be able to come into this chat and talk. Each server decides who, among \
                its users, has access. Files stay here. You can stop sharing at any time.
                """)
        case (nil, false):
            return String(localized: """
                The users of the servers you tick will be able to read this chat. Each server decides who, among its users, \
                has access. Files stay here. You can stop sharing at any time.
                """)
        }
    }

    private var boardExplanation: String {
        guard let only = servers.first, servers.count == 1 else {
            if isWritable {
                return String(localized: """
                    The users of the servers you tick will be able to read this board and its sub-boards, including the posts \
                    already written, to start threads and to reply. Each server decides who, among its users, has access. You \
                    can stop sharing at any time.
                    """)
            }
            return String(localized: """
                The users of the servers you tick will be able to read this board and its sub-boards, including the posts \
                already written. Each server decides who, among its users, can see them. You can stop sharing at any time.
                """)
        }
        if isWritable {
            return String(format: String(localized: """
                The users of %1$@ will be able to read this board and its sub-boards, including the posts already written, to \
                start threads and to reply. %1$@ decides who, among its users, has access. You can stop sharing at any time.
                """), only.name)
        }
        return String(format: String(localized: """
            The users of %1$@ will be able to read this board and its sub-boards, including the posts already written. \
            %1$@ decides who, among its users, can see them. You can stop sharing at any time.
            """), only.name)
    }

    static func leftOutText(_ names: [String]) -> String {
        let list = names.map { String(format: String(localized: "“%@”"), $0) }.formatted(.list(type: .and))
        return String(format: names.count == 1 ? String(localized: "%@, which not everyone can read, stays out.")
            : String(localized: "%@, which not everyone can read, stay out."), list)
    }

    /// The private sub-boards, but those inside another private one: they stay out with it.
    static func leftOut(_ readableByAll: [String: Bool]) -> [String] {
        let hidden = readableByAll.filter { !$0.value }.map(\.key).sorted()
        return hidden.filter { path in !hidden.contains { path.hasPrefix($0 + "/") } }.map { ($0 as NSString).lastPathComponent }
    }

    private func load() async {
        do {
            let shares = try await runtime.shares(of: place)
            ticked = shares.links
            saved = shares.links
            isWritable = shares.writable
            savedWritable = shares.writable
        } catch {
            if refuseIfDenied(error) { return }
            failure = String(localized: "The server did not say with whom this is shared. Close this window and try again.")
        }
        if let folder {
            let readers = await runtime.readers(of: folder)
            isPrivate = readers == .some
            if readers == .dropBox, saved?.isEmpty != false { refusal = Self.dropBoxText }
        }
        guard let board else { return }
        var readable = await runtime.areReadableByAll([board.path] + boards(below: board).map(\.path))
        isPrivate = readable.removeValue(forKey: board.path) == false
        privateBoards = Self.leftOut(readable)
    }

    private static var dropBoxText: String {
        String(localized: "A drop box is never shared: what is put in it is only for those who can open it.")
    }

    private func refuseIfDenied(_ error: Error) -> Bool {
        guard folder != nil, runtime.isRefused(error) else { return false }
        refusal = Self.dropBoxText
        return true
    }

    private func save() {
        isSaving = true
        failure = nil
        Task {
            defer { isSaving = false }
            do {
                try await runtime.setShares(of: place, with: ticked, writable: isWritable)
                dismiss()
            } catch {
                if refuseIfDenied(error) { return }
                failure = LinkedServerError(error) == .linkNotFound ? String(localized: "This server is no longer linked.")
                    : String(localized: "This could not be shared. Try again.")
            }
        }
    }
}
