import AppKit

extension DashboardWindowController {
    func suspendSidebarPersistenceForCapture() -> () -> Void {
        let collapsed = navigation.isSidebarCollapsed
        let callback = navigation.onSidebarCollapsedChanged
        navigation.onSidebarCollapsedChanged = nil
        return { [navigation] in
            navigation.setSidebarCollapsed(collapsed, animated: false)
            navigation.onSidebarCollapsedChanged = callback
        }
    }

    func setCaptureSidebarCollapsed(_ collapsed: Bool) {
        navigation.setSidebarCollapsed(collapsed, animated: false)
    }

    func selectCaptureDay() -> Bool {
        loadDayDetailArchiveSynchronouslyIfPresent()
        let snapshot = store.snapshot
        guard let day = snapshot.chartBuckets.last(where: { $0.hasUnknownArtist })?.key
            ?? snapshot.peakDay?.isoDay else { return false }
        return selectDay(day)
    }

    /// Makes all section loaders synchronous so headless screenshot captures are deterministic.
    func prepareForScreenshotCapture() {
        preloads.cancelBackgroundLoad()
        usesSynchronousDayArchive = true
        usesSynchronousStatisticsCapture = true
        usesSynchronousHomeDatabase = true
        homeDatabaseCoordinator.cancel()
        switch LibraryInsights.loadResult(beside: store.sourcePath) {
        case .loaded(let insights): homeLibraryInsights = insights
        case .missing, .unreadable: homeLibraryInsights = nil
        }
        hasLoadedHomeLibrary = true
        sectionLoader.resetPreloadedData()
        // Rebuild lazily loaded views so they pick up synchronous archives.
        if let songs = songsView {
            if let host = songsHost,
               let constraints = sectionHostConstraints.removeValue(forKey: ObjectIdentifier(host)) {
                NSLayoutConstraint.deactivate(constraints)
            }
            songs.removeFromSuperview()
            songsView = nil
        }
        dayDetailArchive = DayDetailArchive.load(beside: store.sourcePath)
        if currentSection == .overview {
            render(store.snapshot)
        }
    }
}
