//
//  ThreadSortMenuView.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 09/04/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI

struct ThreadSortMenuView: View {
    @Binding var criterion: ThreadSortCriterion
    @Binding var ascending: Bool
    /// In the window toolbar the system gives the button its size and its margins.
    var inToolbar = false

    var body: some View {
        Menu {
            ForEach(ThreadSortCriterion.allCases) { value in
                Toggle(
                    value.label,
                    isOn: Binding(
                        get: { criterion == value },
                        set: { isSelected in
                            if isSelected {
                                criterion = value
                            }
                        }
                    )
                )
            }
            Divider()
            Toggle(
                "Ascending",
                isOn: Binding(
                    get: { ascending },
                    set: { isSelected in
                        if isSelected {
                            ascending = true
                        }
                    }
                )
            )
            Toggle(
                "Descending",
                isOn: Binding(
                    get: { !ascending },
                    set: { isSelected in
                        if isSelected {
                            ascending = false
                        }
                    }
                )
            )
        } label: {
            Label("Sort threads", systemImage: "line.3.horizontal.decrease.circle")
        }
        .help("Sort threads")
        .modifier(CompactMenuStyle(isCompact: !inToolbar))
    }
}

private struct CompactMenuStyle: ViewModifier {
    let isCompact: Bool

    func body(content: Content) -> some View {
        if isCompact {
            content
                .labelStyle(.iconOnly)
                .frame(maxWidth: 30)
                .menuStyle(.borderlessButton)
        } else {
            content
        }
    }
}
