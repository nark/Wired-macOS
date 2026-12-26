//
//  MentionTests.swift
//  Wired 3Tests
//
//  Being named in a chat or on a board, and completing a nickname.
//

import AppKit
import Foundation
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
@Suite(.serialized)
struct MentionTests {
    private final class Told { var all: [ConnectionController.Telling] = [] }

    private func makeController(nick: String = "Nark") -> (ConnectionController, ConnectionRuntime, Told) {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        runtime.status = .connected
        runtime.userID = 1
        let chat = Chat(id: 1, name: "Public Chat"), other = Chat(id: 2, name: "Workshop")
        for chat in [chat, other] {
            chat.users = [User(id: 1, nick: nick, icon: Data(), idle: false), User(id: 2, nick: "Marc", icon: Data(), idle: false),
                          User(id: 3, nick: "Nark Junior", icon: Data(), idle: false), User(id: 4, nick: "nark", icon: Data(), idle: false)]
        }
        runtime.chats = [chat, other]
        controller.runtimeStores = [runtime]
        let told = Told()
        controller.tells = { told.all.append($0) }
        for key in [WiredEventsStore.configurationsKey, WiredEventsStore.mentionsKey, ChatHighlightRule.storageKey] { UserDefaults.standard.removeObject(forKey: key) }
        return (controller, runtime, told)
    }

    private func say(_ text: String, by user: UInt32 = 2, in chat: UInt32 = 2, me: Bool = false, to controller: ConnectionController, _ runtime: ConnectionRuntime) async {
        let name = me ? "wired.chat.me" : "wired.chat.say"
        let message = P7Message(withName: name, spec: spec)
        message.addParameter(field: "wired.chat.id", value: chat)
        message.addParameter(field: "wired.user.id", value: user)
        message.addParameter(field: name, value: text)
        await controller.handleMessage(message, connection: Connection(withSpec: spec), from: runtime.id)
    }

    // MARK: Chats

    @Test
    func aMentionIsToldOnceAndLeadsToItsMessage() async throws {
        let (controller, runtime, told) = makeController()
        await say("is @nark around?", to: controller, runtime)
        let chat = try #require(runtime.chat(withID: 2))
        let message = try #require(chat.messages.last)
        #expect(message.mentionedNick == "Nark")
        #expect(chat.unreadMessagesCount == 1 && chat.unreadMentionsCount == 1)
        #expect(chat.mentionsToSee == [message.id])
        #expect(runtime.totalUnreadMentions == 1)

        // On without having been asked for, with the sound of the system.
        #expect(told.all.count == 1)
        let notification = try #require(told.all.last?.notification)
        #expect(notification.tag == .mentioned)
        #expect(notification.showsInFront)
        #expect(notification.title?.contains("Marc") == true)
        #expect(notification.subtitle.contains("Workshop"))
        #expect(notification.target == NotificationTarget(connectionID: runtime.id, chatID: 2, messageID: message.id))
        #expect(told.all.last?.sound == nil)

        // Every way of telling once, when all the events that fit are on.
        for tag in [WiredEventTag.mentioned, .chatReceived] {
            WiredEventsStore.saveConfiguration(WiredEventConfiguration(tag: tag, playSound: true, sound: tag == .mentioned ? "Pop" : "Basso", notificationCenter: true))
        }
        await say("Nark?", to: controller, runtime)
        #expect(told.all.last?.sound == "Pop")
        #expect(told.all.last?.notification?.tag == .mentioned)
        await say("hello", to: controller, runtime)
        #expect(told.all.last?.sound == "Basso")
        #expect(told.all.last?.notification?.tag == .chatReceived)

        runtime.resetUnreads(chat)
        #expect(chat.unreadMentionsCount == 0)
        #expect(!chat.mentionsToSee.isEmpty, "read, but not seen yet")
        await say("waves at Nark", me: true, to: controller, runtime)
        #expect(chat.messages.last?.mentionedNick == "Nark")
    }

    /// The boards are fetched again after a reconnection, and their threads made anew.
    @Test
    func theMarkOfAThreadOutlivesAReconnection() {
        let (_, runtime, _) = makeController()
        func thread() -> BoardThread { BoardThread(uuid: "t-\(runtime.id)", boardPath: "a", subject: "s", nick: "Marc", postDate: Date()) }
        let first = thread(), again = thread(), last = thread()
        runtime.applyBoardThreadListState(to: first)
        runtime.markMention(in: first)
        runtime.applyBoardThreadListState(to: again)
        #expect(again.hasUnreadMention)
        runtime.markThreadAsRead(again)
        runtime.applyBoardThreadListState(to: last)
        #expect(!again.hasUnreadMention && !last.hasUnreadMention)
    }

    @Test
    func whatIsNoMentionTellsNothing() async throws {
        let (controller, runtime, told) = makeController()
        // By the user, here or from another device; inside a word; of somebody else whose name is longer.
        await say("Nark here", by: 1, to: controller, runtime)
        await say("Nark here", by: 4, to: controller, runtime)
        await say("a snarky narkose", to: controller, runtime)
        await say("ask @Nark Junior", to: controller, runtime)
        let chat = try #require(runtime.chat(withID: 2))
        #expect(chat.unreadMentionsCount == 0)
        #expect(chat.messages.allSatisfy { $0.mentionedNick == nil })
        #expect(told.all.allSatisfy { $0.notification == nil })
        await say("ask @Nark Junior, or Nark", to: controller, runtime)
        #expect(chat.unreadMentionsCount == 1)
    }

    /// The coloured words had never told of anything.
    @Test
    func aColouredWordIsAnEventOfItsOwn() async throws {
        let (controller, runtime, told) = makeController()
        WiredEventsStore.saveConfiguration(WiredEventConfiguration(tag: .highlightedChatReceived, notificationCenter: true))
        UserDefaults.standard.set(try JSONEncoder().encode([ChatHighlightRule(keyword: "Capacitor", color: CodableColor(red: 1, green: 1, blue: 0))]),
                                  forKey: ChatHighlightRule.storageKey)
        await say("new capacitors arrived", to: controller, runtime)
        #expect(told.all.last?.notification?.tag == .highlightedChatReceived)
        await say("nothing special", to: controller, runtime)
        #expect(told.all.last?.notification == nil)
        await say("Nark, capacitors!", to: controller, runtime)
        #expect(told.all.last?.notification?.tag == .mentioned)
        UserDefaults.standard.removeObject(forKey: ChatHighlightRule.storageKey)
    }

    @Test
    func theSettingsMadeForNicknamesAreCarriedOver() throws {
        let suite = "mentions-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(WiredEventsStore.configuration(for: .mentioned, defaults: defaults).notificationCenter)
        #expect(!WiredEventsStore.configuration(for: .highlightedChatReceived, defaults: defaults).notificationCenter)

        // As beta 28 wrote them.
        let former = [WiredEventConfiguration(tag: .highlightedChatReceived, playSound: true, sound: "Tink", bounceInDock: true),
                      WiredEventConfiguration(tag: .messageReceived, notificationCenter: true)]
        defaults.set(try JSONEncoder().encode(former), forKey: WiredEventsStore.configurationsKey)
        let mentioned = WiredEventsStore.configuration(for: .mentioned, defaults: defaults)
        #expect(mentioned == WiredEventConfiguration(tag: .mentioned, playSound: true, sound: "Tink", bounceInDock: true))
        #expect(WiredEventsStore.configuration(for: .mentionedOnBoard, defaults: defaults).sound == "Tink")

        // Changed since, it stays changed, and beta 28 can still read what it knows.
        var changed = mentioned
        changed.playSound = false
        WiredEventsStore.saveConfiguration(changed, defaults: defaults)
        #expect(!WiredEventsStore.configuration(for: .mentioned, defaults: defaults).playSound)
        #expect(WiredEventsStore.configuration(for: .messageReceived, defaults: defaults).notificationCenter)
        let raw = try #require(defaults.data(forKey: WiredEventsStore.configurationsKey))
        let tags = try #require(JSONSerialization.jsonObject(with: raw) as? [[String: Any]]).compactMap { $0["tag"] as? Int }
        #expect(tags.count == 18 && tags.allSatisfy { $0 <= 18 })
    }

    @Test
    func aNotificationRemembersWhereItLeads() {
        let targets = [NotificationTarget(connectionID: UUID(), chatID: 7, messageID: UUID()),
                       NotificationTarget(connectionID: UUID(), boardPath: "Help/Mac", threadUUID: "t", postUUID: "p"), NotificationTarget(connectionID: UUID())]
        for target in targets { #expect(NotificationTarget(target.userInfo) == target) }
        #expect(NotificationTarget(["connection": "nonsense"]) == nil)
        #expect(NotificationTarget([:]) == nil)
    }

    /// Wired may be opened by the click: nothing is there yet to show it.
    @Test
    func aClickWaitsForTheApplicationAndShowsTheChat() async throws {
        let (controller, runtime, _) = makeController()
        await say("Nark?", to: controller, runtime)
        let message = try #require(runtime.chat(withID: 2)?.messages.last)
        let router = NotificationRouter()
        runtime.selectedTab = .files
        router.open(NotificationTarget(connectionID: runtime.id, chatID: 2, messageID: message.id))
        #expect(runtime.selectedTab == .files)
        router.controller = controller
        #expect(runtime.selectedTab == .chats && runtime.selectedChatID == 2)
        #expect(runtime.chat(withID: 2)?.messageToShow == message.id)
        #expect(controller.requestedSelectionID == runtime.id)
        #expect(controller.requestedChat?.chatID == 2)

        router.open(NotificationTarget(connectionID: runtime.id, boardPath: "Help", threadUUID: "t", postUUID: "p"))
        #expect(runtime.selectedTab == .boards)
        #expect(runtime.requestedBoardPost?.threadUUID == "t" && runtime.requestedBoardPost?.postUUID == "p")
        // A message that is no longer there: the chat all the same.
        router.open(NotificationTarget(connectionID: runtime.id, chatID: 1, messageID: UUID()))
        #expect(runtime.selectedChatID == 1 && runtime.chat(withID: 1)?.messageToShow == nil)
        // A server that is gone: nothing breaks.
        router.open(NotificationTarget(connectionID: UUID(), chatID: 1))
    }

    // MARK: Boards

    private func post(_ text: String?, by nick: String = "Marc", thread: String, isNewThread: Bool = false, own: Bool = false, latest: String = UUID().uuidString.lowercased(),
                      to controller: ConnectionController, _ runtime: ConnectionRuntime) async {
        let message = P7Message(withName: isNewThread ? "wired.board.thread_added" : "wired.board.thread_changed", spec: spec)
        message.addParameter(field: "wired.board.board", value: "Help")
        message.addParameter(field: "wired.board.thread", value: thread)
        message.addParameter(field: "wired.board.subject", value: "A question")
        message.addParameter(field: "wired.board.replies", value: UInt32(isNewThread ? 0 : 1))
        message.addParameter(field: "wired.user.nick", value: nick)
        message.addParameter(field: "wired.board.post_date", value: Date())
        if let text { message.addParameter(field: "wired.board.text", value: text) }
        if isNewThread {
            message.addParameter(field: "wired.board.own_thread", value: own)
        } else {
            message.addParameter(field: "wired.board.latest_reply", value: latest)
            message.addParameter(field: "wired.board.post", value: latest)
            message.addParameter(field: "wired.board.own_post", value: own)
        }
        await controller.handleMessage(message, connection: Connection(withSpec: spec), from: runtime.id)
    }

    @Test
    func aPostThatNamesTheUserIsToldWhenItIsNew() async throws {
        let (controller, runtime, told) = makeController()
        runtime.boardsByPath["Help"] = Board(path: "Help")
        runtime.boards = [try #require(runtime.boardsByPath["Help"])]
        let uuid = UUID().uuidString.lowercased()
        await post("ask @Nark", thread: uuid, isNewThread: true, to: controller, runtime)
        let thread = try #require(runtime.thread(uuid: uuid))
        #expect(thread.hasUnreadMention && runtime.totalUnreadBoardMentions == 1)
        #expect(told.all.last?.notification?.tag == .mentionedOnBoard)
        #expect(told.all.last?.notification?.target?.threadUUID == uuid)
        runtime.markThreadAsRead(thread)
        #expect(!thread.hasUnreadMention)

        // Quoted from an older post, written by the user, or edited: not new.
        let latest = UUID().uuidString.lowercased()
        await post("> Marc: ask @Nark\nI agree", thread: uuid, latest: latest, to: controller, runtime)
        #expect(!thread.hasUnreadMention)
        await post("now @Nark", thread: uuid, latest: latest, to: controller, runtime)
        #expect(!thread.hasUnreadMention)
        await post("@Nark is me", by: "Nark", thread: uuid, own: true, to: controller, runtime)
        #expect(!thread.hasUnreadMention)
        await post("thanks Nark", thread: uuid, to: controller, runtime)
        #expect(thread.hasUnreadMention)
        #expect(told.all.last?.notification?.target?.postUUID != nil)
        // A server before beta 29 does not send the text of a new thread.
        await post(nil, thread: UUID().uuidString.lowercased(), isNewThread: true, to: controller, runtime)
        #expect(runtime.totalUnreadBoardMentions == 1)
    }

    // MARK: Completion

    @MainActor
    private final class Field {
        let completer = NickCompleter()
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.titled], backing: .buffered, defer: false)

        init(_ nicks: [String]) {
            window.isReleasedWhenClosed = false
            window.contentView = textView
            textView.allowsUndo = true
            completer.textView = textView
            completer.nicks = { nicks }
        }

        func type(_ text: String) {
            // Nobody presses keys here: each step is an event of its own.
            window.undoManager?.groupsByEvent = false
            window.undoManager?.beginUndoGrouping()
            defer {
                window.undoManager?.endUndoGrouping()
                window.undoManager?.groupsByEvent = true
            }
            for character in text {
                textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                completer.update()
            }
        }

        func press(_ command: Selector) -> Bool {
            // Nobody presses keys here: each step is an event of its own.
            window.undoManager?.groupsByEvent = false
            window.undoManager?.beginUndoGrouping()
            defer {
                window.undoManager?.endUndoGrouping()
                window.undoManager?.groupsByEvent = true
            }
            return completer.handles(command)
        }
    }

    private let returnKey = #selector(NSResponder.insertNewline(_:)), tab = #selector(NSResponder.insertTab(_:)), down = #selector(NSResponder.moveDown(_:)),
                escape = #selector(NSResponder.cancelOperation(_:))

    @Test
    func theListOpensAfterAnAtAndReturnChooses() {
        let field = Field(["Marc", "Léa", "Max"])
        field.type("hello ")
        #expect(field.completer.candidates.isEmpty)
        #expect(!field.press(returnKey), "Return still sends")
        field.type("@m")
        #expect(field.completer.candidates == ["Marc", "Max"])
        #expect(field.press(down) && field.press(returnKey))
        #expect(field.textView.string == "hello @Max ")
        #expect(field.textView.selectedRange() == NSRange(location: 11, length: 0))
        // One step back, as for anything typed.
        field.textView.undoManager?.undo()
        #expect(field.textView.string == "hello @m", "\(field.textView.string)")
    }

    @Test
    func tabCompletesWithoutAnAt() {
        let field = Field(["Marc", "Léa", "Max"])
        field.type("ask l")
        #expect(field.completer.candidates.isEmpty)
        #expect(field.press(tab))
        #expect(field.textView.string == "ask Léa ")
        field.type("and ma")
        #expect(field.press(tab))
        #expect(field.textView.string == "ask Léa and ma" && field.completer.candidates == ["Marc", "Max"])
        #expect(field.press(tab))
        #expect(field.textView.string == "ask Léa and Marc ")
        field.type("xyz")
        #expect(!field.press(tab), "a tab remains a tab")
    }

    @Test
    func escapeClosesTheListForThisWord() {
        let field = Field(["Marc", "Max"])
        field.type("@m")
        #expect(field.press(escape))
        #expect(field.completer.completion == nil)
        field.type("a")
        #expect(field.completer.completion == nil)
        #expect(!field.press(returnKey))
        field.type(" @m")
        #expect(field.completer.candidates.count == 2)
    }

    /// Accents and Japanese are composed in the text before they are typed: the keys belong to the input method.
    @Test
    func anInputMethodIsLeftAlone() {
        let field = Field(["Émile", "佐藤"])
        field.type("@")
        #expect(field.completer.candidates.count == 2)
        field.textView.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        field.completer.update()
        #expect(field.completer.completion == nil)
        #expect(!field.press(returnKey) && !field.press(tab) && !field.press(down))
        field.textView.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        field.completer.update()
        #expect(field.completer.candidates == ["Émile"])
        #expect(field.press(returnKey))
        #expect(field.textView.string == "@Émile ")
    }

    @Test
    func theNickIsSetOffWhereItIs() {
        let text = "Nark, see **this** and @nark but not narkose".attributedForChat().markingMentions(of: "Nark")
        let marked = text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        #expect(marked == ["Nark", "@nark"])
        #expect("Nark".attributedForChat().markingMentions(of: nil).runs.allSatisfy { $0.backgroundColor == nil })
    }
}

@MainActor
struct FolderSearchTests {
    private func makeModel(_ paths: [String]) -> (FilesViewModel, TestFileService) {
        let service = TestFileService()
        service.searchResults = paths.map { FileItem(($0 as NSString).lastPathComponent, path: $0) }
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        runtime.connection = AsyncConnection(withSpec: spec)
        let model = FilesViewModel()
        model.configure(fileService: service, runtime: runtime)
        model.columns = [FileColumn(path: "/", items: [FileItem("Music", path: "/Music", type: .directory)])]
        return (model, service)
    }

    private func found(_ model: FilesViewModel) -> [String] { model.columns.first?.items.map(\.path) ?? [] }

    @Test
    func theFolderIsThatOfTheBeginningAndIsAskedOfTheServer() async {
        let (model, service) = makeModel(["/Music/song.mp3", "/Musical/song.mp3", "/song.mp3", "/Music/Live/song.mp3"])
        await model.search(query: "song", from: "/Music")
        #expect(model.searchFolder == "/Music")
        #expect(service.searchedFolders == [nil], "the whole server at first")
        #expect(found(model).count == 4)

        // This server ignores the folder: what lies elsewhere is left out here.
        model.searchesFolderOnly = true
        await model.search(query: "song", from: "/Elsewhere")
        #expect(service.searchedFolders.last == "/Music")
        #expect(found(model) == ["/Music/song.mp3", "/Music/Live/song.mp3"])
        #expect(model.searchLimit == nil)

        // The choice is kept for the next search; at the top there is no folder to choose.
        await model.clearSearch()
        #expect(found(model) == ["/Music"])
        #expect(model.searchesFolderOnly && model.searchFolder == nil)
        await model.search(query: "song", from: "/")
        #expect(model.searchFolder == nil && found(model).count == 4)
    }

    @Test
    func aFullAnswerIsSaid() async {
        let (model, _) = makeModel((0..<1_000).map { "/Music/song \($0).mp3" })
        await model.search(query: "song", from: "/Music")
        #expect(model.searchLimit == .reached)
        let (other, _) = makeModel((0..<1_000).map { $0 < 3 ? "/Music/song \($0).mp3" : "/Elsewhere/song \($0).mp3" })
        other.searchesFolderOnly = true
        await other.search(query: "song", from: "/Music")
        #expect(found(other).count == 3 && other.searchLimit == .reachedElsewhere)
    }
}
