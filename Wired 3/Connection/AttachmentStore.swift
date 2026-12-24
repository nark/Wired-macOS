//
//  AttachmentStore.swift
//  Wired 3
//
//  Files of messages already received or sent, for as long as the application runs.
//

import CryptoKit
import Foundation

/// The server keeps the files of a chat for a while only, and asking for them again each time they
/// come back on screen made pictures vanish under the eyes of those who had seen them, or sent them.
/// Kept by what they contain, in a folder of this user, emptied when the application starts.
actor AttachmentStore {
    static let shared = AttachmentStore()

    private let folder: URL
    private let limit: Int
    /// The most recently used last.
    private var kept: [(key: String, size: Int)] = []

    init(folder: URL? = nil, limit: Int = 512 * 1024 * 1024) {
        let parent = FileManager.default.temporaryDirectory
        let prefix = "\(Bundle.main.bundleIdentifier ?? "Wired")-attachments-"
        self.folder = folder ?? parent.appendingPathComponent(prefix + String(ProcessInfo.processInfo.processIdentifier), isDirectory: true)
        self.limit = limit
        if folder == nil {
            // Those of a former run, or of one that ended badly; not those of a copy still open.
            for old in (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [] where old.hasPrefix(prefix) {
                guard let pid = pid_t(old.dropFirst(prefix.count)), pid == ProcessInfo.processInfo.processIdentifier || kill(pid, 0) != 0 else { continue }
                try? FileManager.default.removeItem(at: parent.appendingPathComponent(old))
            }
        }
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func data(sha256: String) -> Data? { read(sha256.lowercased()) }

    /// Only what is what it says: `sha256` comes from the message, the data from the server.
    func keep(_ data: Data, sha256: String) {
        guard Self.digest(data) == sha256.lowercased() else { return }
        write(data, key: sha256.lowercased())
    }

    /// A reduced picture made by the server: nothing tells what it should contain, so it is kept by
    /// the attachment it stands for.
    func preview(of id: String) -> Data? { read(Self.digest(Data(id.lowercased().utf8)) + ".preview") }
    func keepPreview(_ data: Data, of id: String) { write(data, key: Self.digest(Data(id.lowercased().utf8)) + ".preview") }

    func empty() {
        for one in kept { try? FileManager.default.removeItem(at: folder.appendingPathComponent(one.key)) }
        kept = []
    }

    private func read(_ key: String) -> Data? {
        guard let index = kept.firstIndex(where: { $0.key == key }) else { return nil }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(key)) else {
            kept.remove(at: index)
            return nil
        }
        kept.append(kept.remove(at: index))
        return data
    }

    private func write(_ data: Data, key: String) {
        guard data.count <= limit / 4, !kept.contains(where: { $0.key == key }),
              (try? data.write(to: folder.appendingPathComponent(key), options: .atomic)) != nil else { return }
        kept.append((key, data.count))
        var total = kept.reduce(0) { $0 + $1.size }
        while total > limit, kept.count > 1 {
            let oldest = kept.removeFirst()
            total -= oldest.size
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(oldest.key))
        }
    }
}

/// The server no longer has the file.
struct AttachmentGone: LocalizedError {
    var errorDescription: String? {
        NSLocalizedString("This file is no longer on the server. The files of a chat are only kept there for a while.", comment: "")
    }

    static func told(by message: String?) -> Bool { message?.contains("file_not_found") == true }
}
