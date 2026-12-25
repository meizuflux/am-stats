import AppKit
import XCTest
@testable import ListeningHistory

final class InsightStoryTests: XCTestCase {
    // MARK: Fixtures

    private static let structuredJSON = """
    {
      "schemaVersion": 1,
      "through": "2025-03-31",
      "insights": [
        {
          "id": "year_over_year:2025-03",
          "kind": "year_over_year",
          "period": "2025-03",
          "title": "Your listening in March 2025 fell 17% versus March 2024",
          "detail": "You logged 97.0 hours across 20 active days in March 2025, compared with 117.0 hours across 21 active days in the matched March 2024 window.",
          "evidence": "currentMs=349200000; priorMs=421200000; changePct=-17.09; windowDays=31; yearsApart=1",
          "score": 68.5,
          "comparison": "2024-03",
          "presentation": {
            "version": 1,
            "kicker": "Year over year",
            "statement": "Listening time fell 17% versus March 2024",
            "context": "March 2025 vs March 2024 · matched 31-day window",
            "delta": { "text": "-17%", "direction": "down", "caption": "vs March 2024" },
            "comparison": {
              "unit": "hours",
              "current": { "label": "March 2025", "value": 97, "valueText": "97h" },
              "prior": { "label": "March 2024 same stretch", "value": 117, "valueText": "117h" }
            },
            "metrics": [
              { "label": "Listening time", "value": "97h", "caption": "vs 117h prior", "deltaText": "-17%", "direction": "down" },
              { "label": "Active days", "value": "20", "caption": "vs 21 prior", "deltaText": "-5%", "direction": "down" },
              { "label": "Plays", "value": "342", "caption": "vs 340 prior", "deltaText": "+1%", "direction": "up" },
              { "label": "Per active day", "value": "4.9h", "caption": "vs 5.6h prior", "deltaText": "-13%", "direction": "down" },
              { "label": "Per play", "value": "17.0 min", "caption": "vs 20.6 min prior", "deltaText": "-17%", "direction": "down" }
            ],
            "visual": { "type": "comparison" },
            "drivers": [
              "Active days held even at 20 across the matched 31-day window.",
              "Time per active day moved from 5.6h to 4.9h (-13%).",
              "Plays per active day stayed flat at 17.0 while average time per play moved from 20.6 to 17.0 minutes (-17%)."
            ],
            "artists": {
              "title": "Artist movers",
              "subtitle": "March 2024 → March 2025 · matched 31-day window",
              "movers": [
                { "name": "Synthetic Beta", "status": "up", "priorRank": 2, "currentRank": 1, "priorShare": 0.24, "currentShare": 0.38, "shareDeltaPct": 14.0, "direction": "up", "rankText": "#2 → #1", "shareText": "24% → 38%", "timeText": "28h → 37h", "deltaText": "+14.0 pts" },
                { "name": "Synthetic Alpha", "status": "down", "priorRank": 1, "currentRank": 3, "priorShare": 0.30, "currentShare": 0.16, "shareDeltaPct": -14.0, "direction": "down", "rankText": "#1 → #3", "shareText": "30% → 16%", "timeText": "35h → 16h", "deltaText": "-14.0 pts" },
                { "name": "Synthetic Golf", "status": "new", "priorRank": null, "currentRank": 4, "priorShare": null, "currentShare": 0.12, "shareDeltaPct": 12.0, "direction": "up", "rankText": "New in top 10", "shareText": "— → 12%", "timeText": "12h", "deltaText": "12% new" },
                { "name": "Synthetic Foxtrot", "status": "dropped", "priorRank": 6, "currentRank": null, "priorShare": 0.05, "currentShare": null, "shareDeltaPct": -5.0, "direction": "down", "rankText": "Left top 10", "shareText": "5% → —", "timeText": "was 6h", "deltaText": "was 5%" }
              ],
              "comparedCount": 6,
              "capped": false
            }
          }
        }
      ]
    }
    """

    private func decodeStructured() throws -> ListeningInsight {
        let archive = try JSONDecoder().decode(InsightArchive.self, from: Data(Self.structuredJSON.utf8))
        return try XCTUnwrap(archive.insights.first)
    }

    // MARK: Model decoding

    func testStructuredPresentationDecodingAndSanitization() throws {
        let insight = try decodeStructured()
        XCTAssertEqual(insight.id, "year_over_year:2025-03")
        XCTAssertEqual(insight.comparison, "2024-03")
        let presentation = try XCTUnwrap(insight.presentation)
        XCTAssertEqual(presentation.version, 1)
        XCTAssertEqual(presentation.kicker, "Year over year")
        XCTAssertEqual(presentation.delta?.text, "-17%")
        XCTAssertEqual(presentation.delta?.direction, "down")
        XCTAssertEqual(presentation.comparison?.current?.valueText, "97h")
        XCTAssertEqual(presentation.metrics?.count, 5)
        XCTAssertEqual(presentation.drivers?.count, 3)
        XCTAssertEqual(presentation.visual?.type, "comparison")
        XCTAssertEqual(presentation.artists?.movers?.map(\.name), [
            "Synthetic Beta", "Synthetic Alpha", "Synthetic Golf", "Synthetic Foxtrot",
        ])
        XCTAssertEqual(presentation.artists?.movers?.last?.status, "dropped")

        // Round-trip keeps presentation and legacy fields.
        let encoded = try JSONEncoder().encode(insight)
        let decoded = try JSONDecoder().decode(ListeningInsight.self, from: encoded)
        XCTAssertEqual(decoded.presentation, presentation)
        XCTAssertEqual(decoded.title, insight.title)
        XCTAssertEqual(decoded.evidence, insight.evidence)
    }

    func testLegacyArchiveWithoutPresentationDecodes() throws {
        let json = """
        { "id": "legacy", "kind": "streak", "period": "2024-03", "title": "Legacy title",
          "detail": "Legacy detail.", "evidence": "streakDays=7; activeDays=20", "score": 42.0, "comparison": null }
        """
        let insight = try JSONDecoder().decode(ListeningInsight.self, from: Data(json.utf8))
        XCTAssertNil(insight.presentation)
        XCTAssertEqual(insight.title, "Legacy title")
    }

    func testMalformedOrUnsupportedPresentationFallsBackSafely() throws {
        let malformed = """
        { "id": "m", "kind": "streak", "period": "2024-03", "title": "Title", "detail": "Detail.",
          "evidence": "streakDays=7", "score": 42.0, "comparison": null,
          "presentation": { "version": 1, "metrics": "not-an-array" } }
        """
        let m = try JSONDecoder().decode(ListeningInsight.self, from: Data(malformed.utf8))
        XCTAssertNil(m.presentation)
        XCTAssertEqual(m.title, "Title")

        let unsupported = """
        { "id": "u", "kind": "streak", "period": "2024-03", "title": "Title", "detail": "Detail.",
          "evidence": "streakDays=7", "score": 42.0, "comparison": null,
          "presentation": { "version": 99, "statement": "Future schema", "delta": { "text": "+5%", "direction": "up" } } }
        """
        let u = try JSONDecoder().decode(ListeningInsight.self, from: Data(unsupported.utf8))
        XCTAssertNil(u.presentation)
        XCTAssertEqual(u.title, "Title")

        let partial = """
        { "id": "p", "kind": "streak", "period": "2024-03", "title": "Title", "detail": "Detail.",
          "evidence": "streakDays=7", "score": 42.0, "comparison": null,
          "presentation": { "version": 1, "statement": "Kept", "metrics": [
            { "label": "A", "value": "1" }, { "label": "", "value": "2" }, { "label": "C", "value": "3" },
            { "label": "D", "value": "4" }, { "label": "E", "value": "5" }, { "label": "F", "value": "6" }
          ], "drivers": ["One", "Two", "Three", "Four"],
             "visual": { "type": "bars", "bars": [ { "label": "Bar", "fraction": 3.5 } ] },
             "artists": { "title": "Artists", "movers": [ { "name": "", "status": "up" }, { "name": "Kept Artist", "status": "weird", "currentShare": -4 } ] } } }
        """
        let p = try JSONDecoder().decode(ListeningInsight.self, from: Data(partial.utf8))
        let presentation = try XCTUnwrap(p.presentation)
        XCTAssertEqual(presentation.metrics?.count, 5)
        XCTAssertEqual(presentation.metrics?[0].label, "A")
        XCTAssertEqual(presentation.drivers?.count, 3)
        XCTAssertEqual(presentation.visual?.bars?.first?.fraction, 1.0)
        XCTAssertEqual(presentation.artists?.movers?.count, 1)
        XCTAssertEqual(presentation.artists?.movers?.first?.name, "Kept Artist")
        XCTAssertEqual(presentation.artists?.movers?.first?.status, "steady")
        XCTAssertEqual(presentation.artists?.movers?.first?.currentShare, 0.0)
    }

    func testPresentationHelpersAreHumanReadable() {
        XCTAssertEqual(InsightPresentation.signalLabel(for: 88), "Strong signal")
        XCTAssertEqual(InsightPresentation.signalLabel(for: 60), "Clear signal")
        XCTAssertEqual(InsightPresentation.signalLabel(for: 40), "Steady signal")
        XCTAssertEqual(InsightPresentation.signalLabel(for: 12), "Subtle signal")
        XCTAssertFalse(InsightPresentation.signalExplanation(for: 60).contains("60"))
        for kind in [
            "volume_comparison", "year_over_year", "artist_dominance", "artist_rank_change",
            "top_five_share", "breadth", "rotation", "peak_month", "active_day_intensity",
            "streak", "weekday_rhythm", "daily_consistency", "volume_record", "streak_record",
        ] {
            let text = InsightPresentation.methodologyText(for: kind)
            XCTAssertFalse(text.isEmpty)
            XCTAssertTrue(text.hasSuffix("."))
            XCTAssertFalse(text.contains("_"))
        }
        let human = InsightPresentation.humanizedEvidence("currentMs=349200000; changePct=-17.09; windowDays=31; yearsApart=1")
        XCTAssertFalse(human.contains("currentMs"))
        XCTAssertFalse(human.contains("changePct"))
        XCTAssertFalse(human.contains("windowDays"))
        XCTAssertFalse(human.contains("yearsApart"))
        XCTAssertTrue(human.contains("Current listening"))
        XCTAssertTrue(human.contains("-17.09%"))
        XCTAssertEqual(InsightPresentation.humanizedEvidence("Plain sentence."), "Plain sentence.")

        let metrics = (0..<5).map { InsightMetric(label: "L\($0)", value: "V\($0)", caption: nil, deltaText: nil, direction: nil) }
        XCTAssertEqual(InsightPresentation.metricRows(metrics).map(\.count), [3, 2])
        XCTAssertEqual(InsightPresentation.metricRows(Array(metrics.prefix(3))).map(\.count), [3])
    }

    // MARK: Card UI

    @MainActor
    private static func allAccessibilityLabels(in view: NSView) -> [String] {
        var result: [String] = []
        if let label = view.accessibilityLabel(), !label.isEmpty, !(view is InsightCardView) {
            result.append(label)
        }
        for sub in view.subviews {
            result.append(contentsOf: allAccessibilityLabels(in: sub))
        }
        return result
    }

    @MainActor
    private static func allVisibleStrings(in view: NSView) -> [String] {
        func effectivelyHidden(_ view: NSView) -> Bool {
            var current: NSView? = view
            while let v = current {
                if v.isHidden { return true }
                current = v.superview
            }
            return false
        }
        var result: [String] = []
        if let field = view as? NSTextField, !effectivelyHidden(field) {
            let text = field.stringValue.isEmpty ? field.attributedStringValue.string : field.stringValue
            if !text.isEmpty { result.append(text) }
        }
        if let button = view as? NSButton, !effectivelyHidden(button) {
            let text = button.title.isEmpty ? button.attributedTitle.string : button.title
            if !text.isEmpty { result.append(text) }
        }
        for sub in view.subviews {
            result.append(contentsOf: allVisibleStrings(in: sub))
        }
        return result
    }

    @MainActor
    func testStructuredCardShowsHumanStoryAndDisclosure() throws {
        let insight = try decodeStructured()
        for size in [NSSize(width: 708, height: 760), NSSize(width: 900, height: 760), NSSize(width: 1140, height: 760)] {
            let card = InsightCardView(insight: insight, rank: 1)
            let (window, _) = InsightTestSupport.host(card, size: size)
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            card.layoutSubtreeIfNeeded()

            // Headline and hero come from the structured statement, not raw evidence.
            XCTAssertEqual(card.titleLabel.stringValue, "Listening time fell 17% versus March 2024")
            XCTAssertEqual(card.contextLabel.stringValue, "March 2025 vs March 2024 · matched 31-day window")
            XCTAssertNotNil(card.heroView)
            XCTAssertNotNil(card.metricsView)
            XCTAssertNotNil(card.artistsView)
            XCTAssertNil(card.comparisonLabel, "Structured cards must not show raw prior period keys as a comparison pill")
            XCTAssertEqual(card.driversStack.arrangedSubviews.count, 3)

            // Primary visible text contains no debug tokens or raw score.
            let visible = Self.allVisibleStrings(in: card)
            let joined = visible.joined(separator: " | ")
            for token in ["currentMs", "priorMs", "changePct", "windowDays", "yearsApart", "priorCutoff", "RECORDED EVIDENCE", "Derived · Score", "Score 68.50", "68.5"] {
                XCTAssertFalse(joined.contains(token), "Found debug token \(token) in visible card text: \(joined)")
            }
            XCTAssertFalse(joined.contains("Clear signal"))
            XCTAssertTrue(joined.contains("Listening time fell 17%"))
            XCTAssertFalse(joined.contains("WHAT STANDS OUT"))
            XCTAssertFalse(joined.contains("Active days held even at 20"))
            XCTAssertTrue(joined.contains("Compare artists") || joined.contains("Artist movers"))
            XCTAssertTrue(joined.contains("Open Replay"))
            let subLabels = Self.allAccessibilityLabels(in: card).joined(separator: " | ")
            XCTAssertTrue(subLabels.contains("Synthetic Beta"))
            XCTAssertTrue(subLabels.contains("Synthetic Golf"))
            XCTAssertTrue(subLabels.contains("new to the top list"))
            XCTAssertTrue(subLabels.contains("Synthetic Foxtrot"))
            XCTAssertTrue(subLabels.contains("left the top list"))
            XCTAssertTrue(subLabels.contains("Clear signal"))

            // CTA stays inside the card.
            XCTAssertGreaterThan(card.openButton.frame.width, 70)
            XCTAssertGreaterThan(card.openButton.frame.height, 20)
            XCTAssertLessThanOrEqual(card.openButton.frame.maxX, card.bounds.width + 0.5)
            XCTAssertGreaterThan(card.openButton.frame.minX, 0)
            XCTAssertGreaterThan(card.bounds.height, 260)
            XCTAssertFalse(card.hasAmbiguousLayout)

            // Disclosure is collapsed by default; opening shows human methodology.
            XCTAssertFalse(card.disclosureButton.isExpanded)
            XCTAssertTrue(card.disclosurePanel.isHidden)
            XCTAssertFalse(joined.contains("Compares the same calendar month"))
            let collapsedHeight = card.frame.height
            card.disclosureButton.performClick(nil)
            card.layoutSubtreeIfNeeded()
            XCTAssertTrue(card.disclosureButton.isExpanded)
            XCTAssertFalse(card.disclosurePanel.isHidden)
            let expandedText = Self.allVisibleStrings(in: card).joined(separator: " | ")
            XCTAssertTrue(expandedText.contains("WHAT STANDS OUT"))
            XCTAssertTrue(expandedText.contains("Active days held even at 20"))
            XCTAssertGreaterThan(card.frame.height, collapsedHeight)
            XCTAssertTrue(card.methodologyLabel.stringValue.contains("same calendar month"))
            XCTAssertTrue(card.evidenceLabel.stringValue.contains("Current listening"))
            XCTAssertFalse(card.evidenceLabel.stringValue.contains("currentMs"))
            XCTAssertFalse(card.evidenceLabel.stringValue.contains("changePct"))
            let expandedVisible = Self.allVisibleStrings(in: card).joined(separator: " | ")
            XCTAssertTrue(expandedVisible.contains("How this is derived") || expandedVisible.contains("Hide derivation"))
            XCTAssertTrue(expandedVisible.contains("same calendar month"))
            XCTAssertFalse(expandedVisible.contains("currentMs"))
            XCTAssertFalse(expandedVisible.contains("changePct"))
            card.disclosureButton.performClick(nil)
            card.layoutSubtreeIfNeeded()
            XCTAssertTrue(card.disclosurePanel.isHidden)
            XCTAssertEqual(card.frame.height, collapsedHeight, accuracy: 1)

            // Accessibility summarizes the human story, not raw evidence.
            let spoken = try XCTUnwrap(card.accessibilityLabel())
            XCTAssertTrue(spoken.contains("Listening time fell 17%"))
            XCTAssertTrue(spoken.contains("Signal strength: Clear signal"))
            XCTAssertTrue(spoken.contains("down -17%"))
            XCTAssertTrue(spoken.contains("Synthetic Beta"))
            XCTAssertTrue(spoken.contains("new to the top list"))
            XCTAssertFalse(spoken.contains("currentMs"))
            XCTAssertFalse(spoken.contains("changePct"))
            XCTAssertFalse(spoken.contains("RECORDED EVIDENCE"))
        }
    }

    @MainActor
    func testCardHidesArtistSectionWhenUnavailable() throws {
        let json = """
        { "id": "w", "kind": "weekday_rhythm", "period": "2025-03", "title": "Raw title",
          "detail": "Raw detail.", "evidence": "weekendMs=100; weekdayMs=200", "score": 44.0, "comparison": null,
          "presentation": { "version": 1, "kicker": "Weekly rhythm", "statement": "Weekends took 62% of listening",
            "context": "March 2025 · 20 active days",
            "stat": { "value": "62%", "label": "of listening time on weekends", "caption": "vs 33% of active days" },
            "metrics": [ { "label": "Weekend time", "value": "12h", "caption": "6 active days" },
                         { "label": "Weekday time", "value": "8h", "caption": "14 active days" } ],
            "visual": { "type": "day_strip", "caption": "Listening by day of week",
              "days": [ { "label": "Mon", "valueText": "1h", "fraction": 0.2 }, { "label": "Sat", "valueText": "6h", "fraction": 1.0, "emphasis": true, "tone": "weekend" } ] },
            "drivers": ["Weekends carried 62% of listening time across 33% of active days."] } }
        """
        let insight = try JSONDecoder().decode(ListeningInsight.self, from: Data(json.utf8))
        let card = InsightCardView(insight: insight, rank: 2)
        let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 708, height: 720))
        defer { window.close() }
        card.layoutSubtreeIfNeeded()
        XCTAssertNil(card.artistsView)
        XCTAssertNil(card.comparisonView)
        XCTAssertEqual(card.titleLabel.stringValue, "Weekends took 62% of listening")
        XCTAssertNotNil(card.visualView)
        let visible = Self.allVisibleStrings(in: card).joined(separator: " | ")
        XCTAssertTrue(visible.contains("Weekly rhythm"))
        XCTAssertTrue(visible.contains("62%"))
        XCTAssertFalse(visible.contains("Compare artists"))
        XCTAssertFalse(visible.contains("weekendMs"))
        XCTAssertFalse(visible.contains("Raw title"))
        let spoken = try XCTUnwrap(card.accessibilityLabel())
        XCTAssertTrue(spoken.contains("Weekends took 62% of listening"))
        XCTAssertFalse(spoken.contains("Raw title"))
        XCTAssertGreaterThan(card.bounds.height, 200)
        XCTAssertLessThanOrEqual(card.openButton.frame.maxX, card.bounds.width + 0.5)
    }

    @MainActor
    func testLegacyCardFallbackKeepsHumanDetailAndDisclosure() throws {
        let json = """
        { "id": "legacy", "kind": "streak", "period": "2024-03", "title": "A steady March",
          "detail": "Listening stayed consistent across the month.",
          "evidence": "streakDays=7; activeDays=20", "score": 42.0, "comparison": "+8.2 points vs February" }
        """
        let insight = try JSONDecoder().decode(ListeningInsight.self, from: Data(json.utf8))
        let card = InsightCardView(insight: insight, rank: 1)
        let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 900, height: 600))
        defer { window.close() }
        card.layoutSubtreeIfNeeded()
        XCTAssertEqual(card.titleLabel.stringValue, "A steady March")
        XCTAssertEqual(card.comparisonLabel?.stringValue, "+8.2 points vs February")
        XCTAssertNotNil(card.comparisonView)
        XCTAssertNil(card.artistsView)
        XCTAssertNil(card.heroView)
        let visible = Self.allVisibleStrings(in: card).joined(separator: " | ")
        XCTAssertTrue(visible.contains("A steady March"))
        XCTAssertTrue(visible.contains("Listening stayed consistent across the month."))
        XCTAssertTrue(visible.contains("+8.2 points vs February"))
        XCTAssertFalse(visible.contains("streakDays"))
        XCTAssertFalse(visible.contains("RECORDED EVIDENCE"))
        XCTAssertFalse(visible.contains("Derived · Score"))
        XCTAssertFalse(visible.contains("42.00"))
        XCTAssertTrue(card.evidenceLabel.stringValue.contains("Streak days: 7"))
        XCTAssertFalse(card.evidenceLabel.stringValue.contains("streakDays"))
        let spoken = try XCTUnwrap(card.accessibilityLabel())
        XCTAssertTrue(spoken.contains("A steady March"))
        XCTAssertTrue(spoken.contains("Listening stayed consistent"))
        XCTAssertFalse(spoken.contains("streakDays"))
        XCTAssertFalse(spoken.contains("Score"))
    }

    @MainActor
    func testAllVisualTypesRenderWithoutAmbiguousLayout() throws {
        let payloads: [String] = [
            """
            { "version": 1, "kicker": "Bars", "statement": "Bars render",
              "visual": { "type": "bars", "caption": "Range", "bars": [ { "label": "Low", "valueText": "1h", "fraction": 0.2, "detail": "min" }, { "label": "High", "valueText": "5h", "fraction": 1.0, "detail": "max", "emphasis": true } ] },
              "drivers": ["Bars driver."] }
            """,
            """
            { "version": 1, "kicker": "Share", "statement": "Share renders",
              "stat": { "value": "62%", "label": "top share", "caption": "4 artists" },
              "visual": { "type": "share", "caption": "Share of time", "segments": [ { "label": "Artist One", "valueText": "40%", "fraction": 0.4, "detail": "4h" }, { "label": "Artist Two", "valueText": "22%", "fraction": 0.22, "detail": "2h" }, { "label": "Everyone else", "valueText": "38%", "fraction": 0.38, "detail": "4h" } ] },
              "drivers": ["Share driver."] }
            """,
            """
            { "version": 1, "kicker": "Movement", "statement": "Movement renders",
              "stat": { "value": "#3 → #1", "label": "Artist One", "caption": "2 places up" },
              "delta": { "text": "↑ 2", "direction": "up", "caption": "places" },
              "visual": { "type": "movement", "caption": "Moves", "rows": [ { "label": "Artist One", "fromText": "#3", "toText": "#1", "direction": "up", "detail": "18% → 29%" } ] },
              "drivers": ["Movement driver."] }
            """,
            """
            { "version": 1, "kicker": "Strip", "statement": "Strip renders",
              "visual": { "type": "day_strip", "caption": "Days", "days": [ { "label": "Mon", "valueText": "1h", "fraction": 0.4, "tone": "weekday" }, { "label": "Sat", "valueText": "2h", "fraction": 1.0, "emphasis": true, "tone": "weekend" } ] },
              "drivers": ["Strip driver."] }
            """,
        ]
        for (index, json) in payloads.enumerated() {
            let payload = try JSONDecoder().decode(InsightPresentationPayload.self, from: Data(json.utf8))
            let clean = try XCTUnwrap(payload.sanitized())
            let insight = ListeningInsight(
                id: "k\(index)", kind: "rotation", period: "2025-03",
                title: "Legacy \(index)", detail: "Detail \(index).", evidence: "rawKey=1; otherKey=2",
                score: 51.0, comparison: nil, presentation: clean
            )
            let card = InsightCardView(insight: insight, rank: index + 1)
            let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 708, height: 760))
            defer { window.close() }
            card.layoutSubtreeIfNeeded()
            XCTAssertNotNil(card.visualView, "visual for payload \(index)")
            XCTAssertFalse(card.hasAmbiguousLayout)
            XCTAssertGreaterThan(card.bounds.height, 120)
            XCTAssertLessThanOrEqual(card.openButton.frame.maxX, card.bounds.width + 0.5)
            let visible = Self.allVisibleStrings(in: card).joined(separator: " | ")
            XCTAssertFalse(visible.contains("rawKey"))
            XCTAssertFalse(visible.contains("otherKey"))
            XCTAssertTrue(visible.contains(clean.statement ?? ""))
        }
    }

    @MainActor
    func testStructuredCardsLayoutInInsightsViewAtWidths() throws {
        let decoded = try decodeStructured()
        let structured = ListeningInsight(
            id: "story-yoy", kind: decoded.kind, period: "2024-03",
            title: decoded.title, detail: decoded.detail, evidence: decoded.evidence,
            score: decoded.score, comparison: decoded.comparison, presentation: decoded.presentation
        )
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dashboard = dir.appendingPathComponent("dashboard.json").path
        let archive = try XCTUnwrap(ReplayArchive.load(beside: dashboard))
        XCTAssertEqual(InsightPresentation.rankedInsights([structured], periodKey: "2024-03").map(\.id), ["story-yoy"])

        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660), NSSize(width: 708, height: 660)] {
            let view = InsightsView(archive: archive, insights: [structured], sourcePath: dashboard)
            let (window, _) = InsightTestSupport.host(view, size: size)
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            view.selectPeriod(key: "2024-03")
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.cards.count, 1)
            let card = try XCTUnwrap(view.cards.first)
            card.layoutSubtreeIfNeeded()
            let doc = try XCTUnwrap(view.scrollView.documentView)
            XCTAssertFalse(view.hasAmbiguousLayout)
            XCTAssertGreaterThan(card.frame.width, 500)
            XCTAssertLessThanOrEqual(card.frame.maxX, doc.frame.width + 0.5)
            XCTAssertNotNil(card.artistsView)
            XCTAssertNotNil(card.metricsView)
            XCTAssertNotNil(card.heroView)
            XCTAssertLessThanOrEqual(card.openButton.frame.maxX, card.bounds.width + 0.5)
            XCTAssertGreaterThan(view.openReplayButton.frame.width, 70)
            XCTAssertGreaterThan(card.frame.height, 260)

            let visible = Self.allVisibleStrings(in: card).joined(separator: " | ")
            for token in ["currentMs", "priorMs", "changePct", "windowDays", "yearsApart", "RECORDED EVIDENCE", "Derived · Score", "Score 68.50"] {
                XCTAssertFalse(visible.contains(token), "Found \(token) at width \(size.width)")
            }
            XCTAssertTrue(visible.contains("Listening time fell 17%"))

            // Expanding disclosure reflows cleanly at every width.
            card.disclosureButton.performClick(nil)
            view.layoutSubtreeIfNeeded()
            XCTAssertFalse(view.hasAmbiguousLayout)
            XCTAssertFalse(card.disclosurePanel.isHidden)
            XCTAssertLessThanOrEqual(card.disclosurePanel.frame.maxX, card.bounds.width + 0.5)
            XCTAssertLessThanOrEqual(card.openButton.frame.maxX, card.bounds.width + 0.5)

            // Artist comparison divider must remain a hairline even when hosted with spare height.
            if let artistsView = card.artistsView {
                let tallCard = InsightCardView(insight: structured, rank: 1)
                let (tallWindow, _) = InsightTestSupport.host(tallCard, size: NSSize(width: 820, height: 640))
                defer { tallWindow.close() }
                tallCard.layoutSubtreeIfNeeded()
                if let stack = tallCard.subviews.compactMap({ $0 as? NSStackView }).first,
                   let idx = stack.arrangedSubviews.firstIndex(where: { $0 === tallCard.artistsView }),
                   idx > 0 {
                    let divider = stack.arrangedSubviews[idx - 1]
                    XCTAssertLessThanOrEqual(divider.frame.height, 1.0, "Divider above artist comparison must stay hairline height")
                }
                _ = artistsView
            }
        }
    }

    @MainActor
    func testNoIdleTimerOrDisplayLinkAddedByCard() throws {
        let insight = try decodeStructured()
        let coordinator = InsightMetalCoordinator.shared
        let linkCountBefore = coordinator.createdDisplayLinkCount
        let card = InsightCardView(insight: insight, rank: 1)
        XCTAssertTrue(card.subviews.allSatisfy { !($0 is NSProgressIndicator) })
        let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 900, height: 760))
        defer { window.close() }
        card.layoutSubtreeIfNeeded()
        card.disclosureButton.performClick(nil)
        card.layoutSubtreeIfNeeded()
        XCTAssertFalse(coordinator.isDisplayLinkActive)
        XCTAssertEqual(coordinator.createdDisplayLinkCount, linkCountBefore)
    }
}

// MARK: - Opt-in synthetic previews

extension InsightStoryTests {
    #if AM_STATS_PREVIEWS
    @MainActor
    func testRenderInsightStoryPreviewsWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["INSIGHTS_STORY_WRITE_PREVIEWS"] == "1" else {
            throw XCTSkip("Set INSIGHTS_STORY_WRITE_PREVIEWS=1 to render synthetic story previews.")
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixtureDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["INSIGHTS_STORY_FIXTURE_DIR"]
            ?? root.appendingPathComponent("analysis/local/insights-story").path, isDirectory: true)
        let outputDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["INSIGHTS_STORY_PREVIEWS_DIR"]
            ?? fixtureDir.appendingPathComponent("previews").path, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let archiveData = try Data(contentsOf: fixtureDir.appendingPathComponent("replay.json"))
        let insightsData = try Data(contentsOf: fixtureDir.appendingPathComponent("insights.json"))
        let archive = try JSONDecoder().decode(ReplayArchive.self, from: archiveData)
        let insightArchive = try JSONDecoder().decode(InsightArchive.self, from: insightsData)
        let insights = insightArchive.insights.filter { insight in
            archive.periods.contains { $0.key == insight.period } && insight.score.isFinite
        }.sorted { $0.score > $1.score }
        XCTAssertFalse(insights.isEmpty)
        XCTAssertTrue(insights.contains { $0.presentation?.artists?.movers?.isEmpty == false })

        func writePNG(_ view: NSView, to url: URL) throws {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { return }
            try data.write(to: url)
        }

        func renderFullView(width: CGFloat, height: CGFloat, disclosureExpanded: Bool = false) throws {
            let view = InsightsView(archive: archive, insights: insights, sourcePath: fixtureDir.appendingPathComponent("dashboard.json").path)
            let (window, _) = InsightTestSupport.host(view, size: NSSize(width: width, height: height))
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            view.selectPeriod(key: "2025-03")
            view.layoutSubtreeIfNeeded()
            if disclosureExpanded, let card = view.cards.first {
                card.disclosureButton.performClick(nil)
                view.layoutSubtreeIfNeeded()
            }
            let suffix = disclosureExpanded ? "-derived" : ""
            try writePNG(view, to: outputDir.appendingPathComponent("story-\(Int(width))x\(Int(height))\(suffix).png"))
        }

        for (width, height) in [(1140.0, 854.0), (900.0, 660.0), (708.0, 660.0)] {
            try renderFullView(width: CGFloat(width), height: CGFloat(height))
        }
        try renderFullView(width: 1140, height: 1280, disclosureExpanded: true)
        try renderFullView(width: 708, height: 1280, disclosureExpanded: true)

        let keyKinds = [
            "year_over_year", "artist_rank_change", "volume_record", "weekday_rhythm",
            "top_five_share", "active_day_intensity", "rotation", "daily_consistency",
            "peak_month", "artist_dominance", "streak", "volume_comparison", "breadth",
            "streak_record",
        ]
        for kind in keyKinds {
            let candidates = insights.filter { $0.kind == kind && $0.presentation != nil }
            guard let insight = candidates.first(where: { $0.period == "2025-03" && ($0.presentation?.artists?.movers?.isEmpty == false) })
                ?? candidates.first(where: { $0.period == "2025-03" })
                ?? candidates.first else { continue }
            let rank = (insights.firstIndex(where: { $0.id == insight.id }) ?? 0) + 1
            for width in [1140.0, 900.0, 708.0] {
                let canvas = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 1200))
                canvas.wantsLayer = true
                canvas.layer?.backgroundColor = InsightPalette.ivory.cgColor
                let card = InsightCardView(insight: insight, rank: rank)
                card.translatesAutoresizingMaskIntoConstraints = false
                canvas.addSubview(card)
                NSLayoutConstraint.activate([
                    card.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 28),
                    card.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -28),
                    card.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 22),
                ])
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 1200),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = canvas
                canvas.frame = NSRect(x: 0, y: 0, width: width, height: 1200)
                canvas.layoutSubtreeIfNeeded()
                let cardHeight = card.frame.height
                let canvasHeight = ceil(cardHeight + 44)
                window.setContentSize(NSSize(width: width, height: canvasHeight))
                canvas.frame = NSRect(x: 0, y: 0, width: width, height: canvasHeight)
                canvas.layoutSubtreeIfNeeded()
                try writePNG(canvas, to: outputDir.appendingPathComponent("card-\(kind)-\(Int(width))x\(Int(canvasHeight)).png"))
                window.close()
            }
        }
        print("Synthetic insight story previews written to \(outputDir.path)")
    }
    #endif
}
