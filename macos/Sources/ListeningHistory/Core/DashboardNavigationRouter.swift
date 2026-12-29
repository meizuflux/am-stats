import CoreGraphics
import Foundation

/// Value-typed navigation history for the dashboard. Owns period drill state,
/// date/rankings/section back-forward stacks, and the section visit snapshots
/// needed to restore UI state. The controller only applies the AppKit/store
/// mutations described by the returned actions.
struct DashboardNavigationRouter {
    static let maxPriorSections = 64

    enum ForwardStep: Equatable {
        case date, music, rankings, section
    }

    struct DateDestination: Equatable {
        var navigation: PeriodNavigationState
        var period: ListeningPeriod?
        var day: String?
        var origin: NSPoint
    }

    /// Snapshot of a section's restorable state. Values and route identities
    /// only; section views remain owned by their normal caches, so history
    /// never retains another window or detail index.
    ///
    /// Future temporary scoped-filter and focus state belongs here as
    /// defaulted properties so the controller's visit plumbing stays intact.
    struct SectionVisit: Equatable {
        var section: HistorySection
        var date: DateDestination
        var ahead: [DateDestination]
        var overviewScroll: NSPoint
        var yearScroll: NSPoint
        var range: TimeRange
        var days: Int?
        var artist: Int?
        var homeYear: ListeningPeriod?
        var showingYear: Bool
        var songsQuery: String?
        var songsSort: SongSort?
        var songsSelectionID: String?
        var songsScrollY: CGFloat?
        var artistsQuery: String?
        var artistsSort: Int?
        var albumsQuery: String?
        var albumsSort: Int?
        var libraryScrollY: CGFloat?
        var music: MusicDetailLocation
        var songsScopedFilter: HomeSelection? = nil
        var artistsScopedFilter: HomeSelection? = nil
        var expandedRanking: HomeRankingKind? = nil
        var expandedRankingQuery: String? = nil
        var focusID: String? = nil

        static func == (lhs: SectionVisit, rhs: SectionVisit) -> Bool {
            lhs.section == rhs.section
                && lhs.date == rhs.date
                && lhs.ahead == rhs.ahead
                && lhs.overviewScroll == rhs.overviewScroll
                && lhs.yearScroll == rhs.yearScroll
                && lhs.range == rhs.range
                && lhs.days == rhs.days
                && lhs.artist == rhs.artist
                && lhs.homeYear == rhs.homeYear
                && lhs.showingYear == rhs.showingYear
                && lhs.songsQuery == rhs.songsQuery
                && lhs.songsSort == rhs.songsSort
                && lhs.songsSelectionID == rhs.songsSelectionID
                && lhs.songsScrollY == rhs.songsScrollY
                && lhs.artistsQuery == rhs.artistsQuery
                && lhs.artistsSort == rhs.artistsSort
                && lhs.albumsQuery == rhs.albumsQuery
                && lhs.albumsSort == rhs.albumsSort
                && lhs.libraryScrollY == rhs.libraryScrollY
                && lhs.music.stack == rhs.music.stack
                && lhs.music.origin == rhs.music.origin
                && lhs.music.forward.count == rhs.music.forward.count
                && zip(lhs.music.forward, rhs.music.forward).allSatisfy {
                    $0.route == $1.route && $0.origin == $1.origin
                }
                && lhs.songsScopedFilter == rhs.songsScopedFilter
                && lhs.artistsScopedFilter == rhs.artistsScopedFilter
                && lhs.expandedRanking == rhs.expandedRanking
                && lhs.expandedRankingQuery == rhs.expandedRankingQuery
                && lhs.focusID == rhs.focusID
        }
    }

    enum BackAction: Equatable {
        case collapseRankings(kind: HomeRankingKind, query: String)
        case clearDay
        case restorePeriod(PeriodNavigationState.BackDestination)
        case restoreSection(SectionVisit)
        case none
    }

    enum ForwardAction: Equatable {
        case expandRankings(kind: HomeRankingKind, query: String)
        case musicDetail
        case restoreDate(DateDestination)
        case restoreSection(SectionVisit)
        case none
    }

    var restoringVisit = false
    var overviewScrollOrigin = NSPoint.zero
    var yearScrollOrigin = NSPoint.zero
    var periodNavigation = PeriodNavigationState()
    var forwardOrder: [ForwardStep] = []
    var forwardDates: [DateDestination] = []
    var forwardRankings: (kind: HomeRankingKind, query: String)?
    var priorSections: [SectionVisit] = []
    var nextSections: [SectionVisit] = []

    // Transient scoped-browser state owned by the controller through this router.
    var songsScopedFilter: HomeSelection?
    var artistsScopedFilter: HomeSelection?
    var songsScopedLoadToken: UInt64 = 0
    var artistsScopedLoadToken: UInt64 = 0
    var songsScopedLoadedFilter: HomeSelection?
    var artistsScopedLoadedFilter: HomeSelection?
    var songsScopedLoadingFilter: HomeSelection?
    var artistsScopedLoadingFilter: HomeSelection?
    var preserveScopedFilterOnNextShow: HistorySection?


    mutating func recordSectionDeparture(_ visit: SectionVisit) {
        discardForward()
        appendPriorSection(visit)
    }

    mutating func resolveBack(
        expandedRankings: (kind: HomeRankingKind, query: String)?,
        selectedDayISO: String?,
        currentDate: DateDestination,
        currentVisit: SectionVisit? = nil,
        allowSectionFallback: Bool = false
    ) -> BackAction {
        if let expandedRankings {
            forwardRankings = expandedRankings
            forwardOrder.append(.rankings)
            return .collapseRankings(kind: expandedRankings.kind, query: expandedRankings.query)
        }
        if selectedDayISO != nil {
            forwardDates.append(currentDate)
            forwardOrder.append(.date)
            return .clearDay
        }
        if let destination = resolveDrilledPeriodBack(currentDate: currentDate) {
            return .restorePeriod(destination)
        }
        if allowSectionFallback, let currentVisit,
           let target = consumeSectionBack(currentVisit: currentVisit) {
            return .restoreSection(target)
        }
        return .none
    }

    mutating func resolveForward(
        currentVisit: SectionVisit,
        canAdvanceDate: Bool
    ) -> ForwardAction {
        while let kind = forwardOrder.popLast() {
            switch kind {
            case .rankings:
                if let saved = forwardRankings {
                    forwardRankings = nil
                    return .expandRankings(kind: saved.kind, query: saved.query)
                }
            case .music:
                return .musicDetail
            case .date:
                guard canAdvanceDate, let next = consumeForwardDate() else { continue }
                return .restoreDate(next)
            case .section:
                if let target = consumeSectionForward(currentVisit: currentVisit) {
                    return .restoreSection(target)
                }
            }
        }
        return .none
    }

    mutating func recordMusicBack() {
        forwardOrder.append(.music)
    }

    mutating func commitMusicRoute() {
        discardForward()
    }

    mutating func discardForward(preservingSections: Bool = false) {
        if !preservingSections {
            nextSections.removeAll()
            forwardOrder.removeAll()
            forwardRankings = nil
        }
        forwardDates.removeAll()
    }

    mutating func resolveDrilledPeriodBack(
        currentDate: DateDestination
    ) -> PeriodNavigationState.BackDestination? {
        guard let destination = periodNavigation.stepBack() else { return nil }
        forwardDates.append(currentDate)
        forwardOrder.append(.date)
        return destination
    }

    mutating func consumeForwardDate() -> DateDestination? {
        guard let next = forwardDates.popLast() else { return nil }
        periodNavigation = next.navigation
        return next
    }

    mutating func consumeSectionForward(currentVisit: SectionVisit) -> SectionVisit? {
        guard let target = nextSections.popLast() else { return nil }
        appendPriorSection(currentVisit)
        periodNavigation = target.date.navigation
        forwardDates = target.ahead
        return target
    }

    mutating func consumeSectionBack(currentVisit: SectionVisit) -> SectionVisit? {
        guard let target = priorSections.popLast() else { return nil }
        nextSections.append(currentVisit)
        forwardOrder.append(.section)
        periodNavigation = target.date.navigation
        forwardDates = target.ahead
        return target
    }


    func canGoBack(
        isCalendarSection: Bool = true,
        hasSelectedDay: Bool = false,
        hasExpandedRankings: Bool = false,
        musicDetailVisible: Bool = false
    ) -> Bool {
        musicDetailVisible || !priorSections.isEmpty
            || (isCalendarSection && (hasSelectedDay || periodNavigation.drilledFromOverview
                || periodNavigation.drilledParentPeriod != nil || hasExpandedRankings))
    }

    func canGoForward(
        isCalendarSection: Bool = true,
        musicDetailCanGoForward: Bool = false
    ) -> Bool {
        musicDetailCanGoForward || !nextSections.isEmpty
            || (isCalendarSection && (forwardRankings != nil || !forwardDates.isEmpty))
    }

    private mutating func appendPriorSection(_ visit: SectionVisit) {
        priorSections.append(visit)
        if priorSections.count > Self.maxPriorSections {
            priorSections.removeFirst(priorSections.count - Self.maxPriorSections)
        }
    }
}
