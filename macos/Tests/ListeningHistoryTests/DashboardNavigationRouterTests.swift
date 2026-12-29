import AppKit
import XCTest
@testable import ListeningHistory

final class DashboardNavigationRouterTests: XCTestCase {
    private let year2024 = ListeningPeriod(kind: .year, title: "2024", days: 1...366, note: "")
    private let march2024 = ListeningPeriod(kind: .month, title: "Mar 2024", days: 60...90, note: "")

    private func destination(
        navigation: PeriodNavigationState = PeriodNavigationState(),
        period: ListeningPeriod? = nil,
        day: String? = nil,
        origin: NSPoint = .zero
    ) -> DashboardNavigationRouter.DateDestination {
        DashboardNavigationRouter.DateDestination(
            navigation: navigation, period: period, day: day, origin: origin
        )
    }

    private func visit(
        section: HistorySection,
        date: DashboardNavigationRouter.DateDestination,
        ahead: [DashboardNavigationRouter.DateDestination] = [],
        songsQuery: String? = nil,
        songsSelectionID: String? = nil,
        songsScopedFilter: HomeSelection? = nil,
        artistsScopedFilter: HomeSelection? = nil,
        expandedRanking: HomeRankingKind? = nil,
        expandedRankingQuery: String? = nil,
        focusID: String? = nil
    ) -> DashboardNavigationRouter.SectionVisit {
        DashboardNavigationRouter.SectionVisit(
            section: section,
            date: date,
            ahead: ahead,
            overviewScroll: .zero,
            yearScroll: .zero,
            range: .allTime,
            days: nil,
            artist: nil,
            homeYear: nil,
            showingYear: false,
            songsQuery: songsQuery,
            songsSort: nil,
            songsSelectionID: songsSelectionID,
            songsScrollY: nil,
            artistsQuery: nil,
            artistsSort: nil,
            albumsQuery: nil,
            albumsSort: nil,
            libraryScrollY: nil,
            music: MusicDetailLocation(stack: [], origin: nil, forward: []),
            songsScopedFilter: songsScopedFilter,
            artistsScopedFilter: artistsScopedFilter,
            expandedRanking: expandedRanking,
            expandedRankingQuery: expandedRankingQuery,
            focusID: focusID
        )
    }

    func testPeriodBackAndForwardOrderFidelity() {
        var router = DashboardNavigationRouter()
        router.periodNavigation.captureOverview(range: .days30, customDays: nil, artistIndex: nil)
        router.periodNavigation.beginYearDrill(fromOverview: true)
        router.periodNavigation.recordMonthDrill(existingYearPeriod: year2024, targetYear: 2024) {
            year2024
        }

        var currentPeriod: ListeningPeriod? = march2024
        var currentDay: String? = "2024-03-15"

        func currentDate() -> DashboardNavigationRouter.DateDestination {
            destination(
                navigation: router.periodNavigation,
                period: currentPeriod,
                day: currentDay
            )
        }

        let dayBack = router.resolveBack(
            expandedRankings: nil,
            selectedDayISO: currentDay,
            currentDate: currentDate()
        )
        guard case .clearDay = dayBack else {
            return XCTFail("Expected day clear, got \(dayBack)")
        }
        currentDay = nil

        let monthBack = router.resolveBack(
            expandedRankings: nil,
            selectedDayISO: currentDay,
            currentDate: currentDate()
        )
        guard case .restorePeriod(.parent(let parent)) = monthBack else {
            return XCTFail("Expected parent year, got \(monthBack)")
        }
        XCTAssertEqual(parent, year2024)
        currentPeriod = parent

        let yearBack = router.resolveBack(
            expandedRankings: nil,
            selectedDayISO: currentDay,
            currentDate: currentDate()
        )
        guard case .restorePeriod(.overview) = yearBack else {
            return XCTFail("Expected overview restore, got \(yearBack)")
        }
        currentPeriod = nil

        XCTAssertEqual(router.forwardOrder, [.date, .date, .date])
        XCTAssertEqual(router.forwardDates.count, 3)

        // Forward x3 walks back through Year -> Month -> Month + Day in order.
        let yearForward = router.resolveForward(
            currentVisit: visit(section: .overview, date: currentDate(), ahead: router.forwardDates),
            canAdvanceDate: true
        )
        guard case .restoreDate(let yearDestination) = yearForward else {
            return XCTFail("Expected year forward, got \(yearForward)")
        }
        XCTAssertEqual(yearDestination.period, year2024)
        XCTAssertNil(yearDestination.day)
        XCTAssertEqual(router.periodNavigation, yearDestination.navigation)
        currentPeriod = yearDestination.period
        currentDay = yearDestination.day

        let monthForward = router.resolveForward(
            currentVisit: visit(section: .overview, date: currentDate(), ahead: router.forwardDates),
            canAdvanceDate: true
        )
        guard case .restoreDate(let monthDestination) = monthForward else {
            return XCTFail("Expected month forward, got \(monthForward)")
        }
        XCTAssertEqual(monthDestination.period, march2024)
        XCTAssertNil(monthDestination.day)
        XCTAssertEqual(router.periodNavigation, monthDestination.navigation)
        currentPeriod = monthDestination.period
        currentDay = monthDestination.day

        let dayForward = router.resolveForward(
            currentVisit: visit(section: .overview, date: currentDate(), ahead: router.forwardDates),
            canAdvanceDate: true
        )
        guard case .restoreDate(let dayDestination) = dayForward else {
            return XCTFail("Expected day forward, got \(dayForward)")
        }
        XCTAssertEqual(dayDestination.period, march2024)
        XCTAssertEqual(dayDestination.day, "2024-03-15")
        XCTAssertEqual(router.periodNavigation, dayDestination.navigation)
        XCTAssertTrue(router.forwardDates.isEmpty)
        XCTAssertTrue(router.forwardOrder.isEmpty)
        XCTAssertFalse(router.canGoForward(isCalendarSection: true, musicDetailCanGoForward: false))
    }

    func testRankingsCollapseThenForwardReexpandsWithQuery() {
        var router = DashboardNavigationRouter()
        let date = destination(navigation: router.periodNavigation)

        let back = router.resolveBack(
            expandedRankings: (kind: .songs, query: "alpha"),
            selectedDayISO: nil,
            currentDate: date
        )
        guard case .collapseRankings(let kind, let query) = back else {
            return XCTFail("Expected rankings collapse, got \(back)")
        }
        XCTAssertEqual(kind, .songs)
        XCTAssertEqual(query, "alpha")
        XCTAssertEqual(router.forwardOrder, [.rankings])
        XCTAssertEqual(router.forwardRankings?.kind, .songs)
        XCTAssertEqual(router.forwardRankings?.query, "alpha")
        XCTAssertTrue(router.canGoForward(isCalendarSection: true, musicDetailCanGoForward: false))

        let forward = router.resolveForward(
            currentVisit: visit(section: .overview, date: date),
            canAdvanceDate: true
        )
        guard case .expandRankings(let forwardKind, let forwardQuery) = forward else {
            return XCTFail("Expected rankings expand, got \(forward)")
        }
        XCTAssertEqual(forwardKind, .songs)
        XCTAssertEqual(forwardQuery, "alpha")
        XCTAssertNil(router.forwardRankings)
        XCTAssertTrue(router.forwardOrder.isEmpty)
        XCTAssertFalse(router.canGoForward(isCalendarSection: true, musicDetailCanGoForward: false))
    }

    func testMusicDetailBackThenSectionBackRestoresOverviewVisit() {
        var router = DashboardNavigationRouter()
        let overviewDate = destination(
            navigation: router.periodNavigation,
            period: nil,
            day: nil
        )
        let overviewVisit = visit(section: .overview, date: overviewDate)
        router.recordSectionDeparture(overviewVisit)

        let songsDate = destination(
            navigation: router.periodNavigation,
            period: nil,
            day: "2024-03-15"
        )
        let songsVisit = visit(
            section: .songs,
            date: songsDate,
            songsQuery: "track 00",
            songsSelectionID: "s1"
        )

        // Back from music detail records the music forward step.
        router.recordMusicBack()
        XCTAssertEqual(router.forwardOrder, [.music])

        let sectionBack = router.resolveBack(
            expandedRankings: nil,
            selectedDayISO: nil,
            currentDate: songsDate,
            currentVisit: songsVisit,
            allowSectionFallback: true
        )
        guard case .restoreSection(let restored) = sectionBack else {
            return XCTFail("Expected section restore, got \(sectionBack)")
        }
        XCTAssertEqual(restored, overviewVisit)
        XCTAssertEqual(router.periodNavigation, overviewVisit.date.navigation)
        XCTAssertEqual(router.forwardDates, overviewVisit.ahead)
        XCTAssertTrue(router.priorSections.isEmpty)
        XCTAssertEqual(router.nextSections, [songsVisit])
        XCTAssertEqual(router.forwardOrder, [.music, .section])

        // Forward restores the Songs visit first, then the music detail step.
        let sectionForward = router.resolveForward(
            currentVisit: overviewVisit,
            canAdvanceDate: true
        )
        guard case .restoreSection(let forwardVisit) = sectionForward else {
            return XCTFail("Expected section forward, got \(sectionForward)")
        }
        XCTAssertEqual(forwardVisit, songsVisit)
        XCTAssertEqual(router.forwardOrder, [.music])

        let musicForward = router.resolveForward(
            currentVisit: overviewVisit,
            canAdvanceDate: true
        )
        guard case .musicDetail = musicForward else {
            return XCTFail("Expected music detail forward, got \(musicForward)")
        }
        XCTAssertTrue(router.forwardOrder.isEmpty)
    }

    func testForwardStackClearsOnSectionDepartureAndMusicCommitAndPriorSectionsCapAt64() {
        var router = DashboardNavigationRouter()
        let date = destination(navigation: router.periodNavigation)
        let baseVisit = visit(section: .overview, date: date)

        func seedForwardState() {
            _ = router.resolveBack(
                expandedRankings: (kind: .artists, query: "q"),
                selectedDayISO: nil,
                currentDate: date
            )
            _ = router.resolveBack(
                expandedRankings: nil,
                selectedDayISO: "2024-03-15",
                currentDate: date
            )
            router.priorSections.append(baseVisit)
            _ = router.consumeSectionBack(currentVisit: baseVisit)
            router.forwardDates.append(date)
        }

        // New section departure discards every forward stack entry.
        seedForwardState()
        XCTAssertNotNil(router.forwardRankings)
        XCTAssertFalse(router.forwardDates.isEmpty)
        XCTAssertFalse(router.forwardOrder.isEmpty)
        XCTAssertFalse(router.nextSections.isEmpty)
        let newSection = visit(section: .songs, date: date)
        router.recordSectionDeparture(newSection)
        XCTAssertNil(router.forwardRankings)
        XCTAssertTrue(router.forwardDates.isEmpty)
        XCTAssertTrue(router.forwardOrder.isEmpty)
        XCTAssertTrue(router.nextSections.isEmpty)
        XCTAssertEqual(router.priorSections, [newSection])

        // A committed music route clears forward history but keeps section history.
        seedForwardState()
        let priorBeforeCommit = router.priorSections
        let periodBeforeCommit = router.periodNavigation
        XCTAssertNotNil(router.forwardRankings)
        XCTAssertFalse(router.forwardDates.isEmpty)
        XCTAssertFalse(router.forwardOrder.isEmpty)
        XCTAssertFalse(router.nextSections.isEmpty)
        router.commitMusicRoute()
        XCTAssertNil(router.forwardRankings)
        XCTAssertTrue(router.forwardDates.isEmpty)
        XCTAssertTrue(router.forwardOrder.isEmpty)
        XCTAssertTrue(router.nextSections.isEmpty)
        XCTAssertEqual(router.priorSections, priorBeforeCommit)
        XCTAssertEqual(router.periodNavigation, periodBeforeCommit)

        // Section history keeps only the newest 64 visits.
        var cappedRouter = DashboardNavigationRouter()
        for index in 0..<70 {
            let current = visit(
                section: .songs,
                date: date,
                songsQuery: "query-\(index)"
            )
            cappedRouter.recordSectionDeparture(current)
        }
        XCTAssertEqual(cappedRouter.priorSections.count, 64)
        XCTAssertEqual(cappedRouter.priorSections.first?.songsQuery, "query-6")
        XCTAssertEqual(cappedRouter.priorSections.last?.songsQuery, "query-69")
    }
    func testSectionVisitPreservesScopedFiltersExpandedRankingAndFocus() {
        var router = DashboardNavigationRouter()
        let date = destination(navigation: router.periodNavigation)
        let filter = HomeSelection(
            startDate: "2024-01-01", endDate: "2024-01-31",
            artist: .named("Artist A"), measure: .plays,
            scope: MusicDetailScope(kind: .month(2024, 1), label: "Jan 2024"),
            activityCoverage: .full, dailyTracksCoverage: .full
        )
        let scopedVisit = visit(
            section: .songs,
            date: date,
            songsScopedFilter: filter,
            expandedRanking: .songs,
            expandedRankingQuery: "alpha",
            focusID: "songs.table"
        )
        router.recordSectionDeparture(scopedVisit)
        let overview = visit(section: .overview, date: date)
        let back = router.consumeSectionBack(currentVisit: overview)
        XCTAssertEqual(back, scopedVisit)
        XCTAssertEqual(back?.songsScopedFilter, filter)
        XCTAssertEqual(back?.expandedRanking, .songs)
        XCTAssertEqual(back?.expandedRankingQuery, "alpha")
        XCTAssertEqual(back?.focusID, "songs.table")
        let forward = router.consumeSectionForward(currentVisit: overview)
        XCTAssertEqual(forward, overview)
    }

}
