//
//  MacMenuActions.swift
//  Wired 3
//
//  What each action of the catalogue does in the Mac client, and when it can be done.
//

#if os(macOS)
import AppKit
import SwiftUI
import WiredSwift

/// An action of a section, asked for from the menus: the page of that section carries it out,
/// in the main window that was in front.
struct MenuRequest: Equatable {
    let actionID: String
    let windowNumber: Int?
    let serial = UUID()
}

@MainActor
struct MacMenuActions {
    /// The catalogue's actions this client carries out.
    static let wired: Set<String> = [
        "app.about", "app.check_updates", "app.settings",
        "connection.new", "connection.new_window", "connection.open_bookmark", "connection.open_bookmark_new_window",
        "connection.connect", "connection.disconnect",
        "connection.server_info", "connection.change_password", "connection.add_bookmark",
        "connection.next_server", "connection.previous_server", "connection.close_window",
        "edit.copy_link", "edit.chat_about", "edit.find", "edit.search_everywhere",
        "view.section.chats", "view.section.messages", "view.section.boards", "view.section.files",
        "view.section.administration", "view.section.info", "view.toggle_sections", "view.toggle_users",
        "view.transfers", "view.chat_history", "view.errors", "view.full_screen",
        "chats.new_public", "chats.new_private", "chats.leave", "chats.topic", "chats.next_mention", "chats.broadcast",
        "messages.mark_all_read", "messages.delete_conversation",
        "boards.new_thread", "boards.reply", "boards.quote", "boards.edit", "boards.move", "boards.delete",
        "boards.mark_all_read", "boards.new_board", "boards.permissions",
        "files.download", "files.upload", "files.new_folder", "files.get_info", "files.quick_look", "files.delete",
        "files.back", "files.forward", "files.parent", "files.reload", "files.as_columns", "files.as_list",
        "help.help", "help.shortcuts", "help.licenses"
    ]

    /// The catalogue's actions the Mac client does not have yet, and why: left out of the menus.
    static let notInThisClient: [String: String] = [
        "connection.copy_address": "The Mac client has no way to copy a server's address.",
        "chats.invite": "Inviting is done from the list of users or by dragging a user onto a private chat: "
            + "there is no window to choose whom to invite.",
        "messages.new": "The New Message button of the toolbar is a list of the people connected: "
            + "there is no window to choose to whom to write.",
        "messages.reply": "A conversation always shows the field to write in: there is no Reply action.",
        "files.rename": "Files are renamed in Get Info only: there is no renaming in place.",
        "help.report_problem": "The Mac client has no way to report a problem yet."
    ]

    /// The section an action of a section works in.
    static func section(of scope: String) -> MainTab? {
        switch scope {
        case "chats": return .chats
        case "messages": return .messages
        case "boards": return .boards
        case "files": return .files
        default: return nil
        }
    }

    let controller: ConnectionController
    let store: ShortcutStore
    var openWindow: (String) -> Void = { _ in }
    var showAbout: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var canCheckForUpdates = false
    var focusSearch: (() -> Void)?

    private var runtime: ConnectionRuntime? {
        controller.activeConnectionID.flatMap { controller.runtime(for: $0) }
    }

    private var connectedRuntime: ConnectionRuntime? {
        guard let runtime, runtime.status == .connected else { return nil }
        return runtime
    }

    /// The shortcut and the state of every item, read at once: the menu bar is built again when any
    /// of what they read changes (the items' own bodies are not observed).
    func states() -> [String: MenuItemState] {
        Dictionary(uniqueKeysWithValues: Self.wired.map { id in
            (id, MenuItemState(shortcut: store.shortcut(for: id)?.keyboardShortcut, isEnabled: isEnabled(id)))
        })
    }

    // MARK: - When

    func isEnabled(_ id: String) -> Bool {
        guard let action = store.catalog.action(id) else { return false }
        // A key typing uses goes to the text being typed in.
        if controller.textHasFocus, store.shortcut(for: id)?.isTextSensitive == true { return false }
        if let section = Self.section(of: action.scope) {
            guard let runtime = connectedRuntime, runtime.selectedTab == section else { return false }
            if isCarriedOutHere(id) { return canDoHere(id, in: runtime) }
            return runtime.sectionMenuActions[section]?.contains(id) == true
        }
        return canDoHere(id, in: runtime)
    }

    private func isCarriedOutHere(_ id: String) -> Bool {
        ["chats.leave", "view.toggle_users", "messages.mark_all_read", "boards.mark_all_read"].contains(id)
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func canDoHere(_ id: String, in runtime: ConnectionRuntime?) -> Bool {
        switch id {
        case "app.check_updates": return canCheckForUpdates
        case "connection.connect": return controller.canReconnect
        case "connection.disconnect": return controller.canDisconnect
        case "connection.server_info": return controller.canShowServerInfo
        case "connection.change_password": return controller.canChangePassword
        case "connection.add_bookmark":
            guard let id = controller.activeConnectionID, controller.configuration(for: id) != nil else { return false }
            return controller.activeBookmarkedConnectionID() == nil
        case "edit.copy_link", "edit.chat_about": return controller.chatAboutCandidate != nil
        case "edit.find": return focusSearch != nil
        case _ where id.hasPrefix("view.section."): return controller.activeConnectionID != nil
        case "view.toggle_users": return runtime?.selectedTab == .chats
        case "chats.new_public": return connectedRuntime?.hasPrivilege("wired.account.chat.create_public_chats") == true
        case "chats.new_private": return connectedRuntime?.hasPrivilege("wired.account.chat.create_chats") == true
        case "chats.leave":
            guard let chat = runtime?.selectedChatID.flatMap({ runtime?.chat(withID: $0) }) else { return false }
            return chat.joined && chat.id != 1
        case "chats.topic": return controller.canSetTopic
        case "chats.next_mention": return nextMention != nil
        case "chats.broadcast": return controller.canBroadcast
        case "messages.mark_all_read": return runtime?.messageConversations.contains { $0.unreadMessagesCount > 0 } == true
        case "boards.mark_all_read": return (runtime?.totalUnreadBoardPosts ?? 0) > 0
        default: return true
        }
    }

    /// The chat and the message the next mention is: in the chat on screen first.
    private var nextMention: (chat: Chat, message: UUID)? {
        guard let runtime = connectedRuntime else { return nil }
        let selected = runtime.selectedChatID.flatMap { runtime.chat(withID: $0) }
        let chats = [selected].compactMap { $0 } + runtime.chats + runtime.private_chats
        guard let chat = chats.first(where: { !$0.mentionsToSee.isEmpty }), let message = chat.mentionsToSee.first else { return nil }
        return (chat, message)
    }

    // MARK: - What

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func perform(_ id: String) {
        guard isEnabled(id), let action = store.catalog.action(id) else { return }
        if let section = Self.section(of: action.scope), !isCarriedOutHere(id) {
            if id == "files.quick_look" {
                (NSApp.keyWindow?.firstResponder as? MenuQuickLookResponder)?.quickLookFromMenu()
                return
            }
            request(id, in: section)
            return
        }
        switch id {
        case "app.about": showAbout()
        case "app.check_updates": checkForUpdates()
        case "app.settings": openWindow("settings")
        case "connection.new":
            // The sheet belongs to a main window: the one in front, or a new one if none is open.
            controller.presentedNewConnectionWindowNumber = controller.frontMainWindowNumber()
            if controller.presentedNewConnectionWindowNumber == nil { openWindow("main") }
            controller.presentNewConnection()
        case "connection.new_window": openWindow("main")
        case "connection.connect": controller.reconnectActiveConnection()
        case "connection.disconnect":
            if let id = controller.activeConnectionID, let runtime { controller.disconnect(connectionID: id, runtime: runtime) }
        case "connection.server_info": runtime?.selectedTab = .infos
        case "connection.change_password":
            controller.presentChangePasswordWindowNumber = controller.frontMainWindowNumber()
            if let id = controller.activeConnectionID { controller.presentChangePassword = id }
        case "connection.add_bookmark": controller.bookmarkRequest = controller.activeConnectionID
        case "connection.next_server": controller.railStepRequest = 1
        case "connection.previous_server": controller.railStepRequest = -1
        case "connection.close_window": NSApp.keyWindow?.performClose(nil)
        case "edit.copy_link": controller.copyLinkOfSelection()
        case "edit.chat_about": controller.chatAboutSelection()
        case "edit.find": focusSearch?()
        case "edit.search_everywhere": QuickSearchPanelController.shared.toggle()
        case "view.section.chats": runtime?.selectedTab = .chats
        case "view.section.messages": runtime?.selectedTab = .messages
        case "view.section.boards": runtime?.selectedTab = .boards
        case "view.section.files": runtime?.selectedTab = .files
        case "view.section.administration": runtime?.selectedTab = .settings
        case "view.section.info": runtime?.selectedTab = .infos
        case "view.toggle_sections": controller.sectionColumnToggleRequest += 1
        case "view.toggle_users":
            let defaults = UserDefaults.standard
            defaults.set(!(defaults.object(forKey: "ChatUserListVisible") as? Bool ?? true), forKey: "ChatUserListVisible")
        case "view.transfers": openWindow("transfers")
        case "view.chat_history": openWindow("chat-history")
        case "view.errors": openWindow("error-log")
        case "view.full_screen": NSApp.keyWindow?.toggleFullScreen(nil)
        case "chats.new_public": request(id, in: .chats)
        case "chats.new_private":
            guard let runtime else { return }
            runtime.selectedTab = .chats
            Task { @MainActor in
                do { _ = try await runtime.createPrivateChat() } catch { runtime.lastError = error }
            }
        case "chats.leave":
            guard let runtime, let chatID = runtime.selectedChatID else { return }
            Task { @MainActor in
                do { try await runtime.leaveChat(chatID) } catch { runtime.lastError = error }
            }
        case "chats.topic":
            runtime?.selectedTab = .chats
            runtime?.pendingTopicSheet = true
        case "chats.next_mention":
            guard let runtime, let next = nextMention else { return }
            controller.open(NotificationTarget(connectionID: runtime.id, chatID: next.chat.id, messageID: next.message))
        case "chats.broadcast":
            runtime?.selectedTab = .messages
            runtime?.pendingBroadcastConversation = true
        case "messages.mark_all_read":
            for conversation in runtime?.messageConversations ?? [] where conversation.unreadMessagesCount > 0 {
                runtime?.resetUnreads(conversation)
            }
        case "boards.mark_all_read": runtime?.markAllBoardThreadsAsRead()
        case "help.help": NSApp.showHelp(nil)
        case "help.shortcuts":
            SettingsNavigation.shared.pane = .keyboard
            openWindow("settings")
        case "help.licenses":
            if let file = Bundle.main.url(forResource: "THIRD_PARTY_LICENSES", withExtension: "txt") {
                NSWorkspace.shared.open(file)
            }
        default: break
        }
    }

    /// Not in the catalogue of actions yet: an item without a shortcut.
    static let shareBoardID = "boards.share_with_linked_servers"

    /// Whether the board on screen can be shared with linked servers; nil when no server is linked:
    /// there is no item then.
    var canShareBoard: Bool? {
        guard let runtime = connectedRuntime, runtime.canShareWithLinkedServers(nil) else { return nil }
        return runtime.selectedTab == .boards && runtime.sectionMenuActions[.boards]?.contains(Self.shareBoardID) == true
    }

    func shareBoard() { request(Self.shareBoardID, in: .boards) }

    /// Shows the section if needed, then asks its page, in the window in front.
    private func request(_ id: String, in section: MainTab) {
        guard let runtime else { return }
        runtime.selectedTab = section
        runtime.menuRequest = MenuRequest(actionID: id, windowNumber: controller.frontMainWindowNumber())
    }
}

/// A list of files that can show Quick Look for its selection, asked from the menu.
@MainActor
protocol MenuQuickLookResponder: AnyObject {
    func quickLookFromMenu()
}

/// The Settings pane to show; asked for by Help › Keyboard Shortcuts.
@MainActor
@Observable
final class SettingsNavigation {
    enum Pane: String, CaseIterable, Identifiable, Hashable {
        case general, chat, files, events, keyboard
        var id: String { rawValue }
    }

    static let shared = SettingsNavigation()
    var pane: Pane = .general
}

// MARK: - Pages

private struct MainWindowNumberKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    /// The number of the main window a view is in: the menus' requests go to the window in front.
    var mainWindowNumber: Int? {
        get { self[MainWindowNumberKey.self] }
        set { self[MainWindowNumberKey.self] = newValue }
    }
}

private struct SectionMenuActions: ViewModifier {
    @Environment(ConnectionRuntime.self) private var runtime
    @Environment(\.mainWindowNumber) private var windowNumber
    let section: MainTab
    let available: Set<String>?
    let perform: (String) -> Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: available, initial: true) { _, available in
                if let available { runtime.sectionMenuActions[section] = available }
            }
            .onChange(of: runtime.menuRequest, initial: true) { _, request in
                guard let request, MacMenuActions.section(of: scope(of: request.actionID)) == section else { return }
                if let wanted = request.windowNumber, let windowNumber, wanted != windowNumber { return }
                if perform(request.actionID) { runtime.menuRequest = nil }
            }
    }

    private func scope(of id: String) -> String {
        // chats.new_public is global but carried out by the chats page.
        if id == MacMenuActions.shareBoardID { return "boards" }
        return id == "chats.new_public" ? "chats" : ActionCatalog.bundled.action(id)?.scope ?? ""
    }
}

extension View {
    /// What the page of a section can do from the menus now (nil: says nothing), and how it does it.
    /// `perform` answers whether it carried out the action.
    func sectionMenuActions(_ section: MainTab, available: Set<String>?, perform: @escaping (String) -> Bool) -> some View {
        modifier(SectionMenuActions(section: section, available: available, perform: perform))
    }
}

// MARK: - The menu bar

@MainActor
enum MenuBarWatcher {
    private static var observer: NSObjectProtocol?
    private static var fullScreenObserver: NSObjectProtocol?

    /// Follows what is being typed in, and names the File menu « Connexion », as on every client.
    static func start(controller: ConnectionController, catalog: ActionCatalog = .bundled) {
        guard observer == nil else { return }
        ShortcutStore.shared.didChange = {
            applyShortcuts(of: .shared)
            QuickSearchHotKey.shared.refresh()
        }
        // macOS adds its Enter Full Screen when the View menu opens.
        fullScreenObserver = NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { hideSystemFullScreenItems() }
        }
        let language = ActionCatalog.language
        let connectionTitle = catalog.menu("connection")?.title.text(for: language) ?? "Connection"
        let newConnectionTitle = catalog.action("connection.new")?.title.text(for: language)
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let typing = NSApp.keyWindow?.firstResponder is NSText
                if controller.textHasFocus != typing { controller.textHasFocus = typing }
                hideSystemFullScreenItems()
                guard let item = NSApp.mainMenu?.items.first(where: { item in
                    item.submenu?.items.contains { $0.title == newConnectionTitle } == true
                }), item.title != connectionTitle else { return }
                item.title = connectionTitle
                item.submenu?.title = connectionTitle
            }
        }
    }
}

extension MenuBarWatcher {
    /// SwiftUI rebuilds the menu bar's items only when a menu is opened: until then the key
    /// equivalents of the items would stay the old ones. They are set here at once.
    static func applyShortcuts(of store: ShortcutStore) {
        guard let mainMenu = NSApp.mainMenu else { return }
        let language = ActionCatalog.language
        for action in store.actions {
            let menuTitle = store.catalog.menu(action.menu)?.title.text(for: language)
            let top = action.menu == "app" ? mainMenu.items.first : mainMenu.items.first { $0.title == menuTitle }
            guard let item = top?.submenu?.items.first(where: { $0.title == action.title.text(for: language) }) else { continue }
            let shortcut = store.shortcut(for: action.id)
            item.keyEquivalent = shortcut?.appKitKeyEquivalent ?? ""
            item.keyEquivalentModifierMask = shortcut?.modifierFlags ?? []
        }
    }

    /// macOS adds its own Enter Full Screen to the View menu: the catalogue's Plein écran stands for it.
    fileprivate static func hideSystemFullScreenItems() {
        for top in NSApp.mainMenu?.items ?? [] {
            for item in top.submenu?.items ?? [] where item.action == #selector(NSWindow.toggleFullScreen(_:)) && !item.isHidden {
                item.isHidden = true
            }
        }
    }
}

// MARK: - Keys

extension KeyShortcut {
    private static let functionKeys: [String: Int] = Dictionary(uniqueKeysWithValues: (1...12).map { ("F\($0)", NSF1FunctionKey + $0 - 1) })

    var keyEquivalent: KeyEquivalent? {
        switch key {
        case "Up": return .upArrow
        case "Down": return .downArrow
        case "Left": return .leftArrow
        case "Right": return .rightArrow
        case "Return": return .return
        case "Enter": return KeyEquivalent(Character(UnicodeScalar(UInt8(NSEnterCharacter))))
        case "Space": return .space
        case "Tab": return .tab
        case "Escape": return .escape
        case "Delete": return .deleteForward
        case "Backspace": return .delete
        default:
            if let code = Self.functionKeys[key], let scalar = UnicodeScalar(code) { return KeyEquivalent(Character(scalar)) }
            guard let character = key.lowercased().first, key.count == 1 else { return nil }
            return KeyEquivalent(character)
        }
    }

    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if modifiers.contains(.control) { result.insert(.control) }
        if modifiers.contains(.option) { result.insert(.option) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.command) { result.insert(.command) }
        return result
    }

    /// The key as an NSMenuItem holds it.
    var appKitKeyEquivalent: String? {
        keyEquivalent.map { String($0.character) }
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { result.insert(.control) }
        if modifiers.contains(.option) { result.insert(.option) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.command) { result.insert(.command) }
        return result
    }

    var keyboardShortcut: KeyboardShortcut? {
        keyEquivalent.map { KeyboardShortcut($0, modifiers: eventModifiers) }
    }

    private static let namedKeyCodes: [UInt16: String] = [
        126: "Up", 125: "Down", 123: "Left", 124: "Right", 36: "Return", 76: "Enter", 49: "Space", 48: "Tab",
        53: "Escape", 117: "Delete", 51: "Backspace",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12"
    ]
    /// The digits row, whatever the layout writes there (& é " ' … on a French keyboard).
    private static let digitKeyCodes: [UInt16: String] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0"
    ]

    /// The shortcut a key press is.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if let named = Self.namedKeyCodes[event.keyCode] ?? Self.digitKeyCodes[event.keyCode] {
            self.init(modifiers: modifiers, key: named)
            return
        }
        guard let characters = event.characters(byApplyingModifiers: []), characters.count == 1,
              let scalar = characters.unicodeScalars.first, !CharacterSet.controlCharacters.contains(scalar) else { return nil }
        self.init(modifiers: modifiers, key: characters)
    }
}

// MARK: - Items

struct MenuItemState {
    let shortcut: KeyboardShortcut?
    let isEnabled: Bool
}

/// The items of one menu of the catalogue, in groups, each with its effective shortcut.
struct CatalogMenuItems: View {
    let menu: String
    let actions: MacMenuActions
    let states: [String: MenuItemState]
    var only: Set<Int>?

    var body: some View {
        let language = ActionCatalog.language
        let groups = actions.store.catalog.macGroups(of: menu) { action in
            // Submenus (the favorites) are drawn by their own view.
            MacMenuActions.wired.contains(action.id) && action.submenu == nil && (only?.contains(action.group) ?? true)
        }
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group) { action in
                Button(action.title.text(for: language)) { actions.perform(action.id) }
                    .keyboardShortcut(states[action.id]?.shortcut)
                    .disabled(states[action.id]?.isEnabled != true)
            }
        }
    }
}
#endif
