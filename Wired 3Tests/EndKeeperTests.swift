//
//  EndKeeperTests.swift
//  Wired 3Tests
//

import AppKit
import SwiftUI
import Testing
@testable import Wired_Client

@MainActor
struct EndKeeperTests {
    private typealias Extent = EndFollower.Extent

    private func bringsBack(_ follower: inout EndFollower, _ extent: Extent, _ isUserScrolling: Bool) -> Bool {
        follower.update(extent, isUserScrolling: isUserScrolling)
    }

    @Test
    func theEndThatMovesAwayIsFollowed() {
        var follower = EndFollower(follows: true)
        #expect(bringsBack(&follower, Extent(offset: 0, end: 900, visible: 400), false) == true)
        #expect(bringsBack(&follower, Extent(offset: 900, end: 900, visible: 400), false) == false)
        // A picture arrives, then the window gets smaller.
        #expect(bringsBack(&follower, Extent(offset: 900, end: 1_150, visible: 400), false) == true)
        #expect(bringsBack(&follower, Extent(offset: 1_150, end: 1_150, visible: 400), false) == false)
        #expect(bringsBack(&follower, Extent(offset: 1_150, end: 1_250, visible: 300), false) == true)
    }

    @Test
    func aListThatStopsShortIsBroughtFurther() {
        var follower = EndFollower(follows: true)
        #expect(bringsBack(&follower, Extent(offset: 0, end: 7_184, visible: 500), false))
        #expect(bringsBack(&follower, Extent(offset: 6_870, end: 7_184, visible: 500), false))
        #expect(bringsBack(&follower, Extent(offset: 6_949, end: 7_190, visible: 500), false))
        #expect(!bringsBack(&follower, Extent(offset: 7_190, end: 7_190, visible: 500), false))
    }

    @Test
    func readingBackIsLeftAlone() {
        var follower = EndFollower(follows: true)
        _ = follower.update(Extent(offset: 900, end: 900, visible: 400), isUserScrolling: false)
        // Scrolling up measures more rows: the end moves at the same time.
        #expect(bringsBack(&follower, Extent(offset: 700, end: 960, visible: 400), true) == false)
        #expect(bringsBack(&follower, Extent(offset: 700, end: 1_300, visible: 400), false) == false)
        #expect(!follower.follows)
        // Back at the end, it is followed again.
        _ = bringsBack(&follower, Extent(offset: 1_290, end: 1_300, visible: 400), true)
        #expect(follower.follows)
        #expect(bringsBack(&follower, Extent(offset: 1_290, end: 1_500, visible: 400), false) == true)
    }

    /// Seen in beta 26 on coming back from another server: the list jumped up with nobody touching it.
    @Test
    func aListThatJumpsUpByItselfIsBroughtBack() {
        var follower = EndFollower(follows: true)
        _ = follower.update(Extent(offset: 11_255, end: 11_255, visible: 600), isUserScrolling: false)
        #expect(bringsBack(&follower, Extent(offset: 10_323, end: 11_255, visible: 600), false))
        #expect(follower.follows)
    }

    @Test
    func aListLetGoAtItsEndStaysWhereItIs() {
        var follower = EndFollower(follows: true)
        _ = follower.update(Extent(offset: 900, end: 900, visible: 400), isUserScrolling: false)
        follower.letGo()
        #expect(!bringsBack(&follower, Extent(offset: 900, end: 900, visible: 400), false))
        // Older messages are added above.
        #expect(!bringsBack(&follower, Extent(offset: 900, end: 4_000, visible: 400), false))
        follower.follow()
        #expect(bringsBack(&follower, Extent(offset: 900, end: 4_000, visible: 400), false))
    }

    /// Rows whose height is only known once they show, and some that grow later, like pictures.
    private struct Rows: View {
        let withKeeper: Bool
        @State private var areLoaded = false

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<120, id: \.self) { index in
                            Color.gray.frame(height: index % 7 == 0 ? (areLoaded ? 260 : 20) : CGFloat(20 + index % 5 * 30))
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .background { if withKeeper { EndKeeper { proxy.scrollTo("end", anchor: .bottom) } } }
                }
                .onAppear {
                    DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { areLoaded = true }
                }
            }
        }
    }

    private func distanceFromTheEnd(withKeeper: Bool) async throws -> CGFloat {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Rows(withKeeper: withKeeper))
        window.layoutIfNeeded()
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
        }
        func find(_ view: NSView?) -> NSScrollView? { (view as? NSScrollView) ?? view?.subviews.lazy.compactMap(find).first }
        let scrollView = try #require(find(window.contentView))
        let distance = try #require(scrollView.documentView).frame.height - scrollView.contentView.bounds.maxY
        window.close()
        return distance
    }

    @Test
    func aListOfUnknownHeightsEndsAtItsEnd() async throws {
        #expect(try await distanceFromTheEnd(withKeeper: true) < 2)
        // What the user saw: asked once, the list stops short.
        #expect(try await distanceFromTheEnd(withKeeper: false) > 40)
    }
}
