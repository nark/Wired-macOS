import Foundation
import Darwin
struct LocalEntry: Equatable {
    let relativePath: String
    let isDirectory: Bool
    let size: UInt64
    let modificationTime: TimeInterval
}

struct RemoteEntry: Equatable {
    let relativePath: String
    let absolutePath: String
    let isDirectory: Bool
    let size: UInt64
    let modificationTime: TimeInterval
}

func syncPathContainsHiddenPathComponent(_ relativePath: String) -> Bool {
    for component in relativePath.split(separator: "/", omittingEmptySubsequences: true) {
        // The server does not list hidden files, nor the icon that macOS gives to folders.
        if component.hasPrefix(".") || component == "Icon\r" {
            return true
        }
    }
    return false
}

func syncPathIsConflictArtifact(_ relativePath: String) -> Bool {
    let fileName = (relativePath as NSString).lastPathComponent.lowercased()
    return fileName.contains(".conflict.")
}

func syncPathIsTransientTransferArtifact(_ relativePath: String) -> Bool {
    let fileName = (relativePath as NSString).lastPathComponent.lowercased()
    return fileName.hasSuffix(".wiredtransfer") || fileName.hasSuffix(".wiredsync.part")
}

func syncPathIsExcluded(_ relativePath: String, excludePatterns: [String]) -> Bool {
    guard !excludePatterns.isEmpty else { return false }
    let fileName = (relativePath as NSString).lastPathComponent
    for pattern in excludePatterns {
        let pat = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pat.isEmpty, !pat.hasPrefix("#") else { continue }
        if pat.contains("/") {
            if fnmatch(pat, relativePath, FNM_PATHNAME) == 0 { return true }
        } else {
            if fnmatch(pat, fileName, 0) == 0 { return true }
        }
    }
    return false
}

func shouldIgnoreSyncRelativePath(_ relativePath: String, excludePatterns: [String]) -> Bool {
    syncPathContainsHiddenPathComponent(relativePath)
        || syncPathIsConflictArtifact(relativePath)
        || syncPathIsTransientTransferArtifact(relativePath)
        || syncPathIsExcluded(relativePath, excludePatterns: excludePatterns)
}

/// Longest file name that the usual file systems accept, in UTF-8 bytes.
let syncMaxFileNameBytes = 255

/// Name of the file a download is written to, next to its destination.
///
/// With the suffix, a long name would exceed what the disk accepts: such a file gets a short
/// hidden name instead, always the same one for a given file.
func syncTemporaryDownloadName(for fileName: String) -> String {
    let name = "\(fileName).wiredsync.part"
    guard name.utf8.count > syncMaxFileNameBytes else { return name }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in fileName.utf8 {
        hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
    }
    return ".\(String(hash, radix: 16)).wiredsync.part"
}

/// Name of the copy kept when two versions of a file exist, shortened if the disk would refuse it.
func syncConflictName(for fileName: String, username: String, timestamp: Int) -> String {
    var base = (fileName as NSString).deletingPathExtension
    let ext = (fileName as NSString).pathExtension
    let tail = ".conflict.\(username).\(timestamp)" + (ext.isEmpty ? "" : ".\(ext)")
    while base.count > 1 && base.utf8.count + tail.utf8.count > syncMaxFileNameBytes {
        base.removeLast()
    }
    return base + tail
}

/// Among paths that only differ by case, all but the first: a disk that ignores case holds one of them.
func syncPathsOnlyDifferingByCase<Paths: Sequence>(_ paths: Paths) -> [String] where Paths.Element == String {
    Dictionary(grouping: paths) { $0.lowercased() }.values.filter { $0.count > 1 }.flatMap { $0.sorted().dropFirst() }
}

/// Tells whether `path` is inside one of `folders`, at any depth.
func syncPath(_ path: String, liesBelowOneOf folders: Set<String>) -> Bool {
    guard !folders.isEmpty else { return false }
    var current = (path as NSString).deletingLastPathComponent
    while !current.isEmpty {
        if folders.contains(current) { return true }
        current = (current as NSString).deletingLastPathComponent
    }
    return false
}
