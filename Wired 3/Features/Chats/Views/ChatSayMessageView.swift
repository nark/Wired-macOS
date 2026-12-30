//
//  ChatMessageView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 25/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import Network
import SwiftUI
import WiredSwift
import Foundation
import CryptoKit

struct ChatSayMessageView: View {
    @Environment(ConnectionRuntime.self) private var runtime
    @AppStorage("TimestampEveryMessage") var timestampEveryMessage: Bool = false
    @AppStorageCodable(key: "ChatHighlightRules", defaultValue: [])

    private var highlightRules: [ChatHighlightRule]

    var message: ChatEvent
    var showNickname: Bool = true
    var showAvatar: Bool = true
    var isGroupedWithNext: Bool = false
    var selectedImageSource: ChatImageQuickLookSource?
    var onSelectImage: ((ChatImageQuickLookSource) -> Void)?
    var onOpenQuickLook: ((ChatImageQuickLookSource) -> Void)?

    @State var isHovered: Bool = false

    private var primaryImageURL: URL? {
        message.cachedPrimaryHTTPImageURL
    }

    private var imageAttachments: [ChatAttachmentDescriptor] {
        message.attachments.filter(\.isImage)
    }

    private var fileAttachments: [ChatAttachmentDescriptor] {
        message.attachments.filter { !$0.isImage }
    }

    private var trimmedMessageText: String {
        message.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isImageOnlyMessage: Bool {
        guard let primaryImageURL else { return false }
        return trimmedMessageText == primaryImageURL.absoluteString
    }

    private var shouldShowTextBubble: Bool {
        !trimmedMessageText.isEmpty && !isImageOnlyMessage
    }

    private var isEmojiOnlyMessage: Bool {
        primaryImageURL == nil && trimmedMessageText.isShortEmojiOnly
    }

    var body: some View {
        let isFromYou = message.isFromCurrentUser ?? (message.user.id == runtime.userID)
        let matchedRule = highlightRules.first(matching: message.text)
        let bubbleFillColor = matchedRule?.color.swiftUIColor
        let bubbleTextColor = matchedRule?.color.contrastTextColor
        let linkColor = bubbleTextColor ?? (isFromYou ? .white : .blue)
        let baseBottomSpacing: CGFloat = isGroupedWithNext ? 2 : 8
        let hasReactions = !message.reactions.isEmpty
        let bubbleStackBottomSpacing: CGFloat = hasReactions ? 0 : baseBottomSpacing
        let reactionMessageBottomSpacing: CGFloat = hasReactions ? 12 : 0

        VStack(alignment: isFromYou ? .trailing : .leading, spacing: 0) {
            HStack(alignment: .bottom) {
                if isFromYou {
                    Spacer()
                    VStack(alignment: .trailing) {
                        if showNickname {
                            Text(message.user.name)
                                .font(.caption)
                                .foregroundStyle(.gray)
                                .padding(.trailing, 10)
                        }
                        messageContentStack(
                            isFromYou: isFromYou,
                            linkColor: linkColor,
                            bubbleFillColor: bubbleFillColor,
                            bubbleTextColor: bubbleTextColor
                        )
                        ChatReactionBarView(event: message)
                            .padding(.trailing, 22)
                            .padding(.top, -14)
                            .padding(.bottom, 2)
                            .zIndex(1)
                    }
                    .padding(.bottom, bubbleStackBottomSpacing)
                    .alignmentGuide(.bottom) { d in isEmojiOnlyMessage ? d[VerticalAlignment.center] : d[.bottom] }

                    avatarView
                        .alignmentGuide(.bottom) { d in isEmojiOnlyMessage ? d[VerticalAlignment.center] : d[.bottom] }

                } else {
                    avatarView
                        .alignmentGuide(.bottom) { d in isEmojiOnlyMessage ? d[VerticalAlignment.center] : d[.bottom] }

                    VStack(alignment: .leading) {
                        if showNickname {
                            Text(message.user.name)
                                .font(.caption)
                                .foregroundStyle(.gray)
                                .padding(.leading, 10)
                        }
                        messageContentStack(
                            isFromYou: isFromYou,
                            linkColor: linkColor,
                            bubbleFillColor: bubbleFillColor,
                            bubbleTextColor: bubbleTextColor
                        )
                        ChatReactionBarView(event: message)
                            .padding(.leading, 22)
                            .padding(.top, -14)
                            .padding(.bottom, 2)
                            .zIndex(1)
                    }
                    .padding(.bottom, bubbleStackBottomSpacing)
                    .alignmentGuide(.bottom) { d in isEmojiOnlyMessage ? d[VerticalAlignment.center] : d[.bottom] }
                    Spacer()
                }
            }

            if timestampEveryMessage {
                HoverableRelativeDateText(date: message.date)
                    .foregroundStyle(.gray)
                    .monospacedDigit()
                    .font(.caption)
                    .padding(.bottom, 3)
                    .padding(isFromYou ? .trailing : .leading, 45)
            }
        }
        .padding(.bottom, reactionMessageBottomSpacing)
        .mentionMark(of: message)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .id(message.id)
        .animation(nil, value: showNickname)
        .animation(nil, value: showAvatar)
        .animation(nil, value: isGroupedWithNext)
        .onHover { isHover in
            isHovered = isHover
        }
    }

    @ViewBuilder
    private func messageContentStack(
        isFromYou: Bool,
        linkColor: Color,
        bubbleFillColor: Color?,
        bubbleTextColor: Color?
    ) -> some View {
        VStack(alignment: isFromYou ? .trailing : .leading, spacing: 6) {
            if isEmojiOnlyMessage {
                Text(trimmedMessageText)
                    .font(.system(size: 52))
                    .padding(.horizontal, 4)
                    .chatReactionGesture(for: message, allowDoubleClick: true)
            } else if shouldShowTextBubble, let pieces = message.text.sharedPieces {
                // What is talked about: its words in a bubble, each shared thing as a card.
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .text(let text):
                        textBubble(text, isFromYou: isFromYou, linkColor: linkColor, bubbleFillColor: bubbleFillColor,
                                   bubbleTextColor: bubbleTextColor, showsTail: false)
                    case let .shared(title, link):
                        SharedItemCard(title: title, link: link, person: .chatMessage(message))
                            .chatReactionGesture(for: message)
                    }
                }
            } else if shouldShowTextBubble {
                textBubble(message.text, isFromYou: isFromYou, linkColor: linkColor, bubbleFillColor: bubbleFillColor,
                           bubbleTextColor: bubbleTextColor,
                           showsTail: primaryImageURL == nil && imageAttachments.isEmpty && fileAttachments.isEmpty && !isGroupedWithNext)
            }

            if let primaryImageURL {
                let source = ChatImageQuickLookSource.remote(primaryImageURL)
                ChatRemoteImageBubbleView(
                    url: primaryImageURL,
                    isFromYou: isFromYou,
                    showsTail: imageAttachments.isEmpty && fileAttachments.isEmpty && !isGroupedWithNext,
                    isSelected: selectedImageSource?.selectionID == source.selectionID,
                    onSelect: {
                        onSelectImage?(source)
                    },
                    onOpenQuickLook: {
                        onOpenQuickLook?(source)
                    },
                    chatEvent: message
                )
                .chatReactionGesture(for: message)
            }

            ForEach(Array(imageAttachments.enumerated()), id: \.element.id) { index, attachment in
                let source = ChatImageQuickLookSource.attachment(attachment)
                ChatAttachmentImageBubbleView(
                    attachment: attachment,
                    isFromYou: isFromYou,
                    showsTail: index == imageAttachments.count - 1 && fileAttachments.isEmpty && !isGroupedWithNext,
                    isSelected: selectedImageSource?.selectionID == source.selectionID,
                    onSelect: {
                        onSelectImage?(source)
                    },
                    onOpenQuickLook: {
                        onOpenQuickLook?(source)
                    },
                    chatEvent: message
                )
                .chatReactionGesture(for: message)
            }

            ForEach(Array(fileAttachments.enumerated()), id: \.element.id) { index, attachment in
                ChatAttachmentFileBubbleView(
                    attachment: attachment,
                    isFromYou: isFromYou,
                    showsTail: index == fileAttachments.count - 1 && !isGroupedWithNext,
                    chatEvent: message
                )
                .chatReactionGesture(for: message)
            }
        }
    }

    private func textBubble(
        _ text: String,
        isFromYou: Bool,
        linkColor: Color,
        bubbleFillColor: Color?,
        bubbleTextColor: Color?,
        showsTail: Bool
    ) -> some View {
        ChatFormattedText(text: text, linkColor: linkColor, mentionedNick: message.mentionedNick, hasOwnColors: bubbleFillColor != nil)
            .messageBubbleStyle(
                isFromYou: isFromYou,
                customFillColor: bubbleFillColor,
                customForegroundColor: bubbleTextColor,
                showsTail: showsTail
            )
            .chatReactionGesture(for: message, allowDoubleClick: true)
            .containerRelativeFrame(
                .horizontal,
                count: 4,
                span: 3,
                spacing: 0,
                alignment: isFromYou ? .trailing : .leading
            )
    }

    @ViewBuilder
    private var avatarView: some View {
        if showAvatar {
            if let icon = Image(data: message.user.icon) {
                icon
                    .resizable()
                    .frame(width: 32, height: 32)
                    .padding(.bottom, 6)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .frame(width: 32, height: 32)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
            }
        } else {
            Color.clear
                .frame(width: 32, height: 32)
                .padding(.bottom, 6)
        }
    }
}

actor ChatRemoteImageCache {
    static let shared = ChatRemoteImageCache()

    private let memoryCache = NSCache<NSURL, NSData>()
    private let fileManager = FileManager.default
    private let cacheDirectoryURL: URL

    init() {
        let cachesDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        cacheDirectoryURL = cachesDirectory.appendingPathComponent("ChatRemoteImages", isDirectory: true)
        try? fileManager.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
        memoryCache.countLimit = 128
        memoryCache.totalCostLimit = 64 * 1024 * 1024
    }

    func data(for url: URL) -> Data? {
        if let cached = memoryCache.object(forKey: url as NSURL) {
            return Data(referencing: cached)
        }

        let fileURL = cachedFileURL(for: url)
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }

        memoryCache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
        return data
    }

    func store(_ data: Data, for url: URL) {
        memoryCache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
        let fileURL = cachedFileURL(for: url)
        try? data.write(to: fileURL, options: [.atomic])
    }

    private func cachedFileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let key = digest.map { String(format: "%02x", $0) }.joined()
        let pathExtension = url.pathExtension.isEmpty ? "bin" : url.pathExtension.lowercased()
        return cacheDirectoryURL.appendingPathComponent("\(key).\(pathExtension)", isDirectory: false)
    }
}

/// Pictures behind web links. Loading one tells its site who looks, from which address and when:
/// anybody can post a link just to learn it. So none is asked for before a click, unless the user
/// chose otherwise in the settings.
enum WebPictures {
    static let alwaysShowKey = "ShowWebPictures"
    static let largestSize = 25 * 1024 * 1024

    static func alwaysShows(in defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: alwaysShowKey) }

    /// Whether a picture may load without a click. Never from the local network, whatever the
    /// setting: a message could otherwise make this Mac call a router or another machine there.
    static func loadsByItself(_ url: URL, alwaysShows: Bool) -> Bool { alwaysShows && !isLocal(url) }

    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[].")), !host.isEmpty else { return true }
        // A number written in octal, "0177.0.0.1", is read differently by the two sides: refused.
        let parts = host.split(separator: ".")
        if parts.allSatisfy({ $0.allSatisfy(\.isNumber) }), parts.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) { return true }
        if let address = IPv4Address(host) { return isLocal(address) }
        if let address = IPv6Address(host) {
            if let mapped = address.asIPv4 { return isLocal(mapped) }
            let bytes = address.rawValue
            return address.isLoopback || address.isLinkLocal || address == .any || bytes[bytes.startIndex] & 0xFE == 0xFC
        }
        // A name without a dot, or a number written another way (0x7f000001, 2130706433).
        return !host.contains(".") || [".local", ".localhost", ".lan", ".home", ".internal", ".home.arpa"].contains { host.hasSuffix($0) }
            || host.split(separator: ".").allSatisfy { $0.first?.isNumber == true }
    }

    private static func isLocal(_ address: IPv4Address) -> Bool {
        let bytes = [UInt8](address.rawValue)
        switch (bytes[0], bytes[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168), (100, 64...127), (224..., _): return true
        default: return false
        }
    }

    /// Nothing that would let a site recognize the user from one picture to the next.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    /// For a picture the user has asked for.
    static func data(from url: URL) async throws -> Data {
        if let cached = await ChatRemoteImageCache.shared.data(for: url) { return cached }
        let session = URLSession(configuration: configuration())
        defer { session.finishTasksAndInvalidate() }
        let (data, _) = try await session.data(from: url, delegate: RedirectionGuard(from: url))
        guard data.count <= largestSize else { throw URLError(.dataLengthExceedsMaximum) }
        await ChatRemoteImageCache.shared.store(data, for: url)
        return data
    }

    /// A site may send elsewhere, but not into the local network, nor out of the web.
    static func mayFollow(_ request: URLRequest, from url: URL) -> Bool {
        guard let target = request.url, ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return false }
        return !isLocal(target) || isLocal(url)
    }

    private final class RedirectionGuard: NSObject, URLSessionTaskDelegate {
        private let origin: URL
        init(from origin: URL) { self.origin = origin }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            WebPictures.mayFollow(request, from: origin) ? request : nil
        }
    }
}

@MainActor
final class ChatRemoteImageLoader: NSObject, ObservableObject, @preconcurrency URLSessionDataDelegate {
    enum Phase {
        case idle
        /// Not on this Mac, and the user has not asked for it: nothing was sent.
        case waiting
        case loading(progress: Double?)
        case success(PlatformImage)
        case failure
    }

    @Published private(set) var phase: Phase = .idle

    private let url: URL
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var receivedData = Data()
    private var expectedContentLength: Int64 = NSURLSessionTransferSizeUnknown
    private var didStart = false
    /// Asked for by a click: shown as such, and carried on when the list moves the picture out of sight.
    private(set) var isAskedByClick = false
    /// What was asked for by a click since the launch: a view made again goes on, without another click.
    private static var asked: Set<URL> = []

    static func wasAsked(_ url: URL) -> Bool { asked.contains(url) }

    init(url: URL) {
        self.url = url
        super.init()
    }

    deinit {
        dataTask?.cancel()
        session?.invalidateAndCancel()
    }

    /// `isAsked`: by a click, or once for all in the settings.
    func load(isAsked: Bool) {
        guard !didStart else { return }
        didStart = true

        Task {
            if let cachedData = await ChatRemoteImageCache.shared.data(for: url),
               let image = AppImageCodec.platformImage(from: cachedData) {
                phase = .success(image)
                return
            }
            guard isAsked else {
                didStart = false
                phase = .waiting
                return
            }

            startNetworkLoad()
        }
    }

    /// A click. It shows at once, before anything is read or sent, and also tries again what failed.
    func ask() {
        switch phase {
        case .waiting, .failure: break
        case .idle, .loading, .success: return
        }
        isAskedByClick = true
        Self.asked.insert(url)
        phase = .loading(progress: nil)
        didStart = false
        load(isAsked: true)
    }

    private func fail() {
        Self.asked.remove(url)
        phase = .failure
    }

    /// Gone from the screen before the end: it is not a failure, and can be asked for again.
    func cancel() {
        guard !isAskedByClick else { return }
        dataTask?.cancel()
        dataTask = nil
        session?.invalidateAndCancel()
        session = nil
        if case .loading = phase {
            phase = .waiting
            didStart = false
        }
    }

    private func startNetworkLoad() {
        phase = .loading(progress: nil)
        receivedData = Data()
        expectedContentLength = NSURLSessionTransferSizeUnknown

        let session = URLSession(configuration: WebPictures.configuration(), delegate: self, delegateQueue: .main)
        self.session = session

        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request)
        dataTask = task
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        WebPictures.mayFollow(request, from: url) ? request : nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard session === self.session else { return .cancel }
        if let mimeType = response.mimeType?.lowercased(),
           !mimeType.hasPrefix("image/") {
            fail()
            return .cancel
        }

        guard response.expectedContentLength <= Int64(WebPictures.largestSize) else {
            fail()
            return .cancel
        }

        expectedContentLength = response.expectedContentLength
        phase = .loading(progress: progressValue)
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard session === self.session else { return }
        guard receivedData.count + data.count <= WebPictures.largestSize else {
            fail()
            dataTask.cancel()
            return
        }
        receivedData.append(data)
        phase = .loading(progress: progressValue)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session else { return }
        defer {
            dataTask = nil
            session.finishTasksAndInvalidate()
            self.session = nil
        }

        guard error == nil else {
            fail()
            return
        }

        guard !receivedData.isEmpty,
              let image = AppImageCodec.platformImage(from: receivedData) else {
            fail()
            return
        }

        let finalData = receivedData
        Task {
            await ChatRemoteImageCache.shared.store(finalData, for: url)
        }
        phase = .success(image)
    }

    private var progressValue: Double? {
        guard expectedContentLength > 0 else { return nil }
        return min(max(Double(receivedData.count) / Double(expectedContentLength), 0), 1)
    }
}

#if os(macOS)
private final class _AnimatingImageView: NSImageView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

private struct AnimatedNSImageView: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> _AnimatingImageView {
        let view = _AnimatingImageView()
        view.animates = true
        view.imageScaling = .scaleProportionallyUpOrDown
        return view
    }

    func updateNSView(_ nsView: _AnimatingImageView, context: Context) {
        nsView.image = image
    }
}
#endif

struct ChatRemoteImageBubbleView: View {
    @Environment(ConnectionRuntime.self) private var runtime

    let url: URL
    let isFromYou: Bool
    let showsTail: Bool
    var maxBubbleWidth: CGFloat = 280
    var maxBubbleHeight: CGFloat = 360
    var isSelected: Bool = false
    var onSelect: (() -> Void)?
    var onOpenQuickLook: (() -> Void)?
    /// When set and reactions are enabled, the bubble's context menu
    /// surfaces an "Add Reaction…" entry that opens the picker.
    var chatEvent: ChatEvent?
    /// What the menu speaks of outside of the chats.
    var person: PersonMenuTarget?

    @StateObject private var loader: ChatRemoteImageLoader
    @AppStorage(WebPictures.alwaysShowKey) private var alwaysShows = false
    @State private var showReactionPicker = false

    init(
        url: URL,
        isFromYou: Bool,
        showsTail: Bool,
        maxBubbleWidth: CGFloat = 280,
        maxBubbleHeight: CGFloat = 360,
        isSelected: Bool = false,
        onSelect: (() -> Void)? = nil,
        onOpenQuickLook: (() -> Void)? = nil,
        chatEvent: ChatEvent? = nil,
        person: PersonMenuTarget? = nil,
        loader: ChatRemoteImageLoader? = nil
    ) {
        self.url = url
        self.isFromYou = isFromYou
        self.showsTail = showsTail
        self.maxBubbleWidth = maxBubbleWidth
        self.maxBubbleHeight = maxBubbleHeight
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onOpenQuickLook = onOpenQuickLook
        self.chatEvent = chatEvent
        self.person = person
        _loader = StateObject(wrappedValue: loader ?? ChatRemoteImageLoader(url: url))
    }

    private func resolvedSize(for image: PlatformImage) -> CGSize {
        let natural = image.size
        guard natural.width > 0, natural.height > 0 else { return placeholderSize }
        let ratio = natural.height / natural.width
        var w = min(natural.width, maxBubbleWidth)
        var h = w * ratio
        if h > maxBubbleHeight {
            h = maxBubbleHeight
            w = h / ratio
        }
        return CGSize(width: ceil(w), height: ceil(h))
    }

    private var currentSize: CGSize {
        if case .success(let image) = loader.phase {
            return resolvedSize(for: image)
        }
        // The same size from the click to the picture: nothing moves under the pointer.
        if isCompact { return CGSize(width: min(maxBubbleWidth, 260), height: 64) }
        return placeholderSize
    }

    private var placeholderSize: CGSize {
        CGSize(width: maxBubbleWidth, height: min(maxBubbleHeight, maxBubbleWidth * 0.68))
    }

    var body: some View {
        bubbleContent
        .frame(width: currentSize.width, height: currentSize.height)
        .overlay(selectionOverlay)
        .contentShape(Rectangle())
        .contextMenu { contextMenuItems }
        .popover(
            isPresented: $showReactionPicker,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .bottom
        ) {
            EmojiPickerPopover { emoji in
                showReactionPicker = false
                if let event = chatEvent {
                    Task { try? await runtime.toggleChatReaction(emoji: emoji, on: event) }
                }
            }
        }
        .onTapGesture {
            if !isCompact { onSelect?() }
        }
        .onTapGesture(count: 2) {
            guard !isCompact else { return }
            onSelect?()
            onOpenQuickLook?()
        }
        .onAppear {
            loader.load(isAsked: ChatRemoteImageLoader.wasAsked(url) || WebPictures.loadsByItself(url, alwaysShows: alwaysShows))
        }
        .onChange(of: alwaysShows) { _, alwaysShows in
            if isWaiting, WebPictures.loadsByItself(url, alwaysShows: alwaysShows) { loader.load(isAsked: true) }
        }
        .onDisappear {
            loader.cancel()
        }
    }

    private var isWaiting: Bool {
        if case .waiting = loader.phase { return true }
        return false
    }

    /// A button in place of the picture: to be asked for, on its way after a click, or failed.
    private var isCompact: Bool {
        switch loader.phase {
        case .waiting, .failure: true
        case .loading: loader.isAskedByClick
        case .idle, .success: false
        }
    }

    /// The link, whole in its tooltip, and what a click does. A real button: a tap gesture lost the
    /// clicks that lasted or moved a little, to those around it.
    private var askButton: some View {
        Button { loader.ask() } label: {
            HStack(spacing: 10) {
                Group {
                    switch loader.phase {
                    case .loading: ProgressView().controlSize(.small)
                    case .failure: Image(systemName: "photo.badge.exclamationmark").font(.title3)
                    default: Image(systemName: "photo").font(.title3)
                    }
                }
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    askTitle
                    Text(url.host ?? url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(AskButtonStyle())
        .help(url.absoluteString)
    }

    @ViewBuilder
    private var askTitle: some View {
        switch loader.phase {
        case .loading:
            Text("Loading Picture…").font(.callout.weight(.medium)).foregroundStyle(.secondary)
        case .failure:
            Text("Picture Not Loaded. Try Again").font(.callout.weight(.medium)).foregroundStyle(Color.accentColor).lineLimit(1).minimumScaleFactor(0.8)
        default:
            Text("Show Picture").font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
        }
    }

    private struct AskButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background(Color.primary.opacity(configuration.isPressed ? 0.12 : 0))
        }
    }

    private var canAddReaction: Bool {
        guard let event = chatEvent, event.serverMessageID != nil else { return false }
        return runtime.canUseChatReactions
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if canAddReaction {
            Button {
                showReactionPicker = true
            } label: {
                Label("Add Reaction…", systemImage: "face.smiling")
            }
            Divider()
        }
#if os(macOS)
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            Label("Open in Browser", systemImage: "safari")
        }
        Button {
            downloadImage()
        } label: {
            Label("Download Image", systemImage: "square.and.arrow.down")
        }
#endif
        if let person = person ?? chatEvent.map(PersonMenuTarget.chatMessage) { PersonMenuItems(person, hasItemsBefore: true) }
    }

#if os(macOS)
    @MainActor
    private func downloadImage() {
        Task {
            guard let data = try? await WebPictures.data(from: url) else { return }

            let panel = NSSavePanel()
            panel.nameFieldStringValue = url.lastPathComponent.isEmpty ? "image" : url.lastPathComponent
            panel.canCreateDirectories = true
            if panel.runModal() == .OK, let saveURL = panel.url {
                try? data.write(to: saveURL, options: .atomic)
            }
        }
    }
#endif

    private var bubbleContent: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.secondary.opacity(0.18),
                    Color.secondary.opacity(0.12)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if case .success(let image) = loader.phase {
                imageView(image)
            } else if isCompact {
                askButton
            } else {
                loadingOverlay
            }
        }
        .frame(width: currentSize.width, height: currentSize.height)
        .mask(bubbleMask)
        .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
    }

    private var selectionOverlay: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(Color.accentColor.opacity(isSelected ? 0.35 : 0), lineWidth: 1)
            .padding(1)
    }

    private var bubbleMask: some View {
        MessageBubble(showsTail: showsTail)
            .fill(Color.white)
            .rotation3DEffect(isFromYou ? .degrees(0) : .degrees(180), axis: (x: 0, y: 1, z: 0))
    }

    private func imageView(_ image: PlatformImage) -> some View {
        let size = resolvedSize(for: image)
        let isGIF = url.pathExtension.lowercased() == "gif"
        return Group {
            #if os(iOS)
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
            #else
            if isGIF {
                AnimatedNSImageView(image: image)
            } else {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            }
            #endif
        }
        .frame(width: size.width, height: size.height)
    }

    private var loadingOverlay: some View {
        ZStack {
            Rectangle()
                .fill(.black.opacity(0.03))

            VStack(spacing: 10) {
                switch loader.phase {
                case .loading(let progress):
                    if let progress {
                        ProgressView(value: progress, total: 1)
                            .progressViewStyle(.linear)
                            .frame(width: 120)
                    } else {
                        ProgressView()
                            .controlSize(.regular)
                    }
                default:
                    ProgressView()
                        .controlSize(.regular)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}
