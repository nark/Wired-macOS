//
//  UserListRowView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 28/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI
import Foundation

/// Beside somebody the user hides. A nickname alone tells who that is: somebody else may take it.
struct HiddenMark: View {
    var body: some View {
        Image(systemName: "eye.slash")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Hidden")
            .help("Wired hides this nickname on this server. Nobody is told.")
    }
}

struct UserListRowView: View {
    var user: User
    var isHidden = false

    private var hasStatus: Bool {
        guard let status = user.status?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !status.isEmpty
    }

    private var nickColor: Color {
        switch user.color {
        // "Black" is the protocol's default colour: the text colour of the theme, readable in dark mode.
        case 0: return .primary
        case 1: return .red
        case 2: return .orange
        case 3: return .green
        case 4: return .blue
        case 5: return .purple
        default: return .primary
        }
    }

    var body: some View {
        HStack {
            Image(data: user.icon)?.resizable().frame(width: 32, height: 32)
                .opacity(isHidden ? 0.5 : 1)

            VStack(alignment: .leading) {
                if let origin = user.origin {
                    Text(user.nick).foregroundStyle(nickColor) + Text(verbatim: " · \(origin)").foregroundStyle(.secondary)
                } else {
                    Text(user.nick)
                        .foregroundStyle(nickColor)
                }

                if hasStatus {
                    Text(user.status ?? "")
                        .foregroundStyle(.gray)
                        .font(.caption2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(isHidden ? 0.5 : 1)

            if isHidden { HiddenMark() }
        }
        .contentShape(Rectangle())
        .opacity(user.idle || isHidden ? 0.6 : 1.0)
        .listRowSeparator(.hidden)
#if os(macOS)
        .modifier(InvitedByDragging(user: user))
#endif
    }

}

#if os(macOS)
/// To a private chat. Somebody of a linked server cannot come there.
private struct InvitedByDragging: ViewModifier {
    let user: User

    func body(content: Content) -> some View {
        if user.origin == nil {
            content.draggable(UserDragPayload(userID: user.id, nick: user.nick))
        } else {
            content
        }
    }
}
#endif

struct UserInfosView: View {
    @Environment(ConnectionRuntime.self) private var runtime

    var user: User

    /// All that is known here of somebody of a linked server.
    private func linkedInfos(from origin: String) -> some View {
        Form {
            LabeledContent("Nick", value: user.nick)
            if let status = user.status, !status.isEmpty { LabeledContent("Status", value: status) }
            Text(String(format: String(localized: "User of %@"), origin)).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(minWidth: 260)
    }

    @ViewBuilder
    var body: some View {
        if let origin = user.origin { linkedInfos(from: origin) } else { infos }
    }

    private var infos: some View {
        Form {
            Section {
                LabeledContent {
                    Text(user.nick)
                } label: {
                    Text("Nick")
                }

                LabeledContent {
                    Text(user.status ?? "")
                } label: {
                    Text("Status")
                }
            }

            Section {
                LabeledContent {
                    Text("\(user.appVersion) (\(user.appBuild))")
                } label: {
                    Text("App version")
                }

                if let spec = runtime.connection?.spec {
                    if let p7Version = spec.builtinProtocolVersion {
                        LabeledContent {
                            Text(p7Version).foregroundStyle(.secondary)
                        } label: {
                            Text("P7 Protocol")
                        }
                    }
                    if let wiredName = spec.protocolName, let wiredVersion = spec.protocolVersion {
                        LabeledContent {
                            wiredProtocolLabel(
                                specName: wiredName,
                                localVersion: wiredVersion,
                                info: runtime.protocolVersionInfo
                            )
                        } label: {
                            Text("Wired Protocol")
                        }
                    }
                }

                LabeledContent {
                    Text(user.osName)
                } label: {
                    Text("OS Name")
                }

                LabeledContent {
                    Text(user.osVersion)
                } label: {
                    Text("OS Version")
                }

                LabeledContent {
                    Text(user.arch)
                } label: {
                    Text("Arch")
                }
            }

            Section {
                LabeledContent {
                    Text(user.login)
                } label: {
                    Text("Login")
                }

                LabeledContent {
                    Text(user.ipAddress)
                } label: {
                    Text("IP Address")
                }

                LabeledContent {
                    Text(user.host)
                } label: {
                    Text("Hostname")
                }

                LabeledContent {
                    Text("\(user.cipherName)")
                } label: {
                    Text("Cipher")
                }
            }

            Section {
                LabeledContent {
                    if let loginTime = user.loginTime {
                        Text(loginTime, style: .timer)
                    }
                } label: {
                    Text("Login Time")
                }

                LabeledContent {
                    if let idleTime = user.idleTime {
                        Text(idleTime, style: .timer)
                    }
                } label: {
                    Text("Idle Time")
                }
            }

            if let transfer = user.activeTransfer {
                let snapshot = transfer.displaySnapshot
                Section("Transfer") {
                    HStack(spacing: 8) {
                        Image(systemName: transfer.type == .download ? "arrow.down.square.fill" : "arrow.up.square.fill")
                            .foregroundStyle(transfer.type == .download ? .blue : .red)

                        // The server only names the file to those who watch the users.
                        Text(transfer.path.isEmpty ? NSLocalizedString("A file", comment: "") : (transfer.path as NSString).lastPathComponent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    TransferProgressSummaryView(snapshot: snapshot)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: user.id) {
            while !Task.isCancelled && runtime.showInfos && runtime.showInfosUserID == user.id {
                await runtime.refreshUserInfo(user.id)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    @ViewBuilder
    private func wiredProtocolLabel(
        specName: String,
        localVersion: String,
        info: ProtocolVersionInfo?
    ) -> some View {
        if let info, info.hasMismatch {
            HStack(spacing: 6) {
                Text("\(specName) \(info.remoteVersion) (server) · \(info.localVersion) (client)")
                    .foregroundStyle(.secondary)
                Image(systemName: "info.circle")
                    .foregroundStyle(.orange)
                    .imageScale(.small)
                    .help(versionDriftSummary(info: info))
            }
        } else {
            Text("\(specName) \(localVersion)").foregroundStyle(.secondary)
        }
    }

    private func versionDriftSummary(info: ProtocolVersionInfo) -> String {
        if info.hasSpecDrift {
            return String(
                format: String(
                    localized: "Spec drift — messages: %d unknown to server, %d unknown to client; fields: %d / %d."
                ),
                info.messagesUnknownToRemote,
                info.messagesUnknownToLocal,
                info.fieldsUnknownToRemote,
                info.fieldsUnknownToLocal
            )
        } else {
            return String(localized: "No spec drift — newer features are simply gated by the negotiated version.")
        }
    }
}
