//
//  QuickSearchEngine.swift
//  Wired 3
//
//  Runs a search as the user types: waits for a pause, answers from this Mac at once, asks every
//  connected server for its boards and files, and drops the answers of a search already replaced.
//

import Foundation
import Observation

/// Where the results come from: the app's connections, or a fake in the tests.
@MainActor
protocol QuickSearchProvider: AnyObject {
    /// The connected servers, with what each may be asked.
    func servers() -> [QuickSearchServer]
    /// Servers, people, chats and messages: what this Mac knows.
    func localResults(for query: QuickSearchQuery) -> [QuickSearchResult]
    /// Boards or files of one server.
    func remoteResults(_ section: QuickSearchSection, of server: QuickSearchServer,
                       for query: QuickSearchQuery) async throws -> [QuickSearchResult]
}

@MainActor
@Observable
final class QuickSearchEngine {
    var text = "" {
        didSet { if text != oldValue { schedule() } }
    }
    /// Only this section; nil for all.
    var onlySection: QuickSearchSection?
    /// Only this server; nil for all.
    var onlyServer: UUID?
    private(set) var results = QuickSearchResultSet()
    /// The query the results answer.
    private(set) var answeredQuery: QuickSearchQuery?
    /// The servers searched, for the filter.
    private(set) var servers: [QuickSearchServer] = []

    @ObservationIgnored let provider: QuickSearchProvider
    @ObservationIgnored let pause: Duration
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var asking: [Task<Void, Never>] = []

    init(provider: QuickSearchProvider, pause: Duration = .milliseconds(250)) {
        self.provider = provider
        self.pause = pause
    }

    var query: QuickSearchQuery { QuickSearchQuery(text) }

    var layout: QuickSearchLayout {
        QuickSearchLayout(results: results, only: onlySection, server: onlyServer)
    }

    /// Searches again now, as for the text already there (the panel is shown again).
    func refresh() {
        schedule(now: true)
    }

    func clear() {
        text = ""
    }

    private func schedule(now: Bool = false) {
        pending?.cancel()
        asking.forEach { $0.cancel() }
        asking = []
        generation += 1
        let generation = generation
        let query = query
        guard query.isSearchable else {
            results = QuickSearchResultSet()
            answeredQuery = nil
            return
        }
        let pause = now ? .zero : pause
        pending = Task { @MainActor [weak self] in
            if pause > .zero {
                try? await Task.sleep(for: pause)
            }
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            self.search(query, generation: generation)
        }
    }

    private func search(_ query: QuickSearchQuery, generation: Int) {
        var results = QuickSearchResultSet()
        results.setLocal(provider.localResults(for: query))
        let servers = provider.servers()
        for server in servers {
            for section in server.remoteSections {
                results.expect(section, from: server.id)
            }
        }
        self.servers = servers
        self.results = results
        answeredQuery = query
        if let onlyServer, !servers.contains(where: { $0.id == onlyServer }) { self.onlyServer = nil }

        for server in servers {
            for section in server.remoteSections {
                asking.append(Task { @MainActor [weak self] in
                    guard let self else { return }
                    let found = try? await self.provider.remoteResults(section, of: server, for: query)
                    // Typing went on: this answer is of a search already replaced.
                    guard !Task.isCancelled, self.generation == generation else { return }
                    if let found { self.results.receive(found, in: section, from: server.id) }
                    self.results.finish(section, from: server.id)
                })
            }
        }
    }

    /// Waits until the search under way has every answer (for the tests).
    func settle() async {
        await pending?.value
        for task in asking { await task.value }
    }
}
