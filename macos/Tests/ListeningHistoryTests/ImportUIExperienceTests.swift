import AppKit
import Metal
import XCTest
@testable import ListeningHistory

final class ImportUIExperienceTests: XCTestCase {
    // MARK: - ImportProgressProtocol (v1 JSONL)

    func testProgressProtocolRoundTripForAllSevenEventTypes() throws {
        let events: [ImportProgressEvent] = [
            .plan(
                tsMs: 0,
                mode: "core",
                phases: [.prepare, .read, .merge, .build],
                stages: [
                    ImportStageSpec(
                        id: "preflight",
                        phase: .prepare,
                        title: "Checking export files",
                        tier: "core",
                        optional: false,
                        enabled: true
                    )
                ]
            ),
            .phase(
                tsMs: 140,
                phase: .read,
                status: .active,
                headline: "Reading listening history",
                detail: "Scanning play activity and library tracks"
            ),
            .progress(
                tsMs: 260,
                phase: .read,
                stage: "reconcile",
                fraction: 0.62,
                overallFraction: 0.41,
                metric: ImportMetric(label: "records read", value: 18420, total: 29700),
                cached: false
            ),
            .stage(
                tsMs: 480,
                stage: "library_insights",
                phase: .merge,
                status: .done,
                durationMs: 92,
                cached: true,
                reasonCode: .wipDisabled
            ),
            .log(
                tsMs: 481,
                level: .info,
                stage: "reconcile",
                message: "Reconciled 18,420 activity events"
            ),
            .complete(
                tsMs: 840,
                summary: ImportSummary(
                    totalMilliseconds: 13_280_400_000,
                    totalHours: 3689,
                    distinctArtists: 2812,
                    distinctSongs: 8328,
                    distinctDays: 1420,
                    startDate: "2019-06-01",
                    endDate: "2026-12-20",
                    cacheHits: 2,
                    skippedStages: ["music_library"],
                    disabledWipStages: ["eras", "replay", "insights", "statistics", "song_behavior", "topography", "discovery"]
                )
            ),
            .error(
                tsMs: 120,
                phase: .prepare,
                stage: "preflight",
                code: "missing_play_activity",
                message: "Apple Music Play Activity.csv was not found in this export.",
                details: "Found: Apple Music Library Tracks.json.zip\nMissing: Apple Music Play Activity.csv",
                recoverable: true
            )
        ]

        for event in events {
            let line = try event.encodedLine()
            XCTAssertFalse(line.contains("\n"), "JSONL event must be a single line")
            let decoded = try ImportProgressEvent.decodeLine(line)
            XCTAssertEqual(decoded, event)
            XCTAssertEqual(decoded.v, 1)
        }
    }

    func testProgressProtocolRejectsUnsupportedVersionAndMalformedJSON() {
        let wrongVersion = #"{"v":2,"type":"log","tsMs":1,"level":"info","message":"hi"}"#
        XCTAssertThrowsError(try ImportProgressEvent.decodeLine(wrongVersion)) { error in
            XCTAssertEqual(error as? ImportProgressProtocolError, .unsupportedVersion(2))
        }

        XCTAssertThrowsError(try ImportProgressEvent.decodeLine("not json")) { error in
            guard case .malformedJSON = error as? ImportProgressProtocolError else {
                XCTFail("Expected malformedJSON, got \(error)")
                return
            }
        }

        XCTAssertThrowsError(try ImportProgressEvent.decodeLine("   ")) { error in
            guard case .malformedJSON = error as? ImportProgressProtocolError else {
                XCTFail("Expected malformedJSON for empty line, got \(error)")
                return
            }
        }
    }

    // MARK: - MockImportDriver

    @MainActor
    func testMockDriverScenariosEncodeDecodeAndRespectMonotonicTimestamps() throws {
        for scenario in [
            MockImportScenario.happyPath,
            .cachedFastPath,
            .recoverableFailure,
            .mergeFailure
        ] {
            let lines = try MockImportDriver.jsonlLines(for: scenario)
            XCTAssertFalse(lines.isEmpty)
            var lastTs = -1
            for line in lines {
                let event = try ImportProgressEvent.decodeLine(line)
                XCTAssertEqual(event.v, 1)
                XCTAssertGreaterThanOrEqual(event.tsMs, lastTs)
                lastTs = event.tsMs
            }
        }

        let driver = MockImportDriver()
        var received: [ImportProgressEvent] = []
        driver.stepAll(scenario: .happyPath) { received.append($0) }
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(received.first?.type, .plan)
        XCTAssertEqual(received.last?.type, .complete)
        let summary = try XCTUnwrap(received.last?.summary)
        XCTAssertEqual(summary.totalHours, 3689)
        XCTAssertEqual(summary.distinctArtists, 2812)
        XCTAssertEqual(summary.distinctSongs, 8328)
        XCTAssertEqual(summary.distinctDays, 1420)
        XCTAssertEqual(summary.cacheHits, 2)
        XCTAssertEqual(summary.skippedStages, ["music_library"])

        let cachedEvents = MockImportDriver.events(for: .cachedFastPath)
        let cachedSummary = try XCTUnwrap(cachedEvents.last?.summary)
        XCTAssertEqual(cachedSummary.cacheHits, 4)
        XCTAssertTrue(cachedEvents.contains { $0.type == .progress && $0.cached == true })
    }

    // MARK: - ImportStepperView

    // MARK: - ImportFlowView + Metal Shader

    // MARK: - ImportView consuming v1 JSONL events

    // MARK: - WelcomeView .zip acceptance + Select stepper

}
