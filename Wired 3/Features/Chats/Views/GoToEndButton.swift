//
//  GoToEndButton.swift
//  Wired 3
//
//  Brings a list of messages back to its end, once the user has scrolled up.
//

#if os(macOS)
import SwiftUI

struct GoToEndButton: View {
    let end: ListEnd
    @Binding var unseenCount: Int

    var body: some View {
        ZStack {
            if end.isFar {
                Button {
                    unseenCount = 0
                    end.follow()
                } label: {
                    HStack(spacing: 5) {
                        if unseenCount > 0 {
                            Text(unseenCount, format: .number)
                                .font(.callout.weight(.semibold))
                                .monospacedDigit()
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(unseenCount > 0 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                    .padding(.horizontal, unseenCount > 0 ? 12 : 0)
                    .frame(minWidth: 34, minHeight: 34)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .floatingSurface(in: Capsule())
                .help("Go to the latest message")
                .accessibilityLabel("Go to the latest message")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .onChange(of: end.isFar) { _, isFar in
            if !isFar { unseenCount = 0 }
        }
    }
}

extension View {
    /// Glass where the system has it; elsewhere a material with a fine edge.
    @ViewBuilder
    func floatingSurface(in shape: some InsettableShape) -> some View {
        let edge = shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        if #available(macOS 26.0, *) {
            // The glass lies behind, alone: applied to the content, it turns it light or dark after
            // what passes under it, and what one writes becomes hard to read.
            self.background {
                ZStack {
                    Color.clear.glassEffect(.regular, in: shape)
                    shape.fill(Color(nsColor: .textBackgroundColor).opacity(0.7))
                    edge
                }
            }
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay(edge.allowsHitTesting(false))
                .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
        }
    }
}
#endif
