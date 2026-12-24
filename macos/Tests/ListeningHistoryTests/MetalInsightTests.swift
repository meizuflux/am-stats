import AppKit
import XCTest
@testable import ListeningHistory

final class MetalInsightTests: XCTestCase {
    // MARK: - Synthetic fixtures

    private static func comparisonSide(_ label: String, _ value: Double?, _ valueText: String) -> InsightComparison.Side {
        InsightComparison.Side(label: label, value: value, valueText: valueText)
    }

    private static func comparison(
        currentLabel: String = "March 2025",
        currentValue: Double? = 97,
        currentText: String = "97h",
        priorLabel: String = "March 2024",
        priorValue: Double? = 117,
        priorText: String = "117h"
    ) -> InsightComparison {
        InsightComparison(
            unit: "hours",
            current: comparisonSide(currentLabel, currentValue, currentText),
            prior: comparisonSide(priorLabel, priorValue, priorText)
        )
    }

    private static func mover(
        _ name: String,
        status: String,
        priorRank: Int?,
        currentRank: Int?,
        priorShare: Double?,
        currentShare: Double?,
        rankText: String? = nil,
        shareText: String? = nil,
        timeText: String? = nil,
        deltaText: String? = nil
    ) -> InsightArtistMover {
        InsightArtistMover(
            name: name,
            status: status,
            priorRank: priorRank,
            currentRank: currentRank,
            priorShare: priorShare,
            currentShare: currentShare,
            shareDeltaPct: nil,
            direction: status == "down" || status == "dropped" ? "down" : "up",
            rankText: rankText,
            shareText: shareText,
            timeText: timeText,
            deltaText: deltaText
        )
    }

    private static func yearOverYearMovers() -> [InsightArtistMover] {
        [
            mover("Synthetic Beta", status: "up", priorRank: 2, currentRank: 1,
                  priorShare: 0.24, currentShare: 0.38, rankText: "#2 → #1",
                  shareText: "24% → 38%", timeText: "28h → 37h", deltaText: "+14.0 pts"),
            mover("Synthetic Alpha", status: "down", priorRank: 1, currentRank: 3,
                  priorShare: 0.30, currentShare: 0.16, rankText: "#1 → #3",
                  shareText: "30% → 16%", timeText: "35h → 16h", deltaText: "-14.0 pts"),
            mover("Synthetic Golf", status: "new", priorRank: nil, currentRank: 4,
                  priorShare: nil, currentShare: 0.12, rankText: "New in top 10",
                  shareText: "— → 12%", timeText: "12h", deltaText: "12% new"),
            mover("Synthetic Foxtrot", status: "dropped", priorRank: 6, currentRank: nil,
                  priorShare: 0.05, currentShare: nil, rankText: "Left top 10",
                  shareText: "5% → —", timeText: "was 6h", deltaText: "was 5%"),
        ]
    }

    private static func presentation(
        kicker: String,
        statement: String,
        context: String? = nil,
        delta: InsightDelta? = nil,
        stat: InsightStat? = nil,
        comparison: InsightComparison? = nil,
        metrics: [InsightMetric] = [],
        visual: InsightVisual? = nil,
        drivers: [String] = [],
        artists: InsightArtistComparison? = nil
    ) -> InsightPresentationPayload {
        InsightPresentationPayload(
            version: 1,
            kicker: kicker,
            statement: statement,
            context: context,
            delta: delta,
            stat: stat,
            comparison: comparison,
            metrics: metrics.isEmpty ? nil : metrics,
            visual: visual,
            drivers: drivers.isEmpty ? nil : drivers,
            artists: artists
        )
    }

    private static func insight(
        id: String,
        kind: String,
        period: String = "2024-03",
        score: Double = 68,
        title: String = "Synthetic insight title",
        detail: String = "Synthetic insight detail for layout and rendering.",
        evidence: String = "currentMs=100; priorMs=120",
        comparisonText: String? = nil,
        presentation: InsightPresentationPayload?
    ) -> ListeningInsight {
        ListeningInsight(
            id: id,
            kind: kind,
            period: period,
            title: title,
            detail: detail,
            evidence: evidence,
            score: score,
            comparison: comparisonText,
            presentation: presentation
        )
    }

    private static func yearOverYearInsight(period: String = "2024-03") -> ListeningInsight {
        let comparison = comparison()
        let metrics = [
            InsightMetric(label: "Listening time", value: "97h", caption: "vs 117h prior", deltaText: "-17%", direction: "down"),
            InsightMetric(label: "Active days", value: "20", caption: "vs 21 prior", deltaText: "-5%", direction: "down"),
            InsightMetric(label: "Plays", value: "342", caption: "vs 340 prior", deltaText: "+1%", direction: "up"),
            InsightMetric(label: "Per active day", value: "4.9h", caption: "vs 5.6h", deltaText: "-13%", direction: "down"),
        ]
        let presentation = presentation(
            kicker: "Year over year",
            statement: "Listening time fell 17% versus March 2024",
            context: "March 2025 vs March 2024 · matched 31-day window",
            delta: InsightDelta(text: "-17%", direction: "down", caption: "vs March 2024"),
            comparison: comparison,
            metrics: metrics,
            visual: InsightVisual(type: "comparison", caption: nil, legend: nil, bars: nil, segments: nil, days: nil, rows: nil),
            drivers: [
                "Active days held even at 20 across the matched 31-day window.",
                "Time per active day moved from 5.6h to 4.9h (-13%).",
                "Plays per active day stayed flat at 17.0 while average time per play fell.",
            ],
            artists: InsightArtistComparison(
                title: "Artist movers",
                subtitle: "March 2024 → March 2025 · matched 31-day window",
                movers: yearOverYearMovers(),
                comparedCount: 6,
                capped: false
            )
        )
        return insight(
            id: "year_over_year:\(period)",
            kind: "year_over_year",
            period: period,
            score: 68.5,
            title: "Your listening in March 2025 fell 17% versus March 2024",
            detail: "Synthetic detail: 97.0 hours across 20 active days compared with 117.0 hours.",
            evidence: "currentMs=349200000; priorMs=421200000; changePct=-17.09",
            comparisonText: "2024-03",
            presentation: presentation
        )
    }

    private static func comparisonInsight(
        period: String,
        current: Double,
        prior: Double,
        kind: String = "year_over_year"
    ) -> ListeningInsight {
        let currentText = "\(Int(current))h"
        let priorText = "\(Int(prior))h"
        let deltaText = current >= prior ? "+\(Int(((current - prior) / max(prior, 1) * 100).rounded()))%" : "-\(Int(((prior - current) / max(prior, 1) * 100).rounded()))%"
        let direction = current >= prior ? "up" : "down"
        let model = comparison(
            currentLabel: "Current window", currentValue: current, currentText: currentText,
            priorLabel: "Prior window", priorValue: prior, priorText: priorText
        )
        let presentation = presentation(
            kicker: "Year over year",
            statement: "Listening changed \(deltaText) versus the prior window",
            context: "\(period) · synthetic matched window",
            delta: InsightDelta(text: deltaText, direction: direction, caption: "vs prior window"),
            comparison: model,
            metrics: [InsightMetric(label: "Listening time", value: currentText, caption: "vs \(priorText) prior", deltaText: deltaText, direction: direction)],
            visual: InsightVisual(type: "comparison", caption: nil, legend: nil, bars: nil, segments: nil, days: nil, rows: nil),
            drivers: ["Synthetic driver for comparison geometry."],
            artists: nil
        )
        return insight(
            id: "year_over_year:\(period)",
            kind: kind,
            period: period,
            score: 72,
            title: "Synthetic comparison card",
            detail: "Synthetic detail for comparison card.",
            comparisonText: "prior-window",
            presentation: presentation
        )
    }

    private static func dayStripInsight(period: String = "2024-03") -> ListeningInsight {
        let presentation = presentation(
            kicker: "Weekly rhythm",
            statement: "Weekends took 62% of listening",
            context: "March 2025 · 20 active days",
            stat: InsightStat(value: "62%", label: "of listening time on weekends", caption: "vs 33% of active days"),
            metrics: [
                InsightMetric(label: "Weekend time", value: "12h", caption: "6 active days", deltaText: nil, direction: nil),
                InsightMetric(label: "Weekday time", value: "8h", caption: "14 active days", deltaText: nil, direction: nil),
            ],
            visual: InsightVisual(
                type: "day_strip",
                caption: "Listening by day of week",
                legend: nil,
                bars: nil,
                segments: nil,
                days: [
                    InsightVisualDay(label: "Mon", valueText: "1h", fraction: 0.2, emphasis: false, tone: nil),
                    InsightVisualDay(label: "Tue", valueText: "1.5h", fraction: 0.3, emphasis: false, tone: nil),
                    InsightVisualDay(label: "Wed", valueText: "1.2h", fraction: 0.25, emphasis: false, tone: nil),
                    InsightVisualDay(label: "Thu", valueText: "1.7h", fraction: 0.35, emphasis: false, tone: nil),
                    InsightVisualDay(label: "Fri", valueText: "2.4h", fraction: 0.5, emphasis: false, tone: nil),
                    InsightVisualDay(label: "Sat", valueText: "6h", fraction: 1.0, emphasis: true, tone: "weekend"),
                    InsightVisualDay(label: "Sun", valueText: "4h", fraction: 0.8, emphasis: true, tone: "weekend"),
                ],
                rows: nil
            ),
            drivers: ["Weekends carried 62% of listening time across 33% of active days."],
            artists: nil
        )
        return insight(
            id: "weekday_rhythm:\(period)",
            kind: "weekday_rhythm",
            period: period,
            score: 64,
            title: "Weekends took 62% of listening",
            detail: "Synthetic detail for weekday rhythm.",
            evidence: "weekendMs=100; weekdayMs=200",
            presentation: presentation
        )
    }

    private static func artistRankChangeInsight() -> ListeningInsight {
        let movers = [
            mover("Synthetic Beta", status: "up", priorRank: 2, currentRank: 1,
                  priorShare: 0.24, currentShare: 0.38, rankText: "#2 → #1",
                  shareText: "24% → 38%", timeText: "28h → 37h", deltaText: "+14.0 pts"),
            mover("Synthetic Alpha", status: "down", priorRank: 1, currentRank: 3,
                  priorShare: 0.30, currentShare: 0.16, rankText: "#1 → #3",
                  shareText: "30% → 16%", timeText: "35h → 16h", deltaText: "-14.0 pts"),
            mover("Synthetic Echo", status: "top", priorRank: 3, currentRank: 2,
                  priorShare: 0.21, currentShare: 0.25, rankText: "#3 → #2",
                  shareText: "21% → 25%", timeText: "24h → 29h", deltaText: "+4.0 pts"),
            mover("Synthetic Golf", status: "new", priorRank: nil, currentRank: 4,
                  priorShare: nil, currentShare: 0.12, rankText: "New in top 10",
                  shareText: "— → 12%", timeText: "12h", deltaText: "12% new"),
        ]
        let presentation = presentation(
            kicker: "Artist momentum",
            statement: "Synthetic Beta climbed to #1",
            context: "March 2025 · top artist movement",
            delta: InsightDelta(text: "+14 pts", direction: "up", caption: "share of listening"),
            metrics: [
                InsightMetric(label: "Share", value: "38%", caption: "from 24% prior", deltaText: "+14 pts", direction: "up"),
                InsightMetric(label: "Rank", value: "#1", caption: "from #2 prior", deltaText: "+1", direction: "up"),
                InsightMetric(label: "Time", value: "37h", caption: "from 28h prior", deltaText: "+32%", direction: "up"),
            ],
            visual: InsightVisual(
                type: "movement",
                caption: "Rank movement since the prior window",
                legend: nil,
                bars: nil,
                segments: nil,
                days: nil,
                rows: [
                    InsightVisualMovement(label: "Synthetic Beta", fromText: "#2", toText: "#1", direction: "up", detail: "Share rose from 24% to 38%"),
                    InsightVisualMovement(label: "Synthetic Alpha", fromText: "#1", toText: "#3", direction: "down", detail: "Share fell from 30% to 16%"),
                ]
            ),
            drivers: ["Synthetic Beta moved two places while widening share by 14 points."],
            artists: InsightArtistComparison(
                title: "Artist movers",
                subtitle: "February → March 2025 · synthetic roster",
                movers: movers,
                comparedCount: 6,
                capped: false
            )
        )
        return insight(
            id: "artist_momentum:2024-03",
            kind: "artist_momentum",
            period: "2024-03",
            score: 70,
            title: "Synthetic Beta climbed to #1",
            detail: "Synthetic detail for artist rank change.",
            evidence: "rankChange=2; shareDeltaPct=14",
            presentation: presentation
        )
    }

    private static func volumeRecordInsight() -> ListeningInsight {
        let comp = comparison(
            currentLabel: "March 2025", currentValue: 120, currentText: "120h",
            priorLabel: "Prior best", priorValue: 110, priorText: "110h"
        )
        let presentation = presentation(
            kicker: "Volume record",
            statement: "March listening hit a new high",
            context: "March 2025 · 120h across 22 active days",
            delta: InsightDelta(text: "+8%", direction: "up", caption: "vs prior best"),
            comparison: comp,
            metrics: [
                InsightMetric(label: "Listening time", value: "120h", caption: "vs 110h prior best", deltaText: "+8%", direction: "up"),
                InsightMetric(label: "Active days", value: "22", caption: "vs 20 prior", deltaText: "+2", direction: "up"),
                InsightMetric(label: "Plays", value: "410", caption: "vs 380 prior", deltaText: "+8%", direction: "up"),
            ],
            visual: InsightVisual(type: "comparison", caption: nil, legend: nil, bars: nil, segments: nil, days: nil, rows: nil),
            drivers: [
                "Listening time passed the prior best by 10 hours.",
                "Active days rose to 22 across the month.",
            ],
            artists: nil
        )
        return insight(
            id: "volume_record:2024-03",
            kind: "volume_record",
            period: "2024-03",
            score: 80,
            title: "March listening hit a new high",
            detail: "Synthetic volume record detail.",
            evidence: "currentMs=100; priorMs=90",
            presentation: presentation
        )
    }

    private static func dominanceShareInsight() -> ListeningInsight {
        let presentation = presentation(
            kicker: "Artist concentration",
            statement: "One synthetic artist took 46% of listening",
            context: "March 2025 · top artists",
            stat: InsightStat(value: "46%", label: "share from one artist", caption: "up from 33% prior"),
            metrics: [
                InsightMetric(label: "Top share", value: "46%", caption: "from 33% prior", deltaText: "+13 pts", direction: "up"),
                InsightMetric(label: "Top 3 share", value: "71%", caption: "from 62% prior", deltaText: "+9 pts", direction: "up"),
            ],
            visual: InsightVisual(
                type: "share",
                caption: "Share of listening time",
                legend: nil,
                bars: nil,
                segments: [
                    InsightVisualSegment(label: "Synthetic Nova", valueText: "46%", fraction: 0.46, detail: "Top artist", emphasis: true, tone: nil),
                    InsightVisualSegment(label: "Synthetic Orbit", valueText: "24%", fraction: 0.24, detail: "Second artist", emphasis: false, tone: nil),
                    InsightVisualSegment(label: "Everyone else", valueText: "30%", fraction: 0.30, detail: "Remaining acts", emphasis: false, tone: nil),
                ],
                days: nil,
                rows: nil
            ),
            drivers: ["The leading synthetic artist gained 13 points of listening share."],
            artists: nil
        )
        return insight(
            id: "dominance_share:2024-03",
            kind: "dominance_share",
            period: "2024-03",
            score: 66,
            title: "One synthetic artist took 46% of listening",
            detail: "Synthetic detail for artist concentration.",
            evidence: "topShare=46; top3Share=71",
            presentation: presentation
        )
    }

    private static func noArtistDataInsight() -> ListeningInsight {
        let comp = comparison(
            currentLabel: "March 2025", currentValue: 112, currentText: "112h",
            priorLabel: "February 2025", priorValue: 100, priorText: "100h"
        )
        let presentation = presentation(
            kicker: "Monthly summary",
            statement: "Listening rose 12% in March",
            context: "March 2025 vs February 2025 · 21 active days",
            delta: InsightDelta(text: "+12%", direction: "up", caption: "vs February"),
            comparison: comp,
            metrics: [
                InsightMetric(label: "Listening time", value: "112h", caption: "vs 100h prior", deltaText: "+12%", direction: "up"),
                InsightMetric(label: "Active days", value: "21", caption: "vs 20 prior", deltaText: "+1", direction: "up"),
            ],
            visual: InsightVisual(type: "comparison", caption: nil, legend: nil, bars: nil, segments: nil, days: nil, rows: nil),
            drivers: ["No artist-level comparison was available for this synthetic window."],
            artists: nil
        )
        return insight(
            id: "no_artists:2024-03",
            kind: "year_over_year",
            period: "2024-03",
            score: 61,
            title: "Listening rose 12% in March",
            detail: "Synthetic detail without artist comparison data.",
            evidence: "currentMs=112; priorMs=100",
            presentation: presentation
        )
    }

    private static func legacyInsight() -> ListeningInsight {
        ListeningInsight(
            id: "legacy:2024-03",
            kind: "streak",
            period: "2024-03",
            title: "A steady March",
            detail: "Listening stayed consistent across the month.",
            evidence: "streakDays=7; activeDays=20",
            score: 42,
            comparison: "+8.2 points vs February",
            presentation: nil
        )
    }

    // MARK: - Payload -> GPU geometry truthfulness

    func testComparisonModelAndRectsMatchPayloadValues() throws {
        let comp = Self.comparison()
        let model = try XCTUnwrap(InsightComparisonModel(comparison: comp))
        let expectedCurrent = 97.0 / 117.0
        XCTAssertEqual(model.currentFraction, expectedCurrent, accuracy: 1e-9)
        XCTAssertEqual(model.priorFraction, 1.0, accuracy: 1e-9)
        XCTAssertEqual(model.direction, "down")
        XCTAssertEqual(model.currentValue, 97, accuracy: 0.0001)
        XCTAssertEqual(model.priorValue, 117, accuracy: 0.0001)

        let width: CGFloat = 300
        let geometry = InsightComparisonGeometry.barGeometry(model: model, pose: model.fractions, width: width)
        XCTAssertEqual(geometry.currentBarWidth, expectedCurrent * 300, accuracy: 0.001)
        XCTAssertEqual(geometry.priorBarWidth, 300, accuracy: 0.001)
        XCTAssertEqual(geometry.currentEndX, expectedCurrent * 300, accuracy: 0.001)
        XCTAssertEqual(geometry.bridgeMinX, expectedCurrent * 300, accuracy: 0.001)
        XCTAssertEqual(geometry.bridgeMaxX, 300, accuracy: 0.001)
        XCTAssertEqual(geometry.deltaFraction, expectedCurrent - 1, accuracy: 1e-9)

        let rects = InsightComparisonGeometry.makeRectInstances(model: model, pose: model.fractions, width: width)
        let currentFill = try XCTUnwrap(findRect(
            rects,
            y: Float(InsightComparisonMetrics.currentBarY),
            height: Float(InsightComparisonMetrics.currentBarHeight),
            color: InsightMetalPalette.iris
        ))
        XCTAssertEqual(Double(currentFill.rect.z), expectedCurrent * 300, accuracy: 0.05)
        XCTAssertEqual(Double(currentFill.params.z), Double(InsightComparisonMetrics.currentCornerRadius), accuracy: 0.001)
        let priorFill = try XCTUnwrap(findRect(
            rects,
            y: Float(InsightComparisonMetrics.priorBarY),
            height: Float(InsightComparisonMetrics.priorBarHeight),
            color: InsightMetalPalette.mutedPrior
        ))
        XCTAssertEqual(Double(priorFill.rect.z), 300, accuracy: 0.05)
        // Track spans the full payload width; encoded fills never exceed it.
        let tracks = rects.filter { abs($0.rect.x) < 0.01 && abs($0.rect.z - 300) < 0.01 && abs($0.params.z - 6) < 0.01 }
        XCTAssertFalse(tracks.isEmpty, "\(rects)")
        XCTAssertTrue(rects.allSatisfy { $0.rect.x >= -0.01 && $0.rect.x + $0.rect.z <= 300.01 })

        // Directional delta bridge uses the negative cue for a decline.
        let bridge = try XCTUnwrap(findBridge(rects))
        XCTAssertEqual(bridge.color.x, InsightMetalPalette.negative.x, accuracy: 0.001)
        XCTAssertEqual(bridge.color.y, InsightMetalPalette.negative.y, accuracy: 0.001)
        XCTAssertEqual(bridge.color.z, InsightMetalPalette.negative.z, accuracy: 0.001)
        XCTAssertEqual(Double(bridge.rect.x), expectedCurrent * 300, accuracy: 0.05)
        XCTAssertEqual(Double(bridge.rect.z), (1 - expectedCurrent) * 300, accuracy: 0.05)

        // Direction flips for growth and stays flat for equal values.
        let growth = try XCTUnwrap(InsightComparisonModel(comparison: Self.comparison(currentValue: 130, priorValue: 100)))
        XCTAssertEqual(growth.direction, "up")
        XCTAssertEqual(growth.currentFraction, 1.0, accuracy: 0.0001)
        XCTAssertEqual(growth.priorFraction, 100.0 / 130.0, accuracy: 0.0001)
        let flat = try XCTUnwrap(InsightComparisonModel(comparison: Self.comparison(currentValue: 50, priorValue: 50)))
        XCTAssertEqual(flat.direction, "flat")
        XCTAssertEqual(flat.deltaFraction, 0, accuracy: 1e-9)
        let zero = try XCTUnwrap(InsightComparisonModel(comparison: Self.comparison(currentValue: 0, priorValue: 0)))
        XCTAssertEqual(zero.currentFraction, 0)
        XCTAssertEqual(zero.priorFraction, 0)
        XCTAssertEqual(zero.direction, "flat")
    }

    func testComparisonModelRejectsMissingOrNonFiniteValues() {
        XCTAssertNil(InsightComparisonModel(comparison: Self.comparison(currentValue: nil)))
        XCTAssertNil(InsightComparisonModel(comparison: Self.comparison(priorValue: nil)))
        XCTAssertNil(InsightComparisonModel(comparison: Self.comparison(currentValue: .nan)))
        XCTAssertNil(InsightComparisonModel(comparison: Self.comparison(priorValue: .infinity)))
    }

    // MARK: - Spring physics, morph and Reduce Motion

    @MainActor
    func testSpringMorphClampsToTruthfulIntervalAndSettlesExactly() throws {
        let old = InsightComparisonPose(current: 0.25, prior: 0.8)
        let new = InsightComparisonPose(current: 0.9, prior: 0.4)
        let transition = InsightComparisonTransition(from: old, to: new, startTime: 10)
        XCTAssertGreaterThan(transition.duration, 0.05)
        XCTAssertFalse(transition.isFinished(at: 10))
        XCTAssertEqual(transition.pose(at: 10), old)
        XCTAssertEqual(transition.pose(at: 10 + transition.duration + 0.001), new)
        XCTAssertTrue(transition.isFinished(at: 10 + transition.duration + 0.001))

        for step in 0...40 {
            let t = 10 + transition.duration * Double(step) / 40
            let pose = transition.pose(at: t)
            XCTAssertGreaterThanOrEqual(pose.current, 0.25 - 1e-9)
            XCTAssertLessThanOrEqual(pose.current, 0.9 + 1e-9)
            XCTAssertGreaterThanOrEqual(pose.prior, 0.4 - 1e-9)
            XCTAssertLessThanOrEqual(pose.prior, 0.8 + 1e-9)
        }
        let mid = transition.pose(at: 10 + transition.duration * 0.35)
        XCTAssertNotEqual(mid.current, old.current)
        XCTAssertNotEqual(mid.current, new.current)

        let spring = InsightSpring(from: 0, to: 1, startTime: 0)
        XCTAssertEqual(spring.value(at: 0), 0)
        XCTAssertEqual(spring.value(at: 0.05), spring.value(at: 0.05))
        XCTAssertEqual(spring.value(at: spring.duration + 0.01), 1)
        // Raw physics is underdamped (peculiar overshoot), display stays truthful.
        let rawMax = stride(from: 0.0, through: spring.duration, by: 0.005).map { spring.rawValue(at: $0) }.max() ?? 0
        XCTAssertGreaterThan(rawMax, 1.0)
        let displayMax = stride(from: 0.0, through: spring.duration, by: 0.005).map { spring.value(at: $0) }.max() ?? 0
        XCTAssertLessThanOrEqual(displayMax, 1.0 + 1e-9)
    }

    @MainActor
    func testComparisonViewMorphsDrivesLinkAndInvalidatesAtSettle() throws {
        let coordinator = InsightMetalCoordinator.shared
        let originalReduceMotion = InsightMetalRuntime.reduceMotionOverride
        InsightMetalRuntime.reduceMotionOverride = false
        defer { InsightMetalRuntime.reduceMotionOverride = originalReduceMotion }

        let first = Self.comparison(currentValue: 90, currentText: "90h", priorValue: 120, priorText: "120h")
        let initialModel = try XCTUnwrap(InsightComparisonModel(comparison: first))
        let view = InsightMetalComparisonView(comparison: first, model: initialModel)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 84),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 84))
        window.contentView = host
        view.frame = NSRect(x: 0, y: 0, width: 360, height: 84)
        view.translatesAutoresizingMaskIntoConstraints = true
        host.addSubview(view)
        window.setContentSize(NSSize(width: 360, height: 84))
        view.layoutSubtreeIfNeeded()
        defer { window.close() }

        XCTAssertEqual(view.currentValueText, "90h")
        XCTAssertEqual(view.priorValueText, "120h")
        XCTAssertEqual(view.displayedFractions.current, 0.75, accuracy: 1e-9)
        XCTAssertEqual(view.displayedFractions.prior, 1.0, accuracy: 1e-9)
        XCTAssertFalse(coordinator.isDisplayLinkActive)
        XCTAssertEqual(coordinator.activeDriverCount, 0)

        let second = Self.comparison(currentValue: 60, currentText: "60h", priorValue: 120, priorText: "120h")
        let secondModel = try XCTUnwrap(InsightComparisonModel(comparison: second))
        let beforeStarts = view.canvas.transitionStartCount
        view.update(comparison: second, model: secondModel, morphFrom: initialModel.fractions, animated: true)
        XCTAssertEqual(view.currentValueText, "60h")
        XCTAssertNotNil(view.transition)
        XCTAssertEqual(view.transition?.from.current ?? -1, 0.75, accuracy: 1e-9)
        XCTAssertEqual(view.transition?.to.current ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(view.canvas.transitionStartCount, beforeStarts + 1)
        XCTAssertTrue(coordinator.isDisplayLinkActive)
        XCTAssertEqual(coordinator.activeDriverCount, 1)

        let transition = try XCTUnwrap(view.transition)
        let midTime = transition.startTime + transition.duration * 0.28
        coordinator.tick(now: midTime)
        let midFraction = view.displayedFractions.current
        XCTAssertGreaterThan(midFraction, 0.5 - 1e-9)
        XCTAssertLessThan(midFraction, 0.75 + 1e-9)
        let geometry = view.barGeometry
        XCTAssertEqual(geometry.currentBarWidth, midFraction * 360, accuracy: 1.5)
        // A transient frame remains truthful: the drawn width matches the encoded fraction.
        let scaled = view.canvas.geometry()
        XCTAssertEqual(scaled.currentBarWidth, midFraction * Double(view.canvas.bounds.width), accuracy: 0.001)

        coordinator.tick(now: transition.startTime + transition.duration + 0.01)
        XCTAssertNil(view.transition)
        XCTAssertEqual(view.displayedFractions.current, 0.5, accuracy: 1e-9)
        XCTAssertFalse(coordinator.isDisplayLinkActive)
        XCTAssertEqual(coordinator.activeDriverCount, 0)
        let settled = view.barGeometry
        XCTAssertEqual(settled.currentBarWidth, 180, accuracy: 0.05)

        // If the view animates again while already composed, draw seam is stable.
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.hasAmbiguousLayout)
    }

    @MainActor
    func testReduceMotionSnapsWithoutDisplayLink() throws {
        let coordinator = InsightMetalCoordinator.shared
        let originalReduceMotion = InsightMetalRuntime.reduceMotionOverride
        InsightMetalRuntime.reduceMotionOverride = true
        defer { InsightMetalRuntime.reduceMotionOverride = originalReduceMotion }

        let first = Self.comparison(currentValue: 90, currentText: "90h", priorValue: 120, priorText: "120h")
        let second = Self.comparison(currentValue: 120, priorValue: 120)
        let initial = try XCTUnwrap(InsightComparisonModel(comparison: first))
        let target = try XCTUnwrap(InsightComparisonModel(comparison: second))
        let view = InsightMetalComparisonView(comparison: first, model: initial)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 84),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 84))
        window.contentView = host
        view.frame = host.bounds
        view.translatesAutoresizingMaskIntoConstraints = true
        host.addSubview(view)
        window.setContentSize(host.bounds.size)
        view.layoutSubtreeIfNeeded()
        defer { window.close() }

        let starts = view.canvas.transitionStartCount
        view.update(comparison: second, model: target, morphFrom: initial.fractions, animated: true)
        XCTAssertNil(view.transition)
        XCTAssertNil(view.pendingMorph)
        XCTAssertEqual(view.canvas.transitionStartCount, starts)
        XCTAssertEqual(view.displayedFractions.current, 1.0, accuracy: 1e-9)
        XCTAssertEqual(view.barGeometry.currentBarWidth, 320, accuracy: 0.05)
        XCTAssertFalse(coordinator.isDisplayLinkActive)
    }

    @MainActor
    func testHiddenCanvasPausesSpringAndResumesWhenVisible() throws {
        let coordinator = InsightMetalCoordinator.shared
        let originalReduceMotion = InsightMetalRuntime.reduceMotionOverride
        InsightMetalRuntime.reduceMotionOverride = false
        defer { InsightMetalRuntime.reduceMotionOverride = originalReduceMotion }

        let model = try XCTUnwrap(InsightComparisonModel(comparison: Self.comparison(currentValue: 80, priorValue: 100)))
        let canvas = InsightComparisonCanvasView(model: model)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 84),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 84))
        window.contentView = host
        canvas.frame = host.bounds
        canvas.translatesAutoresizingMaskIntoConstraints = true
        host.addSubview(canvas)
        window.setContentSize(host.bounds.size)
        canvas.layoutSubtreeIfNeeded()
        defer { window.close() }

        canvas.startTransition(from: InsightComparisonPose(current: 0.2, prior: 1), to: InsightComparisonPose(current: 0.8, prior: 1))
        XCTAssertTrue(canvas.isAnimating)
        XCTAssertEqual(coordinator.activeDriverCount, 1)
        XCTAssertTrue(coordinator.isDisplayLinkActive)
        let firstTransition = try XCTUnwrap(canvas.transition)
        coordinator.tick(now: firstTransition.startTime + 0.04)
        let frozen = canvas.displayedPose

        canvas.isHidden = true
        XCTAssertTrue(canvas.isAnimating)
        XCTAssertEqual(coordinator.activeDriverCount, 0)
        XCTAssertFalse(coordinator.isDisplayLinkActive)
        XCTAssertEqual(canvas.displayedPose, frozen)

        canvas.isHidden = false
        XCTAssertTrue(canvas.isAnimating)
        XCTAssertEqual(coordinator.activeDriverCount, 1)
        let resumed = try XCTUnwrap(canvas.transition)
        XCTAssertGreaterThan(resumed.startTime, firstTransition.startTime)
        coordinator.tick(now: resumed.startTime + resumed.duration + 0.01)
        XCTAssertFalse(canvas.isAnimating)
        XCTAssertEqual(canvas.displayedPose.current, 0.8, accuracy: 1e-9)
        XCTAssertFalse(coordinator.isDisplayLinkActive)
    }

    // MARK: - Artist flow mapping

    func testArtistFlowMapsAllStatusesRanksAndShares() throws {
        let movers = [
            Self.mover("Synthetic Up", status: "up", priorRank: 2, currentRank: 1,
                       priorShare: 0.20, currentShare: 0.40, rankText: "#2 → #1", shareText: "20% → 40%"),
            Self.mover("Synthetic Down", status: "down", priorRank: 1, currentRank: 3,
                       priorShare: 0.40, currentShare: 0.20, rankText: "#1 → #3", shareText: "40% → 20%"),
            Self.mover("Synthetic New", status: "new", priorRank: nil, currentRank: 4,
                       priorShare: nil, currentShare: 0.10, rankText: "New", shareText: "— → 10%"),
            Self.mover("Synthetic Dropped", status: "dropped", priorRank: 5, currentRank: nil,
                       priorShare: 0.05, currentShare: nil, rankText: "Left top 10", shareText: "5% → —"),
            Self.mover("Synthetic Top", status: "top", priorRank: 3, currentRank: 2,
                       priorShare: 0.25, currentShare: 0.30, rankText: "#3 → #2", shareText: "25% → 30%"),
            Self.mover("Synthetic Steady", status: "steady", priorRank: 4, currentRank: 5,
                       priorShare: 0.10, currentShare: 0.10, rankText: "#4 → #5", shareText: "10% → 10%"),
        ]
        let model = try XCTUnwrap(InsightArtistFlowModel(movers: movers))
        XCTAssertEqual(model.maxShare, 0.40, accuracy: 1e-9)

        // Left slots: sorted prior ranks [1...5] then one shared New entry slot.
        XCTAssertEqual(model.priorSlots.map(\.role), [.priorRank, .priorRank, .priorRank, .priorRank, .priorRank, .entry])
        XCTAssertEqual(model.priorSlots.compactMap(\.rank), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.priorSlots.last?.label, "New")
        // Right slots: sorted current ranks [1...5] then one exit slot per dropped mover.
        XCTAssertEqual(model.currentSlots.map(\.role), [.currentRank, .currentRank, .currentRank, .currentRank, .currentRank, .exit])
        XCTAssertEqual(model.currentSlots.compactMap(\.rank), [1, 2, 3, 4, 5])
        XCTAssertEqual(model.currentSlots.last?.moverIndex, 3)

        let byName = Dictionary(uniqueKeysWithValues: model.ribbons.map { ($0.name, $0) })
        XCTAssertEqual(byName["Synthetic Up"]?.priorSlot, 1)
        XCTAssertEqual(byName["Synthetic Up"]?.currentSlot, 0)
        XCTAssertEqual(byName["Synthetic Down"]?.priorSlot, 0)
        XCTAssertEqual(byName["Synthetic Down"]?.currentSlot, 2)
        XCTAssertEqual(byName["Synthetic New"]?.priorSlot, 5)
        XCTAssertEqual(byName["Synthetic New"]?.currentSlot, 3)
        XCTAssertEqual(byName["Synthetic Top"]?.priorSlot, 2)
        XCTAssertEqual(byName["Synthetic Top"]?.currentSlot, 1)
        XCTAssertEqual(byName["Synthetic Steady"]?.priorSlot, 3)
        XCTAssertEqual(byName["Synthetic Steady"]?.currentSlot, 4)
        XCTAssertEqual(byName["Synthetic Dropped"]?.priorSlot, 4)
        XCTAssertEqual(byName["Synthetic Dropped"]?.currentSlot, 5)

        let layout = InsightArtistFlowGeometry.layout(model: model, size: CGSize(width: 520, height: 200))
        XCTAssertEqual(layout.leftYs.count, 6)
        XCTAssertEqual(layout.rightYs.count, 6)
        XCTAssertEqual(layout.leftX, 58, accuracy: 0.001)
        XCTAssertGreaterThan(layout.rightX, layout.leftX + 30)
        XCTAssertTrue(layout.leftYs == layout.leftYs.sorted())
        XCTAssertTrue(layout.rightYs == layout.rightYs.sorted())

        // Share thickness: linear from share/maxShare * 20pt, minimum 2pt for tiny shares.
        XCTAssertEqual(InsightArtistFlowGeometry.ribbonWidth(share: 0.40, maxShare: 0.40), 20, accuracy: 0.001)
        XCTAssertEqual(InsightArtistFlowGeometry.ribbonWidth(share: 0.20, maxShare: 0.40), 10, accuracy: 0.001)
        XCTAssertEqual(InsightArtistFlowGeometry.ribbonWidth(share: 0.0001, maxShare: 0.40), 2, accuracy: 0.001)
        XCTAssertEqual(InsightArtistFlowGeometry.ribbonWidth(share: nil, maxShare: 0.40), 1.2, accuracy: 0.001)
        XCTAssertEqual(InsightArtistFlowGeometry.ribbonWidth(share: 0, maxShare: 0.40), 0, accuracy: 0.001)
        // Widths are stored per ribbon (mover order): Up 20%→40%, Down 40%→20%, New —→10%, Dropped 5%→—.
        XCTAssertEqual(layout.leftWidths[0], 10, accuracy: 0.001)
        XCTAssertEqual(layout.leftWidths[1], 20, accuracy: 0.001)
        XCTAssertEqual(layout.leftWidths[2], 1.2, accuracy: 0.001)
        XCTAssertEqual(layout.rightWidths[0], 20, accuracy: 0.001)
        XCTAssertEqual(layout.rightWidths[1], 10, accuracy: 0.001)
        XCTAssertEqual(layout.rightWidths[2], 5, accuracy: 0.001)
        XCTAssertEqual(layout.rightWidths[3], 1.2, accuracy: 0.001)

        let ribbons = InsightArtistFlowGeometry.ribbonInstances(model: model, layout: layout, highlightedIndex: nil)
        XCTAssertEqual(ribbons.count, movers.count)
        let up = ribbons[0]
        XCTAssertEqual(Double(up.p0.z), 5, accuracy: 0.01)   // half of 10pt prior
        XCTAssertEqual(Double(up.p0.w), 10, accuracy: 0.01)  // half of 20pt current
        XCTAssertEqual(up.colorB, InsightMetalPalette.irisBright)
        let down = ribbons[1]
        XCTAssertEqual(down.colorB, InsightMetalPalette.negative)
        let new = ribbons[2]
        XCTAssertEqual(Double(new.p0.z), 0.6, accuracy: 0.01)
        XCTAssertEqual(new.colorB, InsightMetalPalette.apricot)
        let dropped = ribbons[3]
        XCTAssertEqual(Double(dropped.p0.z), 1.25, accuracy: 0.01)
        XCTAssertEqual(dropped.colorB, SIMD4<Float>(0.70, 0.36, 0.40, 1.0))
        let top = ribbons[4]
        XCTAssertEqual(top.colorB, InsightMetalPalette.iris)
        let steady = ribbons[5]
        XCTAssertEqual(steady.colorB, InsightMetalPalette.iris)

        // Hover/highlight draws the selected ribbon last, opaque, and dims the rest.
        let highlighted = InsightArtistFlowGeometry.ribbonInstances(model: model, layout: layout, highlightedIndex: 2)
        XCTAssertEqual(highlighted.last?.p1.x, ribbons[2].p1.x)
        XCTAssertEqual(highlighted.last?.params.x ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(highlighted.last?.params.y ?? 0, 1.0, accuracy: 0.001)
        for (index, instance) in highlighted.enumerated() where index != highlighted.count - 1 {
            XCTAssertEqual(instance.params.x, 0.20, accuracy: 0.001)
        }

        // Hit testing follows the cubic ribbon and padded nodes.
        let mid = InsightArtistFlowGeometry.bezierPoint(
            x0: CGFloat(layout.leftX), y0: CGFloat(layout.leftYs[1]),
            x1: CGFloat(layout.rightX), y1: CGFloat(layout.rightYs[0]), t: 0.5
        )
        let hit = InsightArtistFlowGeometry.hitTest(
            model: model, size: CGSize(width: 520, height: 200), point: mid
        )
        XCTAssertNotNil(hit)
        let nodeHit = InsightArtistFlowGeometry.hitTest(
            model: model, size: CGSize(width: 520, height: 200),
            point: CGPoint(x: CGFloat(layout.leftX), y: CGFloat(layout.leftYs[5]))
        )
        XCTAssertEqual(nodeHit, 2)

        let rects = InsightArtistFlowGeometry.rectInstances(model: model, layout: layout, highlightedIndex: 2)
        // Rail ticks + 6 movers * (2 backing + 2 node) + 2 halo circles for highlight.
        XCTAssertEqual(rects.count, 12 + 6 * 4 + 2)
        XCTAssertGreaterThan(InsightArtistFlowGeometry.preferredHeight(for: model), 150)
    }

    // MARK: - Hover, keyboard focus, tooltip, accessibility

    @MainActor
    func testFlowViewHoverFocusTooltipAndAccessibility() throws {
        let movers = Self.yearOverYearMovers()
        let model = try XCTUnwrap(InsightArtistFlowModel(movers: movers))
        let flow = InsightArtistFlowView(model: model, movers: movers)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 190),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 190))
        window.contentView = host
        flow.frame = host.bounds
        flow.translatesAutoresizingMaskIntoConstraints = true
        host.addSubview(flow)
        window.setContentSize(host.bounds.size)
        flow.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        defer { window.close() }

        XCTAssertGreaterThan(flow.bounds.height, 100)
        XCTAssertNil(flow.highlightedIndex)
        XCTAssertEqual(flow.canvas.highlightedIndex, nil)
        XCTAssertFalse(flow.isTooltipVisible)
        let rightLabels = InsightTestSupport.allViews(flow).compactMap { $0 as? InsightFlowMoverLabelView }
        XCTAssertEqual(rightLabels.count, movers.count)
        for label in rightLabels {
            XCTAssertGreaterThanOrEqual(label.frame.minX, 0)
            XCTAssertLessThanOrEqual(label.frame.maxX, flow.bounds.width + 0.5)
            XCTAssertFalse(label.isHidden)
            let spoken = try XCTUnwrap(label.accessibilityLabel())
            XCTAssertTrue(spoken.contains(moverName(for: label.mover)))
        }
        let ax = InsightTestSupport.allViews(flow)
            .compactMap { $0.accessibilityLabel() }
            .joined(separator: " | ")
        XCTAssertTrue(ax.contains("Synthetic Beta"))
        XCTAssertTrue(ax.contains("new to the top list"))
        XCTAssertTrue(ax.contains("Synthetic Foxtrot"))
        XCTAssertTrue(ax.contains("left the top list"))

        flow.setHoveredIndex(0)
        XCTAssertEqual(flow.highlightedIndex, 0)
        XCTAssertEqual(flow.canvas.highlightedIndex, 0)
        XCTAssertTrue(flow.isTooltipVisible)
        XCTAssertTrue(flow.tooltipText.contains("Synthetic Beta"))
        XCTAssertTrue(flow.tooltipFrame.minX >= -0.5 && flow.tooltipFrame.maxX <= flow.bounds.width + 0.5)
        XCTAssertTrue(flow.tooltipFrame.minY >= -0.5 && flow.tooltipFrame.maxY <= flow.bounds.height + 0.5)
        let hoveredScene = flow.canvas.makeScene(time: 0)
        XCTAssertEqual(hoveredScene.ribbons.count, movers.count)
        XCTAssertEqual(hoveredScene.ribbons.last?.params.y ?? 0, 1.0, accuracy: 0.001)

        flow.setHoveredIndex(nil)
        XCTAssertNil(flow.highlightedIndex)
        XCTAssertFalse(flow.isTooltipVisible)

        // Keyboard focus + arrows cycle movers and update the native tooltip.
        window.makeFirstResponder(flow.canvas)
        XCTAssertTrue(flow.isKeyboardFocused)
        XCTAssertFalse(flow.canvas.isHidden)
        let rightKey = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124
        ))
        flow.canvas.keyDown(with: rightKey)
        XCTAssertEqual(flow.keyboardIndex, 0)
        XCTAssertEqual(flow.highlightedIndex, 0)
        flow.canvas.keyDown(with: rightKey)
        XCTAssertEqual(flow.keyboardIndex, 1)
        XCTAssertEqual(flow.highlightedIndex, 1)
        XCTAssertTrue(flow.tooltipText.contains("Synthetic Alpha"))
        let escape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
        flow.canvas.keyDown(with: escape)
        XCTAssertNil(flow.keyboardIndex)
        XCTAssertNil(flow.highlightedIndex)
        XCTAssertFalse(flow.isTooltipVisible)

        // Hit testing at a ribbon midpoint resolves to that mover.
        let layout = InsightArtistFlowGeometry.layout(model: model, size: flow.bounds.size)
        // Synthetic Beta is ribbon 0: left slot 1 (#2) → right slot 0 (#1).
        let mid = InsightArtistFlowGeometry.bezierPoint(
            x0: CGFloat(layout.leftX), y0: CGFloat(layout.leftYs[1]),
            x1: CGFloat(layout.rightX), y1: CGFloat(layout.rightYs[0]), t: 0.5
        )
        XCTAssertEqual(flow.hitTestRibbon(at: mid), 0)
    }

    private func moverName(for mover: InsightArtistMover) -> String {
        mover.name ?? ""
    }

    private func findRect(
        _ rects: [RectInstance],
        y: Float,
        height: Float,
        color: SIMD4<Float>? = nil
    ) -> RectInstance? {
        for rect in rects {
            guard abs(rect.rect.y - y) < 0.01, abs(rect.rect.w - height) < 0.01 else { continue }
            if let color, rect.color != color { continue }
            return rect
        }
        return nil
    }

    private func findBridge(_ rects: [RectInstance]) -> RectInstance? {
        let height = Float(InsightComparisonMetrics.bridgeHeight)
        let y = Float(InsightComparisonMetrics.bridgeCenterY) - height / 2
        for rect in rects {
            guard abs(rect.rect.w - height) < 0.01,
                  abs(rect.rect.y - y) < 0.01,
                  rect.rect.z > 10 else { continue }
            return rect
        }
        return nil
    }

    // MARK: - Period and filter transitions

    @MainActor
    func testPeriodAndFilterTransitionsMorphFromDisplayedPose() throws {
        let originalReduceMotion = InsightMetalRuntime.reduceMotionOverride
        let originalAvailability = InsightMetalRuntime.availabilityOverride
        InsightMetalRuntime.reduceMotionOverride = false
        InsightMetalRuntime.availabilityOverride = nil
        defer {
            InsightMetalRuntime.reduceMotionOverride = originalReduceMotion
            InsightMetalRuntime.availabilityOverride = originalAvailability
        }
        XCTAssertTrue(InsightMetalRuntime.isAvailable, "Metal should be available for transition test")
        guard InsightMetalRuntime.isAvailable else { return }

        let insights = [
            Self.comparisonInsight(period: "2024-03", current: 90, prior: 120),
            Self.dayStripInsight(period: "2024-03"),
            Self.comparisonInsight(period: "2024-02", current: 60, prior: 100),
        ]
        let view = InsightsView(archive: InsightTestSupport.archive(), insights: insights, sourcePath: nil)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 900),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(NSSize(width: 900, height: 900))
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        window.appearance = NSAppearance(named: .darkAqua)
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        defer { window.close() }

        XCTAssertEqual(view.selectedPeriodKey, "2024-03")
        XCTAssertEqual(view.cards.count, 2)
        let initialCard = try XCTUnwrap(view.cards.first { $0.insight.kind == "year_over_year" })
        let initialMetal = try XCTUnwrap(initialCard.metalComparisonView)
        XCTAssertEqual(initialMetal.displayedFractions.current, 0.75, accuracy: 1e-9)
        XCTAssertEqual(initialMetal.displayedFractions.prior, 1.0, accuracy: 1e-9)
        XCTAssertNotNil(initialCard.visibleComparisonFractions)
        let idleDraws = initialMetal.canvas.drawCount

        // Period switch: 90/120 -> 60/100, morph starts from the displayed 0.75.
        view.selectPeriod(key: "2024-02")
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        if let metal = view.cards.first?.metalComparisonView {
            metal.needsLayout = true
            metal.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(view.selectedPeriodKey, "2024-02")
        XCTAssertEqual(view.cards.count, 1)
        let periodCard = try XCTUnwrap(view.cards.first)
        let periodMetal = try XCTUnwrap(periodCard.metalComparisonView)
        let periodTransition = try XCTUnwrap(periodMetal.transition, "Expected spring morph on period switch")
        XCTAssertEqual(periodTransition.from.current, 0.75, accuracy: 1e-6)
        XCTAssertEqual(periodTransition.to.current, 0.6, accuracy: 1e-6)
        XCTAssertEqual(periodTransition.from.prior, 1.0, accuracy: 1e-6)
        XCTAssertEqual(periodTransition.to.prior, 1.0, accuracy: 1e-6)
        let coordinator = InsightMetalCoordinator.shared
        XCTAssertTrue(coordinator.isDisplayLinkActive)

        coordinator.tick(now: periodTransition.startTime + periodTransition.duration * 0.4)
        let midPose = periodMetal.displayedFractions
        XCTAssertGreaterThan(midPose.current, 0.6 - 1e-9)
        XCTAssertLessThan(midPose.current, 0.75 + 1e-9)

        // Filter switch while mid-spring rebuilds cards but preserves the visible pose.
        view.setKindFilter("year_over_year")
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.cards.count, 1)
        let filteredCard = try XCTUnwrap(view.cards.first)
        let filteredMetal = try XCTUnwrap(filteredCard.metalComparisonView)
        filteredMetal.needsLayout = true
        filteredMetal.layoutSubtreeIfNeeded()
        let filterTransition = try XCTUnwrap(filteredMetal.transition, "Expected spring morph across filter rebuild")
        XCTAssertEqual(filterTransition.from.current, midPose.current, accuracy: 1e-6)
        XCTAssertEqual(filterTransition.to.current, 0.6, accuracy: 1e-6)
        filteredMetal.advanceAnimation(to: filterTransition.startTime + filterTransition.duration + 0.01)
        XCTAssertNil(filteredMetal.transition)
        XCTAssertEqual(filteredMetal.displayedFractions.current, 0.6, accuracy: 1e-9)
        XCTAssertFalse(coordinator.isDisplayLinkActive)

        // Clearing the filter keeps the single 2024-02 insight and leaves the settled hero truthful.
        view.setKindFilter(nil)
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.cards.count, 1)
        let restored = try XCTUnwrap(view.cards.first { $0.insight.kind == "year_over_year" })
        XCTAssertEqual(restored.metalComparisonView?.displayedFractions.current ?? -1, 0.6, accuracy: 1e-6)

        // Returning to 2024-03 restores both cards and springs from the displayed 0.6 hero.
        view.selectPeriod(key: "2024-03")
        view.layoutSubtreeIfNeeded()
        view.document.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.cards.count, 2)
        let returned = try XCTUnwrap(view.cards.first { $0.insight.kind == "year_over_year" })
        let returnedMetal = try XCTUnwrap(returned.metalComparisonView)
        returnedMetal.needsLayout = true
        returnedMetal.layoutSubtreeIfNeeded()
        let returnTransition = try XCTUnwrap(returnedMetal.transition)
        XCTAssertEqual(returnTransition.from.current, 0.6, accuracy: 1e-6)
        XCTAssertEqual(returnTransition.to.current, 0.75, accuracy: 1e-6)
        returnedMetal.advanceAnimation(to: returnTransition.startTime + returnTransition.duration + 0.01)
        XCTAssertNil(returnedMetal.transition)
        XCTAssertEqual(returnedMetal.displayedFractions.current, 0.75, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(initialMetal.canvas.drawCount, idleDraws)
    }

    // MARK: - Idle cost, fallbacks, accessibility

    @MainActor
    func testNoIdleDisplayLinkOrRedrawLoopAtRest() throws {
        let coordinator = InsightMetalCoordinator.shared
        let originalReduceMotion = InsightMetalRuntime.reduceMotionOverride
        InsightMetalRuntime.reduceMotionOverride = false
        defer { InsightMetalRuntime.reduceMotionOverride = originalReduceMotion }

        let card = InsightCardView(insight: Self.yearOverYearInsight(), rank: 1)
        let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 900, height: 700))
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }
        card.layoutSubtreeIfNeeded()

        let comparisonMetal = try XCTUnwrap(card.metalComparisonView)
        let artistView = try XCTUnwrap(card.artistsView as? InsightArtistComparisonView)
        let flow = try XCTUnwrap(artistView.flowView)
        XCTAssertFalse(comparisonMetal.isAnimating)
        XCTAssertFalse(comparisonMetal.canvas.needsAnimationFrame)
        XCTAssertFalse(flow.canvas.needsAnimationFrame)
        XCTAssertEqual(coordinator.activeDriverCount, 0)
        XCTAssertFalse(coordinator.isDisplayLinkActive)
        let linkCountBefore = coordinator.createdDisplayLinkCount

        comparisonMetal.canvas.redrawNow()
        flow.canvas.redrawNow()
        let comparisonDraws = comparisonMetal.canvas.drawCount
        let flowDraws = flow.canvas.drawCount
        XCTAssertGreaterThanOrEqual(comparisonDraws, 1)
        XCTAssertGreaterThanOrEqual(flowDraws, 1, "flow bounds: \(flow.bounds), canvas: \(flow.canvas.bounds), hidden: \(flow.canvas.isHiddenOrHasHiddenAncestor), window: \(flow.canvas.window != nil), draws: \(flow.canvas.drawCount), status: \(flow.canvas.lastDrawStatus), metalView: \(String(describing: flow.canvas.metalView)), mtkBounds: \(String(describing: flow.canvas.metalView?.bounds)), drawable: \(String(describing: flow.canvas.metalView?.drawableSize))")

        // Flush any initial layout-scheduled frame, then establish the idle baseline.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
        comparisonMetal.canvas.redrawNow()
        flow.canvas.redrawNow()
        let idleComparisonDraws = comparisonMetal.canvas.drawCount
        let idleFlowDraws = flow.canvas.drawCount

        // Run the main loop briefly: with no springs and no timers, nothing redraws or links.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
        XCTAssertEqual(coordinator.createdDisplayLinkCount, linkCountBefore)
        XCTAssertFalse(coordinator.isDisplayLinkActive)
        XCTAssertEqual(comparisonMetal.canvas.drawCount, idleComparisonDraws)
        XCTAssertEqual(flow.canvas.drawCount, idleFlowDraws)

        // Metal view bounds track the viewport and drawing surfaces stay bounded.
        if let mtk = comparisonMetal.canvas.metalView {
            XCTAssertEqual(mtk.frame.size.width, comparisonMetal.canvas.bounds.width, accuracy: 1)
            XCTAssertEqual(mtk.frame.size.height, comparisonMetal.canvas.bounds.height, accuracy: 1)
            XCTAssertTrue(mtk.isPaused)
            XCTAssertTrue(mtk.enableSetNeedsDisplay)
            XCTAssertLessThanOrEqual(mtk.drawableSize.width, comparisonMetal.canvas.bounds.width * 4 + 4)
            XCTAssertLessThanOrEqual(mtk.drawableSize.height, comparisonMetal.canvas.bounds.height * 4 + 4)
        }
        let capture = try XCTUnwrap(flow.canvas.renderCaptureImage(scale: 1.0))
        XCTAssertEqual(capture.width, Int(flow.canvas.bounds.width.rounded()))
        XCTAssertEqual(capture.height, Int(flow.canvas.bounds.height.rounded()))
    }

    @MainActor
    func testMetalUnavailableAndMissingValuesUseNativeFallbacks() throws {
        let originalAvailability = InsightMetalRuntime.availabilityOverride
        InsightMetalRuntime.availabilityOverride = false
        defer { InsightMetalRuntime.availabilityOverride = originalAvailability }

        XCTAssertFalse(InsightMetalRuntime.isAvailable)
        let card = InsightCardView(insight: Self.yearOverYearInsight(), rank: 1)
        let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 900, height: 760))
        defer { window.close() }
        card.layoutSubtreeIfNeeded()

        XCTAssertNil(card.metalComparisonView)
        XCTAssertTrue(card.visualView is InsightComparisonBarsView)
        let artists = try XCTUnwrap(card.artistsView as? InsightArtistComparisonView)
        XCTAssertNil(artists.flowView)
        let nativeRows = InsightTestSupport.allViews(artists).compactMap { $0 as? InsightArtistMoverRowView }
        XCTAssertEqual(nativeRows.count, Self.yearOverYearMovers().count)
        let labels = InsightTestSupport.allViews(artists).compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
        XCTAssertTrue(labels.contains("Synthetic Beta"))
        XCTAssertTrue(labels.contains("new to the top list"))
        XCTAssertTrue(labels.contains("left the top list"))
        XCTAssertFalse(InsightTestSupport.allViews(card).contains { $0 is InsightMetalCanvasView })
        // Native fallback still lays out without ambiguity and keeps the story visible.
        XCTAssertFalse(card.hasAmbiguousLayout)
        XCTAssertGreaterThan(card.bounds.height, 300)
    }

    @MainActor
    func testMissingComparisonNumbersFallBackToNativeBars() throws {
        let originalAvailability = InsightMetalRuntime.availabilityOverride
        InsightMetalRuntime.availabilityOverride = nil
        defer { InsightMetalRuntime.availabilityOverride = originalAvailability }
        guard InsightMetalRuntime.isAvailable else { throw XCTSkip("Metal unavailable") }

        let comp = Self.comparison(currentValue: nil)
        let presentation = Self.presentation(
            kicker: "Year over year",
            statement: "Values were not recorded for this comparison",
            context: "Synthetic window",
            comparison: comp,
            visual: InsightVisual(type: "comparison", caption: nil, legend: nil, bars: nil, segments: nil, days: nil, rows: nil)
        )
        let insight = Self.insight(
            id: "corrupt", kind: "year_over_year", score: 50,
            title: "Values were not recorded",
            detail: "Synthetic missing numeric detail.",
            presentation: presentation
        )
        let card = InsightCardView(insight: insight, rank: 1)
        let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 900, height: 600))
        defer { window.close() }
        card.layoutSubtreeIfNeeded()
        XCTAssertNil(card.metalComparisonView)
        XCTAssertTrue(card.visualView is InsightComparisonBarsView)
        XCTAssertFalse(InsightTestSupport.allViews(card).contains { $0 is InsightMetalCanvasView })
    }

    @MainActor
    func testOtherVisualKindsStayNativeAndGraceful() throws {
        let originalAvailability = InsightMetalRuntime.availabilityOverride
        InsightMetalRuntime.availabilityOverride = nil
        defer { InsightMetalRuntime.availabilityOverride = originalAvailability }

        for insight in [Self.dayStripInsight(), Self.dominanceShareInsight(), Self.legacyInsight()] {
            let card = InsightCardView(insight: insight, rank: 1)
            let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 708, height: 700))
            defer { window.close() }
            card.layoutSubtreeIfNeeded()
            XCTAssertNil(card.metalComparisonView)
            XCTAssertNil(card.artistsView)
            XCTAssertFalse(InsightTestSupport.allViews(card).contains { $0 is InsightMetalCanvasView })
            XCTAssertFalse(card.hasAmbiguousLayout)
            XCTAssertGreaterThan(card.bounds.height, 200)
        }
    }

    @MainActor
    func testStructuredCardAccessibilityUnchangedWithMetalFlow() throws {
        let originalAvailability = InsightMetalRuntime.availabilityOverride
        InsightMetalRuntime.availabilityOverride = nil
        defer { InsightMetalRuntime.availabilityOverride = originalAvailability }
        guard InsightMetalRuntime.isAvailable else { throw XCTSkip("Metal unavailable") }

        let card = InsightCardView(insight: Self.yearOverYearInsight(), rank: 1)
        let (window, _) = InsightTestSupport.host(card, size: NSSize(width: 900, height: 760))
        defer { window.close() }
        card.layoutSubtreeIfNeeded()
        XCTAssertNotNil(card.metalComparisonView)
        let artistView = try XCTUnwrap(card.artistsView as? InsightArtistComparisonView)
        XCTAssertNotNil(artistView.flowView)

        let subLabels = InsightTestSupport.allViews(card)
            .compactMap { $0.accessibilityLabel() }
            .joined(separator: " | ")
        for expected in [
            "Synthetic Beta", "Synthetic Alpha", "Synthetic Golf", "Synthetic Foxtrot",
            "new to the top list", "left the top list",
            "March 2025 97h compared with March 2024 117h",
        ] {
            XCTAssertTrue(subLabels.contains(expected), "Missing AX label: \(expected)\n\(subLabels)")
        }
        let spoken = try XCTUnwrap(card.accessibilityLabel())
        XCTAssertTrue(spoken.contains("Listening time fell 17%"))
        XCTAssertTrue(spoken.contains("Synthetic Beta"))
        XCTAssertTrue(spoken.contains("new to the top list"))
        XCTAssertTrue(spoken.contains("Synthetic Foxtrot"))
        XCTAssertTrue(spoken.contains("left the top list"))
        XCTAssertFalse(spoken.contains("currentMs"))
    }

    // MARK: - Layout at 1140 / 900 / 708

    @MainActor
    func testLayoutAtEditorialWidths() throws {
        let originalAvailability = InsightMetalRuntime.availabilityOverride
        InsightMetalRuntime.availabilityOverride = nil
        defer { InsightMetalRuntime.availabilityOverride = originalAvailability }
        guard InsightMetalRuntime.isAvailable else { throw XCTSkip("Metal unavailable") }

        for width in [CGFloat(1140), 960, 900, 844, 708, 652] {
            let card = InsightCardView(insight: Self.yearOverYearInsight(), rank: 1)
            let (window, _) = InsightTestSupport.host(card, size: NSSize(width: width, height: 900))
            window.appearance = NSAppearance(named: .darkAqua)
            defer { window.close() }
            card.layoutSubtreeIfNeeded()

            XCTAssertFalse(card.hasAmbiguousLayout, "Card ambiguous at \(width)")
            XCTAssertLessThanOrEqual(card.openButton.frame.maxX, card.bounds.width + 0.5)
            XCTAssertLessThanOrEqual(card.frame.maxX, width + 0.5)

            let metal = try XCTUnwrap(card.metalComparisonView)
            XCTAssertFalse(metal.hasAmbiguousLayout)
            XCTAssertEqual(metal.bounds.height, InsightComparisonMetrics.panelHeight, accuracy: 0.5)
            XCTAssertGreaterThan(metal.bounds.width, 200)
            if width == 708 {
                XCTAssertGreaterThan(metal.bounds.width, 500)
            }
            let canvas = metal.canvas
            XCTAssertEqual(canvas.frame.width, metal.bounds.width, accuracy: 0.5)
            XCTAssertEqual(canvas.frame.height, InsightComparisonMetrics.panelHeight, accuracy: 0.5)

            let artists = try XCTUnwrap(card.artistsView as? InsightArtistComparisonView)
            let flow = try XCTUnwrap(artists.flowView)
            XCTAssertEqual(flow.frame.width, artists.bounds.width, accuracy: 0.5)
            XCTAssertGreaterThan(flow.bounds.width, 400)
            XCTAssertGreaterThanOrEqual(flow.bounds.height, 92)
            let rightLabels = InsightTestSupport.allViews(flow).compactMap { $0 as? InsightFlowMoverLabelView }
            XCTAssertEqual(rightLabels.count, 4)
            for label in rightLabels {
                XCTAssertGreaterThan(label.frame.width, 80, "Right label too narrow at \(width)")
                XCTAssertLessThanOrEqual(label.frame.maxX, flow.bounds.width + 0.5)
                XCTAssertGreaterThanOrEqual(label.frame.minX, 0)
            }
            // Left labels sit before the flow rails; right labels start after them.
            let layout = InsightArtistFlowGeometry.layout(model: flow.model, size: flow.bounds.size)
            XCTAssertGreaterThan(layout.rightX, layout.leftX + 30)
            XCTAssertGreaterThan(layout.rightX + layout.rightColumnWidth, 0)
            XCTAssertLessThanOrEqual(layout.rightX + layout.rightColumnWidth, Double(flow.bounds.width) + 1)
            XCTAssertFalse(flow.hasAmbiguousLayout)
        }

        // Full Insights view layout at the preview viewport sizes.
        let insights = [Self.yearOverYearInsight(), Self.dayStripInsight()]
        for size in [NSSize(width: 1140, height: 854), NSSize(width: 900, height: 660), NSSize(width: 708, height: 660)] {
            let view = InsightsView(archive: InsightTestSupport.archive(), insights: insights, sourcePath: nil)
            let (window, _) = InsightTestSupport.host(view, size: size)
            window.appearance = NSAppearance(named: .darkAqua)
            defer { window.close() }
            view.layoutSubtreeIfNeeded()
            view.document.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.cards.count, 2)
            XCTAssertFalse(view.hasAmbiguousLayout)
            for card in view.cards {
                XCTAssertLessThanOrEqual(card.frame.maxX, view.document.bounds.width + 0.5)
                if let metal = card.metalComparisonView {
                    XCTAssertFalse(metal.hasAmbiguousLayout, "Metal comparison ambiguous at \(size)")
                    XCTAssertEqual(metal.bounds.height, InsightComparisonMetrics.panelHeight, accuracy: 0.5)
                }
                if let artists = card.artistsView as? InsightArtistComparisonView, let flow = artists.flowView {
                    XCTAssertFalse(flow.hasAmbiguousLayout, "Artist flow ambiguous at \(size)")
                    XCTAssertEqual(flow.frame.width, artists.bounds.width, accuracy: 0.5)
                }
            }
        }
    }

    // MARK: - Synthetic previews

    @MainActor
    func testRenderMetalInsightPreviewsWhenRequested() throws {
        guard let rawDir = ProcessInfo.processInfo.environment["METAL_INSIGHTS_PREVIEW_DIR"], !rawDir.isEmpty else {
            throw XCTSkip("Set METAL_INSIGHTS_PREVIEW_DIR to render synthetic Metal insight previews")
        }
        let originalAvailability = InsightMetalRuntime.availabilityOverride
        let originalReduceMotion = InsightMetalRuntime.reduceMotionOverride
        InsightMetalRuntime.availabilityOverride = nil
        InsightMetalRuntime.reduceMotionOverride = true
        defer {
            InsightMetalRuntime.availabilityOverride = originalAvailability
            InsightMetalRuntime.reduceMotionOverride = originalReduceMotion
        }
        guard InsightMetalRuntime.isAvailable else { throw XCTSkip("Metal unavailable") }

        let dir = URL(fileURLWithPath: rawDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        struct Scenario {
            let name: String
            let insight: ListeningInsight
            let rank: Int
            let highlight: Int?
        }
        let scenarios: [Scenario] = [
            Scenario(name: "year-over-year-movers", insight: Self.yearOverYearInsight(), rank: 1, highlight: nil),
            Scenario(name: "artist-rank-change", insight: Self.artistRankChangeInsight(), rank: 1, highlight: 0),
            Scenario(name: "volume-record", insight: Self.volumeRecordInsight(), rank: 1, highlight: nil),
            Scenario(name: "weekday-rhythm", insight: Self.dayStripInsight(), rank: 1, highlight: nil),
            Scenario(name: "dominance-share", insight: Self.dominanceShareInsight(), rank: 1, highlight: nil),
            Scenario(name: "no-artist-data", insight: Self.noArtistDataInsight(), rank: 1, highlight: nil),
            Scenario(name: "legacy-fallback", insight: Self.legacyInsight(), rank: 1, highlight: nil),
        ]
        let sizes = [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660),
        ]
        var written: [URL] = []
        for scenario in scenarios {
            for size in sizes {
                let url = dir.appendingPathComponent("\(scenario.name)-\(Int(size.width))x\(Int(size.height)).png")
                try renderPreview(
                    insight: scenario.insight,
                    rank: scenario.rank,
                    highlight: scenario.highlight,
                    size: size,
                    to: url
                )
                written.append(url)
            }
        }
        XCTAssertEqual(written.count, scenarios.count * sizes.count)
        for url in written {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let bytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
            XCTAssertGreaterThan(bytes, 10_000, "Preview too small: \(url.lastPathComponent)")
        }
    }

    @MainActor
    private final class PreviewContainerView: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            InsightPalette.ivory.setFill()
            dirtyRect.fill()
        }
    }

    @MainActor
    private func renderPreview(
        insight: ListeningInsight,
        rank: Int,
        highlight: Int?,
        size: NSSize,
        to url: URL
    ) throws {
        let container = PreviewContainerView(frame: NSRect(origin: .zero, size: size))
        let card = InsightCardView(insight: insight, rank: rank)
        card.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 32),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -32),
            card.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
        ])
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.setContentSize(size)
        container.frame = NSRect(origin: .zero, size: size)
        window.appearance = NSAppearance(named: .darkAqua)
        container.layoutSubtreeIfNeeded()
        let fitting = card.fittingSize
        if fitting.height > 10 {
            card.heightAnchor.constraint(equalToConstant: ceil(fitting.height)).isActive = true
        }
        container.layoutSubtreeIfNeeded()
        card.layoutSubtreeIfNeeded()
        defer { window.close() }

        if let highlight,
           let artists = card.artistsView as? InsightArtistComparisonView,
           let flow = artists.flowView {
            flow.setHighlightedForTesting(highlight)
            flow.layoutSubtreeIfNeeded()
            card.layoutSubtreeIfNeeded()
        }

        // Capture native AppKit content first, then composite actual Metal frames
        // and redraw native labels that sit above each Metal canvas.
        let scale: CGFloat = 2.0
        let pixelW = max(1, Int((size.width * scale).rounded()))
        let pixelH = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixelW, pixelsHigh: pixelH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            XCTFail("Could not create preview bitmap")
            return
        }
        rep.size = size
        container.cacheDisplay(in: container.bounds, to: rep)
        guard let ctx = CGContext(
            data: rep.bitmapData, width: pixelW, height: pixelH,
            bitsPerComponent: 8, bytesPerRow: rep.bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Could not create preview context")
            return
        }

        let canvases = InsightTestSupport.allViews(container).compactMap { $0 as? InsightMetalCanvasView }
        for canvas in canvases {
            guard !canvas.isHidden, canvas.bounds.width > 0.5, canvas.bounds.height > 0.5 else { continue }
            guard let metalImage = canvas.renderCaptureImage(scale: scale) else { continue }
            draw(image: metalImage, frame: canvas.convert(canvas.bounds, to: container), in: container, size: size, scale: scale, ctx: ctx)
            if let superview = canvas.superview,
               let index = superview.subviews.firstIndex(where: { $0 === canvas }) {
                for sibling in superview.subviews.dropFirst(index + 1) where !sibling.isHidden {
                    if let siblingImage = snapshotView(sibling, scale: scale) {
                        draw(
                            image: siblingImage,
                            frame: sibling.convert(sibling.bounds, to: container),
                            in: container, size: size, scale: scale, ctx: ctx
                        )
                    }
                }
            }
        }
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try writePrivatePreview(data, to: url)
    }

    @MainActor
    private func snapshotView(_ view: NSView, scale: CGFloat) -> CGImage? {
        let bounds = view.bounds
        let w = max(1, Int((bounds.width * scale).rounded()))
        let h = max(1, Int((bounds.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    @MainActor
    private func draw(
        image: CGImage,
        frame: CGRect,
        in container: NSView,
        size: CGSize,
        scale: CGFloat,
        ctx: CGContext
    ) {
        let yBottom = container.isFlipped ? size.height - frame.maxY : frame.minY
        let target = CGRect(
            x: frame.minX * scale,
            y: yBottom * scale,
            width: frame.width * scale,
            height: frame.height * scale
        )
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: target)
        ctx.restoreGState()
    }

    private func writePrivatePreview(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
