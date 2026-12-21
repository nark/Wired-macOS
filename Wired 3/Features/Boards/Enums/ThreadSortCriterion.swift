//
//  ThreadSortCriterion.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 09/04/2026.
//  Copyright © 2026 Read-Write. All rights reserved.
//

import Foundation

public enum ThreadSortCriterion: String, CaseIterable, Identifiable {
    case unread
    case subject
    case nick
    case replies
    case subjectDate
    case lastReplyDate

    public var id: String { rawValue }

    var label: String {
        switch self {
        case .unread: return NSLocalizedString("Sort by Unread", comment: "")
        case .subject: return NSLocalizedString("Sort by Subject", comment: "")
        case .nick: return NSLocalizedString("Sort by Nickname", comment: "")
        case .replies: return NSLocalizedString("Sort by Replies", comment: "")
        case .subjectDate: return NSLocalizedString("Sort by Thread Date", comment: "")
        case .lastReplyDate: return NSLocalizedString("Sort by Last Reply Date", comment: "")
        }
    }
}
