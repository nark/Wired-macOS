//
//  ServerInfoView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 07/01/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI

struct ServerInfoView: View {
    @Environment(ConnectionRuntime.self) private var runtime

    @State private var identityToForget: ServerIdentityTarget?
    /// The store is not observable: bumped when the identity is forgotten, to redraw the badge.
    @State private var identityRevision = 0

    /// The address the identity of this server is recorded under.
    private var identityTarget: ServerIdentityTarget? {
        guard let config = runtime.connectionController.configuration(for: runtime.id) else {
            return nil
        }
        return ServerIdentityTarget(host: config.hostname, port: config.url.port)
    }

    /// Stored TOFU fingerprint for this server, if any.
    private var serverTrustFingerprint: String? {
        _ = identityRevision
        guard let target = identityTarget else { return nil }
        return ServerTrustStore.storedFingerprint(host: target.host, port: target.port)
    }

    var body: some View {
        Group {
            if let serverInfo = runtime.serverInfo {
                ScrollView {
                    VStack(spacing: 0) {
                        // MARK: Header
                        Image(data: serverInfo.serverBanner)

                        VStack(spacing: 4) {
                            Text(serverInfo.serverName)
                                .font(.title2)
                                .fontWeight(.semibold)

                            Text(serverInfo.serverDescription)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 10)

                        // SECURITY (A_009): Server identity badge
                        VStack(spacing: 6) {
                            serverIdentityBadge

                            if serverTrustFingerprint != nil, let target = identityTarget {
                                Button("Forget Identity…") {
                                    identityToForget = target
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }
                        }
                            .padding(.bottom, usesOlderKeyHandling ? 8 : 20)

                        if usesOlderKeyHandling {
                            olderProtocolBadge
                                .padding(.horizontal, 24)
                                .padding(.bottom, 20)
                        }

                        // MARK: Info sections
                        VStack(spacing: 14) {

                            infoSection("Application") {
                                infoRow("Name", value: serverInfo.applicationName)
                                infoRow("Version", value: serverInfo.serverVersion)
                                if let spec = runtime.connection?.spec {
                                    if let p7 = spec.builtinProtocolVersion {
                                        infoRow("P7 Protocol", value: p7)
                                    }
                                    if let name = spec.protocolName,
                                       let ver = spec.protocolVersion {
                                        wiredProtocolRow(specName: name, localVersion: ver)
                                    }
                                }
                            }

                            if let socket = runtime.connection?.socket, socket.encryptionEnabled {
                                infoSection("Security") {
                                    infoRow("Key Exchange", value: socket.usesPostQuantumKeyExchange
                                            ? NSLocalizedString("Post-quantum hybrid (P-521 + ML-KEM-768)", comment: "")
                                            : NSLocalizedString("Elliptic curve (P-521)", comment: ""))
                                    infoRow("Post-Quantum Identity", value: socket.serverPostQuantumFingerprint != nil
                                            ? NSLocalizedString("Verified (ML-DSA-65)", comment: "")
                                            : NSLocalizedString("Not provided", comment: ""))
                                }
                            }

                            infoSection("System") {
                                infoRow("OS", value: serverInfo.osName)
                                infoRow("OS Version", value: serverInfo.osVersion)
                                infoRow("Architecture", value: serverInfo.arch)
                            }

                            infoSection("Files") {
                                infoRow("Count", value: "\(serverInfo.filesCount) files")
                                infoRow("Size", value: ByteCountFormatter().string(fromByteCount: clampedByteCount(serverInfo.filesSize)))
                                infoTimerRow("Uptime", since: serverInfo.startTime)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                    }
                    .frame(maxWidth: 360)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Loading server information…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .task(id: "\(runtime.status)-\(runtime.selectedTab)") {
            await refreshServerInfoIfNeeded()
        }
        .modifier(ForgetIdentityConfirmation(target: $identityToForget) {
            identityRevision += 1
        })
    }

    // MARK: - Section builder

    @ViewBuilder
    private func infoSection(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                rows()
            }
            .padding(.top, 4)
        } label: {
            Text(LocalizedStringKey(title))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
        }
    }

    @ViewBuilder
    private func infoRow(_ label: String, value: String) -> some View {
        GridRow {
            Text(LocalizedStringKey(label))
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .gridColumnAlignment(.leading)
                .frame(minWidth: 110, alignment: .leading)

            Text(value)
                .font(.subheadline)
                .gridColumnAlignment(.leading)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func wiredProtocolRow(specName: String, localVersion: String) -> some View {
        let info = runtime.protocolVersionInfo
        let remoteVersion = info?.remoteVersion ?? localVersion
        let mismatched = info?.hasMismatch ?? false
        let valueText = mismatched
            ? "\(specName) \(remoteVersion) (server) · \(localVersion) (client)"
            : "\(specName) \(localVersion)"

        GridRow {
            Text(LocalizedStringKey("Wired Protocol"))
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .gridColumnAlignment(.leading)
                .frame(minWidth: 110, alignment: .leading)

            HStack(spacing: 6) {
                Text(valueText)
                    .font(.subheadline)
                    .textSelection(.enabled)
                if mismatched {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.orange)
                        .imageScale(.small)
                        .help(versionMismatchTooltip(info: info))
                }
            }
            .gridColumnAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func versionMismatchTooltip(info: ProtocolVersionInfo?) -> String {
        guard let info else { return "" }
        var lines: [String] = [
            String(
                format: String(localized: "Client Wired %@ ↔ Server Wired %@"),
                info.localVersion, info.remoteVersion
            )
        ]
        if info.hasSpecDrift {
            lines.append(
                String(
                    format: String(
                        localized: "Spec drift — messages: %d unknown to server, %d unknown to client; fields: %d / %d."
                    ),
                    info.messagesUnknownToRemote,
                    info.messagesUnknownToLocal,
                    info.fieldsUnknownToRemote,
                    info.fieldsUnknownToLocal
                )
            )
        } else {
            lines.append(String(localized: "No spec drift — newer features are simply gated by the negotiated version."))
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func infoTimerRow(_ label: String, since date: Date) -> some View {
        GridRow {
            Text(LocalizedStringKey(label))
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .gridColumnAlignment(.leading)
                .frame(minWidth: 110, alignment: .leading)

            // A duration in words: the bare timer read like a time of day.
            Text(date, style: .relative)
                .font(.subheadline)
                .gridColumnAlignment(.leading)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Identity badge

    @ViewBuilder
    private var serverIdentityBadge: some View {
        if let fingerprint = serverTrustFingerprint {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .imageScale(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Verified Identity")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.green)
                    Text(fingerprint)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.green.opacity(0.30), lineWidth: 1)
            )
        } else {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.secondary)
                    .imageScale(.small)
                Text("Identity not verified")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Older protocol warning

    /// `true` when the server is too old for the connection to have one key per direction.
    private var usesOlderKeyHandling: Bool {
        guard let socket = runtime.connection?.socket else { return false }
        return socket.encryptionEnabled && !socket.usesDirectionalKeys
    }

    @ViewBuilder
    private var olderProtocolBadge: some View {
        if usesOlderKeyHandling {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .imageScale(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Older Encryption")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                    Text("This server runs an older version: the connection is less well protected. Its administrator should update it.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.orange.opacity(0.30), lineWidth: 1)
            )
        }
    }

    // MARK: - Data loading

    @MainActor
    private func refreshServerInfoIfNeeded() async {
        guard runtime.status == .connected else { return }
        // No test of the runtime's section: a window may show this page while another is in front.
        // The task is cancelled when the page goes away.
        guard runtime.serverInfo == nil else { return }

        if let serverInfo = runtime.connection?.serverInfo {
            runtime.serverInfo = serverInfo
            return
        }

        // Slow or remote servers may expose serverInfo slightly later than first render.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, runtime.status == .connected else { return }
            if runtime.serverInfo != nil { return }
            if let serverInfo = runtime.connection?.serverInfo {
                runtime.serverInfo = serverInfo
                return
            }
        }
    }
}

// MARK: - Forgetting a recorded identity

/// A server whose recorded identity the user asked to forget.
struct ServerIdentityTarget: Identifiable, Equatable {
    let host: String
    let port: Int

    var id: String { ServerTrustStore.address(host: host, port: port) }
    var displayAddress: String { ServerTrustStore.displayAddress(host: host, port: port) }
    var hasStoredIdentity: Bool { ServerTrustStore.hasStoredIdentity(host: host, port: port) }
}

/// Asks before forgetting the recorded identity of a server, then forgets it.
struct ForgetIdentityConfirmation: ViewModifier {
    @Binding var target: ServerIdentityTarget?

    var onForget: () -> Void = {}

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                Text("Forget the identity of \(target?.displayAddress ?? "")?"),
                isPresented: Binding(
                    get: { target != nil },
                    set: { if !$0 { target = nil } }
                ),
                titleVisibility: .visible,
                presenting: target
            ) { target in
                Button("Forget Identity", role: .destructive) {
                    ServerTrustStore.forgetIdentity(host: target.host, port: target.port)
                    onForget()
                }
                Button("Cancel", role: .cancel) { }
            } message: { _ in
                Text("""
                    The recorded identity of this server will be removed. The next connection will record whatever \
                    identity the server presents. Do this only if you know why the identity changed, for example because \
                    the operator reinstalled the server.
                    """)
            }
    }
}
