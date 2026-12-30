//
//  HiddenPeopleSettingsView.swift
//  Wired 3
//

import SwiftUI
import WiredSwift

private extension HiddenPeople.Person {
    var shownName: String { LinkedAuthor.name(nick, from: origin) }
}

/// The people hidden on each server, in the settings.
struct HiddenPeopleSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConnectionController.self) private var controller
    var store = HiddenPeopleStore.shared

    private var servers: [(key: String, name: String)] {
        store.servers.keys.map { ($0, controller.name(ofServer: $0)) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        Form {
            if servers.isEmpty {
                Text("Nobody is hidden.")
                    .foregroundStyle(.secondary)
            }
            ForEach(servers, id: \.key) { server in
                Section {
                    ForEach(store.people(on: server.key).people, id: \.shownName) { person in
                        LabeledContent(person.shownName) {
                            Button("Show Again") { controller.show([person], on: server.key) }
                        }
                    }
                } header: {
                    Text(verbatim: server.name)
                } footer: {
                    if server.key == servers.last?.key {
                        Text("Wired hides these nicknames, whoever has them. Nobody is told.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Hidden People")
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { dismiss() } label: { Label("Back", systemImage: "chevron.left") }
            }
        }
    }
}
