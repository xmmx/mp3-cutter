import AppKit
import SwiftUI

/// Shortcuts that must work the same on every keyboard layout, so they are
/// matched by physical key code rather than by the typed character.
enum Shortcut: Equatable {
    case togglePlay, toggleLoop, fit
    case markStart, markEnd
    case zoomIn, zoomOut
    case nudgePlayhead(TimeInterval)
    case jumpToStart, jumpToEnd
    case selectAll
}

@MainActor
final class ShortcutMonitor {
    private static let keyA: UInt16 = 0
    private static let keySpace: UInt16 = 49
    private static let keyI: UInt16 = 34
    private static let keyO: UInt16 = 31
    private static let keyF: UInt16 = 3
    private static let keyL: UInt16 = 37
    private static let keyZ: UInt16 = 6
    private static let keyX: UInt16 = 7
    private static let keyLeft: UInt16 = 123
    private static let keyRight: UInt16 = 124
    private static let keyUp: UInt16 = 126
    private static let keyDown: UInt16 = 125
    private static let keyEqual: UInt16 = 24
    private static let keyMinus: UInt16 = 27
    private static let keyEscape: UInt16 = 53

    private var monitor: Any?
    var onShortcut: ((Shortcut) -> Void)?

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // NSEvent is not Sendable, so only the two numbers cross the isolation boundary.
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let handled = MainActor.assumeIsolated { self?.handle(keyCode: keyCode, flags: flags) ?? false }
            return handled ? nil : event
        }
    }

    /// Returns true when the event was used.
    private func handle(keyCode: UInt16, flags rawFlags: NSEvent.ModifierFlags) -> Bool {
        let flags = rawFlags.intersection([.command, .option, .control, .shift])
        // Typing in a text field keeps every key to itself.
        if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView, keyCode != Self.keyEscape {
            return false
        }
        guard !flags.contains(.option), !flags.contains(.control) else { return false }

        let shortcut: Shortcut
        switch (keyCode, flags) {
        case (Self.keySpace, []):
            shortcut = .togglePlay
        case (Self.keyI, []):
            shortcut = .markStart
        case (Self.keyO, []):
            shortcut = .markEnd
        case (Self.keyF, []):
            shortcut = .fit
        case (Self.keyL, []):
            shortcut = .toggleLoop
        case (Self.keyZ, []), (Self.keyEqual, []):
            shortcut = .zoomIn
        case (Self.keyX, []), (Self.keyMinus, []):
            shortcut = .zoomOut
        // The zoom pair the menu shows as ⌘+ and ⌘−; ⌘+ needs Shift.
        case (Self.keyEqual, .command), (Self.keyEqual, [.command, .shift]):
            shortcut = .zoomIn
        case (Self.keyMinus, .command):
            shortcut = .zoomOut
        case (Self.keyLeft, []), (Self.keyDown, []):
            shortcut = .nudgePlayhead(-0.1)
        case (Self.keyRight, []), (Self.keyUp, []):
            shortcut = .nudgePlayhead(0.1)
        case (Self.keyLeft, .shift):
            shortcut = .nudgePlayhead(-0.01)
        case (Self.keyRight, .shift):
            shortcut = .nudgePlayhead(0.01)
        case (Self.keyLeft, .command):
            shortcut = .jumpToStart
        case (Self.keyRight, .command):
            shortcut = .jumpToEnd
        // The Edit menu's own ⌘A does nothing outside a text field.
        case (Self.keyA, .command):
            shortcut = .selectAll
        case (Self.keyEscape, []):
            shortcut = .selectAll
        default:
            return false
        }
        onShortcut?(shortcut)
        return true
    }
}

enum AppCommands {
    static let openFiles = Notification.Name("MP3CutterOpenFiles")
}
