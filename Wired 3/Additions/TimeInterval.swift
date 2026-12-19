//
//  TimeInterval.swift
//  WiredSwift
//
//  Created by Rafael Warnault on 25/04/2021.
//

import Foundation

public extension TimeInterval {
    /// A short duration in the user's language: "8 s", "2 min 5 s", "1 h 2 min".
    func stringFromTimeInterval() -> String {
        let seconds = abs(self).rounded()
        return Self.shortDurationFormatter.string(from: seconds) ?? "\(Int(seconds)) s"
    }

    private static let shortDurationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        formatter.zeroFormattingBehavior = .dropAll
        return formatter
    }()
}
