//
//  AccountDetailPanes.swift
//  Wired 3
//
//  The parts of an account being edited: who it is, what it may do, and what saving will change.
//

import SwiftUI
import WiredSwift

extension View {
    /// A check box on the Mac, the platform's own switch elsewhere.
    @ViewBuilder
    func checkboxOnMac() -> some View {
#if os(macOS)
        toggleStyle(.checkbox)
#else
        self
#endif
    }
}

/// A dot of colour for a menu: menus draw symbols in one tone, so the dot is a picture of its own.
enum ColorSwatch {
    /// No colour: the default one, drawn as a ring.
    static func image(_ color: Color?) -> Image {
#if os(macOS)
        let size = NSSize(width: 12, height: 12)
        let picture = NSImage(size: size, flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            if let color {
                NSColor(color).setFill()
                dot.fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                dot.lineWidth = 1.5
                dot.stroke()
            }
            return true
        }
        picture.isTemplate = false
        return Image(nsImage: picture)
#else
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12))
        let picture = renderer.image { context in
            let rect = CGRect(x: 1, y: 1, width: 10, height: 10)
            if let color {
                UIColor(color).setFill()
                context.cgContext.fillEllipse(in: rect)
            } else {
                UIColor.secondaryLabel.setStroke()
                context.cgContext.setLineWidth(1.5)
                context.cgContext.strokeEllipse(in: rect)
            }
        }
        return Image(uiImage: picture.withRenderingMode(.alwaysOriginal))
#endif
    }
}

// MARK: - Header

struct AccountHeader: View {
    let editor: AccountEditor
    let isOwn: Bool
    let permissionCount: (given: Int, all: Int)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                AccountAvatar(editor: editor, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(editor.originalName)
                        .font(.title2.weight(.semibold))
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if isOwn {
                Label("This is the account you are using: a permission you take away here is lost at once.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if editor.type == .group {
            parts.append(NSLocalizedString("Group", comment: ""))
        } else {
            if !editor.fullName.isEmpty { parts.append(editor.fullName) }
            if !editor.primaryGroup.isEmpty {
                parts.append(String(format: NSLocalizedString("Group: %@", comment: ""), editor.primaryGroup))
            }
        }
        parts.append(String(format: NSLocalizedString("%lld of %lld permissions", comment: ""),
                            Int64(permissionCount.given), Int64(permissionCount.all)))
        return parts.joined(separator: " · ")
    }
}

// MARK: - Identity

struct AccountIdentityPane: View {
    @Binding var editor: AccountEditor
    let groupNames: [String]
    let canEdit: Bool

    @State private var confirmsRemoval = false

    var body: some View {
        Form {
            Section("Identity") {
                TextField("Login", text: $editor.name)
                if editor.type == .user {
                    TextField("Full Name", text: $editor.fullName)
                    if !editor.identity.isEmpty {
                        LabeledContent("Identity") {
                            Text(editor.identity)
                                .textSelection(.enabled)
                                .font(.system(.body, design: .monospaced))
                        }
                    }
                }
                Picker("Colour of the Name", selection: colorBinding) {
                    ForEach(WiredAccountColor.allCases) { option in
                        Label {
                            Text(AccountColorName.title(option.rawValue))
                        } icon: {
                            ColorSwatch.image(option == .black ? nil : option.color)
                        }
                        .tag(option.rawValue)
                    }
                }
                TextField("Comment", text: $editor.comment, prompt: Text("Only administrators see it"), axis: .vertical)
                    .lineLimit(2...5)
            }

            if editor.type == .user {
                passwordSection
                groupsSection
            }

            activitySection
        }
        .formStyle(.grouped)
        .disabled(!canEdit)
    }

    private var colorBinding: Binding<UInt32> {
        Binding(
            get: { editor.privilegesUInt32[PermissionInfo.colorKey] ?? 0 },
            set: { editor.privilegesUInt32[PermissionInfo.colorKey] = $0 }
        )
    }

    @ViewBuilder
    private var passwordSection: some View {
        Section {
            if editor.removesPassword {
                Label("The password will be removed when you save.", systemImage: "lock.open.fill")
                    .foregroundStyle(.orange)
                Button("Keep the Password") { editor.removesPassword = false }
            } else {
                SecureField("New Password", text: $editor.newPassword, prompt: Text("Empty: it stays the same"))
                if editor.hasPassword {
                    Button("Remove the Password…", role: .destructive) { confirmsRemoval = true }
                        .confirmationDialog("Remove the password?", isPresented: $confirmsRemoval) {
                            Button("Remove the Password", role: .destructive) {
                                editor.newPassword = ""
                                editor.removesPassword = true
                            }
                        } message: {
                            Text("Anyone who knows the login will be able to connect with this account.")
                        }
                }
            }
        } header: {
            Text("Password")
        } footer: {
            if !editor.hasPassword, editor.newPassword.isEmpty {
                Label("This account has no password: anyone who knows the login can connect.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var groupsSection: some View {
        Section {
            Picker("Main Group", selection: $editor.primaryGroup) {
                Text("None").tag("")
                ForEach(allGroups, id: \.self) { Text($0).tag($0) }
            }
            if !otherGroups.isEmpty {
                LabeledContent("Also a Member Of") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(otherGroups, id: \.self) { group in
                            Toggle(group, isOn: membership(of: group))
                                .checkboxOnMac()
                        }
                    }
                }
            }
        } header: {
            Text("Groups")
        } footer: {
            Text("An account has its own permissions and those of all its groups. To take away one that a group gives, change the group.")
        }
    }

    private var allGroups: [String] {
        var names = groupNames
        for group in [editor.primaryGroup] + editor.secondaryGroups where !group.isEmpty && !names.contains(group) {
            names.append(group)
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var otherGroups: [String] {
        allGroups.filter { $0 != editor.primaryGroup }
    }

    private func membership(of group: String) -> Binding<Bool> {
        Binding(
            get: { editor.secondaryGroups.contains(group) },
            set: { isIn in
                if isIn {
                    if !editor.secondaryGroups.contains(group) { editor.secondaryGroups.append(group) }
                } else {
                    editor.secondaryGroups.removeAll { $0 == group }
                }
            }
        )
    }

    @ViewBuilder
    private var activitySection: some View {
        Section("Activity") {
            LabeledContent("Created", value: Self.date(editor.creationTime, unknown: "Unknown"))
            LabeledContent("Changed") {
                if editor.editedBy.isEmpty {
                    Text(Self.date(editor.modificationTime, unknown: "Unknown"))
                } else {
                    Text(String(format: NSLocalizedString("%@ by %@", comment: "A date, by whom"),
                                Self.date(editor.modificationTime, unknown: "Unknown"), editor.editedBy))
                }
            }
            if editor.type == .user {
                LabeledContent("Last Login", value: Self.date(editor.loginTime))
                LabeledContent("Downloads", value: Self.transfers(editor.downloads, editor.downloadTransferred))
                LabeledContent("Uploads", value: Self.transfers(editor.uploads, editor.uploadTransferred))
            }
        }
    }

    // A server that never recorded the date sends the start of 1970.
    static func date(_ value: Date?, unknown: String = "Never") -> String {
        guard let value, value.timeIntervalSince1970 > 86_400 else { return NSLocalizedString(unknown, comment: "") }
        return value.formatted(date: .abbreviated, time: .shortened)
    }

    private static func transfers(_ count: UInt32, _ bytes: UInt64) -> String {
        String(format: NSLocalizedString("%lld completed, %@ transferred", comment: ""), Int64(count),
               ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
    }
}

// MARK: - Permissions

struct AccountPermissionsPane: View {
    @Binding var editor: AccountEditor
    let original: AccountEditor?
    let canEdit: Bool
    let canGive: (String) -> Bool
    let givers: (String) -> [String]
    let groupLimit: (String) -> (group: String, value: UInt32)?
    let unreadGroups: Set<String>

    @State private var searchText = ""
    @State private var showsOnlyGiven = false

    private var categories: [(PermissionCategory, [String])] {
        var buckets: [PermissionCategory: [String]] = [:]
        for key in accountPrivilegesIncludingColorFromSpec() where key != PermissionInfo.colorKey {
            guard let field = spec.fieldsByName[key], [.bool, .enum32, .uint32].contains(field.type) else { continue }
            guard PermissionInfo.matches(key, words: searchText) else { continue }
            if showsOnlyGiven, !isGiven(key) { continue }
            buckets[PermissionCategory.category(for: key), default: []].append(key)
        }
        return PermissionCategory.displayOrder.compactMap { category in
            guard let keys = buckets[category], !keys.isEmpty else { return nil }
            return (category, keys.sorted { PermissionInfo.title($0).localizedStandardCompare(PermissionInfo.title($1)) == .orderedAscending })
        }
    }

    private func isGiven(_ key: String) -> Bool {
        if PermissionInfo.isLimit(key) { return (editor.privilegesUInt32[key] ?? 0) > 0 || groupLimit(key) != nil }
        return editor.privilegesBool[key] == true || !givers(key).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Search the permissions", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                Toggle("Only what it may do", isOn: $showsOnlyGiven)
                    .checkboxOnMac()
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)

            if !unreadGroups.isEmpty {
                Label(String(format: NSLocalizedString("What these groups give could not be read: %@", comment: ""),
                             unreadGroups.sorted().joined(separator: ", ")), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
            }

            if categories.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    ForEach(categories, id: \.0) { category, keys in
                        Section {
                            ForEach(keys, id: \.self) { key in
                                if PermissionInfo.isLimit(key) {
                                    limitRow(key)
                                } else {
                                    permissionRow(key)
                                }
                            }
                        } header: {
                            sectionHeader(category, keys: keys)
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
    }

    private func sectionHeader(_ category: PermissionCategory, keys: [String]) -> some View {
        let switches = keys.filter { !PermissionInfo.isLimit($0) }
        let given = switches.filter(isGiven).count
        return HStack {
            Text(category.title)
            if !switches.isEmpty {
                Text("\(given)/\(switches.count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Allow All") { set(switches, true) }
                    Button("Allow None") { set(switches, false) }
                    if let original {
                        Button("As Saved") {
                            for key in switches { editor.privilegesBool[key] = original.privilegesBool[key] }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!canEdit)
                .help("Change the whole category")
            }
        }
    }

    private func set(_ keys: [String], _ value: Bool) {
        for key in keys where canGive(key) || !value {
            editor.privilegesBool[key] = value
        }
    }

    private func permissionRow(_ key: String) -> some View {
        let groups = givers(key)
        let isOn = editor.privilegesBool[key] ?? false
        let changed = original.map { ($0.privilegesBool[key] ?? false) != isOn } ?? false
        let mayGive = canGive(key)
        return Toggle(isOn: Binding(get: { isOn }, set: { editor.privilegesBool[key] = $0 })) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(PermissionInfo.title(key))
                        .fontWeight(changed ? .semibold : .regular)
                    if let risk = PermissionInfo.risk(key) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                            .help(risk.text)
                            .accessibilityLabel(risk.text)
                    }
                    if changed {
                        Text("Changed")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    }
                }
                if let help = PermissionInfo.help(key) {
                    Text(help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !groups.isEmpty {
                    Label(String(format: NSLocalizedString("Given by the group %@", comment: ""), groups.joined(separator: ", ")),
                          systemImage: "person.3.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                if !mayGive, !isOn {
                    Text("You can only give the permissions you hold yourself.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
        .disabled(!canEdit || (!mayGive && !isOn))
        .help(PermissionInfo.shortName(key))
    }

    private func limitRow(_ key: String) -> some View {
        let value = editor.privilegesUInt32[key] ?? 0
        let changed = original.map { ($0.privilegesUInt32[key] ?? 0) != value } ?? false
        return LabeledContent {
            HStack(spacing: 6) {
                TextField("", value: limitBinding(key), format: .number, prompt: Text("no limit"))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .labelsHidden()
                if SpeedLimit.isSpeedLimit(key) {
                    Text("KB/s").foregroundStyle(.secondary)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(PermissionInfo.title(key))
                    .fontWeight(changed ? .semibold : .regular)
                if let help = PermissionInfo.help(key) {
                    Text(help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let stricter = groupLimit(key) {
                    Label(String(format: NSLocalizedString("The group %@ sets %@: the strictest applies.", comment: ""),
                                 stricter.group, AccountChange.limitText(key, stricter.value)), systemImage: "person.3.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            }
        }
        .disabled(!canEdit)
        .help(PermissionInfo.shortName(key))
    }

    private func limitBinding(_ key: String) -> Binding<Int> {
        Binding(
            get: {
                let raw = editor.privilegesUInt32[key] ?? 0
                return SpeedLimit.isSpeedLimit(key) ? SpeedLimit(bytesPerSecond: raw).kilobytesPerSecond : Int(raw)
            },
            set: { newValue in
                if SpeedLimit.isSpeedLimit(key) {
                    var limit = SpeedLimit(bytesPerSecond: editor.privilegesUInt32[key] ?? 0)
                    limit.kilobytesPerSecond = newValue
                    editor.privilegesUInt32[key] = limit.bytesPerSecond
                } else {
                    editor.privilegesUInt32[key] = UInt32(clamping: max(0, newValue))
                }
            }
        )
    }
}

// MARK: - What saving will change

struct AccountChangesBar: View {
    let changes: [AccountChange]
    let isSaving: Bool
    let canSave: Bool
    let onUndo: (AccountChange) -> Void
    let onRevert: () -> Void
    let onSave: () -> Void

    @State private var showsChanges = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                showsChanges.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: changes.contains(where: \.isRisky) ? "exclamationmark.shield.fill" : "pencil.circle.fill")
                        .foregroundStyle(changes.contains(where: \.isRisky) ? Color.orange : Color.accentColor)
                    Text(summary)
                    Image(systemName: "chevron.up")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("See what will be saved")
            .popover(isPresented: $showsChanges, arrowEdge: .top) {
                changeList
            }

            Spacer()

            Button("Revert", action: onRevert)
                .disabled(isSaving)
            Button("Save", action: onSave)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!canSave || isSaving)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var summary: String {
        changes.count == 1
            ? NSLocalizedString("1 change to save", comment: "")
            : String(format: NSLocalizedString("%lld changes to save", comment: ""), Int64(changes.count))
    }

    private var changeList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What will be saved")
                .font(.headline)
            ForEach(changes) { change in
                HStack(spacing: 8) {
                    if change.isRisky {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                    }
                    Text(change.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button {
                        onUndo(change)
                        if changes.count <= 1 { showsChanges = false }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .help("Put back as it was")
                }
            }
        }
        .padding(14)
        .frame(minWidth: 320, maxWidth: 440)
    }
}
