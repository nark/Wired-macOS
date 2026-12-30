//
//  PersonMenuItems.swift
//  Wired 3
//
//  Hide and Report, the same in every menu about a person or what they wrote.
//

import SwiftUI

/// What a menu was opened on.
enum PersonMenuTarget {
    case user(User)
    case offlineUser(OfflineUser)
    case chatMessage(ChatEvent)
    case message(MessageEvent, MessageConversation)
    case conversation(MessageConversation)
    case thread(BoardThread)
    case post(BoardPost)

    @MainActor
    func subject(in runtime: ConnectionRuntime) -> ReportSubject? {
        switch self {
        case .user(let user): runtime.reportSubject(for: user)
        case .offlineUser(let user): runtime.reportSubject(for: user)
        case .chatMessage(let event): runtime.reportSubject(for: event)
        case .message(let message, let conversation): runtime.reportSubject(for: message, in: conversation)
        case .conversation(let conversation): runtime.reportSubject(in: conversation)
        case .thread(let thread): runtime.reportSubject(for: thread)
        case .post(let post): runtime.reportSubject(for: post)
        }
    }

    /// Only people stay in sight once hidden.
    @MainActor
    func isHidden(in runtime: ConnectionRuntime) -> Bool {
        switch self {
        case .user(let user): runtime.isHidden(user)
        case .offlineUser(let user): runtime.isHidden(user)
        default: false
        }
    }
}

/// Nothing for the user's own messages.
struct PersonMenuItems: View {
    @Environment(ConnectionRuntime.self) private var runtime: ConnectionRuntime?
    @Environment(\.report) private var report

    let target: PersonMenuTarget
    /// Whether other items come before, or after, in the same menu.
    var hasItemsBefore = false
    var hasItemsAfter = false

    init(_ target: PersonMenuTarget, hasItemsBefore: Bool = false, hasItemsAfter: Bool = false) {
        self.target = target
        self.hasItemsBefore = hasItemsBefore
        self.hasItemsAfter = hasItemsAfter
    }

    var body: some View {
        if let runtime, let subject = target.subject(in: runtime) {
            if hasItemsBefore { Divider() }
            if target.isHidden(in: runtime) {
                Button("Show “\(subject.name)” Again") {
                    runtime.show(nick: subject.nick, origin: subject.origin, login: subject.login, userID: subject.userID)
                }
            } else {
                Button("Hide “\(subject.name)”") { runtime.hide(nick: subject.nick, origin: subject.origin, login: subject.login, userID: subject.userID) }
                    .disabled(!runtime.canHide(nick: subject.nick, origin: subject.origin))
            }
            Button("Report…") { report(subject) }
            if hasItemsAfter { Divider() }
        }
    }
}

/// For a message of somebody else. This menu takes the place of that of the system on a text, which copies it.
struct MessageMenuItems: View {
    @Environment(ConnectionRuntime.self) private var runtime: ConnectionRuntime?

    let target: PersonMenuTarget
    let text: String

    var body: some View {
        if let runtime, target.subject(in: runtime) != nil {
            if !text.isEmpty {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            PersonMenuItems(target, hasItemsBefore: !text.isEmpty)
        }
    }
}

// MARK: - The sheet, one for each window

struct ReportAction {
    fileprivate var present: (ReportSubject) -> Void = { _ in }
    func callAsFunction(_ subject: ReportSubject) { present(subject) }
}

extension EnvironmentValues {
    @Entry var report = ReportAction()
}

private struct ReportSheetHost: ViewModifier {
    let runtime: ConnectionRuntime
    @State private var subject: ReportSubject?

    func body(content: Content) -> some View {
        content
            .environment(\.report, ReportAction { subject = $0 })
            .sheet(item: $subject) { ReportView(subject: $0).environment(runtime) }
    }
}

extension View {
    /// Shows the sheet asked for by any `PersonMenuItems` inside.
    func reportSheet(for runtime: ConnectionRuntime) -> some View { modifier(ReportSheetHost(runtime: runtime)) }
}
