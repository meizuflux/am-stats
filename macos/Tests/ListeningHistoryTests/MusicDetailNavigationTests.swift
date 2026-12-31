import AppKit
import CoreGraphics
import ImageIO
import XCTest
@testable import ListeningHistory

private func makeDetailPNG(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    precondition(CGImageDestinationFinalize(destination))
    return output as Data
}

@MainActor
private final class MusicDetailFlowHarness {
    let index: MusicDetailIndex
    let navigation = MusicNavigationModel()
    let view: MusicDetailView
    var restoredOrigin: MusicOriginState?
    var closed = false

    init(index: MusicDetailIndex, covers: CoverLibrary? = nil, sourcePath: String? = nil) {
        self.index = index
        self.view = MusicDetailView(covers: covers, sourcePath: sourcePath)
        view.onBack = { [weak self] in self?.handleBack() }
        view.onNavigate = { [weak self] route in self?.handleNavigate(route) }
    }

    func open(_ route: MusicRoute, from origin: MusicOriginState? = nil) {
        navigation.open(route, from: origin)
        if let current = navigation.current {
            view.show(index: index, route: current, canGoBack: navigation.canGoBack)
        }
    }

    func handleNavigate(_ route: MusicRoute) {
        switch view.currentPage {
        case .songChoices, .albumChoices:
            navigation.replaceTop(with: route)
        default:
            navigation.push(route)
        }
        if let current = navigation.current {
            view.show(index: index, route: current, canGoBack: navigation.canGoBack)
        }
    }

    func handleBack() {
        switch navigation.back() {
        case .route(let route):
            view.show(index: index, route: route, canGoBack: navigation.canGoBack)
        case .origin(let origin):
            restoredOrigin = origin
            closed = true
        case .none:
            break
        }
    }
}

final class MusicDetailNavigationTests: XCTestCase {

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline && !Task.isCancelled {
            await Task.yield()
        }
    }

    private func makeStore() -> DashboardStore {
        MusicDetailTestSupport.store([
            MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 9_000),
            MusicDetailTestSupport.row(1, artist: "Artist B", genre: "Rock", milliseconds: 4_000),
            MusicDetailTestSupport.row(0, artist: "Solo", genre: "Ambient", milliseconds: 2_000)
        ])
    }

    private func makeSongs() -> SongsArchive {
        MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "s1", "Track 1", artist: "Artist A",
                months: [
                    MusicDetailTestSupport.month("2024-03", plays: 5, skips: 1, ms: 2_500),
                    MusicDetailTestSupport.month("2024-02", plays: 2, skips: 0, ms: 1_000)
                ]
            ),
            MusicDetailTestSupport.song(
                "s2", "Track 2", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 2_000)]
            ),
            MusicDetailTestSupport.song(
                "s3", "Other Track", artist: "Artist B",
                months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 4_000)]
            ),
            MusicDetailTestSupport.song(
                "solo1", "Solo Song", artist: "Solo",
                months: [MusicDetailTestSupport.month("2024-03", plays: 3, ms: 1_500)]
            )
        ])
    }

    private func makeDays() -> DayDetailArchive {
        MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_500, plays: 3, skips: 1),
                MusicDetailTestSupport.dayRow(title: "Track 2", album: "Greatest Hits", artist: "Artist A", ms: 2_000),
                MusicDetailTestSupport.dayRow(title: "Other Track", album: "Greatest Hits", artist: "Artist B", ms: 4_000, plays: 1, skips: 0)
            ]),
            (MusicDetailTestSupport.dayISO(1), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_000, plays: 2, skips: 0)
            ])
        ])
    }

    private func makeIndex(songs: SongsArchive? = nil, days: DayDetailArchive? = nil) -> MusicDetailIndex {
        let resolvedSongs = songs ?? makeSongs()
        let resolvedDays = days ?? makeDays()
        return MusicDetailTestSupport.index(store: makeStore(), songs: resolvedSongs, days: resolvedDays)
    }

    @MainActor
    private func keyEvent(
        _ characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }


    func testNavigationModelRetainsOriginFiltersSelectionFocusAndScroll() {
        let model = MusicNavigationModel()
        let filter = HomeSelection(
            startDate: "2024-01-01", endDate: "2024-03-15",
            artist: .named("The Band"), measure: .songs,
            scope: MusicDetailScope(kind: .dayRange(startISO: "2024-01-01", endISO: "2024-03-15"), label: "Range"),
            activityCoverage: .full, dailyTracksCoverage: .full
        )
        let origin = MusicOriginState(
            section: .overview,
            timeRange: .days90,
            customDayCount: nil,
            artistFilter: "The Band",
            selectedDayISO: "2024-03-15",
            selectionID: "rank-1",
            searchQuery: "band",
            sortRawValue: 2,
            scrollX: 12.5,
            scrollY: 430.25,
            focusID: "overview.artist.row.1",
            scopedFilter: filter,
            expandedRanking: .songs,
            expandedRankingQuery: "band"
        )
        let artist = MusicRoute.artist(id: nil, name: "The Band")
        let song = MusicRoute.song(recordingID: nil, trackID: nil, id: "s1", title: "First Song", artist: "The Band")
        let album = MusicRoute.album(id: nil, title: "First Album", artist: "The Band", artistIsKnown: true)

        XCTAssertEqual(MusicRoute.artistLink("The Band", id: 7)?.artistID, 7)
        XCTAssertEqual(MusicRoute.creditedAlbum(title: "First Album", artist: "The Band", id: 9)?.albumID, 9)
        let typedRec = MusicRoute.songLink(id: "recording:42", title: "First Song", artist: "The Band", recordingID: 42)
        XCTAssertEqual(typedRec?.recordingID, 42)
        XCTAssertEqual(typedRec?.canonicalSongKey, "recording:42")
        let typedTrack = MusicRoute.songLink(SongRecord(id: "track:11", title: "Single", artist: "The Band", months: []))
        XCTAssertEqual(typedTrack.trackID, 11)
        XCTAssertEqual(typedTrack.canonicalSongKey, "track:11")
        XCTAssertNil(song.canonicalSongKey)

        model.open(artist, from: origin)
        XCTAssertEqual(model.depth, 1)
        XCTAssertEqual(model.current, artist)
        XCTAssertEqual(model.origin, origin)
        XCTAssertTrue(model.canGoBack)

        XCTAssertTrue(model.push(song))
        XCTAssertFalse(model.push(song))
        XCTAssertTrue(model.push(album))
        XCTAssertEqual(model.depth, 3)

        XCTAssertEqual(model.back(), .route(song))
        XCTAssertEqual(model.back(), .route(artist))
        XCTAssertEqual(model.back(), .origin(origin))
        XCTAssertEqual(model.origin, nil)
        XCTAssertEqual(model.depth, 0)
        XCTAssertEqual(model.back(), .none)

        // Opening from a new source replaces the old stack/origin; replaceTop
        // resolves a candidate picker without extra back depth.
        model.open(artist, from: origin)
        XCTAssertTrue(model.push(song))
        XCTAssertTrue(model.replaceTop(with: album))
        XCTAssertEqual(model.depth, 2)
        XCTAssertEqual(model.current, album)
        XCTAssertEqual(model.close(), origin)
        XCTAssertEqual(model.depth, 0)

        let newerOrigin = MusicOriginState(section: .songs, timeRange: .allTime, selectionID: "song-s1")
        model.open(song, from: newerOrigin)
        XCTAssertEqual(model.origin, newerOrigin)
        XCTAssertEqual(model.depth, 1)
    }


    @MainActor
    func testDetailViewBackButtonKeyboardLinksAndSongsAction() throws {
        _ = NSApplication.shared
        let index = makeIndex()
        let harness = MusicDetailFlowHarness(index: index)
        let view = harness.view
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        var backCount = 0
        view.onBack = { backCount += 1 }
        var navigated: [MusicRoute] = []
        view.onNavigate = { navigated.append($0) }
        var songsActions: [MusicSongsAction] = []
        view.onOpenSongs = { songsActions.append($0) }

        view.show(index: index, route: .artist(id: nil, name: "Artist A"), canGoBack: false)
        XCTAssertTrue(view.backButton.isHidden)
        XCTAssertFalse(view.performBack())
        XCTAssertEqual(backCount, 0)

        view.show(index: index, route: .artist(id: nil, name: "Artist A"), canGoBack: true)
        XCTAssertFalse(view.backButton.isHidden)
        view.backButton.performClick(nil)
        XCTAssertEqual(backCount, 1)
        XCTAssertTrue(view.performBack())
        XCTAssertEqual(backCount, 2)
        view.keyDown(with: keyEvent("\u{1b}", keyCode: 53, modifiers: [], window: window))
        XCTAssertEqual(backCount, 3)
        let commandBracket = keyEvent("[", keyCode: 33, modifiers: .command, window: window)
        XCTAssertTrue(view.performKeyEquivalent(with: commandBracket))
        XCTAssertEqual(backCount, 4)
        view.cancelOperation(nil)
        XCTAssertEqual(backCount, 5)

        view.show(index: index, route: .artist(id: nil, name: "Artist A"), canGoBack: true)
        guard case .artist(let artistPage)? = view.currentPage else {
            return XCTFail("Expected artist page")
        }
        XCTAssertEqual(view.displayedTitle, "Artist A")
        XCTAssertTrue(artistPage.notes.contains { $0.contains("not added together") })
        XCTAssertEqual(view.navigationButtons.count, 3) // 2 songs + 1 album
        let albumButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true) })
        albumButton.performClick(nil)
        XCTAssertEqual(navigated.last, .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        let songButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A") })
        songButton.performClick(nil)
        XCTAssertEqual(navigated.last, .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"))
        XCTAssertEqual(view.actionButtons.count, 1)
        view.actionButtons[0].performClick(nil)
        XCTAssertEqual(songsActions.last, MusicSongsAction(songID: nil, query: "Artist A"))

        // Album page: credited artist link + resolved heard tracks only.
        view.show(index: index, route: .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true), canGoBack: true)
        XCTAssertEqual(view.displayedTitle, "Greatest Hits")
        XCTAssertFalse(view.actionButtons.isEmpty)
        XCTAssertNotNil(view.navigationButtons.first { $0.route == .artist(id: nil, name: "Artist A") })
        XCTAssertNotNil(view.navigationButtons.first { $0.route == .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A") })
        XCTAssertNotNil(view.navigationButtons.first { $0.route == .song(recordingID: nil, trackID: nil, id: "s2", title: "Track 2", artist: "Artist A") })
        XCTAssertFalse(view.navigationButtons.contains { $0.route == .song(recordingID: nil, trackID: nil, id: "s3", title: "Other Track", artist: "Artist B") })
        let albumArtistButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .artist(id: nil, name: "Artist A") })
        albumArtistButton.performClick(nil)
        XCTAssertEqual(navigated.last, .artist(id: nil, name: "Artist A"))
        let albumTrackButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A") })
        albumTrackButton.performClick(nil)
        XCTAssertEqual(navigated.last, .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"))

        view.show(index: index, route: .song(recordingID: nil, trackID: nil, id: "s1", title: nil, artist: nil), canGoBack: true)
        XCTAssertTrue(view.isShowingSongPage)
        XCTAssertEqual(view.contentStack.arrangedSubviews.count, 1)
        XCTAssertTrue(view.contentStack.arrangedSubviews.first === view.songPageView)
        XCTAssertFalse(view.songPageView.recordContentView.isHidden)
        XCTAssertEqual(view.songPageView.song?.id, "s1")
        XCTAssertFalse(view.songPageView.summaryLabel.stringValue.isEmpty)
        XCTAssertNotNil(view.songPageView.calendarView)
        XCTAssertEqual(view.displayedTitle, "Track 1")
        XCTAssertNil(view.entityPageView.superview)
        let songArtistButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .artist(id: nil, name: "Artist A") })
        XCTAssertFalse(songArtistButton.isHidden)
        XCTAssertTrue(songArtistButton === view.songPageView.artistButton)
        songArtistButton.performClick(nil)
        XCTAssertEqual(navigated.last, .artist(id: nil, name: "Artist A"))
        let observedAlbum = try XCTUnwrap(view.navigationButtons.first { $0.route == .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true) })
        XCTAssertFalse(observedAlbum.isHidden)
        observedAlbum.performClick(nil)
        XCTAssertEqual(navigated.last, .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        XCTAssertEqual(view.actionButtons.count, 1)
        XCTAssertFalse(view.actionButtons[0].isHidden)
        XCTAssertTrue(view.actionButtons[0] === view.songPageView.openSongsButton)
        view.actionButtons[0].performClick(nil)
        XCTAssertEqual(songsActions.last, MusicSongsAction(songID: "s1", query: "Track 1"))

    }


    @MainActor
    func testCollisionPickersResolveExactEntityAndBackStackRewindsPagesNotPicker() throws {
        _ = NSApplication.shared
        let store = makeStore()
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("shared-a", "Shared Title", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 10, ms: 1_000)]),
            MusicDetailTestSupport.song("shared-b", "Shared Title", artist: "Artist B", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 900)]),
            MusicDetailTestSupport.song("twin-1", "Twin", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 3, ms: 300)]),
            MusicDetailTestSupport.song("twin-2", "Twin", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 4, ms: 400)])
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Shared Title", album: "Greatest Hits", artist: "Artist A", ms: 100, plays: 1, skips: 0),
                MusicDetailTestSupport.dayRow(title: "Shared Title", album: "Greatest Hits", artist: "Artist B", ms: 200, plays: 1, skips: 0),
                MusicDetailTestSupport.dayRow(title: "Twin", album: "Collide Album", artist: "Artist A", ms: 300, plays: 2, skips: 0)
            ])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)
        let origin = MusicOriginState(
            section: .songs,
            timeRange: .allTime,
            selectionID: "statistics.song.Shared Title",
            scrollY: 250
        )
        let harness = MusicDetailFlowHarness(index: index)

        // Song title collision -> picker replaces top; back closes to untouched origin.
        harness.open(.song(recordingID: nil, trackID: nil, id: nil, title: "Shared Title", artist: nil), from: origin)
        guard case .songChoices(let choiceTitle, _, let songCandidates)? = harness.view.currentPage else {
            return XCTFail("Expected song choices")
        }
        XCTAssertEqual(choiceTitle, "Shared Title")
        XCTAssertEqual(songCandidates.map(\.id), ["shared-a", "shared-b"])
        XCTAssertEqual(harness.view.candidateButtons.count, 2)
        let sharedB = try XCTUnwrap(harness.view.candidateButtons.first { $0.route == .song(recordingID: nil, trackID: nil, id: "shared-b", title: "Shared Title", artist: "Artist B") })
        sharedB.performClick(nil)
        guard case .song(let resolvedB)? = harness.view.currentPage else {
            return XCTFail("Expected resolved song page")
        }
        XCTAssertEqual(resolvedB.record?.id, "shared-b")
        XCTAssertEqual(harness.navigation.depth, 1)
        XCTAssertEqual(harness.navigation.current, .song(recordingID: nil, trackID: nil, id: "shared-b", title: "Shared Title", artist: "Artist B"))
        XCTAssertTrue(harness.view.performBack())
        XCTAssertTrue(harness.closed)
        XCTAssertEqual(harness.restoredOrigin, origin)
        XCTAssertEqual(harness.navigation.depth, 0)

        // Album title collision across credited artists -> picker then exact album, no merge.
        harness.closed = false
        harness.restoredOrigin = nil
        harness.open(.album(id: nil, title: "Greatest Hits", artist: nil, artistIsKnown: false), from: origin)
        guard case .albumChoices(_, let albumCandidates)? = harness.view.currentPage else {
            return XCTFail("Expected album choices")
        }
        XCTAssertEqual(albumCandidates.map(\.artist), ["Artist B", "Artist A"])
        XCTAssertEqual(harness.view.candidateButtons.count, 2)
        let artistBAlbum = try XCTUnwrap(harness.view.candidateButtons.first { $0.route == .album(id: nil, title: "Greatest Hits", artist: "Artist B", artistIsKnown: true) })
        artistBAlbum.performClick(nil)
        guard case .album(let resolvedAlbum)? = harness.view.currentPage else {
            return XCTFail("Expected resolved album page")
        }
        XCTAssertEqual(resolvedAlbum.artist, "Artist B")
        XCTAssertEqual(resolvedAlbum.tracks.map(\.title), ["Shared Title"])
        XCTAssertEqual(resolvedAlbum.observedMilliseconds, 200)
        XCTAssertEqual(resolvedAlbum.tracks.first?.songResolution, .resolved(id: "shared-b", title: "Shared Title", artist: "Artist B", route: .song(recordingID: nil, trackID: nil, id: "shared-b", title: "Shared Title", artist: "Artist B")))
        XCTAssertEqual(harness.navigation.depth, 1)
        XCTAssertTrue(harness.view.performBack())
        XCTAssertEqual(harness.restoredOrigin, origin)

        // Album -> ambiguous track -> picker -> exact song -> Back returns to album -> Back closes.
        harness.closed = false
        harness.restoredOrigin = nil
        harness.open(.album(id: nil, title: "Collide Album", artist: "Artist A", artistIsKnown: true), from: origin)
        guard case .album(let collideAlbum)? = harness.view.currentPage else {
            return XCTFail("Expected Collide Album page")
        }
        XCTAssertEqual(collideAlbum.tracks.first?.songResolution, .ambiguous(route: .song(recordingID: nil, trackID: nil, id: nil, title: "Twin", artist: "Artist A"), candidateCount: 2))
        let ambiguousTrack = try XCTUnwrap(harness.view.navigationButtons.first { $0.route == .song(recordingID: nil, trackID: nil, id: nil, title: "Twin", artist: "Artist A") })
        ambiguousTrack.performClick(nil)
        XCTAssertEqual(harness.navigation.depth, 2)
        guard case .songChoices(_, _, let twinCandidates)? = harness.view.currentPage else {
            return XCTFail("Expected twin song choices")
        }
        XCTAssertEqual(Set(twinCandidates.map(\.id)), ["twin-1", "twin-2"])
        let twin2 = try XCTUnwrap(harness.view.candidateButtons.first { $0.route == .song(recordingID: nil, trackID: nil, id: "twin-2", title: "Twin", artist: "Artist A") })
        twin2.performClick(nil)
        guard case .song(let rewrittenTwin)? = harness.view.currentPage else {
            return XCTFail("Expected resolved twin page")
        }
        XCTAssertEqual(rewrittenTwin.record?.id, "twin-2")
        XCTAssertEqual(harness.navigation.depth, 2)
        XCTAssertEqual(harness.navigation.current, .song(recordingID: nil, trackID: nil, id: "twin-2", title: "Twin", artist: "Artist A"))
        XCTAssertTrue(harness.view.performBack())
        guard case .album(let backToAlbum)? = harness.view.currentPage else {
            return XCTFail("Expected back to album page")
        }
        XCTAssertEqual(backToAlbum.title, "Collide Album")
        XCTAssertEqual(harness.navigation.depth, 1)
        XCTAssertFalse(harness.closed)
        XCTAssertTrue(harness.view.performBack())
        XCTAssertTrue(harness.closed)
        XCTAssertEqual(harness.restoredOrigin, origin)
        XCTAssertEqual(harness.navigation.depth, 0)
    }


    @MainActor
    func testSongsSelectedActionUsesSelectedRecordIDPreservesSourceAndBackRestoresOrigin() throws {
        _ = NSApplication.shared
        let archive = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s1", "Track 1", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 2_500)]),
            MusicDetailTestSupport.song("s2", "Track 2", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 2_000)]),
            MusicDetailTestSupport.song("s3", "Other Track", artist: "Artist B", months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 4_000)])
        ])
        let view = SongsView(archive: archive, sourcePath: "/tmp/dashboard.json")
        let (window, _) = InsightTestSupport.host(view, size: NSSize(width: 1140, height: 854))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        var opened: [(MusicRoute, MusicOriginState)] = []
        view.onOpenSongDetail = { route, origin in opened.append((route, origin)) }

        // Select a non-default exact song with a matching search query.
        view.select(songID: "s2", query: "track 2")
        let explorer = view.explorer
        XCTAssertEqual(explorer.selectedSongID, "s2")
        XCTAssertEqual(explorer.query, "track 2")
        explorer.setSort(.time)
        view.layoutSubtreeIfNeeded()
        view.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 120))
        view.scrollView.reflectScrolledClipView(view.scrollView.contentView)
        let scrollBefore = Double(view.scrollView.contentView.bounds.origin.y)
        let selectedBefore = explorer.selectedSongID
        let queryBefore = explorer.query
        let sortBefore = explorer.sort.rawValue

        XCTAssertTrue(explorer.listTable.accessibilityPerformPress())

        let (route, origin) = try XCTUnwrap(opened.first)
        XCTAssertEqual(route, .song(recordingID: nil, trackID: nil, id: "s2", title: "Track 2", artist: "Artist A"))
        XCTAssertEqual(origin.section, .songs)
        XCTAssertEqual(origin.selectionID, "s2")
        XCTAssertEqual(origin.searchQuery, "track 2")
        XCTAssertEqual(origin.sortRawValue, sortBefore)
        XCTAssertEqual(origin.scrollY ?? -1, scrollBefore, accuracy: 0.5)
        // Opening leaves the source selection, query and sort untouched.
        XCTAssertEqual(explorer.selectedSongID, selectedBefore)
        XCTAssertEqual(explorer.query, queryBefore)
        XCTAssertEqual(explorer.sort.rawValue, sortBefore)

        let index = makeIndex(songs: archive)
        let harness = MusicDetailFlowHarness(index: index)
        harness.open(route, from: origin)
        XCTAssertEqual(harness.navigation.current, route)
        XCTAssertTrue(harness.view.performBack())
        XCTAssertTrue(harness.closed)
        XCTAssertEqual(harness.restoredOrigin, origin)
        XCTAssertEqual(explorer.selectedSongID, "s2")
        XCTAssertEqual(explorer.query, "track 2")

        // No selection leaves the table without an actionable song.
        let openedCount = opened.count
        explorer.setSearchQuery("no matching song")
        XCTAssertNil(explorer.selectedSongID)
        XCTAssertNil(explorer.detailView.song)
        XCTAssertEqual(explorer.listTable.selectedRow, -1)
        explorer.listTable.onActivate?()
        view.openSelectedSongHistory()
        XCTAssertEqual(opened.count, openedCount)
    }

    @MainActor
    func testControllerWiresSongsActionToMusicDetailAndBackKeepsSongsState() async throws {
        _ = NSApplication.shared
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s1", "Track 1", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 2_500)]),
            MusicDetailTestSupport.song("s2", "Track 2", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 2_000)])
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_500, plays: 3, skips: 1),
                MusicDetailTestSupport.dayRow(title: "Track 2", album: "Greatest Hits", artist: "Artist A", ms: 2_000)
            ])
        ])
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 9_000)],
            songs: songs,
            days: days
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        controller.prepareForScreenshotCapture()
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        nav.select(.songs)
        content.layoutSubtreeIfNeeded()
        defer { window.close() }

        let songsView = try XCTUnwrap(controller.songsView)
        let explorer = songsView.explorer
        songsView.select(songID: "track:2", query: "track 2")
        XCTAssertEqual(explorer.selectedSongID, "track:2")
        XCTAssertEqual(explorer.query, "track 2")
        let commit = expectation(description: "music detail route committed")
        let previousCommit = controller.musicDetailCoordinator.onCommitRoute
        controller.musicDetailCoordinator.onCommitRoute = {
            previousCommit?()
            commit.fulfill()
        }
        XCTAssertTrue(explorer.listTable.accessibilityPerformPress())
        await fulfillment(of: [commit], timeout: 3)
        controller.musicDetailCoordinator.onCommitRoute = previousCommit

        guard let page = controller.musicDetailView?.currentPage,
              case .song(let songPage) = page,
              songPage.record != nil else {
            return XCTFail("Expected wired Songs action to open the selected song's all-history page")
        }
        XCTAssertEqual(songPage.record?.id, "track:2")
        XCTAssertEqual(songPage.record?.title, "Track 2")
        XCTAssertEqual(controller.musicDetailView?.displayedTitle, "Track 2")

        let shell = try XCTUnwrap(window as? DashboardWindow)
        nav.select(.library)
        XCTAssertFalse(controller.musicDetailCoordinator.isVisible)
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertTrue(controller.musicDetailCoordinator.isVisible)
        XCTAssertEqual(controller.musicNavigation.current, .song(recordingID: nil, trackID: 2, id: "track:2", title: "Track 2", artist: "Artist A"))

        let detailView = try XCTUnwrap(controller.musicDetailView)
        XCTAssertTrue(detailView.performBack())
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertEqual(explorer.selectedSongID, "track:2")
        XCTAssertEqual(explorer.query, "track 2")
        XCTAssertEqual(explorer.displayedSongs[try XCTUnwrap(explorer.listTable.selectedRowIndexes.first)].id, "track:2")
    }





    @MainActor
    func testEmbeddedSongDetailHidesDuplicateOpenHistoryActionAndLibraryRowIsButton() throws {
        _ = NSApplication.shared
        let index = makeIndex()
        let view = MusicDetailView()
        view.show(index: index, route: .song(recordingID: nil, trackID: nil, id: "s1", title: nil, artist: nil), canGoBack: true)
        XCTAssertEqual(view.actionButtons.count, 1)
        XCTAssertTrue(view.actionButtons.first === view.songPageView.openSongsButton)
        XCTAssertFalse(view.songPageView.openSongsButton.isHidden)
        XCTAssertEqual(view.songPageView.openSongsButton.title, "View in Songs")

        var opened = false
        let row = LibraryArtistRow(rank: 1, name: "Artist A", milliseconds: 60_000, maxMilliseconds: 60_000) {
            opened = true
        }
        row.onOpen()
        XCTAssertTrue(opened)
    }

    @MainActor
    func testDetailBackRestoresSourceFocusAndClearsHiddenChildFocus() async throws {
        _ = NSApplication.shared
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s1", "Track 1", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 2_500)]),
            MusicDetailTestSupport.song("s2", "Track 2", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 2, ms: 2_000)])
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Greatest Hits", artist: "Artist A", ms: 1_500)
            ])
        ])
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 9_000)],
            songs: songs,
            days: days
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1140, height: 854))
        controller.prepareForScreenshotCapture()
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = try XCTUnwrap(content.subviews.compactMap { $0 as? HistoryNavigation }.first)
        nav.select(.songs)
        content.layoutSubtreeIfNeeded()
        defer { window.close() }

        let songsView = try XCTUnwrap(controller.songsView)
        songsView.select(songID: "s2", query: "track 2")
        let sourceButton = songsView.explorer.listTable
        XCTAssertTrue(window.makeFirstResponder(sourceButton))

        controller.openMusicDetail(.song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"))
        XCTAssertEqual(controller.musicNavigation.depth, 0)
        controller.dismissMusicDetail()
        XCTAssertEqual(controller.musicNavigation.depth, 0)

        let commit = expectation(description: "music detail route committed")
        let previousCommit = controller.musicDetailCoordinator.onCommitRoute
        controller.musicDetailCoordinator.onCommitRoute = {
            previousCommit?()
            commit.fulfill()
        }
        XCTAssertTrue(window.makeFirstResponder(sourceButton))
        sourceButton.onActivate?()
        await fulfillment(of: [commit], timeout: 3)
        controller.musicDetailCoordinator.onCommitRoute = previousCommit
        if case .song(let songPage)? = controller.musicDetailView?.currentPage {
            XCTAssertEqual(songPage.record?.id, "track:2")
        } else {
            XCTFail("Expected detail overlay for track:2")
        }
        let detailView = try XCTUnwrap(controller.musicDetailView)
        // Focus a descendant button inside the detail overlay before closing with Back.
        XCTAssertTrue(window.makeFirstResponder(detailView.backButton))
        XCTAssertTrue(detailView.performBack())
        XCTAssertTrue(window.firstResponder === sourceButton)
    }

    @MainActor
    func testCoordinatorHandlesStaleLoadCallbacksAndResponderRestoration() async throws {
        _ = NSApplication.shared
        let index = makeIndex()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let sourceButton = NSButton(title: "Source", target: nil, action: nil)
        sourceButton.frame = NSRect(x: 10, y: 10, width: 80, height: 28)
        let host = NSView(frame: root.bounds)
        host.isHidden = true
        root.addSubview(sourceButton)
        root.addSubview(host)

        let window = NSWindow(
            contentRect: root.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }

        let expectedOrigin = MusicOriginState(section: .songs, timeRange: .allTime, scrollY: 120)
        var originCalls = 0
        var receivedSongsAction: MusicSongsAction?
        let shouldReturnStale = LockedFlag(value: true)
        let coordinator = MusicDetailCoordinator(
            store: makeStore(),
            hostView: host,
            indexLoader: { _, _ in
                shouldReturnStale.value ? .stale : .loaded(index)
            },
            makeOrigin: {
                originCalls += 1
                return expectedOrigin
            },
            onOpenSongs: { receivedSongsAction = $0 }
        )

        // Stale load leaves overlay hidden and navigation stack empty.
        XCTAssertTrue(window.makeFirstResponder(sourceButton))
        coordinator.open(.artist(id: nil, name: "Artist A"))
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(originCalls, 1)
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 0)
        XCTAssertTrue(window.firstResponder === sourceButton)

        // Loaded route commits origin, shows overlay, wires Open in Songs, and
        // preserves stack coherence when a subsequent open returns .stale.
        shouldReturnStale.value = false
        let loadedCommit = expectation(description: "loaded route committed")
        coordinator.onCommitRoute = { loadedCommit.fulfill() }
        coordinator.open(.artist(id: nil, name: "Artist A"))
        await fulfillment(of: [loadedCommit], timeout: 3)
        coordinator.onCommitRoute = nil
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.origin, expectedOrigin)
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))

        shouldReturnStale.value = true
        coordinator.open(.song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"))
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))

        let detailView = try XCTUnwrap(coordinator.detailView)
        detailView.actionButtons.first?.performClick(nil)
        XCTAssertEqual(receivedSongsAction, MusicSongsAction(songID: nil, query: "Artist A"))

        XCTAssertTrue(window.makeFirstResponder(detailView.backButton))
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 0)
        XCTAssertTrue(window.firstResponder === sourceButton)
    }

    @MainActor
    func testCoordinatorPresentsUnavailableOnFailedIndexLoadInsteadOfDeadClick() async throws {
        _ = NSApplication.shared
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let sourceButton = NSButton(title: "Source", target: nil, action: nil)
        sourceButton.frame = NSRect(x: 10, y: 10, width: 80, height: 28)
        let host = NSView(frame: root.bounds)
        host.isHidden = true
        root.addSubview(sourceButton)
        root.addSubview(host)

        let window = NSWindow(
            contentRect: root.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }

        let expectedOrigin = MusicOriginState(section: .songs, timeRange: .allTime, scrollY: 120)
        let coordinator = MusicDetailCoordinator(
            store: makeStore(),
            hostView: host,
            indexLoader: { _, _ in .failed },
            makeOrigin: { expectedOrigin }
        )

        // A failed index build on a user-initiated open presents the existing
        // unavailable page instead of silently doing nothing (dead click).
        XCTAssertTrue(window.makeFirstResponder(sourceButton))
        coordinator.open(.artist(id: nil, name: "Artist A"))
        await waitUntil {
            coordinator.isVisible && coordinator.detailView?.currentPage != nil
        }
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertNil(coordinator.currentIndex, "No index data may be fabricated on load failure")
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))
        XCTAssertEqual(coordinator.navigation.depth, 1)
        let detailView = try XCTUnwrap(coordinator.detailView)
        guard case .unavailable(let page)? = detailView.currentPage else {
            return XCTFail("Expected unavailable page on failed index load")
        }
        XCTAssertEqual(page.kind, .artist)
        XCTAssertEqual(page.reason, .sourcesUnavailable)
        XCTAssertEqual(page.title, "Artist unavailable")
        XCTAssertEqual(page.query, "Artist A")
        XCTAssertEqual(detailView.displayedTitle, "Artist unavailable")
        XCTAssertTrue(window.firstResponder === detailView)

        // Back from the failure page closes the overlay and restores focus.
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 0)
        XCTAssertTrue(window.firstResponder === sourceButton)
    }

    @MainActor
    func testCoordinatorSidebarFailedIndexLoadReplacesOptimisticPreviewWithUnavailable() async throws {
        _ = NSApplication.shared
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let sourceButton = NSButton(title: "Source", target: nil, action: nil)
        sourceButton.frame = NSRect(x: 10, y: 10, width: 80, height: 28)
        let host = NSView(frame: root.bounds)
        host.isHidden = true
        root.addSubview(sourceButton)
        root.addSubview(host)

        let window = NSWindow(
            contentRect: root.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }

        let coordinator = MusicDetailCoordinator(
            store: makeStore(),
            hostView: host,
            indexLoader: { _, _ in .failed },
            makeOrigin: { MusicOriginState(section: .overview) }
        )
        coordinator.isSidebarMode = true

        // Sidebar optimistic preview still shows synchronously in frame 0...
        XCTAssertTrue(window.makeFirstResponder(sourceButton))
        coordinator.open(.album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        XCTAssertTrue(coordinator.isVisible)
        let detailView = try XCTUnwrap(coordinator.detailView)
        XCTAssertEqual(detailView.displayedTitle, "Greatest Hits")

        // ...and a failed load replaces it with the unavailable page rather
        // than silently hiding the overlay.
        await waitUntil {
            if case .unavailable = detailView.currentPage { return true }
            return false
        }
        XCTAssertTrue(coordinator.isVisible)
        guard case .unavailable(let page)? = detailView.currentPage else {
            return XCTFail("Expected unavailable page after sidebar preview load failure")
        }
        XCTAssertEqual(page.kind, .album)
        XCTAssertEqual(page.reason, .sourcesUnavailable)
        XCTAssertEqual(page.title, "Album unavailable")
        XCTAssertEqual(coordinator.navigation.current, .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
    }

    func testLoaderMapsNilBuildWithoutCallerCancellationToFailed() async throws {
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)],
            songs: MusicDetailTestSupport.songs([]),
            days: MusicDetailTestSupport.days([])
        )
        let store = DashboardStore.load(path: snapshot.dashboardPath)

        let cache = MusicDetailIndexCache()
        let gate = AsyncGate()
        gate.arm()
        let decodeStarted = expectation(description: "detached index build reached decode gate")
        gate.setOnWait { decodeStarted.fulfill() }
        await cache.setDecodeStartHookForTesting { await gate.waitIfArmed() }
        let loadTask = Task { await cache.load(store: store, beside: snapshot.dashboardPath) }
        await fulfillment(of: [decodeStarted], timeout: 3)

        // Cancelling the in-flight build via clear() makes the detached build
        // return nil while this caller stays uncancelled: that is a failed
        // load, not a stale/superseded one.
        await cache.clear()
        gate.release()
        let result = await loadTask.value
        await cache.setDecodeStartHookForTesting(nil)
        if case .failed = result {} else {
            XCTFail("Expected .failed for nil build without caller cancellation, got \(result)")
        }
    }

    @MainActor
    func testCoordinatorBackInvalidatesInFlightReplacementLoadAndOpenBeforeAttachIsNoOp() async throws {
        _ = NSApplication.shared
        let index = makeIndex()

        let unattachedOriginCalls = LockedCounter()
        let unattachedLoadCalls = LockedCounter()
        let unattached = MusicDetailCoordinator(
            store: makeStore(),
            hostView: nil,
            indexLoader: { _, _ in
                unattachedLoadCalls.increment()
                return .loaded(index)
            },
            makeOrigin: {
                unattachedOriginCalls.increment()
                return MusicOriginState(section: .overview)
            }
        )
        unattached.open(.artist(id: nil, name: "Artist A"))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(unattachedOriginCalls.value, 0)
        XCTAssertEqual(unattachedLoadCalls.value, 0)
        XCTAssertEqual(unattached.navigation.depth, 0)
        XCTAssertNil(unattached.currentIndex)
        XCTAssertFalse(unattached.isVisible)

        // Attached coordinator: Back during a suspended replacement load cancels/invalidates it.
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let sourceButton = NSButton(title: "Source", target: nil, action: nil)
        sourceButton.frame = NSRect(x: 10, y: 10, width: 80, height: 28)
        let host = NSView(frame: root.bounds)
        host.isHidden = true
        root.addSubview(sourceButton)
        root.addSubview(host)

        let window = NSWindow(
            contentRect: root.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }

        let gate = AsyncGate()
        let coordinator = MusicDetailCoordinator(
            store: makeStore(),
            hostView: host,
            indexLoader: { _, _ in
                await gate.waitIfArmed()
                return .loaded(index)
            },
            makeOrigin: { MusicOriginState(section: .overview) }
        )

        let initialCommit = expectation(description: "initial coordinator load committed")
        coordinator.onCommitRoute = { initialCommit.fulfill() }
        XCTAssertTrue(window.makeFirstResponder(sourceButton))
        coordinator.open(.artist(id: nil, name: "Artist A"))
        await fulfillment(of: [initialCommit], timeout: 3)
        coordinator.onCommitRoute = nil
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))

        let detailView = try XCTUnwrap(coordinator.detailView)
        detailView.onNavigate?(.album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        XCTAssertEqual(coordinator.navigation.depth, 2)
        gate.arm()
        let firstWait = expectation(description: "replacement load waiting at gate")
        gate.setOnWait { firstWait.fulfill() }
        coordinator.open(.song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"))
        await fulfillment(of: [firstWait], timeout: 3)
        gate.setOnWait(nil)
        XCTAssertTrue(gate.isWaiting)
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 1)
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))
        gate.release()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(coordinator.navigation.depth, 1)
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))

        XCTAssertTrue(coordinator.handleForward())
        XCTAssertEqual(coordinator.navigation.current, .album(id: nil, title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertTrue(coordinator.handleForward())
        XCTAssertEqual(coordinator.navigation.current, .artist(id: nil, name: "Artist A"))
        XCTAssertTrue(coordinator.isVisible)
        detailView.onNavigate?(.song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"))
        XCTAssertFalse(coordinator.handleForward())
        XCTAssertTrue(coordinator.handleBack())

        gate.arm()
        let secondWait = expectation(description: "late load waiting at gate")
        gate.setOnWait { secondWait.fulfill() }
        coordinator.open(.song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"))
        await fulfillment(of: [secondWait], timeout: 3)
        gate.setOnWait(nil)
        XCTAssertTrue(gate.isWaiting)
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 0)
        XCTAssertTrue(window.firstResponder === sourceButton)

        // Releasing the late load must NOT reopen the overlay or mutate navigation.
        gate.release()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 0)
        XCTAssertNil(coordinator.navigation.current)
        XCTAssertTrue(window.firstResponder === sourceButton)
    }

    @MainActor
    func testSongChooserShowsTrustworthyMetadataFallbackTrackIDAndLocalArtwork() async throws {
        _ = NSApplication.shared
        let store = MusicDetailTestSupport.store([])
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "choice-meta", "Chooser Title", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 3, ms: 300)],
                recordingKey: "isrc:chooser-one", isrc: "US-S1Z-24-00011",
                albumTitle: "Chooser Album", genre: "Pop", durationMS: 180_000,
                catalogID: "123456", identityStatus: "confirmed", metadataSource: "metadata"
            ),
            MusicDetailTestSupport.song(
                "choice-fallback", "Chooser Title", artist: "Artist A",
                months: [MusicDetailTestSupport.month("2024-03", plays: 1, ms: 100)],
                recordingKey: "isrc:chooser-two", isrc: "US-S1Z-24-00012"
            )
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs)

        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let appCache = AppArtworkCache(directoryURL: dir.appendingPathComponent("app-cache", isDirectory: true))
        try appCache.ensureDirectories()
        let snapshotURL = dir.appendingPathComponent("listening.duckdb")
        let artworkRoot = ArtworkStore.artworkRootURL(beside: snapshotURL)
        let imageData = makeDetailPNG(width: 24, height: 24, red: 0.8, green: 0.2, blue: 0.1)
        let imageURL = artworkRoot.appendingPathComponent("images/chooser.png")
        try FileManager.default.createDirectory(at: imageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try imageData.write(to: imageURL)
        let entry = ArtworkEntry(
            id: "chooser-entry",
            file: "images/chooser.png",
            contentHash: "synthetic",
            source: "synthetic",
            sourceFormat: "png",
            format: "png",
            byteSize: imageData.count,
            width: 24,
            height: 24
        )
        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [entry],
            index: ArtworkIndex(
                titleArtist: [try XCTUnwrap(ArtworkKeyHasher.titleArtist(title: "Chooser Title", artist: "Artist A")): entry.id],
                catalogId: [try XCTUnwrap(ArtworkKeyHasher.catalogID("123456")): entry.id]
            )
        )
        try JSONEncoder().encode(manifest).write(to: ArtworkStore.manifestURL(beside: snapshotURL))
        let library = try XCTUnwrap(CoverLibrary(
            sourcePath: snapshotURL.path,
            isRemoteFetchEnabled: { false },
            artworkCache: appCache
        ))

        let view = MusicDetailView(covers: library)
        view.show(index: index, route: .song(recordingID: nil, trackID: nil, id: nil, title: "Chooser Title", artist: "Artist A"), canGoBack: true)
        guard case .songChoices(_, _, let candidates)? = view.currentPage else {
            return XCTFail("Expected song choices")
        }
        XCTAssertEqual(Set(candidates.map(\.id)), ["choice-meta", "choice-fallback"])
        XCTAssertEqual(view.candidateButtons.count, 2)

        let first = try XCTUnwrap(candidates.first { $0.id == "choice-meta" })
        XCTAssertEqual(first.albumTitle, "Chooser Album")
        XCTAssertEqual(first.durationMS, 180_000)
        XCTAssertEqual(first.catalogID, "123456")
        XCTAssertTrue(first.chooserMetadataText.contains("Chooser Album"))
        XCTAssertTrue(first.chooserMetadataText.contains("Length 3m"))
        let fallback = try XCTUnwrap(candidates.first { $0.id == "choice-fallback" })
        XCTAssertNil(fallback.albumTitle)
        XCTAssertNil(fallback.durationMS)
        XCTAssertTrue(fallback.chooserMetadataText.contains("Track ID choice-fallback"))

        func collectTexts(in root: NSView) -> [String] {
            var texts: [String] = []
            if let label = root as? NSTextField, !label.stringValue.isEmpty {
                texts.append(label.stringValue)
            }
            for subview in root.subviews {
                texts.append(contentsOf: collectTexts(in: subview))
            }
            return texts
        }
        let texts = collectTexts(in: view.entityPageView)
        XCTAssertTrue(texts.contains { $0.contains("Chooser Album") })
        XCTAssertTrue(texts.contains { $0.contains("Length 3m") })
        XCTAssertTrue(texts.contains { $0.contains("Track ID choice-fallback") })

        func collectArtworkViews(in root: NSView) -> [AlbumArtView] {
            var views: [AlbumArtView] = []
            if let art = root as? AlbumArtView { views.append(art) }
            for subview in root.subviews {
                views.append(contentsOf: collectArtworkViews(in: subview))
            }
            return views
        }
        await waitUntil {
            collectArtworkViews(in: view.entityPageView).contains(where: { $0.artwork != nil })
        }
        XCTAssertTrue(
            collectArtworkViews(in: view.entityPageView).contains(where: { $0.artwork != nil }),
            "Chooser should show existing local artwork without live lookups"
        )
    }

    @MainActor
    func testDetailScopeFiltersSongArtistAlbumAndExploreMoreTogglesAllTime() throws {
        _ = NSApplication.shared
        let store = makeStore()
        let febDay = "2024-02-10"
        let marDay = "2024-03-10"
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song(
                "s1", "Track 1", artist: "Artist A",
                months: [
                    MusicDetailTestSupport.month("2024-02", plays: 4, skips: 1, ms: 4_000),
                    MusicDetailTestSupport.month("2024-03", plays: 9, skips: 2, ms: 9_000)
                ]
            )
        ])
        let days = MusicDetailTestSupport.days([
            (febDay, [MusicDetailTestSupport.dayRow(title: "Track 1", album: "Winter LP", artist: "Artist A", ms: 4_000, plays: 4, skips: 1)]),
            (marDay, [MusicDetailTestSupport.dayRow(title: "Track 1", album: "Spring LP", artist: "Artist A", ms: 9_000, plays: 9, skips: 2)])
        ])
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)

        let feb = MusicDetailScope(kind: .month(2024, 2), label: "Feb 2024")
        guard case .song(let scopedSong) = index.page(for: .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"), scope: feb, store: store) else {
            return XCTFail("Expected scoped song page")
        }
        XCTAssertEqual(scopedSong.record?.totalPlays, 4)
        XCTAssertEqual(scopedSong.record?.totalSkips, 1)
        XCTAssertEqual(scopedSong.record?.months.count, 1)
        XCTAssertEqual(scopedSong.observed?.observationDates, [febDay])
        XCTAssertEqual(scopedSong.observed?.albums.map(\.title), ["Winter LP"])

        // Rolling day window never substitutes monthly all-time Song totals.
        let dayWindow = MusicDetailScope(kind: .dayRange(startISO: marDay, endISO: marDay), label: "Mar 10, 2024")
        guard case .song(let daySong) = index.page(for: .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"), scope: dayWindow, store: store) else {
            return XCTFail("Expected day-window song page")
        }
        XCTAssertNil(daySong.record)
        XCTAssertEqual(daySong.observed?.observationDates, [marDay])
        XCTAssertEqual(daySong.observed?.observedMilliseconds, 9_000)

        guard case .artist(let scopedArtist) = index.page(for: .artist(id: nil, name: "Artist A"), scope: feb, store: store) else {
            return XCTFail("Expected scoped artist page")
        }
        XCTAssertEqual(scopedArtist.songs.first?.totalPlays, 4)
        XCTAssertEqual(scopedArtist.albums.map(\.title), ["Winter LP"])

        guard case .album(let emptyAlbum) = index.page(for: .album(id: nil, title: "Spring LP", artist: "Artist A", artistIsKnown: true), scope: feb, store: store) else {
            return XCTFail("Expected scoped album page")
        }
        XCTAssertEqual(emptyAlbum.observedMilliseconds, 0)
        XCTAssertTrue(emptyAlbum.tracks.isEmpty)
        XCTAssertTrue(emptyAlbum.notes.contains { $0.contains("Feb 2024") })

        // Scoped sidebar shows "Showing Feb 2024" once at top (no Explore more button) and View in Songs at bottom.
        let view = MusicDetailView()
        view.isSidebarMode = true
        view.show(index: index, route: .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"), scope: feb, originScope: feb, store: store, canGoBack: true)
        XCTAssertFalse(view.songPageView.scopeBar.isHidden)
        XCTAssertEqual(view.songPageView.scopeLabel.stringValue, "Showing Feb 2024")
        XCTAssertTrue(view.songPageView.exploreButton.isHidden)
        XCTAssertEqual(view.songPageView.openSongsButton.title, "View in Songs")
        XCTAssertTrue(view.songPageView.inspectorStack.arrangedSubviews.last === view.songPageView.openSongsButton)

        view.show(index: index, route: .song(recordingID: nil, trackID: nil, id: "s1", title: "Track 1", artist: "Artist A"), scope: .allTime, originScope: .allTime, store: store, canGoBack: true)
        XCTAssertTrue(view.songPageView.scopeBar.isHidden)
    }

}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(value: Bool) { self.storage = value }

    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() { lock.withLock { storage += 1 } }
    var value: Int { lock.withLock { storage } }
}

private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var onWaitHandler: (() -> Void)?

    var isWaiting: Bool {
        lock.withLock { waiter != nil }
    }

    func setOnWait(_ handler: (() -> Void)?) {
        lock.withLock { onWaitHandler = handler }
    }

    func arm() {
        lock.withLock { armed = true }
    }

    func waitIfArmed() async {
        let shouldWait = lock.withLock { armed }
        guard shouldWait else { return }
        await withCheckedContinuation { continuation in
            var resumeNow = false
            var notify: (() -> Void)?
            lock.withLock {
                if armed {
                    waiter = continuation
                    notify = onWaitHandler
                } else {
                    resumeNow = true
                }
            }
            if resumeNow {
                continuation.resume()
            }
            notify?()
        }
    }

    func release() {
        let pending: CheckedContinuation<Void, Never>? = lock.withLock {
            armed = false
            let current = waiter
            waiter = nil
            return current
        }
        pending?.resume()
    }
}
