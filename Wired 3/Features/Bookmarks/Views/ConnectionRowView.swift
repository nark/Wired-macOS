//
//  ConnectionRowView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 19/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI

struct ConnectionRowView: View {
    @Environment(ConnectionController.self) private var connectionController

    var connectionID: UUID
    var name: String

    private var unreadCount: Int {
        connectionController.runtime(for: connectionID)?.totalUnreadNotifications ?? 0
    }

    private var iconColor: Color {
        if let runtime = connectionController.runtime(for: connectionID) {
            if runtime.status == .connecting || runtime.isAutoReconnectScheduled {
                return .orange
            }

            if runtime.status == .connected {
                return .green
            }
        }

        if connectionController.hasConnectionIssue(connectionID) {
            return .red
        }

        return .blue
    }

    var body: some View {
        let _ = connectionController.connectionIssueRevision
        let _ = connectionController.notificationsRevision

        HStack {
            Image(systemName: "network")
                .foregroundStyle(iconColor)

            Text(name)

            Spacer()

            UnreadCountBadge(count: unreadCount)
        }
    }
}

struct UnreadCountBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .unreadBadge(
                    Capsule()
                        .fill(Color.accentColor.opacity(0.35))
                        .stroke(Color.accentColor.opacity(0.75), lineWidth: 0.8)
                )
        }
    }
}

extension View {
    /// A count in a capsule. The capsule spreads above and below its line without taking room for
    /// it, so that a row keeps its height when the count comes and goes.
    func unreadBadge(_ capsule: some View) -> some View {
        font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(capsule)
            .padding(.vertical, -3)
    }
}
