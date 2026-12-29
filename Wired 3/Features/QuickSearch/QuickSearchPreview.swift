//
//  QuickSearchPreview.swift
//  Wired 3
//
//  The right of the panel: the result chosen, in more detail, plainly. What Return and ⌘Return do
//  is said at the bottom of the panel.
//

import AppKit
import SwiftUI

struct QuickSearchPreview: View {
    let result: QuickSearchResult
    let query: QuickSearchQuery
    let chatContext: (QuickSearchResult.ChatLine) -> [QuickSearchResult.ChatLine]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                details
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .id(result.id)
    }

    private var header: some View {
        VStack(alignment: .center, spacing: 6) {
            QuickSearchIcon(target: result.target, size: 40)
            Text(QuickSearchMatcher.highlighted(result.title, query))
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Text(result.serverName)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var details: some View {
        switch result.target {
        case let .server(_, isConnected, hostname, login):
            facts([(String(localized: "Address"), hostname), (String(localized: "Login"), login),
                   (String(localized: "Status"), isConnected ? String(localized: "Connected") : String(localized: "Disconnected"))])
        case let .person(_, _, _, status, login, _, idle):
            facts([(String(localized: "Status"), status), (String(localized: "Login"), login),
                   (String(localized: "Idle"), idle ? String(localized: "Yes") : "")])
        case let .chat(_, _, isPrivate, topic, userCount):
            facts([(String(localized: "Topic"), topic ?? ""),
                   (String(localized: "Users"), "\(userCount)"),
                   (String(localized: "Kind"), isPrivate ? String(localized: "Private Chat") : String(localized: "Public Chat"))])
        case .chatLine(let line):
            chatLines(line)
        case let .conversation(_, _, messageID, nick, text):
            if messageID != nil {
                said(nick: nick, text: text, date: result.date)
            } else if let excerpt = result.excerpt {
                Text(excerpt).font(.callout).foregroundStyle(.secondary)
            }
        case let .boardPost(_, boardPath, _, _, nick, snippet):
            said(nick: nick, text: snippet, date: result.date)
            Text(boardPath).font(.caption).foregroundStyle(.secondary)
        case .file(_, let item):
            facts([(String(localized: "Path"), item.path),
                   (String(localized: "Kind"), item.type.description),
                   (String(localized: "Size"), item.type.isDirectoryLike ? "" : byteCountFormatter.string(fromByteCount: Int64(item.dataSize))),
                   (String(localized: "Modified"), item.modificationDate?.formatted(date: .abbreviated, time: .shortened) ?? ""),
                   (String(localized: "Comment"), item.comment)])
        }
    }

    private func facts(_ pairs: [(String, String)]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            ForEach(Array(pairs.filter { !$0.1.isEmpty }.enumerated()), id: \.offset) { _, pair in
                GridRow {
                    Text(pair.0).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(QuickSearchMatcher.highlighted(pair.1, query)).textSelection(.enabled)
                }
                .font(.callout)
            }
        }
    }

    private func said(nick: String, text: String, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text([nick, date?.formatted(date: .abbreviated, time: .shortened) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(QuickSearchMatcher.highlighted(text, query))
                .font(.callout)
                .textSelection(.enabled)
        }
    }

    /// The line found, with those around it, dimmed.
    private func chatLines(_ line: QuickSearchResult.ChatLine) -> some View {
        let lines = chatContext(line)
        return VStack(alignment: .leading, spacing: 8) {
            Text(line.chatName).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, other in
                let isFound = other.date == line.date && other.text == line.text
                VStack(alignment: .leading, spacing: 1) {
                    Text(other.nick).font(.caption.weight(.semibold))
                    Text(isFound ? QuickSearchMatcher.highlighted(other.text, query) : AttributedString(other.text))
                        .font(.callout)
                        .lineLimit(isFound ? nil : 2)
                }
                .opacity(isFound ? 1 : 0.5)
            }
        }
    }
}
