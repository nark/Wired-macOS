//
//  FileColumnsTests.swift
//  Wired 3Tests
//

import AppKit
import Foundation
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
struct FileColumnsTests {
    private func column(_ path: String, _ items: [FileItem], selected: Int? = nil) -> FileColumn {
        FileColumn(path: path, items: items, selection: selected.map { items[$0].id })
    }

    private func paths(_ column: FileColumn) -> Set<String> {
        Set(column.items.filter { $0.id == column.selection }.map(\.path))
    }

    /// Not the folders that lead to it.
    @Test
    func onlyTheLastSelectionIsSelected() {
        let folder = FileItem("A", path: "/A", type: .directory), other = FileItem("Z", path: "/Z", type: .directory)
        let inner = FileItem("B", path: "/A/B", type: .directory)
        let file = FileItem("f.txt", path: "/A/B/f.txt")
        let columns = [column("/", [folder, other], selected: 0), column("/A", [inner], selected: 0), column("/A/B", [file], selected: 0)]
        #expect(FilesColumnsView.selectedItems(in: columns, paths: paths).map(\.path) == ["/A/B/f.txt"])

        // A folder whose content shows, with nothing selected in it.
        let opened = [columns[0], column("/A", [inner])]
        #expect(FilesColumnsView.selectedItems(in: opened, paths: paths).map(\.path) == ["/A"])
        #expect(FilesColumnsView.selectedItems(in: [column("/", [folder])], paths: paths).isEmpty)
    }

    @Test
    func theColumnInUseIsBroughtIntoSight() {
        func offset(_ current: CGFloat, _ active: ClosedRange<CGFloat>, _ end: CGFloat, visible: CGFloat = 800, content: CGFloat = 2_000) -> CGFloat {
            ColumnsNavigator.offset(from: current, visible: visible, content: content, active: active, end: end)
        }
        // All in sight: nothing moves.
        #expect(offset(0, 240...480, 720) == 0)
        // Cut on the right: just enough to see it with what it opens.
        #expect(offset(0, 480...720, 960) == 160)
        // Cut on the left: its edge.
        #expect(offset(400, 240...480, 720) == 240)
        // Not enough room for both: the column in use wins.
        #expect(offset(0, 480...720, 1_500, visible: 600) == 480)
        // Never past the ends.
        #expect(offset(1_900, 1_700...1_940, 2_000) == 1_200)
        #expect(offset(300, 0...240, 480, visible: 800, content: 500) == 0)
    }

    // MARK: The view itself

    private struct Shown {
        let window: NSWindow
        let model: FilesViewModel
        func tables() -> [NSTableView] {
            func all(_ view: NSView) -> [NSTableView] { ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return all(window.contentView!).sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }
        func isWhole(_ table: NSTableView) -> Bool {
            let frame = table.enclosingScrollView!.convert(table.enclosingScrollView!.bounds, to: nil)
            return frame.minX >= -1 && frame.maxX <= window.contentView!.bounds.width + 1
        }
    }

    private func wait(_ window: NSWindow, _ seconds: Double = 0.5) async throws {
        for _ in 0..<Int(seconds * 20) {
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
        }
    }

    private func press(_ keyCode: UInt16, _ character: Int, in window: NSWindow) {
        let text = String(UnicodeScalar(character)!)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: keyCode)!)
        }
    }

    /// Folders in folders, seven deep, in a window that shows two or three columns.
    private func showDeepFolders() async throws -> Shown {
        let service = FoldersService()
        let runtime = ConnectionRuntime(id: UUID(), connectionController: ConnectionController(socketClient: SocketClient()))
        runtime.connection = AsyncConnection(withSpec: spec)
        let model = FilesViewModel()
        model.configure(fileService: service, runtime: runtime)
        await model.loadRoot()
        let manager = TransferManager(spec: spec, connectionController: ConnectionController(socketClient: SocketClient()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ColumnsHost(model: model).environmentObject(manager).frame(width: 760, height: 400))
        window.layoutIfNeeded()
        try await wait(window)
        return Shown(window: window, model: model)
    }

    @Test
    func theArrowsGoFromColumnToColumn() async throws {
        let shown = try await showDeepFolders()
        let window = shown.window
        defer { window.close() }
        window.makeFirstResponder(shown.tables()[0])
        press(125, NSDownArrowFunctionKey, in: window)
        try await wait(window)
        #expect(shown.model.columns.map(\.path) == ["/", "/A"])

        for depth in 1...5 {
            press(124, NSRightArrowFunctionKey, in: window)
            try await wait(window)
            let path = String(repeating: "/A", count: depth + 1)
            #expect(shown.model.columns.last?.path == path)
            let tables = shown.tables()
            #expect(window.firstResponder === tables[depth])
            #expect(shown.isWhole(tables[depth]), "column \(depth)")
        }
        for depth in (0...4).reversed() {
            press(123, NSLeftArrowFunctionKey, in: window)
            try await wait(window)
            let tables = shown.tables()
            #expect(window.firstResponder === tables[depth])
            #expect(tables[depth].selectedRow == 0)
            // The column left behind stays, with nothing selected, and nothing after it.
            #expect(shown.model.columns.count == depth + 2)
            #expect(shown.model.columns.last?.selection == nil)
            #expect(shown.isWhole(tables[depth]), "column \(depth)")
        }
        // Nothing further on the left.
        press(123, NSLeftArrowFunctionKey, in: window)
        #expect(window.firstResponder === shown.tables()[0])
    }

    @Test
    func aClickOnTheBackgroundClosesWhatFollows() async throws {
        let shown = try await showDeepFolders()
        let window = shown.window
        defer { window.close() }
        for depth in 0..<4 {
            shown.tables()[depth].selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            try await wait(window)
        }
        #expect(shown.model.columns.count == 5)
        #expect(!shown.isWhole(shown.tables()[1]))
        shown.tables()[1].deselectAll(nil)
        try await wait(window)
        #expect(shown.model.columns.map(\.path) == ["/", "/A"])
        #expect(shown.isWhole(shown.tables()[1]))
    }

    /// The listing of a folder one has already left comes last.
    @Test
    func aLateListingAddsNoColumn() async throws {
        let shown = try await showDeepFolders()
        defer { shown.window.close() }
        let service = try #require(shown.model.fileService as? FoldersService)
        service.delays = ["/A": 400]
        shown.tables()[0].selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try await wait(shown.window, 0.1)
        shown.tables()[0].selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await wait(shown.window, 1)
        #expect(shown.model.columns.map(\.path) == ["/", "/B"])
    }
}

/// Two folders and a file in every folder, as deep as one goes.
@MainActor
private final class FoldersService: TestFileService {
    var delays: [String: Int] = [:]

    override func listDirectory(path: String, recursive: Bool, connection: AsyncConnection) -> AsyncThrowingStream<FileItem, Error> {
        let base = path == "/" ? "" : path, delay = delays[path] ?? 0
        return AsyncThrowingStream { continuation in
            Task {
                try? await Task.sleep(for: .milliseconds(delay))
                continuation.yield(FileItem("A", path: base + "/A", type: .directory))
                continuation.yield(FileItem("B", path: base + "/B", type: .directory))
                continuation.yield(FileItem("notes.txt", path: base + "/notes.txt"))
                continuation.finish()
            }
        }
    }
}

private struct ColumnsHost: View {
    @ObservedObject var model: FilesViewModel
    @State private var path: String?

    var body: some View {
        FilesColumnsView(
            connectionID: UUID(), selectedItem: nil, filesViewModel: model,
            onRequestCreateFolder: { _ in }, onPrimarySelectionChange: { path = $0 }, onSelectionItemsChange: { _ in },
            onRequestUploadInDirectory: { _ in }, onRequestDeleteSelection: { _ in }, onRequestDownloadSelection: { _ in },
            onRequestGetInfo: { _ in }, onRequestSyncNow: { _ in }, onRequestActivateSync: { _ in }, onRequestDeactivateSync: { _ in },
            syncPairStatusForItem: { _ in .hidden }, syncPairExistsForItem: { _ in false }, syncPairStatusVersion: 0,
            canSetFileType: false, canGetInfoForItem: { _ in false }, canDownloadForItem: { _ in false }, canDeleteForItem: { _ in false },
            canUploadToDirectory: { _ in false }, canCreateFolderInDirectory: { _ in false }, canDropRemoteItem: { _, _, _ in false },
            canSetLabel: false, onRequestSetLabel: { _, _ in }, onUploadURLs: { _, _ in }, onMoveRemoteItem: { _, _, _ in }
        )
    }
}
