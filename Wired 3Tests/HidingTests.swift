//
//  HidingTests.swift
//  Wired 3Tests
//
//  People hidden on a server, and reports to those who look after it.
//

import AppKit
import Foundation
import SwiftData
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

// Within these: both change what the settings say of the events, one test at a time.
extension MentionTests {
@MainActor
struct HidingTests {
    private final class Told { var all: [ConnectionController.Telling] = [] }

    @MainActor
    private struct Place {
        let controller: ConnectionController
        let runtime: ConnectionRuntime
        let told: Told
        var chat: Chat { runtime.chat(withID: 2)! }
        var rude: User { chat.users.first { $0.id == 2 }! }
    }

    /// A server of its own for each test: what is hidden is kept between two launches.
    private func makePlace(server: String = "\(UUID().uuidString.lowercased()).test", knowsReports: Bool = true) -> Place {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        let connection = AsyncConnection(withSpec: spec)
        connection.url = Url(withString: "wired://nark@\(server)")
        connection.socket = P7Socket(hostname: server, port: 4871, spec: spec)
        if !knowsReports {
            let older = WiredProtocolSpec.bundledSpec()!
            older.messagesByName["wired.report.send"] = nil
            connection.socket.remoteSpec = older
        }
        runtime.connection = connection
        runtime.status = .connected
        runtime.joined = true
        runtime.userID = 1
        runtime.chats = [Chat(id: 1, name: "Public Chat"), Chat(id: 2, name: "Workshop")]
        for chat in runtime.chats {
            chat.joined = true
            chat.users = [User(id: 1, nick: "Nark", icon: Data(), idle: false), User(id: 2, nick: "Rude", icon: Data(), idle: false),
                          User(id: 3, nick: "Léa", icon: Data(), idle: false)]
        }
        controller.runtimeStores = [runtime]
        runtime.loadHiddenPeople()
        for key in [WiredEventsStore.configurationsKey, WiredEventsStore.mentionsKey, ChatHighlightRule.storageKey] { UserDefaults.standard.removeObject(forKey: key) }
        for tag in [WiredEventTag.chatReceived, .messageReceived, .boardPostAdded, .chatInvitationReceived, .userChangedNick, .userLeft, .chatReactionReceived, .broadcastReceived] {
            WiredEventsStore.saveConfiguration(WiredEventConfiguration(tag: tag, playSound: true, notificationCenter: true))
        }
        let told = Told()
        controller.tells = { told.all.append($0) }
        return Place(controller: controller, runtime: runtime, told: told)
    }

    private func receive(_ name: String, _ fields: [String: Any], in place: Place) async {
        let message = P7Message(withName: name, spec: spec)
        for (field, value) in fields { message.addParameter(field: field, value: value) }
        await place.controller.handleMessage(message, connection: Connection(withSpec: spec), from: place.runtime.id)
    }

    private func say(_ text: String, by user: UInt32 = 2, in place: Place) async {
        await receive("wired.chat.say", ["wired.chat.id": UInt32(2), "wired.user.id": user, "wired.chat.say": text], in: place)
    }

    private func rename(_ user: UInt32, _ nick: String, in place: Place) async {
        for chat in [UInt32(1), 2] {
            await receive("wired.chat.user_status", ["wired.chat.id": chat, "wired.user.id": user, "wired.user.nick": nick, "wired.user.status": ""], in: place)
        }
    }

    private func leave(_ user: UInt32, in place: Place) async {
        for chat in [UInt32(1), 2] { await receive("wired.chat.user_leave", ["wired.chat.id": chat, "wired.user.id": user], in: place) }
    }

    // MARK: Chats

    @Test
    func whatAHiddenPersonWritesIsKeptButNeitherShownNorToldNorCounted() async {
        let place = makePlace(), chat = place.chat
        await say("hello Nark", in: place)
        await say("hi", by: 3, in: place)
        #expect(chat.unreadMessagesCount == 2 && chat.unreadMentionsCount == 1 && chat.mentionsToSee.count == 1)

        #expect(place.runtime.hide(nick: "rude ", userID: 2))
        #expect(chat.visibleMessages.map(\.text) == ["hi"] && chat.messages.count == 2)
        #expect(chat.unreadMessagesCount == 1 && chat.unreadMentionsCount == 0 && chat.mentionsToSee.isEmpty)
        #expect(place.runtime.totalUnreadNotifications == 1 && place.runtime.totalUnreadMentions == 0)

        place.told.all = []
        await say("Nark, are you there?", in: place)
        await receive("wired.chat.typing", ["wired.chat.id": UInt32(2), "wired.user.id": UInt32(2), "wired.chat.typing": true], in: place)
        await receive("wired.chat.user_status", ["wired.chat.id": UInt32(2), "wired.user.id": UInt32(2), "wired.user.nick": "Rude", "wired.user.status": "Look at me"], in: place)
        #expect(place.told.all.isEmpty)
        #expect(chat.activeTypingUserIDs.isEmpty)
        #expect(chat.previewText(matching: "") == "hi")
        #expect(chat.filteredMessages(matching: "there").isEmpty && !chat.matchesSearch("there"))
        #expect(chat.users.count == 3, "still in the list of those present")

        // The two messages are back in their place, and count as what they are: never read.
        place.runtime.show(nick: "Rude", userID: 2)
        #expect(chat.visibleMessages.map(\.text) == ["hello Nark", "hi", "Nark, are you there?"])
        #expect(chat.unreadMessagesCount == 3 && chat.unreadMentionsCount == 2 && chat.mentionsToSee.count == 2)
        await say("back", in: place)
        #expect(place.told.all.count == 1)
    }

    @Test
    func readingAChatLeavesWhatIsHiddenUnread() async {
        let place = makePlace(), chat = place.chat
        place.runtime.hide(nick: "Rude")
        await say("one", in: place)
        await say("two", by: 3, in: place)
        place.runtime.resetUnreads(chat)
        #expect(chat.totalUnreadCount == 0)
        place.runtime.show(nick: "Rude")
        #expect(chat.unreadMessagesCount == 1)
        place.runtime.resetUnreads(chat)
        place.runtime.hide(nick: "Rude")
        place.runtime.show(nick: "Rude")
        #expect(chat.totalUnreadCount == 0)
    }

    @Test
    func aHiddenPersonWhoChangesNicknameStaysHiddenUntilTheyLeave() async {
        let place = makePlace(), chat = place.chat, rude = place.rude
        place.runtime.hide(nick: "Rude", userID: 2)
        await rename(2, "Angel", in: place)
        await say("it is me", in: place)
        #expect(place.runtime.isHidden(rude) && place.runtime.isHidden(nick: "Angel"))
        #expect(chat.visibleMessages.allSatisfy { $0.type == .event } && place.told.all.isEmpty)

        // Gone: the nickname is free for others, but what was hidden does not come back.
        await leave(2, in: place)
        #expect(place.told.all.isEmpty)
        #expect(!place.runtime.isHidden(nick: "Angel"))
        #expect(!chat.visibleMessages.contains { $0.text == "it is me" })
        for chat in place.runtime.chats { chat.users.append(User(id: 9, nick: "Angel", icon: Data(), idle: false)) }
        await say("another Angel", by: 9, in: place)
        #expect(chat.visibleMessages.last?.text == "another Angel")
        place.runtime.show(nick: "Rude")
        #expect(chat.visibleMessages.contains { $0.text == "it is me" })
    }

    @Test
    func somebodyWhoTakesAHiddenNicknameIsHiddenAndCanBeShown() async {
        let place = makePlace()
        place.runtime.hide(nick: "Troll")
        await rename(3, "TROLL", in: place)
        await rename(3, "Léa", in: place)
        await say("hello", by: 3, in: place)
        #expect(place.chat.visibleMessages.filter { $0.type == .say }.isEmpty)
        place.runtime.show(nick: "Léa", userID: 3)
        #expect(place.chat.visibleMessages.filter { $0.type == .say }.count == 1)
        #expect(place.runtime.hiddenPeople.people.isEmpty)
    }

    @Test
    func nobodyHidesThemselves() async {
        let place = makePlace()
        #expect(!place.runtime.hide(nick: "nark") && !place.runtime.hide(nick: "Whoever", userID: 1))
        #expect(!place.runtime.canHide(nick: "NARK ") && place.runtime.canHide(nick: "Rude"))
        // Their own messages stay, even under a nickname they hid.
        place.runtime.hide(nick: "Rude")
        await rename(1, "Rude", in: place)
        await say("mine", by: 1, in: place)
        #expect(place.chat.visibleMessages.last?.text == "mine")
    }

    @Test
    func anInvitationWaits() async {
        let place = makePlace()
        place.runtime.hide(nick: "Rude", userID: 2)
        await receive("wired.chat.invitation", ["wired.chat.id": UInt32(7), "wired.user.id": UInt32(2)], in: place)
        #expect(place.runtime.pendingChatInvitation == nil && place.runtime.private_chats.isEmpty && place.told.all.isEmpty)
        place.runtime.show(nick: "Rude", userID: 2)
        #expect(place.runtime.pendingChatInvitation?.chatID == 7 && place.runtime.private_chats.count == 1)
    }

    /// The lines of the events repeat the text of the messages, when the user asks for them.
    @Test
    func aLineThatRepeatsAMessageGoesWithIt() async {
        let place = makePlace()
        WiredEventsStore.saveConfiguration(WiredEventConfiguration(tag: .messageReceived, postInChat: true))
        place.controller.tells = nil
        await receive("wired.message.message", ["wired.user.id": UInt32(2), "wired.message.message": "you fool"], in: place)
        let main = place.runtime.chat(withID: 1)
        #expect(main?.visibleMessages.contains { $0.text.contains("you fool") } == true)
        place.runtime.hide(nick: "Rude", userID: 2)
        #expect(main?.visibleMessages.contains { $0.text.contains("you fool") } == false)
        place.runtime.show(nick: "Rude", userID: 2)
        #expect(main?.visibleMessages.contains { $0.text.contains("you fool") } == true)
    }

    // MARK: Private messages

    @Test
    func aHiddenConversationComesBackWithWhatWasWrittenMeanwhile() async throws {
        let place = makePlace(), runtime = place.runtime
        await receive("wired.message.message", ["wired.user.id": UInt32(2), "wired.message.message": "one"], in: place)
        let conversation = try #require(runtime.messageConversations.first)
        runtime.selectedMessageConversationID = conversation.id
        #expect(runtime.totalUnreadPrivateMessages == 1)
        runtime.hide(nick: "Rude", userID: 2)
        #expect(conversation.isHidden && runtime.totalUnreadPrivateMessages == 0 && runtime.selectedMessageConversationID == nil)

        place.told.all = []
        await rename(2, "Angel", in: place)
        await receive("wired.message.message", ["wired.user.id": UInt32(2), "wired.message.message": "two"], in: place)
        #expect(place.told.all.isEmpty && runtime.totalUnreadPrivateMessages == 0)
        #expect(runtime.messageConversations.count == 1 && conversation.messages.count == 2)
        #expect(conversation.participantNick == "Rude", "the name it is hidden by, for the next launch")

        // An announcement to everybody is still shown.
        await receive("wired.message.broadcast", ["wired.user.id": UInt32(2), "wired.message.broadcast": "The server restarts"], in: place)
        #expect(place.told.all.count == 1 && runtime.totalUnreadPrivateMessages == 1)

        runtime.show(nick: "Angel", userID: 2)
        #expect(!conversation.isHidden && conversation.title == "Angel" && runtime.totalUnreadPrivateMessages == 3)
        #expect(runtime.hiddenPeople.people.isEmpty && HiddenPeopleStore.shared.people(on: runtime.serverKey).people.isEmpty)
    }

    @Test
    func anAccountKnownIsHiddenUnderAnyNicknameButNotTheOneVisitorsShare() {
        let place = makePlace(), runtime = place.runtime
        func write(_ login: String, _ nick: String) -> Bool {
            runtime.receiveOfflineMessage(fromLogin: login, senderNick: nick, text: "hello", date: Date(), isEncrypted: false).isHidden
        }
        #expect(!write("rude", "Rude"))
        runtime.hide(nick: "Rude", login: "rude")
        #expect(write("rude", "Renamed") && !write("lea", "Léa"))
        #expect(runtime.totalUnreadPrivateMessages == 1)
        runtime.hide(nick: "Visitor", login: "guest")
        #expect(!runtime.isHidden(User(id: 40, nick: "Other visitor", icon: Data(), idle: false)))
        #expect(runtime.hiddenPeople.people.map(\.login) == ["rude", nil])
    }

    // MARK: Boards

    private func makeThread(_ nick: String, in runtime: ConnectionRuntime) -> BoardThread {
        let board = runtime.boardsByPath["Help"] ?? Board(path: "Help")
        runtime.boardsByPath["Help"] = board
        runtime.boards = [board]
        board.threadsLoaded = true
        let thread = BoardThread(uuid: UUID().uuidString.lowercased(), boardPath: "Help", subject: "A question", nick: nick, postDate: Date())
        board.threads.append(thread)
        runtime.applyBoardThreadListState(to: thread)
        return thread
    }

    private func reply(_ text: String, by nick: String, to thread: BoardThread, replies: Int, in place: Place) async {
        let uuid = UUID().uuidString.lowercased()
        await receive("wired.board.thread_changed", [
            "wired.board.board": "Help", "wired.board.thread": thread.uuid, "wired.board.subject": thread.subject, "wired.board.replies": UInt32(replies),
            "wired.board.latest_reply": uuid, "wired.board.latest_reply_date": Date(), "wired.board.post": uuid, "wired.board.text": text,
            "wired.user.nick": nick, "wired.board.post_date": Date(), "wired.board.own_post": false
        ], in: place)
    }

    @Test
    func aThreadAndTheRepliesOfAHiddenPersonGoAndComeBack() async {
        let place = makePlace(), runtime = place.runtime
        let theirs = makeThread("Rude", in: runtime), other = makeThread("Léa", in: runtime)
        #expect(runtime.totalUnreadBoardPosts == 2)
        runtime.hide(nick: "Rude")
        let board = runtime.boardsByPath["Help"]
        #expect(board?.visibleThreads == [other] && board?.threads.count == 2 && runtime.totalUnreadBoardPosts == 1)

        // Read; then only the hidden person replies.
        runtime.markThreadAsRead(other)
        await reply("@Nark look", by: "Rude", to: other, replies: 1, in: place)
        await reply("and here", by: "Rude", to: other, replies: 2, in: place)
        #expect(!other.isUnreadThread && !other.hasUnreadMention && runtime.totalUnreadBoardPosts == 0 && place.told.all.isEmpty)
        // Somebody else then does.
        await reply("hello", by: "Léa", to: other, replies: 3, in: place)
        #expect(other.isUnreadThread && runtime.totalUnreadBoardPosts == 1 && place.told.all.count == 1)
        runtime.markThreadAsRead(other)
        await reply("again", by: "Rude", to: other, replies: 4, in: place)
        #expect(!other.isUnreadThread)

        runtime.show(nick: "Rude")
        #expect(other.isUnreadThread && other.hasUnreadMention && runtime.totalUnreadBoardMentions == 1)
        #expect(board?.visibleThreads.count == 2 && !theirs.isHidden && runtime.totalUnreadBoardPosts == 2)
        runtime.markThreadAsRead(other)
        #expect(!other.hasUnreadMention)
    }

    @Test
    func hidingLowersTheCountOfAThreadLeftUnread() async {
        let place = makePlace(), runtime = place.runtime, thread = makeThread("Léa", in: runtime)
        runtime.markThreadAsRead(thread)
        await reply("@Nark look", by: "Rude", to: thread, replies: 1, in: place)
        #expect(runtime.totalUnreadBoardPosts == 1 && runtime.totalUnreadBoardMentions == 1)
        runtime.hide(nick: "Rude")
        #expect(runtime.totalUnreadBoardPosts == 0 && runtime.totalUnreadBoardMentions == 0)
        // An unread reply of somebody else before that of the hidden person stays unread.
        await reply("first", by: "Léa", to: thread, replies: 2, in: place)
        await reply("second", by: "Rude", to: thread, replies: 3, in: place)
        #expect(thread.isUnreadThread)
    }

    /// The list of threads does not say who replied last: the posts do.
    @Test
    func thePostsOfAThreadTellWhoRepliedLast() async {
        let place = makePlace(), runtime = place.runtime, thread = makeThread("Léa", in: runtime)
        runtime.hide(nick: "Rude")
        runtime.markThreadAsRead(thread)
        let last = UUID().uuidString.lowercased()
        thread.lastReplyUUID = last
        runtime.refreshThreadUnreadState(for: thread)
        #expect(thread.isUnreadThread, "nobody knows yet")
        await receive("wired.board.thread", ["wired.board.thread": thread.uuid, "wired.board.text": "How?"], in: place)
        await receive("wired.board.post_list", ["wired.board.post": last, "wired.board.thread": thread.uuid, "wired.board.text": "No idea", "wired.user.nick": "Rude",
                                                "wired.board.post_date": Date(), "wired.board.own_post": false], in: place)
        await receive("wired.board.post_list.done", ["wired.board.thread": thread.uuid], in: place)
        #expect(thread.posts.count == 2 && thread.visiblePosts.count == 1)
        #expect(!thread.isUnreadThread && thread.unreadPostsCount == 0)
        runtime.show(nick: "Rude")
        #expect(thread.visiblePosts.count == 2 && thread.isUnreadThread && thread.unreadPostsCount == 1)
    }

    // MARK: People of other servers

    private func makeSharedThread(_ nick: String, in runtime: ConnectionRuntime) -> BoardThread {
        let path = "Shared by The Workshop/Tools", board = runtime.boardsByPath[path] ?? Board(path: path)
        board.origin = "The Workshop"
        board.threadsLoaded = true
        runtime.boardsByPath[board.path] = board
        let thread = BoardThread(uuid: UUID().uuidString.lowercased(), boardPath: board.path, subject: "Which drill?", nick: nick, postDate: Date())
        thread.authorServer = "The Workshop"
        board.threads.append(thread)
        runtime.applyBoardThreadListState(to: thread)
        return thread
    }

    @Test
    func somebodyOfAnotherServerIsNotTheOneOfTheSameNameHere() async throws {
        let place = makePlace(), runtime = place.runtime
        let here = makeThread("Rude", in: runtime), there = makeSharedThread("Rude", in: runtime), other = makeSharedThread("Paul", in: runtime)
        let subject = try #require(runtime.reportSubject(for: there))
        #expect(subject.name == "Rude · The Workshop")

        runtime.hide(nick: subject.nick, origin: subject.origin)
        #expect(there.isHidden && !here.isHidden && !other.isHidden && !runtime.isHidden(place.rude))
        #expect(HiddenPeopleStore(defaults: .standard).people(on: runtime.serverKey).people.map(\.origin) == ["The Workshop"])
        // Neither shown nor told; their replies neither.
        runtime.markThreadAsRead(other)
        let uuid = UUID().uuidString.lowercased()
        await receive("wired.board.thread_changed", [
            "wired.board.board": other.boardPath, "wired.board.thread": other.uuid, "wired.board.subject": other.subject, "wired.board.replies": UInt32(1),
            "wired.board.latest_reply": uuid, "wired.board.latest_reply_date": Date(), "wired.board.post": uuid, "wired.board.text": "no",
            "wired.user.nick": "Rude", "wired.federation.author": "The Workshop", "wired.board.post_date": Date(), "wired.board.own_post": false
        ], in: place)
        #expect(!other.isUnreadThread && place.told.all.isEmpty)

        runtime.show(nick: subject.nick, origin: subject.origin)
        #expect(!there.isHidden && other.isUnreadThread)
        runtime.hide(nick: "Rude")
        #expect(here.isHidden && !there.isHidden)
        // One may be called the same as the user, elsewhere.
        #expect(!runtime.canHide(nick: "Nark") || runtime.currentNick == nil)
        #expect(runtime.canHide(nick: "Nark", origin: "The Workshop"))
    }

    @Test
    func aReportOfSomebodyOfAnotherServerNamesItAndHoldsTheText() throws {
        let runtime = makePlace().runtime, thread = makeSharedThread("Rude", in: runtime)
        let reply = BoardPost(uuid: UUID().uuidString.lowercased(), threadUUID: thread.uuid, text: "you fool", nick: "Paul", postDate: Date())
        reply.authorServer = "The Workshop"
        let message = runtime.reportMessage(about: try #require(runtime.reportSubject(for: reply)), reason: .harassment, comment: "")
        #expect(message.string(forField: "wired.federation.author") == "The Workshop" && message.string(forField: "wired.user.nick") == "Paul")
        #expect(message.uuid(forField: "wired.board.post") == reply.uuid && message.string(forField: "wired.report.quote") == "you fool")
    }

    // MARK: Search Everywhere

    @Test
    func searchEverywhereLeavesOutWhoIsHidden() async throws {
        let place = makePlace(), runtime = place.runtime
        let schema = Schema([Bookmark.self, StoredChatMessage.self, StoredPrivateConversation.self, StoredPrivateMessage.self,
                             StoredBroadcastConversation.self, StoredBroadcastMessage.self, StoredMessageSelection.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        runtime.attach(modelContext: container.mainContext)
        let provider = QuickSearchLiveProvider(controller: place.controller, container: container)
        func found(_ text: String) -> [String] { provider.localResults(for: QuickSearchQuery(text)).map(\.title) }

        await say("a rare drill", in: place)
        await say("a rare plane", by: 3, in: place)
        await receive("wired.message.message", ["wired.user.id": UInt32(2), "wired.message.message": "a rare saw"], in: place)
        #expect(found("rare").sorted() == ["Léa", "Rude", "Rude"] && found("rude").contains("Rude"))
        runtime.hide(nick: "Rude", userID: 2)
        #expect(found("rare") == ["Léa"] && found("rude").isEmpty)
        #expect(!runtime.otherOnlineUsers.contains { $0.id == 2 })
        runtime.show(nick: "Rude", userID: 2)
        #expect(found("rare").count == 3)
    }

    // MARK: Kept on this Mac

    @Test
    func whoIsHiddenIsKeptForTheServerWhateverTheAccount() async throws {
        #expect(HiddenPeopleStore.key(forAddress: " Wired.Example.org:4871 ") == "wired.example.org")
        #expect(HiddenPeopleStore.key(forAddress: "wired.example.org:4872") == "wired.example.org:4872")
        #expect(HiddenPeopleStore.key(forAddress: "[::1]:4871") == "[::1]" && HiddenPeopleStore.key(forAddress: "fe80::4871") == "fe80::4871")
        #expect(HiddenPeopleStore.key(forConnection: "wired.example.org:4871|nark") == "wired.example.org")
        #expect(HiddenPeopleStore.key(forAddress: "") == nil)

        let server = "\(UUID().uuidString.lowercased()).test"
        let first = makePlace(server: server), second = makePlace(server: server)
        // Two accounts of the same server at once: both follow, and settings as well as menus change both.
        first.controller.runtimeStores = [first.runtime, second.runtime]
        first.runtime.hide(nick: "Rude", login: "rude", userID: 2)
        let other = ConnectionRuntime(id: UUID(), connectionController: first.controller)
        other.connection = second.runtime.connection
        first.controller.runtimeStores.append(other)
        first.runtime.hide(nick: "Léa")
        #expect(other.hiddenPeople.people.map(\.nick) == ["Léa"])

        let again = HiddenPeopleStore(defaults: .standard)
        #expect(again.people(on: server).people.map(\.nick) == ["Rude", "Léa"] && again.people(on: server).people.first?.login == "rude")
        #expect(again.people(on: "elsewhere.test").people.isEmpty)
        #expect(again.hides(nick: "RUDE", onConnection: "\(server)|somebody") && !again.hides(nick: "Rude", onConnection: "elsewhere.test|nark"))
        // The next launch.
        let later = makePlace(server: server)
        await say("hello", in: later)
        #expect(later.chat.visibleMessages.isEmpty)

        first.controller.show(again.people(on: server).people, on: server)
        #expect(first.runtime.hiddenPeople.people.isEmpty && other.hiddenPeople.people.isEmpty)
        #expect(HiddenPeopleStore(defaults: .standard).servers[server] == nil)
    }

    @Test
    func theHistoryOfAChatLeavesOutWhoIsHidden() async throws {
        let place = makePlace(), runtime = place.runtime
        let container = try ModelContainer(for: Schema([StoredChatMessage.self, StoredPrivateConversation.self, StoredPrivateMessage.self,
                                                        StoredBroadcastConversation.self, StoredBroadcastMessage.self, StoredMessageSelection.self]),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        runtime.attach(modelContext: ModelContext(container))
        for (nick, text) in [("Rude", "old and rude"), ("Léa", "old and kind")] {
            runtime.archiveChatMessage(ChatEvent(chat: place.chat, user: User(id: 77, nick: nick, icon: Data(), idle: false), type: .say, text: text), chatID: 2, chatName: "Workshop")
        }
        runtime.hide(nick: "Rude")
        #expect(runtime.searchArchivedMessages(for: place.chat, matching: "old").map(\.text) == ["old and kind"])
        let loaded = runtime.loadArchivedChatMessages(for: place.chat, before: Date().addingTimeInterval(60)).messages
        place.chat.messages = loaded
        #expect(loaded.count == 2 && place.chat.visibleMessages.map(\.text) == ["old and kind"])
        runtime.show(nick: "Rude")
        #expect(place.chat.visibleMessages.count == 2)
    }

    // MARK: Menus

    /// The menu of the message under the pointer, over its text too. Nothing is shown on screen.
    private func menu(over view: some View) async throws -> [String] {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: view)
        for _ in 0..<15 { try await Task.sleep(for: .milliseconds(40)); window.layoutIfNeeded() }
        for y in stride(from: 5, to: 200, by: 5) {
            let point = NSPoint(x: 120, y: y)
            guard let click = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            var view = window.contentView?.hitTest(point)
            while let current = view {
                if let menu = current.menu(for: click), !menu.items.isEmpty { return menu.items.map(\.title) }
                view = current.superview
            }
        }
        return []
    }

    @Test
    func theMenuOfAMessageOffersBothButNotOnOnesOwn() async throws {
        let place = makePlace(), runtime = place.runtime
        func items() async throws -> [String] {
            try await menu(over: ChatMessagesView(chat: place.chat).reportSheet(for: runtime).environment(runtime).environment(place.controller))
        }
        await say("a text long enough to be under the pointer", in: place)
        let expected = [String(localized: "Copy"), "", String(localized: "Hide “\("Rude")”"), String(localized: "Report…")]
        #expect(try await items() == expected)
        place.runtime.hide(nick: "Rude")
        await say("a text of mine long enough to be under the pointer", by: 1, in: place)
        #expect(try await items().isEmpty)
    }

    // MARK: Reports

    private func picture(_ name: String, _ type: String = "image/png") -> ChatAttachmentDescriptor {
        ChatAttachmentDescriptor(id: UUID().uuidString.lowercased(), name: name, mediaType: type, size: 1, sha256: "", inlinePreview: true, width: nil, height: nil)
    }

    @Test
    func aReportOfAChatMessageSaysWhereItWasAndQuotesIt() throws {
        let place = makePlace(), runtime = place.runtime
        let event = ChatEvent(chat: place.chat, user: place.rude, type: .say, text: "you fool", attachments: [picture("me.png"), picture("notes.pdf", "application/pdf")])
        let subject = try #require(runtime.reportSubject(for: event))
        let message = runtime.reportMessage(about: subject, reason: .harassment, comment: " " + String(repeating: "x", count: 1200))
        #expect(message.name == "wired.report.send")
        #expect(message.enumeration(forField: "wired.report.reason") == 2)
        #expect(message.string(forField: "wired.user.nick") == "Rude")
        #expect(message.uint32(forField: "wired.user.id") == 2 && message.uint32(forField: "wired.chat.id") == 2)
        #expect(message.string(forField: "wired.report.quote") == "you fool\n[picture: me.png]\n[file: notes.pdf]")
        #expect(message.string(forField: "wired.report.comment")?.count == 1000)
        #expect(message.uuid(forField: "wired.board.thread") == nil)

        // Gone since: the number is not that of somebody else.
        for chat in runtime.chats { chat.users.removeAll { $0.id == 2 } }
        #expect(runtime.reportSubject(for: event)?.userID == nil)
        #expect(runtime.reportSubject(for: ChatEvent(chat: place.chat, user: place.chat.users[0], type: .say, text: "mine")) == nil)
        #expect(runtime.reportSubject(for: place.chat.users[0]) == nil)
    }

    @Test
    func aReportOfAPrivateMessageHoldsNoChat() async throws {
        let place = makePlace(), runtime = place.runtime
        await receive("wired.message.message", ["wired.user.id": UInt32(2), "wired.message.message": "send me money"], in: place)
        let conversation = try #require(runtime.messageConversations.first), received = try #require(conversation.messages.first)
        let subject = try #require(runtime.reportSubject(for: received, in: conversation))
        let message = runtime.reportMessage(about: subject, reason: .spam, comment: "  ")
        #expect(message.enumeration(forField: "wired.report.reason") == 1)
        #expect(message.string(forField: "wired.report.quote") == "send me money")
        #expect(message.uint32(forField: "wired.user.id") == 2 && message.uint32(forField: "wired.chat.id") == nil)
        #expect(message.string(forField: "wired.report.comment") == nil)
        #expect(runtime.reportSubject(for: MessageEvent(senderNick: "Nark", senderUserID: 1, senderIcon: nil, text: "no", isFromCurrentUser: true), in: conversation) == nil)
    }

    @Test
    func aReportOfAThreadOrAReplyNamesItAndLeavesTheTextToTheServer() throws {
        let place = makePlace(), runtime = place.runtime, thread = makeThread("Rude", in: runtime)
        let body = BoardPost(uuid: "thread-root-\(thread.uuid)", threadUUID: thread.uuid, text: "Buy ![cheap.png](attachment://0f-1)", nick: "Rude", postDate: Date(), isThreadBody: true)
        let reply = BoardPost(uuid: UUID().uuidString.lowercased(), threadUUID: thread.uuid, text: "now", nick: "Léa", postDate: Date())
        thread.posts = [body, reply]
        let subject = try #require(runtime.reportSubject(for: thread))
        #expect(subject.quote == "A question\nBuy [picture: cheap.png]", "for the sheet")
        for subject in [subject, try #require(runtime.reportSubject(for: body))] {
            let message = runtime.reportMessage(about: subject, reason: .illegalContent, comment: "Look")
            #expect(message.uuid(forField: "wired.board.thread") == thread.uuid && message.uuid(forField: "wired.board.post") == nil)
            #expect(message.string(forField: "wired.report.quote") == nil && message.string(forField: "wired.report.comment") == "Look")
            #expect(message.string(forField: "wired.user.nick") == "Rude")
        }
        let message = runtime.reportMessage(about: try #require(runtime.reportSubject(for: reply)), reason: .other, comment: "")
        #expect(message.uuid(forField: "wired.board.post") == reply.uuid && message.string(forField: "wired.user.nick") == "Léa")
        #expect(message.enumeration(forField: "wired.report.reason") == 0)
        reply.isOwn = true
        #expect(runtime.reportSubject(for: reply) == nil)
    }

    @Test
    func aServerThatDoesNotKnowReportsIsNotSentAny() async {
        let older = makePlace(knowsReports: false), subject = ReportSubject(nick: "Rude", quote: "one\ntwo")
        #expect(!older.runtime.canSendReports && makePlace().runtime.canSendReports)
        await #expect(throws: ReportError.notReceived) { try await older.runtime.sendReport(about: subject, reason: .spam, comment: "") }

        func answer(_ value: UInt32) -> ReportError {
            let error = P7Message(withName: "wired.error", spec: spec)
            error.addParameter(field: "wired.error", value: value)
            return ConnectionRuntime.reportError(from: AsyncConnectionError.serverError(error))
        }
        #expect(answer(12) == .notReceived && answer(2) == .notReceived && answer(5) == .tooMany)
        let place = makePlace(), report = "Report: spam\n\nAbout: Paul\nWhere: boards"
        #expect(place.runtime.offlineText(report, isEncrypted: false) != report, "only those who receive reports")
        place.runtime.privileges = ["wired.account.user.ban_users": true]
        #expect(place.runtime.offlineText(report, isEncrypted: false) == report)
        #expect(place.runtime.offlineText("hello", isEncrypted: false) != "hello")
        #expect(ConnectionRuntime.copiedText(about: subject, reason: nil, comment: "see") == "Rude\n\n> one\n> two\n\nsee")
    }
}
}
