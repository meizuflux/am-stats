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
    // MARK: Fixtures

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

    @MainActor
    private func allVisibleTexts(in view: NSView) -> [String] {
        var texts: [String] = []
        if let field = view as? NSTextField, !field.isHidden {
            texts.append(field.stringValue)
        }
        if let button = view as? NSButton, !button.isHidden {
            if !button.title.isEmpty { texts.append(button.title) }
            if let label = button.accessibilityLabel(), !label.isEmpty { texts.append(label) }
        }
        for subview in view.subviews where !subview.isHidden {
            texts.append(contentsOf: allVisibleTexts(in: subview))
        }
        return texts
    }

    @MainActor
    private func allTooltipsAndHelp(in view: NSView) -> [String] {
        var values: [String] = []
        if let toolTip = view.toolTip, !toolTip.isEmpty {
            values.append(toolTip)
        }
        if let help = view.accessibilityHelp(), !help.isEmpty {
            values.append(help)
        }
        for subview in view.subviews {
            values.append(contentsOf: allTooltipsAndHelp(in: subview))
        }
        return values
    }

    // MARK: Navigation model

    func testNavigationModelRetainsOriginFiltersSelectionFocusAndScroll() {
        let model = MusicNavigationModel()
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
            focusID: "overview.artist.row.1"
        )
        let artist = MusicRoute.artist(name: "The Band")
        let song = MusicRoute.song(id: "s1", title: "First Song", artist: "The Band")
        let album = MusicRoute.album(title: "First Album", artist: "The Band", artistIsKnown: true)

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

        let newerOrigin = MusicOriginState(section: .statistics, timeRange: .allTime, selectionID: "song-s1")
        model.open(song, from: newerOrigin)
        XCTAssertEqual(model.origin, newerOrigin)
        XCTAssertEqual(model.depth, 1)
    }

    // MARK: View navigation, back and links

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

        // Back availability + button, Escape, ⌘[ and cancelOperation.
        view.show(index: index, route: .artist(name: "Artist A"), canGoBack: false)
        XCTAssertTrue(view.backButton.isHidden)
        XCTAssertFalse(view.performBack())
        XCTAssertEqual(backCount, 0)

        view.show(index: index, route: .artist(name: "Artist A"), canGoBack: true)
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

        // Artist page: title, representative cover tooltip, song/album links, Songs action.
        view.show(index: index, route: .artist(name: "Artist A"), canGoBack: true)
        guard case .artist(let artistPage)? = view.currentPage else {
            return XCTFail("Expected artist page")
        }
        XCTAssertEqual(view.displayedTitle, "Artist A")
        XCTAssertTrue(artistPage.notes.contains { $0.contains("not added together") })
        XCTAssertEqual(view.navigationButtons.count, 3) // 2 songs + 1 album
        let albumButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true) })
        albumButton.performClick(nil)
        XCTAssertEqual(navigated.last, .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        let songButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .song(id: "s1", title: "Track 1", artist: "Artist A") })
        songButton.performClick(nil)
        XCTAssertEqual(navigated.last, .song(id: "s1", title: "Track 1", artist: "Artist A"))
        XCTAssertEqual(view.actionButtons.count, 1)
        view.actionButtons[0].performClick(nil)
        XCTAssertEqual(songsActions.last, MusicSongsAction(songID: nil, query: "Artist A"))

        // Album page: credited artist link + resolved heard tracks only.
        view.show(index: index, route: .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true), canGoBack: true)
        XCTAssertEqual(view.displayedTitle, "Greatest Hits")
        XCTAssertFalse(view.actionButtons.isEmpty)
        XCTAssertNotNil(view.navigationButtons.first { $0.route == .artist(name: "Artist A") })
        XCTAssertNotNil(view.navigationButtons.first { $0.route == .song(id: "s1", title: "Track 1", artist: "Artist A") })
        XCTAssertNotNil(view.navigationButtons.first { $0.route == .song(id: "s2", title: "Track 2", artist: "Artist A") })
        XCTAssertFalse(view.navigationButtons.contains { $0.route == .song(id: "s3", title: "Other Track", artist: "Artist B") })
        let albumArtistButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .artist(name: "Artist A") })
        albumArtistButton.performClick(nil)
        XCTAssertEqual(navigated.last, .artist(name: "Artist A"))
        let albumTrackButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .song(id: "s1", title: "Track 1", artist: "Artist A") })
        albumTrackButton.performClick(nil)
        XCTAssertEqual(navigated.last, .song(id: "s1", title: "Track 1", artist: "Artist A"))

        // Song page: dedicated SongDetailPageView, observes day-detail albums, visible artist & Songs controls directly.
        view.show(index: index, route: .song(id: "s1", title: nil, artist: nil), canGoBack: true)
        XCTAssertTrue(view.isShowingSongPage)
        XCTAssertEqual(view.contentStack.arrangedSubviews.count, 1)
        XCTAssertTrue(view.contentStack.arrangedSubviews.first === view.songPageView)
        XCTAssertFalse(view.songPageView.recordContentView.isHidden)
        XCTAssertEqual(view.songPageView.song?.id, "s1")
        XCTAssertFalse(view.songPageView.summaryLabel.stringValue.isEmpty)
        let calendar = try XCTUnwrap(view.songPageView.calendarView)
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(calendar.bounds.height, 180)
        XCTAssertEqual(view.displayedTitle, "Track 1")
        XCTAssertNil(view.entityPageView.superview)
        let songArtistButton = try XCTUnwrap(view.navigationButtons.first { $0.route == .artist(name: "Artist A") })
        XCTAssertFalse(songArtistButton.isHidden)
        XCTAssertTrue(songArtistButton === view.songPageView.artistButton)
        songArtistButton.performClick(nil)
        XCTAssertEqual(navigated.last, .artist(name: "Artist A"))
        let observedAlbum = try XCTUnwrap(view.navigationButtons.first { $0.route == .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true) })
        XCTAssertFalse(observedAlbum.isHidden)
        observedAlbum.performClick(nil)
        XCTAssertEqual(navigated.last, .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        XCTAssertEqual(view.actionButtons.count, 1)
        XCTAssertFalse(view.actionButtons[0].isHidden)
        XCTAssertTrue(view.actionButtons[0] === view.songPageView.openSongsButton)
        view.actionButtons[0].performClick(nil)
        XCTAssertEqual(songsActions.last, MusicSongsAction(songID: "s1", query: "Track 1"))

        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.hasAmbiguousLayout)
    }

    // MARK: Collision pickers and meaningful back navigation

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
            section: .statistics,
            timeRange: .allTime,
            selectionID: "statistics.song.Shared Title",
            scrollY: 250
        )
        let harness = MusicDetailFlowHarness(index: index)

        // Song title collision -> picker replaces top; back closes to untouched origin.
        harness.open(.song(id: nil, title: "Shared Title", artist: nil), from: origin)
        guard case .songChoices(let choiceTitle, _, let songCandidates)? = harness.view.currentPage else {
            return XCTFail("Expected song choices")
        }
        XCTAssertEqual(choiceTitle, "Shared Title")
        XCTAssertEqual(songCandidates.map(\.id), ["shared-a", "shared-b"])
        XCTAssertEqual(harness.view.candidateButtons.count, 2)
        let sharedB = try XCTUnwrap(harness.view.candidateButtons.first { $0.route == .song(id: "shared-b", title: "Shared Title", artist: "Artist B") })
        sharedB.performClick(nil)
        guard case .song(let resolvedB)? = harness.view.currentPage else {
            return XCTFail("Expected resolved song page")
        }
        XCTAssertEqual(resolvedB.record?.id, "shared-b")
        XCTAssertEqual(harness.navigation.depth, 1)
        XCTAssertEqual(harness.navigation.current, .song(id: "shared-b", title: "Shared Title", artist: "Artist B"))
        XCTAssertTrue(harness.view.performBack())
        XCTAssertTrue(harness.closed)
        XCTAssertEqual(harness.restoredOrigin, origin)
        XCTAssertEqual(harness.navigation.depth, 0)

        // Album title collision across credited artists -> picker then exact album, no merge.
        harness.closed = false
        harness.restoredOrigin = nil
        harness.open(.album(title: "Greatest Hits", artist: nil, artistIsKnown: false), from: origin)
        guard case .albumChoices(_, let albumCandidates)? = harness.view.currentPage else {
            return XCTFail("Expected album choices")
        }
        XCTAssertEqual(albumCandidates.map(\.artist), ["Artist B", "Artist A"])
        XCTAssertEqual(harness.view.candidateButtons.count, 2)
        let artistBAlbum = try XCTUnwrap(harness.view.candidateButtons.first { $0.route == .album(title: "Greatest Hits", artist: "Artist B", artistIsKnown: true) })
        artistBAlbum.performClick(nil)
        guard case .album(let resolvedAlbum)? = harness.view.currentPage else {
            return XCTFail("Expected resolved album page")
        }
        XCTAssertEqual(resolvedAlbum.artist, "Artist B")
        XCTAssertEqual(resolvedAlbum.tracks.map(\.title), ["Shared Title"])
        XCTAssertEqual(resolvedAlbum.observedMilliseconds, 200)
        XCTAssertEqual(resolvedAlbum.tracks.first?.songResolution, .resolved(id: "shared-b", title: "Shared Title", artist: "Artist B", route: .song(id: "shared-b", title: "Shared Title", artist: "Artist B")))
        XCTAssertEqual(harness.navigation.depth, 1)
        XCTAssertTrue(harness.view.performBack())
        XCTAssertEqual(harness.restoredOrigin, origin)

        // Album -> ambiguous track -> picker -> exact song -> Back returns to album -> Back closes.
        harness.closed = false
        harness.restoredOrigin = nil
        harness.open(.album(title: "Collide Album", artist: "Artist A", artistIsKnown: true), from: origin)
        guard case .album(let collideAlbum)? = harness.view.currentPage else {
            return XCTFail("Expected Collide Album page")
        }
        XCTAssertEqual(collideAlbum.tracks.first?.songResolution, .ambiguous(route: .song(id: nil, title: "Twin", artist: "Artist A"), candidateCount: 2))
        let ambiguousTrack = try XCTUnwrap(harness.view.navigationButtons.first { $0.route == .song(id: nil, title: "Twin", artist: "Artist A") })
        ambiguousTrack.performClick(nil)
        XCTAssertEqual(harness.navigation.depth, 2)
        guard case .songChoices(_, _, let twinCandidates)? = harness.view.currentPage else {
            return XCTFail("Expected twin song choices")
        }
        XCTAssertEqual(Set(twinCandidates.map(\.id)), ["twin-1", "twin-2"])
        let twin2 = try XCTUnwrap(harness.view.candidateButtons.first { $0.route == .song(id: "twin-2", title: "Twin", artist: "Artist A") })
        twin2.performClick(nil)
        guard case .song(let rewrittenTwin)? = harness.view.currentPage else {
            return XCTFail("Expected resolved twin page")
        }
        XCTAssertEqual(rewrittenTwin.record?.id, "twin-2")
        XCTAssertEqual(harness.navigation.depth, 2)
        XCTAssertEqual(harness.navigation.current, .song(id: "twin-2", title: "Twin", artist: "Artist A"))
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

    // MARK: Songs destination explicit action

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
        XCTAssertEqual(route, .song(id: "s2", title: "Track 2", artist: "Artist A"))
        XCTAssertEqual(origin.section, .songs)
        XCTAssertEqual(origin.selectionID, "s2")
        XCTAssertEqual(origin.searchQuery, "track 2")
        XCTAssertEqual(origin.sortRawValue, sortBefore)
        XCTAssertEqual(origin.scrollY ?? -1, scrollBefore, accuracy: 0.5)
        // Opening leaves the source selection, query and sort untouched.
        XCTAssertEqual(explorer.selectedSongID, selectedBefore)
        XCTAssertEqual(explorer.query, queryBefore)
        XCTAssertEqual(explorer.sort.rawValue, sortBefore)

        // Back returns the recorded Songs origin through the shared model.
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
        songsView.select(songID: "s2", query: "track 2")
        XCTAssertEqual(explorer.selectedSongID, "s2")
        XCTAssertEqual(explorer.query, "track 2")
        XCTAssertTrue(explorer.listTable.accessibilityPerformPress())

        var loadedPage: MusicDetailPage?
        for _ in 0..<400 {
            if let page = controller.musicDetailView?.currentPage,
               case .song(let songPage) = page, songPage.record != nil {
                loadedPage = page
                break
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        guard case .song(let songPage)? = loadedPage else {
            return XCTFail("Expected wired Songs action to open the selected song's all-history page")
        }
        XCTAssertEqual(songPage.record?.id, "s2")
        XCTAssertEqual(songPage.record?.title, "Track 2")
        XCTAssertEqual(controller.musicDetailView?.displayedTitle, "Track 2")

        let shell = try XCTUnwrap(window as? DashboardWindow)
        nav.select(.library)
        XCTAssertFalse(controller.musicDetailCoordinator.isVisible)
        XCTAssertTrue(shell.onNavigateBack?() == true)
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertTrue(controller.musicDetailCoordinator.isVisible)
        XCTAssertEqual(controller.musicNavigation.current, .song(id: "s2", title: "Track 2", artist: "Artist A"))

        let detailView = try XCTUnwrap(controller.musicDetailView)
        XCTAssertTrue(detailView.performBack())
        XCTAssertEqual(controller.currentSection, .songs)
        XCTAssertEqual(explorer.selectedSongID, "s2")
        XCTAssertEqual(explorer.query, "track 2")
        XCTAssertEqual(explorer.displayedSongs[try XCTUnwrap(explorer.listTable.selectedRowIndexes.first)].id, "s2")
    }

    // MARK: Missing / empty / partial view states

    @MainActor
    func testViewDistinguishesUnavailableEmptyMissingAndPartialStates() throws {
        _ = NSApplication.shared
        let store = makeStore()

        // Available but empty sources.
        let emptyIndex = MusicDetailTestSupport.index(
            store: store,
            songs: MusicDetailTestSupport.songs([]),
            days: DayDetailArchive(days: [:])
        )
        let view = MusicDetailView()
        view.show(index: emptyIndex, route: .artist(name: "Artist A"), canGoBack: true)
        var texts = allVisibleTexts(in: view)
        XCTAssertTrue(texts.contains { $0.contains("No songs in songs.json credit this artist.") })
        XCTAssertTrue(texts.contains { $0.contains("No album credits in days.json match this artist.") })
        XCTAssertFalse(texts.contains { $0.contains("Unavailable — songs.json") })
        XCTAssertFalse(texts.contains { $0.contains("Unavailable — days.json") })
        XCTAssertTrue(view.navigationButtons.isEmpty)
        XCTAssertEqual(view.actionButtons.count, 1)

        // Missing sources are unavailable, not empty.
        let missingIndex = MusicDetailTestSupport.index(store: store, songs: nil, days: nil)
        view.show(index: missingIndex, route: .artist(name: "Artist A"), canGoBack: true)
        texts = allVisibleTexts(in: view)
        XCTAssertTrue(texts.contains { $0.contains("Unavailable — songs.json is missing beside dashboard.json.") })
        XCTAssertTrue(texts.contains { $0.contains("Unavailable — days.json is missing beside dashboard.json.") })
        XCTAssertTrue(view.navigationButtons.isEmpty)

        // Missing entity: no links or actions, cover hidden.
        view.show(index: missingIndex, route: .artist(name: "Ghost"), canGoBack: true)
        guard case .unavailable(let ghostPage)? = view.currentPage else {
            return XCTFail("Expected unavailable page")
        }
        XCTAssertEqual(ghostPage.reason, .notFound)
        XCTAssertEqual(view.entityPageView.titleLabel.stringValue, "Artist not found")
        XCTAssertTrue(view.entityPageView.subtitleLabel.stringValue.contains("Ghost"))
        XCTAssertTrue(view.navigationButtons.isEmpty)
        XCTAssertTrue(view.candidateButtons.isEmpty)
        XCTAssertTrue(view.actionButtons.isEmpty)
        XCTAssertTrue(view.entityPageView.cover.isHidden)

        // Album unavailable when days.json is missing.
        view.show(index: missingIndex, route: .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true), canGoBack: true)
        guard case .unavailable(let albumUnavailable)? = view.currentPage else {
            return XCTFail("Expected unavailable album")
        }
        XCTAssertEqual(albumUnavailable.reason, .sourcesUnavailable)
        XCTAssertEqual(view.entityPageView.titleLabel.stringValue, "Album unavailable")
        XCTAssertTrue(view.entityPageView.subtitleLabel.stringValue.contains("days.json is missing"))
        XCTAssertTrue(view.navigationButtons.isEmpty)

        // Album with no credited artist: no artist link, explicit "Artist not credited".
        let uncreditedDays = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Orphan Track", album: "No Credits", artist: nil, ms: 500)
            ])
        ])
        let uncreditedIndex = MusicDetailTestSupport.index(store: store, songs: MusicDetailTestSupport.songs([]), days: uncreditedDays)
        view.show(index: uncreditedIndex, route: .album(title: "No Credits", artist: nil, artistIsKnown: true), canGoBack: true)
        XCTAssertFalse(view.navigationButtons.contains { $0.route?.kind == .artist })
        XCTAssertFalse(view.navigationButtons.contains { $0.route?.kind == .song })
        XCTAssertTrue(allVisibleTexts(in: view).contains { $0.contains("Artist not credited") })

        // Partial song only in days.json: honest header, no SongDetailView, observed album link + Songs action.
        let partialDays = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Only In Days", album: "Basement Tapes", artist: "Artist A", ms: 700)
            ])
        ])
        let partialIndex = MusicDetailTestSupport.index(store: store, songs: MusicDetailTestSupport.songs([]), days: partialDays)
        view.show(index: partialIndex, route: .song(id: nil, title: "Only In Days", artist: "Artist A"), canGoBack: true)
        guard case .song(let partialSong)? = view.currentPage else {
            return XCTFail("Expected partial song page")
        }
        XCTAssertTrue(partialSong.isPartial)
        XCTAssertNil(partialSong.record)
        XCTAssertTrue(view.songPageView.recordContentView.isHidden)
        XCTAssertFalse(view.songPageView.dayOnlyHero.isHidden)
        XCTAssertEqual(view.displayedTitle, "Only In Days")
        XCTAssertTrue(view.songPageView.dayOnlyStats.stringValue.contains("Observed in day detail only"))
        XCTAssertTrue(view.songPageView.notesLabel.stringValue.contains("not in songs.json"))
        let dayOnlyArtist = try XCTUnwrap(view.navigationButtons.first { $0.route == .artist(name: "Artist A") })
        XCTAssertTrue(dayOnlyArtist === view.songPageView.dayOnlyArtistButton)
        XCTAssertFalse(dayOnlyArtist.isHidden)
        XCTAssertTrue(view.navigationButtons.contains { $0.route == .album(title: "Basement Tapes", artist: "Artist A", artistIsKnown: true) })
        var opened: [MusicSongsAction] = []
        view.onOpenSongs = { opened.append($0) }
        let openSongs = try XCTUnwrap(view.actionButtons.first)
        XCTAssertTrue(openSongs === view.songPageView.openSongsButton)
        openSongs.performClick(nil)
        XCTAssertEqual(opened.last, MusicSongsAction(songID: nil, query: "Only In Days"))
    }

    // MARK: Artwork preference, representative covers and opt-out

    @MainActor
    func testArtworkPreferenceRepresentativeCoverAndOptOutNeverChangeIdentity() async throws {
        _ = NSApplication.shared
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let artworkDir = dir.appendingPathComponent("artwork")
        let imagesDir = artworkDir.appendingPathComponent("images")
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        let entryA = ArtworkEntry(id: "cover-a", file: "images/cover-a.png", contentHash: "a", source: "synthetic", sourceFormat: "png", format: "png", byteSize: 0, width: 24, height: 24)
        let entryB = ArtworkEntry(id: "cover-b", file: "images/cover-b.png", contentHash: "b", source: "synthetic", sourceFormat: "png", format: "png", byteSize: 0, width: 32, height: 32)
        let entrySolo = ArtworkEntry(id: "cover-solo", file: "images/cover-solo.png", contentHash: "s", source: "synthetic", sourceFormat: "png", format: "png", byteSize: 0, width: 20, height: 20)
        try makeDetailPNG(width: 24, height: 24, red: 0.1, green: 0.8, blue: 0.2).write(to: imagesDir.appendingPathComponent("cover-a.png"))
        try makeDetailPNG(width: 32, height: 32, red: 0.9, green: 0.2, blue: 0.2).write(to: imagesDir.appendingPathComponent("cover-b.png"))
        try makeDetailPNG(width: 20, height: 20, red: 0.2, green: 0.3, blue: 0.9).write(to: imagesDir.appendingPathComponent("cover-solo.png"))

        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [entryA, entryB, entrySolo],
            index: ArtworkIndex(
                albumArtist: [
                    ArtworkKeyHasher.albumArtist(album: "Greatest Hits", artist: "Artist A")!: entryA.id,
                    ArtworkKeyHasher.albumArtist(album: "Greatest Hits", artist: "Artist B")!: entryB.id
                ],
                titleArtist: [
                    ArtworkKeyHasher.titleArtist(title: "Solo Song", artist: "Solo")!: entrySolo.id
                ],
                catalogId: [:]
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: artworkDir.appendingPathComponent("manifest.json"))
        let snapshotPath = dir.appendingPathComponent("dashboard.json").path

        let index = makeIndex()
        let covers = try XCTUnwrap(CoverLibrary(
            sourcePath: snapshotPath,
            isRemoteFetchEnabled: { false },
            requireVisibleWindow: false,
            scrollDebounce: 0,
            catalogIDResolver: { _, _ in nil }
        ))
        XCTAssertFalse(covers.canFetchRemotely)

        let harness = MusicDetailFlowHarness(index: index, covers: covers, sourcePath: snapshotPath)
        let view = harness.view

        // Album A prefers its own album cover (24x24), not the colliding title's B cover (32x32).
        view.show(index: index, route: .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true), canGoBack: true)
        if let request = view.entityPageView.cover.request { await request.value }
        XCTAssertEqual(view.entityPageView.cover.artwork?.size, NSSize(width: 24, height: 24))
        XCTAssertTrue(view.entityPageView.cover.toolTip?.contains("Artist A") == true)
        guard case .album(let albumA)? = view.currentPage else { return XCTFail("Expected album A") }
        XCTAssertEqual(albumA.artist, "Artist A")
        XCTAssertEqual(albumA.tracks.map(\.title), ["Track 1", "Track 2"])

        // Album B gets its own distinct cover (32x32); identity remains B with only B's track.
        view.show(index: index, route: .album(title: "Greatest Hits", artist: "Artist B", artistIsKnown: true), canGoBack: true)
        if let request = view.entityPageView.cover.request { await request.value }
        XCTAssertEqual(view.entityPageView.cover.artwork?.size, NSSize(width: 32, height: 32))
        guard case .album(let albumB)? = view.currentPage else { return XCTFail("Expected album B") }
        XCTAssertEqual(albumB.artist, "Artist B")
        XCTAssertEqual(albumB.tracks.map(\.title), ["Other Track"])

        // Artist representative cover uses the most-played resolved song, labelled as representative.
        view.show(index: index, route: .artist(name: "Solo"), canGoBack: true)
        if let request = view.entityPageView.cover.request { await request.value }
        XCTAssertEqual(view.entityPageView.cover.artwork?.size, NSSize(width: 20, height: 20))
        XCTAssertTrue(view.entityPageView.cover.toolTip?.contains("Representative song cover: Solo Song") == true)
        XCTAssertTrue(view.entityPageView.cover.accessibilityText?.contains("Representative song cover for Solo Song") == true)
        XCTAssertTrue(view.navigationButtons.contains { $0.route == .song(id: "solo1", title: "Solo Song", artist: "Solo") })
        XCTAssertFalse(view.navigationButtons.contains { $0.route == .song(id: "s1", title: "Track 1", artist: "Artist A") })

        // Missing local artwork falls back to a placeholder; opt-out never triggers remote fetch.
        let noArtDays = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Uncovered Track", album: "No Art Album", artist: "Artist N", ms: 400)
            ])
        ])
        let noArtIndex = MusicDetailTestSupport.index(
            store: MusicDetailTestSupport.store([MusicDetailTestSupport.row(0, artist: "Artist N", genre: "Pop", milliseconds: 400)]),
            songs: MusicDetailTestSupport.songs([]),
            days: noArtDays
        )
        view.show(index: noArtIndex, route: .album(title: "No Art Album", artist: "Artist N", artistIsKnown: true), canGoBack: true)
        if let request = view.entityPageView.cover.request { await request.value }
        XCTAssertNil(view.entityPageView.cover.artwork)
        XCTAssertTrue(view.entityPageView.cover.toolTip?.contains("No Art Album") == true)
        XCTAssertFalse(covers.canFetchRemotely)
        guard case .album(let noArtAlbum)? = view.currentPage else { return XCTFail("Expected no-art album") }
        XCTAssertEqual(noArtAlbum.artist, "Artist N")
        XCTAssertEqual(noArtAlbum.tracks.map(\.title), ["Uncovered Track"])

        // CoverLibrary without local entries at all still renders placeholder with zero links broken.
        view.show(index: index, route: .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true), canGoBack: true)
        if let request = view.entityPageView.cover.request { await request.value }
        XCTAssertNotNil(view.entityPageView.cover.artwork) // local artwork still wins when remote opt-out is on
    }

    // MARK: Dark appearance and layout

    @MainActor
    func testDetailViewKeepsFixedDarkTokensAndLaysOutAcrossPages() throws {
        _ = NSApplication.shared
        let index = makeIndex()
        let view = MusicDetailView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 680),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }

        let routes: [MusicRoute] = [
            .artist(name: "Artist A"),
            .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true),
            .song(id: "s1", title: nil, artist: nil),
            .artist(name: "Ghost")
        ]
        let aqua = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        for route in routes {
            for appearance in [aqua, dark] {
                view.appearance = appearance
                view.show(index: index, route: route, canGoBack: true)
                view.refreshAppearance()
                view.layoutSubtreeIfNeeded()
                XCTAssertFalse(view.hasAmbiguousLayout)
                XCTAssertEqual(view.contentStack.arrangedSubviews.count, 1)
                if view.isShowingSongPage {
                    XCTAssertEqual(view.songPageView.titleLabel.textColor, Theme.textPrimary)
                    XCTAssertEqual(view.songPageView.summaryLabel.textColor, Theme.textSecondary)
                    XCTAssertEqual(view.songPageView.notesLabel.textColor, Theme.textTertiary)
                } else {
                    XCTAssertEqual(view.entityPageView.titleLabel.textColor, Theme.textPrimary)
                    XCTAssertEqual(view.entityPageView.subtitleLabel.textColor, Theme.textSecondary)
                    XCTAssertEqual(view.entityPageView.notesLabel.textColor, Theme.textTertiary)
                    XCTAssertEqual(view.entityPageView.eyebrowLabel.textColor, Theme.textTertiary)
                }
                XCTAssertLessThanOrEqual(view.contentStack.frame.width, 980)
                XCTAssertGreaterThan(view.scrollView.frame.width, 100)
            }
        }
    }

    // MARK: Focused review regressions

    @MainActor
    func testTechnicalProvenanceMovesToTooltipsAndAccessibility() throws {
        _ = NSApplication.shared
        let index = makeIndex()
        let view = MusicDetailView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }

        view.show(index: index, route: .artist(name: "Artist A"), canGoBack: true)
        view.layoutSubtreeIfNeeded()
        let artistTexts = allVisibleTexts(in: view)
        XCTAssertFalse(artistTexts.contains { $0.contains("dashboard.json · credited time") })
        XCTAssertFalse(artistTexts.contains { $0.contains("songs.json · Daily Tracks") })
        XCTAssertFalse(artistTexts.contains { $0.contains("days.json · observed album") })
        let provenance = allTooltipsAndHelp(in: view)
        XCTAssertTrue(provenance.contains { $0.contains("dashboard.json · credited time and genres · all-history") })
        XCTAssertTrue(provenance.contains { $0.contains("songs.json · Daily Tracks plays, skips and time") })
        XCTAssertTrue(provenance.contains { $0.contains("days.json · observed album + credited artist rows") })

        view.show(index: index, route: .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true), canGoBack: true)
        let albumTexts = allVisibleTexts(in: view)
        XCTAssertFalse(albumTexts.contains { $0.contains("days.json · Artist A") })
        XCTAssertFalse(albumTexts.contains { $0.contains("days.json · observed titles") })
        XCTAssertTrue(allTooltipsAndHelp(in: view).contains { $0.contains("days.json · observed titles for this album credit") })

        // Collision picker keeps song IDs out of visible footer text but exposes them via tooltip/AX.
        let collisionSongs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("shared-a", "Shared Title", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 10, ms: 1_000)]),
            MusicDetailTestSupport.song("shared-b", "Shared Title", artist: "Artist B", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 900)])
        ])
        let collisionIndex = MusicDetailTestSupport.index(
            store: makeStore(),
            songs: collisionSongs,
            days: MusicDetailTestSupport.days([])
        )
        view.show(index: collisionIndex, route: .song(id: nil, title: "Shared Title", artist: nil), canGoBack: true)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(allVisibleTexts(in: view).contains { $0.contains("ID shared-") })
        let sharedB = try XCTUnwrap(view.candidateButtons.first { $0.route == .song(id: "shared-b", title: "Shared Title", artist: "Artist B") })
        XCTAssertTrue(sharedB.toolTip?.contains("Song ID shared-b") == true)
        XCTAssertTrue(sharedB.accessibilityHelp()?.contains("Song ID shared-b") == true)
    }

    @MainActor
    func testSongBehaviorLoadsOffMainAndSongDetailHeightTracksAllMonths() async throws {
        _ = NSApplication.shared
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Keep all synthetic months on or before the dashboard end date.
        func recentMonths(_ count: Int) -> [SongMonth] {
            let endMonthIndex = 2024 * 12 + 2 // 2024-03, matching the synthetic end date.
            return (0..<count).map { index in
                let monthIndex = endMonthIndex - (count - 1 - index)
                let month = String(format: "%04d-%02d", monthIndex / 12, monthIndex % 12 + 1)
                return MusicDetailTestSupport.month(month, plays: index + 1, ms: Int64((index + 1) * 1_000))
            }
        }
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s1", "Short Song", artist: "Artist A", months: recentMonths(2)),
            MusicDetailTestSupport.song("s2", "Ten Month Song", artist: "Artist A", months: recentMonths(10)),
            MusicDetailTestSupport.song("s3", "Twelve Month Song", artist: "Artist A", months: recentMonths(12))
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Short Song", album: "Album", artist: "Artist A", ms: 500)
            ])
        ])
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)],
            songs: songs,
            days: days
        )
        let behaviorJSON = #"{"schemaVersion":1,"through":"2024-03-15","songs":[{"id":"s1","months":[{"month":"2024-03","plays":5,"skips":1,"milliseconds":2500}]}]}"#
        try Data(behaviorJSON.utf8).write(to: dir.appendingPathComponent("song_behavior.json"))

        let store = DashboardStore.load(path: snapshot.dashboardPath)
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)
        let view = MusicDetailView(sourcePath: snapshot.dashboardPath)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 800),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }

        view.show(index: index, route: .song(id: "s1", title: nil, artist: nil), canGoBack: true)
        // The behavior file must not be decoded synchronously on main during render,
        // and the in-flight state must not flash the missing-file placeholder.
        let behaviorSection = view.songPageView.behaviorSectionView
        XCTAssertNil(behaviorSection.behaviorArchive)
        XCTAssertEqual(behaviorSection.summaryLabel.stringValue, "Loading behavior data…")
        XCTAssertFalse(behaviorSection.summaryLabel.stringValue.contains("just song-behavior"))
        for _ in 0..<200 {
            if behaviorSection.behaviorArchive != nil { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(behaviorSection.behaviorArchive?.songs.map(\.id), ["s1"])
        let monthlyView = view.songPageView.monthlyTableView
        XCTAssertTrue(monthlyView.showsChart)
        monthlyView.viewToggleButton.performClick(nil)
        XCTAssertFalse(monthlyView.showsChart)
        view.layoutSubtreeIfNeeded()
        let twoMonthHeight = view.songPageView.recordContentView.frame.height
        XCTAssertGreaterThan(twoMonthHeight, 0)
        XCTAssertFalse(view.hasAmbiguousLayout)
        XCTAssertFalse(view.songPageView.hasAmbiguousLayout)

        view.show(index: index, route: .song(id: "s2", title: nil, artist: nil), canGoBack: true)
        XCTAssertTrue(monthlyView.showsChart)
        monthlyView.viewToggleButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        let tenMonthHeight = view.songPageView.recordContentView.frame.height
        view.show(index: index, route: .song(id: "s3", title: nil, artist: nil), canGoBack: true)
        monthlyView.viewToggleButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        let twelveMonthHeight = view.songPageView.recordContentView.frame.height
        XCTAssertGreaterThan(tenMonthHeight, twoMonthHeight)
        // A fixed height capped at six months used to make these identical.
        XCTAssertGreaterThan(twelveMonthHeight, tenMonthHeight)
        XCTAssertFalse(view.hasAmbiguousLayout)
        XCTAssertFalse(view.songPageView.hasAmbiguousLayout)
    }

    @MainActor
    func testEmbeddedSongDetailHidesDuplicateOpenHistoryActionAndLibraryRowIsButton() throws {
        _ = NSApplication.shared
        let index = makeIndex()
        let view = MusicDetailView()
        view.show(index: index, route: .song(id: "s1", title: nil, artist: nil), canGoBack: true)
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
    func testSongBehaviorReloadsWhenFileReplacedAndCancelAllowsRetry() async throws {
        _ = NSApplication.shared
        let dir = MusicDetailTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let songs = MusicDetailTestSupport.songs([
            MusicDetailTestSupport.song("s1", "Track 1", artist: "Artist A", months: [MusicDetailTestSupport.month("2024-03", plays: 5, ms: 2_500)])
        ])
        let days = MusicDetailTestSupport.days([
            (MusicDetailTestSupport.dayISO(0), [
                MusicDetailTestSupport.dayRow(title: "Track 1", album: "Album", artist: "Artist A", ms: 500)
            ])
        ])
        let snapshot = try MusicDetailTestSupport.writeSnapshot(
            directory: dir,
            rows: [MusicDetailTestSupport.row(0, artist: "Artist A", genre: "Pop", milliseconds: 1_000)],
            songs: songs,
            days: days
        )
        let behaviorURL = dir.appendingPathComponent("song_behavior.json")
        let v1 = #"{"schemaVersion":1,"through":"2024-03-15","songs":[{"id":"s1","months":[{"month":"2024-03","plays":5,"skips":1,"milliseconds":2500}]}]}"#
        try Data(v1.utf8).write(to: behaviorURL, options: .atomic)

        let store = DashboardStore.load(path: snapshot.dashboardPath)
        let index = MusicDetailTestSupport.index(store: store, songs: songs, days: days)
        let view = MusicDetailView(sourcePath: snapshot.dashboardPath)

        // Cancel immediately after kicking off a load; re-showing must retry and succeed.
        view.show(index: index, route: .song(id: "s1", title: nil, artist: nil), canGoBack: true)
        view.cancelPendingBehaviorLoad()
        view.show(index: index, route: .song(id: "s1", title: nil, artist: nil), canGoBack: true)
        for _ in 0..<200 {
            if view.songPageView.behaviorSectionView.behaviorArchive != nil { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(view.songPageView.behaviorSectionView.behaviorArchive?.songs.map(\.id), ["s1"])

        // Atomic replacement changes inode/stamp and triggers reload on next song render.
        let v2 = #"{"schemaVersion":1,"through":"2024-03-15","songs":[{"id":"s2","months":[{"month":"2024-03","plays":2,"skips":0,"milliseconds":1000}]}]}"#
        try Data(v2.utf8).write(to: behaviorURL, options: .atomic)
        view.show(index: index, route: .song(id: "s1", title: nil, artist: nil), canGoBack: true)
        for _ in 0..<200 {
            if view.songPageView.behaviorSectionView.behaviorArchive?.songs.map(\.id) == ["s2"] { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(view.songPageView.behaviorSectionView.behaviorArchive?.songs.map(\.id), ["s2"])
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

        // Navigation stays uncommitted until the async load completes; dismissing cancels cleanly.
        controller.openMusicDetail(.song(id: "s1", title: "Track 1", artist: "Artist A"))
        XCTAssertEqual(controller.musicNavigation.depth, 0)
        controller.dismissMusicDetail()
        XCTAssertEqual(controller.musicNavigation.depth, 0)

        XCTAssertTrue(window.makeFirstResponder(sourceButton))
        sourceButton.onActivate?()
        for _ in 0..<400 {
            if case .song(let songPage)? = controller.musicDetailView?.currentPage, songPage.record?.id == "s2" {
                break
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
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

        let expectedOrigin = MusicOriginState(section: .statistics, timeRange: .allTime, scrollY: 120)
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
        coordinator.open(.artist(name: "Artist A"))
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(originCalls, 1)
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 0)
        XCTAssertTrue(window.firstResponder === sourceButton)

        // Loaded route commits origin, shows overlay, wires Open in Songs, and
        // preserves stack coherence when a subsequent open returns .stale.
        shouldReturnStale.value = false
        coordinator.open(.artist(name: "Artist A"))
        for _ in 0..<100 where !coordinator.isVisible {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.origin, expectedOrigin)
        XCTAssertEqual(coordinator.navigation.current, .artist(name: "Artist A"))

        shouldReturnStale.value = true
        coordinator.open(.song(id: "s1", title: "Track 1", artist: "Artist A"))
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.current, .artist(name: "Artist A"))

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
    func testCoordinatorBackInvalidatesInFlightReplacementLoadAndOpenBeforeAttachIsNoOp() async throws {
        _ = NSApplication.shared
        let index = makeIndex()

        // Unattached coordinator: open is an explicit no-op.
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
        unattached.open(.artist(name: "Artist A"))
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

        XCTAssertTrue(window.makeFirstResponder(sourceButton))
        coordinator.open(.artist(name: "Artist A"))
        for _ in 0..<100 where !coordinator.isVisible {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.current, .artist(name: "Artist A"))

        // Start a suspended replacement load while on depth 2, then Back to depth 1.
        let detailView = try XCTUnwrap(coordinator.detailView)
        detailView.onNavigate?(.album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        XCTAssertEqual(coordinator.navigation.depth, 2)
        gate.arm()
        coordinator.open(.song(id: "s1", title: "Track 1", artist: "Artist A"))
        for _ in 0..<100 where !gate.isWaiting {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.navigation.depth, 1)
        XCTAssertEqual(coordinator.navigation.current, .artist(name: "Artist A"))
        gate.release()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(coordinator.navigation.depth, 1)
        XCTAssertEqual(coordinator.navigation.current, .artist(name: "Artist A"))

        XCTAssertTrue(coordinator.handleForward())
        XCTAssertEqual(coordinator.navigation.current, .album(title: "Greatest Hits", artist: "Artist A", artistIsKnown: true))
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertTrue(coordinator.handleBack())
        XCTAssertFalse(coordinator.isVisible)
        XCTAssertTrue(coordinator.handleForward())
        XCTAssertEqual(coordinator.navigation.current, .artist(name: "Artist A"))
        XCTAssertTrue(coordinator.isVisible)
        detailView.onNavigate?(.song(id: "s1", title: "Track 1", artist: "Artist A"))
        XCTAssertFalse(coordinator.handleForward())
        XCTAssertTrue(coordinator.handleBack())

        // Start a suspended replacement load at depth 1, then Back to origin (closes overlay).
        gate.arm()
        coordinator.open(.song(id: "s1", title: "Track 1", artist: "Artist A"))
        for _ in 0..<100 where !gate.isWaiting {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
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

        // Month scope filters Song record, observed calendar, Artist and Album accurately.
        let feb = MusicDetailScope(kind: .month(2024, 2), label: "Feb 2024")
        guard case .song(let scopedSong) = index.page(for: .song(id: "s1", title: "Track 1", artist: "Artist A"), scope: feb, store: store) else {
            return XCTFail("Expected scoped song page")
        }
        XCTAssertEqual(scopedSong.record?.totalPlays, 4)
        XCTAssertEqual(scopedSong.record?.totalSkips, 1)
        XCTAssertEqual(scopedSong.record?.months.count, 1)
        XCTAssertEqual(scopedSong.observed?.observationDates, [febDay])
        XCTAssertEqual(scopedSong.observed?.albums.map(\.title), ["Winter LP"])

        // Rolling day window never substitutes monthly all-time Song totals.
        let dayWindow = MusicDetailScope(kind: .dayRange(startISO: marDay, endISO: marDay), label: "Mar 10, 2024")
        guard case .song(let daySong) = index.page(for: .song(id: "s1", title: "Track 1", artist: "Artist A"), scope: dayWindow, store: store) else {
            return XCTFail("Expected day-window song page")
        }
        XCTAssertNil(daySong.record)
        XCTAssertEqual(daySong.observed?.observationDates, [marDay])
        XCTAssertEqual(daySong.observed?.observedMilliseconds, 9_000)

        // Artist & Album scoping filter rows accurately.
        guard case .artist(let scopedArtist) = index.page(for: .artist(name: "Artist A"), scope: feb, store: store) else {
            return XCTFail("Expected scoped artist page")
        }
        XCTAssertEqual(scopedArtist.songs.first?.totalPlays, 4)
        XCTAssertEqual(scopedArtist.albums.map(\.title), ["Winter LP"])

        guard case .album(let emptyAlbum) = index.page(for: .album(title: "Spring LP", artist: "Artist A", artistIsKnown: true), scope: feb, store: store) else {
            return XCTFail("Expected scoped album page")
        }
        XCTAssertEqual(emptyAlbum.observedMilliseconds, 0)
        XCTAssertTrue(emptyAlbum.tracks.isEmpty)
        XCTAssertTrue(emptyAlbum.notes.contains { $0.contains("Feb 2024") })

        // Scoped sidebar shows "Showing Feb 2024" once at top (no Explore more button) and View in Songs at bottom.
        let view = MusicDetailView()
        view.isSidebarMode = true
        view.show(index: index, route: .song(id: "s1", title: "Track 1", artist: "Artist A"), scope: feb, originScope: feb, store: store, canGoBack: true)
        XCTAssertFalse(view.songPageView.scopeBar.isHidden)
        XCTAssertEqual(view.songPageView.scopeLabel.stringValue, "Showing Feb 2024")
        XCTAssertTrue(view.songPageView.exploreButton.isHidden)
        XCTAssertEqual(view.songPageView.openSongsButton.title, "View in Songs")
        XCTAssertTrue(view.songPageView.inspectorStack.arrangedSubviews.last === view.songPageView.openSongsButton)

        view.show(index: index, route: .song(id: "s1", title: "Track 1", artist: "Artist A"), scope: .allTime, originScope: .allTime, store: store, canGoBack: true)
        XCTAssertTrue(view.songPageView.scopeBar.isHidden)

        // Real regression check: calendar day buttons must have full 28pt height and visible red fill on active days.
        let calendar = SongListeningCalendar(
            dailyTime: ["2024-02-04": 120_000, "2024-02-10": 600_000],
            alwaysExpanded: true,
            hidesSingleMonthHeader: true
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 324, height: 320))
        calendar.pin(to: host)
        let (window, _) = InsightTestSupport.host(host, size: NSSize(width: 324, height: 320))
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        let dayButtons = InsightTestSupport.allViews(calendar).compactMap { $0 as? NSButton }.filter {
            $0.identifier?.rawValue.hasPrefix("2024-02-") == true
        }
        XCTAssertEqual(dayButtons.count, 29)
        for button in dayButtons {
            XCTAssertEqual(button.frame.height, 28, accuracy: 0.5, "Day button \(button.identifier?.rawValue ?? "") collapsed!")
            XCTAssertGreaterThan(button.frame.width, 20)
        }
        let activeButton = try XCTUnwrap(dayButtons.first { $0.identifier?.rawValue == "2024-02-10" })
        let bg = try XCTUnwrap(activeButton.layer?.backgroundColor).converted(
            to: CGColorSpace(name: CGColorSpace.sRGB)!,
            intent: .defaultIntent,
            options: nil
        )
        let comps = try XCTUnwrap(bg?.components)
        XCTAssertGreaterThan(comps[0], 0.5, "Active calendar day tile must have visible raspberry red fill")
        XCTAssertGreaterThan(comps[0], comps[2] * 1.5)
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

    var isWaiting: Bool {
        lock.withLock { waiter != nil }
    }

    func arm() {
        lock.withLock { armed = true }
    }

    func waitIfArmed() async {
        let shouldWait = lock.withLock { armed }
        guard shouldWait else { return }
        await withCheckedContinuation { continuation in
            lock.withLock {
                if armed {
                    waiter = continuation
                } else {
                    continuation.resume()
                }
            }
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
