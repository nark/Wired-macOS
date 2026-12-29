//
//  QuickSearchView.swift
//  Wired 3
//
//  The panel of Search Everywhere: one big field, the sections as a line of words, plain rows,
//  and a sober preview of the one chosen. The panel's glass shows through everything.
//

import AppKit
import SwiftUI

struct QuickSearchView: View {
    @Bindable var model: QuickSearchPanelModel
    @FocusState private var fieldFocused: Bool

    private var engine: QuickSearchEngine { model.engine }
    private var query: QuickSearchQuery { engine.answeredQuery ?? engine.query }
    /// Several servers searched: each result says which.
    private var namesServers: Bool { engine.servers.count > 1 && engine.onlyServer == nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.isShowingRecents {
                hairline
                recents
            } else if !engine.query.isSearchable {
                hairline
                hint(String(localized: "quicksearch.type_more", defaultValue: "Type at least two letters."))
            } else {
                sections
                hairline
                HStack(spacing: 0) {
                    resultsList
                        .frame(minWidth: 300, maxWidth: .infinity)
                    if let result = model.selectedResult {
                        Rectangle().fill(.primary.opacity(0.08)).frame(width: 1)
                        QuickSearchPreview(result: result, query: query, chatContext: model.chatContext)
                            .frame(width: 250)
                    }
                }
            }
            footer
        }
        .frame(minWidth: 600, minHeight: 280)
        .onChange(of: model.shownToken, initial: true) { _, _ in fieldFocused = true }
    }

    private var hairline: some View {
        Rectangle().fill(.primary.opacity(0.08)).frame(height: 1)
    }

    // MARK: - Field

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "quicksearch.placeholder", defaultValue: "Search chats, messages, boards, files, people…"),
                      text: Binding(get: { engine.text }, set: { engine.text = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 24, weight: .light))
                .focused($fieldFocused)
                .accessibilityLabel(String(localized: "Search Everywhere"))
            if engine.results.isWaitingForAny {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Searching…"))
            }
            serverFilter
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var serverFilter: some View {
        if engine.servers.count > 1 {
            Menu {
                Button(String(localized: "quicksearch.all_servers", defaultValue: "All Servers")) { pickServer(nil) }
                Divider()
                ForEach(engine.servers) { server in
                    Button(server.name) { pickServer(server.id) }
                }
            } label: {
                Text(engine.servers.first { $0.id == engine.onlyServer }?.name
                     ?? String(localized: "quicksearch.all_servers", defaultValue: "All Servers"))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(.secondary)
            .accessibilityLabel(String(localized: "quicksearch.server_filter", defaultValue: "Server"))
        }
    }

    private func pickServer(_ id: UUID?) {
        engine.onlyServer = id
        model.selectedID = nil
    }

    // MARK: - Sections, as a line of words

    private var sections: some View {
        HStack(spacing: 14) {
            sectionWord(nil, title: String(localized: "quicksearch.all_sections", defaultValue: "All"),
                        count: QuickSearchSection.allCases.reduce(0) { $0 + engine.results.results(in: $1, server: engine.onlyServer).count },
                        waiting: false, key: 0)
            ForEach(QuickSearchSection.allCases) { section in
                sectionWord(section, title: section.title,
                            count: engine.results.results(in: section, server: engine.onlyServer).count,
                            waiting: engine.results.isWaiting(section), key: section.rawValue + 1)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private func sectionWord(_ section: QuickSearchSection?, title: String, count: Int, waiting: Bool, key: Int) -> some View {
        let isOn = engine.onlySection == section
        return Button {
            engine.onlySection = section
            model.selectedID = nil
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .fontWeight(isOn ? .semibold : .regular)
                if waiting {
                    ProgressView().controlSize(.mini)
                } else if section != nil, count > 0 {
                    Text("\(count)").foregroundStyle(.tertiary).monospacedDigit()
                }
            }
            .foregroundStyle(isOn ? Color.accentColor : count == 0 && section != nil && !waiting ? Color.secondary.opacity(0.6) : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("⌘\(key)")
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - Results

    private var resultsList: some View {
        let layout = model.layout
        let selected = model.selectedRow?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(layout.groups, id: \.section) { group in
                        if engine.onlySection == nil {
                            Text(group.section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.top, 10)
                                .padding(.bottom, 3)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(group.rows) { row in
                            rowView(row, isSelected: row.id == selected)
                                .id(row.id)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if layout.groups.isEmpty && !engine.results.isWaitingForAny {
                    hint(String(localized: "quicksearch.no_results", defaultValue: "No results"))
                }
            }
            .onChange(of: selected) { _, id in
                guard let id else { return }
                proxy.scrollTo(id)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: QuickSearchRow, isSelected: Bool) -> some View {
        switch row {
        case .result(let result):
            QuickSearchResultRow(result: result, query: query, showsServer: namesServers, isSelected: isSelected)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.open(result) }
                .simultaneousGesture(TapGesture().onEnded { model.selectedID = row.id })
        case .showAll(let section, let count):
            Button {
                engine.onlySection = section
                model.selectedID = nil
            } label: {
                Text(String(format: String(localized: "quicksearch.show_all", defaultValue: "Show all %d"), count))
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(isSelected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Recent searches

    private var recents: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.recents.isEmpty {
                hint(String(localized: "quicksearch.empty",
                            defaultValue: "Search every connected server at once: chats, private messages, boards, files, people, favorites."))
            } else {
                HStack {
                    Text("quicksearch.recent", comment: "Search Everywhere: the recent searches")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(String(localized: "Clear")) { model.clearRecents() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                ForEach(Array(model.recents.enumerated()), id: \.offset) { index, text in
                    Button { model.useRecent(text) } label: {
                        Label(text, systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(model.selectedRecent == index ? Color.accentColor.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer: what Return and ⌘Return do, clickable

    @ViewBuilder
    private var footer: some View {
        if let result = model.selectedResult, !model.isShowingRecents, engine.query.isSearchable {
            HStack(spacing: 16) {
                Spacer()
                if let secondary = QuickSearchActions.secondaryTitle(of: result.target) {
                    keyButton("⌘↩", secondary) { model.open(result, secondary: true) }
                }
                keyButton("↩", QuickSearchActions.primaryTitle(of: result.target)) { model.open(result) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
    }

    private func keyButton(_ key: String, _ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(text)
                Text(key).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
    }
}

// MARK: - A result: a title, one short line

struct QuickSearchResultRow: View {
    let result: QuickSearchResult
    let query: QuickSearchQuery
    let showsServer: Bool
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            QuickSearchIcon(target: result.target, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(QuickSearchMatcher.highlighted(primary, query))
                    .lineLimit(1)
                if !secondary.isEmpty {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(QuickSearchActions.primaryTitle(of: result.target))
    }

    /// What was found: the line said for a chat or a message, the title otherwise.
    private var primary: String {
        switch result.target {
        case .chatLine, .conversation(_, _, .some, _, _): return result.excerpt ?? result.title
        default: return result.title
        }
    }

    /// Who and where, short; the server when there are several; the date.
    private var secondary: String {
        var parts: [String]
        switch result.target {
        case .chatLine, .conversation(_, _, .some, _, _): parts = [result.title, result.subtitle]
        default: parts = [result.subtitle]
        }
        if showsServer, result.section != .servers, !parts.contains(result.serverName) { parts.append(result.serverName) }
        if let date = result.date { parts.append(date.formatted(.dateTime.day().month(.abbreviated).hour().minute())) }
        var seen = Set<String>()
        return parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: " · ")
    }
}

struct QuickSearchIcon: View {
    let target: QuickSearchResult.Target
    let size: CGFloat

    var body: some View {
        Group {
            switch target {
            case .person(_, _, _, _, _, let icon, let idle):
                if let image = Image(data: icon) {
                    image.resizable().scaledToFit().opacity(idle ? 0.6 : 1)
                } else {
                    symbol("person.crop.circle")
                }
            case .file(_, let item):
                Image(nsImage: remoteItemIconImage(for: item, size: size))
                    .resizable()
            case .server(_, let isConnected, _, _):
                symbol(isConnected ? "server.rack" : "star")
            case .chat(_, _, let isPrivate, _, _):
                symbol(isPrivate ? "lock" : "bubble.left.and.bubble.right")
            case .chatLine:
                symbol("text.bubble")
            case .conversation:
                symbol("envelope")
            case .boardPost(_, _, _, let post, _, _):
                symbol(post == nil ? "doc.text" : "arrowshape.turn.up.left")
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.62))
            .foregroundStyle(.secondary)
    }
}
