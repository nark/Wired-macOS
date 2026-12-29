//
//  QuickSearchPanelModel.swift
//  Wired 3
//
//  The state of the panel and what each key does in it.
//

import Foundation
import Observation

@MainActor
@Observable
final class QuickSearchPanelModel {
    let engine: QuickSearchEngine
    /// The line chosen with the keyboard or a click; the first line when none is.
    var selectedID: String?
    /// In the list of recent searches, when nothing is typed.
    var selectedRecent: Int?
    private(set) var recents: [String] = []
    /// Changes each time the panel is shown: the field takes the focus again.
    private(set) var shownToken = 0

    @ObservationIgnored let recentStore: QuickSearchRecents
    @ObservationIgnored var actions: QuickSearchActions?
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var chatContext: (QuickSearchResult.ChatLine) -> [QuickSearchResult.ChatLine] = { [$0] }

    init(engine: QuickSearchEngine, recents: QuickSearchRecents = QuickSearchRecents(defaults: .standard)) {
        self.engine = engine
        self.recentStore = recents
        self.recents = recents.all
    }

    var layout: QuickSearchLayout { engine.layout }

    var selectedRow: QuickSearchRow? {
        let rows = layout.rows
        return rows.first { $0.id == selectedID } ?? rows.first
    }

    var selectedResult: QuickSearchResult? {
        if case .result(let result)? = selectedRow { return result }
        return nil
    }

    var isShowingRecents: Bool { engine.text.trimmingCharacters(in: .whitespaces).isEmpty }

    func wasShown() {
        recents = recentStore.all
        engine.onlySection = nil
        selectedID = nil
        shownToken += 1
        selectedRecent = nil
        engine.refresh()
    }

    // MARK: - Keys

    /// ↑ and ↓.
    func move(_ step: Int) {
        if isShowingRecents {
            guard !recents.isEmpty else { return }
            let current = selectedRecent ?? (step > 0 ? -1 : recents.count)
            selectedRecent = min(max(current + step, 0), recents.count - 1)
            return
        }
        selectedID = layout.row(after: selectedRow?.id, step: step)?.id
    }

    /// Tab, ⇧Tab, ⌘↓, ⌘↑.
    func jumpSection(_ step: Int) {
        selectedID = layout.firstRow(ofSectionAfter: selectedRow?.id, step: step)?.id
    }

    /// ⌘1…⌘6: that section alone; again, or ⌘0, every section.
    func toggleSection(_ section: QuickSearchSection?) {
        engine.onlySection = engine.onlySection == section ? nil : section
        selectedID = nil
    }

    /// Escape: empties the field first, then closes.
    func escape() {
        if engine.onlySection != nil, !isShowingRecents {
            engine.onlySection = nil
        } else if !engine.text.isEmpty {
            engine.clear()
            selectedID = nil
        } else {
            close()
        }
    }

    /// Return, or ⌘Return for the second action.
    func activate(secondary: Bool = false) {
        if isShowingRecents {
            if let index = selectedRecent, recents.indices.contains(index) { useRecent(recents[index]) }
            return
        }
        switch selectedRow {
        case .showAll(let section, _)?:
            engine.onlySection = section
            selectedID = nil
        case .result(let result)?:
            open(result, secondary: secondary)
        case nil:
            break
        }
    }

    func open(_ result: QuickSearchResult, secondary: Bool = false) {
        recentStore.add(engine.text)
        close()
        if secondary { actions?.openSecondary(result) } else { actions?.open(result) }
    }

    func useRecent(_ text: String) {
        engine.text = text
        selectedRecent = nil
        selectedID = nil
    }

    func clearRecents() {
        recentStore.clear()
        recents = []
        selectedRecent = nil
    }
}
