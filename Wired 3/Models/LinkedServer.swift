//
//  LinkedServer.swift
//  Wired 3
//
//  Another Wired server the administrators have linked with this one, and the invitations that
//  link them.
//

import Foundation
import WiredSwift

struct LinkedServer: Identifiable, Equatable {
    enum State: UInt32 {
        case connected, unreachable, refused, identityChanged
    }

    let id: String
    let name: String
    let address: String
    let state: State
    /// What it shares is shown to the users of this server.
    let isShown: Bool
    /// How many boards it shares, sub-boards included.
    let offered: Int
    /// The boards of this server shared with it, those that were ticked.
    let sharedBoards: [String]
    /// The boards it shares, without their sub-boards.
    let offeredBoards: [String]
    /// The public chats of this server shared with it, and those it shares.
    let sharedChats: [String]
    let offeredChats: [String]
    /// The paths of the folders of this server shared with it, and the names of those it shares.
    let sharedFolders: [String]
    let offeredFolders: [String]
    let offeredFolderCount: Int

    init?(_ message: P7Message) {
        guard let id = message.uuid(forField: "wired.federation.link"),
              let name = message.string(forField: "wired.federation.name"),
              let address = message.string(forField: "wired.federation.address") else { return nil }
        self.id = id.uppercased()
        self.name = name
        self.address = address
        let state = message.enumeration(forField: "wired.federation.state") ?? message.uint32(forField: "wired.federation.state")
        self.state = state.flatMap(State.init(rawValue:)) ?? .unreachable
        isShown = message.bool(forField: "wired.federation.shown") ?? false
        offered = Int(message.uint32(forField: "wired.federation.offered") ?? 0)
        sharedBoards = (message.stringList(forField: "wired.federation.shared_boards") ?? []).filter { !$0.isEmpty }
        offeredBoards = (message.stringList(forField: "wired.federation.offered_boards") ?? []).filter { !$0.isEmpty }
        sharedChats = (message.stringList(forField: "wired.federation.shared_chats") ?? []).filter { !$0.isEmpty }
        offeredChats = (message.stringList(forField: "wired.federation.offered_chats") ?? []).filter { !$0.isEmpty }
        sharedFolders = (message.stringList(forField: "wired.federation.shared_folders") ?? []).filter { !$0.isEmpty }
        offeredFolders = (message.stringList(forField: "wired.federation.offered_folders") ?? []).filter { !$0.isEmpty }
        offeredFolderCount = Int(message.uint32(forField: "wired.federation.offered_folder_count") ?? 0)
    }

    /// It shares something nobody here sees yet: the administrator who invited it has to show them once.
    var waitsToBeShown: Bool { !isShown && (offered > 0 || !offeredChats.isEmpty || offeredFolderCount > 0) }

    /// The board above `path` through which it already reads it, when there is one.
    func boardSharing(_ path: String) -> String? {
        sharedBoards.filter { path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    func folderSharing(_ path: String) -> String? {
        sharedFolders.filter { path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    /// The servers that have just accepted an invitation of this one: it goes as the link comes. The
    /// side that accepts uses none of its own; nothing is said of the links found when connecting.
    static func justAccepted(before: [LinkedServer]?, after: [LinkedServer], usedInvitation: Bool) -> [LinkedServer] {
        guard let before, usedInvitation else { return [] }
        let known = Set(before.map(\.id))
        return after.filter { !known.contains($0.id) }
    }
}

struct PendingInvitation: Identifiable, Equatable {
    let id: String
    let address: String
    let created: Date
    let expires: Date

    init?(_ message: P7Message) {
        guard let id = message.uuid(forField: "wired.federation.invitation"),
              let address = message.string(forField: "wired.federation.address"),
              let created = message.date(forField: "wired.federation.created"),
              let expires = message.date(forField: "wired.federation.expires") else { return nil }
        self.id = id.uppercased()
        self.address = address
        self.created = created
        self.expires = expires
    }
}

/// An invitation just created. Its code is a secret the server gives once: it is only ever shown.
struct NewInvitation: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let code: String
    let url: String

    init?(_ message: P7Message) {
        guard let code = message.string(forField: "wired.federation.code"),
              let url = message.string(forField: "wired.federation.url") else { return nil }
        self.code = code
        self.url = url
    }

    var description: String { "NewInvitation" }
    var debugDescription: String { description }
}

/// Why something about linked servers failed, and what to do about it.
enum LinkedServerError: UInt32, Error, CaseIterable {
    case invitationInvalid = 28, invitationUsed, invitationExpired, invitationCancelled
    case linkNotFound, unreachable, callbackFailed, identityMismatch, serverTooOld
    case busy = 37

    init?(_ message: P7Message) {
        guard message.name == "wired.error",
              let code = message.enumeration(forField: "wired.error") ?? message.uint32(forField: "wired.error") else { return nil }
        self.init(rawValue: code)
    }

    init?(_ error: Error) {
        if let error = error as? LinkedServerError {
            self = error
        } else if case AsyncConnectionError.serverError(let message) = error {
            self.init(message)
        } else {
            return nil
        }
    }

    /// - Parameters:
    ///   - invitation: The one that was accepted.
    ///   - ownAddress: The address given for this server.
    func sentence(for invitation: ServerInvitation, ownAddress: String) -> String {
        let name = invitation.serverName, address = invitation.address.description
        switch self {
        case .invitationInvalid:
            return String(format: String(localized: "%@ does not know this invitation. Ask its administrator for another one."), name)
        case .invitationUsed:
            return String(format: String(localized: """
                This invitation has already been used. If it was not by you, tell the administrator of %@. Ask for another \
                one.
                """), name)
        case .invitationExpired:
            return String(format: String(localized: "This invitation has expired. Ask the administrator of %@ for another one."), name)
        case .invitationCancelled:
            return String(format: String(localized: "This invitation was cancelled. Ask the administrator of %@ for another one."), name)
        case .linkNotFound:
            return String(localized: "This server is no longer linked.")
        case .unreachable:
            return String(format: String(localized: """
                %1$@ does not answer at %2$@. Try again later, or check this address with its administrator.
                """), name, address)
        case .callbackFailed:
            return String(format: String(localized: """
                %1$@ could not reach this server at %2$@. Check the address and the port forwarding, then try again.
                """), name, ownAddress)
        case .identityMismatch:
            return String(format: String(localized: "Another server answers at %1$@. Check with the administrator of %2$@ before going on."), address, name)
        case .serverTooOld:
            return String(format: String(localized: "%@ must first be updated to Wired 3.6 or later."), name)
        case .busy:
            return String(localized: "Too much was sent at once. Try again in a minute.")
        }
    }
}

/// `wired3://host:port/?invite=…`: an invitation, never an address to connect to.
enum InvitationLink {
    static func isInvitation(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "wired3" || scheme == "wired" else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.contains { $0.name.lowercased() == "invite" }
    }
}

extension ServerInvitation {
    /// What to call the server that invites: a link may have lost its name.
    var serverName: String { name.isEmpty ? address.description : name }
}

extension ServerAddress {
    /// It means nothing outside this Mac or this network.
    var isLocal: Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else {
            return !host.contains(".") || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa")
        }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254), (0, _): return true
        case (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }
}

/// Who wrote something, when it comes from a linked server: « Paul · The Workshop ».
enum LinkedAuthor {
    static func name(_ nick: String, from server: String?) -> String {
        guard let server else { return nick }
        // Only a reply by somebody hidden is known of the thread.
        return nick.isEmpty ? server : "\(nick) · \(server)"
    }
}
