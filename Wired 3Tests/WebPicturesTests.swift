//
//  WebPicturesTests.swift
//  Wired 3Tests
//
//  A link to a picture must send nothing before the user asks for it.
//

import AppKit
import Foundation
import Network
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

/// A site on this Mac that counts who comes, and what they say.
private final class CountingSite: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var heard: [String] = []
    let picture: Data

    /// Answers after `delay` seconds, and refuses the first `refusals` requests.
    init(delay: TimeInterval = 0, refusals: Int = 0) throws {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        picture = bitmap.representation(using: .png, properties: [:])!
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { data, _, _, _ in
                let count = self.lock.withLock { self.heard.append(String(decoding: data ?? Data(), as: UTF8.self)); return self.heard.count }
                if count <= refusals {
                    let refusal = "HTTP/1.1 503 Busy\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\nBusy"
                    return connection.send(content: Data(refusal.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
                let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nSet-Cookie: who=you\r\nContent-Length: \(self.picture.count)\r\nConnection: close\r\n\r\n"
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                    connection.send(content: Data(head.utf8) + self.picture, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.start(queue: .global())
    }

    var requests: [String] { lock.withLock { heard } }
    func stop() { listener.cancel() }

    func url(_ name: String) async throws -> URL {
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        return URL(string: "http://127.0.0.1:\(try #require(listener.port?.rawValue))/\(name)-\(UUID().uuidString).png")!
    }
}

@MainActor
@Suite(.serialized)
struct WebPicturesTests {
    private func show(_ url: URL) -> NSWindow {
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatRemoteImageBubbleView(url: url, isFromYou: false, showsTail: true).environment(runtime))
        window.layoutIfNeeded()
        return window
    }

    private func wait(_ window: NSWindow) async throws {
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(50)); window.layoutIfNeeded() }
    }

    /// The picture last in a list that stays at its end, as in a chat.
    private func showInAChat(_ url: URL, _ loader: ChatRemoteImageLoader? = nil) -> NSWindow {
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(0..<40, id: \.self) { Text(verbatim: "Line \($0)").frame(height: 20) }
                ChatRemoteImageBubbleView(url: url, isFromYou: false, showsTail: true, loader: loader)
            }
        }.defaultScrollAnchor(.bottom).environment(runtime))
        window.layoutIfNeeded()
        return window
    }

    private func isKept(_ url: URL, _ window: NSWindow) async throws -> Bool {
        for _ in 0..<80 {
            if await ChatRemoteImageCache.shared.data(for: url) != nil { return true }
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
        }
        return false
    }

    /// Several clicks were needed: nothing said that the first one had been heard.
    @Test
    func aClickShowsAtOnceAndIsEnoughWhenTheSiteIsSlow() async throws {
        let site = try CountingSite(delay: 1)
        defer { site.stop() }
        let url = try await site.url("slow")
        let loader = ChatRemoteImageLoader(url: url)
        let window = showInAChat(url, loader)
        defer { window.close() }
        try await wait(window)
        loader.ask()
        guard case .loading = loader.phase else { Issue.record("\(loader.phase)"); return }
        // Clicked again, or moved out of sight by the list, it goes on.
        loader.ask()
        loader.cancel()
        #expect(try await isKept(url, window))
        #expect(site.requests.count == 1)
    }

    /// Nothing could be done any more once a picture had failed.
    @Test
    func aPictureThatFailedCanBeAskedForAgain() async throws {
        let site = try CountingSite(refusals: 1)
        defer { site.stop() }
        let url = try await site.url("refused")
        let loader = ChatRemoteImageLoader(url: url)
        let window = showInAChat(url, loader)
        defer { window.close() }
        try await wait(window)
        loader.ask()
        try await wait(window)
        guard case .failure = loader.phase else { Issue.record("\(loader.phase)"); return }
        // It does not ask again by itself.
        #expect(!ChatRemoteImageLoader.wasAsked(url) && site.requests.count == 1)
        loader.ask()
        #expect(try await isKept(url, window))
        #expect(site.requests.count == 2)
    }

    @Test
    func nothingIsAskedForByItself() async throws {
        UserDefaults.standard.removeObject(forKey: WebPictures.alwaysShowKey)
        #expect(!WebPictures.alwaysShows())
        let site = try CountingSite()
        defer { site.stop() }
        let window = show(try await site.url("seen"))
        defer { window.close() }
        try await wait(window)
        #expect(site.requests.isEmpty)
    }

    @Test
    func aClickShowsItOnceAndTellsNoMoreThanNeeded() async throws {
        let site = try CountingSite()
        defer { site.stop() }
        let url = try await site.url("asked")
        let loader = ChatRemoteImageLoader(url: url)
        loader.load(isAsked: false)
        try await Task.sleep(for: .milliseconds(400))
        guard case .waiting = loader.phase else { Issue.record("\(loader.phase)"); return }
        #expect(site.requests.isEmpty)

        loader.load(isAsked: true)
        for _ in 0..<60 { if case .success = loader.phase { break }; try await Task.sleep(for: .milliseconds(50)) }
        guard case .success = loader.phase else { Issue.record("\(loader.phase)"); return }
        #expect(site.requests.count == 1)
        let request = try #require(site.requests.first).lowercased()
        #expect(!request.contains("cookie:") && !request.contains("referer:"))

        // Kept on this Mac: it shows again without asking the site.
        try await Task.sleep(for: .milliseconds(300))
        let again = ChatRemoteImageLoader(url: url)
        again.load(isAsked: false)
        try await Task.sleep(for: .milliseconds(400))
        guard case .success = again.phase else { Issue.record("\(again.phase)"); return }
        #expect(site.requests.count == 1)
    }

    @Test
    func theSettingDoesNotReachTheLocalNetwork() {
        for address in ["https://example.org/a.png", "http://93.184.216.34/a.png", "https://[2606:2800:220:1::1]/a.png", "https://8ball.example/a.gif"] {
            let url = URL(string: address)!
            #expect(WebPictures.loadsByItself(url, alwaysShows: true), "\(address)")
            #expect(!WebPictures.loadsByItself(url, alwaysShows: false), "\(address)")
        }
        for address in ["http://127.0.0.1/a.png", "http://192.168.1.1/reboot.png", "http://10.0.0.1/a.png", "http://172.20.1.1/a.png", "http://169.254.169.254/a.png",
                        "http://localhost/a.png", "http://box/a.png", "http://printer.local/a.png", "http://[::1]/a.png", "http://[fe80::1]/a.png", "http://[fd00::1]/a.png",
                        "http://[::ffff:192.168.1.1]/a.png", "http://0x7f000001/a.png", "http://2130706433/a.png", "http://0177.0.0.1/a.png"] {
            #expect(!WebPictures.loadsByItself(URL(string: address)!, alwaysShows: true), "\(address)")
        }
    }

    @Test
    func aSiteCannotSendIntoTheLocalNetwork() {
        let site = URL(string: "https://example.org/a.png")!
        func follows(_ address: String, from origin: URL) -> Bool { WebPictures.mayFollow(URLRequest(url: URL(string: address)!), from: origin) }
        #expect(follows("https://cdn.example.org/a.png", from: site))
        #expect(!follows("http://192.168.1.1/reboot", from: site))
        #expect(!follows("http://localhost/a.png", from: site))
        #expect(!follows("file:///etc/hosts", from: site))
        #expect(follows("http://127.0.0.1/b.png", from: URL(string: "http://127.0.0.1/a.png")!))
    }

    /// It was marked as failed for good.
    @Test
    func aPictureGoneFromTheScreenCanBeAskedForAgain() async throws {
        let site = try CountingSite()
        defer { site.stop() }
        let loader = ChatRemoteImageLoader(url: try await site.url("scrolled"))
        loader.load(isAsked: true)
        for _ in 0..<200 { if case .loading = loader.phase { break }; await Task.yield(); try await Task.sleep(for: .milliseconds(1)) }
        guard case .loading = loader.phase else { Issue.record("\(loader.phase)"); return }
        loader.cancel()
        guard case .waiting = loader.phase else { Issue.record("\(loader.phase)"); return }
        try await Task.sleep(for: .milliseconds(200))
        guard case .waiting = loader.phase else { Issue.record("\(loader.phase)"); return }
        loader.load(isAsked: true)
        for _ in 0..<60 { if case .success = loader.phase { break }; try await Task.sleep(for: .milliseconds(50)) }
        guard case .success = loader.phase else { Issue.record("\(loader.phase)"); return }
    }

    @Test
    func theSettingLeavesLocalPicturesToAClick() async throws {
        UserDefaults.standard.set(true, forKey: WebPictures.alwaysShowKey)
        defer { UserDefaults.standard.removeObject(forKey: WebPictures.alwaysShowKey) }
        let site = try CountingSite()
        defer { site.stop() }
        let window = show(try await site.url("always"))
        defer { window.close() }
        try await wait(window)
        #expect(site.requests.isEmpty)
    }
}

@MainActor
struct BoardTreeTests {
    @Test
    func aBoardTakesThoseUnderIt() {
        let paths = ["Help", "Help/Mac", "Help/Mac/Old", "Helpers", "News"]
        let steps = ConnectionRuntime.boardRenames(from: "Help", to: "Support/Help", among: paths)
        #expect(steps.map(\.from) == ["Help", "Help/Mac", "Help/Mac/Old"])
        #expect(steps.map(\.to) == ["Support/Help", "Support/Help/Mac", "Support/Help/Mac/Old"])
    }

    @Test
    func anImpossibleMoveIsRefusedBeforeAnythingIsSent() async {
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        for path in ["Help", "Help/Mac", "News"] { runtime.boardsByPath[path] = Board(path: path) }
        for target in ["Help/Mac/Help", "News"] {
            await #expect(throws: WiredError.self) { try await runtime.moveBoardTree(from: "Help", to: target) }
        }
    }
}
