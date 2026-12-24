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
        XCTAssertTrue(view.detailView.artistDriversLabel.stringValue.contains("First era in its coverage block"))
        XCTAssertTrue(view.detailView.tracksLabel.stringValue.contains("track-001"))
        XCTAssertTrue(view.detailView.tracksLabel.stringValue.contains("Artist A"))
        XCTAssertTrue((view.timeline.accessibilityValue() as? String ?? "").contains("Era 1"))

        view.timeline.selectFromPointer(NSPoint(x: rects[1].midX, y: rects[1].midY))
        XCTAssertEqual(view.selectedIndex, 1)
        XCTAssertEqual(callbacks.last, "Era 2")
        XCTAssertEqual(view.detailView.confidenceLabel.text, "Medium confidence")
        XCTAssertTrue(view.detailView.uncertaintyLabel.stringValue.contains("Effective artists 2.9–4.9"))
        XCTAssertTrue(view.detailView.uncertaintyLabel.stringValue.contains("Unknown artist share 4.0%–12.0%"))
        XCTAssertTrue(view.detailView.boundaryLabel.stringValue.contains("Hellinger artist 0.1234"))
        XCTAssertTrue(view.detailView.artistDriversLabel.stringValue.contains("Artist B +8.20 pp"))
        XCTAssertTrue(view.detailView.artistDriversLabel.stringValue.contains("Artist A -6.50 pp"))
        XCTAssertTrue(view.detailView.genreDriversLabel.stringValue.contains("Genre B +5.00 pp"))
        XCTAssertTrue(view.detailView.tracksLabel.stringValue.contains("No safely artist-linked"))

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

        let coverage = view.coverageLabel.stringValue
        XCTAssertTrue(coverage.contains("Coverage gaps"))
        XCTAssertTrue(coverage.contains("Mar 25 – Mar 31, 2024"))
        XCTAssertTrue(coverage.contains("Suppressed sparse blocks"))
        XCTAssertFalse(view.emptyStateCard.superview != nil)

        let document = try XCTUnwrap(view.scrollView.documentView)
        XCTAssertEqual(document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(document.frame.height, view.scrollView.contentView.bounds.height)
        XCTAssertGreaterThan(view.detailView.frame.width, 700)
        XCTAssertGreaterThan(view.detailView.bounds.height, 400)

        for size in [NSSize(width: 900, height: 660), NSSize(width: 1200, height: 900)] {
            window.setContentSize(size)
            view.frame = NSRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.timeline.bounds.width, 600)
            XCTAssertEqual(document.frame.width, view.scrollView.contentView.bounds.width, accuracy: 1)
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
        XCTAssertTrue(compactView.detailView.boundaryLabel.stringValue.contains("requires the full eras.json report"))
        XCTAssertTrue(compactView.detailView.artistDriversLabel.stringValue.contains("require the full eras.json report"))
        XCTAssertTrue(compactView.detailView.attributionLabel.stringValue.contains("not included"))
        XCTAssertEqual(compactView.timeline.gapRects(in: compactView.timeline.bounds).count, 0)
        XCTAssertTrue(compactView.coverageLabel.stringValue.contains("none between modeled eras"))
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
}
