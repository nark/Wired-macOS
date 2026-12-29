//
//  QuickSearchView.swift
//  Wired 3
//
//  The panel of Search Everywhere: the field, the sections with their counts, the results, and a
//  preview of the one chosen.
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
            Divider()
            if model.isShowingRecents {
                recents
            } else if !engine.query.isSearchable {
                hint(String(localized: "quicksearch.type_more", defaultValue: "Type at least two letters."))
            } else {
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 168)
                    Divider()
                    resultsList
                        .frame(minWidth: 280, maxWidth: .infinity)
                    Divider()
                    QuickSearchPreview(result: model.selectedResult, query: query, chatContext: model.chatContext,
                                       open: { model.open($0) }, openSecondary: { model.open($0, secondary: true) })
                        .frame(width: 260)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 300)
        .background(.regularMaterial)
        .onChange(of: model.shownToken, initial: true) { _, _ in fieldFocused = true }
    }

    // MARK: - Field

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "quicksearch.placeholder", defaultValue: "Search chats, messages, boards, files, people…"),
                      text: Binding(get: { engine.text }, set: { engine.text = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 22))
                .focused($fieldFocused)
                .accessibilityLabel(String(localized: "Search Everywhere"))
            if engine.results.isWaitingForAny {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Searching…"))
            }
            serverFilter
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var serverFilter: some View {
        if engine.servers.count > 1 {
            Picker(selection: Binding(get: { engine.onlyServer }, set: { engine.onlyServer = $0; model.selectedID = nil })) {
                Text("quicksearch.all_servers", comment: "Search Everywhere: the server filter").tag(UUID?.none)
                Divider()
                ForEach(engine.servers) { server in
                    Text(server.name).tag(UUID?.some(server.id))
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityLabel(String(localized: "quicksearch.server_filter", defaultValue: "Server"))
        }
    }

    // MARK: - Sections

    private var sidebar: some View {
        List {
            sidebarRow(nil, title: String(localized: "quicksearch.all_sections", defaultValue: "All"), image: "square.grid.2x2",
                       count: QuickSearchSection.allCases.reduce(0) { $0 + engine.results.results(in: $1, server: engine.onlyServer).count },
                       waiting: engine.results.isWaitingForAny, key: "0")
            ForEach(QuickSearchSection.allCases) { section in
                sidebarRow(section, title: section.title, image: section.systemImage,
                           count: engine.results.results(in: section, server: engine.onlyServer).count,
                           waiting: engine.results.isWaiting(section), key: "\(section.rawValue + 1)")
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    private func sidebarRow(_ section: QuickSearchSection?, title: String, image: String, count: Int, waiting: Bool, key: String) -> some View {
        let isOn = engine.onlySection == section
        return Button {
            engine.onlySection = section
            model.selectedID = nil
        } label: {
            HStack(spacing: 6) {
                Label(title, systemImage: image)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if waiting {
                    ProgressView().controlSize(.mini)
                } else if count > 0 {
                    Text("\(count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(isOn ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .opacity(count == 0 && !waiting && section != nil ? 0.55 : 1)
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
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(layout.groups, id: \.section) { group in
                        Section {
                            ForEach(group.rows) { row in
                                rowView(row, isSelected: row.id == selected)
                                    .id(row.id)
                            }
                        } header: {
                            sectionHeader(group.section)
                        }
                    }
                    ForEach(emptySections, id: \.self) { section in
                        Text(String(format: String(localized: "quicksearch.nothing_in", defaultValue: "Nothing in %@"), section.title))
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 2)
                    }
                }
                .padding(8)
            }
            .overlay {
                if layout.groups.isEmpty && !engine.results.isWaitingForAny {
                    hint(String(localized: "quicksearch.no_results", defaultValue: "No results"))
                }
            }
            .onChange(of: selected) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(id) }
            }
        }
    }

    /// The sections searched that found nothing: said, rather than left out without a word.
    private var emptySections: [QuickSearchSection] {
        let sections = engine.onlySection.map { [$0] } ?? QuickSearchSection.allCases
        return sections.filter { section in
            engine.results.results(in: section, server: engine.onlyServer).isEmpty && !engine.results.isWaiting(section)
                && (!section.isAskedOfServers || engine.servers.contains { $0.remoteSections.contains(section) })
        }
    }

    private func sectionHeader(_ section: QuickSearchSection) -> some View {
        HStack(spacing: 6) {
            Text(section.title)
            if engine.results.isWaiting(section) {
                ProgressView().controlSize(.mini)
            }
            Spacer()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
        .accessibilityAddTraits(.isHeader)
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
                HStack {
                    Text(String(format: String(localized: "quicksearch.show_all", defaultValue: "Show all %d"), count))
                    Spacer()
                    Text("⌘\(section.rawValue + 1)").foregroundStyle(.tertiary)
                }
                .font(.callout)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Recent searches

    private var recents: some View {
        VStack(alignment: .leading, spacing: 2) {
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
                        .buttonStyle(.link)
                        .controlSize(.small)
                }
                .padding(.horizontal, 10)
                ForEach(Array(model.recents.enumerated()), id: \.offset) { index, text in
                    Button { model.useRecent(text) } label: {
                        Label(text, systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(model.selectedRecent == index ? Color.accentColor.opacity(0.22) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 14) {
            keyHint("↑↓", String(localized: "quicksearch.key.choose", defaultValue: "Choose"))
            keyHint("⇥", String(localized: "quicksearch.key.next_section", defaultValue: "Next Section"))
            keyHint("⌘1–6", String(localized: "quicksearch.key.one_section", defaultValue: "One Section"))
            Spacer()
            if let result = model.selectedResult, !model.isShowingRecents {
                if let secondary = QuickSearchActions.secondaryTitle(of: result.target) {
                    keyHint("⌘↩", secondary)
                }
                keyHint("↩", QuickSearchActions.primaryTitle(of: result.target))
            }
            keyHint("esc", String(localized: "Close"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func keyHint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.caption.monospaced())
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - A result

struct QuickSearchResultRow: View {
    let result: QuickSearchResult
    let query: QuickSearchQuery
    let showsServer: Bool
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            QuickSearchIcon(target: result.target, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(QuickSearchMatcher.highlighted(result.title, query))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let date = result.date {
                        Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                if let excerpt = result.excerpt, !excerpt.isEmpty {
                    Text(QuickSearchMatcher.highlighted(excerpt, query))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !subtitle.isEmpty {
                    Text(QuickSearchMatcher.highlighted(subtitle, query))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(QuickSearchActions.primaryTitle(of: result.target))
    }

    private var subtitle: String {
        guard showsServer, result.section != .servers, !result.serverName.isEmpty else { return result.subtitle }
        let parts = result.subtitle == result.serverName ? [result.subtitle] : [result.subtitle, result.serverName]
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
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
                symbol(isPrivate ? "lock.circle" : "bubble.left.and.bubble.right")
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
            .font(.system(size: size * 0.6))
            .foregroundStyle(Color.accentColor)
    }
}
