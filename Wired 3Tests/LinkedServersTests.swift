//
//  LinkedServersTests.swift
//  Wired 3Tests
//
//  Servers linked with this one: their administration, their invitations and the boards they share.
//

import AppKit
import Foundation
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
@Suite(.serialized)
struct LinkedServersTests {
    private final class Told { var all: [ConnectionController.Telling] = [] }

    private let root = "Shared by The Workshop"
    private let threadUUID = UUID().uuidString.lowercased()

    private func makeController() -> (ConnectionController, ConnectionRuntime, Told) {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        runtime.status = .connected
        controller.runtimeStores = [runtime]
        let told = Told()
        controller.tells = { told.all.append($0) }
        return (controller, runtime, told)
    }

    private func message(_ name: String, _ fields: [String: Any]) -> P7Message {
        let message = P7Message(withName: name, spec: spec)
        for (field, value) in fields { message.addParameter(field: field, value: value) }
        return message
    }

    private func receive(_ name: String, _ fields: [String: Any], _ controller: ConnectionController, _ runtime: ConnectionRuntime) async {
        await controller.handleMessage(message(name, fields), connection: Connection(withSpec: spec), from: runtime.id)
    }

    /// « Shared by The Workshop », with « Tools » and one thread in it, beside a board of this server.
    private func withBranch() async throws -> (ConnectionController, ConnectionRuntime, Told, BoardThread) {
        let (controller, runtime, told) = makeController()
        await receive("wired.board.board_list", ["wired.board.board": "Seeds", "wired.board.readable": true, "wired.board.writable": true], controller, runtime)
        for path in [root, root + "/Tools"] {
            await receive("wired.board.board_list", shared(path), controller, runtime)
        }
        await receive("wired.board.board_list.done", [:], controller, runtime)
        for board in runtime.boardsByPath.values { board.threadsLoaded = true }
        await receive("wired.board.thread_added", thread(threadUUID, "Which drill for oak?", text: "I keep burning the bits."), controller, runtime)
        return (controller, runtime, told, try #require(runtime.thread(uuid: threadUUID)))
    }

    private func shared(_ path: String, available: Bool = true, readable: Bool = true) -> [String: Any] {
        ["wired.board.board": path, "wired.board.readable": readable, "wired.board.writable": false,
         "wired.federation.origin": "The Workshop", "wired.federation.available": available]
    }

    private func thread(_ uuid: String, _ subject: String, text: String) -> [String: Any] {
        ["wired.board.board": root + "/Tools", "wired.board.thread": uuid, "wired.board.subject": subject, "wired.board.text": text,
         "wired.user.nick": "Paul", "wired.board.post_date": Date(), "wired.board.replies": UInt32(0), "wired.board.own_thread": false,
         "wired.federation.author": "The Workshop"]
    }

    private func link(_ name: String = "The Workshop", shown: Bool = true, offered: UInt32 = 0, shared: [String] = [], offers: [String] = [],
                      state: UInt32 = 0) throws -> LinkedServer {
        try #require(LinkedServer(message("wired.federation.link_list", [
            "wired.federation.link": UUID().uuidString, "wired.federation.name": name, "wired.federation.address": "workshop.example",
            "wired.federation.state": state, "wired.federation.shown": shown, "wired.federation.offered": offered,
            "wired.federation.shared_boards": shared, "wired.federation.offered_boards": offers
        ])))
    }

    private func invitation() throws -> ServerInvitation {
        let fingerprints = try #require(ServerFingerprints(identity: String(repeating: "ab", count: 32), postQuantum: String(repeating: "cd", count: 32)))
        let address = try #require(ServerAddress("workshop.example:4900"))
        return try #require(ServerInvitation(number: UUID(), token: Data(repeating: 7, count: 32), address: address, fingerprints: fingerprints, name: "The Workshop"))
    }

    // MARK: Links

    @Test
    func aLinkSaysWhatItShares() throws {
        let server = try link(shown: false, offered: 3, shared: ["Tools", "News"], offers: ["Seeds", "Garden"], state: 3)
        #expect(server.state == .identityChanged)
        #expect(server.waitsToBeShown && server.offered == 3)
        #expect(LinkedServerRow.sharedText(server).contains("Tools, News"))
        #expect(LinkedServerRow.offerText(server).contains("Seeds, Garden"))
        // Those that follow a ticked board, and not those that only begin like it.
        #expect(server.boardSharing("Tools/Lathes") == "Tools")
        #expect(server.boardSharing("Tools") == nil && server.boardSharing("Toolsmiths") == nil)
        // The names are not known yet after a restart of the server: the count is.
        let unnamed = LinkedServerRow.offerText(try link(shown: false, offered: 3))
        #expect(unnamed.contains("3") && !unnamed.contains(":"))
        #expect(LinkedServer(message("wired.federation.link_list", ["wired.federation.name": "Nobody"])) == nil)
    }

    @Test
    func onlyTheOneWhoInvitedIsToldOfANewLink() throws {
        // Both sides show at once what the other shares: only the invitation tells who accepted.
        let old = try link("Old", shown: true), new = try link("New", shown: true)
        #expect(LinkedServer.justAccepted(before: nil, after: [old, new], usedInvitation: true).isEmpty, "found when connecting")
        #expect(LinkedServer.justAccepted(before: [old], after: [old, new], usedInvitation: true) == [new])
        #expect(LinkedServer.justAccepted(before: [old], after: [old, new], usedInvitation: false).isEmpty, "accepted here")
        #expect(LinkedServer.justAccepted(before: [old, new], after: [old], usedInvitation: true).isEmpty)
    }

    @Test
    func theAdministrationNeedsARecentServerAndTheRight() {
        let (_, runtime, _) = makeController()
        #expect(!runtime.canManageLinkedServers)
        #expect(!runtime.canShareWithLinkedServers(Board(path: "Tools")))
    }

    // MARK: Invitations

    @Test
    func anInvitationIsNeverAnAddressToConnectTo() throws {
        let url = try #require(URL(string: try invitation().url))
        #expect(InvitationLink.isInvitation(url))
        #expect(try InvitationLink.isInvitation(#require(URL(string: "wired3://workshop.example/?invite=damaged"))))
        #expect(try !InvitationLink.isInvitation(#require(URL(string: "wired3://workshop.example/"))))
        #expect(try !InvitationLink.isInvitation(#require(URL(string: "https://workshop.example/?invite=1"))))
        let (controller, runtime, _) = makeController()
        #expect(controller.handleIncomingURL(url) == nil)
        #expect(controller.runtimeStores.map(\.id) == [runtime.id])
    }

    @Test
    func anInvitationOpensInTheAdministrationOfItsServer() throws {
        let (controller, runtime, _) = makeController()
        let previous = UserDefaults.standard.string(forKey: "serverSettingsSelectedCategory")
        defer { UserDefaults.standard.set(previous, forKey: "serverSettingsSelectedCategory") }
        let code = try invitation().code
        controller.showInvitation(code, on: runtime)
        #expect(runtime.invitationToAccept == code)
        #expect(runtime.selectedTab == .settings)
        #expect(controller.activeConnectionID == runtime.id)
        #expect(UserDefaults.standard.string(forKey: "serverSettingsSelectedCategory") == ServerSettingsCategory.linkedServers.rawValue)
    }

    @Test
    func aNewInvitationDoesNotPrintItsCode() throws {
        let secret = try invitation()
        let new = try #require(NewInvitation(message("wired.federation.invitation", ["wired.federation.code": secret.code, "wired.federation.url": secret.url])))
        #expect(new.code == secret.code)
        #expect(!"\(new)".contains("WIRED1") && !String(reflecting: new).contains("WIRED1"))
    }

    @Test(arguments: ["127.0.0.1", "10.1.2.3", "192.168.1.4:4871", "172.20.0.1", "169.254.1.1", "localhost", "macbook.local"])
    func anAddressOfThisNetworkIsLocal(_ text: String) throws { #expect(try #require(ServerAddress(text)).isLocal) }

    @Test(arguments: ["wired.example", "8.8.8.8", "172.32.0.1", "192.169.1.1:4900", "10.example.org"])
    func anotherAddressIsNot(_ text: String) throws { #expect(try !#require(ServerAddress(text)).isLocal) }

    @Test
    func eachRefusalSaysWhatToDo() throws {
        let invitation = try invitation()
        var sentences: Set<String> = []
        for error in LinkedServerError.allCases {
            let answer = message("wired.error", ["wired.error": error.rawValue])
            #expect(LinkedServerError(answer) == error)
            #expect(LinkedServerError(AsyncConnectionError.serverError(answer)) == error)
            sentences.insert(error.sentence(for: invitation, ownAddress: "garden.example"))
        }
        #expect(sentences.count == LinkedServerError.allCases.count)
        #expect(LinkedServerError.callbackFailed.sentence(for: invitation, ownAddress: "garden.example").contains("garden.example"))
        #expect(LinkedServerError(message("wired.error", ["wired.error": UInt32(1)])) == nil)
        #expect(LinkedServerError(message("wired.okay", [:])) == nil)
    }

    // MARK: Reading

    @Test
    func whatIsSharedComesNamedAndReadOnly() async throws {
        let (_, runtime, told, thread) = try await withBranch()
        let branch = try #require(runtime.board(path: root)), tools = try #require(runtime.board(path: root + "/Tools"))
        #expect(branch.isLinkedRoot && !tools.isLinkedRoot && tools.isFromLinkedServer)
        #expect(branch.displayName == String(format: String(localized: "Shared by %@"), "The Workshop"))
        #expect(!tools.writable)
        #expect(runtime.board(path: "Seeds")?.isFromLinkedServer == false)
        #expect(runtime.isFromLinkedServer(thread))
        #expect(thread.nick == "Paul" && thread.author == "Paul · The Workshop")
        // Counted and told like any other.
        #expect(tools.unreadPostsCount == 1)
        #expect(told.all.count == 1)
    }

    @Test
    func aNameGivenByTheAdministratorIsKept() {
        let board = Board(path: "Our neighbours")
        board.origin = "The Workshop"
        #expect(board.displayName == "Our neighbours")
        let twice = Board(path: "Shared by The Workshop (workshop.example)")
        twice.origin = "The Workshop"
        #expect(twice.displayName.hasSuffix(" (workshop.example)"))
        let slash = Board(path: "Shared by A-B")
        slash.origin = "A/B"
        #expect(slash.displayName.hasSuffix("A/B"))
        #expect(Board(path: "Shared by The Workshop").displayName == "Shared by The Workshop", "a board of this server keeps its name")
    }

    @Test
    func theCutGreysTheWholeBranchAndNothingElse() async throws {
        let (controller, runtime, _, thread) = try await withBranch()
        thread.postsLoaded = true
        await receive("wired.board.board_info_changed", shared(root, available: false), controller, runtime)
        #expect(runtime.boardsByPath.values.filter { !$0.isAvailable }.map(\.path).sorted() == [root, root + "/Tools"])
        #expect(runtime.thread(uuid: threadUUID) != nil, "its threads stay in the list")
        #expect(!thread.isStale)
        await receive("wired.board.board_info_changed", shared(root), controller, runtime)
        #expect(!runtime.boardsByPath.values.contains { !$0.isAvailable })
        #expect(thread.isStale, "read again: what was said meanwhile was missed")
        // Hidden from this account.
        await receive("wired.board.board_info_changed", shared(root, readable: false), controller, runtime)
        #expect(runtime.boardsByPath.keys.sorted() == ["Seeds"])
        #expect(runtime.boards.map(\.path) == ["Seeds"])
    }

    @Test
    func whatWasMissedIsCountedButNotToldOneByOne() async throws {
        let (controller, runtime, told, _) = try await withBranch()
        let before = told.all.count
        await receive("wired.board.thread_added", thread(UUID().uuidString.lowercased(), "Glue", text: ""), controller, runtime)
        #expect(told.all.count == before)
        #expect(runtime.board(path: root + "/Tools")?.unreadPostsCount == 2)
    }

    @Test
    func aRenamedBranchKeepsItsPlace() async throws {
        let (controller, runtime, _, _) = try await withBranch()
        for path in [root + "/Tools", root] { await receive("wired.board.board_deleted", ["wired.board.board": path], controller, runtime) }
        #expect(runtime.boardsByPath.keys.sorted() == ["Seeds"])
        for path in ["Neighbours", "Neighbours/Tools"] { await receive("wired.board.board_added", shared(path), controller, runtime) }
        #expect(runtime.pendingLinkedRootRemaps.map(\.from) == [root] && runtime.pendingLinkedRootRemaps.map(\.to) == ["Neighbours"])
        #expect(runtime.boards.first { $0.path == "Neighbours" }?.children?.map(\.path) == ["Neighbours/Tools"])
        #expect(runtime.displayPath("Neighbours/Tools") == "Neighbours/Tools")
    }

    @Test
    func aPathIsWrittenInTheLanguageOfTheUser() async throws {
        let (_, runtime, _, _) = try await withBranch()
        #expect(runtime.displayPath(root + "/Tools") == String(format: String(localized: "Shared by %@"), "The Workshop") + "/Tools")
        #expect(runtime.displayPath("Seeds") == "Seeds")
        #expect(runtime.displayPath("").isEmpty)
    }

    @Test
    func thePermissionsOfEveryoneAreNotThoseOfThisUser() {
        let board = Board(path: "Tools/Staff", readable: true, writable: true)
        board.apply(message("wired.board.board_info", ["wired.board.board": "Tools/Staff", "wired.board.everyone.read": false, "wired.board.everyone.write": false]))
        #expect(board.readable && board.writable && !board.everyoneRead)
    }

    @Test
    func onlyTheHighestPrivateBoardsAreNamed() {
        #expect(ShareBoardView.leftOut(["Tools/Lathes": true, "Tools/Staff": false, "Tools/Staff/Pay": false, "Tools/Board": false]) == ["Board", "Staff"])
        #expect(ShareBoardView.leftOut([:]).isEmpty)
    }

    /// Built for real, with a branch that goes while it is on screen.
    @Test
    func theBoardsLiveWithABranchThatGoes() async throws {
        let (controller, runtime, _, thread) = try await withBranch()
        thread.postsLoaded = true
        thread.posts = [BoardPost(uuid: "thread-root-\(threadUUID)", threadUUID: threadUUID, text: "I keep burning the bits.", nick: "Paul", postDate: Date(), isThreadBody: true)]
        runtime.selectedTab = .boards
        runtime.selectedBoardPath = root + "/Tools"
        runtime.selectedThreadUUID = threadUUID
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: BoardsView().environment(runtime).environment(controller)
            .environment(ErrorLogStore()).environment(ErrorToastCenter()))
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(30)); window.layoutIfNeeded() }
        #expect(runtime.selectedThreadUUID == threadUUID)
        for path in [root + "/Tools", root] { await receive("wired.board.board_deleted", ["wired.board.board": path], controller, runtime) }
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(30)); window.layoutIfNeeded() }
        #expect(runtime.thread(uuid: threadUUID) == nil)
        #expect(runtime.boards.map(\.path) == ["Seeds"])
    }

    // MARK: Writing in what is shared

    private func allow(_ writable: Bool, _ controller: ConnectionController, _ runtime: ConnectionRuntime) async {
        await receive("wired.board.board_list", shared(root + "/Tools").merging(["wired.board.writable": writable]) { $1 }, controller, runtime)
    }

    @Test
    func oneWritesWhereItIsAllowedAndOnlyChangesOnesOwn() async throws {
        let (controller, runtime, _, thread) = try await withBranch()
        let board = try #require(runtime.board(path: root + "/Tools"))
        runtime.privileges = Dictionary(uniqueKeysWithValues: ["add_threads", "add_posts", "edit_own_threads_and_posts", "edit_all_threads_and_posts",
                                                               "delete_own_threads_and_posts", "delete_all_threads_and_posts"].map { ("wired.account.board.\($0)", true) })
        #expect(!runtime.canOpenThread(in: board) && !runtime.canAnswer(in: board) && !runtime.canChange(.edit, isOwn: true, in: thread))
        await allow(true, controller, runtime)
        #expect(runtime.canOpenThread(in: board) && runtime.canAnswer(in: board) && board.refusesFiles != nil)
        #expect(runtime.canChange(.edit, isOwn: true, in: thread) && runtime.canChange(.delete, isOwn: true, in: thread))
        #expect(!runtime.canChange(.edit, isOwn: false, in: thread) && !runtime.canChange(.delete, isOwn: false, in: thread))
        runtime.privileges = [:]
        #expect(!runtime.canOpenThread(in: board) && !runtime.canAnswer(in: board))
    }

    @Test
    func somebodyOfThisServerWhoWritesThereIsNamedWithoutAServer() async throws {
        let (controller, runtime, told, thread) = try await withBranch()
        let uuid = UUID().uuidString.lowercased()
        await receive("wired.board.thread_changed", [
            "wired.board.board": thread.boardPath, "wired.board.thread": thread.uuid, "wired.board.subject": thread.subject, "wired.board.replies": UInt32(1),
            "wired.board.latest_reply": uuid, "wired.board.latest_reply_date": Date(), "wired.board.post": uuid, "wired.board.text": "Slower.",
            "wired.user.nick": "Ines", "wired.board.post_date": Date(), "wired.board.own_post": false
        ], controller, runtime)
        #expect(thread.replyOrigins[uuid]?.nick == "Ines" && thread.replyOrigins[uuid]?.server == nil)
        #expect(told.all.count == 2 && thread.authorServer == "The Workshop")
    }

    @Test
    func publishingIsConfirmedOnceForEachBoard() async throws {
        let (_, runtime, _, _) = try await withBranch()
        let connection = AsyncConnection(withSpec: spec)
        connection.url = Url(withString: "wired://nark@\(UUID().uuidString.lowercased()).test")
        runtime.connection = connection
        let tools = try #require(runtime.board(path: root + "/Tools"))
        let lathes = Board(path: root + "/Tools/Lathes")
        lathes.origin = "The Workshop"
        #expect(runtime.serverToConfirm(for: runtime.board(path: "Seeds")) == nil)
        #expect(runtime.serverToConfirm(for: tools) == "The Workshop")
        runtime.confirmPublishing(in: tools)
        #expect(runtime.serverToConfirm(for: tools) == nil && runtime.serverToConfirm(for: lathes) == "The Workshop")
        // The branch renamed here: the same board.
        let renamed = Board(path: "Neighbours/Tools")
        renamed.origin = "The Workshop"
        #expect(runtime.serverToConfirm(for: renamed) == nil)
    }

    @Test
    func aRefusalIsSaidInWords() {
        let (_, runtime, _) = makeController()
        func said(_ code: UInt32, holdsText: Bool = true) -> String {
            runtime.sentence(for: message("wired.error", ["wired.error": code]), from: "The Workshop", holdsText: holdsText)
        }
        let all = [said(33), said(33, holdsText: false), said(37), said(5)]
        #expect(Set(all).count == 4 && [0, 1, 3].allSatisfy { all[$0].contains("The Workshop") })
    }

    @Test
    func aThreadOpenedFromElsewhereUnfoldsItsSection() async throws {
        let (controller, runtime, _, thread) = try await withBranch()
        let key = "boards.expandedPaths.\(runtime.id.uuidString)", opened = "boards.openedLinkedServers.\(runtime.id.uuidString)"
        func unfolded() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        UserDefaults.standard.set([String](), forKey: key)
        UserDefaults.standard.set(["The Workshop"], forKey: opened)
        defer { for key in [key, opened] { UserDefaults.standard.removeObject(forKey: key) } }
        runtime.selectedTab = .boards
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: BoardsView().environment(runtime).environment(controller)
            .environment(ErrorLogStore()).environment(ErrorToastCenter()))
        for _ in 0..<15 { try await Task.sleep(for: .milliseconds(40)); window.layoutIfNeeded() }
        #expect(!unfolded().contains(root), "as it was left")
        runtime.show(WiredLink(.thread(board: thread.boardPath, thread: thread.uuid, post: nil)))
        for _ in 0..<50 where !unfolded().contains(root) { try await Task.sleep(for: .milliseconds(40)); window.layoutIfNeeded() }
        #expect(unfolded().contains(root) && runtime.selectedThreadUUID == thread.uuid)
    }

    // MARK: Read elsewhere

    @Test
    func aBoardSaysWhoElseReadsIt() async throws {
        let (controller, runtime, _) = makeController()
        let fields: [String: Any] = ["wired.board.board": "Tools", "wired.board.readable": true, "wired.board.writable": true]
        await receive("wired.board.board_list", fields.merging(["wired.federation.shared_with": ["Garden Exchange"]]) { $1 }, controller, runtime)
        let board = try #require(runtime.board(path: "Tools"))
        #expect(board.sharedWith == ["Garden Exchange"] && !board.isFromLinkedServer)
        // Said again without it: nobody else reads it any more, and what the page shows stays.
        board.threads = [BoardThread(uuid: threadUUID, boardPath: "Tools", subject: "Glue", nick: "Ines", postDate: Date())]
        await receive("wired.board.board_list", fields, controller, runtime)
        #expect(board.sharedWith.isEmpty)
        #expect(runtime.board(path: "Tools") === board && board.threads.count == 1)
    }

    @Test
    func onlyTheBoardThatWasSharedIsMarked() async throws {
        let (controller, runtime, _) = makeController()
        for (path, servers) in [("Tools", ["Garden Exchange"]), ("Tools/Lathes", ["Garden Exchange"]), ("Tools/Drills", ["Garden Exchange", "Attic"]),
                                ("Tools/Staff", []), ("News", [])] {
            await receive("wired.board.board_list", ["wired.board.board": path, "wired.board.readable": true, "wired.board.writable": true,
                                                     "wired.federation.shared_with": servers], controller, runtime)
        }
        func marked(_ path: String) throws -> Int { runtime.serversToMark(try #require(runtime.board(path: path))).count }
        #expect(try ["Tools", "Tools/Lathes", "Tools/Drills", "Tools/Staff", "News"].map(marked) == [1, 0, 2, 0, 0])

        guard let folder = ProcessInfo.processInfo.environment["WIRED_PICTURES"] else { return }
        let lounge = Chat(id: 2, name: "Wired")
        lounge.sharedWith = ["Garden Exchange"]
        let rows = VStack(alignment: .leading, spacing: 8) {
            ForEach(["Tools", "Tools/Lathes", "News"], id: \.self) { path in runtime.board(path: path).map { BoardRowView(board: $0) } }
            Divider()
            ChatRowView(chat: Chat(id: 1, name: "Public Chat"))
            ChatRowView(chat: lounge)
        }
        let image = ImageRenderer(content: rows.padding().frame(width: 280).background(.white).environment(runtime))
        image.scale = 2
        try image.nsImage?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("marks.png"))
    }

    @Test
    func beyondThreeServersTheyAreCounted() {
        #expect(ReadElsewhere.line([]) == nil && ReadElsewhere.notice([]) == nil)
        #expect(ReadElsewhere.line(["A", "B", "C"])?.contains("A") == true)
        #expect(ReadElsewhere.tooltip(["A", "B", "C"]).isEmpty)
        let many = ["Alder", "Birch", "Cedar", "Date", "Elm"]
        #expect(ReadElsewhere.line(many)?.contains("5") == true && ReadElsewhere.line(many)?.contains("Alder") == false)
        #expect(ReadElsewhere.tooltip(many).contains("Alder"))
    }

    // MARK: Events

    @Test
    func theEventsOfLinksAreWritten() {
        let events: [WiredServerEvent] = [.federationCreatedInvitation, .federationCancelledInvitation, .federationLinkedServer, .federationSuspendedLink,
                                          .federationUnlinkedServer, .federationOpenedShare, .federationClosedShare]
        for event in events {
            #expect(!event.localizedMessage(parameters: []).isEmpty)
            let isShare = event == .federationOpenedShare || event == .federationClosedShare
            let text = event.localizedMessage(parameters: isShare ? ["Tools", "The Workshop", "workshop.example"] : ["The Workshop", "workshop.example"])
            #expect(event == .federationCreatedInvitation || event == .federationCancelledInvitation || text.contains("The Workshop"))
        }
    }
}
