import AppKit
import XCTest
@testable import ListeningHistory

enum InsightTestSupport {
    static let through = "2024-03-15"

    @MainActor
    static func waitUntil(
        timeoutNanoseconds: UInt64 = 5_000_000_000,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while !condition() {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: min(10_000_000, deadline - now))
        }
        return condition()
    }

    static var dashboardFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
    }

    static func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("insight-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: dashboardFixtureURL, to: dir.appendingPathComponent("dashboard.json"))
        return dir
    }

    @MainActor
    static func host(_ view: NSView, size: NSSize) -> (NSWindow, NSView) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        return (window, view)
    }

    @MainActor
    static func allViews(_ root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for child in root.subviews { result.append(contentsOf: allViews(child)) }
        return result
    }

    @MainActor
    static func borderlessHost(_ view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let container = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.frame = NSRect(origin: .zero, size: size)
        container.addSubview(view)
        window.contentView = container
        window.orderFrontRegardless()
        return window
    }
}

/// Shared synthetic chart bucket used across chart test suites.
/// Pass `tooltipLabel` to override the default `"Synthetic <key>"` tooltip.
func bucket(_ key: String, _ milliseconds: Int64, tooltipLabel: String? = nil) -> ChartBucket {
    ChartBucket(
        key: key,
        isoStart: key,
        isoEnd: key,
        shortLabel: key,
        weekdayLabel: key,
        tooltipLabel: tooltipLabel ?? "Synthetic \(key)",
        milliseconds: milliseconds,
        minutes: Int(milliseconds / 60_000),
        topArtist: "Synthetic",
        topArtistMilliseconds: milliseconds,
        topArtistMinutes: Int(milliseconds / 60_000),
        artistCount: milliseconds > 0 ? 1 : 0,
        hasUnknownArtist: false
    )
}

@MainActor
func keyEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "",
        charactersIgnoringModifiers: "",
        isARepeat: false,
        keyCode: keyCode
    )!
}

@MainActor
func keyEvent(keyCode: UInt16, windowNumber: Int = 0) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
    )!
}

@MainActor
func keyEvent(_ characters: String, keyCode: UInt16, window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
    )!
}
