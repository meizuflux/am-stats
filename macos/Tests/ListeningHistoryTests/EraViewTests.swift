import AppKit
import XCTest
@testable import ListeningHistory

final class EraViewTests: XCTestCase {
    private static let fullReport = """
    {
      "schema_version": 1,
      "validation": {"actual_recorded_ms": 1234567},
      "primary": {
        "coverage": {
          "observed_weeks": 20,
          "supported_weeks": 16,
          "unsupported_weeks": 4,
          "suppressed_blocks": [
            {"start_monday":"2024-03-25","end_sunday":"2024-03-31","supported_weeks":1,"plays":3,"duration_ms":60000}
          ]
        },
        "blocks": [
          {
            "block_index": 0,
            "start_monday": "2024-01-01",
            "eras": [
              {
                "era_index": 0,
                "start_monday": "2024-01-01",
                "end_sunday": "2024-02-11",
                "supported_weeks": 6,
                "plays": 120,
                "duration_ms": 3600000,
                "confidence": "high",
                "confidence_reasons": ["support=yes", "boundary_stability=yes"],
                "artist_concentration": {
                  "unknown_share": 0.05,
                  "hhi_known": 0.18,
                  "effective_known": 5.5,
                  "top1_known_share": 0.42,
                  "top_known_artist": "Artist A",
                  "top_known_artist_share": 0.42
                },
                "genre_concentration": {
                  "unknown_share": 0.02,
                  "hhi_known": 0.25,
                  "top_known_genre": "Genre A",
                  "top_known_genre_share": 0.50
                },
                "uncertainty": {"metrics": {
                  "effective_artists": {"low": 4.2, "high": 6.8},
                  "top1_artist_share": {"low": 0.31, "high": 0.52}
                }},
                "evidence": {
                  "prior_boundary": null,
                  "note": "first era in block"
                },
                "drivers_vs_prior": null,
                "representative_tracks": [
                  {"track_ref": "track-001", "linked_artist": "Artist A", "plays": 12, "duration_ms": 180000}
                ]
              },
              {
                "era_index": 1,
                "start_monday": "2024-02-12",
                "end_sunday": "2024-03-24",
                "supported_weeks": 6,
                "plays": 90,
                "duration_ms": 2700000,
                "confidence": "medium",
                "confidence_reasons": ["support=yes", "boundary_stability=no"],
                "artist_concentration": {
                  "unknown_share": 0.08,
                  "hhi_known": 0.26,
                  "effective_known": 3.8,
                  "top1_known_share": 0.55,
                  "top_known_artist": "Artist B",
                  "top_known_artist_share": 0.55
                },
                "genre_concentration": {
                  "unknown_share": 0.03,
                  "hhi_known": 0.22,
                  "top_known_genre": "Genre B",
                  "top_known_genre_share": 0.44
                },
                "uncertainty": {"metrics": {
                  "effective_artists": {"low": 2.9, "high": 4.9},
                  "unknown_artist_share": {"low": 0.04, "high": 0.12}
                }},
                "evidence": {
                  "prior_boundary": {
                    "start_monday": "2024-02-12",
                    "recovery_exact": 0.75,
                    "recovery_near": 0.9
                  },
                  "hellinger_artist_vs_prior": 0.1234,
                  "hellinger_genre_vs_prior": 0.0567
                },
                "drivers_vs_prior": {
                  "hellinger_artist": 0.1234,
                  "hellinger_genre": 0.0567,
                  "artist_drivers": {
                    "candidates_tested": 12,
                    "significant_q_0_1": 2,
                    "min_abs_delta_pp": 0.5,
                    "unknown_share_delta_pp": 0.30,
                    "rising": [
                      {"name":"Artist B","delta_pp":8.2,"ci_low_pp":2.1,"ci_high_pp":14.3,"q_value":0.031,"prev_plays":14,"cur_plays":44,"chronological_sign_consistent":true}
                    ],
                    "falling": [
                      {"name":"Artist A","delta_pp":-6.5,"ci_low_pp":-11.0,"ci_high_pp":-2.0,"q_value":0.045,"prev_plays":50,"cur_plays":18,"chronological_sign_consistent":true}
                    ]
                  },
                  "genre_drivers": {
                    "candidates_tested": 6,
                    "significant_q_0_1": 1,
                    "min_abs_delta_pp": 0.5,
                    "unknown_share_delta_pp": 0.10,
                    "rising": [
                      {"name":"Genre B","delta_pp":5.0,"ci_low_pp":1.0,"ci_high_pp":9.0,"q_value":0.08,"prev_plays":8,"cur_plays":28,"chronological_sign_consistent":false}
                    ],
                    "falling": []
                  }
                },
                "representative_tracks": []
              }
            ]
          },
          {
            "block_index": 1,
            "start_monday": "2024-04-01",
            "eras": [
              {
                "era_index": 0,
                "start_monday": "2024-04-01",
                "end_sunday": "2024-04-28",
                "supported_weeks": 4,
                "plays": 30,
                "duration_ms": 900000,
                "confidence": "low",
                "confidence_reasons": ["support=no"],
                "artist_concentration": {
                  "unknown_share": 0.1,
                  "top_known_artist": "Artist C",
                  "top_known_artist_share": 0.30
                },
                "genre_concentration": {
                  "unknown_share": 0.1,
                  "top_known_genre": "Genre C",
                  "top_known_genre_share": 0.35
                },
                "uncertainty": {"metrics": {}},
                "evidence": {"prior_boundary": null},
                "drivers_vs_prior": null,
                "representative_tracks": []
              }
            ]
          }
        ]
      }
    }
    """

    private static let compactReport = """
    {
      "validation": {"actual_recorded_ms": 7409000},
      "primary": {"eras_compact":[
        {"block_start_monday":"2023-12-11","start_monday":"2023-12-11","end_sunday":"2024-01-28","confidence":"low","supported_weeks":7,"duration_ms":1200000,"plays":20},
        {"block_start_monday":"2023-12-11","start_monday":"2024-01-29","end_sunday":"2024-03-17","confidence":"medium","supported_weeks":7,"duration_ms":1800000,"plays":30}
      ]}
    }
    """

    private func makeReport(_ json: String = fullReport, expected: Int64? = 1234567) throws -> ListeningErasReport {
        try XCTUnwrap(ListeningErasReport.decode(Data(json.utf8), expectedRecordedMilliseconds: expected))
    }

    func testFullReportDecodesTimelineGapsDriversAndUncertainty() throws {
        let report = try makeReport()
        XCTAssertEqual(report.eras.map(\.title), ["Era 1", "Era 2", "Era 3"])
        XCTAssertEqual(report.eras.map(\.index), [0, 1, 2])
        XCTAssertEqual(report.eras.map(\.isFirstInBlock), [true, false, true])
        XCTAssertTrue(report.isDetailed)
        XCTAssertEqual(report.eras[0].blockStartMonday, "2024-01-01")
        XCTAssertEqual(report.eras[0].confidence, "high")
        XCTAssertEqual(report.eras[1].confidence, "medium")
        XCTAssertEqual(report.eras[1].topArtist?.name, "Artist B")
        XCTAssertEqual(report.eras[1].topArtist?.fraction ?? 0, 0.55, accuracy: 0.0001)
        XCTAssertEqual(report.eras[1].topGenre?.name, "Genre B")

        let drivers = try XCTUnwrap(report.eras[1].artists)
        XCTAssertEqual(drivers.rising.first?.name, "Artist B")
        XCTAssertEqual(drivers.rising.first?.deltaPP ?? 0, 8.2, accuracy: 0.001)
        XCTAssertEqual(drivers.rising.first?.lowPP ?? 0, 2.1, accuracy: 0.001)
        XCTAssertEqual(drivers.rising.first?.qValue ?? 0, 0.031, accuracy: 0.001)
        XCTAssertEqual(drivers.rising.first?.previousPlays, 14)
        XCTAssertEqual(drivers.rising.first?.currentPlays, 44)
        XCTAssertEqual(drivers.falling.first?.name, "Artist A")
        XCTAssertEqual(drivers.unknownShareDeltaPP ?? 0, 0.30, accuracy: 0.001)
        XCTAssertEqual(report.eras[1].genres?.rising.first?.chronologicalSignConsistent, false)

        let interval = try XCTUnwrap(report.eras[1].uncertainty["effective_artists"])
        XCTAssertEqual(interval.low, 2.9, accuracy: 0.001)
        XCTAssertEqual(interval.high, 4.9, accuracy: 0.001)
        XCTAssertEqual(report.eras[1].boundary?.hellingerArtist ?? 0, 0.1234, accuracy: 0.0001)
        XCTAssertEqual(report.eras[1].boundary?.recoveryExact ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(report.eras[0].tracks.first?.reference, "track-001")
        XCTAssertTrue(report.eras[1].tracks.isEmpty)

        XCTAssertEqual(report.gaps.count, 1)
        let gap = report.gaps[0]
        XCTAssertEqual(gap.start.isoString, "2024-03-25")
        XCTAssertEqual(gap.end.isoString, "2024-03-31")
        XCTAssertEqual(gap.dayCount, 7)
        XCTAssertEqual(report.suppressedBlocks.first?.start.isoString, "2024-03-25")
        XCTAssertEqual(report.observedWeeks, 20)
        XCTAssertEqual(report.supportedWeeks, 16)
        XCTAssertEqual(report.unsupportedWeeks, 4)

        XCTAssertEqual(ListeningErasReport.gaps(between: Array(report.eras.reversed())).map(\.span), [gap.span])

        XCTAssertNotNil(ListeningErasReport.decode(Data(Self.fullReport.utf8), expectedRecordedMilliseconds: 1234567))
        XCTAssertNil(ListeningErasReport.decode(Data(Self.fullReport.utf8), expectedRecordedMilliseconds: 999))
        XCTAssertNil(ListeningErasReport.decode(Data("not json".utf8)))
        XCTAssertNil(ListeningErasReport.decode(Data("""
        {"primary":{"eras_compact":[{"start_monday":"not-a-date","end_sunday":"2024-01-01"}]}}
        """.utf8)))
    }

    func testCompactReportRetainsOnlyReportedFacts() throws {
        let report = try makeReport(Self.compactReport, expected: 7409000)
        XCTAssertEqual(report.eras.count, 2)
        XCTAssertFalse(report.isDetailed)
        XCTAssertTrue(report.eras.allSatisfy { !$0.isDetailed })
        XCTAssertEqual(report.eras[0].supportedWeeks, 7)
        XCTAssertEqual(report.eras[0].durationMs, 1_200_000)
        XCTAssertNil(report.eras[0].topArtist)
        XCTAssertTrue(report.eras[0].confidenceReasons.isEmpty)
        XCTAssertTrue(report.gaps.isEmpty)

        let era = report.eras[1]
        let summary = ListeningErasPresentation.summary(for: era)
        XCTAssertTrue(summary.contains("7 supported weeks"))
        XCTAssertTrue(summary.contains("30 plays"))
        XCTAssertTrue(ListeningErasPresentation.attribution(for: era).contains("not included"))
        XCTAssertTrue(ListeningErasPresentation.uncertainty(for: era).contains("No confidence basis or bootstrap intervals"))
        XCTAssertTrue(ListeningErasPresentation.boundary(for: era).contains("requires the full eras.json report"))
        XCTAssertTrue(ListeningErasPresentation.drivers(nil, category: "Artist").contains("not reported"))
        XCTAssertTrue(ListeningErasPresentation.tracks(for: era).contains("require the full eras.json report"))
        XCTAssertFalse(summary.contains("Artist"))
    }

    func testPresentationUsesReportedDriversAndUncertainty() throws {
        let report = try makeReport()
        let first = report.eras[0]
        XCTAssertEqual(ListeningErasPresentation.summary(for: first), "6 supported weeks · 1h recorded · 120 plays")
        XCTAssertTrue(ListeningErasPresentation.attribution(for: first).contains("Artist A"))
        XCTAssertTrue(ListeningErasPresentation.attribution(for: first).contains("42.0%"))
        let uncertainty = ListeningErasPresentation.uncertainty(for: first)
        XCTAssertTrue(uncertainty.contains("support=yes"))
        XCTAssertTrue(uncertainty.contains("Effective artists 4.2–6.8"))
        XCTAssertTrue(ListeningErasPresentation.boundary(for: first).contains("First era in its coverage block"))

        let second = report.eras[1]
        let artist = ListeningErasPresentation.drivers(second.artists, category: "Artist")
        XCTAssertTrue(artist.contains("Rising: Artist B +8.20 pp"))
        XCTAssertTrue(artist.contains("q=0.031"))
        XCTAssertTrue(artist.contains("plays 14 → 44"))
        XCTAssertTrue(artist.contains("Falling: Artist A -6.50 pp"))
        XCTAssertTrue(artist.contains("Unknown share change: +0.30 pp"))
        let genre = ListeningErasPresentation.drivers(second.genres, category: "Genre")
        XCTAssertTrue(genre.contains("chronological sign check inconsistent"))
        XCTAssertTrue(ListeningErasPresentation.boundary(for: second).contains("Hellinger artist 0.1234"))
        XCTAssertTrue(ListeningErasPresentation.boundary(for: second).contains("The first era") == false)
        XCTAssertTrue(ListeningErasPresentation.boundary(for: second).contains("exact bootstrap recovery 75.0%"))

        let coverage = ListeningErasPresentation.coverage(report: report)
        XCTAssertTrue(coverage.contains("Coverage gaps:"))
        XCTAssertTrue(coverage.contains("7 days unobserved"))
        XCTAssertTrue(coverage.contains("Suppressed sparse blocks"))
        XCTAssertTrue(coverage.contains("16 supported of 20 observed weeks"))
        XCTAssertFalse(ListeningErasPresentation.coverage(report: try makeReport(Self.compactReport, expected: 7409000)).contains("Suppressed"))
    }

    @MainActor
    private func host(_ view: NSView, size: NSSize = NSSize(width: 1040, height: 820)) -> NSWindow {
        _ = NSApplication.shared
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
        return window
    }

    @MainActor
    func testTimelineSelectionDriversGapsAndKeyboard() throws {
        _ = NSApplication.shared
        let report = try makeReport()
        let view = ListeningErasView(report: report)
        let window = host(view)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        XCTAssertEqual(view.selectedIndex, 2)
        XCTAssertEqual(view.timeline.selectedIndex, 2)
        XCTAssertEqual(view.detailView.titleLabel.stringValue, "Era 3")
        XCTAssertEqual(view.detailView.confidenceLabel.text, "Low confidence")
        XCTAssertEqual(view.detailView.spanLabel.stringValue, "Apr 1 – Apr 28, 2024 · 28 days")
        XCTAssertTrue(view.detailView.exploratoryLabel.stringValue.contains("Exploratory"))
        XCTAssertEqual(view.timeline.eras.count, 3)
        XCTAssertEqual(view.timeline.gaps.count, 1)
        XCTAssertEqual(view.timeline.eraRects(in: view.timeline.bounds).count, 3)
        let gapRects = view.timeline.gapRects(in: view.timeline.bounds)
        XCTAssertEqual(gapRects.count, 1)
        XCTAssertGreaterThan(gapRects[0].width, 0)
        XCTAssertTrue((view.timeline.accessibilityValue() as? String ?? "").contains("Era 3"))

        let rects = view.timeline.eraRects(in: view.timeline.bounds)
        let gapMid = NSPoint(x: gapRects[0].midX, y: gapRects[0].midY)
        XCTAssertNil(view.timeline.eraIndex(at: gapMid))
        let beforeGap = view.selectedIndex
        view.timeline.selectFromPointer(gapMid)
        XCTAssertEqual(view.selectedIndex, beforeGap)

        var callbacks: [String] = []
        view.onSelectEra = { callbacks.append($0.title) }
        view.selectEra(at: 0, animated: false)
        XCTAssertEqual(view.selectedIndex, 0)
        XCTAssertEqual(view.detailView.titleLabel.stringValue, "Era 1")
        XCTAssertEqual(view.detailView.confidenceLabel.text, "High confidence")
        XCTAssertEqual(view.detailView.heroCard.weeksMetric.valueLabel.stringValue, "6")
        XCTAssertEqual(view.detailView.heroCard.playsMetric.valueLabel.stringValue, "120")
        XCTAssertTrue(view.detailView.artistDriversCard.emptyLabel.stringValue.contains("First era in its coverage block"))
        XCTAssertTrue(view.detailView.boundaryCard.calloutLabel.stringValue.contains("First era in its coverage block"))
        XCTAssertEqual(view.detailView.tracksCard.trackRows.count, 1)
        XCTAssertEqual(view.detailView.tracksCard.trackRows[0].referenceLabel.stringValue, "track-001")
        XCTAssertEqual(view.detailView.tracksCard.trackRows[0].artistLabel.stringValue, "Artist A")
        XCTAssertTrue((view.timeline.accessibilityValue() as? String ?? "").contains("Era 1"))

        view.timeline.selectFromPointer(NSPoint(x: rects[1].midX, y: rects[1].midY))
        XCTAssertEqual(view.selectedIndex, 1)
        XCTAssertEqual(callbacks.last, "Era 2")
        XCTAssertEqual(view.detailView.confidenceLabel.text, "Medium confidence")
        XCTAssertEqual(view.detailView.attributionCard.topArtistRow.detailLabel.stringValue, "Artist B")
        XCTAssertEqual(view.detailView.attributionCard.topArtistRow.valueLabel.stringValue, "55.0%")
        XCTAssertEqual(view.detailView.attributionCard.topGenreRow.detailLabel.stringValue, "Genre B")
        XCTAssertEqual(view.detailView.attributionCard.unknownArtistRow.valueLabel.stringValue, "8.0%")
        XCTAssertTrue(view.detailView.attributionCard.metricPills.map(\.text).contains { $0.contains("0.260") })
        XCTAssertTrue(view.detailView.attributionCard.metricPills.map(\.text).contains { $0.contains("3.8") })

        XCTAssertEqual(view.detailView.boundaryCard.metricTiles.count, 4)
        XCTAssertEqual(view.detailView.boundaryCard.metricTiles[0].valueLabel.stringValue, "0.1234")
        XCTAssertEqual(view.detailView.boundaryCard.metricTiles[2].valueLabel.stringValue, "75.0%")
        XCTAssertEqual(view.detailView.boundaryCard.basisChips.map(\.text), ["support=yes", "boundary_stability=no"])
        XCTAssertEqual(view.detailView.boundaryCard.intervalRows.count, 2)
        XCTAssertEqual(view.detailView.boundaryCard.intervalRows[0].rangeLabel.stringValue, "2.9–4.9")
        XCTAssertEqual(view.detailView.boundaryCard.intervalRows[1].rangeLabel.stringValue, "4.0%–12.0%")

        XCTAssertEqual(view.detailView.artistDriversCard.driverRows.count, 2)
        XCTAssertTrue(view.detailView.artistDriversCard.driverRows[0].isRising)
        XCTAssertEqual(view.detailView.artistDriversCard.driverRows[0].driverName, "Artist B")
        XCTAssertEqual(view.detailView.artistDriversCard.driverRows[0].deltaLabel.stringValue, "+8.20 pp")
        XCTAssertTrue(view.detailView.artistDriversCard.driverRows[0].detailLabel.stringValue.contains("q=0.031"))
        XCTAssertFalse(view.detailView.artistDriversCard.driverRows[1].isRising)
        XCTAssertEqual(view.detailView.artistDriversCard.driverRows[1].driverName, "Artist A")
        XCTAssertEqual(view.detailView.artistDriversCard.driverRows[1].deltaLabel.stringValue, "-6.50 pp")
        XCTAssertTrue(view.detailView.artistDriversCard.footerLabel.stringValue.contains("+0.30 pp"))
        XCTAssertTrue(view.detailView.artistDriversCard.footerLabel.stringValue.contains("q ≤ 0.1: 2"))

        XCTAssertEqual(view.detailView.genreDriversCard.driverRows.count, 1)
        XCTAssertEqual(view.detailView.genreDriversCard.driverRows[0].driverName, "Genre B")
        XCTAssertTrue(view.detailView.genreDriversCard.driverRows[0].detailLabel.stringValue.contains("inconsistent"))
        XCTAssertTrue(view.detailView.tracksCard.emptyLabel.stringValue.contains("No safely artist-linked"))

        XCTAssertTrue(view.timeline.handleKey(code: 123))
        XCTAssertEqual(view.selectedIndex, 0)
        XCTAssertFalse(view.timeline.handleKey(code: 123))
        XCTAssertEqual(view.selectedIndex, 0)
        XCTAssertTrue(view.timeline.handleKey(code: 124))
        XCTAssertEqual(view.selectedIndex, 1)
        XCTAssertTrue(view.stepSelection(by: 1))
        XCTAssertEqual(view.selectedIndex, 2)
        XCTAssertFalse(view.stepSelection(by: 1))
        XCTAssertEqual(view.selectedIndex, 2)

        let coverage = view.coverageRow.summaryText
        XCTAssertTrue(coverage.contains("Coverage gaps"))
        XCTAssertTrue(coverage.contains("Mar 25 – Mar 31, 2024"))
        XCTAssertTrue(coverage.contains("Suppressed sparse blocks"))
        XCTAssertEqual(view.coverageRow.pills.count, 3)
        XCTAssertTrue(view.coverageRow.pills[0].text.contains("16 of 20 weeks"))
        XCTAssertTrue(view.coverageRow.pills[1].text.contains("Gap"))
        XCTAssertTrue(view.coverageRow.pills[2].text.contains("Suppressed"))
        XCTAssertFalse(view.emptyStateCard.superview != nil)

        let document = try XCTUnwrap(view.scrollView.documentView)
        XCTAssertEqual(document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(document.frame.height, view.scrollView.contentView.bounds.height)
        XCTAssertGreaterThan(view.detailView.frame.width, 700)
        XCTAssertGreaterThan(view.detailView.bounds.height, 400)

        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854), NSSize(width: 1200, height: 900)] {
            window.setContentSize(size)
            view.frame = NSRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.timeline.bounds.width, 600)
            XCTAssertEqual(document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1)
            XCTAssertLessThanOrEqual(view.detailView.frame.maxX, document.bounds.width + 1)
        }
    }

    @MainActor
    func testReduceMotionTransitionAndCompactLayout() throws {
        XCTAssertEqual(ListeningErasView.transitionDuration(reduceMotion: true), 0)
        XCTAssertGreaterThan(ListeningErasView.transitionDuration(reduceMotion: false), 0)

        let report = try makeReport()
        let view = ListeningErasView(report: report)
        let window = host(view)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        view.setReduceMotionOverride(true)
        view.selectEra(at: 0, animated: true)
        XCTAssertFalse(view.lastTransitionAnimated)
        XCTAssertEqual(view.detailView.alphaValue, 1)

        view.setReduceMotionOverride(false)
        view.selectEra(at: 1, animated: true)
        XCTAssertTrue(view.lastTransitionAnimated)
        view.selectEra(at: 1, animated: true)
        XCTAssertFalse(view.lastTransitionAnimated)

        let compact = try makeReport(Self.compactReport, expected: 7409000)
        let compactView = ListeningErasView(report: compact)
        let compactWindow = host(compactView)
        defer { compactWindow.close() }
        compactView.layoutSubtreeIfNeeded()
        XCTAssertEqual(compactView.selectedIndex, 1)
        XCTAssertTrue(compactView.detailView.boundaryCard.calloutLabel.stringValue.contains("requires the full eras.json report"))
        XCTAssertTrue(compactView.detailView.boundaryCard.metricTiles.isEmpty)
        XCTAssertTrue(compactView.detailView.artistDriversCard.emptyLabel.stringValue.contains("require the full eras.json report"))
        XCTAssertTrue(compactView.detailView.attributionCard.emptyLabel.stringValue.contains("not included"))
        XCTAssertTrue(compactView.detailView.boundaryCard.uncertaintyEmptyLabel.stringValue.contains("No confidence basis"))
        XCTAssertEqual(compactView.timeline.gapRects(in: compactView.timeline.bounds).count, 0)
        XCTAssertTrue(compactView.coverageRow.summaryText.contains("none between modeled eras"))
        XCTAssertEqual(compactView.coverageRow.pills.first?.text, "No coverage gaps")
    }

    @MainActor
    func testEmptyReportShowsHonestEmptyState() throws {
        let empty = try makeReport("""
        {"validation":{"actual_recorded_ms":0},"primary":{"eras_compact":[],"coverage":{"observed_weeks":0}}}
        """, expected: 0)
        let view = ListeningErasView(report: empty)
        let window = host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(view.selectedIndex)
        XCTAssertNil(view.timeline.superview)
        XCTAssertNotNil(view.emptyStateCard.superview)
        XCTAssertEqual(view.emptyTitleLabel.stringValue, "No modeled listening eras")
        XCTAssertTrue(view.emptyDetailLabel.stringValue.contains("never invents"))
        XCTAssertFalse(view.stepSelection(by: 1))
        XCTAssertNil(view.timeline.eraIndex(at: .zero))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("eras-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(Self.fullReport.utf8).write(to: file)
        XCTAssertNotNil(ListeningErasReport.load(from: file, expectedRecordedMilliseconds: 1234567))
        XCTAssertNil(ListeningErasReport.load(from: file, expectedRecordedMilliseconds: 42))
        XCTAssertNil(ListeningErasReport.load(from: file.deletingLastPathComponent().appendingPathComponent("missing-eras.json")))
    }

    @MainActor
    func testLongNamesWrapAndTruncateWithoutOverflow() throws {
        let longArtist = "The Extraordinarily Long Synthetic Orchestral Collective Featuring Very Many Guest Soloists & Ensemble"
        let longGenre = "Contemporary Post-Minimalist Ambient Chamber Electronica & Experimental Soundscapes"
        let json = """
        {
          "schema_version": 1,
          "validation": {"actual_recorded_ms": 5000000},
          "primary": {
            "coverage": {"observed_weeks": 24, "supported_weeks": 24, "unsupported_weeks": 0},
            "blocks": [
              {
                "block_index": 0,
                "start_monday": "2024-01-01",
                "eras": [
                  {
                    "era_index": 0,
                    "start_monday": "2024-01-01",
                    "end_sunday": "2024-03-24",
                    "supported_weeks": 12,
                    "plays": 800,
                    "duration_ms": 2500000,
                    "confidence": "high",
                    "confidence_reasons": ["support=yes", "boundary_stability=yes"],
                    "evidence": {"prior_boundary": null}
                  },
                  {
                    "era_index": 1,
                    "start_monday": "2024-03-25",
                    "end_sunday": "2024-06-16",
                    "supported_weeks": 12,
                    "plays": 1240,
                    "duration_ms": 2500000,
                    "confidence": "medium",
                    "confidence_reasons": ["support=yes", "boundary_stability=no", "sample_size=moderate"],
                    "artist_concentration": {
                      "unknown_share": 0.04,
                      "hhi_known": 0.22,
                      "effective_known": 4.5,
                      "top1_known_share": 0.41,
                      "top_known_artist": "\(longArtist)",
                      "top_known_artist_share": 0.41
                    },
                    "genre_concentration": {
                      "unknown_share": 0.06,
                      "hhi_known": 0.30,
                      "top_known_genre": "\(longGenre)",
                      "top_known_genre_share": 0.48
                    },
                    "uncertainty": {"metrics": {
                      "effective_artists": {"low": 3.4, "high": 5.8},
                      "top1_artist_share": {"low": 0.32, "high": 0.49},
                      "unknown_artist_share": {"low": 0.02, "high": 0.07},
                      "artist_hhi_known": {"low": 0.17, "high": 0.29}
                    }},
                    "evidence": {
                      "prior_boundary": {"start_monday": "2024-03-25", "recovery_exact": 0.78, "recovery_near": 0.85},
                      "hellinger_artist_vs_prior": 0.27,
                      "hellinger_genre_vs_prior": 0.17
                    },
                    "drivers_vs_prior": {
                      "artist_drivers": {
                        "candidates_tested": 18,
                        "significant_q_0_1": 3,
                        "unknown_share_delta_pp": -1.2,
                        "rising": [
                          {"name":"\(longArtist)","delta_pp":11.7,"ci_low_pp":4.68,"ci_high_pp":19.89,"q_value":0.000,"prev_plays":160,"cur_plays":240,"chronological_sign_consistent":true}
                        ],
                        "falling": [
                          {"name":"Another Remarkable Synthetic Ensemble With Extended Title","delta_pp":-8.3,"ci_low_pp":-14.2,"ci_high_pp":-2.4,"q_value":0.012,"prev_plays":210,"cur_plays":95,"chronological_sign_consistent":false}
                        ]
                      },
                      "genre_drivers": {
                        "candidates_tested": 9,
                        "significant_q_0_1": 1,
                        "unknown_share_delta_pp": 0.4,
                        "rising": [
                          {"name":"\(longGenre)","delta_pp":6.5,"ci_low_pp":1.2,"ci_high_pp":11.8,"q_value":0.044,"prev_plays":80,"cur_plays":165,"chronological_sign_consistent":true}
                        ],
                        "falling": []
                      }
                    },
                    "representative_tracks": [
                      {"track_ref":"track-long-001","linked_artist":"\(longArtist)","plays":42,"duration_ms":315000}
                    ]
                  }
                ]
              }
            ]
          }
        }
        """
        let report = try makeReport(json, expected: 5000000)
        let view = ListeningErasView(report: report)
        let window = host(view, size: NSSize(width: 900, height: 660))
        defer { window.close() }
        let document = try XCTUnwrap(view.scrollView.documentView)
        for size in [NSSize(width: 900, height: 660), NSSize(width: 1140, height: 854)] {
            window.setContentSize(size)
            view.frame = NSRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1)
            XCTAssertLessThanOrEqual(view.detailView.frame.maxX, document.bounds.width + 1)
            XCTAssertEqual(view.detailView.attributionCard.topArtistRow.detailLabel.toolTip, longArtist)
            XCTAssertEqual(view.detailView.artistDriversCard.driverRows[0].nameLabel.toolTip, longArtist)
            XCTAssertEqual(view.detailView.heroCard.playsMetric.valueLabel.stringValue, "1,240")
        }
    }

    @MainActor
    func testTimelineExposesPerEraAccessibleSelectableChildren() throws {
        _ = NSApplication.shared
        let report = try makeReport()
        let view = ListeningErasView(report: report)
        let window = host(view)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()

        let timeline = view.timeline
        XCTAssertTrue(timeline.isAccessibilityElement())
        XCTAssertEqual(timeline.accessibilityRole(), .radioGroup)
        let children = try XCTUnwrap(timeline.accessibilityChildren())
            .compactMap { $0 as? EraTimelineAccessibilityElement }
        XCTAssertEqual(children.count, report.eras.count)
        for (index, element) in children.enumerated() {
            XCTAssertTrue(element.isAccessibilityElement())
            XCTAssertEqual(element.accessibilityRole(), .radioButton)
            let label = try XCTUnwrap(element.accessibilityLabel())
            XCTAssertTrue(label.contains(report.eras[index].title))
            XCTAssertTrue(label.contains(report.eras[index].span))
            XCTAssertTrue(label.contains(report.eras[index].confidenceTitle))
            XCTAssertEqual(element.isAccessibilitySelected(), index == view.selectedIndex)
            let frame = element.accessibilityFrame()
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertGreaterThan(frame.height, 0)
            XCTAssertTrue((element.accessibilityValue() as? NSNumber)?.boolValue == (index == view.selectedIndex))
        }

        let selectedChildren = try XCTUnwrap(timeline.accessibilitySelectedChildren())
            .compactMap { $0 as? EraTimelineAccessibilityElement }
        XCTAssertEqual(selectedChildren.count, 1)
        XCTAssertTrue(selectedChildren[0] === children[2])

        // AX press selects the era, updates selected state, and keeps timeline focus.
        XCTAssertTrue(children[0].accessibilityPerformPress())
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.selectedIndex, 0)
        XCTAssertEqual(view.detailView.titleLabel.stringValue, "Era 1")
        XCTAssertTrue(window.firstResponder === timeline)
        let updatedSelected = try XCTUnwrap(timeline.accessibilitySelectedChildren())
            .compactMap { $0 as? EraTimelineAccessibilityElement }
        XCTAssertTrue(updatedSelected.first === children[0])
        XCTAssertEqual(children[0].isAccessibilitySelected(), true)
        XCTAssertEqual(children[2].isAccessibilitySelected(), false)

        // AX hit testing maps a point inside each era to its accessible element.
        let rectInWindow = timeline.convert(timeline.eraRects(in: timeline.bounds)[1], to: nil)
        let screenRect = try XCTUnwrap(timeline.window).convertToScreen(rectInWindow)
        let hit = timeline.accessibilityHitTest(NSPoint(x: screenRect.midX, y: screenRect.midY))
        XCTAssertTrue(hit as AnyObject? === children[1])
    }

    @MainActor
    func testErasSidebarHighlightFocusAndCachedRevisit() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboardURL = dir.appendingPathComponent("dashboard.json")
        let store = DashboardStore.load(path: dashboardURL.path)
        XCTAssertNil(store.loadError)
        let total = store.computeTotalMilliseconds(for: .allTime)
        let reportJSON = """
        {"validation":{"actual_recorded_ms":\(total)},"primary":{"eras_compact":[
        {"block_start_monday":"2023-12-11","start_monday":"2023-12-11","end_sunday":"2024-01-28","confidence":"low","supported_weeks":7},
        {"block_start_monday":"2023-12-11","start_monday":"2024-01-29","end_sunday":"2024-03-17","confidence":"medium","supported_weeks":7}]}}
        """
        try reportJSON.write(to: dir.appendingPathComponent("eras.json"), atomically: true, encoding: .utf8)

        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 900, height: 680))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let nav = controller.navigation

        nav.select(.eras)
        content.layoutSubtreeIfNeeded()
        let eras = try XCTUnwrap(controller.erasView)
        XCTAssertEqual(eras.report.eras.count, 2)
        XCTAssertEqual(eras.selectedIndex, 1)
        XCTAssertEqual(store.period?.title, "Era 2")
        XCTAssertEqual(controller.currentSection, .eras)
        XCTAssertEqual(nav.currentSection, .eras)
        XCTAssertTrue(nav.button(for: .eras)?.isSelectedItem ?? false)
        XCTAssertTrue(window.firstResponder === eras.timeline)

        // Arrow-key selection keeps sidebar highlight and timeline focus intact.
        let left = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123
        )!
        eras.timeline.keyDown(with: left)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(eras.selectedIndex, 0)
        XCTAssertEqual(store.period?.title, "Era 1")
        XCTAssertEqual(controller.currentSection, .eras)
        XCTAssertEqual(nav.currentSection, .eras)
        XCTAssertTrue(nav.button(for: .eras)?.isSelectedItem ?? false)
        XCTAssertTrue(window.firstResponder === eras.timeline)

        // Revisiting Eras reuses the cached view and its selected era.
        nav.select(.insights)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.currentSection, .insights)
        nav.select(.eras)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(controller.erasView === eras)
        XCTAssertEqual(eras.selectedIndex, 0)
        XCTAssertEqual(store.period?.title, "Era 1")
        XCTAssertEqual(controller.currentSection, .eras)
        XCTAssertEqual(nav.currentSection, .eras)
        XCTAssertTrue(nav.button(for: .eras)?.isSelectedItem ?? false)
        XCTAssertTrue(window.firstResponder === eras.timeline)
    }

    // Writes full-height synthetic preview PNGs when VISUAL_PREVIEW_DIR is set.
    @MainActor
    func testRenderSyntheticErasPreviewsWhenRequested() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["VISUAL_PREVIEW_DIR"], !outputPath.isEmpty else {
            throw XCTSkip("Set VISUAL_PREVIEW_DIR to render synthetic eras previews.")
        }
        let outputDir = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let report = try makeReport()

        func renderFull(_ view: ListeningErasView, width: CGFloat, name: String) throws {
            let doc = try XCTUnwrap(view.scrollView.documentView)
            let window = host(view, size: NSSize(width: width, height: 900))
            defer { window.close() }
            window.setContentSize(NSSize(width: width, height: 900))
            view.frame = NSRect(x: 0, y: 0, width: width, height: 900)
            view.layoutSubtreeIfNeeded()
            let fullHeight = max(900, ceil(doc.fittingSize.height))
            window.setContentSize(NSSize(width: width, height: fullHeight))
            view.frame = NSRect(x: 0, y: 0, width: width, height: fullHeight)
            view.layoutSubtreeIfNeeded()
            doc.layoutSubtreeIfNeeded()
            let scale: CGFloat = 2.0
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(width * scale),
                pixelsHigh: Int(fullHeight * scale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return }
            rep.size = NSSize(width: width, height: fullHeight)
            doc.cacheDisplay(in: doc.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            try png.write(to: outputDir.appendingPathComponent(name))
        }

        let detailView = ListeningErasView(report: report)
        detailView.selectEra(at: 1, animated: false, notify: false)
        try renderFull(detailView, width: 920, name: "eras-full-detail-920.png")
        try renderFull(detailView, width: 680, name: "eras-full-detail-680.png")

        let firstView = ListeningErasView(report: report)
        firstView.selectEra(at: 0, animated: false, notify: false)
        try renderFull(firstView, width: 920, name: "eras-full-first-920.png")
    }
}
