import AppKit
import XCTest
@testable import ListeningHistory

final class UtilityControlTests: XCTestCase {
    @MainActor
    private func makeController(
        size: NSSize = NSSize(width: 1140, height: 854)
    ) throws -> (DashboardWindowController, NSWindow, NSView, HistoryNavigation, URL) {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory(replay: false, insights: false)
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(size)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        return (controller, window, content, nav, dir)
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

    @MainActor
    private func keyEvent(keyCode: UInt16, characters: String, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        )!
    }

    // MARK: - Range control

    @MainActor
    func testRangeControlSelectionActionAccessibilityAndSync() throws {
        let (controller, window, content, nav, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)

        XCTAssertEqual(range.labels, ["7D", "30D", "90D", "All"])
        XCTAssertEqual(range.selectedSegment, 1)
        XCTAssertEqual(range.accessibilityRole(), .group)
        XCTAssertEqual(range.accessibilityLabel(), "Time range")
        XCTAssertEqual(range.accessibilityValue() as? String, "30D")
        XCTAssertEqual(range.segmentWidthForTesting, 40)

        let children = try XCTUnwrap(range.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(children.count, 4)
        XCTAssertEqual(children.map { $0.accessibilityLabel() }, [
            "Last 7 days", "Last 30 days", "Last 90 days", "All time"
        ])
        XCTAssertTrue(children.allSatisfy { $0.accessibilityRole() == .radioButton })
        XCTAssertEqual(children.map { $0.accessibilityValue() as? Int }, [0, 1, 0, 0])

        // Interaction updates the store, selection and accessibility values.
        range.selectSegment(0, postAction: true)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.snapshot.range, .days7)
        XCTAssertEqual(range.selectedSegment, 0)
        XCTAssertEqual(range.accessibilityValue() as? String, "7D")

        // Keyboard arrow selection advances range and fires the action.
        XCTAssertTrue(range.acceptsFirstResponder)
        range.keyDown(with: keyEvent(keyCode: 124, characters: "\u{F703}", window: window))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.snapshot.range, .days30)
        XCTAssertEqual(range.selectedSegment, 1)

        // Programmatic setRange syncs the selected segment for every range.
        for (index, rangeValue) in TimeRange.allCases.enumerated() {
            controller.setRange(rangeValue)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(range.selectedSegment, index)
            XCTAssertEqual(range.accessibilityValue() as? String, range.labels[index])
        }

        // Period-context sections hide the range while keeping selection in sync.
        nav.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertNotNil(controller.store.period)
        XCTAssertTrue(range.isHidden)
        controller.setRange(.days90)
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(range.selectedSegment, 2)
        XCTAssertFalse(range.isHidden)

        // Disabled control ignores interaction but still reports its selected value.
        range.isEnabled = false
        range.keyDown(with: keyEvent(keyCode: 123, characters: "\u{F702}", window: window))
        XCTAssertEqual(range.selectedSegment, 2)
        XCTAssertEqual(controller.store.snapshot.range, .days90)
        range.isEnabled = true
    }

    @MainActor
    func testRangeControlFocusAndEqualSegmentGeometry() throws {
        let (controller, window, content, _, dir) = try makeController(size: NSSize(width: 900, height: 660))
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(range.frame.width, 160, accuracy: 0.5)
        XCTAssertEqual(range.frame.height, UtilityRangeControl.controlHeight, accuracy: 0.5)

        let rects = (0..<4).map { range.segmentRect(at: $0) }
        for rect in rects {
            XCTAssertEqual(rect.width, 40, accuracy: 0.01)
            XCTAssertEqual(rect.height, range.bounds.height, accuracy: 0.01)
        }
        XCTAssertEqual(range.segmentIndex(at: NSPoint(x: 10, y: 5)), 0)
        XCTAssertEqual(range.segmentIndex(at: NSPoint(x: 50, y: 5)), 1)
        XCTAssertEqual(range.segmentIndex(at: NSPoint(x: 90, y: 5)), 2)
        XCTAssertEqual(range.segmentIndex(at: NSPoint(x: 150, y: 5)), 3)
        XCTAssertNil(range.segmentIndex(at: NSPoint(x: -4, y: 5)))

        XCTAssertTrue(window.makeFirstResponder(range))
        XCTAssertTrue(range.isFocused)
        XCTAssertEqual(range.focusRingMaskBounds, range.bounds.insetBy(dx: 1, dy: 1))
        range.needsDisplay = true
        range.displayIfNeeded()
        window.makeFirstResponder(nil)
        XCTAssertFalse(range.isFocused)
        _ = controller
    }

    // MARK: - Artist finder

    @MainActor
    func testArtistFinderAccessibilityFilteringClearingAndKeyboard() throws {
        let (controller, window, content, nav, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let artist = try XCTUnwrap(nav.artist as? ArtistSearchComboBox)
        let ranked = controller.store.snapshot.rankedArtists
        XCTAssertFalse(ranked.isEmpty)
        XCTAssertEqual(artist.numberOfItems, ranked.count)
        XCTAssertEqual(artist.placeholderText, "Find artist…")
        XCTAssertEqual(artist.accessibilityRole(), .comboBox)
        XCTAssertEqual(artist.accessibilityLabel(), "Find artist in this period")
        XCTAssertNotNil(artist.accessibilityHelp())
        XCTAssertTrue(artist.accessibilityHelp()?.contains("Return selects a match") == true)
        XCTAssertEqual(artist.accessibilityValue() as? String, "")
        XCTAssertTrue(artist.isBordered == false)
        XCTAssertFalse(artist.drawsBackground)
        XCTAssertEqual(artist.focusRingType, .none)
        XCTAssertEqual(artist.frame.height, 30, accuracy: 0.5)

        // Typing a partial name and pressing Return (action) selects the first match.
        let target = ranked[1]
        artist.stringValue = String(target.name.suffix(2))
        XCTAssertTrue(artist.sendAction(artist.action, to: artist.target))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedArtistIndex, target.index)
        XCTAssertEqual(artist.stringValue, target.name)
        XCTAssertEqual(artist.accessibilityValue() as? String, target.name)
        XCTAssertNotNil(artist.clearRect)

        // Clear affordance clears both text and the active artist filter.
        artist.performClear()
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.store.selectedArtistIndex)
        XCTAssertEqual(artist.stringValue, "")
        XCTAssertNil(artist.clearRect)

        // Command-F focuses the search field and selects its contents.
        artist.stringValue = "Artist"
        artist.refreshAppearance()
        let cmdF = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "f",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        )!
        window.orderFrontRegardless()
        window.makeKey()
        XCTAssertTrue(window.performKeyEquivalent(with: cmdF))
        let editor = try XCTUnwrap(artist.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange().length, "Artist".count)
        let editorFrame = editor.convert(editor.bounds, to: artist)
        XCTAssertEqual(editorFrame.minX, 27, accuracy: 4, "Field editor must align with the inset search text")

        // Escape in the field editor clears the filter and ends editing.
        controller.toggleArtist(index: target.index)
        editor.string = target.name
        let escape = keyEvent(keyCode: 53, characters: "\u{1b}", window: window)
        editor.keyDown(with: escape)
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.store.selectedArtistIndex)
        XCTAssertNil(artist.currentEditor())
    }

    // MARK: - Layout

    @MainActor
    func testUtilityBarLayoutFitsAllBreakpoints() throws {
        let (controller, window, content, nav, dir) = try makeController(size: NSSize(width: 1140, height: 854))
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let originalMin = window.minSize
        window.minSize = .zero
        defer { window.minSize = originalMin }

        for size in [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660)
        ] {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            let utilityBar = try XCTUnwrap(nav.artist.superview?.superview)
            XCTAssertEqual(utilityBar.frame.height, 48, accuracy: 0.5)
            let range = try XCTUnwrap(descendants(of: utilityBar, as: UtilityRangeControl.self).first)
            let artistFrame = nav.artist.convert(nav.artist.bounds, to: utilityBar)
            let rangeFrame = range.convert(range.bounds, to: utilityBar)
            XCTAssertGreaterThanOrEqual(artistFrame.minX, 0)
            XCTAssertLessThanOrEqual(artistFrame.maxX, utilityBar.bounds.width + 0.5)
            XCTAssertGreaterThanOrEqual(artistFrame.minY, 0)
            XCTAssertLessThanOrEqual(artistFrame.maxY, utilityBar.bounds.height + 0.5)
            XCTAssertLessThanOrEqual(rangeFrame.maxX, utilityBar.bounds.width + 0.5)
            XCTAssertGreaterThanOrEqual(rangeFrame.minY, 0)
            XCTAssertLessThanOrEqual(rangeFrame.maxY, utilityBar.bounds.height + 0.5)
            XCTAssertEqual(artistFrame.width, 170, accuracy: 0.5)
            XCTAssertEqual(artistFrame.height, 30, accuracy: 0.5)
            XCTAssertEqual(rangeFrame.height, UtilityRangeControl.controlHeight, accuracy: 0.5)
            XCTAssertLessThanOrEqual(artistFrame.maxX, rangeFrame.minX - 8)

            // Filtered state keeps the chip and controls inside the bar.
            if let first = controller.store.snapshot.rankedArtists.first {
                controller.toggleArtist(index: first.index)
                content.layoutSubtreeIfNeeded()
                let filteredRangeFrame = range.convert(range.bounds, to: utilityBar)
                let filteredArtistFrame = nav.artist.convert(nav.artist.bounds, to: utilityBar)
                XCTAssertLessThanOrEqual(filteredArtistFrame.maxX, utilityBar.bounds.width + 0.5)
                XCTAssertLessThanOrEqual(filteredRangeFrame.maxX, utilityBar.bounds.width + 0.5)
                XCTAssertGreaterThanOrEqual(filteredArtistFrame.minX, 0)
                _ = controller.clearArtistFilter()
                content.layoutSubtreeIfNeeded()
            }
        }
    }

    // MARK: - Optional synthetic previews

    @MainActor
    func testCaptureSelectorPreviews() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["SELECTOR_PREVIEW_DIR"],
              !outputPath.isEmpty else {
            throw XCTSkip("Set SELECTOR_PREVIEW_DIR to capture selector previews.")
        }
        let (controller, window, content, nav, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        DarkAppearance.apply(to: window)
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        let artist = try XCTUnwrap(nav.artist as? ArtistSearchComboBox)

        func capture(_ name: String, size: NSSize) throws {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            controller.redrawChartsNow()
            let file = outURL.appendingPathComponent("selector-\(name)-\(Int(size.width))x\(Int(size.height)).png")
            try SnapshotCapture.renderView(content, controller: controller, scale: 2.0, to: file)
        }

        window.orderFrontRegardless()
        content.layoutSubtreeIfNeeded()
        window.makeFirstResponder(nil)

        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660)] {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            controller.setRange(.days30)
            try capture("idle", size: size)

            controller.setRange(.allTime)
            try capture("range-all", size: size)
            controller.setRange(.days30)

            if let first = controller.store.snapshot.rankedArtists.first {
                controller.toggleArtist(index: first.index)
                try capture("filtered", size: size)
                _ = controller.clearArtistFilter()
            }

            range.selectSegment(2, postAction: true)
            range.setHoveredSegmentForPreview(0)
            range.setPressedSegmentForPreview(2)
            try capture("range-hover-pressed", size: size)
            range.setHoveredSegmentForPreview(nil)
            range.setPressedSegmentForPreview(nil)
            controller.setRange(.days30)

            window.makeFirstResponder(range)
            range.needsDisplay = true
            try capture("range-focus", size: size)
            window.makeFirstResponder(nil)

            window.makeFirstResponder(artist)
            artist.selectText(nil)
            artist.needsDisplay = true
            try capture("artist-focus", size: size)
            if let editor = artist.currentEditor() as? NSTextView {
                editor.string = "Artist 0"
                artist.stringValue = "Artist 0"
                artist.refreshAppearance()
                try capture("artist-focus-typed", size: size)
                editor.string = ""
            }
            window.makeFirstResponder(nil)
            artist.stringValue = ""
            artist.refreshAppearance()

            _ = tag
        }
        window.orderOut(nil)
    }
}

private extension UtilityRangeControl {
    var segmentWidthForTesting: CGFloat {
        segmentRect(at: 0).width
    }
}
