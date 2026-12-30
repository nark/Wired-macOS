//
//  PostsDetailView.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 09/04/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI

struct PostsDetailView: View {
    @Environment(ConnectionRuntime.self) private var runtime
    private let bottomAnchorID = "posts-bottom-anchor"

    let boardPath: String
    let threadUUID: String
    let highlightQuery: String?
    @State private var postToEdit: BoardPost?
    @State private var postToDelete: BoardPost?
    @State private var replyComposerContext: ReplyComposerContext?
    @State private var selectedImageSource: ChatImageQuickLookSource?
#if os(macOS)
    @State private var quickLookController = ChatImageQuickLookController()
    @State private var listEnd = ListEnd()
#endif

    private struct ReplyComposerContext: Identifiable {
        let id = UUID()
        let initialText: String
        /// Kept while one writes, even if it goes from the list.
        let thread: BoardThread
    }

    private struct StaleThread: Equatable {
        let uuid: String
        let isStale: Bool
    }

    private var thread: BoardThread? {
        runtime.thread(boardPath: boardPath, uuid: threadUUID)
    }

    private var isShared: Bool { thread.map(runtime.isFromLinkedServer) ?? false }

    private func canEditPost(_ post: BoardPost) -> Bool { canChange(post, .edit) }

    private func canDeletePost(_ post: BoardPost) -> Bool { canChange(post, .delete) }

    private func canChange(_ post: BoardPost, _ change: ConnectionRuntime.PostChange) -> Bool {
        // The thread is changed as a whole, from the list. A reply just sent has no number yet.
        guard let thread, !post.isThreadBody, !post.uuid.hasPrefix("local-") else { return false }
        return runtime.canChange(change, isOwn: post.isOwn, in: thread)
    }

    private var canReplyToThread: Bool { runtime.canAnswer(in: runtime.board(path: boardPath)) }

    private func makeQuotedReplyText(from post: BoardPost, selectedText: String?) -> String {
        let chosen = (selectedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        ? selectedText!.trimmingCharacters(in: .whitespacesAndNewlines)
        : post.text.trimmingCharacters(in: .whitespacesAndNewlines)

        let date = PostRowView.dateString(post.postDate)
        let lines = chosen.components(separatedBy: .newlines)
        let quotedBlock = ([ "\(post.nick) (\(date))" ] + lines).map { "> \($0)" }.joined(separator: "\n")
        return quotedBlock + "\n\n"
    }

    private func openReplyFromPost(_ post: BoardPost, selectedText: String?) {
        guard canReplyToThread, let thread else { return }
        let prefill = makeQuotedReplyText(from: post, selectedText: selectedText)
        replyComposerContext = ReplyComposerContext(initialText: prefill, thread: thread)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = false) {
        let action = {
            proxy.scrollTo(bottomAnchorID, anchor: .bottom)
        }

        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2), action)
            } else {
                action()
            }
        }
    }

    @discardableResult
    private func scrollToPendingPostIfNeeded(_ proxy: ScrollViewProxy, animated: Bool = true) -> Bool {
        guard let target = runtime.pendingBoardPostScrollTarget, target.threadUUID == threadUUID else {
            return false
        }

        let action = {
            proxy.scrollTo(target.postUUID, anchor: .center)
        }

        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2), action)
            } else {
                action()
            }
            runtime.pendingBoardPostScrollTarget = nil
        }

        return true
    }

    private func sortedPosts(_ posts: [BoardPost]) -> [BoardPost] {
        posts.sorted { lhs, rhs in
            if lhs.isThreadBody != rhs.isThreadBody {
                return lhs.isThreadBody && !rhs.isThreadBody
            }
            if lhs.postDate != rhs.postDate {
                return lhs.postDate < rhs.postDate
            }
            return lhs.uuid < rhs.uuid
        }
    }

    var body: some View {
        Group {
            if let thread {
                postsContainer(for: thread)
            } else {
                ContentUnavailableView("Thread unavailable", systemImage: "exclamationmark.triangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
#if os(macOS)
        // Boards › Quote: the last post of the thread, the one most often answered.
        .sectionMenuActions(.boards, available: nil) { id in
            guard id == "boards.quote", let post = thread.flatMap({ sortedPosts($0.posts).last }) else { return false }
            openReplyFromPost(post, selectedText: nil)
            return true
        }
#endif
        .sheet(item: $postToEdit) { post in
            EditPostView(post: post, thread: thread)
                .environment(runtime)
        }
        .sheet(item: $replyComposerContext) { context in
            ReplyView(thread: context.thread, initialText: context.initialText)
                .environment(runtime)
        }
        .confirmationDialog(
            "Delete post?",
            isPresented: Binding(
                get: { postToDelete != nil },
                set: { if !$0 { postToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                guard let post = postToDelete, let thread else { return }
                Task {
                    do {
                        try await runtime.deletePost(post, in: thread)
                        try await runtime.getPosts(forThread: thread)
                        await MainActor.run { postToDelete = nil }
                    } catch {
                        await MainActor.run {
                            runtime.lastError = error
                            postToDelete = nil
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                postToDelete = nil
            }
        } message: {
            Text(postToDelete?.text ?? "")
        }
        .background(Color.boardsTextBackground)
        .onChange(of: threadUUID) {
            selectedImageSource = nil
        }
        // Whatever window or tab it was left in. A task of its own: asking changes isStale, and a
        // task tied to it would be cancelled by its own request.
        .onChange(of: StaleThread(uuid: threadUUID, isStale: thread?.isStale == true), initial: true) {
            guard let thread, thread.isStale else { return }
            Task {
                do {
                    try await runtime.getPosts(forThread: thread)
                } catch {
                    // Said on the page when it is the other server that does not answer.
                    if !thread.isUnreachable { runtime.lastError = error }
                }
            }
        }
    }

    private func postsContainer(for thread: BoardThread) -> some View {
        GeometryReader { geometry in
            let postContentWidth = max(280, geometry.size.width - 32)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        postsContent(for: thread, availableContentWidth: postContentWidth)
                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchorID)
                    }
#if os(macOS)
                    .background(EndKeeper(startsAtEnd: runtime.pendingBoardPostScrollTarget?.threadUUID != threadUUID, state: listEnd) { proxy.scrollTo(bottomAnchorID, anchor: .bottom) })
#endif
                }
                .background(Color.boardsTextBackground)
#if os(macOS)
                .chatQuickLookSpaceMonitor(isEnabled: selectedImageSource != nil) {
                    openSelectedImageQuickLook()
                }
#endif
                .onAppear {
                    if thread.postsLoaded {
                        if !scrollToPendingPostIfNeeded(proxy, animated: false) {
                            scrollToBottom(proxy)
                        }
                    }
                }
                .onChange(of: thread.loadCount) { _, count in
                    if !scrollToPendingPostIfNeeded(proxy, animated: false), count == 1 {
                        scrollToBottom(proxy)
                    }
                }
                // Whoever reads further up stays there when somebody else replies. At the end, the
                // list follows by itself.
                .onChange(of: thread.visiblePosts.count) { old, new in
                    guard thread.postsLoaded, new > old, sortedPosts(thread.visiblePosts).last?.isOwn == true else { return }
#if os(macOS)
                    listEnd.follow()
#else
                    scrollToBottom(proxy, animated: true)
#endif
                }
            }
        }
    }

    @ViewBuilder
    private func postsContent(for thread: BoardThread, availableContentWidth: CGFloat) -> some View {
        if !thread.postsLoaded, thread.isUnreachable {
            ContentUnavailableView {
                Text(String(format: String(localized: "%@ cannot be reached at the moment."), runtime.board(path: boardPath)?.origin ?? ""))
                    .font(.headline)
            } actions: {
                Button("links.try_again") { Task { try? await runtime.getPosts(forThread: thread) } }
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        } else if !thread.postsLoaded {
            ProgressView("Loading posts…")
                .padding(40)
        } else if thread.visiblePosts.isEmpty {
            ContentUnavailableView("No Posts", systemImage: "text.alignleft")
                .padding(40)
                .frame(maxWidth: .infinity)
        } else {
            ForEach(sortedPosts(thread.visiblePosts)) { post in
                postRow(post, of: thread, availableContentWidth: availableContentWidth)
            }
            if isShared, runtime.board(path: boardPath)?.writable != true {
                Text("This board is read only here.")
                    .foregroundStyle(.secondary)
                    .padding(20)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var canReact: Bool {
        runtime.hasPrivilege("wired.account.board.add_reactions") && (!isShared || runtime.board(path: boardPath)?.writable == true)
    }

    private func postRow(_ post: BoardPost, of thread: BoardThread, availableContentWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            PostRowView(
                post: post,
                highlightQuery: highlightQuery,
                availableContentWidth: availableContentWidth,
                mentionedNick: post.authorServer == nil ? runtime.currentNick : nil,
                canReply: canReplyToThread,
                canEdit: canEditPost(post),
                canDelete: canDeletePost(post),
                canReact: canReact,
                selectedImageSource: selectedImageSource,
                onReply: { openReplyFromPost(post, selectedText: nil) },
                onQuote: { selectedText in openReplyFromPost(post, selectedText: selectedText) },
                onEdit: { postToEdit = post },
                onDelete: { postToDelete = post },
                onToggleReaction: { emoji in
                    Task {
                        do { try await runtime.toggleReaction(emoji: emoji, forPost: post) } catch { runtime.lastError = error }
                    }
                },
                onSelectImage: { source in
                    selectedImageSource = source
                },
                onOpenQuickLook: { source in
                    selectedImageSource = source
                    openQuickLook(for: source)
                },
                onChat: { runtime.chatAboutItem = .post(post, in: thread) },
                onCopyLink: { runtime.copyLink(of: .post(post, in: thread)) }
            )
            .padding(.horizontal)
            .id(post.uuid)
            .task(id: post.uuid) {
                guard !post.reactionsLoaded else { return }
                try? await runtime.getReactions(forPost: post)
            }

            Divider()
                .padding(.horizontal)
        }
    }

#if os(macOS)
    private func openSelectedImageQuickLook() {
        guard let selectedImageSource else { return }
        openQuickLook(for: selectedImageSource)
    }

    private func openQuickLook(for source: ChatImageQuickLookSource) {
        Task {
            do {
                let url = try await source.quickLookURL(connectionID: runtime.id, runtime: runtime)
                await MainActor.run {
                    quickLookController.present(localURL: url, title: source.title)
                }
            } catch {
                await MainActor.run {
                    runtime.lastError = error
                }
            }
        }
    }
#endif
}
