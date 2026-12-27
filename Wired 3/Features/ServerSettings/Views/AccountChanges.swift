//
//  AccountChanges.swift
//  Wired 3
//
//  What a permission means, why it deserves a second look, and what an edited account will change
//  once saved: nothing goes to the server before the administrator has seen it.
//

import Foundation
import WiredSwift

/// Why a permission deserves a second look before it is given.
enum PermissionRisk: String, Equatable {
    case power, others, privacy

    var text: String {
        switch self {
        case .power: return NSLocalizedString("Gives power over the accounts or the server", comment: "")
        case .others: return NSLocalizedString("Changes or deletes what belongs to others", comment: "")
        case .privacy: return NSLocalizedString("Shows what is private", comment: "")
        }
    }
}

/// A permission in words.
enum PermissionInfo {
    static let colorKey = "wired.account.color"

    static func shortName(_ key: String) -> String {
        key.hasPrefix("wired.account.") ? String(key.dropFirst("wired.account.".count)) : key
    }

    static func title(_ key: String) -> String {
        let wordsKey = "permission.\(shortName(key))"
        let words = NSLocalizedString(wordsKey, comment: "")
        if words != wordsKey { return words }
        // One that a later server knows and this version does not: shown by its own name.
        let older = NSLocalizedString(key, comment: "")
        if older != key { return older }
        return shortName(key).split(separator: ".").last.map { $0.replacingOccurrences(of: "_", with: " ").capitalized } ?? key
    }

    static func help(_ key: String) -> String? {
        let helpKey = "permission.\(shortName(key)).help"
        let help = NSLocalizedString(helpKey, comment: "")
        return help == helpKey ? nil : help
    }

    static func risk(_ key: String) -> PermissionRisk? {
        switch shortName(key) {
        case "account.create_users", "account.edit_users", "account.delete_users", "account.create_groups",
             "account.edit_groups", "account.delete_groups", "account.raise_account_privileges",
             "settings.set_settings", "user.ban_users", "user.cannot_be_disconnected", "banlist.delete_bans":
            return .power
        case "file.delete_files", "file.set_permissions", "board.delete_boards", "board.set_board_info",
             "board.delete_all_threads_and_posts", "board.edit_all_threads_and_posts", "chat.delete_public_chats",
             "file.sync.delete_remote":
            return .others
        case "file.access_all_dropboxes", "log.view_log", "user.get_users", "events.view_events":
            return .privacy
        default:
            return nil
        }
    }

    /// Limits: 0 means none.
    static func isLimit(_ key: String) -> Bool {
        key.hasSuffix("_limit")
    }

    static func matches(_ key: String, words: String) -> Bool {
        let parts = words.split(whereSeparator: \.isWhitespace)
        guard !parts.isEmpty else { return true }
        let haystack = [title(key), help(key) ?? "", shortName(key)].joined(separator: " ")
        return parts.allSatisfy { haystack.localizedStandardContains($0) }
    }
}

/// One thing that is not as on the server any more.
struct AccountChange: Identifiable, Equatable {
    enum Kind: Hashable {
        case name, fullName, comment, newPassword, removesPassword, primaryGroup, color
        case joins(String), leaves(String)
        case permission(String), limit(String)
    }

    let kind: Kind
    let text: String
    /// A permission given that deserves a second look.
    let isRisky: Bool

    var id: Kind { kind }

    /// The changes from what the server holds to what is being edited, the risky ones first.
    static func between(_ original: AccountEditor, _ edited: AccountEditor) -> [AccountChange] {
        var risky: [AccountChange] = []
        var others: [AccountChange] = []

        func compare(_ kind: Kind, _ label: String, _ before: String, _ after: String) {
            guard before != after else { return }
            let format = NSLocalizedString("%@: %@ → %@", comment: "A change: what, before, after")
            others.append(AccountChange(kind: kind, text: String(format: format, label, before.isEmpty ? "—" : before,
                                                                  after.isEmpty ? "—" : after), isRisky: false))
        }

        compare(.name, NSLocalizedString("Login", comment: ""), original.name, edited.name)
        compare(.fullName, NSLocalizedString("Full Name", comment: ""), original.fullName, edited.fullName)
        compare(.comment, NSLocalizedString("Comment", comment: ""), original.comment, edited.comment)
        if edited.removesPassword {
            others.append(AccountChange(kind: .removesPassword,
                                        text: NSLocalizedString("The password is removed", comment: ""), isRisky: true))
        } else if !edited.newPassword.isEmpty {
            others.append(AccountChange(kind: .newPassword, text: NSLocalizedString("New password", comment: ""), isRisky: false))
        }
        compare(.primaryGroup, NSLocalizedString("Main Group", comment: ""), original.primaryGroup, edited.primaryGroup)
        for group in edited.secondaryGroups where !original.secondaryGroups.contains(group) {
            others.append(AccountChange(kind: .joins(group), text: String(format: NSLocalizedString("Joins the group %@", comment: ""), group), isRisky: false))
        }
        for group in original.secondaryGroups where !edited.secondaryGroups.contains(group) {
            others.append(AccountChange(kind: .leaves(group),
                                        text: String(format: NSLocalizedString("Leaves the group %@", comment: ""), group), isRisky: false))
        }
        let before = original.privilegesUInt32[PermissionInfo.colorKey] ?? 0
        let after = edited.privilegesUInt32[PermissionInfo.colorKey] ?? 0
        compare(.color, NSLocalizedString("Colour of the Name", comment: ""), AccountColorName.title(before), AccountColorName.title(after))

        for key in edited.privilegesBool.keys.sorted() {
            let now = edited.privilegesBool[key] ?? false
            guard now != (original.privilegesBool[key] ?? false) else { continue }
            let format = now ? NSLocalizedString("Given: %@", comment: "") : NSLocalizedString("Taken away: %@", comment: "")
            let change = AccountChange(kind: .permission(key), text: String(format: format, PermissionInfo.title(key)),
                                       isRisky: now && PermissionInfo.risk(key) != nil)
            if change.isRisky { risky.append(change) } else { others.append(change) }
        }
        for key in edited.privilegesUInt32.keys.sorted() where key != PermissionInfo.colorKey {
            let now = edited.privilegesUInt32[key] ?? 0
            let was = original.privilegesUInt32[key] ?? 0
            guard now != was else { continue }
            compare(.limit(key), PermissionInfo.title(key), limitText(key, was), limitText(key, now))
        }
        return risky + others
    }

    /// Puts one change back as on the server.
    static func undo(_ kind: Kind, in edited: AccountEditor, from original: AccountEditor) -> AccountEditor {
        var editor = edited
        switch kind {
        case .name: editor.name = original.name
        case .fullName: editor.fullName = original.fullName
        case .comment: editor.comment = original.comment
        case .newPassword: editor.newPassword = ""
        case .removesPassword: editor.removesPassword = false
        case .primaryGroup: editor.primaryGroup = original.primaryGroup
        case .color: editor.privilegesUInt32[PermissionInfo.colorKey] = original.privilegesUInt32[PermissionInfo.colorKey]
        case .joins(let group): editor.secondaryGroups.removeAll { $0 == group }
        case .leaves(let group):
            if !editor.secondaryGroups.contains(group) { editor.secondaryGroups.append(group) }
        case .permission(let key): editor.privilegesBool[key] = original.privilegesBool[key]
        case .limit(let key): editor.privilegesUInt32[key] = original.privilegesUInt32[key]
        }
        return editor
    }

    static func limitText(_ key: String, _ value: UInt32) -> String {
        if value == 0 { return NSLocalizedString("no limit", comment: "") }
        if SpeedLimit.isSpeedLimit(key) {
            return String(format: NSLocalizedString("%lld KB/s", comment: ""), Int64(SpeedLimit(bytesPerSecond: value).kilobytesPerSecond))
        }
        return "\(value)"
    }
}

/// The colours a name can have, in words.
enum AccountColorName {
    static func title(_ value: UInt32) -> String {
        switch value {
        case 1: return NSLocalizedString("Red", comment: "")
        case 2: return NSLocalizedString("Orange", comment: "")
        case 3: return NSLocalizedString("Green", comment: "")
        case 4: return NSLocalizedString("Blue", comment: "")
        case 5: return NSLocalizedString("Purple", comment: "")
        default: return NSLocalizedString("Default", comment: "")
        }
    }
}
