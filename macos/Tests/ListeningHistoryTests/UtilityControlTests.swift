import AppKit
import XCTest
@testable import ListeningHistory

final class UtilityControlTests: XCTestCase {
    @MainActor
    private func makeController(
        size: NSSize = NSSize(width: 1140, height: 854),
        sessionStore: SessionStateStore? = nil
    ) throws -> (DashboardWindowController, NSWindow, NSView, HistoryNavigation, URL) {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory(replay: false, insights: false)
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller: DashboardWindowController
        if let sessionStore {
            let suite = "UtilityControlTests.settings.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            let settings = AppSettings(defaults: defaults)
            controller = DashboardWindowController(store: store, sessionStore: sessionStore, settings: settings)
        } else {
            controller = DashboardWindowController(store: store)
        }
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
    private func keyEvent(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = [],
        window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        )!
    }

    @MainActor
    private func resetButton(in content: NSView) -> AccentButton {
        descendants(of: content, as: AccentButton.self).first { $0.title == "Reset" }!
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
        let menuItem = NSMenuItem(title: "Reset View", action: nil, keyEquivalent: "0")
        controller.resetMenuItem = menuItem

        XCTAssertEqual(range.labels, ["7D", "30D", "90D", "All", "Custom"])
        XCTAssertEqual(range.selectedSegment, 1)
        XCTAssertEqual(range.accessibilityRole(), .group)
        XCTAssertEqual(range.accessibilityLabel(), "Time range")
        XCTAssertEqual(range.accessibilityValue() as? String, "30D")
        XCTAssertEqual(range.segmentRectForTesting(0).width, 34, accuracy: 0.01)
        XCTAssertEqual(range.segmentRectForTesting(4).width, 50, accuracy: 0.01)

        let children = try XCTUnwrap(range.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(children.count, 5)
        XCTAssertEqual(children.map { $0.accessibilityLabel() }, [
            "Last 7 days", "Last 30 days", "Last 90 days", "All time", "Custom range"
        ])
        XCTAssertTrue(children.allSatisfy { $0.accessibilityRole() == .radioButton })
        XCTAssertEqual(children.map { $0.accessibilityValue() as? Int }, [0, 1, 0, 0, 0])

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

        // Programmatic setRange syncs the selected segment for every preset.
        for (index, rangeValue) in TimeRange.allCases.enumerated() {
            controller.setRange(rangeValue)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(range.selectedSegment, index)
            XCTAssertEqual(range.accessibilityValue() as? String, range.labels[index])
            XCTAssertEqual(controller.store.snapshot.range, rangeValue)
        }

        // Period-context sections hide the range while keeping Reset visible and
        // selection in sync.
        nav.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertNotNil(controller.store.period)
        XCTAssertTrue(range.isHidden)
        XCTAssertFalse(resetButton(in: content).isHidden)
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
        XCTAssertEqual(range.frame.width, 186, accuracy: 0.5)
        XCTAssertEqual(range.frame.height, UtilityRangeControl.controlHeight, accuracy: 0.5)

        let presetRects = (0..<4).map { range.segmentRect(at: $0) }
        for rect in presetRects {
            XCTAssertEqual(rect.width, 34, accuracy: 0.01)
            XCTAssertEqual(rect.height, range.bounds.height, accuracy: 0.01)
        }
        XCTAssertEqual(range.segmentRect(at: 4).width, 50, accuracy: 0.01)
        XCTAssertEqual(range.segmentIndex(at: NSPoint(x: 10, y: 5)), 0)
        XCTAssertEqual(range.segmentIndex(at: NSPoint(x: 40, y: 5)), 1)
        XCTAssertEqual(range.segmentIndex(at: NSPoint(x: 160, y: 5)), 4)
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

    // MARK: - Reset persistence and custom range

    @MainActor
    func testResetStaysVisibleAndReflectsAllResettableState() throws {
        let (controller, window, content, _, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let reset = resetButton(in: content)
        let menuItem = NSMenuItem(title: "Reset View", action: nil, keyEquivalent: "0")
        controller.resetMenuItem = menuItem

        // Default state: Reset is hidden and disabled/inactive.
        XCTAssertTrue(reset.isHidden)
        XCTAssertFalse(reset.isEnabled)
        XCTAssertFalse(reset.activeStyle)
        XCTAssertFalse(menuItem.isEnabled)
        XCTAssertTrue(reset.toolTip?.contains("Already at default") == true)
        XCTAssertEqual(reset.accessibilityValue() as? String, "Unavailable")

        // Range change shows and enables Reset and updates the menu item.
        controller.setRange(.days90)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(reset.isHidden)
        XCTAssertTrue(reset.isEnabled)
        XCTAssertTrue(reset.activeStyle)
        XCTAssertTrue(menuItem.isEnabled)
        XCTAssertEqual(reset.accessibilityValue() as? String, "Available")

        // Reset returns to 30D/all artists and hides again.
        controller.resetView()
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedRange, .days30)
        XCTAssertTrue(reset.isHidden)
        XCTAssertFalse(reset.isEnabled)
        XCTAssertFalse(menuItem.isEnabled)

        // Day selection alone is resettable and shows Reset at its expected position.
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(reset.isHidden)
        XCTAssertTrue(reset.isEnabled)
        XCTAssertTrue(menuItem.isEnabled)
        controller.resetView()
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertTrue(reset.isHidden)
        XCTAssertFalse(reset.isEnabled)

        // Artist filter alone is resettable.
        let artist = try XCTUnwrap(controller.store.snapshot.rankedArtists.first)
        controller.toggleArtist(index: artist.index)
        XCTAssertFalse(reset.isHidden)
        XCTAssertTrue(reset.isEnabled)
        controller.resetView()
        XCTAssertNil(controller.store.selectedArtistIndex)
        XCTAssertTrue(reset.isHidden)
        XCTAssertFalse(reset.isEnabled)

        // Custom range is resettable and clears the custom day count.
        controller.setCustomRange(days: 14)
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertFalse(reset.isHidden)
        XCTAssertTrue(reset.isEnabled)
        controller.resetView()
        XCTAssertEqual(controller.store.selectedRange, .days30)
        XCTAssertNil(controller.store.customDayCount)
        XCTAssertFalse(reset.isEnabled)
        XCTAssertFalse(reset.isHidden)
    }

    @MainActor
    func testCustomRangeClampingSemanticsRenderingAndAccessibility() throws {
        let (controller, window, content, _, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let store = controller.store
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        let reset = resetButton(in: content)
        XCTAssertEqual(store.maxCustomRangeDays, 91)
        XCTAssertEqual(DashboardStore.clampCustomDays(0, maxDays: 91), 1)
        XCTAssertEqual(DashboardStore.clampCustomDays(-5, maxDays: 91), 1)
        XCTAssertEqual(DashboardStore.clampCustomDays(14, maxDays: 91), 14)
        XCTAssertEqual(DashboardStore.clampCustomDays(9999, maxDays: 91), 91)

        // Store semantics: last N days inclusive, anchored at endDate.
        XCTAssertTrue(store.setCustomRange(days: 14))
        XCTAssertEqual(store.selectedRange, .custom)
        XCTAssertEqual(store.customDayCount, 14)
        XCTAssertEqual(store.snapshot.range, .custom)
        XCTAssertEqual(store.snapshot.customDayCount, 14)
        XCTAssertEqual(store.snapshot.dayCount, 14)
        XCTAssertEqual(store.snapshot.windowStartDayNumber, store.endDayNumber - 13)
        XCTAssertEqual(store.snapshot.dateSpanLabel, "Mar 2 – Mar 15, 2024")
        let expected = store.entries
            .filter { $0.daysAgo >= 0 && $0.daysAgo < 14 }
            .reduce(Int64(0)) { $0 + $1.milliseconds }
        XCTAssertEqual(store.snapshot.totalMilliseconds, expected)

        // Clamping to available history and small values.
        XCTAssertTrue(store.setCustomRange(days: 9999))
        XCTAssertEqual(store.customDayCount, 91)
        XCTAssertEqual(store.snapshot.dayCount, 91)
        XCTAssertEqual(store.snapshot.totalMilliseconds, store.computeTotalMilliseconds(for: .allTime))
        XCTAssertTrue(store.setCustomRange(days: 0))
        XCTAssertEqual(store.customDayCount, 1)
        XCTAssertEqual(store.snapshot.dayCount, 1)
        XCTAssertEqual(store.snapshot.dateSpanLabel, "Mar 15, 2024")

        // Controller sync: custom pill shows the day count and exposes AX values.
        controller.setCustomRange(days: 14)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(range.selectedSegment, 4)
        XCTAssertEqual(range.effectiveLabel(at: 4), "14D")
        XCTAssertEqual(range.accessibilityValue() as? String, "14D")
        XCTAssertEqual(range.accessibilityLabel(), "Time range")
        let children = try XCTUnwrap(range.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(children[4].accessibilityLabel(), "Custom range, 14 days")
        XCTAssertEqual(children[4].accessibilityValue() as? Int, 1)
        XCTAssertEqual(children[4].isAccessibilitySelected(), true)
        XCTAssertTrue(reset.isEnabled)
        XCTAssertFalse(reset.isHidden)

        // Reset menu also clears custom selection.
        XCTAssertEqual(controller.store.snapshot.range, .custom)
        controller.resetView()
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(range.selectedSegment, 1)
        XCTAssertNil(range.segmentDisplayLabels?[4])
        XCTAssertEqual(controller.store.snapshot.range, .days30)
    }

    @MainActor
    func testCustomPopoverValidationClampingAndActions() throws {
        let editor = CustomRangePopoverController(maxDays: 91, initialDays: 30)
        _ = editor.view
        XCTAssertEqual(editor.daysField.stringValue, "30")
        XCTAssertEqual(editor.stepper.minValue, 1)
        XCTAssertEqual(editor.stepper.maxValue, 91)
        XCTAssertEqual(editor.presetButtons.map(\.title), ["14D", "60D", "180D", "1Y"])
        XCTAssertEqual(editor.validateInput(), 30)
        XCTAssertTrue(editor.applyButton.isEnabled)

        editor.daysField.stringValue = ""
        XCTAssertNil(editor.validateInput())
        XCTAssertFalse(editor.applyButton.isEnabled)
        XCTAssertTrue(editor.hintLabel.stringValue.contains("Enter"))

        editor.daysField.stringValue = "0"
        XCTAssertNil(editor.validateInput())
        XCTAssertFalse(editor.applyButton.isEnabled)
        XCTAssertTrue(editor.hintLabel.stringValue.contains("at least 1"))

        editor.daysField.stringValue = "abc"
        XCTAssertNil(editor.validateInput())
        XCTAssertFalse(editor.applyButton.isEnabled)

        editor.daysField.stringValue = "14"
        XCTAssertEqual(editor.validateInput(), 14)
        XCTAssertTrue(editor.applyButton.isEnabled)
        XCTAssertTrue(editor.hintLabel.stringValue.contains("Last 14 days"))

        editor.daysField.stringValue = "500"
        XCTAssertEqual(editor.validateInput(), 91)
        XCTAssertTrue(editor.applyButton.isEnabled)
        XCTAssertTrue(editor.hintLabel.stringValue.contains("Clamped to 91 days"))
        XCTAssertEqual(editor.stepper.integerValue, 91)

        // Preset above available history clamps visibly.
        editor.daysField.stringValue = "30"
        _ = editor.validateInput()
        editor.presetButtons.first { $0.title == "180D" }?.performClick(nil)
        XCTAssertEqual(editor.daysField.stringValue, "91")
        XCTAssertTrue(editor.hintLabel.stringValue.contains("Clamped to 91 days"))

        var applied: Int?
        var cancelled = false
        editor.onApply = { applied = $0 }
        editor.onCancel = { cancelled = true }
        editor.daysField.stringValue = "14"
        editor.applyButton.performClick(nil)
        XCTAssertEqual(applied, 14)
        editor.cancelButton.performClick(nil)
        XCTAssertTrue(cancelled)
    }

    @MainActor
    func testCustomPopoverReturnKeyEquivalentAndFieldCommitDoNotDoubleApply() {
        let editor = CustomRangePopoverController(maxDays: 91, initialDays: 30)
        _ = editor.view
        XCTAssertEqual(editor.applyButton.keyEquivalent, "\r")
        XCTAssertEqual(editor.applyButton.keyEquivalentModifierMask, [])
        XCTAssertEqual(editor.cancelButton.keyEquivalent, "\u{1b}")
        XCTAssertEqual(editor.cancelButton.keyEquivalentModifierMask, [])

        var applied: [Int] = []
        editor.onApply = { applied.append($0) }
        editor.daysField.stringValue = "14"
        let handled = editor.control(
            editor.daysField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        XCTAssertTrue(handled)
        XCTAssertEqual(applied, [14])

        let bubbled = editor.control(
            editor.daysField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        XCTAssertFalse(bubbled)
        XCTAssertEqual(applied, [14])
    }

    @MainActor
    func testRangeControlMouseTrackingUsesReleaseLocationForHover() throws {
        _ = NSApplication.shared
        let window = TrackingEventWindow(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 40))
        window.contentView = host
        let control = UtilityRangeControl(
            labels: ["A", "B", "C"],
            accessibilityLabels: ["A", "B", "C"],
            segmentWidths: [40, 40, 40],
            height: UtilityRangeControl.controlHeight
        )
        control.frame = NSRect(x: 10, y: 7, width: 120, height: 26)
        host.addSubview(control)
        let downPoint = control.convert(NSPoint(x: 20, y: 13), to: nil)
        let outsidePoint = control.convert(NSPoint(x: 180, y: 13), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: downPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        let drag = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: outsidePoint,
            modifierFlags: [],
            timestamp: 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        let up = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: outsidePoint,
            modifierFlags: [],
            timestamp: 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        ))
        let selectedBefore = control.selectedSegment
        window.queuedEvents = [drag, up]
        control.mouseDown(with: down)
        XCTAssertNil(control.hoveredSegment)
        XCTAssertNil(control.pressedSegment)
        XCTAssertEqual(control.selectedSegment, selectedBefore)
    }

    @MainActor
    func testHistoryNavigationRebuildsArtistComboWhenPeriodReordersSameArtists() throws {
        _ = NSApplication.shared
        let endDate = try XCTUnwrap(CivilDate.parseISO("2024-03-31"))
        let store = DashboardStore(rawRows: [
            DashboardRow(date: "2024-03-30", artist: "Artist A", genre: "Pop", milliseconds: 1_000),
            DashboardRow(date: "2024-03-29", artist: "Artist B", genre: "Rock", milliseconds: 2_000),
            DashboardRow(date: "2024-03-10", artist: "Artist A", genre: "Pop", milliseconds: 20_000)
        ], endDate: endDate)
        let nav = HistoryNavigation(store: store)
        nav.update(store.snapshot)
        func comboItems() -> [String] {
            (0..<nav.artist.numberOfItems).compactMap { nav.artist.itemObjectValue(at: $0) as? String }
        }
        XCTAssertEqual(comboItems(), ["Artist A", "Artist B"])

        XCTAssertTrue(store.setRange(.days7))
        nav.update(store.snapshot)
        XCTAssertEqual(comboItems(), ["Artist B", "Artist A"])
    }

    @MainActor
    func testCustomRangeKeyboardAndPopoverControllerPath() throws {
        let (controller, window, content, _, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        window.orderFrontRegardless()
        window.makeKey()
        content.layoutSubtreeIfNeeded()

        // Selecting the Custom segment opens the popover editor (and keeps
        // current preset selection until Apply).
        range.selectSegment(4, postAction: true)
        let editor = try XCTUnwrap(controller.customRangeController)
        XCTAssertEqual(editor.maxDays, 91)
        XCTAssertEqual(editor.initialDays, 30)
        XCTAssertEqual(controller.store.selectedRange, .days30)
        XCTAssertTrue(controller.isCustomRangeEditorPresented)

        // Cancel restores the pill to the active preset.
        editor.cancelButton.performClick(nil)
        XCTAssertFalse(controller.isCustomRangeEditorPresented)
        XCTAssertEqual(range.selectedSegment, 1)

        // Apply selects custom range and syncs pill + store.
        range.selectSegment(4, postAction: true)
        let editor2 = try XCTUnwrap(controller.customRangeController)
        editor2.daysField.stringValue = "14"
        _ = editor2.validateInput()
        editor2.applyButton.performClick(nil)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.isCustomRangeEditorPresented)
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertEqual(controller.store.customDayCount, 14)
        XCTAssertEqual(range.selectedSegment, 4)
        XCTAssertEqual(range.effectiveLabel(at: 4), "14D")

        // ⌘1–⌘4 remain preset shortcuts and override custom selection.
        let cmd3 = keyEvent(keyCode: 20, characters: "3", modifiers: .command, window: window)
        XCTAssertTrue(window.performKeyEquivalent(with: cmd3))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedRange, .days90)
        XCTAssertNil(controller.store.customDayCount)
        XCTAssertEqual(range.selectedSegment, 2)
        window.orderOut(nil)
    }

    @MainActor
    func testCustomRangeSessionRestoreRoundTripAndSanitize() throws {
        let suite = "UtilityControlTests.session.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sessionStore = SessionStateStore(defaults: defaults)

        let (first, firstWindow, _, _, firstDir) = try makeController(sessionStore: sessionStore)
        defer {
            firstWindow.close()
            try? FileManager.default.removeItem(at: firstDir)
        }
        firstWindow.setContentSize(NSSize(width: 1140, height: 854))
        first.setCustomRange(days: 14)
        first.saveSessionState()
        let persisted = try XCTUnwrap(sessionStore.load())
        XCTAssertEqual(persisted.overviewRange, TimeRange.custom.rawValue)
        XCTAssertEqual(persisted.overviewCustomDays, 14)

        let (second, secondWindow, content, _, secondDir) = try makeController(sessionStore: sessionStore)
        defer {
            secondWindow.close()
            try? FileManager.default.removeItem(at: secondDir)
        }
        // Same isolated session store must be reused by the second controller.
        secondWindow.setContentSize(NSSize(width: 1140, height: 854))
        let restored = DashboardWindowController(
            store: DashboardStore.load(path: secondDir.appendingPathComponent("dashboard.json").path),
            sessionStore: sessionStore,
            settings: AppSettings(defaults: UserDefaults(suiteName: "UtilityControlTests.settings.restore")!)
        )
        defer { restored.window?.close() }
        let restoredContent = try XCTUnwrap(restored.window?.contentView)
        restored.window?.setContentSize(NSSize(width: 1140, height: 854))
        restoredContent.layoutSubtreeIfNeeded()
        let restoredRange = try XCTUnwrap(descendants(of: restoredContent, as: UtilityRangeControl.self).first)
        XCTAssertEqual(restored.store.selectedRange, .custom)
        XCTAssertEqual(restored.store.customDayCount, 14)
        XCTAssertEqual(restored.store.snapshot.dayCount, 14)
        XCTAssertEqual(restoredRange.selectedSegment, 4)
        XCTAssertEqual(restoredRange.effectiveLabel(at: 4), "14D")
        _ = second
        _ = content
        _ = secondWindow
    }

    @MainActor
    func testRangeSwitchClearsSelectedDayButBarSelectionStillWorks() throws {
        let (controller, window, content, _, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        let chart = controller.barChartView

        // Preset switch clears day selection.
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        XCTAssertEqual(controller.selectedDayISO, "2024-03-15")
        XCTAssertNotNil(chart.selectedIndex)
        range.selectSegment(0, postAction: true)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.snapshot.range, .days7)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(chart.selectedIndex)
        XCTAssertTrue(controller.dayDetailView.isHidden)

        // Clicking a bar after range change still selects normally.
        chart.setSelectedIndex(0, notify: true)
        XCTAssertNotNil(controller.selectedDayISO)
        XCTAssertEqual(controller.selectedDayISO, controller.store.snapshot.chartBuckets[0].key)
        XCTAssertNotNil(chart.selectedIndex)

        // Custom range switch clears day selection too.
        controller.setCustomRange(days: 14)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(chart.selectedIndex)
        XCTAssertTrue(controller.dayDetailView.isHidden)

        // Keyboard shortcut range change clears day selection.
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        let cmd3 = keyEvent(keyCode: 20, characters: "3", modifiers: .command, window: window)
        XCTAssertTrue(window.performKeyEquivalent(with: cmd3))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedRange, .days90)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(chart.selectedIndex)

        // Selecting a day then switching to the same range via Reset also clears it.
        XCTAssertTrue(controller.selectDay("2024-03-15"))
        controller.resetView()
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedRange, .days30)
        XCTAssertNil(controller.selectedDayISO)
        XCTAssertNil(chart.selectedIndex)
        XCTAssertTrue(controller.dayDetailView.isHidden)
    }

    // MARK: - Hit testing (end-to-end filtering does not get swallowed)

    @MainActor
    func testInteractiveGlassGroupPassesHitTestingToControls() throws {
        let (controller, window, content, nav, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        window.orderFrontRegardless()
        content.layoutSubtreeIfNeeded()
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        let reset = resetButton(in: content)
        let artist = nav.artist

        for control in [range as NSView, artist as NSView] {
            let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: content)
            let hit = content.hitTest(point)
            XCTAssertTrue(
                hit === control || hit?.isDescendant(of: control) == true,
                "Expected hit test to reach \(type(of: control)), got \(String(describing: hit))"
            )
        }

        // The Reset click target appears when active, resolves, and performs reset end-to-end.
        XCTAssertTrue(reset.isHidden)
        controller.setRange(.days90)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(reset.isHidden)
        let resetPoint = reset.convert(NSPoint(x: reset.bounds.midX, y: reset.bounds.midY), to: content)
        let hitReset = try XCTUnwrap(content.hitTest(resetPoint))
        XCTAssertTrue(hitReset === reset || hitReset.isDescendant(of: reset))
        if let button = (hitReset === reset ? hitReset : hitReset.ancestorButton()) as? AccentButton {
            button.performClick(nil)
        }
        XCTAssertEqual(controller.store.selectedRange, .days30)
    }

    // MARK: - Artist finder

    @MainActor
    func testArtistFinderAccessibilityFilteringClearingAndKeyboard() throws {
        let (controller, window, content, nav, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let artist = nav.artist
        let ranked = controller.store.snapshot.rankedArtists
        XCTAssertFalse(ranked.isEmpty)
        XCTAssertEqual(artist.numberOfItems, ranked.count)
        XCTAssertEqual(artist.placeholderText, "Find artist…")
        XCTAssertEqual(artist.accessibilityRole(), .comboBox)
        XCTAssertEqual(artist.accessibilityLabel(), "Find artist in this period")
        XCTAssertNotNil(artist.accessibilityHelp())
        XCTAssertTrue(artist.accessibilityHelp()?.contains("Return selects a match") == true)
        XCTAssertEqual(artist.accessibilityValue(), "")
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
        XCTAssertEqual(artist.accessibilityValue(), target.name)
        XCTAssertNotNil(artist.clearRect)
        // Filtering reaches the snapshot and shows the chip.
        XCTAssertEqual(controller.store.snapshot.selectedArtist, target.name)
        let chip = try XCTUnwrap(descendants(of: content, as: FilterChipButton.self).first)
        XCTAssertFalse(chip.isHidden)

        // Clear affordance clears both text and the active artist filter.
        artist.performClear()
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.store.selectedArtistIndex)
        XCTAssertEqual(artist.stringValue, "")
        XCTAssertNil(artist.clearRect)
        XCTAssertTrue(chip.isHidden)

        // Command-F focuses the search field and selects its contents.
        artist.stringValue = "Artist"
        artist.refreshAppearance()
        let cmdF = keyEvent(keyCode: 3, characters: "f", modifiers: .command, window: window)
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

    // MARK: - Statistics / Song Explorer sort controls

    @MainActor
    func testStatisticsAndSongExplorerSortControlsUseCustomDarkSegmentedControl() throws {
        _ = NSApplication.shared
        let statistics = StatisticsTestSupport.archive()
        let view = StatisticsView(archive: statistics, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let sort = view.sortControl
        XCTAssertEqual(sort.labels, StatisticsSort.allCases.map(\.title))
        XCTAssertEqual(sort.selectedSegment, StatisticsSort.plays.rawValue)
        XCTAssertEqual(sort.accessibilityRole(), .group)
        XCTAssertEqual(sort.accessibilityLabel(), "Sort displayed rankings")
        let children = try XCTUnwrap(sort.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(children.count, StatisticsSort.allCases.count)
        XCTAssertTrue(children.allSatisfy { $0.accessibilityRole() == .radioButton })
        XCTAssertGreaterThanOrEqual(sort.frame.width, 180)

        let explorer = SongExplorerView(archive: SongTestSupport.archive(), sourcePath: nil)
        let (songWindow, _) = InsightTestSupport.host(explorer, size: NSSize(width: 1140, height: 854))
        defer { songWindow.close() }
        explorer.layoutSubtreeIfNeeded()
        let songSort = explorer.sortControl
        XCTAssertEqual(songSort.labels, SongSort.allCases.map(\.title))
        XCTAssertEqual(songSort.selectedSegment, SongSort.plays.rawValue)
        XCTAssertEqual(songSort.accessibilityLabel(), "Sort all songs")
        let songChildren = try XCTUnwrap(songSort.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(songChildren.count, SongSort.allCases.count)
        XCTAssertTrue(songChildren.allSatisfy { $0.accessibilityRole() == .radioButton })
    }

    @MainActor
    func testCustomRangeSurvivesExploreAndPeriodContext() throws {
        let (controller, window, content, nav, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        controller.setCustomRange(days: 14)
        let artist = try XCTUnwrap(controller.store.snapshot.rankedArtists.first)
        controller.toggleArtist(index: artist.index)

        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertEqual(controller.store.customDayCount, 14)
        XCTAssertEqual(range.selectedSegment, 4)
        XCTAssertEqual(range.effectiveLabel(at: 4), "14D")

        nav.select(.years)
        content.layoutSubtreeIfNeeded()
        XCTAssertNotNil(controller.store.period)
        XCTAssertTrue(range.isHidden)
        nav.select(.overview)
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.store.period)
        XCTAssertEqual(controller.store.selectedRange, .custom)
        XCTAssertEqual(controller.store.customDayCount, 14)
        XCTAssertEqual(range.selectedSegment, 4)
        XCTAssertEqual(range.effectiveLabel(at: 4), "14D")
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
            NSSize(width: 708, height: 660)
        ] {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            let utilityBar = try XCTUnwrap(nav.artist.superview?.superview)
            XCTAssertEqual(utilityBar.frame.height, 48, accuracy: 0.5)
            let range = try XCTUnwrap(descendants(of: utilityBar, as: UtilityRangeControl.self).first)
            let reset = resetButton(in: utilityBar)
            let artistFrame = nav.artist.convert(nav.artist.bounds, to: utilityBar)
            let rangeFrame = range.convert(range.bounds, to: utilityBar)
            let resetFrame = reset.convert(reset.bounds, to: utilityBar)
            XCTAssertGreaterThanOrEqual(artistFrame.minX, 0)
            XCTAssertLessThanOrEqual(artistFrame.maxX, utilityBar.bounds.width + 0.5)
            XCTAssertGreaterThanOrEqual(artistFrame.minY, 0)
            XCTAssertLessThanOrEqual(artistFrame.maxY, utilityBar.bounds.height + 0.5)
            XCTAssertLessThanOrEqual(rangeFrame.maxX, utilityBar.bounds.width + 0.5)
            XCTAssertTrue(reset.isHidden)
            XCTAssertEqual(artistFrame.width, 170, accuracy: 0.5)
            XCTAssertEqual(artistFrame.height, 30, accuracy: 0.5)
            XCTAssertEqual(rangeFrame.height, UtilityRangeControl.controlHeight, accuracy: 0.5)
            XCTAssertEqual(rangeFrame.width, 186, accuracy: 0.5)
            XCTAssertLessThanOrEqual(artistFrame.maxX, rangeFrame.minX - 8)

            // Filtered state keeps the chip and controls inside the bar, and reveals Reset.
            if let first = controller.store.snapshot.rankedArtists.first {
                controller.toggleArtist(index: first.index)
                content.layoutSubtreeIfNeeded()
                let filteredRangeFrame = range.convert(range.bounds, to: utilityBar)
                let filteredArtistFrame = nav.artist.convert(nav.artist.bounds, to: utilityBar)
                let activeResetFrame = reset.convert(reset.bounds, to: utilityBar)
                XCTAssertFalse(reset.isHidden)
                XCTAssertLessThanOrEqual(activeResetFrame.maxX, utilityBar.bounds.width + 0.5)
                XCTAssertGreaterThanOrEqual(activeResetFrame.minY, 0)
                XCTAssertLessThanOrEqual(activeResetFrame.maxY, utilityBar.bounds.height + 0.5)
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
    private func renderStandalone(_ view: NSView, size: NSSize, to url: URL) throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
        window.orderOut(nil)
    }

    #if AM_STATS_PREVIEWS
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
        let originalMin = window.minSize
        window.minSize = .zero
        defer { window.minSize = originalMin }
        let range = try XCTUnwrap(descendants(of: content, as: UtilityRangeControl.self).first)
        let artist = nav.artist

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

        for size in [
            NSSize(width: 1140, height: 854),
            NSSize(width: 708, height: 660)
        ] {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            controller.setRange(.days30)
            try capture("reset-default", size: size)

            controller.setRange(.allTime)
            try capture("reset-active", size: size)
            controller.setRange(.days30)

            controller.setCustomRange(days: 14)
            try capture("custom-selected", size: size)

            // Popover editor captured as the same dark panel used by NSPopover.
            let editor = CustomRangePopoverController(maxDays: controller.store.maxCustomRangeDays, initialDays: 14)
            _ = editor.view
            let popoverWindow = NSWindow(
                contentRect: NSRect(origin: .zero, size: editor.preferredContentSize),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            popoverWindow.appearance = NSAppearance(named: .darkAqua)
            popoverWindow.isReleasedWhenClosed = false
            popoverWindow.contentView = editor.view
            editor.view.frame = NSRect(origin: .zero, size: editor.preferredContentSize)
            editor.view.layoutSubtreeIfNeeded()
            editor.view.displayIfNeeded()
            let popoverURL = outURL.appendingPathComponent("selector-custom-popover-\(tag).png")
            try renderStandalone(editor.view, size: editor.preferredContentSize, to: popoverURL)
            popoverWindow.orderOut(nil)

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
        }
        window.orderOut(nil)
    }
    #endif
}

private final class TrackingEventWindow: NSWindow {
    var queuedEvents: [NSEvent] = []

    override func nextEvent(matching mask: NSEvent.EventTypeMask) -> NSEvent? {
        guard !queuedEvents.isEmpty else { return nil }
        return queuedEvents.removeFirst()
    }
}

private extension UtilityRangeControl {
    func segmentRectForTesting(_ index: Int) -> NSRect { segmentRect(at: index) }
}

private extension NSView {
    func ancestorButton() -> NSButton? {
        var cursor: NSView? = self
        while let view = cursor {
            if let button = view as? NSButton { return button }
            cursor = view.superview
        }
        return nil
    }
}
