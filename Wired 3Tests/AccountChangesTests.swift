//
//  AccountChangesTests.swift
//  Wired 3Tests
//

import Foundation
import Testing
@testable import Wired_Client

struct AccountChangesTests {
    private func account() -> AccountEditor {
        AccountEditor(type: .user, canEditIdentity: false, originalName: "mira", name: "mira", identity: "",
                      fullName: "Mira", comment: "", originalPassword: "hash", password: "hash",
                      primaryGroup: "staff", secondaryGroups: ["boards"], editedBy: "", creationTime: nil,
                      modificationTime: nil, loginTime: nil, downloads: 0, uploads: 0, downloadTransferred: 0,
                      uploadTransferred: 0,
                      privilegesBool: ["wired.account.user.ban_users": false, "wired.account.chat.set_topic": true],
                      privilegesUInt32: ["wired.account.transfer.download_limit": 0])
    }

    @Test
    func nothingChangedSaysNothing() {
        #expect(AccountChange.between(account(), account()).isEmpty)
    }

    @Test
    func aRiskyPermissionGivenComesFirst() {
        let original = account()
        var edited = original
        edited.fullName = "Mira K."
        edited.privilegesBool["wired.account.chat.set_topic"] = false
        edited.privilegesBool["wired.account.user.ban_users"] = true
        let changes = AccountChange.between(original, edited)
        #expect(changes.count == 3)
        #expect(changes.first?.kind == .permission("wired.account.user.ban_users"))
        #expect(changes.first?.isRisky == true)
        #expect(changes.filter(\.isRisky).count == 1)
    }

    @Test
    func eachChangeCanBePutBack() {
        let original = account()
        var edited = original
        edited.name = "mirak"
        edited.secondaryGroups = ["moderators"]
        edited.newPassword = "secret"
        edited.privilegesUInt32["wired.account.transfer.download_limit"] = 2
        for change in AccountChange.between(original, edited) {
            edited = AccountChange.undo(change.kind, in: edited, from: original)
        }
        #expect(edited == original)
    }

    @Test
    func anEmptyPasswordFieldIsNoChange() {
        var edited = account()
        edited.newPassword = ""
        #expect(AccountChange.between(account(), edited).isEmpty)
        edited.removesPassword = true
        #expect(AccountChange.between(account(), edited).first?.isRisky == true)
    }

    @Test
    func permissionsReadAsWords() {
        #expect(PermissionInfo.risk("wired.account.user.ban_users") == .power)
        #expect(PermissionInfo.risk("wired.account.chat.set_topic") == nil)
        #expect(PermissionInfo.title("wired.account.some.future_thing") == "Future Thing")
        #expect(PermissionInfo.matches("wired.account.user.ban_users", words: "ban_users"))
    }
}
