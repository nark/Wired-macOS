//
//  EditThreadView.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 09/04/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI

public struct EditThreadView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ConnectionRuntime.self) private var runtime

    let thread: BoardThread

    @State private var subject: String
    @State private var text: String = ""
    @State private var attachments: [ComposerAttachmentItem] = []
    @State private var initialAttachmentReferenceKeys: [String] = []
    @State private var isSubmitting = false
    @State private var submitError: Error?
    /// The text there is now has arrived: before that, what one writes would replace it unseen.
    @State private var isPrefilled = false

    init(thread: BoardThread) {
        self.thread = thread
        self._subject = State(initialValue: thread.subject)
    }

    private var canSubmit: Bool {
        !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isSubmitting && isPrefilled
    }

    private var attachmentReferencesChanged: Bool {
        attachments.map(Self.attachmentReferenceKey(for:)) != initialAttachmentReferenceKeys
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Edit Thread")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            // Subject field
            TextField("Subject", text: $subject)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)

            Divider()

            // Composer — edge-to-edge
            MarkdownComposer(
                text: $text,
                attachments: $attachments,
                onOptionEnter: save,
                onAttachmentError: { submitError = $0 }
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(!isPrefilled)

            Divider()

            HStack {
                ReadElsewhereNotice(boardPath: thread.boardPath)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .background { ResizableSheet(minWidth: 500, minHeight: 380, sizeKey: "sheet.composer") }
        .postFailureAlert($submitError)
        .task(id: thread.postsLoaded) {
            guard !isPrefilled else { return }
            guard thread.postsLoaded, let body = thread.body else {
                do { try await runtime.getPosts(forThread: thread) } catch { submitError = error }
                return
            }
            text = body.text
            attachments = body.attachments.map(ComposerAttachmentItem.remote)
            initialAttachmentReferenceKeys = attachments.map(Self.attachmentReferenceKey(for:))
            isPrefilled = true
        }
    }

    private func save() {
        guard canSubmit else { return }
        isSubmitting = true
        Task {
            do {
                try await runtime.editThread(
                    uuid: thread.uuid,
                    subject: subject.trimmingCharacters(in: .whitespacesAndNewlines),
                    text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                    attachments: attachments,
                    sendAttachmentIDs: attachmentReferencesChanged
                )
                try? await runtime.getPosts(forThread: thread)
                await MainActor.run { dismiss() }
            } catch {
                await MainActor.run {
                    submitError = error
                    isSubmitting = false
                }
            }
        }
    }

    private static func attachmentReferenceKey(for attachment: ComposerAttachmentItem) -> String {
        switch attachment {
        case .local(let draft):
            return "local:\(draft.id.uuidString.lowercased())"
        case .remote(let descriptor):
            return "remote:\(descriptor.id.lowercased())"
        }
    }
}
