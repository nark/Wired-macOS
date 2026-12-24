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
    /// Let go on purpose while at the end: showing the end is then not enough to follow it again.
    private var isLetGo = false

    init(follows: Bool) { self.follows = follows }

    mutating func letGo() { follows = false; isLetGo = true }
    mutating func follow() { follows = true; isLetGo = false }

    /// Returns true when the list has to be brought back to its end.
    ///
    /// The rows are measured as they show, and pictures arrive later: the end moves away by
    /// itself. The list also jumps up by itself while SwiftUI corrects those heights, which was
    /// once taken for a wish to read back: only what the user does is one.
    mutating func update(_ now: Extent, isUserScrolling: Bool) -> Bool {
        defer { last = now }
        guard last != nil else { return follows && !now.isAtEnd }
        if isUserScrolling || !now.isAtEnd { isLetGo = false }
        if isUserScrolling {
            follows = now.isAtEnd && !isLetGo
            return false
        }
        if now.isAtEnd && !isLetGo { follows = true }
        return follows && now.offset < now.end - 0.5
    }
}

/// What the rest of a view may know of its list, and ask of it.
@MainActor
@Observable
final class ListEnd {
    /// Far enough from the end to offer a way back.
    fileprivate(set) var isFar = false
    @ObservationIgnored fileprivate weak var coordinator: EndKeeper.Coordinator?

    /// False while the user reads back.
    var isFollowed: Bool { coordinator?.follower.follows ?? true }

    /// Leaves the list where it is, whatever arrives.
    func letGo() { coordinator?.letGo() }

    /// Goes to the end and stays there.
    func follow() { coordinator?.follow() }
}

/// Put behind the content of a `ScrollView`. SwiftUI only offers this from macOS 15.
struct EndKeeper: NSViewRepresentable {
    var startsAtEnd = true
    var state: ListEnd?
    /// The user has come close to the top. A row that shows is no proof of it: when a list opens,
    /// its top shows for a moment.
    var onTop: (() -> Void)?
    let goToEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(follows: startsAtEnd, goToEnd: goToEnd) }

    func makeNSView(context: Context) -> NSView {
        let view = Probe()
        view.coordinator = context.coordinator
        context.coordinator.use(state)
        context.coordinator.onTop = onTop
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.goToEnd = goToEnd
        context.coordinator.use(state)
        context.coordinator.onTop = onTop
    }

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
        var onTop: (() -> Void)?
        private(set) var follower: EndFollower
        private weak var state: ListEnd?
        private weak var scrollView: NSScrollView?
        private var observers: [NSObjectProtocol] = []
        private var isUserScrolling = false
        private var isScheduled = false
        private var settling: Task<Void, Never>?

        init(follows: Bool, goToEnd: @escaping () -> Void) {
            follower = EndFollower(follows: follows)
            self.goToEnd = goToEnd
        }

        func use(_ state: ListEnd?) {
            self.state = state
            state?.coordinator = self
        }

        func letGo() { follower.letGo() }

        func follow() {
            follower.follow()
            goToEnd()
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
            settling?.cancel()
            settling = nil
        }

        private func on(_ name: Notification.Name, _ object: AnyObject?, _ action: @escaping (Coordinator) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }

        private func look() {
            guard let scrollView, let extent else { return }
            let hasToGo = follower.update(extent, isUserScrolling: isUserScrolling || isMovedByHand)
            tell(extent, top: -scrollView.contentView.contentInsets.top)
            guard hasToGo, !isScheduled else { return }
            // After the layout under way: asking during it is what left the list short of its end.
            isScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isScheduled = false
                guard follower.follows, !isUserScrolling, self.scrollView != nil else { return }
                goToEnd()
                settle(attempts: 8)
            }
        }

        /// SwiftUI goes where it believes the end is, sometimes hundreds of points short, and when
        /// it does not move at all nothing would call this back. So the list is looked at again.
        private func settle(attempts: Int, previous: EndFollower.Extent? = nil) {
            guard attempts > 0, settling == nil else { return }
            settling = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(30))
                guard let self else { return }
                settling = nil
                guard !Task.isCancelled, follower.follows, !isUserScrolling, let extent, extent.end - extent.offset > 0.5 else { return }
                if extent == previous, let clip = scrollView?.contentView {
                    // It believes it is there: the last step is made without it.
                    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: extent.end))
                    scrollView?.reflectScrolledClipView(clip)
                } else {
                    goToEnd()
                }
                settle(attempts: attempts - 1, previous: extent)
            }
        }

        /// A mouse wheel and the keys announce nothing, unlike a trackpad.
        private var isMovedByHand: Bool {
            // VoiceOver scrolls without any event.
            if NSWorkspace.shared.isVoiceOverEnabled { return true }
            guard let event = NSApp.currentEvent, event.window === scrollView?.window,
                  ProcessInfo.processInfo.systemUptime - event.timestamp < 0.25 else { return false }
            switch event.type {
            case .scrollWheel: return true
            case .keyDown: return [115, 116, 119, 121, 125, 126].contains(event.keyCode) // home, end, pages, arrows
            default: return false
            }
        }

        private var extent: EndFollower.Extent? {
            guard let scrollView, let document = scrollView.documentView else { return nil }
            let clip = scrollView.contentView
            let end = max(-clip.contentInsets.top, document.frame.height - clip.bounds.height + clip.contentInsets.bottom)
            return EndFollower.Extent(offset: clip.bounds.origin.y, end: end, visible: clip.bounds.height)
        }

        /// After the layout under way too: views change with it.
        private func tell(_ extent: EndFollower.Extent, top: CGFloat) {
            let isFar = !follower.follows && extent.end - extent.offset > max(200, extent.visible / 2)
            if let state, state.isFar != isFar {
                DispatchQueue.main.async { withAnimation(.snappy(duration: 0.2)) { state.isFar = isFar } }
            }
            if !follower.follows, extent.offset - top < 60, extent.end - top > 60 {
                DispatchQueue.main.async { [weak self] in
                    if let self, !follower.follows { onTop?() }
                }
            }
        }
    }
}

extension View {
    /// A list laid out from its end. A short one still begins at the top, where the system can tell
    /// the two apart.
    @ViewBuilder
    func startsAtItsEnd() -> some View {
        if #available(macOS 15.0, *) {
            defaultScrollAnchor(.bottom).defaultScrollAnchor(.top, for: .alignment)
        } else {
            defaultScrollAnchor(.bottom)
        }
    }
}
#endif
