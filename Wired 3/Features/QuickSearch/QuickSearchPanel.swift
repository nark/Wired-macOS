//
//  QuickSearchPanel.swift
//  Wired 3
//
//  The floating window of Search Everywhere: over every window, even over other applications
//  when opened from the system-wide shortcut, closed as soon as it loses the focus.
//

import AppKit
import Carbon.HIToolbox
import SwiftData
import SwiftUI

/// A panel that takes the keyboard without bringing the main windows forward.
final class QuickSearchNSPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        // Escape is handled by the panel's model.
    }
}

@MainActor
final class QuickSearchPanelController: NSObject, NSWindowDelegate {
    static let shared = QuickSearchPanelController()
    static let frameName = "QuickSearchPanel"

    private var panel: QuickSearchNSPanel?
    private var model: QuickSearchPanelModel?
    private var provider: QuickSearchLiveProvider?
    private var keyMonitor: Any?

    var isShown: Bool { panel?.isVisible == true }

    /// Given by the main window when it first appears.
    func configure(controller: ConnectionController, container: ModelContainer?, transfers: TransferManager?,
                   openWindow: @escaping (String) -> Void) {
        // Every main window gives the same: the first one is kept.
        guard model == nil else { return }
        let provider = QuickSearchLiveProvider(controller: controller, container: container)
        self.provider = provider
        model = QuickSearchPanelModel(engine: QuickSearchEngine(provider: provider))
        model?.actions = QuickSearchActions(controller: controller, transfers: transfers, openWindow: openWindow)
        model?.chatContext = { [weak provider] line in provider?.context(of: line) ?? [line] }
        model?.close = { [weak self] in self?.hide() }
        QuickSearchHotKey.shared.refresh()
    }

    func toggle() {
        if isShown { hide() } else { show() }
    }

    func show() {
        guard let model else { return }
        let panel = panel ?? makePanel(model: model)
        self.panel = panel
        model.wasShown()
        panel.makeKeyAndOrderFront(nil)
        startKeyMonitor()
        // SwiftUI's focus is not always given to a panel shown again: the field takes it here.
        DispatchQueue.main.async { [weak panel] in
            guard let panel, let field = Self.searchField(in: panel.contentView) else { return }
            if panel.firstResponder !== field.currentEditor() { panel.makeFirstResponder(field) }
        }
    }

    private static func searchField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let field = searchField(in: subview) { return field }
        }
        return nil
    }

    func hide() {
        stopKeyMonitor()
        panel?.orderOut(nil)
    }

    static let cornerRadius: CGFloat = 18

    private func makePanel(model: QuickSearchPanelModel) -> QuickSearchNSPanel {
        let panel = QuickSearchNSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 460),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: true)
        // Glass, as Spotlight: the window draws nothing, the effect view blurs what is behind.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.title = String(localized: "Search Everywhere")
        panel.setAccessibilityLabel(panel.title)

        // With Reduce Transparency on, the effect view is a plain background by itself.
        let glass = NSVisualEffectView()
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        let content = NSHostingView(rootView: QuickSearchView(model: model))
        content.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            content.topAnchor.constraint(equalTo: glass.topAnchor),
            content.bottomAnchor.constraint(equalTo: glass.bottomAnchor)
        ])
        panel.contentView = glass
        panel.minSize = NSSize(width: 600, height: 280)
        panel.delegate = self
        if !panel.setFrameUsingName(Self.frameName) {
            placeInUpperThird(panel)
        }
        panel.setFrameAutosaveName(Self.frameName)
        return panel
    }

    /// A rounded rectangle that stretches with the panel, its corners kept.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private func placeInUpperThird(_ panel: NSPanel) {
        guard let screen = NSScreen.main?.visibleFrame else { return panel.center() }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.maxY - screen.height / 4 - size.height / 2))
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // As Spotlight: gone when something else is clicked.
        hide()
    }

    // MARK: - Keys

    private func startKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, event.window === panel, let model = self.model else { return event }
                return self.handle(event, model: model, in: panel) ? nil : event
            }
        }
    }

    private func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Before the field and the menus: the panel's own keys. True when the key was used.
    private func handle(_ event: NSEvent, model: QuickSearchPanelModel, in panel: NSPanel) -> Bool {
        // A word being composed (Japanese, Chinese…) takes its keys first.
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch Int(event.keyCode) {
        case kVK_DownArrow, kVK_UpArrow:
            let step = Int(event.keyCode) == kVK_DownArrow ? 1 : -1
            if flags.contains(.command) { model.jumpSection(step) } else { model.move(step) }
        case kVK_Tab:
            model.jumpSection(flags.contains(.shift) ? -1 : 1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            model.activate(secondary: flags.contains(.command))
        case kVK_Escape:
            model.escape()
        default:
            guard flags == .command, let digit = Self.digits[Int(event.keyCode)] else { return false }
            model.toggleSection(digit == 0 ? nil : QuickSearchSection(rawValue: digit - 1))
        }
        return true
    }

    /// The digits row, whatever the layout writes there.
    private static let digits: [Int: Int] = [
        kVK_ANSI_0: 0, kVK_ANSI_1: 1, kVK_ANSI_2: 2, kVK_ANSI_3: 3, kVK_ANSI_4: 4, kVK_ANSI_5: 5, kVK_ANSI_6: 6
    ]
}

// MARK: - The system-wide shortcut

/// The shortcut of Search Everywhere, heard by the system even when Wired Client is not in front.
/// A Carbon hot key: it needs no Accessibility permission. Off unless asked for in Settings › Keyboard.
@MainActor
final class QuickSearchHotKey {
    static let shared = QuickSearchHotKey()
    static let defaultsKey = "QuickSearchSystemWideShortcut"
    static let actionID = "edit.search_everywhere"

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// Registers the action's shortcut as it is now, or nothing when the option is off.
    func refresh(store: ShortcutStore = .shared) {
        unregister()
        guard Self.isEnabled, let shortcut = store.shortcut(for: Self.actionID),
              let keyCode = Self.keyCode(for: shortcut.key) else { return }
        installHandlerIfNeeded()
        let id = EventHotKeyID(signature: OSType(0x5752_5153), id: 1) // "WRQS"
        RegisterEventHotKey(UInt32(keyCode), Self.carbonModifiers(shortcut.modifiers), id, GetApplicationEventTarget(), 0, &hotKey)
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in QuickSearchPanelController.shared.toggle() }
            return noErr
        }, 1, &type, nil, &handler)
    }

    static func carbonModifiers(_ modifiers: KeyShortcut.Modifiers) -> UInt32 {
        var result = 0
        if modifiers.contains(.command) { result |= cmdKey }
        if modifiers.contains(.shift) { result |= shiftKey }
        if modifiers.contains(.option) { result |= optionKey }
        if modifiers.contains(.control) { result |= controlKey }
        return UInt32(result)
    }

    private static let namedKeys: [String: Int] = [
        "Up": kVK_UpArrow, "Down": kVK_DownArrow, "Left": kVK_LeftArrow, "Right": kVK_RightArrow,
        "Return": kVK_Return, "Enter": kVK_ANSI_KeypadEnter, "Space": kVK_Space, "Tab": kVK_Tab,
        "Escape": kVK_Escape, "Delete": kVK_ForwardDelete, "Backspace": kVK_Delete,
        "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5, "F6": kVK_F6,
        "F7": kVK_F7, "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9
    ]

    /// The key that writes this character in the keyboard layout in use (F is not at the same place everywhere).
    static func keyCode(for key: String) -> Int? {
        if let named = namedKeys[key] { return named }
        guard key.count == 1 else { return nil }
        let wanted = key.lowercased()
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> Int? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
                if status == noErr, length > 0, String(utf16CodeUnits: characters, count: length).lowercased() == wanted {
                    return code
                }
            }
            return nil
        }
    }
}

// MARK: - Hook-up

/// Gives Search Everywhere what it needs from the main window: the connections, the stored history,
/// the transfers, and a way to open the other windows.
struct QuickSearchHookup: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.modelContext) private var modelContext
    let controller: ConnectionController
    let transfers: TransferManager

    func body(content: Content) -> some View {
        content.onAppear {
            QuickSearchPanelController.shared.configure(
                controller: controller, container: modelContext.container, transfers: transfers,
                openWindow: { openWindow(id: $0) })
        }
    }
}
