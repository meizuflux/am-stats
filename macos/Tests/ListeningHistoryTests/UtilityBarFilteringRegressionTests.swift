import AppKit
import XCTest
@testable import ListeningHistory

/// Regression coverage for the Overview utility strip: mouse hit-testing must
/// reach the range/reset controls hosted inside the glass chrome as well as the
/// artist finder, and the resulting interactions must filter the dashboard.
final class UtilityBarFilteringRegressionTests: XCTestCase {
    @MainActor
    private func makeController() throws -> (DashboardWindowController, NSWindow, NSView, URL) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("utility-bar-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        window.setContentSize(NSSize(width: 1140, height: 854))
        content.layoutSubtreeIfNeeded()
        return (controller, window, content, dir)
    }

    @MainActor
    private func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for sub in view.subviews {
            result.append(contentsOf: descendants(of: sub, as: type))
        }
        return result
    }

    /// Runs hit-testing from the window's frame view so titlebar/chrome layers
    /// participate just as they do for a real mouse click.
    @MainActor
    private func hitTest(_ view: NSView, at point: NSPoint, in window: NSWindow) -> NSView? {
        let windowPoint = view.convert(point, to: nil)
        return window.contentView?.superview?.hitTest(windowPoint) ?? window.contentView?.hitTest(windowPoint)
    }

    @MainActor
    private func hitView<T: NSView>(_ type: T.Type, at point: NSPoint, in view: NSView, window: NSWindow) -> T? {
        var candidate = hitTest(view, at: point, in: window)
        while let current = candidate {
            if let match = current as? T { return match }
            candidate = current.superview
        }
        return nil
    }

    @MainActor
    func testLiquidGlassSurfaceSkipsItsOwnChromeButNotControlSubviews() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        let surface = LiquidGlassSurfaceView(configuration: .init(
            style: .regular,
            cornerRadius: 10,
            tintColor: Theme.controlGlassTint,
            interactive: true,
            fallbackMaterial: .headerView,
            fallbackColor: Theme.controlSurface,
            fallbackBorderColor: Theme.border,
            fallbackBorderWidth: 0.75,
            groupingSpacing: 8
        ))
        surface.translatesAutoresizingMaskIntoConstraints = true
        surface.frame = host.bounds
        let button = NSButton(title: "Go", target: nil, action: nil)
        button.frame = NSRect(x: 40, y: 40, width: 80, height: 28)
        surface.addSubview(button)
        host.addSubview(surface)

        for kind in [LiquidGlassSurfaceKind.glass, .translucentFallback, .solidFallback] {
            surface.applySurface(kind: kind)
            let blankPoint = NSPoint(x: 220, y: 110)
            let blankHit = host.hitTest(blankPoint)
            XCTAssertFalse(
                blankHit === surface || blankHit?.isDescendant(of: surface) == true,
                "\(kind) chrome intercepted blank backdrop click"
            )

            let buttonPoint = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: host)
            let buttonHit = host.hitTest(buttonPoint)
            XCTAssertTrue(buttonHit === button, "\(kind) blocked control subview hit")
        }
    }

    @MainActor
    private func keyEvent(_ characters: String, keyCode: UInt16, window: NSWindow) -> NSEvent {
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

    @MainActor
    func testUtilityBarHitTestingReachesRangeResetAndArtistControls() throws {
        let (controller, window, content, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }

        let nav = controller.navigation
        let segmented = try XCTUnwrap(descendants(of: content, as: NSSegmentedControl.self).first)
        let combo = try XCTUnwrap(descendants(of: content, as: NSComboBox.self).first)
        XCTAssertTrue(combo === nav.artist)
        let reset = try XCTUnwrap(
            descendants(of: content, as: AccentButton.self).first { $0.title == "Reset" }
        )
        let rangeGroup = try XCTUnwrap(
            segmented.ancestor(of: LiquidGlassSurfaceView.self)
        )

        // Every range segment must hit-test to the segmented control, not the
        // glass surface or its stack wrapper.
        var segmentX: CGFloat = 0
        for i in 0..<segmented.segmentCount {
            let width = segmented.width(forSegment: i)
            let center = NSPoint(x: segmentX + width / 2, y: segmented.bounds.midY)
            let windowPoint = segmented.convert(center, to: nil)
            let rawHit = window.contentView?.superview?.hitTest(windowPoint)
            XCTAssertFalse(rawHit is LiquidGlassSurfaceView)
            XCTAssertFalse(rawHit is NSStackView)
            XCTAssertTrue(rawHit === segmented || rawHit?.isDescendant(of: segmented) == true,
                          "segment \(i) hit \(String(describing: rawHit))")
            segmentX += width
        }

        // Artist finder remains directly clickable alongside the glass group.
        let comboCenter = NSPoint(x: combo.bounds.midX, y: combo.bounds.midY)
        let comboHit = hitTest(combo, at: comboCenter, in: window)
        XCTAssertTrue(comboHit === combo || comboHit?.isDescendant(of: combo) == true)

        // Drive the All range through the hit-test target/action path.
        let before = controller.store.snapshot
        let allSegmentX = segmented.width(forSegment: 0) + segmented.width(forSegment: 1) + segmented.width(forSegment: 2)
        let allCenter = NSPoint(
            x: allSegmentX + segmented.width(forSegment: 3) / 2,
            y: segmented.bounds.midY
        )
        let allHit = try XCTUnwrap(hitView(NSSegmentedControl.self, at: allCenter, in: segmented, window: window))
        XCTAssertTrue(allHit === segmented)
        XCTAssertTrue(allHit.ancestor(of: LiquidGlassSurfaceView.self) === rangeGroup)
        allHit.selectedSegment = 3
        XCTAssertTrue(allHit.sendAction(allHit.action, to: allHit.target))
        XCTAssertEqual(controller.store.selectedRange, .allTime)
        XCTAssertEqual(controller.store.snapshot.range, .allTime)
        XCTAssertNotEqual(controller.store.snapshot.totalMilliseconds, before.totalMilliseconds)
        XCTAssertEqual(segmented.selectedSegment, 3)

        // Reset stays visible and becomes clickable for a non-default range.
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(reset.isHidden)
        XCTAssertTrue(reset.isEnabled)
        let resetCenter = NSPoint(x: reset.bounds.midX, y: reset.bounds.midY)
        let resetHit = hitView(AccentButton.self, at: resetCenter, in: reset, window: window)
        XCTAssertTrue(resetHit === reset)
        resetHit?.performClick(nil)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedRange, .days30)
        XCTAssertEqual(controller.store.snapshot.range, .days30)
        XCTAssertEqual(segmented.selectedSegment, 1)
        XCTAssertFalse(reset.isHidden)
        XCTAssertFalse(reset.isEnabled)

        // Type an artist through the combo field editor and submit with Return.
        let artist = try XCTUnwrap(controller.store.snapshot.rankedArtists.first)
        let defaultTotal = controller.store.snapshot.totalMilliseconds
        let hitCombo = try XCTUnwrap(hitView(NSComboBox.self, at: comboCenter, in: combo, window: window))
        XCTAssertTrue(hitCombo === combo)
        window.makeFirstResponder(hitCombo)
        hitCombo.selectText(nil)
        let editor = try XCTUnwrap(hitCombo.currentEditor() as? NSTextView)
        editor.string = artist.name
        editor.keyDown(with: keyEvent("\r", keyCode: 36, window: window))
        content.layoutSubtreeIfNeeded()

        XCTAssertEqual(controller.store.selectedArtistIndex, artist.index)
        XCTAssertEqual(controller.store.snapshot.selectedArtist, artist.name)
        XCTAssertEqual(combo.stringValue, artist.name)
        XCTAssertLessThan(controller.store.snapshot.totalMilliseconds, defaultTotal)
        let chip = try XCTUnwrap(descendants(of: content, as: FilterChipButton.self).first)
        XCTAssertFalse(chip.isHidden)
        let chipCenter = NSPoint(x: chip.bounds.midX, y: chip.bounds.midY)
        let chipHit = hitView(FilterChipButton.self, at: chipCenter, in: chip, window: window)
        XCTAssertTrue(chipHit === chip)
        chipHit?.performClick(nil)
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.store.selectedArtistIndex)
        XCTAssertEqual(controller.store.snapshot.totalMilliseconds, defaultTotal)
        XCTAssertTrue(chip.isHidden)
    }
}

private extension NSView {
    func ancestor<T: NSView>(of type: T.Type) -> T? {
        var current: NSView? = self
        while let view = current {
            if let match = view as? T { return match }
            current = view.superview
        }
        return nil
    }
}
