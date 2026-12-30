//
//  ReadElsewhere.swift
//  Wired 3
//
//  Says that a board of this server is also read on linked ones.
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

    static func tooltip(_ servers: [String]) -> String {
        servers.count > longestList ? servers.joined(separator: "\n") : ""
    }
}

/// At the bottom of the windows where one writes in a board.
struct ReadElsewhereNotice: View {
    @Environment(ConnectionRuntime.self) private var runtime
    let boardPath: String

    var body: some View {
        let servers = runtime.board(path: boardPath)?.sharedWith ?? []
        if let notice = ReadElsewhere.notice(servers) {
            Text(notice)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(ReadElsewhere.tooltip(servers))
        }
    }
}
