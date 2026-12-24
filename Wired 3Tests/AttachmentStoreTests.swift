//
//  AttachmentStoreTests.swift
//  Wired 3Tests
//

import Foundation
import Testing
@testable import Wired_Client

struct AttachmentStoreTests {
    private func makeStore(limit: Int = 1_000) -> (AttachmentStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString)")
        return (AttachmentStore(folder: folder, limit: limit), folder)
    }

    @Test
    func whatWasSeenOrSentIsKept() async {
        let (store, folder) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data("a picture".utf8), digest = AttachmentStore.digest(data)
        #expect(await store.data(sha256: digest) == nil)
        await store.keep(data, sha256: digest.uppercased())
        #expect(await store.data(sha256: digest) == data)
        await store.keepPreview(Data("small".utf8), of: "ABC")
        #expect(await store.preview(of: "abc") == Data("small".utf8))
        await store.empty()
        #expect(await store.data(sha256: digest) == nil)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]).isEmpty)
    }

    /// A server could answer with another file than the one of the message.
    @Test
    func whatIsNotWhatItSaysIsNotKept() async {
        let (store, folder) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let digest = AttachmentStore.digest(Data("a picture".utf8))
        await store.keep(Data("another".utf8), sha256: digest)
        #expect(await store.data(sha256: digest) == nil)
        await store.keep(Data("x".utf8), sha256: "../../escape")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]).isEmpty)
    }

    @Test
    func theLeastRecentlyUsedGoFirst() async {
        let (store, folder) = makeStore(limit: 1_000)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = (0..<5).map { Data(repeating: UInt8($0), count: 240) }
        for file in files.prefix(4) { await store.keep(file, sha256: AttachmentStore.digest(file)) }
        _ = await store.data(sha256: AttachmentStore.digest(files[0]))
        await store.keep(files[4], sha256: AttachmentStore.digest(files[4]))
        #expect(await store.data(sha256: AttachmentStore.digest(files[0])) != nil)
        #expect(await store.data(sha256: AttachmentStore.digest(files[1])) == nil)
    }

    @Test
    func aFileTheServerNoLongerHasIsToldInWords() {
        #expect(AttachmentGone.told(by: "wired.error.file_not_found"))
        #expect(!AttachmentGone.told(by: "wired.error.permission_denied"))
        #expect(!AttachmentGone.told(by: nil))
        #expect(AttachmentGone().localizedDescription.contains("wired.error") == false)
    }
}
