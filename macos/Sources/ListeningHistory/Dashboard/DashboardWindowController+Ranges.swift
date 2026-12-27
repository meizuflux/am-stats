import AppKit

extension DashboardWindowController {
    @objc func chooseHomeYear(_ item: NSMenuItem) {
        guard let year = item.representedObject as? ListeningPeriod else { return }
        discardForwardDates()
        selectedDayISO = nil
        periodNavigation.clearDrill()
        homeYear = year
        showingHomeYear = true
        if !currentSection.isDashboard {
            navigation.select(.overview)
        }
        store.selectPeriod(year)
        render(store.snapshot)
        saveSessionState()
    }

    func setRange(_ range: TimeRange) {
        discardForwardDates()
        if range == .custom {
            setCustomRange(days: store.customDayCount ?? 30)
            return
        }
        if currentSection != .overview {
            navigation.select(.overview)
        }
        let hadDay = clearDaySelectionForRangeChange()
        let hadDrill = periodNavigation.clearDrill()
        let changed = store.setRange(range)
        if changed || hadDay || hadDrill {
            captureOverviewContextIfNeeded()
            render(store.snapshot)
            saveSessionState()
        } else {
            captureOverviewContextIfNeeded()
        }
    }

    func setCustomRange(days: Int) {
        discardForwardDates()
        if currentSection != .overview {
            navigation.select(.overview)
        }
        let hadDay = clearDaySelectionForRangeChange()
        let hadDrill = periodNavigation.clearDrill()
        let changed = store.setCustomRange(days: days)
        if changed || hadDay || hadDrill {
            captureOverviewContextIfNeeded()
            render(store.snapshot)
            saveSessionState()
        } else {
            captureOverviewContextIfNeeded()
        }
    }

    @objc func chooseDateRange(_ sender: NSMenuItem) {
        guard let range = TimeRange(rawValue: sender.tag) else { return }
        if range == .custom { presentCustomRangeEditor() }
        else { setRange(range) }
    }

    func presentCustomRangeEditor() {
        dismissCustomRangeEditor(syncSelection: false)
        let maxDays = store.maxCustomRangeDays
        let initialDays: Int
        if store.selectedRange == .custom {
            initialDays = store.customDayCount ?? 30
        } else if store.selectedRange == .allTime {
            initialDays = maxDays
        } else {
            initialDays = store.selectedRange.dayCount
        }
        let editor = CustomRangePopoverController(maxDays: maxDays, initialDays: initialDays)
        editor.onApply = { [weak self] days in
            guard let self else { return }
            self.setCustomRange(days: days)
            self.dismissCustomRangeEditor(syncSelection: false)
        }
        editor.onCancel = { [weak self] in
            self?.dismissCustomRangeEditor(syncSelection: true)
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = DarkAppearance.aqua
        popover.contentViewController = editor
        popover.delegate = self
        customRangeController = editor
        customRangePopover = popover
        guard let anchor = (!homeHeaderView.isHidden ? homeHeaderView.dateButton : nil) ?? window?.contentView else { return }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    func dismissCustomRangeEditor(syncSelection: Bool) {
        let popover = customRangePopover
        customRangePopover = nil
        customRangeController = nil
        popover?.delegate = nil
        popover?.close()
    }

    func toggleArtist(index: Int) {
        guard store.toggleArtist(index: index) else { return }
        discardForwardDates()
        render(store.snapshot)
    }

    func toggleArtist(_ name: String) {
        guard store.toggleArtist(named: name) else { return }
        discardForwardDates()
        render(store.snapshot)
    }

    @discardableResult
    func clearArtistFilter() -> Bool {
        guard store.clearArtistFilter() else { return false }
        discardForwardDates()
        render(store.snapshot)
        return true
    }

    func resetView() {
        discardForwardDates()
        dismissCustomRangeEditor(syncSelection: false)
        let wasOverview = currentSection == .overview
        let hadDay = selectedDayISO != nil
        selectedDayISO = nil
        let hadDrill = periodNavigation.reset()
        calendarJournalView.updateSelectedDay(nil, openInspector: false)
        let storeChanged: Bool
        if let homeYear {
            let hadFilter = store.clearArtistFilter()
            let hadPeriod = store.period != homeYear
            showingHomeYear = true
            store.selectPeriod(homeYear)
            storeChanged = hadFilter || hadPeriod
        } else {
            let hadFilter = store.clearArtistFilter()
            let hadRange = store.period != nil || store.selectedRange != .allTime
            showingHomeYear = false
            store.setRange(.allTime)
            storeChanged = hadFilter || hadRange
        }
        if !wasOverview {
            navigation.select(.overview)
        }
        if !storeChanged && !hadDay && !hadDrill && wasOverview {
            updateResetControlState()
            return
        }
        render(store.snapshot)
        saveSessionState()
    }

    // MARK: - Overview context preservation

    func captureOverviewContextIfNeeded() {
        guard !session.isRestoring, currentSection == .overview else { return }
        if store.period != nil {
            if showingHomeYear, store.period == homeYear {
                periodNavigation.captureOverview(range: .allTime, customDays: nil, artistIndex: store.selectedArtistIndex)
            }
            return
        }
        showingHomeYear = false
        periodNavigation.captureOverview(range: store.selectedRange, customDays: store.customDayCount, artistIndex: store.selectedArtistIndex)
    }

    func restoreOverviewContext() {
        let overview = periodNavigation.overviewContext
        if showingHomeYear, let homeYear {
            store.selectPeriod(homeYear)
        } else if store.period != nil || store.selectedRange != overview.range
            || (overview.range == .custom && store.customDayCount != overview.customDays) {
            if overview.range == .custom {
                _ = store.setCustomRange(days: overview.customDays ?? 30)
            } else {
                _ = store.setRange(overview.range)
            }
        }
        if store.selectedArtistIndex != overview.artistIndex {
            if let artistIndex = overview.artistIndex {
                _ = store.toggleArtist(index: artistIndex)
            } else {
                _ = store.clearArtistFilter()
            }
        }
        periodNavigation.captureOverview(range: store.selectedRange, customDays: store.customDayCount, artistIndex: store.selectedArtistIndex)
    }

    // MARK: - Unified top bar helpers

    func populateTopBarDateMenu(_ button: NSPopUpButton) {
        let menu = button.menu ?? NSMenu()
        while menu.numberOfItems > 1 {
            menu.removeItem(at: 1)
        }
        let all = NSMenuItem(title: "All Time", action: #selector(chooseDateRange(_:)), keyEquivalent: "")
        all.target = self
        all.tag = TimeRange.allTime.rawValue
        menu.addItem(all)
        for period in ListeningPeriod.years(in: store).reversed() {
            let item = NSMenuItem(title: period.title, action: #selector(chooseHomeYear(_:)), keyEquivalent: "")
            item.representedObject = period
            item.target = self
            item.tag = period.startYear
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for range in [TimeRange.days7, .days30, .days90, .custom] {
            let title = range == .custom ? "Custom Days…" : "Last " + range.label
            let item = NSMenuItem(title: title, action: #selector(chooseDateRange(_:)), keyEquivalent: "")
            item.tag = range.rawValue
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let calendar = NSMenuItem(title: "Browse Calendar…", action: #selector(browseCalendar), keyEquivalent: "")
        calendar.target = self
        calendar.tag = -1
        menu.addItem(calendar)
    }

}

extension DashboardWindowController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover,
              popover === customRangePopover else { return }
        customRangePopover = nil
        customRangeController = nil
    }
}
