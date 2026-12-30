//
//  TransfersView.swift
//  Wired 3
//
//  Created by Rafaël Warnault on 14/01/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import SwiftUI
import Foundation
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

struct TransferProgressSummaryView: View {
    let snapshot: TransferDisplaySnapshot

    var body: some View {
        VStack(spacing: 6) {
            ProgressView(value: snapshot.progressFraction, total: 1)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(snapshot.statusText)
                    .font(.caption)
                    .foregroundColor(snapshot.isErrorStatus ? .red : .secondary)
                    .lineLimit(2)

                Spacer()
            }
        }
    }
}

struct TransfersView: View {
    @Environment(ConnectionController.self) private var connectionController
    @EnvironmentObject private var transfers: TransferManager
    @State private var selection: Set<UUID> = []
    @State private var showRemoveConfirmation: Bool = false
    @State private var pendingRemovalTransferIDs: [UUID] = []

    var body: some View {
        VStack(spacing: 0) {
            transferList
                .onChange(of: transfers.transfers.map(\.id)) { _, currentIDs in
                    let validIDs = Set(currentIDs)
                    selection = selection.intersection(validIDs)
                }
#if os(macOS)
                .alternatingRowBackgrounds()
#endif
                .alert(
                    "Remove transfer?",
                    isPresented: $showRemoveConfirmation,
                    presenting: pendingRemovalTransferIDs.count
                ) { count in
                    Button("Cancel", role: .cancel) {
                        pendingRemovalTransferIDs = []
                    }
                    Button(count > 1 ? "Remove Transfers" : "Remove Transfer", role: .destructive) {
                        confirmRemove()
                    }
                } message: { count in
                    Text(count > 1
                         ? "Are you sure you want to remove these \(count) transfers?"
                         : "Are you sure you want to remove this transfer?")
                }

            Divider()

            HStack {
                Button {
                    transfers.clear()
                    selection = selection.intersection(Set(transfers.transfers.map(\.id)))
                } label: {
                    Image(systemName: "xmark")
                }
                .help("Clear finished transfers")

                Divider()
                    .frame(height: 16)

                Button {
                    applyToSelection { transfers.start($0) }
                } label: {
                    Image(systemName: "play")
                }
                .disabled(!canStartSelection)
                .help("Play transfer")

                Button {
                    applyToSelection { transfers.pause($0) }
                } label: {
                    Image(systemName: "pause")
                }
                .disabled(!canPauseSelection)
                .help("Pause transfer")

                Button {
                    applyToSelection { transfers.stop($0) }
                } label: {
                    Image(systemName: "stop")
                }
                .disabled(!canStopSelection)
                .help("Stop transfer")

                Button {
                    requestRemove(selectedTransfers)
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(selection.isEmpty)
                .help("Remove transfer")

                Divider()
                    .frame(height: 16)

                Button {
                    showDownloadsInFinder(selectedTransfers)
                } label: {
                    Image(systemName: "folder")
                }
                .disabled(!canShowFinderSelection)
                .help("Show in Finder")

                Button {
                    showRemoteLocation(selectedTransfers)
                } label: {
                    Image(systemName: "network")
                }
                .disabled(!canShowRemoteSelection)
                .help("Show Remote Location")

                Spacer()
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private var transferList: some View {
        #if os(macOS)
        List(selection: $selection) {
            transferRows
        }
        #else
        List {
            transferRows
        }
        #endif
    }

    private var transferRows: some View {
        ForEach(transfers.transfers) { transfer in
            let snapshot = transfer.displaySnapshot
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: transfer.type == .download ? "arrow.down.square.fill" : "arrow.up.square.fill")
                        .foregroundStyle(transfer.type == .download ? .blue : .red)

                    TransferItemIconView(transfer: transfer, size: 16)

                    Text(transfer.name)

                    Spacer()

//                            if transfer.hasError {
//                                Button {
//                                    errorAlertTitle = "Transfer Error"
//                                    errorAlertMessage = transfer.error
//                                    showErrorAlert = true
//                                } label: {
//                                    Image(systemName: "exclamationmark.triangle.fill")
//                                        .foregroundStyle(.yellow)
//                                }
//                                .buttonStyle(.plain)
//                                .help(transfer.error)
//                            }

                    Text(sourceName(for: transfer))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                TransferProgressSummaryView(snapshot: snapshot)

//                        if transfer.hasError {
//                            HStack {
//                                Text(transfer.error)
//                                    .font(.caption2)
//                                    .foregroundColor(.red)
//                                    .lineLimit(2)
//                                Spacer()
//                            }
//                        }
            }
            .contextMenu {
                let targets = actionTargets(for: transfer)

                Button { start(targets) } label: {
                    Label {
                        Text("Start")
                    } icon: {
                        Image(systemName: "play.fill")
                    }
                }
                .disabled(!canStart(targets))

                Button { pause(targets) } label: {
                    Label {
                        Text("Pause")
                    } icon: {
                        Image(systemName: "pause.fill")
                    }
                }
                .disabled(!canPause(targets))

                Button { stop(targets) } label: {
                    Label {
                        Text("Stop")
                    } icon: {
                        Image(systemName: "stop.fill")
                    }
                }
                .disabled(!canStop(targets))

                Button { requestRemove(targets) } label: {
                    Label {
                        Text("Remove")
                    } icon: {
                        Image(systemName: "trash.fill")
                    }
                }
                .disabled(targets.isEmpty)

                Divider()

                Button { showDownloadsInFinder(targets) } label: {
                    Label {
                        Text("Show in Finder")
                    } icon: {
                        Image(systemName: "finder")
                    }
                }
                .disabled(!canShowFinder(targets))

                Button { showRemoteLocation(targets) } label: {
                    Label {
                        Text("Show Remote Location")
                    } icon: {
                        Image(systemName: "network")
                    }
                }
                .disabled(!canShowRemote(targets))
            }
        }
    }

    private var selectedTransfers: [Transfer] {
        transfers.transfers.filter { selection.contains($0.id) }
    }

    private var canStartSelection: Bool {
        selectedTransfers.contains {
            $0.state == .locallyQueued || $0.state == .paused || $0.state == .stopped || $0.state == .disconnected
        }
    }

    private var canPauseSelection: Bool {
        canPause(selectedTransfers)
    }

    private var canStopSelection: Bool {
        canStop(selectedTransfers)
    }

    private var canShowFinderSelection: Bool {
        canShowFinder(selectedTransfers)
    }

    private var canShowRemoteSelection: Bool {
        canShowRemote(selectedTransfers)
    }

    private func applyToSelection(_ action: (Transfer) -> Void) {
        for transfer in selectedTransfers {
            action(transfer)
        }
    }

    private func actionTargets(for clickedTransfer: Transfer) -> [Transfer] {
        if selection.contains(clickedTransfer.id) {
            return selectedTransfers
        }
        return [clickedTransfer]
    }

    private func canPause(_ items: [Transfer]) -> Bool {
        items.contains { $0.isWorking() || $0.state == .locallyQueued }
    }

    private func canStop(_ items: [Transfer]) -> Bool {
        items.contains { $0.isWorking() || $0.state == .locallyQueued }
    }

    private func canStart(_ items: [Transfer]) -> Bool {
        items.contains {
            $0.state == .locallyQueued || $0.state == .paused || $0.state == .stopped || $0.state == .disconnected
        }
    }

    private func canShowFinder(_ items: [Transfer]) -> Bool {
        items.contains { $0.localPath?.isEmpty == false }
    }

    private func canShowRemote(_ items: [Transfer]) -> Bool {
        items.contains { ($0.remotePath?.isEmpty == false) && $0.connectionID != nil }
    }

    private func sourceName(for transfer: Transfer) -> String {
        guard let origin = transfer.origin else { return serverName(for: transfer) }
        return String(format: String(localized: "%1$@, via %2$@"), origin, serverName(for: transfer))
    }

    private func serverName(for transfer: Transfer) -> String {
        if let connectionID = transfer.connectionID,
           let runtime = connectionController.runtime(for: connectionID),
           let serverInfo = runtime.serverInfo {
            let trimmedServerName = serverInfo.serverName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedServerName.isEmpty {
                return trimmedServerName
            }
        }

        if let uri = transfer.uri,
           let host = URLComponents(string: uri)?.host,
           !host.isEmpty {
            return host
        }

        return "Unknown Server"
    }

    private func start(_ items: [Transfer]) {
        for transfer in items { transfers.start(transfer) }
    }

    private func pause(_ items: [Transfer]) {
        for transfer in items { transfers.pause(transfer) }
    }

    private func stop(_ items: [Transfer]) {
        for transfer in items { transfers.stop(transfer) }
    }

    private func remove(_ items: [Transfer]) {
        for transfer in items { transfers.remove(transfer) }
        selection = selection.intersection(Set(transfers.transfers.map(\.id)))
    }

    private func requestRemove(_ items: [Transfer]) {
        let ids = items.map(\.id)
        guard !ids.isEmpty else { return }
        pendingRemovalTransferIDs = ids
        showRemoveConfirmation = true
    }

    private func confirmRemove() {
        let idSet = Set(pendingRemovalTransferIDs)
        let items = transfers.transfers.filter { idSet.contains($0.id) }
        remove(items)
        pendingRemovalTransferIDs = []
    }

    private func showDownloadsInFinder(_ items: [Transfer]) {
        #if os(macOS)
        let urls = items.compactMap { transfer -> URL? in
            guard let localPath = transfer.localPath, !localPath.isEmpty else {
                return nil
            }
            return URL(fileURLWithPath: localPath)
        }
        guard !urls.isEmpty else { return }

        let existingURLs = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existingURLs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(existingURLs)
            return
        }

        let folders = Set(urls.map { $0.deletingLastPathComponent() })
        for folder in folders {
            NSWorkspace.shared.open(folder)
        }
        #endif
    }

    private func showRemoteLocation(_ items: [Transfer]) {
        for transfer in items {
            // Uploads and downloads alike: both have a place on the server.
            guard let connectionID = transfer.connectionID,
                  let remotePath = transfer.remotePath,
                  !remotePath.isEmpty else { continue }

            if let runtime = connectionController.runtime(for: connectionID) {
                runtime.selectedTab = .files
                // The window in front shows that server.
                connectionController.requestedSelectionOpensWindow = false
                connectionController.requestedSelectionID = connectionID
#if os(macOS)
                // Asked from the Transfers window: the files are in a main window, bring it forward.
                connectionController.bringFrontMainWindowForward()
#endif
            }

            // Leave the window the time to show the files of that server: only they listen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NotificationCenter.default.post(
                    name: .revealRemoteTransferPath,
                    object: RemoteTransferPathRequest(connectionID: connectionID, path: remotePath)
                )
            }
        }
    }
}

private struct TransferItemIconView: View {
    let transfer: Transfer
    let size: CGFloat

    var body: some View {
        #if os(macOS)
        Image(nsImage: iconImage())
            .resizable()
            .frame(width: size, height: size)
        #else
        Image(systemName: transfer.isFolder ? "folder" : "document")
            .font(.system(size: size * 0.7))
        #endif
    }

    #if os(macOS)
    private func iconImage() -> NSImage {
        let icon = NSWorkspace.shared.icon(for: fileContentType())
        icon.size = NSSize(width: size, height: size)
        return icon
    }

    private func fileContentType() -> UTType {
        if transfer.isFolder {
            return .folder
        }

        let name = (transfer.name as NSString)
        let ext = name.pathExtension
        if ext.isEmpty {
            return .data
        }
        return UTType(filenameExtension: ext) ?? .data
    }
    #endif
}


#if os(macOS)
// MARK: - Transfers in the rail

/// The state of all transfers at a glance: how many are going, and how far along they are.
struct TransfersRailButton: View {
    let activeCount: Int
    /// Progress of the active transfers together, nil when their size is not known yet.
    let fraction: Double?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.primary.opacity(isOn ? 0.14 : 0.0001))

                if activeCount > 0 {
                    Circle()
                        .stroke(Color.primary.opacity(0.14), lineWidth: 2.5)
                        .padding(4)
                    Circle()
                        .trim(from: 0, to: max(0.03, fraction ?? 0.03))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(4)
                        .animation(.linear(duration: 0.4), value: fraction)
                }

                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: activeCount > 0 ? 12 : 16, weight: .medium))
                    .symbolEffect(.bounce, value: activeCount)
            }
            .frame(width: 40, height: 40)
            .overlay(alignment: .topTrailing) {
                if activeCount > 0 {
                    Text(activeCount > 99 ? "99" : "\(activeCount)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.accentColor))
                        .offset(x: 4, y: -3)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Transfers")
        .accessibilityLabel(Text("Transfers"))
        .accessibilityValue(activeCount > 0 ? Text("\(activeCount)") : Text(""))
    }
}

extension TransferManager {
    /// Transfers that are neither finished nor stopped.
    var activeTransfers: [Transfer] { transfers.filter { !$0.isStopped() } }

    /// How far along the active transfers are together.
    var activeFraction: Double? {
        var done: UInt64 = 0, total: UInt64 = 0
        for transfer in activeTransfers {
            let snapshot = transfer.displaySnapshot
            done += min(snapshot.transferredBytes, snapshot.totalBytes)
            total += snapshot.totalBytes
        }
        return total > 0 ? Double(done) / Double(total) : nil
    }
}

/// The transfers in short, from the rail: where each one is, and the few things one does
/// most often. The full table is one click away, in its own window.
struct TransfersPopoverView: View {
    @Environment(ConnectionController.self) private var connectionController
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var transfers: TransferManager
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Transfers")
                    .font(.headline)
                Spacer()
                Button {
                    openWindow(id: "transfers")
                    close()
                } label: {
                    Label("Open in Window", systemImage: "macwindow")
                        .labelStyle(.titleAndIcon)
                        .font(.callout)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if transfers.transfers.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("No Transfers")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(transfers.transfers) { transfer in
                            TransfersPopoverRow(transfer: transfer, serverName: serverName(for: transfer))
                            Divider().padding(.leading, 44)
                        }
                    }
                }
                .frame(maxHeight: 340)

                Divider()

                HStack {
                    Button("Clear Finished") {
                        transfers.clear()
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                    .disabled(!transfers.transfers.contains { $0.state == .finished })

                    Spacer()

                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .frame(width: 380)
    }

    private var summary: String {
        let active = transfers.activeTransfers
        guard !active.isEmpty else { return "" }
        let speed = active.reduce(0.0) { $0 + $1.displaySnapshot.speedBytesPerSecond }
        guard speed > 0 else { return "" }
        return TransferDisplaySnapshot.formatBytes(UInt64(speed.rounded())) + " / s"
    }

    private func serverName(for transfer: Transfer) -> String {
        if let connectionID = transfer.connectionID,
           let name = connectionController.runtime(for: connectionID)?.serverInfo?.serverName
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let uri = transfer.uri, let host = URLComponents(string: uri)?.host, !host.isEmpty {
            return host
        }
        return ""
    }
}

private struct TransfersPopoverRow: View {
    @EnvironmentObject private var transfers: TransferManager
    let transfer: Transfer
    let serverName: String
    @State private var isHovered = false

    private var canPause: Bool { transfer.isWorking() || transfer.state == .locallyQueued }
    private var canStart: Bool {
        [.locallyQueued, .paused, .stopped, .disconnected].contains(transfer.state)
    }
    private var localURL: URL? {
        guard let path = transfer.localPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    var body: some View {
        let snapshot = transfer.displaySnapshot

        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                TransferItemIconView(transfer: transfer, size: 28)
                Image(systemName: transfer.type == .download ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 12))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, transfer.type == .download ? Color.blue : Color.orange)
                    .offset(x: 3, y: 3)
            }
            .frame(width: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(transfer.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !serverName.isEmpty {
                        Text(serverName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if transfer.state != .finished {
                    ProgressView(value: snapshot.progressFraction, total: 1)
                        .controlSize(.small)
                }

                Text(snapshot.statusText)
                    .font(.caption)
                    .foregroundStyle(snapshot.isErrorStatus ? Color.red : Color.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 2) {
                if canPause {
                    rowButton("pause.fill", help: "Pause") { transfers.pause(transfer) }
                } else if canStart {
                    rowButton("play.fill", help: "Start") { transfers.start(transfer) }
                }
                if canPause {
                    rowButton("stop.fill", help: "Stop") { transfers.stop(transfer) }
                }
                if let localURL {
                    rowButton("magnifyingglass", help: "Show in Finder") { reveal(localURL) }
                }
            }
            .opacity(isHovered ? 1 : 0.35)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Start") { transfers.start(transfer) }.disabled(!canStart)
            Button("Pause") { transfers.pause(transfer) }.disabled(!canPause)
            Button("Stop") { transfers.stop(transfer) }.disabled(!canPause)
            Divider()
            Button("Show in Finder") { if let localURL { reveal(localURL) } }.disabled(localURL == nil)
        }
    }

    private func rowButton(_ systemImage: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func reveal(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}
#endif
