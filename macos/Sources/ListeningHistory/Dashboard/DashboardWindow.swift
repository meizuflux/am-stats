import AppKit

// MARK: - Direct window key equivalents

enum DashboardShortcutCommand: Equatable {
    case range(TimeRange)
    case reset
    case toggleSidebar
}

enum DashboardShortcuts {
    /// Pure resolver shared by the window's direct key-equivalent handler and tests.
    static func resolve(keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> DashboardShortcutCommand? {
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        if relevant == .command {
            switch keyEquivalent {
            case "1": return .range(.days7)
            case "2": return .range(.days30)
            case "3": return .range(.days90)
            case "4": return .range(.allTime)
            case "0": return .reset
            case "\\": return .toggleSidebar
            default: return nil
            }
        }
        if relevant == [.command, .control] && keyEquivalent.lowercased() == "s" {
            return .toggleSidebar
        }
        return nil
    }

    static func command(for event: NSEvent) -> DashboardShortcutCommand? {
        guard event.type == .keyDown else { return nil }
        return resolve(
            keyEquivalent: event.charactersIgnoringModifiers ?? "",
            modifiers: event.modifierFlags
        )
    }
}

final class DashboardWindow: NSWindow {
    weak var dashboardScrollView: NSScrollView?
    weak var topBar: UnifiedTopBarView?

    // The dashboard has one vertical scrolling surface on Home.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel,
           let scroll = dashboardScrollView,
           !scroll.isHidden, scroll.alphaValue > 0.01,
           scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
            scroll.scrollWheel(with: event)
            return
        }
        super.sendEvent(event)
    }

    var onNavigateForward: (() -> Bool)?
    var onNavigateBack: (() -> Bool)?
    var onEscapePressed: (() -> Bool)?
    var onShortcut: ((DashboardShortcutCommand) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f",
           let topBar {
            topBar.focusSearch()
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "[", onNavigateBack?() == true {
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "]", onNavigateForward?() == true {
            return true
        }
        if let shortcut = DashboardShortcuts.command(for: event), onShortcut?(shortcut) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, onEscapePressed?() == true { // Escape
            return
        }
        super.keyDown(with: event)
    }
}
