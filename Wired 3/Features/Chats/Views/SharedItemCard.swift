//
//  SharedItemCard.swift
//  Wired-macOS
//
//  The card that stands for a thread, a post, a file or a folder talked about in a chat or a
//  private message. What it shows is asked of the server with the reader's own rights: someone
//  who may not read the board or the folder only learns that it is not for them.
//

import SwiftUI
import AppKit
import WiredSwift

struct SharedItemCard: View {
    @Environment(ConnectionRuntime.self) private var runtime
    @EnvironmentObject private var transfers: TransferManager

    /// The title said with the link, shown until the server answers.
    let title: String?
    let link: WiredLink
    /// In the Chat window, before it is sent: nothing to open yet.
    var isPreview = false
    /// Who shared it, for the menu.
    var person: PersonMenuTarget?

    private enum Content: Equatable {
        case loading
        case thread(board: String, subject: String, author: String, date: Date, excerpt: String?, replies: Int, isPost: Bool)
        case file(name: String, path: String, detail: String, isFolder: Bool)
        case notAllowed
        case gone
        case hidden
    }

    @State private var loaded: Content = .loading
    @State private var thread: BoardThread?
    @State private var post: BoardPost?

    private var content: Content { isHidden ? .hidden : loaded }

    /// Known before it is loaded when the thread is in the list.
    private var isHidden: Bool {
        guard runtime.hidesSomebody, case let .thread(_, threadUUID, postUUID) = link.target else { return false }
        let thread = thread ?? runtime.thread(uuid: threadUUID)
        let post = post ?? postUUID.flatMap { uuid in thread?.posts.first { $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame } }
        return thread?.isHidden == true || post?.isHidden == true
    }

    /// Whose title it is, is not known yet.
    private var loadingTitle: String { runtime.hidesSomebody && !isFile ? fallbackName : title ?? fallbackName }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                icon
                    .frame(width: 34, height: 34)
                    .background(iconGround, in: RoundedRectangle(cornerRadius: 8))
                details
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isUnavailable ? Color.secondary.opacity(0.5) : Color.secondary.opacity(0.3),
                              style: StrokeStyle(lineWidth: 1, dash: isUnavailable ? [4, 3] : []))
        )
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture(count: 2) { open() }
        .contextMenu {
            if !isPreview && !isUnavailable {
                Button(openTitle) { open() }
            }
            if content != .hidden {
                Button("Copy Link") {
                    runtime.copyLink(of: SharedItem(kind: .thread, title: title ?? "", link: link))
                }
            }
            if let person { PersonMenuItems(person, hasItemsBefore: true) }
        }
        .task(id: link) { await load() }
        .accessibilityElement(children: .combine)
    }

    private var isUnavailable: Bool { [.notAllowed, .gone, .hidden].contains(content) }

    // MARK: - Parts

    @ViewBuilder
    private var icon: some View {
        switch content {
        case .notAllowed:
            Image(systemName: "lock").foregroundStyle(.secondary)
        case .gone:
            Image(systemName: "trash").foregroundStyle(.secondary)
        case .hidden:
            Image(systemName: "eye.slash").foregroundStyle(.secondary)
        case .file(_, _, _, let isFolder):
            Image(systemName: isFolder ? "folder" : "doc")
                .foregroundStyle(Color.accentColor)
        default:
            Image(systemName: "text.bubble")
                .foregroundStyle(Color.accentColor)
        }
    }

    private var iconGround: Color {
        isUnavailable ? Color.secondary.opacity(0.12) : Color.accentColor.opacity(0.12)
    }

    @ViewBuilder
    private var details: some View {
        switch content {
        case .loading:
            VStack(alignment: .leading, spacing: 3) {
                Text(loadingTitle).font(.headline).lineLimit(2)
                ProgressView().controlSize(.small)
            }
        case let .thread(board, subject, author, date, excerpt, _, isPost):
            VStack(alignment: .leading, spacing: 3) {
                Text(boardTrail(board, subject))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(isPost
                     ? String(format: String(localized: "Post by %@ · %@"), author, date.formatted(date: .numeric, time: .shortened))
                     : String(format: String(localized: "Thread by %@ · %@"), author, date.formatted(date: .numeric, time: .shortened)))
                    .font(.headline)
                    .lineLimit(2)
                if let excerpt, !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        case let .file(name, path, detail, _):
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline).lineLimit(2)
                Text("\(detail) · \((path as NSString).deletingLastPathComponent)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        case .notAllowed:
            VStack(alignment: .leading, spacing: 3) {
                Text("Content Not Available").font(.headline)
                Text(isFile ? "You are not allowed to see this file." : "You are not allowed to read this board.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .hidden:
            Text("You have hidden the person who wrote this.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(minHeight: 34)
        case .gone:
            VStack(alignment: .leading, spacing: 3) {
                Text(isFile ? "This file no longer exists" : "This post no longer exists").font(.headline)
                if let title, !title.isEmpty {
                    Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if !isPreview {
            switch content {
            case let .thread(_, _, _, _, _, replies, _):
                Divider()
                HStack {
                    Text(replies == 1 ? String(localized: "1 reply") : String(format: String(localized: "%d replies"), replies))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(openTitle) { open() }
                        .buttonStyle(.link)
                }
            case let .file(_, _, _, isFolder):
                Divider()
                HStack {
                    Button("Show in Files") { open() }
                        .buttonStyle(.link)
                    Spacer()
                    if !isFolder {
                        Button(String(localized: "action.download", defaultValue: "Download")) { download() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                }
            default:
                EmptyView()
            }
        }
    }

    // MARK: - Actions

    private var isFile: Bool {
        if case .file = link.target { return true }
        return false
    }

    private var fallbackName: String {
        switch link.target {
        case .file(let path): return (path as NSString).lastPathComponent
        case .thread: return String(localized: "Thread")
        }
    }

    private var openTitle: String {
        switch link.target {
        case .file: return String(localized: "Show in Files")
        case .thread(_, _, let post): return post == nil ? String(localized: "Open Thread") : String(localized: "Open Post")
        }
    }

    private func boardTrail(_ board: String, _ subject: String) -> String {
        let parts = runtime.displayPath(board).split(separator: "/").map(String.init) + [subject]
        return parts.joined(separator: " › ")
    }

    private func open() {
        guard !isPreview, !isUnavailable else { return }
        runtime.show(link)
    }

    private func download() {
        guard case let .file(path) = link.target else { return }
        let file = FileItem((path as NSString).lastPathComponent, path: path, type: .file)
        switch transfers.queueDownload(file, with: runtime.id, overwriteExistingFile: false) {
        case .started, .resumed:
            break
        case .needsOverwrite(let destination):
            // Already downloaded: shown where it is rather than replaced without asking.
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: destination)])
        case .failed:
            runtime.lastError = WiredError(withTitle: "Download Error", message: "Unable to download \(file.name).")
        }
    }

    // MARK: - Loading

    @MainActor
    private func load() async {
        switch link.target {
        case let .thread(board, threadUUID, postUUID):
            loaded = await loadThread(board: board, threadUUID: threadUUID, postUUID: postUUID)
        case let .file(path):
            do {
                let file = try await runtime.sharedFileInfo(path: path)
                let isFolder = file.type.isDirectoryLike
                let detail = isFolder
                    ? (file.directoryCount == 1 ? String(localized: "1 item") : String(format: String(localized: "%d items"), file.directoryCount))
                    : ByteCountFormatter.string(fromByteCount: Int64(file.dataSize), countStyle: .file)
                loaded = .file(name: file.name.isEmpty ? (path as NSString).lastPathComponent : file.name,
                                path: path, detail: detail, isFolder: isFolder)
            } catch {
                loaded = Self.isDenied(error) ? .notAllowed : .gone
            }
        }
    }

    @MainActor
    private func loadThread(board: String?, threadUUID: String, postUUID: String?) async -> Content {
        if !runtime.boardsLoaded { await runtime.reloadBoardsAndThreads() }

        var found = runtime.thread(uuid: threadUUID)
        if found == nil, let board {
            // A board the user may not read is not in their list.
            guard let known = runtime.board(path: board) else { return .notAllowed }
            await runtime.ensureThreadsLoaded(for: known)
            found = runtime.thread(boardPath: known.path, uuid: threadUUID) ?? runtime.thread(uuid: threadUUID)
        }
        guard let thread = found else { return .gone }
        self.thread = thread

        if !thread.postsLoaded {
            do {
                try await runtime.getPosts(forThread: thread)
            } catch {
                // It comes from another server, away for the moment: what is known of it is shown.
                if thread.isUnreachable {
                    return .thread(board: thread.boardPath, subject: thread.subject, author: thread.author, date: thread.postDate,
                                   excerpt: nil, replies: thread.replies, isPost: false)
                }
                return Self.isDenied(error) ? .notAllowed : .gone
            }
            // The posts come after the answer, as events of the connection.
            for _ in 0..<60 where !thread.postsLoaded {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }

        let post = postUUID.flatMap { uuid in thread.posts.first { $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame } }
        if postUUID != nil, post == nil, thread.postsLoaded { return .gone }
        let shown = post ?? thread.body
        self.post = shown
        return .thread(
            board: thread.boardPath,
            subject: thread.subject,
            author: shown?.author ?? thread.author,
            date: shown?.postDate ?? thread.postDate,
            excerpt: shown?.text.sharedExcerpt(),
            replies: thread.replies,
            isPost: post != nil
        )
    }

    private static func isDenied(_ error: Error) -> Bool {
        let text = String(describing: error).lowercased()
        return text.contains("permission") || text.contains("denied") || text.contains("not allowed")
    }
}
