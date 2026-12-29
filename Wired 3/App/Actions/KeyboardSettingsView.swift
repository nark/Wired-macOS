//
//  KeyboardSettingsView.swift
//  Wired 3
//
//  Settings › Keyboard: every shortcut, ordered as the menus, each one to change.
//

#if os(macOS)
import AppKit
import SwiftUI

struct KeyboardSettingsView: View {
    private struct Conflict: Equatable {
        let actionID: String
        let shortcut: KeyShortcut
        let others: [ActionCatalog.Action]
    }

    private struct Refusal: Equatable {
        let actionID: String
        let text: String
    }

    private static let introduction = NSLocalizedString(
        "Every shortcut, ordered as the menus. Click a shortcut to type a new one: Escape cancels, ⌫ removes it. "
            + "Shortcuts macOS keeps for itself (⌘Q, ⌘H, ⌘W, ⌘,, ⌘Tab…) are refused.", comment: "Settings › Keyboard")
    private static let sectionsNote = NSLocalizedString(
        "The shortcuts of a section (Boards, Files…) only work while it is shown: ⌘R replies in Boards and reloads in Files, "
            + "without conflict.", comment: "Settings › Keyboard")

    private let store = ShortcutStore.shared
    private let language = ActionCatalog.language
    @State private var searchText = ""
    @State private var recordingID: String?
    @State private var monitor: Any?
    @State private var conflict: Conflict?
    @State private var refusal: Refusal?
    @State private var confirmsResetAll = false
    @AppStorage(QuickSearchHotKey.defaultsKey) private var searchFromAnywhere = false

    private var sections: [(menu: ActionCatalog.Menu, actions: [ActionCatalog.Action])] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return store.catalog.macMenus.compactMap { menu in
            let actions = store.actions.filter { action in
                action.menu == menu.id && store.catalog.isConfigurable(action) && matches(action, query)
            }
            return actions.isEmpty ? nil : (menu, actions)
        }
    }

    private func matches(_ action: ActionCatalog.Action, _ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if action.title.text(for: language).range(of: query, options: options) != nil { return true }
        guard let shortcut = store.shortcut(for: action.id) else { return false }
        return shortcut.display.range(of: query, options: options) != nil
            || shortcut.notation.range(of: query, options: options) != nil
    }

    var body: some View {
        Form {
            Section {
                Text(Self.introduction)
                    .foregroundStyle(.secondary)
                TextField("Search by name or by key", text: $searchText)
                    .textFieldStyle(.roundedBorder)
            }

            Section {
                Toggle(isOn: $searchFromAnywhere) {
                    Text("Search Everywhere from any application")
                    Text(systemWideNote)
                }
                .accessibilityIdentifier("search-everywhere-system-wide")
                .onChange(of: searchFromAnywhere) { _, _ in QuickSearchHotKey.shared.refresh() }
            }

            ForEach(sections, id: \.menu.id) { section in
                Section(section.menu.title.text(for: language)) {
                    ForEach(section.actions) { action in
                        row(for: action)
                    }
                }
            }

            Section {
                Text(Self.sectionsNote)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Reset All…") { confirmsResetAll = true }
                        .disabled(store.overrides.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Keyboard")
        .confirmationDialog("Reset every shortcut?", isPresented: $confirmsResetAll) {
            Button("Reset All", role: .destructive) {
                stopRecording()
                conflict = nil
                refusal = nil
                store.resetAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every action gets its shortcut of origin back.")
        }
        .onDisappear { stopRecording() }
    }

    private var systemWideNote: String {
        guard let shortcut = store.shortcut(for: QuickSearchHotKey.actionID) else {
            return NSLocalizedString("Search Everywhere has no shortcut: give it one below.", comment: "Settings › Keyboard")
        }
        return String(format: NSLocalizedString("%@ opens the search even when Wired Client is not in front.", comment: "Settings › Keyboard"),
                      shortcut.display)
    }

    @ViewBuilder
    private func row(for action: ActionCatalog.Action) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(action.title.text(for: language))
                Spacer()
                if store.isChanged(action.id) {
                    Button("Reset") { resetOne(action) }
                        .buttonStyle(.link)
                        .controlSize(.small)
                }
                shortcutButton(for: action)
            }
            if let conflict, conflict.actionID == action.id {
                conflictView(conflict)
            }
            if let refusal, refusal.actionID == action.id {
                Text(refusal.text)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shortcut-row-\(action.id)")
    }

    private func shortcutButton(for action: ActionCatalog.Action) -> some View {
        let isRecording = recordingID == action.id
        let shortcut = store.shortcut(for: action.id)
        let lostItsDefault = shortcut == nil && action.macDefault != nil
        return Button {
            isRecording ? stopRecording() : startRecording(action.id)
        } label: {
            Group {
                if isRecording {
                    Text("Type a shortcut")
                } else if let shortcut {
                    Text(shortcut.display)
                } else {
                    Text("None")
                }
            }
            .frame(minWidth: 96)
            .foregroundStyle(isRecording ? Color.accentColor : lostItsDefault ? .orange : .primary)
        }
        .buttonStyle(.bordered)
        .help(lostItsDefault ? Text("No shortcut any more: type one, or reset it.") : Text(""))
        .accessibilityIdentifier("shortcut-\(action.id)")
    }

    private func conflictView(_ conflict: Conflict) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(conflictSentence(conflict))
                .font(.callout)
            HStack {
                Button("Cancel") { self.conflict = nil }
                Button("Replace") {
                    store.assign(conflict.shortcut, to: conflict.actionID)
                    self.conflict = nil
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
            Text(replaceSentence(conflict))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    private func names(_ conflict: Conflict) -> String {
        conflict.others.map { other in
            let menu = store.catalog.menu(other.menu)?.title.text(for: language) ?? other.menu
            return String(format: NSLocalizedString("“%@” (%@ menu)", comment: "An action and its menu"),
                          other.title.text(for: language), menu)
        }
        .formatted(.list(type: .and))
    }

    private func conflictSentence(_ conflict: Conflict) -> String {
        String(format: NSLocalizedString("%@ is already taken by %@.", comment: "A shortcut, the actions holding it"),
               conflict.shortcut.display, names(conflict))
    }

    private func replaceSentence(_ conflict: Conflict) -> String {
        let held = conflict.others.map { "“\($0.title.text(for: language))”" }.formatted(.list(type: .and))
        return String(format: NSLocalizedString("Replace leaves %@ without a shortcut: shown in orange, to set again or reset.",
                                                comment: "The actions that lose their shortcut"), held)
    }

    // MARK: - Recording

    private func startRecording(_ id: String) {
        stopRecording()
        conflict = nil
        refusal = nil
        recordingID = id
        // Before the menus: a shortcut being typed must not run the action that has it.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recordingID = nil
    }

    private func handle(_ event: NSEvent) {
        guard let id = recordingID else { return }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags.isEmpty, event.keyCode == 53 {
            stopRecording()
            return
        }
        if flags.isEmpty, event.keyCode == 51 || event.keyCode == 117 {
            stopRecording()
            store.assign(nil, to: id)
            return
        }
        guard let shortcut = KeyShortcut(event: event) else { return }
        stopRecording()
        offer(shortcut, to: id)
    }

    private func offer(_ shortcut: KeyShortcut, to id: String) {
        switch store.check(shortcut, for: id) {
        case .accepted:
            store.assign(shortcut, to: id)
        case .reserved:
            refusal = Refusal(actionID: id, text: String(
                format: NSLocalizedString("%@ is kept by macOS or by text editing: it cannot be given to an action.", comment: ""),
                shortcut.display))
        case .needsModifier:
            refusal = Refusal(actionID: id, text: String(
                format: NSLocalizedString("%@ alone would be typed as text: add ⌘, ⌃ or ⌥.", comment: ""), shortcut.display))
        case .conflict(let others):
            conflict = Conflict(actionID: id, shortcut: shortcut, others: others)
        }
    }

    private func resetOne(_ action: ActionCatalog.Action) {
        stopRecording()
        refusal = nil
        conflict = nil
        guard let shortcut = action.macDefault else {
            store.reset(action.id)
            return
        }
        offer(shortcut, to: action.id)
    }
}
#endif
