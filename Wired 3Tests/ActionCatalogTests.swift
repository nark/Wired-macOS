//
//  ActionCatalogTests.swift
//  Wired 3Tests
//
//  The catalogue of actions, the shortcuts the user gives them, and the menus that use them.
//

import AppKit
import Foundation
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
@Suite(.serialized)
struct ActionCatalogTests {
    /// Preferences kept in memory: the tests never write to the disk.
    private final class MemoryDefaults: UserDefaults {
        private var values: [String: Any] = [:]
        override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
        override func object(forKey defaultName: String) -> Any? { values[defaultName] }
        override func dictionary(forKey defaultName: String) -> [String: Any]? { values[defaultName] as? [String: Any] }
        override func removeObject(forKey defaultName: String) { values[defaultName] = nil }
    }

    private static let repositoryCopy = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Wired 3/App/Actions/actions.json")

    /// The list every client reads, in WiredSwift beside this repository.
    private static let wiredSwiftFixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("WiredSwift/Tests/WiredSwiftTests/Fixtures/actions.json")

    private func makeStore() -> (ShortcutStore, UserDefaults) {
        let defaults: UserDefaults = MemoryDefaults(suiteName: nil) ?? .standard
        return (ShortcutStore(catalog: .bundled, defaults: defaults, actionIDs: MacMenuActions.wired), defaults)
    }

    private func shortcut(_ notation: String) throws -> KeyShortcut {
        try #require(KeyShortcut(notation: notation))
    }

    // MARK: The copy

    @Test
    func theCopyIsTheOneOfWiredSwift() throws {
        let ours = try Data(contentsOf: Self.repositoryCopy)
        if FileManager.default.fileExists(atPath: Self.wiredSwiftFixture.path) {
            #expect(try Data(contentsOf: Self.wiredSwiftFixture) == ours, "copy actions.json again from WiredSwift")
        }
        let bundled = try #require(Bundle.main.url(forResource: "actions", withExtension: "json"))
        #expect(try Data(contentsOf: bundled) == ours)
        #expect(ActionCatalog.bundled == (try ActionCatalog.decode(ours)))
        #expect(!ActionCatalog.bundled.actions.isEmpty)
    }

    @Test
    func everyMacActionIsWiredOrSaidMissing() {
        let catalog = ActionCatalog.bundled
        let macIDs = Set(catalog.macActions.map(\.id))
        let missing = Set(MacMenuActions.notInThisClient.keys)
        #expect(MacMenuActions.wired.isDisjoint(with: missing))
        #expect(MacMenuActions.wired.union(missing) == macIDs)
        for reason in MacMenuActions.notInThisClient.values { #expect(!reason.isEmpty) }
    }

    // MARK: Keys

    @Test
    func everyShortcutOfTheCatalogueIsReadAndWrittenBack() throws {
        let catalog = ActionCatalog.bundled
        let all = catalog.actions.compactMap(\.mac) + (catalog.reserved["mac"] ?? [])
        for notation in all {
            let shortcut = try shortcut(notation)
            #expect(KeyShortcut(notation: shortcut.notation) == shortcut, "\(notation)")
            #expect(shortcut.keyboardShortcut != nil, "\(notation)")
        }
        #expect(try shortcut("shift+cmd+K").display == "⇧⌘K")
        #expect(try shortcut("alt+cmd+Down").display == "⌥⌘↓")
        #expect(try shortcut("cmd+Backspace").display == "⌘⌫")
        #expect(try shortcut("cmd+shift+k") == shortcut("shift+cmd+K"))
        #expect(KeyShortcut(notation: "cmd+") == nil)
        #expect(KeyShortcut(notation: "hyper+K") == nil)
        #expect(KeyShortcut(notation: "cmd+cmd+K") == nil)
    }

    @Test
    func keysThatTypingUsesAreLeftToText() throws {
        #expect(try shortcut("Space").isTextSensitive)
        #expect(try shortcut("Return").isTextSensitive)
        #expect(try shortcut("cmd+Backspace").isTextSensitive)
        #expect(try shortcut("cmd+Up").isTextSensitive)
        #expect(try !shortcut("cmd+R").isTextSensitive)
        #expect(try !shortcut("alt+cmd+Down").isTextSensitive)
        #expect(try !shortcut("ctrl+Up").isTextSensitive)
    }

    @Test
    func aKeyPressIsReadAsAShortcut() throws {
        func press(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags) -> KeyShortcut? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
                .flatMap(KeyShortcut.init(event:))
        }
        #expect(press("↓", code: 125, [.command, .option]) == (try shortcut("alt+cmd+Down")))
        // The first key of the digits row is 1, whatever the layout writes there.
        #expect(press("&", code: 18, [.command]) == (try shortcut("cmd+1")))
    }

    // MARK: The rule

    @Test
    func onlyTwoDifferentSectionsShareAShortcut() throws {
        let catalog = ActionCatalog.bundled
        let reply = try #require(catalog.action("boards.reply")), reload = try #require(catalog.action("files.reload"))
        let delete = try #require(catalog.action("files.delete")), newFolder = try #require(catalog.action("files.new_folder"))
        let disconnect = try #require(catalog.action("connection.disconnect"))
        #expect(ActionCatalog.canShareAShortcut(reply, reload))
        #expect(!ActionCatalog.canShareAShortcut(delete, newFolder))
        #expect(!ActionCatalog.canShareAShortcut(disconnect, reload))
    }

    @Test
    func theDefaultsAreFreeOfConflict() throws {
        let (store, _) = makeStore()
        for action in store.actions where store.catalog.isConfigurable(action) {
            guard let shortcut = action.macDefault else { continue }
            #expect(store.check(shortcut, for: action.id) == .accepted, "\(action.id) \(shortcut.notation)")
        }
    }

    @Test
    func reservedAndBareKeysAreRefused() throws {
        let (store, _) = makeStore()
        #expect(store.check(try shortcut("cmd+Q"), for: "edit.chat_about") == .reserved)
        #expect(store.check(try shortcut("cmd+C"), for: "edit.copy_link") == .reserved)
        #expect(store.check(try shortcut("R"), for: "files.reload") == .needsModifier)
        #expect(store.check(try shortcut("shift+R"), for: "files.reload") == .needsModifier)
        #expect(store.check(try shortcut("F5"), for: "files.reload") == .accepted)
        // An action whose default is reserved keeps it.
        let settings = try #require(store.catalog.action("app.settings"))
        #expect(!store.catalog.isConfigurable(settings))
        store.assign(try shortcut("ctrl+alt+S"), to: "app.settings")
        #expect(store.shortcut(for: "app.settings") == (try shortcut("cmd+,")))
    }

    @Test
    func replacingLeavesTheOtherWithoutAShortcut() throws {
        let (store, defaults) = makeStore()
        let taken = try shortcut("cmd+D")
        guard case .conflict(let others) = store.check(taken, for: "edit.chat_about") else {
            Issue.record("⌘D should be taken by Disconnect")
            return
        }
        #expect(others.map(\.id) == ["connection.disconnect"])
        store.assign(taken, to: "edit.chat_about")
        #expect(store.shortcut(for: "edit.chat_about") == taken)
        #expect(store.shortcut(for: "connection.disconnect") == nil)
        #expect(store.isChanged("connection.disconnect") && store.isChanged("edit.chat_about"))

        // Kept per action id, read again by a new store.
        let stored = defaults.dictionary(forKey: ShortcutStore.defaultsKey) as? [String: String]
        #expect(stored == ["edit.chat_about": "cmd+D", "connection.disconnect": ""])
        let again = ShortcutStore(catalog: .bundled, defaults: defaults, actionIDs: MacMenuActions.wired)
        #expect(again.shortcut(for: "edit.chat_about") == taken)

        // Reset takes the default back, from whoever holds it.
        store.reset("connection.disconnect")
        #expect(store.shortcut(for: "connection.disconnect") == taken)
        #expect(store.shortcut(for: "edit.chat_about") == nil)
        store.resetAll()
        #expect(store.overrides.isEmpty)
        #expect(store.shortcut(for: "edit.chat_about") == (try shortcut("shift+cmd+D")))
    }

    @Test
    func aSectionShortcutMayBeSharedWithAnotherSection() throws {
        let (store, _) = makeStore()
        // ⌘R replies in the boards: the files may reload with it too.
        #expect(store.check(try shortcut("cmd+R"), for: "files.reload") == .accepted)
        // But not a global action.
        if case .conflict(let others) = store.check(try shortcut("cmd+R"), for: "view.transfers") {
            #expect(Set(others.map(\.id)) == Set(["messages.reply", "boards.reply", "files.reload"]).intersection(MacMenuActions.wired))
        } else {
            Issue.record("⌘R is taken by the sections")
        }
    }

    // MARK: The menus

    private func makeController() -> (ConnectionController, ConnectionRuntime) {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        runtime.status = .connected
        controller.runtimeStores = [runtime]
        controller.activeConnectionID = runtime.id
        return (controller, runtime)
    }

    @Test
    func theViewMenuShowsASection() {
        let (controller, runtime) = makeController()
        let (store, _) = makeStore()
        let actions = MacMenuActions(controller: controller, store: store)
        #expect(actions.isEnabled("view.section.files"))
        actions.perform("view.section.files")
        #expect(runtime.selectedTab == .files)
        actions.perform("connection.server_info")
        #expect(runtime.selectedTab == .files, "not joined: no server info")
    }

    @Test
    func aSectionActionWaitsForItsPage() {
        let (controller, runtime) = makeController()
        let (store, _) = makeStore()
        let actions = MacMenuActions(controller: controller, store: store)
        runtime.selectedTab = .boards
        #expect(!actions.isEnabled("boards.new_thread"), "the page said nothing yet")
        runtime.sectionMenuActions[.boards] = ["boards.new_thread"]
        #expect(actions.isEnabled("boards.new_thread"))
        #expect(!actions.isEnabled("boards.reply"))
        actions.perform("boards.new_thread")
        #expect(runtime.menuRequest?.actionID == "boards.new_thread")

        // Elsewhere, the actions of the boards wait.
        runtime.selectedTab = .files
        #expect(!actions.isEnabled("boards.new_thread"))

        // Not connected: nothing.
        runtime.selectedTab = .boards
        runtime.status = .disconnected
        #expect(!actions.isEnabled("boards.new_thread"))
    }

    @Test
    func aKeyTypingUsesIsLeftToTheTextBeingTypedIn() {
        let (controller, runtime) = makeController()
        let (store, _) = makeStore()
        let actions = MacMenuActions(controller: controller, store: store)
        runtime.selectedTab = .files
        runtime.sectionMenuActions[.files] = ["files.quick_look", "files.delete", "files.reload"]
        controller.textHasFocus = true
        #expect(!actions.isEnabled("files.quick_look"))
        #expect(!actions.isEnabled("files.delete"))
        #expect(actions.isEnabled("files.reload"))
        controller.textHasFocus = false
        #expect(actions.isEnabled("files.quick_look"))
    }

    @Test
    func toggleUsersIsKeptForTheChats() {
        let (controller, runtime) = makeController()
        let (store, _) = makeStore()
        let actions = MacMenuActions(controller: controller, store: store)
        runtime.selectedTab = .chats
        let before = UserDefaults.standard.object(forKey: "ChatUserListVisible")
        defer { UserDefaults.standard.set(before, forKey: "ChatUserListVisible") }
        UserDefaults.standard.set(true, forKey: "ChatUserListVisible")
        actions.perform("view.toggle_users")
        #expect(UserDefaults.standard.bool(forKey: "ChatUserListVisible") == false)
        runtime.selectedTab = .files
        #expect(!actions.isEnabled("view.toggle_users"))
    }
}
