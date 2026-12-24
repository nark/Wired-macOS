//
//  TopKeeperTests.swift
//  Wired 3Tests
//

import AppKit
import SwiftUI
import Testing
@testable import Wired_Client

@MainActor
struct TopKeeperTests {
    @Observable
    final class Threads {
        var subjects = (0..<5).map { "Thread \($0)" }
        var isOwn = false
    }

    private struct Rows: View {
        let threads: Threads
        let isKept: Bool
        var body: some View {
            List(threads.subjects, id: \.self) { subject in
                VStack(alignment: .leading) { Text(subject).lineLimit(3); Text("Nark").font(.caption) }.padding(.vertical, 4)
            }
            .listStyle(.plain)
            .background { if isKept { TopKeeper(firstID: threads.subjects.first, isOwn: threads.isOwn) } }
        }
    }

    private func show(_ threads: Threads, isKept: Bool, height: CGFloat) async throws -> (NSWindow, NSScrollView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Rows(threads: threads, isKept: isKept).frame(width: 240, height: height))
        try await wait(window)
        func find(_ view: NSView?) -> NSScrollView? { (view as? NSScrollView) ?? view?.subviews.lazy.compactMap(find).first }
        return (window, try #require(find(window.contentView)))
    }

    private func wait(_ window: NSWindow) async throws {
        for _ in 0..<16 { try await Task.sleep(for: .milliseconds(50)); window.layoutIfNeeded() }
    }

    private func distanceFromTheTop(_ scrollView: NSScrollView) -> CGFloat {
        scrollView.contentView.bounds.origin.y + scrollView.contentView.contentInsets.top
    }

    @Test(arguments: [true, false])
    func aRowAddedAtTheTopShows(isLong: Bool) async throws {
        for isKept in [false, true] {
            let threads = Threads()
            if isLong { threads.subjects = (0..<40).map { "Thread \($0)" } }
            let (window, scrollView) = try await show(threads, isKept: isKept, height: 420)
            defer { window.close() }
            threads.subjects.insert("How to reset my admin password, and what to do with a very long question", at: 0)
            try await wait(window)
            print("TOP long=\(isLong) kept=\(isKept) distance=\(distanceFromTheTop(scrollView))")
            if isKept { #expect(abs(distanceFromTheTop(scrollView)) < 1) }
        }
    }

    @Test
    func whoeverReadsFurtherDownIsLeftThereUnlessTheyAddedIt() async throws {
        let threads = Threads()
        threads.subjects = (0..<60).map { "Thread \($0)" }
        let (window, scrollView) = try await show(threads, isKept: true, height: 300)
        defer { window.close() }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 700))
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        threads.subjects.insert("Someone else's", at: 0)
        try await wait(window)
        #expect(distanceFromTheTop(scrollView) > 600)
        threads.isOwn = true
        threads.subjects.insert("Mine", at: 0)
        try await wait(window)
        #expect(abs(distanceFromTheTop(scrollView)) < 1)
    }
}
