//
//  ServerEventText.swift
//  Wired 3
//
//  What an event of the server says, in the language of the application: the library words it
//  in English only.
//

import Foundation
import WiredSwift

extension WiredServerEvent {
    /// Events that only say someone looked at something: shown only on request, they would drown
    /// what happened.
    static let consultations: Set<WiredServerEvent> = [
        .accountListedGroups, .accountListedUsers, .accountReadGroup, .accountReadUser, .banlistGotBans,
        .boardGotBoardInfo, .boardGotBoards, .boardGotThread, .boardGotThreads, .boardSearched, .eventsGotEvents,
        .fileGotInfo, .fileListedDirectory, .filePreviewedFile, .fileSearched, .logGotLog, .settingsGotSettings,
        .trackerGotCategories, .trackerGotServers, .userGotInfo, .userGotUsers
    ]

    var isConsultation: Bool { Self.consultations.contains(self) }

    // TODO: one case per event of the protocol, as in the library; split by category if it grows further.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func localizedMessage(parameters: [String]) -> String {
        switch self {
        case .userLoggedIn:
            guard parameters.count >= 2 else { return NSLocalizedString("Logged in", comment: "Event") }
            return String(format: NSLocalizedString("Logged in with %1$@ on %2$@", comment: "Event"), parameters[0], parameters[1])
        case .userLoginFailed:
            return NSLocalizedString("Login failed", comment: "Event")
        case .userLoggedOut:
            return NSLocalizedString("Logged out", comment: "Event")
        case .userChangedNick:
            guard parameters.count >= 2 else { return NSLocalizedString("Changed nick", comment: "Event") }
            return String(format: NSLocalizedString("Changed nick from “%1$@” to “%2$@”", comment: "Event"), parameters[0], parameters[1])
        case .userGotInfo:
            guard parameters.count >= 1 else { return NSLocalizedString("Looked at a user's information", comment: "Event") }
            return String(format: NSLocalizedString("Looked at the information of “%1$@”", comment: "Event"), parameters[0])
        case .userDisconnectedUser:
            guard parameters.count >= 1 else { return NSLocalizedString("Disconnected a user", comment: "Event") }
            return String(format: NSLocalizedString("Disconnected “%1$@”", comment: "Event"), parameters[0])
        case .userBannedUser:
            guard parameters.count >= 1 else { return NSLocalizedString("Banned a user", comment: "Event") }
            return String(format: NSLocalizedString("Banned “%1$@”", comment: "Event"), parameters[0])
        case .userGotUsers:
            return NSLocalizedString("Looked at the monitor", comment: "Event")
        case .fileListedDirectory:
            guard parameters.count >= 1 else { return NSLocalizedString("Opened a folder", comment: "Event") }
            return String(format: NSLocalizedString("Opened the folder %1$@", comment: "Event"), parameters[0])
        case .fileGotInfo:
            guard parameters.count >= 1 else { return NSLocalizedString("Looked at a file's information", comment: "Event") }
            return String(format: NSLocalizedString("Looked at the information of %1$@", comment: "Event"), parameters[0])
        case .fileMoved:
            guard parameters.count >= 2 else { return NSLocalizedString("Moved a file", comment: "Event") }
            return String(format: NSLocalizedString("Moved %1$@ to %2$@", comment: "Event"), parameters[0], parameters[1])
        case .fileLinked:
            guard parameters.count >= 2 else { return NSLocalizedString("Linked a file", comment: "Event") }
            return String(format: NSLocalizedString("Linked %1$@ to %2$@", comment: "Event"), parameters[0], parameters[1])
        case .fileSetType:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed a folder's type", comment: "Event") }
            return String(format: NSLocalizedString("Changed the type of %1$@", comment: "Event"), parameters[0])
        case .fileSetComment:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed a comment", comment: "Event") }
            return String(format: NSLocalizedString("Changed the comment of %1$@", comment: "Event"), parameters[0])
        case .fileSetExecutable:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed an executable mode", comment: "Event") }
            return String(format: NSLocalizedString("Changed whether %1$@ is executable", comment: "Event"), parameters[0])
        case .fileSetPermissions:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed permissions", comment: "Event") }
            return String(format: NSLocalizedString("Changed the permissions of %1$@", comment: "Event"), parameters[0])
        case .fileSetLabel:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed a label", comment: "Event") }
            return String(format: NSLocalizedString("Changed the label of %1$@", comment: "Event"), parameters[0])
        case .fileDeleted:
            guard parameters.count >= 1 else { return NSLocalizedString("Deleted a file", comment: "Event") }
            return String(format: NSLocalizedString("Deleted %1$@", comment: "Event"), parameters[0])
        case .fileCreatedDirectory:
            guard parameters.count >= 1 else { return NSLocalizedString("Created a folder", comment: "Event") }
            return String(format: NSLocalizedString("Created the folder %1$@", comment: "Event"), parameters[0])
        case .fileSearched:
            guard parameters.count >= 1 else { return NSLocalizedString("Searched files", comment: "Event") }
            return String(format: NSLocalizedString("Searched files for “%1$@”", comment: "Event"), parameters[0])
        case .filePreviewedFile:
            guard parameters.count >= 1 else { return NSLocalizedString("Previewed a file", comment: "Event") }
            return String(format: NSLocalizedString("Previewed %1$@", comment: "Event"), parameters[0])
        case .accountChangedPassword:
            return NSLocalizedString("Changed their password", comment: "Event")
        case .accountListedUsers:
            return NSLocalizedString("Looked at the list of users", comment: "Event")
        case .accountListedGroups:
            return NSLocalizedString("Looked at the list of groups", comment: "Event")
        case .accountReadUser:
            guard parameters.count >= 1 else { return NSLocalizedString("Opened an account", comment: "Event") }
            return String(format: NSLocalizedString("Opened the account “%1$@”", comment: "Event"), parameters[0])
        case .accountReadGroup:
            guard parameters.count >= 1 else { return NSLocalizedString("Opened a group", comment: "Event") }
            return String(format: NSLocalizedString("Opened the group “%1$@”", comment: "Event"), parameters[0])
        case .accountCreatedUser:
            guard parameters.count >= 1 else { return NSLocalizedString("Created an account", comment: "Event") }
            return String(format: NSLocalizedString("Created the account “%1$@”", comment: "Event"), parameters[0])
        case .accountCreatedGroup:
            guard parameters.count >= 1 else { return NSLocalizedString("Created a group", comment: "Event") }
            return String(format: NSLocalizedString("Created the group “%1$@”", comment: "Event"), parameters[0])
        case .accountEditedUser:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed an account", comment: "Event") }
            return String(format: NSLocalizedString("Changed the account “%1$@”", comment: "Event"), parameters[0])
        case .accountEditedGroup:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed a group", comment: "Event") }
            return String(format: NSLocalizedString("Changed the group “%1$@”", comment: "Event"), parameters[0])
        case .accountDeletedUser:
            guard parameters.count >= 1 else { return NSLocalizedString("Deleted an account", comment: "Event") }
            return String(format: NSLocalizedString("Deleted the account “%1$@”", comment: "Event"), parameters[0])
        case .accountDeletedGroup:
            guard parameters.count >= 1 else { return NSLocalizedString("Deleted a group", comment: "Event") }
            return String(format: NSLocalizedString("Deleted the group “%1$@”", comment: "Event"), parameters[0])
        case .messageSent:
            guard parameters.count >= 1 else { return NSLocalizedString("Sent a private message", comment: "Event") }
            return String(format: NSLocalizedString("Sent a private message to “%1$@”", comment: "Event"), parameters[0])
        case .messageBroadcasted:
            return NSLocalizedString("Sent a broadcast to everyone", comment: "Event")
        case .boardGotBoards:
            return NSLocalizedString("Looked at the boards", comment: "Event")
        case .boardGotThreads:
            return NSLocalizedString("Looked at the threads", comment: "Event")
        case .boardGotThread:
            guard parameters.count >= 2 else { return NSLocalizedString("Read a thread", comment: "Event") }
            return String(format: NSLocalizedString("Read “%1$@” in %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardAddedBoard:
            guard parameters.count >= 1 else { return NSLocalizedString("Created a board", comment: "Event") }
            return String(format: NSLocalizedString("Created the board %1$@", comment: "Event"), parameters[0])
        case .boardRenamedBoard:
            guard parameters.count >= 2 else { return NSLocalizedString("Renamed a board", comment: "Event") }
            return String(format: NSLocalizedString("Renamed the board %1$@ to %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardMovedBoard:
            guard parameters.count >= 2 else { return NSLocalizedString("Moved a board", comment: "Event") }
            return String(format: NSLocalizedString("Moved the board %1$@ to %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardDeletedBoard:
            guard parameters.count >= 1 else { return NSLocalizedString("Deleted a board", comment: "Event") }
            return String(format: NSLocalizedString("Deleted the board %1$@", comment: "Event"), parameters[0])
        case .boardGotBoardInfo:
            guard parameters.count >= 1 else { return NSLocalizedString("Looked at a board's settings", comment: "Event") }
            return String(format: NSLocalizedString("Looked at the settings of the board %1$@", comment: "Event"), parameters[0])
        case .boardSetBoardInfo:
            guard parameters.count >= 1 else { return NSLocalizedString("Changed a board's settings", comment: "Event") }
            return String(format: NSLocalizedString("Changed the settings of the board %1$@", comment: "Event"), parameters[0])
        case .boardAddedThread:
            guard parameters.count >= 2 else { return NSLocalizedString("Started a thread", comment: "Event") }
            return String(format: NSLocalizedString("Started the thread “%1$@” in %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardEditedThread:
            guard parameters.count >= 2 else { return NSLocalizedString("Edited a thread", comment: "Event") }
            return String(format: NSLocalizedString("Edited the thread “%1$@” in %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardMovedThread:
            guard parameters.count >= 3 else { return NSLocalizedString("Moved a thread", comment: "Event") }
            return String(format: NSLocalizedString("Moved the thread “%1$@” from %2$@ to %3$@", comment: "Event"), parameters[0], parameters[1], parameters[2])
        case .boardDeletedThread:
            guard parameters.count >= 2 else { return NSLocalizedString("Deleted a thread", comment: "Event") }
            return String(format: NSLocalizedString("Deleted the thread “%1$@” in %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardAddedPost:
            guard parameters.count >= 2 else { return NSLocalizedString("Replied in a thread", comment: "Event") }
            return String(format: NSLocalizedString("Replied to “%1$@” in %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardEditedPost:
            guard parameters.count >= 2 else { return NSLocalizedString("Edited a reply", comment: "Event") }
            return String(format: NSLocalizedString("Edited a reply to “%1$@” in %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardDeletedPost:
            guard parameters.count >= 2 else { return NSLocalizedString("Deleted a reply", comment: "Event") }
            return String(format: NSLocalizedString("Deleted a reply to “%1$@” in %2$@", comment: "Event"), parameters[0], parameters[1])
        case .boardSearched:
            guard parameters.count >= 1 else { return NSLocalizedString("Searched the boards", comment: "Event") }
            return String(format: NSLocalizedString("Searched the boards for “%1$@”", comment: "Event"), parameters[0])
        case .transferStartedFileDownload:
            guard parameters.count >= 1 else { return NSLocalizedString("Started a download", comment: "Event") }
            return String(format: NSLocalizedString("Started downloading %1$@", comment: "Event"), parameters[0])
        case .transferStoppedFileDownload:
            guard parameters.count >= 2 else { return NSLocalizedString("Stopped a download", comment: "Event") }
            return String(format: NSLocalizedString("Stopped downloading %1$@ after %2$@", comment: "Event"), parameters[0], Self.size(parameters[1]))
        case .transferCompletedFileDownload:
            guard parameters.count >= 2 else { return NSLocalizedString("Completed a download", comment: "Event") }
            return String(format: NSLocalizedString("Downloaded %1$@ (%2$@)", comment: "Event"), parameters[0], Self.size(parameters[1]))
        case .transferStartedFileUpload:
            guard parameters.count >= 1 else { return NSLocalizedString("Started an upload", comment: "Event") }
            return String(format: NSLocalizedString("Started uploading %1$@", comment: "Event"), parameters[0])
        case .transferStoppedFileUpload:
            guard parameters.count >= 2 else { return NSLocalizedString("Stopped an upload", comment: "Event") }
            return String(format: NSLocalizedString("Stopped uploading %1$@ after %2$@", comment: "Event"), parameters[0], Self.size(parameters[1]))
        case .transferCompletedFileUpload:
            guard parameters.count >= 2 else { return NSLocalizedString("Completed an upload", comment: "Event") }
            return String(format: NSLocalizedString("Uploaded %1$@ (%2$@)", comment: "Event"), parameters[0], Self.size(parameters[1]))
        case .transferCompletedDirectoryUpload:
            guard parameters.count >= 1 else { return NSLocalizedString("Uploaded a folder", comment: "Event") }
            return String(format: NSLocalizedString("Uploaded the folder %1$@", comment: "Event"), parameters[0])
        case .logGotLog:
            return NSLocalizedString("Looked at the log", comment: "Event")
        case .eventsGotEvents:
            return NSLocalizedString("Looked at the events", comment: "Event")
        case .settingsGotSettings:
            return NSLocalizedString("Looked at the settings", comment: "Event")
        case .settingsSetSettings:
            return NSLocalizedString("Changed the settings of the server", comment: "Event")
        case .banlistGotBans:
            return NSLocalizedString("Looked at the bans", comment: "Event")
        case .banlistAddedBan:
            guard parameters.count >= 1 else { return NSLocalizedString("Added a ban", comment: "Event") }
            return String(format: NSLocalizedString("Banned the address %1$@", comment: "Event"), parameters[0])
        case .banlistDeletedBan:
            guard parameters.count >= 1 else { return NSLocalizedString("Lifted a ban", comment: "Event") }
            return String(format: NSLocalizedString("Lifted the ban of %1$@", comment: "Event"), parameters[0])
        case .trackerGotCategories:
            return NSLocalizedString("Looked at the tracker categories", comment: "Event")
        case .trackerGotServers:
            return NSLocalizedString("Looked at the tracker servers", comment: "Event")
        case .trackerRegisteredServer:
            guard parameters.count >= 1 else { return NSLocalizedString("Registered a server with the tracker", comment: "Event") }
            return String(format: NSLocalizedString("Registered the server “%1$@” with the tracker", comment: "Event"), parameters[0])
        case .federationCreatedInvitation:
            return NSLocalizedString("Created an invitation to link a server", comment: "Event")
        case .federationCancelledInvitation:
            return NSLocalizedString("Cancelled an invitation to link a server", comment: "Event")
        case .federationLinkedServer:
            guard parameters.count >= 2 else { return NSLocalizedString("Linked a server", comment: "Event") }
            return String(format: NSLocalizedString("Linked with %1$@ (%2$@)", comment: "Event"), parameters[0], parameters[1])
        case .federationSuspendedLink:
            guard parameters.count >= 2 else { return NSLocalizedString("Suspended a link: another identity answers", comment: "Event") }
            return String(format: NSLocalizedString("""
                Suspended the link with %1$@ (%2$@): another identity answers at its address
                """, comment: "Event"), parameters[0], parameters[1])
        case .federationUnlinkedServer:
            guard parameters.count >= 2 else { return NSLocalizedString("Unlinked a server", comment: "Event") }
            return String(format: NSLocalizedString("Unlinked from %1$@ (%2$@)", comment: "Event"), parameters[0], parameters[1])
        case .federationOpenedShare:
            guard parameters.count >= 2 else { return NSLocalizedString("Shared a board with a linked server", comment: "Event") }
            return String(format: NSLocalizedString("Shared the board %1$@ with %2$@", comment: "Event"), parameters[0], parameters[1])
        case .federationClosedShare:
            guard parameters.count >= 2 else { return NSLocalizedString("Stopped sharing a board with a linked server", comment: "Event") }
            return String(format: NSLocalizedString("Stopped sharing the board %1$@ with %2$@", comment: "Event"), parameters[0], parameters[1])
        }
    }

    private static func size(_ value: String) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value) ?? 0, countStyle: .file)
    }
}

extension WiredServerEventCategory {
    var localizedTitle: String { NSLocalizedString(title, comment: "Event category") }
}

extension WiredServerEventRecord {
    /// The message of the event in the language of the application.
    var localizedText: String {
        guard let event = WiredServerEvent(rawValue: eventCode) else { return messageText }
        return event.localizedMessage(parameters: parameters)
    }

    var isConsultation: Bool {
        WiredServerEvent(rawValue: eventCode)?.isConsultation ?? false
    }
}
