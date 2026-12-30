//
//  LinkedFoldersTests.swift
//  Wired 3Tests
//
//  The folders shared between linked servers.
//

import AppKit
import Foundation
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
struct LinkedFoldersTests {
    private func message(_ name: String, _ fields: [String: Any]) -> P7Message {
        let message = P7Message(withName: name, spec: spec)
        for (field, value) in fields { message.addParameter(field: field, value: value) }
        return message
    }

    private func item(_ path: String, _ type: FileType = .directory, _ fields: [String: Any] = [:]) -> FileItem {
        let all = fields.merging(["wired.file.path": path, "wired.file.type": type.rawValue]) { given, _ in given }
        return FileItem(message("wired.file.file_list", all), connection: AsyncConnection(withSpec: spec))
    }

    private func shared(_ path: String, _ type: FileType = .directory, available: Bool = true) -> FileItem {
        item(path, type, ["wired.federation.origin": "The Workshop", "wired.federation.available": available])
    }

    private func files(available: Bool = true) -> FilesViewModel {
        let files = FilesViewModel()
        files.treeChildrenByPath = [
            "/": [item("/Archives"), item("/Plans", .directory, ["wired.federation.shared_with": ["Garden Exchange"]]),
                  shared("/Shared by The Workshop", available: available)],
            "/Shared by The Workshop": [shared("/Shared by The Workshop/Plans")],
            "/Shared by The Workshop/Plans": [shared("/Shared by The Workshop/Plans/Mac SE.pdf", .file)]
        ]
        return files
    }

    @Test
    func theFolderOfALinkedServerHasItsName() {
        #expect(shared("/Shared by The Workshop").displayName == "The Workshop" && shared("/Shared by The Workshop").isLinkedRoot)
        #expect(shared("/Shared by The Workshop (2)").displayName == "The Workshop (2)")
        #expect(shared("/Neighbours").displayName == "Neighbours")
        #expect(!shared("/Shared by The Workshop/Plans").isLinkedRoot)
        // The name of a server never leads out of the downloads.
        #expect(shared("/Shared by The Workshop").localName == "The Workshop" && shared("/Neighbours").localName == "Neighbours")
        for origin in ["..", ".hidden", "../../x"] {
            var folder = shared("/Shared by " + origin.replacingOccurrences(of: "/", with: "-"))
            folder.origin = origin
            #expect(!folder.localName.hasPrefix(".") && !folder.localName.contains("/"))
        }
        // Its name alone proves nothing.
        #expect(item("/Shared by The Workshop").displayName == "Shared by The Workshop")
    }

    @Test
    func whatIsInsideIsKnownByItsPlace() {
        let files = files()
        // As the views make them up from a path.
        #expect(files.isFromLinkedServer(FileItem("Plans", path: "/Shared by The Workshop/Plans", type: .directory)))
        #expect(!files.isFromLinkedServer(FileItem("Plans", path: "/Plans", type: .directory)))
        #expect(!files.isFromLinkedServer(FileItem("/", path: "/", type: .directory)))
        #expect(files.displayPath("/Shared by The Workshop/Plans") == "/The Workshop/Plans" && files.displayPath("/Plans") == "/Plans")
        #expect(!files.isFromLinkedServer(FileItem("X", path: "/Shared by The Workshopping", type: .directory)))
    }

    @Test
    func aLineSaysWhoseItIsOrWhoReadsIt() {
        let files = files()
        #expect(files.linkedLine(for: "/Shared by The Workshop/Plans")?.text.contains("The Workshop") == true)
        #expect(files.linkedLine(for: "/Plans")?.text == ReadElsewhere.line(["Garden Exchange"]))
        #expect(files.linkedLine(for: "/Archives") == nil && files.linkedLine(for: "/") == nil)
        #expect(self.files(available: false).linkedLine(for: "/Shared by The Workshop")?.text != files.linkedLine(for: "/Shared by The Workshop")?.text)
    }

    @Test
    func aServerThatGoesGreysAllThatIsShownOfIt() {
        let files = files(available: false)
        files.columns = [FileColumn(path: "/Shared by The Workshop", items: [shared("/Shared by The Workshop/Plans")])]
        files.spreadAvailability()
        #expect(files.treeChildrenByPath["/Shared by The Workshop/Plans"]?.allSatisfy { !$0.isAvailable } == true)
        #expect(files.columns[0].items.allSatisfy { !$0.isAvailable })
        #expect(files.treeChildrenByPath["/"]?.filter { $0.origin == nil }.allSatisfy(\.isAvailable) == true)
    }

    @Test
    func aRefusalNamesTheOtherServer() throws {
        let away = message("wired.error", ["wired.error": LinkedServerError.unreachable.rawValue])
        let error = files().inWords(AsyncConnectionError.serverError(away), about: "/Shared by The Workshop/Plans")
        #expect((error as? WiredError)?.message.contains("The Workshop") == true)
        #expect(!(files().inWords(AsyncConnectionError.serverError(away), about: "/Archives") is WiredError))
        #expect(LinkedFileError.sentence(for: away, from: "The Workshop", isDownload: true) != LinkedFileError.sentence(for: away, from: "The Workshop"))
    }

    @Test
    func aDownloadSaysWhereItWaits() {
        let transfer = Transfer(name: "Mac SE.pdf", type: .download)
        transfer.origin = "The Workshop"
        #expect(transfer.transferStatus().contains("The Workshop"))
        transfer.advance(to: .queued, queuePosition: 2)
        #expect(!transfer.transferStatus().contains("The Workshop"))
        transfer.advance(to: .queued, queuePosition: 1)
        // Its turn came here; now it waits there.
        transfer.advance(to: .queued, queuePosition: 4)
        #expect(transfer.transferStatus().contains("The Workshop") && transfer.transferStatus().contains("4"))
        transfer.advance(to: .running)
        #expect(!transfer.isQueuedAtOrigin)
        let own = Transfer(name: "Own", type: .download)
        own.advance(to: .queued, queuePosition: 1)
        own.advance(to: .queued, queuePosition: 3)
        #expect(!own.isQueuedAtOrigin)
    }

    @Test
    func aDropBoxIsNeverShared() {
        func readers(_ type: FileType, _ fields: [String: Any]) -> FolderReaders { FolderReaders(item("/Box", type, fields)) }
        #expect(readers(.directory, [:]) == .everyone && readers(.dropbox, ["wired.file.everyone.read": true]) == .everyone)
        #expect(readers(.dropbox, ["wired.file.everyone.write": true]) == .dropBox)
        #expect(readers(.dropbox, ["wired.file.group": "staff", "wired.file.group.write": true]) == .dropBox)
        #expect(readers(.dropbox, ["wired.file.owner.read": true]) == .some)
    }

    @Test
    func theMenuEndsWithWhatConcernsLinkedServers() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Get Info", action: nil, keyEquivalent: "")
        var done = 0
        menu.showLinkedActions([FileMenuAction(title: "Share", symbol: "link") { done += 1 }])
        menu.showLinkedActions([FileMenuAction(title: "Share", symbol: "link") { done += 1 }])
        #expect(menu.items.count == 3)
        if let item = menu.items.last { _ = NSApplication.shared.sendAction(item.action ?? #selector(NSObject.description), to: item.target, from: item) }
        #expect(done == 1)
        menu.showLinkedActions([])
        #expect(menu.items.count == 1)
    }

    @Test
    func aLinkedServerSaysItsFolders() throws {
        let server = try #require(LinkedServer(message("wired.federation.link_list", [
            "wired.federation.link": UUID().uuidString, "wired.federation.name": "The Workshop", "wired.federation.address": "a.test:4871",
            "wired.federation.shown": false, "wired.federation.offered": UInt32(0), "wired.federation.offered_folder_count": UInt32(2),
            "wired.federation.shared_folders": ["/Plans"]
        ])))
        #expect(server.waitsToBeShown && server.folderSharing("/Plans/Mac") == "/Plans" && server.folderSharing("/Plansheet") == nil)
        #expect(LinkedServerRow.offerText(server).contains("2") && LinkedServerRow.sharedText(server).contains("Plans"))
    }
}
