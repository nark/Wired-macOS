//
//  NickCompleter.swift
//  Wired 3
//
//  Completes nicknames in the fields where one writes: a list opens after "@", Tab completes a word.
//

#if os(macOS)
import AppKit
import SwiftUI
import WiredSwift

/// Follows one text view. Every change goes through the text view, so that it can be undone.
@MainActor
@Observable
final class NickCompleter {
    private(set) var completion: Mentions.Completion?
    private(set) var selected = 0
    @ObservationIgnored weak var textView: NSTextView?
    /// Asked for when something is being completed, not at every key.
    @ObservationIgnored var nicks: () -> [String] = { [] }
    /// Where the "@" is of a list closed with Escape: it does not open again for the same word.
    @ObservationIgnored private var dismissedAt: Int?

    var candidates: [String] { completion?.nicks ?? [] }

    /// To be called when the text or the insertion point changes, and on Tab with `isAsked`.
    @discardableResult
    func update(isAsked: Bool = false) -> Bool {
        guard let found = find(isAsked: isAsked) else {
            if completion != nil { completion = nil }
            return false
        }
        if found != completion {
            // The same nickname stays chosen while the list gets shorter.
            let chosen = candidates.indices.contains(selected) ? candidates[selected] : nil
            selected = chosen.flatMap { found.nicks.firstIndex(of: $0) }.flatMap { completion?.nicks.first == chosen ? 0 : $0 } ?? 0
            completion = found
        }
        return true
    }

    private func find(isAsked: Bool) -> Mentions.Completion? {
        // What an input method has not finished is not text yet.
        guard let textView, !textView.hasMarkedText() else { return nil }
        let selection = textView.selectedRange()
        let text = textView.string
        guard selection.length == 0, let cursor = Range(selection, in: text)?.lowerBound else { return nil }
        // Most of what is typed has no "@": nobody is asked for then.
        guard isAsked || text[..<cursor].suffix(64).contains("@") else {
            dismissedAt = nil
            return nil
        }
        guard let found = Mentions.completion(in: text, at: cursor, nicks: nicks(), isAsked: isAsked) else {
            dismissedAt = nil
            return nil
        }
        let start = found.range.lowerBound.utf16Offset(in: text)
        if !isAsked, dismissedAt == start { return nil }
        dismissedAt = nil
        return found
    }

    func dismiss() {
        if let completion, let textView { dismissedAt = completion.range.lowerBound.utf16Offset(in: textView.string) }
        completion = nil
    }

    func move(by step: Int) {
        guard !candidates.isEmpty else { return }
        selected = (selected + step + candidates.count) % candidates.count
        announce()
    }

    func choose(_ index: Int? = nil) {
        guard let completion, let textView, completion.nicks.indices.contains(index ?? selected) else { return }
        let text = textView.string
        // The text it was made for: a click may come a moment later.
        guard completion.range.upperBound <= text.endIndex, find(isAsked: true)?.range == completion.range else {
            self.completion = nil
            return
        }
        let (result, cursor) = completion.applying(completion.nicks[index ?? selected], to: text)
        let old = NSRange(completion.range, in: text)
        let added = (result as NSString).length - (text as NSString).length
        let new = (result as NSString).substring(with: NSRange(location: old.location, length: old.length + added))
        self.completion = nil
        // Undone apart from what was typed before.
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: old, replacementString: new) else { return }
        textView.textStorage?.replaceCharacters(in: old, with: new)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: cursor.utf16Offset(in: result), length: 0))
        textView.undoManager?.setActionName(String(localized: "Complete Nickname"))
        self.completion = nil
    }

    /// True when the key was for the list.
    func handles(_ command: Selector) -> Bool {
        if textView?.hasMarkedText() == true { return false }
        guard completion != nil else {
            guard command == #selector(NSResponder.insertTab(_:)), update(isAsked: true) else { return false }
            if candidates.count == 1 { choose() } else { announce() }
            return true
        }
        switch command {
        case #selector(NSResponder.moveUp(_:)): move(by: -1)
        case #selector(NSResponder.moveDown(_:)): move(by: 1)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)): choose()
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSStandardKeyBindingResponding.complete(_:)): dismiss()
        default: return false
        }
        return true
    }

    /// The list is not where the keyboard is: VoiceOver is told of the choice.
    private func announce() {
        guard let window = textView?.window, candidates.indices.contains(selected) else { return }
        let text = String(format: String(localized: "%@, %lld of %lld"), candidates[selected], selected + 1, candidates.count)
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// The nicknames, above the field.
struct NickSuggestionsView: View {
    let completer: NickCompleter
    private let rowHeight: CGFloat = 26

    var body: some View {
        let nicks = completer.candidates
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(nicks.enumerated()), id: \.element) { index, nick in
                        Row(nick: nick, isSelected: index == completer.selected) { completer.choose(index) }
                            .frame(height: rowHeight)
                            .id(index)
                    }
                }
            }
            .onChange(of: completer.selected) { _, index in proxy.scrollTo(index) }
        }
        .frame(height: min(CGFloat(nicks.count), 6.5) * rowHeight)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 12, y: -4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("People")
    }

    private struct Row: View {
        let nick: String
        let isSelected: Bool
        let action: () -> Void
        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                Text(verbatim: nick)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(isSelected || isHovered ? Color.accentColor.opacity(isSelected ? 0.18 : 0.10) : .clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The keyboard stays in the text.
            .focusable(false)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}
#endif
