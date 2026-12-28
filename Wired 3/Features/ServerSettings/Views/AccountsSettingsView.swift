import SwiftUI
import WiredSwift

func accountPrivilegesIncludingColorFromSpec() -> [String] {
    var privileges = spec.accountPrivileges ?? []

    if spec.fieldsByName["wired.account.color"] != nil,
       !privileges.contains("wired.account.color") {
        privileges.append("wired.account.color")
    }

    if spec.fieldsByName["wired.account.chat.add_reactions"] != nil,
       !privileges.contains("wired.account.chat.add_reactions") {
        privileges.append("wired.account.chat.add_reactions")
    }

    return privileges
}

enum AccountFilter: String, CaseIterable, Identifiable {
    case all
    case users
    case groups

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return NSLocalizedString("All", comment: "")
        case .users: return NSLocalizedString("Users", comment: "")
        case .groups: return NSLocalizedString("Groups", comment: "")
        }
    }
}

enum AccountDetailTab: String, CaseIterable, Identifiable {
    case account
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: return NSLocalizedString("Account", comment: "")
        case .permissions: return NSLocalizedString("Permissions", comment: "")
        }
    }
}

enum AccountType: String, CaseIterable, Identifiable {
    case user
    case group

    var id: String { rawValue }

    var title: String {
        switch self {
        case .user: return NSLocalizedString("User", comment: "")
        case .group: return NSLocalizedString("Group", comment: "")
        }
    }
}

struct AccountSummary: Identifiable, Hashable {
    var id: String { "\(type.rawValue):\(name)" }

    let type: AccountType
    let name: String
    let fullName: String
    let comment: String
    let creationTime: Date?
    let modificationTime: Date?
    let loginTime: Date?
    let editedBy: String
    let downloads: UInt32
    let uploads: UInt32
    let downloadTransferred: UInt64
    let uploadTransferred: UInt64
    let color: UInt32
}

struct AccountEditor: Equatable {
    var type: AccountType
    var canEditIdentity: Bool
    var originalName: String
    var name: String
    var identity: String
    var fullName: String
    var comment: String
    var originalPassword: String
    var password: String
    var primaryGroup: String
    var secondaryGroups: [String]
    var editedBy: String
    var creationTime: Date?
    var modificationTime: Date?
    var loginTime: Date?
    var downloads: UInt32
    var uploads: UInt32
    var downloadTransferred: UInt64
    var uploadTransferred: UInt64
    var privilegesBool: [String: Bool]
    var privilegesUInt32: [String: UInt32]
    /// Empty: the password stays as it is.
    var newPassword = ""
    /// Said in so many words: an empty field never removes a password.
    var removesPassword = false

    /// The server keeps the hash of an empty password for an account without one.
    var hasPassword: Bool {
        !originalPassword.isEmpty && originalPassword != String().sha256()
    }

    var secondaryGroupsString: String {
        get { secondaryGroups.joined(separator: ", ") }
        set {
            secondaryGroups = newValue
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
    }
}

struct AccountCreationDraft: Identifiable {
    let id = UUID()

    var type: AccountType
    var name: String = ""
    var fullName: String = ""
    var comment: String = ""
    var password: String = ""
    var primaryGroup: String = ""
    var secondaryGroupsText: String = ""
    /// Made like this one: its permissions are copied.
    var template: AccountSummary?

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedFullName: String {
        fullName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedComment: String {
        comment.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedPrimaryGroup: String {
        primaryGroup.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var secondaryGroups: [String] {
        secondaryGroupsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

@MainActor
final class AccountsSettingsViewModel: ObservableObject {
    @Published var users: [AccountSummary] = []
    @Published var groups: [AccountSummary] = []
    @Published var selectedID: String?
    @Published var selectedFilter: AccountFilter = .all
    /// By name, or the most recently seen first: who uses the server, on a server with many accounts.
    @Published var sortsByLastLogin = false
    @Published var selectedDetailTab: AccountDetailTab = .account
    @Published var searchText: String = ""
    @Published var editor: AccountEditor?
    /// The account as the server holds it, to tell what will change.
    @Published private(set) var original: AccountEditor?
    /// What each group gives, to show a permission that an account has through one of its groups.
    @Published private(set) var groupRights: [String: AccountEditor] = [:]
    @Published private(set) var unreadGroups: Set<String> = []
    @Published var isLoading = false
    @Published var isSaving = false
    @Published var isMutating = false
    @Published var error: Error?

    private weak var runtime: ConnectionRuntime?
    private var isSubscribedToAccountChanges = false

    func configure(runtime: ConnectionRuntime) {
        self.runtime = runtime
    }

    func subscribeToAccountChangesIfNeeded() async {
        guard !isSubscribedToAccountChanges else { return }
        guard let connection = runtime?.connection as? AsyncConnection else { return }

        let message = P7Message(withName: "wired.account.subscribe_accounts", spec: spec)

        do {
            let response = try await connection.sendAsync(message)
            if let response, response.name == "wired.error" {
                let errorName = response.string(forField: "wired.error.string") ?? ""
                if errorName == "wired.error.already_subscribed" {
                    isSubscribedToAccountChanges = true
                    return
                }
                throw WiredError(message: response)
            }

            isSubscribedToAccountChanges = true
        } catch {
            if isServerError(error, named: "wired.error.already_subscribed") {
                isSubscribedToAccountChanges = true
                return
            }
            self.error = error
        }
    }

    func unsubscribeFromAccountChangesIfNeeded() async {
        guard isSubscribedToAccountChanges else { return }
        guard let connection = runtime?.connection as? AsyncConnection else { return }

        let message = P7Message(withName: "wired.account.unsubscribe_accounts", spec: spec)

        do {
            let response = try await connection.sendAsync(message)
            if let response, response.name == "wired.error" {
                let errorName = response.string(forField: "wired.error.string") ?? ""
                if errorName == "wired.error.not_subscribed" {
                    isSubscribedToAccountChanges = false
                    return
                }
                throw WiredError(message: response)
            }

            isSubscribedToAccountChanges = false
        } catch {
            if isServerError(error, named: "wired.error.not_subscribed") {
                isSubscribedToAccountChanges = false
                return
            }
            self.error = error
        }
    }

    var canListAccounts: Bool {
        runtime?.hasPrivilege("wired.account.account.list_accounts") ?? false
    }

    var changes: [AccountChange] {
        guard let editor, let original else { return [] }
        return AccountChange.between(original, editor)
    }

    var hasChanges: Bool {
        guard let editor, let original else { return false }
        return editor != original
    }

    /// The login this connection uses: taking its own rights away shuts the door from the inside.
    var ownLogin: String? {
        runtime?.currentLogin
    }

    var groupNames: [String] {
        groups.map(\.name)
    }

    /// The server refuses that someone gives a right they do not hold, unless they may raise rights.
    func canGive(_ key: String) -> Bool {
        guard let runtime else { return false }
        return runtime.hasPrivilege("wired.account.account.raise_account_privileges")
            || runtime.hasPrivilege(key)
            || (original?.privilegesBool[key] ?? false)
    }

    /// The groups of the edited account that give a permission.
    func givers(of key: String) -> [String] {
        guard let editor, editor.type == .user else { return [] }
        return memberships(of: editor).filter { groupRights[$0]?.privilegesBool[key] == true }
    }

    /// The strictest limit its groups set, when stricter than its own: the server applies that one.
    func groupLimit(of key: String) -> (group: String, value: UInt32)? {
        guard let editor, editor.type == .user else { return nil }
        let own = editor.privilegesUInt32[key] ?? 0
        let limits = memberships(of: editor).compactMap { group in
            groupRights[group]?.privilegesUInt32[key].flatMap { $0 > 0 ? (group, $0) : nil }
        }
        guard let strictest = limits.min(by: { $0.1 < $1.1 }), own == 0 || strictest.1 < own else { return nil }
        return strictest
    }

    private func memberships(of editor: AccountEditor) -> [String] {
        var names = editor.primaryGroup.isEmpty ? [] : [editor.primaryGroup]
        names += editor.secondaryGroups.filter { !names.contains($0) }
        return names
    }

    func revert() {
        editor = original
    }

    func undo(_ change: AccountChange) {
        guard let editor, let original else { return }
        self.editor = AccountChange.undo(change.kind, in: editor, from: original)
    }

    /// Reads what the groups of the edited account give, once each.
    func readGroupRightsIfNeeded() async {
        guard let editor, editor.type == .user, canReadAccounts,
              let connection = runtime?.connection as? AsyncConnection else { return }
        for group in memberships(of: editor) where groupRights[group] == nil && !unreadGroups.contains(group) {
            do {
                groupRights[group] = try await readGroup(name: group, connection: connection)
            } catch {
                unreadGroups.insert(group)
            }
        }
    }

    var canReadAccounts: Bool {
        runtime?.hasPrivilege("wired.account.account.read_accounts") ?? false
    }

    var canEditUsers: Bool {
        runtime?.hasPrivilege("wired.account.account.edit_users") ?? false
    }

    var canEditGroups: Bool {
        runtime?.hasPrivilege("wired.account.account.edit_groups") ?? false
    }

    var canCreateUsers: Bool {
        runtime?.hasPrivilege("wired.account.account.create_users") ?? false
    }

    var canDeleteUsers: Bool {
        runtime?.hasPrivilege("wired.account.account.delete_users") ?? false
    }

    var canCreateGroups: Bool {
        runtime?.hasPrivilege("wired.account.account.create_groups") ?? false
    }

    var canDeleteGroups: Bool {
        runtime?.hasPrivilege("wired.account.account.delete_groups") ?? false
    }

    var filteredAccounts: [AccountSummary] {
        let source: [AccountSummary]

        switch selectedFilter {
        case .all:
            source = users + groups
        case .users:
            source = users
        case .groups:
            source = groups
        }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return sortedAccounts(source)
        }

        return source
            .filter { $0.name.localizedCaseInsensitiveContains(trimmed) || $0.fullName.localizedCaseInsensitiveContains(trimmed) }
            .sorted(by: accountComparator)
    }

    private func sortedAccounts(_ source: [AccountSummary]) -> [AccountSummary] {
        source.sorted(by: accountComparator)
    }

    private func accountComparator(_ lhs: AccountSummary, _ rhs: AccountSummary) -> Bool {
        if selectedFilter == .all, lhs.type != rhs.type {
            return lhs.type == .user
        }
        if sortsByLastLogin, lhs.type == .user {
            let left = lhs.loginTime ?? .distantPast
            let right = rhs.loginTime ?? .distantPast
            if left != right { return left > right }
        }

        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    func loadAccountsIfNeeded() async {
        guard users.isEmpty, groups.isEmpty else { return }
        await reloadAccounts()
    }

    func reloadAccounts() async {
        guard let connection = runtime?.connection as? AsyncConnection else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            async let loadedUsers = loadUsers(connection: connection)
            async let loadedGroups = loadGroups(connection: connection)

            // Both at once: groups arriving after the accounts were inserted above the selection, and the
            // list, keeping the selection in place, slid its first row under the header of the groups.
            let (loadedUserList, loadedGroupList) = try await (loadedUsers, loadedGroups)
            users = loadedUserList
            groups = loadedGroupList
            // A group may have changed: what it gives is read again when needed.
            groupRights = [:]
            unreadGroups = []

            let allIDs = Set((users + groups).map(\.id))
            if let selectedID, !allIDs.contains(selectedID) {
                self.selectedID = nil
                self.editor = nil
            }

            if self.selectedID == nil {
                self.selectedID = filteredAccounts.first?.id
            }

            await readSelectedAccountIfNeeded()
        } catch {
            self.error = error
        }
    }

    func readSelectedAccountIfNeeded(force: Bool = false) async {
        guard let selected = (users + groups).first(where: { $0.id == selectedID }) else {
            editor = nil
            original = nil
            return
        }

        // Another administrator changed an account while this one is being edited: what is typed stays.
        if !force, hasChanges, let editor, "\(editor.type.rawValue):\(editor.originalName)" == selected.id {
            return
        }

        guard let connection = runtime?.connection as? AsyncConnection else { return }

        do {
            let read: AccountEditor
            switch selected.type {
            case .user:
                read = try await readUser(name: selected.name, connection: connection)
            case .group:
                read = try await readGroup(name: selected.name, connection: connection)
            }
            original = read
            editor = read
            await readGroupRightsIfNeeded()
        } catch {
            self.error = error
        }
    }

    @discardableResult
    func saveSelectedAccount() async -> Bool {
        guard let editor else { return false }
        guard let connection = runtime?.connection as? AsyncConnection else { return false }

        isSaving = true
        defer { isSaving = false }

        do {
            switch editor.type {
            case .user:
                guard canEditUsers else { return false }
                try await editUser(editor, connection: connection)
            case .group:
                guard canEditGroups else { return false }
                try await editGroup(editor, connection: connection)
            }

            // Saved: what the server holds now is what was edited.
            original = editor
            await reloadAccounts()
            selectedID = "\(editor.type.rawValue):\(editor.name)"
            await readSelectedAccountIfNeeded(force: true)
            return true
        } catch {
            self.error = error
            return false
        }
    }

    func createAccount(from draft: AccountCreationDraft) async -> Bool {
        guard let connection = runtime?.connection as? AsyncConnection else { return false }

        isMutating = true
        defer { isMutating = false }

        do {
            switch draft.type {
            case .user:
                guard canCreateUsers else { return false }
                try await createUser(draft, connection: connection)
            case .group:
                guard canCreateGroups else { return false }
                try await createGroup(draft, connection: connection)
            }
            // Made like another one: its permissions are copied, then saved like any change.
            if let template = draft.template, template.type == draft.type {
                try await copyPermissions(of: template, to: draft, connection: connection)
            }

            if selectedFilter != .all {
                selectedFilter = filter(for: draft.type)
            }

            selectedDetailTab = .account
            await reloadAccounts()
            selectedID = "\(draft.type.rawValue):\(draft.trimmedName)"
            await readSelectedAccountIfNeeded()
            return true
        } catch {
            self.error = error
            return false
        }
    }

    func deleteAccount(_ account: AccountSummary) async {
        guard let connection = runtime?.connection as? AsyncConnection else { return }

        isMutating = true
        defer { isMutating = false }

        do {
            switch account.type {
            case .user:
                guard canDeleteUsers else { return }
                try await deleteUser(named: account.name, disconnectUsers: true, connection: connection)
            case .group:
                guard canDeleteGroups else { return }
                try await deleteGroup(named: account.name, connection: connection)
            }

            await reloadAccounts()
        } catch {
            self.error = error
        }
    }

    private func copyPermissions(of template: AccountSummary, to draft: AccountCreationDraft, connection: AsyncConnection) async throws {
        let source = template.type == .user
            ? try await readUser(name: template.name, connection: connection)
            : try await readGroup(name: template.name, connection: connection)
        var made = draft.type == .user
            ? try await readUser(name: draft.trimmedName, connection: connection)
            : try await readGroup(name: draft.trimmedName, connection: connection)
        made.privilegesBool = source.privilegesBool
        for (key, value) in source.privilegesUInt32 { made.privilegesUInt32[key] = value }
        if draft.type == .user {
            try await editUser(made, connection: connection)
        } else {
            try await editGroup(made, connection: connection)
        }
    }

    func togglePermission(_ key: String, enabled: Bool) {
        guard var editor else { return }
        editor.privilegesBool[key] = enabled
        self.editor = editor
    }

    func setPermission(_ key: String, value: UInt32) {
        guard var editor else { return }
        editor.privilegesUInt32[key] = value
        self.editor = editor
    }

    private func loadUsers(connection: AsyncConnection) async throws -> [AccountSummary] {
        let message = P7Message(withName: "wired.account.list_users", spec: spec)

        var values: [AccountSummary] = []

        for try await response in try connection.sendAndWaitMany(message) {
            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            if response.name == "wired.account.user_list" {
                values.append(parseUserSummary(message: response))
            }
        }

        return values.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }

    private func loadGroups(connection: AsyncConnection) async throws -> [AccountSummary] {
        let message = P7Message(withName: "wired.account.list_groups", spec: spec)

        var values: [AccountSummary] = []

        for try await response in try connection.sendAndWaitMany(message) {
            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            if response.name == "wired.account.group_list" {
                values.append(parseGroupSummary(message: response))
            }
        }

        return values.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }

    private func readUser(name: String, connection: AsyncConnection) async throws -> AccountEditor {
        let message = P7Message(withName: "wired.account.read_user", spec: spec)
        message.addParameter(field: "wired.account.name", value: name)

        for try await response in try connection.sendAndWaitMany(message) {
            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            if response.name == "wired.account.user" {
                return parseUserEditor(message: response)
            }
        }

        throw NSError(domain: "Wired3.Accounts", code: 1, userInfo: [NSLocalizedDescriptionKey: "No wired.account.user response received"])
    }

    private func readGroup(name: String, connection: AsyncConnection) async throws -> AccountEditor {
        let message = P7Message(withName: "wired.account.read_group", spec: spec)
        message.addParameter(field: "wired.account.name", value: name)

        for try await response in try connection.sendAndWaitMany(message) {
            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            if response.name == "wired.account.group" {
                return parseGroupEditor(message: response)
            }
        }

        throw NSError(domain: "Wired3.Accounts", code: 2, userInfo: [NSLocalizedDescriptionKey: "No wired.account.group response received"])
    }

    private func editUser(_ editor: AccountEditor, connection: AsyncConnection) async throws {
        let message = P7Message(withName: "wired.account.edit_user", spec: spec)
        message.addParameter(field: "wired.account.name", value: editor.originalName)

        if editor.name != editor.originalName {
            message.addParameter(field: "wired.account.new_name", value: editor.name)
        }

        message.addParameter(field: "wired.account.full_name", value: editor.fullName)
        message.addParameter(field: "wired.account.comment", value: editor.comment)
        message.addParameter(field: "wired.account.group", value: editor.primaryGroup)
        message.addParameter(field: "wired.account.groups", value: editor.secondaryGroups)
        message.addParameter(field: "wired.account.password", value: passwordForAccountEdit(editor))
        if editor.canEditIdentity {
            let identity = editor.identity.trimmingCharacters(in: .whitespacesAndNewlines)
            if !identity.isEmpty {
                message.addParameter(field: "wired.account.identity", value: identity)
            }
        }

        for privilege in accountPrivilegesIncludingColorFromSpec() {
            guard let field = spec.fieldsByName[privilege] else { continue }
            switch field.type {
            case .bool:
                message.addParameter(field: privilege, value: editor.privilegesBool[privilege] ?? false)
            case .enum32, .uint32:
                message.addParameter(field: privilege, value: editor.privilegesUInt32[privilege] ?? 0)
            default:
                break
            }
        }

        let response = try await connection.sendAsync(message)

        if let response, response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }

    private func createUser(_ draft: AccountCreationDraft, connection: AsyncConnection) async throws {
        let message = P7Message(withName: "wired.account.create_user", spec: spec)
        message.addParameter(field: "wired.account.name", value: draft.trimmedName)
        message.addParameter(field: "wired.account.full_name", value: draft.trimmedFullName)
        message.addParameter(field: "wired.account.comment", value: draft.trimmedComment)
        message.addParameter(field: "wired.account.group", value: draft.trimmedPrimaryGroup)
        message.addParameter(field: "wired.account.groups", value: draft.secondaryGroups)
        message.addParameter(field: "wired.account.password", value: draft.password.sha256())

        let response = try await connection.sendAsync(message)

        if let response, response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }

    /// An empty field keeps the password: only an explicit removal leaves the account without one.
    private func passwordForAccountEdit(_ editor: AccountEditor) -> String {
        if editor.removesPassword {
            return "".sha256()
        }
        if !editor.newPassword.isEmpty {
            return editor.newPassword.sha256()
        }
        return editor.originalPassword.isEmpty ? "".sha256() : editor.originalPassword
    }

    private func editGroup(_ editor: AccountEditor, connection: AsyncConnection) async throws {
        let message = P7Message(withName: "wired.account.edit_group", spec: spec)
        message.addParameter(field: "wired.account.name", value: editor.originalName)

        if editor.name != editor.originalName {
            message.addParameter(field: "wired.account.new_name", value: editor.name)
        }

        message.addParameter(field: "wired.account.comment", value: editor.comment)

        for privilege in accountPrivilegesIncludingColorFromSpec() {
            guard let field = spec.fieldsByName[privilege] else { continue }
            switch field.type {
            case .bool:
                message.addParameter(field: privilege, value: editor.privilegesBool[privilege] ?? false)
            case .enum32, .uint32:
                message.addParameter(field: privilege, value: editor.privilegesUInt32[privilege] ?? 0)
            default:
                break
            }
        }

        let response = try await connection.sendAsync(message)

        if let response, response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }

    private func createGroup(_ draft: AccountCreationDraft, connection: AsyncConnection) async throws {
        let message = P7Message(withName: "wired.account.create_group", spec: spec)
        message.addParameter(field: "wired.account.name", value: draft.trimmedName)
        message.addParameter(field: "wired.account.comment", value: draft.trimmedComment)

        let response = try await connection.sendAsync(message)

        if let response, response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }

    private func deleteUser(named name: String, disconnectUsers: Bool, connection: AsyncConnection) async throws {
        let message = P7Message(withName: "wired.account.delete_user", spec: spec)
        message.addParameter(field: "wired.account.name", value: name)
        message.addParameter(field: "wired.account.disconnect_users", value: disconnectUsers)

        let response = try await connection.sendAsync(message)

        if let response, response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }

    private func deleteGroup(named name: String, connection: AsyncConnection) async throws {
        let message = P7Message(withName: "wired.account.delete_group", spec: spec)
        message.addParameter(field: "wired.account.name", value: name)

        let response = try await connection.sendAsync(message)

        if let response, response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }

    private func parseUserSummary(message: P7Message) -> AccountSummary {
        AccountSummary(
            type: .user,
            name: message.string(forField: "wired.account.name") ?? "",
            fullName: message.string(forField: "wired.account.full_name") ?? "",
            comment: message.string(forField: "wired.account.comment") ?? "",
            creationTime: message.date(forField: "wired.account.creation_time"),
            modificationTime: message.date(forField: "wired.account.modification_time"),
            loginTime: message.date(forField: "wired.account.login_time"),
            editedBy: message.string(forField: "wired.account.edited_by") ?? "",
            downloads: message.uint32(forField: "wired.account.downloads") ?? 0,
            uploads: message.uint32(forField: "wired.account.uploads") ?? 0,
            downloadTransferred: message.uint64(forField: "wired.account.download_transferred") ?? 0,
            uploadTransferred: message.uint64(forField: "wired.account.upload_transferred") ?? 0,
            color: message.enumeration(forField: "wired.account.color")
                ?? message.uint32(forField: "wired.account.color")
                ?? 0
        )
    }

    private func parseGroupSummary(message: P7Message) -> AccountSummary {
        AccountSummary(
            type: .group,
            name: message.string(forField: "wired.account.name") ?? "",
            fullName: "",
            comment: message.string(forField: "wired.account.comment") ?? "",
            creationTime: message.date(forField: "wired.account.creation_time"),
            modificationTime: message.date(forField: "wired.account.modification_time"),
            loginTime: nil,
            editedBy: message.string(forField: "wired.account.edited_by") ?? "",
            downloads: 0,
            uploads: 0,
            downloadTransferred: 0,
            uploadTransferred: 0,
            color: message.enumeration(forField: "wired.account.color")
                ?? message.uint32(forField: "wired.account.color")
                ?? 0
        )
    }

    private func parseUserEditor(message: P7Message) -> AccountEditor {
        var privilegesBool: [String: Bool] = [:]
        var privilegesUInt32: [String: UInt32] = [:]

        for privilege in accountPrivilegesIncludingColorFromSpec() {
            guard let field = spec.fieldsByName[privilege] else { continue }
            switch field.type {
            case .bool:
                privilegesBool[privilege] = message.bool(forField: privilege) ?? false
            case .enum32, .uint32:
                privilegesUInt32[privilege] = message.uint32(forField: privilege) ?? 0
            default:
                break
            }
        }

        return AccountEditor(
            type: .user,
            canEditIdentity: false,
            originalName: message.string(forField: "wired.account.name") ?? "",
            name: message.string(forField: "wired.account.name") ?? "",
            identity: message.string(forField: "wired.account.identity") ?? "",
            fullName: message.string(forField: "wired.account.full_name") ?? "",
            comment: message.string(forField: "wired.account.comment") ?? "",
            originalPassword: message.string(forField: "wired.account.password") ?? "",
            password: message.string(forField: "wired.account.password") ?? "",
            primaryGroup: message.string(forField: "wired.account.group") ?? "",
            secondaryGroups: message.stringList(forField: "wired.account.groups") ?? [],
            editedBy: message.string(forField: "wired.account.edited_by") ?? "",
            creationTime: message.date(forField: "wired.account.creation_time"),
            modificationTime: message.date(forField: "wired.account.modification_time"),
            loginTime: message.date(forField: "wired.account.login_time"),
            downloads: message.uint32(forField: "wired.account.downloads") ?? 0,
            uploads: message.uint32(forField: "wired.account.uploads") ?? 0,
            downloadTransferred: message.uint64(forField: "wired.account.download_transferred") ?? 0,
            uploadTransferred: message.uint64(forField: "wired.account.upload_transferred") ?? 0,
            privilegesBool: privilegesBool,
            privilegesUInt32: privilegesUInt32
        )
    }

    private func parseGroupEditor(message: P7Message) -> AccountEditor {
        var privilegesBool: [String: Bool] = [:]
        var privilegesUInt32: [String: UInt32] = [:]

        for privilege in accountPrivilegesIncludingColorFromSpec() {
            guard let field = spec.fieldsByName[privilege] else { continue }
            switch field.type {
            case .bool:
                privilegesBool[privilege] = message.bool(forField: privilege) ?? false
            case .enum32, .uint32:
                privilegesUInt32[privilege] = message.uint32(forField: privilege) ?? 0
            default:
                break
            }
        }

        return AccountEditor(
            type: .group,
            canEditIdentity: false,
            originalName: message.string(forField: "wired.account.name") ?? "",
            name: message.string(forField: "wired.account.name") ?? "",
            identity: "",
            fullName: "",
            comment: message.string(forField: "wired.account.comment") ?? "",
            originalPassword: "",
            password: "",
            primaryGroup: "",
            secondaryGroups: [],
            editedBy: message.string(forField: "wired.account.edited_by") ?? "",
            creationTime: message.date(forField: "wired.account.creation_time"),
            modificationTime: message.date(forField: "wired.account.modification_time"),
            loginTime: nil,
            downloads: 0,
            uploads: 0,
            downloadTransferred: 0,
            uploadTransferred: 0,
            privilegesBool: privilegesBool,
            privilegesUInt32: privilegesUInt32
        )
    }

    private func isServerError(_ error: Error, named expected: String) -> Bool {
        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            let name = (message.string(forField: "wired.error.string") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return name == expected.lowercased()
        }

        if let wiredError = error as? WiredError {
            return wiredError.message
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() == expected.lowercased()
        }

        return false
    }

    private func filter(for type: AccountType) -> AccountFilter {
        switch type {
        case .user:
            return .users
        case .group:
            return .groups
        }
    }
}

struct AccountsSettingsView: View {
    @StateObject private var viewModel = AccountsSettingsViewModel()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var creationDraft: AccountCreationDraft?
    @State private var accountPendingDeletion: AccountSummary?
    /// Chosen while changes were not saved: the administrator says what becomes of them first.
    @State private var pendingSelection: String??
    @State private var showsGroups = true
    @State private var showsUsers = true

    let runtime: ConnectionRuntime

    var body: some View {
        content
            .overlay {
                if isBusy {
                    ProgressView()
                }
            }
#if os(macOS)
            .toolbar { accountsToolbar }
#endif
            // Asked for once the account is known to have the right, given later perhaps: the server would only refuse.
            .task(id: runtime.hasPrivilege("wired.account.account.list_accounts")) {
                viewModel.configure(runtime: runtime)
                guard viewModel.canListAccounts else { return }
                await viewModel.loadAccountsIfNeeded()
                await viewModel.subscribeToAccountChangesIfNeeded()
            }
            .onDisappear {
                Task {
                    await viewModel.unsubscribeFromAccountChangesIfNeeded()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .wiredAccountAccountsChanged)) { notification in
                guard let runtimeID = notification.userInfo?["runtimeID"] as? UUID else { return }
                guard runtimeID == runtime.id else { return }

                Task {
                    await viewModel.reloadAccounts()
                }
            }
            .onChange(of: viewModel.selectedID) { _, _ in
                Task { await viewModel.readSelectedAccountIfNeeded() }
            }
            .errorAlert(error: Binding(
                get: { viewModel.error },
                set: { viewModel.error = $0 }
            ),
            source: "Accounts Settings",
            serverName: nil,
            connectionID: runtime.id)
            .confirmationDialog(
                String(format: NSLocalizedString("Save the changes to “%@”?", comment: ""), viewModel.editor?.originalName ?? ""),
                isPresented: Binding(get: { pendingSelection != nil }, set: { if !$0 { pendingSelection = nil } })
            ) {
                Button("Save") {
                    let next = pendingSelection ?? nil
                    pendingSelection = nil
                    Task {
                        if await viewModel.saveSelectedAccount() { viewModel.selectedID = next }
                    }
                }
                Button("Don't Save", role: .destructive) {
                    let next = pendingSelection ?? nil
                    pendingSelection = nil
                    viewModel.revert()
                    viewModel.selectedID = next
                }
                Button("Cancel", role: .cancel) { pendingSelection = nil }
            } message: {
                Text(viewModel.changes.map(\.text).joined(separator: "\n"))
            }
            .sheet(item: $creationDraft) { draft in
                AccountCreationSheet(initial: draft, groupNames: viewModel.groupNames,
                                     templates: viewModel.users + viewModel.groups) { createdDraft in
                    await viewModel.createAccount(from: createdDraft)
                } onDismiss: {
                    creationDraft = nil
                }
            }
            .alert(
                deletionAlertTitle,
                isPresented: Binding(
                    get: { accountPendingDeletion != nil },
                    set: { if !$0 { accountPendingDeletion = nil } }
                ),
                presenting: accountPendingDeletion
            ) { account in
                Button("Cancel", role: .cancel) {
                    accountPendingDeletion = nil
                }
                Button("Delete", role: .destructive) {
                    accountPendingDeletion = nil
                    Task {
                        await viewModel.deleteAccount(account)
                    }
                }
            } message: { account in
                Text(deletionAlertMessage(for: account))
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        HSplitView {
            accountSidebar
            .frame(minWidth: 222, idealWidth: 260, maxWidth: 320, maxHeight: .infinity, alignment: .topLeading)

            detailView
                .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .layoutPriority(1)
        }
        #else
        if horizontalSizeClass == .compact {
            NavigationStack {
                accountCompactList
                    .navigationTitle("Accounts")
            }
        } else {
            NavigationSplitView {
                accountSidebar
                    .navigationTitle("Accounts")
            } detail: {
                detailView
            }
        }
        #endif
    }

#if os(macOS)
    /// The actions on accounts, in the window toolbar.
    @ToolbarContentBuilder
    private var accountsToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Button {
                    creationDraft = AccountCreationDraft(type: .user)
                } label: {
                    Label("User", systemImage: "person.badge.plus")
                }
                .disabled(!viewModel.canCreateUsers || isBusy)

                Button {
                    creationDraft = AccountCreationDraft(type: .group)
                } label: {
                    Label("Group", systemImage: "person.3.sequence")
                }
                .disabled(!viewModel.canCreateGroups || isBusy)
            } label: {
                Label("New Account", systemImage: "plus")
            }
            .help("New Account")
            .disabled(!canCreateAccounts || isBusy)

            ToolbarAction("Delete Account", systemImage: "minus") {
                accountPendingDeletion = selectedAccount
            }
            .disabled(!canDeleteSelectedAccount || isBusy)

            ToolbarAction("Reload", systemImage: "arrow.clockwise") {
                Task { await viewModel.reloadAccounts() }
            }
            .disabled(isBusy || !viewModel.canListAccounts)
        }
    }
#endif

    /// Leaving an account with changes asks first what becomes of them.
    private var guardedSelection: Binding<String?> {
        Binding(
            get: { viewModel.selectedID },
            set: { next in
                guard next != viewModel.selectedID else { return }
                if viewModel.hasChanges {
                    pendingSelection = .some(next)
                } else {
                    viewModel.selectedID = next
                }
            }
        )
    }

    private var accountSidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Search the accounts", text: $viewModel.searchText)
                    .textFieldStyle(.roundedBorder)
                Menu {
                    Picker("Show", selection: $viewModel.selectedFilter) {
                        Text("Accounts and Groups").tag(AccountFilter.all)
                        Text("Accounts Only").tag(AccountFilter.users)
                        Text("Groups Only").tag(AccountFilter.groups)
                    }
                    .pickerStyle(.inline)
                    Picker("Sort", selection: $viewModel.sortsByLastLogin) {
                        Text("By Name").tag(false)
                        Text("Last Seen First").tag(true)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: isFiltered
                          ? "line.3.horizontal.decrease.circle.fill"
                          : "line.3.horizontal.decrease.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Show and sort")
            }
            .padding(10)

#if os(iOS)
            Picker("Type", selection: $viewModel.selectedFilter) {
                ForEach(AccountFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 8)
#endif

            Divider()

            // Accounts and groups apart, each with its number: no filter is needed to tell them.
            List(selection: guardedSelection) {
                let users = viewModel.filteredAccounts.filter { $0.type == .user }
                let groups = viewModel.filteredAccounts.filter { $0.type == .group }
                // The groups first: they are few, and would end far below a long list of accounts.
                if !groups.isEmpty {
                    Section(isExpanded: $showsGroups) {
                        ForEach(groups) { account in
                            accountRow(account)
                                .tag(account.id)
                                .listRowSeparator(.hidden)
                                .contextMenu { accountMenu(account) }
                        }
                    } header: {
                        sidebarHeader("Groups", count: groups.count)
                    }
                }
                if !users.isEmpty {
                    Section(isExpanded: $showsUsers) {
                        ForEach(users) { account in
                            accountRow(account)
                                .tag(account.id)
                                .listRowSeparator(.hidden)
                                .contextMenu { accountMenu(account) }
                        }
                    } header: {
                        sidebarHeader("Accounts", count: users.count)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .overlay {
                if viewModel.filteredAccounts.isEmpty, !viewModel.searchText.isEmpty {
                    ContentUnavailableView.search(text: viewModel.searchText)
                }
            }

#if os(iOS)
            HStack {
                Menu {
                    Button {
                        creationDraft = AccountCreationDraft(type: .user)
                    } label: {
                        Label("User", systemImage: "person.badge.plus")
                    }
                    .disabled(!viewModel.canCreateUsers || isBusy)

                    Button {
                        creationDraft = AccountCreationDraft(type: .group)
                    } label: {
                        Label("Group", systemImage: "person.3.sequence")
                    }
                    .disabled(!viewModel.canCreateGroups || isBusy)
                } label: {
                    Image(systemName: "plus")
                }
                .help("Add")
                .disabled(!canCreateAccounts || isBusy)

                Button {
                    accountPendingDeletion = selectedAccount
                } label: {
                    Image(systemName: "minus")
                }
                .help("Delete")
                .disabled(!canDeleteSelectedAccount || isBusy)

                Button {
                    Task { await viewModel.reloadAccounts() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Reload")
                .disabled(isBusy)

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
#endif
        }
    }

    #if os(iOS)
    private var accountCompactList: some View {
        VStack(spacing: 8) {
            Picker("Type", selection: $viewModel.selectedFilter) {
                ForEach(AccountFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 8)
            .padding(.top, 8)

            List(viewModel.filteredAccounts) { account in
                NavigationLink(value: account.id) {
                    accountRow(account)
                }
            }
            .listStyle(.inset)
            .navigationDestination(for: String.self) { accountID in
                detailView
                    .navigationTitle(accountName(for: accountID))
                    .navigationBarTitleDisplayMode(.inline)
                    .task(id: accountID) {
                        if viewModel.selectedID != accountID {
                            viewModel.selectedID = accountID
                        }
                        await viewModel.readSelectedAccountIfNeeded()
                    }
            }

            HStack {
                Menu {
                    Button {
                        creationDraft = AccountCreationDraft(type: .user)
                    } label: {
                        Label("User", systemImage: "person.badge.plus")
                    }
                    .disabled(!viewModel.canCreateUsers || isBusy)

                    Button {
                        creationDraft = AccountCreationDraft(type: .group)
                    } label: {
                        Label("Group", systemImage: "person.3.sequence")
                    }
                    .disabled(!viewModel.canCreateGroups || isBusy)
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(!canCreateAccounts || isBusy)

                Button {
                    accountPendingDeletion = selectedAccount
                } label: {
                    Label("Delete", systemImage: "minus")
                }
                .disabled(!canDeleteSelectedAccount || isBusy)

                Button {
                    Task { await viewModel.reloadAccounts() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .disabled(isBusy)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
    #endif

    private var isFiltered: Bool {
        viewModel.selectedFilter != .all || viewModel.sortsByLastLogin
    }

    private func sidebarHeader(_ title: LocalizedStringKey, count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
                .monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
    }

    private func accountRow(_ account: AccountSummary) -> some View {
        let isOwn = account.type == .user && account.name == viewModel.ownLogin
        return HStack(spacing: 10) {
            AccountAvatar(account: account)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if isOwn {
                        Text("you")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.tint.opacity(0.18)))
                    }
                }
                if let detail = rowDetail(account) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(minHeight: 34)
    }

    private func rowDetail(_ account: AccountSummary) -> String? {
        if account.type == .group {
            return account.comment.isEmpty ? nil : account.comment
        }
        var parts: [String] = []
        if !account.fullName.isEmpty { parts.append(account.fullName) }
        if let seen = account.loginTime, seen.timeIntervalSince1970 > 86_400 {
            parts.append(String(format: NSLocalizedString("seen %@", comment: "Last login, relative"),
                                seen.formatted(.relative(presentation: .named))))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func accountMenu(_ account: AccountSummary) -> some View {
        Button(account.type == .user ? "New Account Like This One…" : "New Group Like This One…") {
            var draft = AccountCreationDraft(type: account.type)
            draft.template = account
            if account.type == .user {
                draft.primaryGroup = ""
            }
            creationDraft = draft
        }
        .disabled(account.type == .user ? !viewModel.canCreateUsers : !viewModel.canCreateGroups)
        Divider()
        Button(account.type == .user ? "Delete Account…" : "Delete Group…", role: .destructive) {
            accountPendingDeletion = account
        }
        .disabled(account.type == .user ? !viewModel.canDeleteUsers : !viewModel.canDeleteGroups)
    }

    private func accountName(for id: String) -> String {
        viewModel.filteredAccounts.first(where: { $0.id == id })?.name ?? "Account"
    }

    private var selectedAccount: AccountSummary? {
        (viewModel.users + viewModel.groups).first(where: { $0.id == viewModel.selectedID })
    }

    private var canCreateAccounts: Bool {
        viewModel.canCreateUsers || viewModel.canCreateGroups
    }

    private var canDeleteSelectedAccount: Bool {
        guard let selectedAccount else { return false }

        switch selectedAccount.type {
        case .user:
            return viewModel.canDeleteUsers
        case .group:
            return viewModel.canDeleteGroups
        }
    }

    private var isBusy: Bool {
        viewModel.isLoading || viewModel.isSaving || viewModel.isMutating
    }

    private var deletionAlertTitle: String {
        String(format: NSLocalizedString("Delete “%@”?", comment: ""), accountPendingDeletion?.name ?? "")
    }

    private func deletionAlertMessage(for account: AccountSummary) -> String {
        switch account.type {
        case .user:
            return NSLocalizedString("Whoever is using this account is disconnected. This cannot be undone.", comment: "")
        case .group:
            return NSLocalizedString("Its members lose the permissions it gave them. This cannot be undone.", comment: "")
        }
    }

    @ViewBuilder
    private var detailView: some View {
        if !viewModel.canListAccounts {
            AccessDeniedView("Required permission: wired.account.account.list_accounts")
        } else if viewModel.filteredAccounts.isEmpty {
            ContentUnavailableView("No Accounts", systemImage: "person.2")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let editor = viewModel.editor {
            VStack(spacing: 0) {
                AccountHeader(editor: editor, isOwn: isOwn(editor), permissionCount: permissionCount(editor))
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 10)

                Picker("", selection: $viewModel.selectedDetailTab) {
                    ForEach(AccountDetailTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.bottom, 4)

                switch viewModel.selectedDetailTab {
                case .account:
                    AccountIdentityPane(editor: editorBinding(editor), groupNames: viewModel.groupNames,
                                        canEdit: canSave(editor: editor))
                case .permissions:
                    AccountPermissionsPane(
                        editor: editorBinding(editor),
                        original: viewModel.original,
                        canEdit: canSave(editor: editor),
                        canGive: viewModel.canGive,
                        givers: viewModel.givers,
                        groupLimit: viewModel.groupLimit,
                        unreadGroups: viewModel.unreadGroups
                    )
                }

                if viewModel.hasChanges {
                    AccountChangesBar(
                        changes: viewModel.changes,
                        isSaving: viewModel.isSaving,
                        canSave: canSave(editor: editor) && !editor.name.trimmingCharacters(in: .whitespaces).isEmpty,
                        onUndo: viewModel.undo,
                        onRevert: viewModel.revert,
                        onSave: { Task { await viewModel.saveSelectedAccount() } }
                    )
                }
            }
            .task(id: editor.primaryGroup + "|" + editor.secondaryGroups.joined(separator: ",")) {
                await viewModel.readGroupRightsIfNeeded()
            }
        } else {
            ContentUnavailableView("Select an Account", systemImage: "person.crop.square")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func editorBinding(_ shown: AccountEditor) -> Binding<AccountEditor> {
        Binding(
            get: { viewModel.editor ?? shown },
            set: { viewModel.editor = $0 }
        )
    }

    private func isOwn(_ editor: AccountEditor) -> Bool {
        editor.type == .user && editor.originalName == viewModel.ownLogin
    }

    /// What it really may do, by itself or through its groups.
    private func permissionCount(_ editor: AccountEditor) -> (given: Int, all: Int) {
        let keys = editor.privilegesBool.keys
        let given = keys.filter { editor.privilegesBool[$0] == true || !viewModel.givers(of: $0).isEmpty }.count
        return (given, keys.count)
    }

    private func canSave(editor: AccountEditor) -> Bool {
        if viewModel.isSaving {
            return false
        }

        switch editor.type {
        case .user:
            return viewModel.canEditUsers
        case .group:
            return viewModel.canEditGroups
        }
    }
}

enum PermissionCategory: String, CaseIterable, Hashable {
    case basic
    case chat
    case files
    case messages
    case transfers
    case boards
    case users
    case accounts
    case administration
    case tracker
    case limits
    case other

    static var displayOrder: [PermissionCategory] {
        [.basic, .chat, .files, .messages, .transfers, .boards, .users, .accounts, .administration, .tracker, .limits, .other]
    }

    var title: String {
        switch self {
        case .basic: return NSLocalizedString("Basic", comment: "")
        case .chat: return NSLocalizedString("Chat", comment: "")
        case .files: return NSLocalizedString("Files", comment: "")
        case .messages: return NSLocalizedString("Messages", comment: "")
        case .transfers: return NSLocalizedString("Transfers", comment: "")
        case .boards: return NSLocalizedString("Boards", comment: "")
        case .users: return NSLocalizedString("Users", comment: "")
        case .accounts: return NSLocalizedString("Accounts", comment: "")
        case .administration: return NSLocalizedString("Administration", comment: "")
        case .tracker: return NSLocalizedString("Tracker", comment: "")
        case .limits: return NSLocalizedString("Limits", comment: "")
        case .other: return NSLocalizedString("Other", comment: "")
        }
    }

    static func category(for key: String) -> PermissionCategory {
        if key == "wired.account.color" ||
            key == "wired.account.user.cannot_set_nick" ||
            key == "wired.account.user.get_info" {
            return .basic
        }

        // All wired.account.chat.* permissions live in the Chat category, except
        // kick_users which is a moderation action grouped with users below.
        if key.hasPrefix("wired.account.chat.") && key != "wired.account.chat.kick_users" {
            return .chat
        }

        if key.hasPrefix("wired.account.message.")
            || key == "wired.account.user.list_offline_users" {
            // list_offline_users belongs to the offline-messaging feature even though
            // its dotted name lives under wired.account.user.* — group it visually with
            // the other Messages privileges rather than under generic Users management.
            return .messages
        }

        if key.hasPrefix("wired.account.transfer.") {
            if key.hasSuffix("_limit") || key.hasSuffix("_speed_limit") {
                return .limits
            }
            return .transfers
        }

        if key == "wired.account.files" || key.hasPrefix("wired.account.file.") {
            if key.hasSuffix("_limit") {
                return .limits
            }
            return .files
        }

        if key.hasPrefix("wired.account.board.") {
            return .boards
        }

        if key.hasPrefix("wired.account.tracker.") {
            return .tracker
        }

        if key == "wired.account.chat.kick_users" ||
            key == "wired.account.user.disconnect_users" ||
            key == "wired.account.user.ban_users" ||
            key == "wired.account.user.cannot_be_disconnected" ||
            key == "wired.account.user.get_users" {
            return .users
        }

        if key.hasPrefix("wired.account.account.") {
            return .accounts
        }

        if key.hasPrefix("wired.account.log.") ||
            key.hasPrefix("wired.account.events.") ||
            key.hasPrefix("wired.account.settings.") ||
            key.hasPrefix("wired.account.banlist.") {
            return .administration
        }

        if key.hasSuffix("_limit") {
            return .limits
        }

        return .other
    }
}

enum WiredAccountColor: UInt32, CaseIterable, Identifiable {
    case black = 0
    case red = 1
    case orange = 2
    case green = 3
    case blue = 4
    case purple = 5

    var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .black: return NSLocalizedString("Black", comment: "")
        case .red: return NSLocalizedString("Red", comment: "")
        case .orange: return NSLocalizedString("Orange", comment: "")
        case .green: return NSLocalizedString("Green", comment: "")
        case .blue: return NSLocalizedString("Blue", comment: "")
        case .purple: return NSLocalizedString("Purple", comment: "")
        }
    }

    var color: Color {
        switch self {
        case .black: return .primary
        case .red: return .red
        case .orange: return .orange
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }
}

func accountSummaryColor(_ value: UInt32) -> Color {
    WiredAccountColor(rawValue: value)?.color ?? .primary
}

private struct AccountCreationSheet: View {
    let groupNames: [String]
    let templates: [AccountSummary]
    let onCreate: @MainActor (AccountCreationDraft) async -> Bool
    let onDismiss: () -> Void

    @State private var draft: AccountCreationDraft
    @State private var isSaving = false

    init(
        initial: AccountCreationDraft,
        groupNames: [String],
        templates: [AccountSummary],
        onCreate: @escaping @MainActor (AccountCreationDraft) async -> Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.groupNames = groupNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.templates = templates
        self.onCreate = onCreate
        self.onDismiss = onDismiss
        _draft = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.type == .user ? "New Account" : "New Group")
                .font(.title3.weight(.semibold))
                .padding([.horizontal, .top], 20)

            Form {
                Picker("Kind", selection: $draft.type) {
                    ForEach(AccountType.allCases) { type in
                        Text(type.title).tag(type)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: draft.type) { _, _ in draft.template = nil }

                TextField("Login", text: $draft.name, prompt: Text(draft.type == .user ? "Used to connect" : "Name of the group"))

                if draft.type == .user {
                    TextField("Full Name", text: $draft.fullName, prompt: Text("Optional"))
                    SecureField("Password", text: $draft.password)

                    Picker("Main Group", selection: $draft.primaryGroup) {
                        Text("None").tag("")
                        ForEach(groupNames, id: \.self) { Text($0).tag($0) }
                    }
                }

                Picker("Permissions", selection: $draft.template) {
                    Text(draft.type == .user ? "Only those of its groups" : "None").tag(AccountSummary?.none)
                    ForEach(templates.filter { $0.type == draft.type }) { account in
                        Text(String(format: NSLocalizedString("Same as “%@”", comment: ""), account.name)).tag(Optional(account))
                    }
                }

                TextField("Comment", text: $draft.comment, prompt: Text("Only administrators see it"), axis: .vertical)
                    .lineLimit(2...4)
            }
            .formStyle(.grouped)

            Text(helpText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)

            HStack {
                Spacer()
                Button("Cancel") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button("Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate || isSaving)
            }
            .padding(20)
        }
        .frame(minWidth: 460)
    }

    private var helpText: String {
        if draft.type == .group {
            return NSLocalizedString("A group gathers permissions: every account in it gets them. Change a group and all its members change.", comment: "")
        }
        return NSLocalizedString("An account has its own permissions and those of all its groups. You can change them once it is created.", comment: "")
    }

    private var canCreate: Bool {
        guard !draft.trimmedName.isEmpty else { return false }
        return draft.type == .group || !draft.password.isEmpty
    }

    private func create() {
        guard canCreate else { return }

        isSaving = true

        Task {
            let didCreate = await onCreate(draft)

            await MainActor.run {
                isSaving = false
                if didCreate {
                    onDismiss()
                }
            }
        }
    }
}

/// An account by its initials in its colour; a group by its sign.
struct AccountAvatar: View {
    let type: AccountType
    let name: String
    let fullName: String
    let color: UInt32
    var size: CGFloat = 28

    init(account: AccountSummary, size: CGFloat = 28) {
        (type, name, fullName, color, self.size) = (account.type, account.name, account.fullName, account.color, size)
    }

    init(editor: AccountEditor, size: CGFloat) {
        (type, name, fullName, color, self.size) = (editor.type, editor.originalName, editor.fullName,
                                                     editor.privilegesUInt32[PermissionInfo.colorKey] ?? 0, size)
    }

    var body: some View {
        let tint = color == 0 ? Color.gray : accountSummaryColor(color)
        ZStack {
            if type == .group {
                RoundedRectangle(cornerRadius: size / 4, style: .continuous)
                    .fill(tint.gradient)
                Image(systemName: "person.3.fill")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                Circle()
                    .fill(tint.gradient)
                Text(initials)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var initials: String {
        let source = fullName.isEmpty ? name : fullName
        let words = source.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" || $0 == "-" })
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(source.prefix(2))
        return String(letters).uppercased()
    }
}
