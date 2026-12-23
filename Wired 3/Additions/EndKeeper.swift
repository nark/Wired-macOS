//
//  EndKeeper.swift
//  Wired 3
//
//  Keeps a list of messages at its end while the user is there.
//

#if os(macOS)
import AppKit
import SwiftUI

/// Whether a list follows its end, from what its scroll view shows. Apart, to be tested.
struct EndFollower {
    struct Extent: Equatable {
        /// How far the view is scrolled, how far it can be, and the height of what shows.
        var offset: CGFloat
        var end: CGFloat
        var visible: CGFloat
        var isAtEnd: Bool { offset >= end - 40 }
    }

    private(set) var follows: Bool
    private var last: Extent?

    init(follows: Bool) { self.follows = follows }

    /// Returns true when the list has to be brought back to its end.
    ///
    /// The rows are measured as they show, and pictures arrive later: the end moves away by
    /// itself. That is no wish to read back; scrolling up is.
    mutating func update(_ now: Extent, isUserScrolling: Bool) -> Bool {
        defer { last = now }
        guard let last else { return follows && !now.isAtEnd }
        // Going down but not far enough is what the list itself does, when it only guesses the
        // height of its rows: only going up is a wish to read back.
        let wentUp = now.offset < last.offset - 1 && now.end >= last.end - 1
        if isUserScrolling || wentUp {
            follows = now.isAtEnd
            return false
        }
        if now.isAtEnd { follows = true }
        return follows && now.offset < now.end - 0.5
    }
}

/// Put behind the content of a `ScrollView`. SwiftUI only offers this from macOS 15.
struct EndKeeper: NSViewRepresentable {
    var startsAtEnd = true
    let goToEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(follows: startsAtEnd, goToEnd: goToEnd) }

    func makeNSView(context: Context) -> NSView {
        let view = Probe()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.goToEnd = goToEnd }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.detach() }

    private final class Probe: NSView {
        weak var coordinator: Coordinator?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { coordinator?.detach() } else { coordinator?.attach(to: enclosingScrollView) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    @MainActor
    final class Coordinator {
        var goToEnd: () -> Void
        private(set) var follower: EndFollower
        private weak var scrollView: NSScrollView?
        private var observers: [NSObjectProtocol] = []
        private var isUserScrolling = false
        private var isScheduled = false

        init(follows: Bool, goToEnd: @escaping () -> Void) {
            follower = EndFollower(follows: follows)
            self.goToEnd = goToEnd
        }

        func attach(to scrollView: NSScrollView?) {
            guard let scrollView, scrollView !== self.scrollView else { return }
            detach()
            self.scrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            scrollView.documentView?.postsFrameChangedNotifications = true
            on(NSView.boundsDidChangeNotification, scrollView.contentView) { $0.look() }
            on(NSView.frameDidChangeNotification, scrollView.contentView) { $0.look() }
            on(NSView.frameDidChangeNotification, scrollView.documentView) { $0.look() }
            on(NSScrollView.willStartLiveScrollNotification, scrollView) { $0.isUserScrolling = true }
            on(NSScrollView.didEndLiveScrollNotification, scrollView) { $0.look(); $0.isUserScrolling = false }
            look()
        }

        func detach() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            scrollView = nil
        }

        private func on(_ name: Notification.Name, _ object: AnyObject?, _ action: @escaping (Coordinator) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }

        private func look() {
            guard let scrollView, let document = scrollView.documentView else { return }
            let clip = scrollView.contentView
            let end = max(-clip.contentInsets.top, document.frame.height - clip.bounds.height + clip.contentInsets.bottom)
            let extent = EndFollower.Extent(offset: clip.bounds.origin.y, end: end, visible: clip.bounds.height)
            guard follower.update(extent, isUserScrolling: isUserScrolling), !isScheduled else { return }
            // After the layout under way: asking during it is what left the list short of its end.
            isScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isScheduled = false
                if follower.follows, !isUserScrolling, self.scrollView != nil { goToEnd() }
            }
        }
    }
}
#endif
