//
//  ReportView.swift
//  Wired 3
//
//  Reports a person or what they wrote to those who look after the server.
//

import SwiftUI

struct ReportView: View {
    @Environment(ConnectionRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss

    let subject: ReportSubject

    @State private var reason: ReportReason?
    @State private var comment = ""
    @State private var hidesToo = false
    @State private var isSending = false
    @State private var error: ReportError?

    init(subject: ReportSubject, reason: ReportReason? = nil, comment: String = "", error: ReportError? = nil) {
        self.subject = subject
        _reason = State(initialValue: reason)
        _comment = State(initialValue: comment)
        _error = State(initialValue: error)
    }

    /// A server that does not know reports has nothing to be filled in for.
    private var canSend: Bool { runtime.canSendReports }
    private var isNotReceived: Bool { !canSend || error == .notReceived }
    private var isOver: Bool { isNotReceived || error == .onlyReceiver }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Report “\(subject.name)”")
                .font(.title3.weight(.semibold))
                .lineLimit(1)

            if !subject.quote.isEmpty { quote }
            if canSend { fields }

            Text(explanation)
                .font(.callout)
                .foregroundStyle(error == nil && canSend ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)

            buttons
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(isSending)
    }

    private var quote: some View {
        GroupBox {
            ViewThatFits(in: .vertical) {
                quotedText
                ScrollView { quotedText }
            }
            .frame(maxHeight: 96)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var quotedText: some View {
        Text(verbatim: subject.quote)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Reason", selection: $reason) {
                if reason == nil { Text("Choose…").tag(ReportReason?.none) }
                ForEach(ReportReason.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .fixedSize()

            TextField("Comment (optional)", text: $comment, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(3...6)
                .onChange(of: comment) { _, text in
                    if text.count > ReportSubject.longestComment { comment = String(text.prefix(ReportSubject.longestComment)) }
                }

            if runtime.canHide(nick: subject.nick, origin: subject.origin) { Toggle("Also hide this person", isOn: $hidesToo) }
        }
        .disabled(isSending)
    }

    private var explanation: String {
        if isNotReceived { return String(localized: "This server does not receive reports. Contact the person who looks after it.") }
        switch error {
        case .onlyReceiver: return String(localized: "You are the only one who receives the reports of this server.")
        case .tooMany: return String(localized: "Too many reports were sent. Try again in ten minutes.")
        case .other(let text): return text
        case .notReceived, nil: return String(localized: "The report goes to those who look after this server, with your nickname and this text.")
        }
    }

    private var buttons: some View {
        HStack {
            if isNotReceived {
                Button("Copy") { copy() }
            }
            Spacer()
            if isSending { ProgressView().controlSize(.small) }
            if isOver {
                Button("Done") { finish() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSending)
                Button("Send Report") { send() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSending || reason == nil)
            }
        }
    }

    private func send() {
        guard !isSending, let reason else { return }
        isSending = true
        error = nil
        Task {
            do throws(ReportError) {
                try await runtime.sendReport(about: subject, reason: reason, comment: comment)
                finish()
            } catch {
                self.error = error
            }
            isSending = false
        }
    }

    private func finish() {
        if hidesToo { runtime.hide(nick: subject.nick, origin: subject.origin, login: subject.login, userID: subject.userID) }
        dismiss()
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ConnectionRuntime.copiedText(about: subject, reason: reason, comment: comment), forType: .string)
    }
}
