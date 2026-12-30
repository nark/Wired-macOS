//
//  HidingPicturesTests.swift
//  Wired 3Tests
//
//  Draws what hiding and reporting add, without a window on screen, to be looked at. Only on demand:
//  TEST_RUNNER_WIRED_PICTURES=<folder>. The people are invented.
//

import AppKit
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["WIRED_PICTURES"] != nil))
struct HidingPicturesTests {
    private func makeRuntime(knowsReports: Bool = true) -> ConnectionRuntime {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        let connection = AsyncConnection(withSpec: spec)
        connection.url = Url(withString: "wired://nark@pictures.test")
        connection.socket = P7Socket(hostname: "pictures.test", port: 4871, spec: spec)
        if !knowsReports {
            let older = WiredProtocolSpec.bundledSpec()!
            older.messagesByName["wired.report.send"] = nil
            connection.socket.remoteSpec = older
        }
        runtime.connection = connection
        runtime.status = .connected
        runtime.userID = 1
        let chat = Chat(id: 1, name: "Public Chat")
        chat.joined = true
        for (id, nick, status, color, idle) in [(1, "Nark", "", 0, false), (2, "Camille", "Soldering", 1, false), (3, "Rude", "Look at me", 0, false),
                                                (4, "Hugo", "Lunch", 0, true), (5, "Léa", "", 2, false)] as [(UInt32, String, String, UInt32, Bool)] {
            let user = User(id: id, nick: nick, status: status, icon: icon(nick), idle: idle)
            user.color = color
            chat.users.append(user)
        }
        runtime.chats = [chat]
        return runtime
    }

    private func icon(_ nick: String) -> Data {
        let hue = Double(nick.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 10) / 10
        let renderer = ImageRenderer(content: Image(systemName: "person.fill").font(.system(size: 18)).foregroundStyle(.white)
            .frame(width: 32, height: 32).background(Color(hue: hue, saturation: 0.5, brightness: 0.7), in: RoundedRectangle(cornerRadius: 7)))
        renderer.scale = 2
        return renderer.nsImage?.tiffRepresentation ?? Data()
    }

    /// Controls and lists are only drawn in a window: this one is never put on screen.
    private func draw(_ name: String, size: CGSize? = nil, dark: Bool = false, _ view: some View) async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["WIRED_PICTURES"])
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(40)); window.layoutIfNeeded() }
        let scale = 2
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width) * scale, pixelsHigh: Int(host.bounds.height) * scale,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }

    @Test(arguments: [false, true])
    func theSheet(dark: Bool) async throws {
        let suffix = dark ? "-dark" : ""
        let runtime = makeRuntime()
        let subject = ReportSubject(nick: "Rude", userID: 3, chatID: 1, quote: "Nobody here has any idea of what they are talking about. Go back to your toys, all of you.\n[picture: finger.png]")
        try await draw("report\(suffix)", dark: dark, ReportView(subject: subject).environment(runtime))
        try await draw("report-filled\(suffix)", dark: dark, ReportView(subject: subject, reason: .harassment, comment: "It has been going on since this morning.").environment(runtime))
        try await draw("report-person\(suffix)", dark: dark, ReportView(subject: ReportSubject(nick: "Rude", userID: 3), reason: .spam).environment(runtime))
        try await draw("report-too-many\(suffix)", dark: dark, ReportView(subject: subject, reason: .spam, comment: "Again.", error: .tooMany).environment(runtime))
        try await draw("report-not-received\(suffix)", dark: dark, ReportView(subject: subject).environment(makeRuntime(knowsReports: false)))
        try await draw("report-nobody-to-receive\(suffix)", dark: dark, ReportView(subject: subject, reason: .harassment, comment: "Since this morning.", error: .notReceived).environment(runtime))
        let elsewhere = ReportSubject(nick: "Paul", origin: "The Workshop", threadUUID: "x", quote: "Which drill for oak?\nNot yours, surely.")
        try await draw("report-elsewhere\(suffix)", dark: dark, ReportView(subject: elsewhere, reason: .spam).environment(runtime))
        try await draw("report-only-you\(suffix)", dark: dark, ReportView(subject: subject, reason: .spam, error: .onlyReceiver).environment(runtime))
        let long = ReportSubject(nick: "Rude", quote: Array(repeating: "All of this is one very long message that nobody asked for.", count: 14).joined(separator: "\n"))
        try await draw("report-long\(suffix)", dark: dark, ReportView(subject: long, reason: .spam).environment(runtime))
    }

    /// What was shared in a chat, before and after its author is hidden, and an answer to it.
    @Test(arguments: [false, true])
    func theCardAndTheAnswer(dark: Bool) async throws {
        let suffix = dark ? "-dark" : "", runtime = makeRuntime()
        let board = Board(path: "Shared by The Workshop/Tools")
        board.origin = "The Workshop"
        board.writable = true
        board.threadsLoaded = true
        let thread = BoardThread(uuid: "11111111-1111-1111-1111-111111111111", boardPath: board.path, subject: "Which drill for oak?", nick: "Paul", postDate: Date())
        thread.authorServer = "The Workshop"
        thread.postsLoaded = true
        let post = BoardPost(uuid: "body", threadUUID: thread.uuid, text: "I keep burning the bits.", nick: "Paul", postDate: Date(), isThreadBody: true)
        post.authorServer = "The Workshop"
        thread.posts = [post]
        board.threads = [thread]
        runtime.boardsByPath = [board.path: board]
        runtime.boards = [board]
        runtime.boardsLoaded = true
        let transfers = TransferManager(spec: spec, connectionController: runtime.connectionController)
        let card = SharedItemCard(title: thread.subject, link: WiredLink(.thread(board: board.path, thread: thread.uuid, post: nil)))
            .padding(16).environment(runtime).environmentObject(transfers)
        try await draw("card\(suffix)", dark: dark, card)
        try await draw("reply-elsewhere\(suffix)", size: CGSize(width: 560, height: 420), dark: dark,
                       ReplyView(thread: thread, initialText: "Slower, and with a sharp bit.").environment(runtime))
        runtime.hide(nick: "Paul", origin: "The Workshop")
        defer { runtime.show(nick: "Paul", origin: "The Workshop") }
        #expect(thread.isHidden)
        try await draw("card-hidden\(suffix)", size: CGSize(width: 372, height: 130), dark: dark, card)
    }

    @Test(arguments: [false, true])
    func theListOfThosePresent(dark: Bool) async throws {
        let runtime = makeRuntime()
        runtime.hide(nick: "Rude", userID: 3)
        defer { runtime.show(nick: "Rude", userID: 3) }
        let chat = try #require(runtime.chat(withID: 1))
        try await draw("users\(dark ? "-dark" : "")", size: CGSize(width: 220, height: 290), dark: dark, ChatUsersList(chat: chat)
            .environment(runtime).environment(runtime.connectionController).environment(ErrorLogStore()).environment(ErrorToastCenter()))
    }

    @Test(arguments: [false, true])
    func theListInTheSettings(dark: Bool) async throws {
        let store = HiddenPeopleStore(defaults: try #require(UserDefaults(suiteName: "pictures-\(UUID().uuidString)")))
        store.change(on: "wired.atelier.example") { $0.hide(nick: "Rude"); $0.hide(nick: "Buy Now") }
        store.change(on: "retro.example:4872") { $0.hide(nick: "Troll"); $0.hide(nick: "Paul", origin: "The Workshop") }
        let runtime = makeRuntime()
        try await draw("settings-hidden\(dark ? "-dark" : "")", size: CGSize(width: 640, height: 320), dark: dark, HiddenPeopleSettingsView(store: store).environment(runtime.connectionController))
        if !dark {
            let empty = HiddenPeopleStore(defaults: try #require(UserDefaults(suiteName: "pictures-\(UUID().uuidString)")))
            try await draw("settings-nobody", size: CGSize(width: 640, height: 120), HiddenPeopleSettingsView(store: empty).environment(runtime.connectionController))
        }
    }
}
