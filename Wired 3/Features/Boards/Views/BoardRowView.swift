//
//  BoardRowView.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 09/04/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI

struct BoardRowView: View {
    let board: Board

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: board.isLinkedRoot ? "link" : "newspaper")
                .foregroundStyle(board.writable ? .primary : .secondary)
            Text(board.displayName)
            Spacer(minLength: 8)
            MentionBadge(count: board.unreadMentionsCount)
            UnreadCountBadge(count: board.unreadPostsCount)
        }
        // The server it comes from cannot be reached.
        .opacity(board.isAvailable ? 1 : 0.45)
    }
}
