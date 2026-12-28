//
//  ShortcutStore.swift
//  Wired 3
//
//  The shortcut each action has: the user's, kept per action id, or the catalogue's default.
//

import Foundation
import Observation

@MainActor
@Observable
final class ShortcutStore {
    static let shared = ShortcutStore(catalog: .bundled, defaults: .standard,
                                      actionIDs: MacMenuActions.wired)

    /// Where the user's shortcuts are kept: action id → notation, "" for none.
    static let defaultsKey = "KeyboardShortcuts"

    let catalog: ActionCatalog
    /// The actions this client shows: the ones conflicts are looked for among.
    let actionIDs: Set<String>
    @ObservationIgnored private let defaults: UserDefaults
    /// Told after every change: the menu bar takes the new shortcuts without waiting to be rebuilt.
    @ObservationIgnored var didChange: (() -> Void)?
    private(set) var overrides: [String: String]

    init(catalog: ActionCatalog, defaults: UserDefaults, actionIDs: Set<String>) {
        self.catalog = catalog
        self.defaults = defaults
        self.actionIDs = actionIDs
        self.overrides = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    /// The actions of this client, in menu order.
    var actions: [ActionCatalog.Action] {
        catalog.macActions.filter { actionIDs.contains($0.id) }
    }

    /// The shortcut the action answers to now; nil when it has none.
    func shortcut(for id: String) -> KeyShortcut? {
        guard let action = catalog.action(id) else { return nil }
        guard catalog.isConfigurable(action), let stored = overrides[id] else { return action.macDefault }
        return KeyShortcut(notation: stored)
    }

    /// The user changed it: it is no longer the catalogue's default.
    func isChanged(_ id: String) -> Bool {
        guard let action = catalog.action(id), catalog.isConfigurable(action) else { return false }
        return shortcut(for: id) != action.macDefault
    }

    /// Whether this shortcut may be given to the action, and to whose cost.
    func check(_ shortcut: KeyShortcut, for id: String) -> ShortcutAssignment {
        guard let action = catalog.action(id) else { return .accepted }
        // Its own default, even reserved, stays its own.
        if catalog.reservedOnMac.contains(shortcut), shortcut != action.macDefault || !catalog.isConfigurable(action) {
            return .reserved
        }
        if shortcut.isPlainCharacter { return .needsModifier }
        let taking = actions.filter { other in
            other.id != id && self.shortcut(for: other.id) == shortcut && !ActionCatalog.canShareAShortcut(action, other)
        }
        return taking.isEmpty ? .accepted : .conflict(taking)
    }

    /// Gives the shortcut (nil: none) to the action; those in conflict lose theirs.
    func assign(_ shortcut: KeyShortcut?, to id: String) {
        guard let action = catalog.action(id), catalog.isConfigurable(action) else { return }
        if let shortcut, case .conflict(let others) = check(shortcut, for: id) {
            for other in others { store(nil, for: other) }
        }
        store(shortcut, for: action)
    }

    /// Back to the catalogue's default (those who held it lose it).
    func reset(_ id: String) {
        guard let action = catalog.action(id) else { return }
        assign(action.macDefault, to: id)
    }

    func resetAll() {
        overrides = [:]
        defaults.removeObject(forKey: Self.defaultsKey)
        didChange?()
    }

    private func store(_ shortcut: KeyShortcut?, for action: ActionCatalog.Action) {
        if shortcut == action.macDefault {
            overrides.removeValue(forKey: action.id)
        } else {
            overrides[action.id] = shortcut?.notation ?? ""
        }
        defaults.set(overrides, forKey: Self.defaultsKey)
        didChange?()
    }
}
