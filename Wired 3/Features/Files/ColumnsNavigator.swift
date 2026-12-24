//
//  ColumnsNavigator.swift
//  Wired 3
//
//  Which column has the focus, and what of the columns shows: as in the Finder.
//

#if os(macOS)
import AppKit
import SwiftUI

@MainActor
final class ColumnsNavigator {
    private struct Table { weak var view: NSTableView? }
    private var tables: [UUID: Table] = [:]

    func register(_ table: NSTableView, for column: UUID) {
        tables = tables.filter { $0.value.view != nil }
        tables[column] = Table(view: table)
    }

    /// Gives the keyboard to a column.
    @discardableResult
    func focus(_ column: UUID) -> Bool {
        guard let table = tables[column]?.view, let window = table.window else { return false }
        return window.firstResponder === table || window.makeFirstResponder(table)
    }

    func selectFirstRow(of column: UUID) {
        guard let table = tables[column]?.view, table.selectedRowIndexes.isEmpty, table.numberOfRows > 0 else { return }
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.scrollRowToVisible(0)
    }

    /// Shows a column whole, with what its selection opens beside it when there is room.
    /// `next` is the column that follows; without one, what follows is the preview.
    func reveal(_ column: UUID, next: UUID?, isAnimated: Bool = true) {
        guard let own = tables[column]?.view?.enclosingScrollView,
              let outer = own.superview?.enclosingScrollView, let document = outer.documentView else { return }
        document.layoutSubtreeIfNeeded()
        let clip = outer.contentView
        let active = document.convert(own.bounds, from: own)
        var end = document.bounds.maxX
        if let next {
            // Not on screen yet: this is called again once it is.
            guard let nextView = tables[next]?.view?.enclosingScrollView, nextView.window != nil else { return }
            end = document.convert(nextView.bounds, from: nextView).maxX
        }
        let target = Self.offset(from: clip.bounds.minX, visible: clip.bounds.width, content: document.bounds.width,
                                 active: active.minX...max(active.minX, active.maxX), end: end)
        guard abs(target - clip.bounds.minX) > 0.5 else { return }
        let origin = NSPoint(x: target, y: clip.bounds.minY)
        // A window nobody sees, or a locked screen, does not play animations: the column would stay out of place.
        let isSeen = outer.window?.occlusionState.contains(.visible) == true
        guard isAnimated, isSeen, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            clip.setBoundsOrigin(origin)
            outer.reflectScrolledClipView(clip)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(origin)
        } completionHandler: {
            MainActor.assumeIsolated { outer.reflectScrolledClipView(clip) }
        }
    }

    /// Moves as little as possible; when everything does not fit, the active column wins.
    nonisolated static func offset(from current: CGFloat, visible: CGFloat, content: CGFloat, active: ClosedRange<CGFloat>, end: CGFloat) -> CGFloat {
        var target = current
        if end > target + visible { target = end - visible }
        if active.upperBound > target + visible { target = active.upperBound - visible }
        if active.lowerBound < target { target = active.lowerBound }
        return min(max(0, target), max(0, content - visible))
    }
}
#endif
