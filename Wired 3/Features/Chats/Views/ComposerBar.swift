//
//  ComposerBar.swift
//  Wired 3
//
//  The floating bar one writes in, in chats and private messages.
//

#if os(macOS)
import AppKit
import SwiftUI

struct ComposerBar<Field: View>: View {
    let attachments: [ChatDraftAttachment]
    let onRemoveAttachment: (ChatDraftAttachment) -> Void
    /// Nil where files cannot be sent.
    var onAddFiles: (([URL]) -> Void)?
    /// Said before sending.
    var notice: String?
    /// Its whole height, for the list behind to end above it.
    @Binding var height: CGFloat
    @ViewBuilder let field: Field

    private let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
            }
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { attachment in
                            ChatDraftAttachmentChipView(attachment: attachment) { onRemoveAttachment(attachment) }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .padding(.top, 4)
            }

            HStack(alignment: .bottom, spacing: 2) {
                if let onAddFiles {
                    ComposerButton(title: "Attach Files", systemImage: "plus") { chooseFiles(onAddFiles) }
                }
                field
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(5)
        .floatingSurface(in: shape)
        // In line with the topic, at the top.
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .backgroundEdgeFade(top: 0, bottom: 44)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }

    private func chooseFiles(_ add: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            if response == .OK { add(panel.urls) }
        }
    }
}

/// A round button of the bar.
struct ComposerButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var isProminent = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: isProminent ? 13 : 15, weight: isProminent ? .bold : .medium))
                .foregroundStyle(isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: 28, height: 28)
                .background(isProminent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(isHovered ? 0.08 : 0)), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(Text(title))
    }
}
#endif
