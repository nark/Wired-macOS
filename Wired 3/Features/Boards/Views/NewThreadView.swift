//
//  NewThreadView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 01/03/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI
import WiredSwift

private enum NewThreadField {
    case subject
}

struct NewThreadView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConnectionRuntime.self) private var runtime

    let board: Board

    @State private var subject: String = ""
    @State private var text: String    = ""
    @State private var attachments: [ComposerAttachmentItem] = []
    @State private var isPosting       = false
    @State private var postError: Error?
    @State private var serverToConfirm: String?
    @FocusState private var focusedField: NewThreadField?

    private var canPost: Bool {
        !subject.trimmingCharacters(in: .whitespaces).isEmpty &&
        !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Thread")
                        .font(.headline)
                    Text(board.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            // Subject field
            TextField("Subject", text: $subject)
                .focused($focusedField, equals: .subject)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)

            Divider()

            // Composer — edge-to-edge
            MarkdownComposer(
                text: $text,
                attachments: $attachments,
                autoFocus: false,
                refusesFiles: board.refusesFiles,
                onOptionEnter: post,
                onAttachmentError: { postError = $0 }
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Footer
            HStack {
                ReadElsewhereNotice(boardPath: board.path)
                Spacer()
                WritingButtons(title: "Post", isSending: isPosting, canSend: canPost, send: post)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .background { ResizableSheet(minWidth: 500, minHeight: 380, sizeKey: "sheet.composer") }
        .onAppear { focusedField = .subject }
        .interactiveDismissDisabled(isPosting)
        .postFailureAlert($postError)
        .publishConfirmation($serverToConfirm) {
            runtime.confirmPublishing(in: board)
            post()
        }
    }

    private func post() {
        guard canPost, !isPosting else { return }
        if let server = runtime.serverToConfirm(for: board) {
            serverToConfirm = server
            return
        }
        isPosting = true
        Task {
            do {
                try await runtime.addThread(toBoard: board,
                                            subject: subject.trimmingCharacters(in: .whitespaces),
                                            text: text.trimmingCharacters(in: .whitespaces),
                                            attachments: attachments)
                await MainActor.run { dismiss() }
            } catch {
                // What was written stays in the sheet: it can be sent again, or copied.
                await MainActor.run {
                    isPosting = false
                    postError = error
                }
            }
        }
    }
}

extension View {
    /// Tells why a thread or a reply could not be sent, and leaves the sheet open with its text.
    func postFailureAlert(_ error: Binding<Error?>, title: LocalizedStringKey = "The message could not be sent") -> some View {
        alert(
            title,
            isPresented: Binding(get: { error.wrappedValue != nil }, set: { if !$0 { error.wrappedValue = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text((error.wrappedValue as? WiredError)?.message ?? error.wrappedValue?.localizedDescription ?? "")
        }
    }
}
