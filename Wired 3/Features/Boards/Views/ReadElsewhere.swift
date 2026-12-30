//
//  ReadElsewhere.swift
//  Wired 3
//
//  Says that a board of this server is also read on linked ones, or that what one writes is published on another.
//

import SwiftUI

enum ReadElsewhere {
    /// Beyond three, how many: the names are in the tooltip.
    static let longestList = 3

    static func names(_ servers: [String]) -> String {
        guard servers.count > longestList else { return servers.formatted(.list(type: .and)) }
        return String(format: String(localized: "%lld other servers"), servers.count)
    }

    /// Above the threads.
    static func line(_ servers: [String]) -> String? {
        servers.isEmpty ? nil : String(format: String(localized: "Also read on %@."), names(servers))
    }

    /// Where one writes.
    static func notice(_ servers: [String]) -> String? {
        servers.isEmpty ? nil : String(format: String(localized: "What you write here can also be read on %@."), names(servers))
    }

    static func published(on server: String) -> String {
        String(format: String(localized: "What you write here is published on %@."), server)
    }

    static func tooltip(_ servers: [String]) -> String {
        servers.count > longestList ? servers.joined(separator: "\n") : ""
    }
}

/// In a list, the mark of what linked servers read too.
struct ReadElsewhereMark: View {
    static let symbol = "person.2.fill"
    let servers: [String]

    var body: some View {
        if let line = ReadElsewhere.line(servers) {
            Image(systemName: Self.symbol)
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .accessibilityLabel(line)
                .help([line, ReadElsewhere.tooltip(servers)].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }
}

/// At the bottom of the windows where one writes in a board.
struct ReadElsewhereNotice: View {
    @Environment(ConnectionRuntime.self) private var runtime
    let boardPath: String

    var body: some View {
        let board = runtime.board(path: boardPath), servers = board?.sharedWith ?? []
        if let notice = board?.origin.map(ReadElsewhere.published) ?? ReadElsewhere.notice(servers) {
            Text(notice)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(ReadElsewhere.tooltip(servers))
        }
    }
}

extension ConnectionRuntime {
    /// The servers to show beside a board: a sub-board says it again only if they are not those of the board above.
    func serversToMark(_ board: Board) -> [String] {
        boardsByPath[board.parentPath]?.sharedWith == board.sharedWith ? [] : board.sharedWith
    }
}

extension Board {
    var refusesFiles: String? {
        origin.map { String(format: String(localized: "Files cannot be published on %@."), $0) }
    }
}

/// The button that sends, at the bottom of the same windows.
struct WritingButtons: View {
    @Environment(\.dismiss) private var dismiss

    let title: LocalizedStringKey
    let isSending: Bool
    let canSend: Bool
    let send: () -> Void

    var body: some View {
        // A window closed while it sends would lose the text if the server refuses it.
        Button("Cancel") { dismiss() }
            .keyboardShortcut(.cancelAction)
            .disabled(isSending)
        Button(isSending ? "Sending…" : title, action: send)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(isSending || !canSend)
    }
}

extension View {
    /// The first time one writes in a board of another server.
    func publishConfirmation(_ server: Binding<String?>, publish: @escaping () -> Void) -> some View {
        alert(
            String(format: String(localized: "Publish on %@?"), server.wrappedValue ?? ""),
            isPresented: Binding(get: { server.wrappedValue != nil }, set: { if !$0 { server.wrappedValue = nil } })
        ) {
            Button("Publish", action: publish)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its users will read it under your nickname.")
        }
    }
}
