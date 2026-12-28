//
//  ActionCatalog.swift
//  Wired 3
//
//  The actions of the clients, their menus and default shortcuts: one list for every client,
//  copied from WiredSwift (Tests/WiredSwiftTests/Fixtures/actions.json) into the app bundle.
//

import Foundation

/// The list of actions, as written in actions.json.
struct ActionCatalog: Decodable, Equatable {
    struct Titles: Decodable, Equatable {
        let en: String
        let fr: String
        let de: String

        /// The title in the language the app is shown in; English for any other.
        func text(for language: String) -> String {
            switch language {
            case "fr": return fr
            case "de": return de
            default: return en
            }
        }
    }

    struct Menu: Decodable, Equatable, Identifiable {
        let id: String
        let title: Titles
        let platforms: [String]?
    }

    struct Action: Decodable, Equatable, Identifiable {
        let id: String
        let menu: String
        let group: Int
        let title: Titles
        /// "global", or the section the action works in: chats, messages, boards, files.
        let scope: String
        let mac: String?
        let windows: String?
        let platforms: [String]?
        /// Set when the action is a submenu listing items (the favorites), with no shortcut.
        let submenu: String?

        var isGlobal: Bool { scope == "global" }
        var isOnMac: Bool { platforms?.contains("mac") ?? true }

        /// The default shortcut on the Mac.
        var macDefault: KeyShortcut? { mac.flatMap(KeyShortcut.init(notation:)) }
    }

    let version: Int
    let reserved: [String: [String]]
    let menus: [Menu]
    let actions: [Action]

    static func decode(_ data: Data) throws -> ActionCatalog {
        try JSONDecoder().decode(ActionCatalog.self, from: data)
    }

    /// The copy in the app bundle.
    static let bundled: ActionCatalog = {
        guard let url = Bundle.main.url(forResource: "actions", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? decode(data) else {
            assertionFailure("actions.json is missing from the app or cannot be read")
            return ActionCatalog(version: 0, reserved: [:], menus: [], actions: [])
        }
        return catalog
    }()

    /// The language the titles are shown in: the one the app runs in.
    static var language: String {
        Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"
    }

    var macMenus: [Menu] { menus.filter { $0.platforms?.contains("mac") ?? true } }
    var macActions: [Action] { actions.filter(\.isOnMac) }

    func action(_ id: String) -> Action? { actions.first { $0.id == id } }
    func menu(_ id: String) -> Menu? { menus.first { $0.id == id } }

    /// The shortcuts of macOS and of text editing, never given to an action by the user.
    var reservedOnMac: Set<KeyShortcut> {
        Set((reserved["mac"] ?? []).compactMap(KeyShortcut.init(notation:)))
    }

    /// A menu's actions on the Mac, among those kept, in groups (a separator between two groups).
    func macGroups(of menu: String, keeping kept: (Action) -> Bool = { _ in true }) -> [[Action]] {
        let actions = macActions.filter { $0.menu == menu && kept($0) }
        let groups = Set(actions.map(\.group)).sorted()
        return groups.map { group in actions.filter { $0.group == group } }
    }

    /// An action whose default is a reserved shortcut keeps it: it cannot be changed.
    func isConfigurable(_ action: Action) -> Bool {
        guard action.submenu == nil else { return false }
        guard let shortcut = action.macDefault else { return true }
        return !reservedOnMac.contains(shortcut)
    }

    /// Two actions may share a shortcut only when both work in a section and the sections differ.
    static func canShareAShortcut(_ lhs: Action, _ rhs: Action) -> Bool {
        !lhs.isGlobal && !rhs.isGlobal && lhs.scope != rhs.scope
    }
}

/// A shortcut, written in the catalogue's notation: modifiers among ctrl, alt, shift, cmd, joined by +
/// before the key; a named key (Up, Return, F1…) or one character.
struct KeyShortcut: Hashable, Codable {
    struct Modifiers: OptionSet, Hashable, Codable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)
    }

    static let namedKeys: [String] = [
        "Up", "Down", "Left", "Right", "Return", "Enter", "Space", "Tab", "Escape", "Delete", "Backspace"
    ] + (1...12).map { "F\($0)" }

    let modifiers: Modifiers
    /// A named key, or one character, upper case for a letter.
    let key: String

    init(modifiers: Modifiers, key: String) {
        self.modifiers = modifiers
        self.key = key.count == 1 ? key.uppercased() : key
    }

    init?(notation: String) {
        var parts = notation.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "cmd++" would be the + key: the last part is the key, never empty.
        guard let key = parts.popLast(), !key.isEmpty else { return nil }
        guard key.count == 1 || Self.namedKeys.contains(key) else { return nil }
        var modifiers: Modifiers = []
        for part in parts {
            let modifier: Modifiers
            switch part {
            case "ctrl": modifier = .control
            case "alt": modifier = .option
            case "shift": modifier = .shift
            case "cmd": modifier = .command
            default: return nil
            }
            guard !modifiers.contains(modifier) else { return nil }
            modifiers.insert(modifier)
        }
        self.init(modifiers: modifiers, key: key)
    }

    /// The catalogue's notation, modifiers always in the order ctrl, alt, shift, cmd.
    var notation: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("alt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        return (parts + [key]).joined(separator: "+")
    }

    /// As macOS writes it: ⌃⌥⇧⌘ then the key.
    var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + Self.glyph(of: key)
    }

    static func glyph(of key: String) -> String {
        switch key {
        case "Up": return "↑"
        case "Down": return "↓"
        case "Left": return "←"
        case "Right": return "→"
        case "Return": return "↩"
        case "Enter": return "⌤"
        case "Space": return String(localized: "Space", comment: "The space bar, in a shortcut")
        case "Tab": return "⇥"
        case "Escape": return "⎋"
        case "Delete": return "⌦"
        case "Backspace": return "⌫"
        default: return key
        }
    }

    /// Typing it would get in the way of text: no ⌘ nor ⌃, or a key text fields use with ⌘ or ⌥
    /// (⌘⌫, ⌥←…). Such a shortcut works only while no text field is being typed in.
    var isTextSensitive: Bool {
        if modifiers.isDisjoint(with: [.command, .control]) { return true }
        guard !modifiers.contains(.control) else { return false }
        let editingKeys: Set<String> = ["Backspace", "Delete", "Left", "Right", "Up", "Down"]
        return editingKeys.contains(key) && !modifiers.isSuperset(of: [.command, .option])
    }

    /// A character key alone, or with ⇧ only, would be taken from every text field.
    var isPlainCharacter: Bool {
        modifiers.subtracting(.shift).isEmpty && key.count == 1
    }
}

/// What may happen when a shortcut is given to an action.
enum ShortcutAssignment: Equatable {
    case accepted
    /// A shortcut of macOS or of text editing.
    case reserved
    /// A character alone: it would be typed, not used.
    case needsModifier
    /// Already taken by these actions, which would lose it.
    case conflict([ActionCatalog.Action])
}
