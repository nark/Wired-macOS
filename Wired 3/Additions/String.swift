//
//  String.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 03/01/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import Foundation
import SwiftUI

extension Character {
    var isEmojiCharacter: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        // Multi-scalar sequences (ZWJ, skin tone variants, etc.) are always visual emoji
        if unicodeScalars.count > 1 { return scalar.properties.isEmoji }
        // Single scalar: must default to emoji presentation (excludes #, *, 0-9, etc.)
        return scalar.properties.isEmojiPresentation
    }
}

extension String {
    /// True when the trimmed string contains only 1–3 emoji characters and nothing else.
    var isShortEmojiOnly: Bool {
        let trimmed = trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let emojis = trimmed.filter(\.isEmojiCharacter)
        return emojis.count == trimmed.count && emojis.count <= 3
    }
}

extension String {
    private static let markdownURLPattern = try? NSRegularExpression(
        pattern: "!?\\[[^\\]]*\\]\\((https?://[^\\s\\)]+)\\)",
        options: [.caseInsensitive]
    )

    /// Shared NSDataDetector for link detection — created once at startup.
    /// NSDataDetector compilation is expensive (~microseconds); sharing avoids
    /// recreating it on every message render or URL scan.
    private static let sharedLinkDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    func replacingEmoticons(using map: [String: String]) -> String {
        var result = self
        for (key, value) in map {
            result = result.replacingOccurrences(of: key, with: value)
        }
        return result
    }

    /// The same text with a space in each empty line.
    ///
    /// A selectable SwiftUI text is drawn again by AppKit once clicked, and AppKit gives an
    /// empty line more height than SwiftUI measured when the text also has coloured links:
    /// the text then slid down a little and its last line was cut. A line holding a space
    /// has the same height in both.
    func withBlankLinesHoldingASpace() -> String {
        guard contains("\n\n") || hasPrefix("\n") || hasSuffix("\n") else { return self }
        return components(separatedBy: "\n").map { $0.isEmpty ? " " : $0 }.joined(separator: "\n")
    }

    func attributedWithDetectedLinks(
        linkColor: Color? = nil,
        underlineLinks: Bool = true
    ) -> AttributedString {
        let text = withBlankLinesHoldingASpace()
        var attributed = AttributedString(text)
        let detector = Self.sharedLinkDetector
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)

        detector?.matches(in: text, options: [], range: fullRange).forEach { match in
            guard let url = match.url else { return }
            guard let range = Range(match.range, in: text) else { return }
            guard
                let lower = AttributedString.Index(range.lowerBound, within: attributed),
                let upper = AttributedString.Index(range.upperBound, within: attributed)
            else {
                return
            }

            let linkRange = lower..<upper
            attributed[linkRange].link = url
            if let linkColor {
                attributed[linkRange].foregroundColor = linkColor
            }
            if underlineLinks {
                attributed[linkRange].underlineStyle = .single
            }
        }

        return attributed
    }

    func attributedWithMarkdownAndDetectedLinks(
        linkColor: Color? = nil,
        underlineLinks: Bool = true,
        highlightQuery: String? = nil,
        highlightColor: Color = .yellow.opacity(0.35)
    ) -> AttributedString {
        let markdownOptions = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )

        let text = withBlankLinesHoldingASpace()
        var attributed = (try? AttributedString(markdown: text, options: markdownOptions))
            ?? AttributedString(text)

        let renderedString = String(attributed.characters)
        let detector = Self.sharedLinkDetector
        let fullRange = NSRange(renderedString.startIndex..<renderedString.endIndex, in: renderedString)

        detector?.matches(in: renderedString, options: [], range: fullRange).forEach { match in
            guard let url = match.url else { return }
            guard let range = Range(match.range, in: renderedString) else { return }
            guard
                let lower = AttributedString.Index(range.lowerBound, within: attributed),
                let upper = AttributedString.Index(range.upperBound, within: attributed)
            else {
                return
            }

            let linkRange = lower..<upper
            attributed[linkRange].link = url
            if let linkColor {
                attributed[linkRange].foregroundColor = linkColor
            }
            if underlineLinks {
                attributed[linkRange].underlineStyle = .single
            }
        }

        attributed.applyHighlights(
            query: highlightQuery,
            highlightColor: highlightColor
        )

        return attributed
    }

    // MARK: - Chat formatting

    private static let fencedCodePattern = try? NSRegularExpression(
        pattern: "```(?:[A-Za-z0-9+#.-]*[ \\t]*\\n)?(.*?)```",
        options: [.dotMatchesLineSeparators]
    )

    private final class ChatFormattingBox { let value: AttributedString; init(_ value: AttributedString) { self.value = value } }
    private static let chatFormattingCache: NSCache<NSString, ChatFormattingBox> = {
        let cache = NSCache<NSString, ChatFormattingBox>()
        cache.countLimit = 2000
        return cache
    }()

    /// A chat or private message with its light formatting: bold, italic, strikethrough,
    /// `inline code` and fenced code blocks, plus the links found in the text.
    ///
    /// Deliberately not interpreted: Markdown links and images (a link whose text hides its real
    /// address is how people are tricked in a chat: the address stays visible and is linked as
    /// typed) and inline HTML. Headings and lists are left as written.
    func attributedForChat(linkColor: Color? = nil, underlineLinks: Bool = true) -> AttributedString {
        // Most messages have no formatting at all.
        guard contains(where: { $0 == "*" || $0 == "_" || $0 == "`" || $0 == "~" }) else {
            return attributedWithDetectedLinks(linkColor: linkColor, underlineLinks: underlineLinks)
        }
        let source = withBlankLinesHoldingASpace()
        guard source == self else {
            return source.attributedForChat(linkColor: linkColor, underlineLinks: underlineLinks)
        }
        let key = "\(underlineLinks ? 1 : 0)|\(String(describing: linkColor))|\(self)" as NSString
        if let cached = Self.chatFormattingCache.object(forKey: key) { return cached.value }

        var result = AttributedString()
        let whole = NSRange(startIndex..<endIndex, in: self)
        var cursor = startIndex
        let blocks = Self.fencedCodePattern?.matches(in: self, options: [], range: whole) ?? []
        for block in blocks {
            guard let range = Range(block.range, in: self), let inner = Range(block.range(at: 1), in: self) else { continue }
            result += String(self[cursor..<range.lowerBound]).attributedInlineForChat(linkColor: linkColor, underlineLinks: underlineLinks)
            var code = AttributedString(String(self[inner]).trimmingCharacters(in: .newlines))
            code.font = .system(.callout, design: .monospaced)
            code.backgroundColor = Self.chatCodeBackground
            result += code
            cursor = range.upperBound
        }
        result += String(self[cursor...]).attributedInlineForChat(linkColor: linkColor, underlineLinks: underlineLinks)

        Self.chatFormattingCache.setObject(ChatFormattingBox(result), forKey: key)
        return result
    }

    static let chatCodeBackground = Color.black.opacity(0.14)

    /// A message cut at its fenced code blocks, in order. One `.text` piece when it has none.
    enum ChatPiece: Equatable { case text(String), code(String) }

    func chatPieces() -> [ChatPiece] {
        guard contains("```") else { return [.text(self)] }
        var pieces: [ChatPiece] = []
        var cursor = startIndex
        let whole = NSRange(startIndex..<endIndex, in: self)
        for block in Self.fencedCodePattern?.matches(in: self, options: [], range: whole) ?? [] {
            guard let range = Range(block.range, in: self), let inner = Range(block.range(at: 1), in: self) else { continue }
            let before = String(self[cursor..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !before.isEmpty { pieces.append(.text(before)) }
            pieces.append(.code(String(self[inner]).trimmingCharacters(in: .newlines)))
            cursor = range.upperBound
        }
        let rest = String(self[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { pieces.append(.text(rest)) }
        return pieces.isEmpty ? [.text(self)] : pieces
    }

    private func attributedInlineForChat(linkColor: Color?, underlineLinks: Bool) -> AttributedString {
        guard !isEmpty else { return AttributedString() }
        // Keep "[text](address)", "![…](…)" and "<tag>" as typed.
        // Not inside `code`, where a backslash would show.
        let neutral = components(separatedBy: "`").enumerated().map { index, part in
            index % 2 == 1 ? part : part.replacingOccurrences(of: "](", with: "]\\(").replacingOccurrences(of: "<", with: "\\<")
        }.joined(separator: "`")
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var attributed = try? AttributedString(markdown: neutral, options: options) else {
            return attributedWithDetectedLinks(linkColor: linkColor, underlineLinks: underlineLinks)
        }

        for run in attributed.runs {
            // Nothing in a message may carry a link the reader cannot see.
            if run.link != nil { attributed[run.range].link = nil }
            if run.inlinePresentationIntent?.contains(.code) == true {
                attributed[run.range].font = .system(.callout, design: .monospaced)
                attributed[run.range].backgroundColor = Self.chatCodeBackground
            }
        }

        let rendered = String(attributed.characters)
        let range = NSRange(rendered.startIndex..<rendered.endIndex, in: rendered)
        Self.sharedLinkDetector?.matches(in: rendered, options: [], range: range).forEach { match in
            guard let url = match.url, let found = Range(match.range, in: rendered),
                  let lower = AttributedString.Index(found.lowerBound, within: attributed),
                  let upper = AttributedString.Index(found.upperBound, within: attributed) else { return }
            attributed[lower..<upper].link = url
            if let linkColor { attributed[lower..<upper].foregroundColor = linkColor }
            if underlineLinks { attributed[lower..<upper].underlineStyle = .single }
        }
        return attributed
    }

    func detectedURLs() -> [URL] {
        var urls: [URL] = []
        var seen: Set<String> = []

        let detector = Self.sharedLinkDetector
        let fullRange = NSRange(self.startIndex..<self.endIndex, in: self)
        detector?.matches(in: self, options: [], range: fullRange).forEach { match in
            guard let url = match.url else { return }
            let key = url.absoluteString.lowercased()
            guard !seen.contains(key) else { return }
            seen.insert(key)
            urls.append(url)
        }

        if let markdownURLPattern = Self.markdownURLPattern {
            markdownURLPattern.matches(in: self, options: [], range: fullRange).forEach { match in
                guard match.numberOfRanges > 1 else { return }
                guard let range = Range(match.range(at: 1), in: self) else { return }
                let raw = String(self[range])
                guard let url = URL(string: raw) else { return }
                let key = url.absoluteString.lowercased()
                guard !seen.contains(key) else { return }
                seen.insert(key)
                urls.append(url)
            }
        }

        return urls
    }

    func detectedHTTPImageURLs() -> [URL] {
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "heif", "tif", "tiff"]

        return detectedURLs().filter { url in
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return false
            }
            return imageExtensions.contains(url.pathExtension.lowercased())
        }
    }
}

private extension AttributedString {
    mutating func applyHighlights(query: String?, highlightColor: Color) {
        let tokens = Self.searchHighlightTokens(from: query)
        guard !tokens.isEmpty else { return }

        let renderedString = String(characters)
        for token in tokens {
            var searchStart = renderedString.startIndex

            while searchStart < renderedString.endIndex,
                  let range = renderedString.range(
                    of: token,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchStart..<renderedString.endIndex
                  ) {
                guard let lower = AttributedString.Index(range.lowerBound, within: self),
                      let upper = AttributedString.Index(range.upperBound, within: self) else {
                    searchStart = range.upperBound
                    continue
                }

                self[lower..<upper].backgroundColor = highlightColor
                searchStart = range.upperBound
            }
        }
    }

    private static func searchHighlightTokens(from query: String?) -> [String] {
        guard let query else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var seen: Set<String> = []
        let candidates = ([trimmed] + trimmed.split(whereSeparator: \.isWhitespace).map(String.init))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }

        let unique = candidates.filter { token in
            let key = token.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return seen.insert(key).inserted
        }

        return unique.sorted { lhs, rhs in
            if lhs.count != rhs.count {
                return lhs.count > rhs.count
            }
            return lhs < rhs
        }
    }
}

/// The text of a chat or private message. A fenced code block gets a frame of its own, as wide
/// as the message, instead of a background that follows the length of each line.
struct ChatFormattedText: View {
    let text: String
    var linkColor: Color?
    /// Set off where the text names the user.
    var mentionedNick: String?
    var hasOwnColors = false

    var body: some View {
        let pieces = text.chatPieces()
        if pieces.count == 1, case .text = pieces[0] {
            Text(text.attributedForChat(linkColor: linkColor).markingMentions(of: mentionedNick, inOwnColors: hasOwnColors))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .text(let part):
                        Text(part.attributedForChat(linkColor: linkColor).markingMentions(of: mentionedNick, inOwnColors: hasOwnColors))
                    case .code(let code):
                        Text(code)
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(String.chatCodeBackground))
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
