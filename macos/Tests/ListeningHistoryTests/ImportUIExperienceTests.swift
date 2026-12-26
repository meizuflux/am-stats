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

    @MainActor
    func testStepperViewStatesAndVoiceOverAccessibility() {
        _ = NSApplication.shared
        let stepper = ImportStepperView(frame: NSRect(x: 0, y: 0, width: 720, height: ImportStepperView.preferredHeight))
        XCTAssertEqual(stepper.accessibilityRole(), .group)
        XCTAssertEqual(stepper.currentPhase, .select)
        XCTAssertEqual(stepper.nodeStates[.select], .active)
        XCTAssertEqual(stepper.nodeStates[.prepare], .upcoming)
        XCTAssertEqual(stepper.nodeStates[.ready], .upcoming)

        let selectAX = stepper.accessibilitySummary(for: .select)
        XCTAssertEqual(selectAX.label, "Select, step 1 of 6")
        XCTAssertEqual(selectAX.value, "in progress")

        stepper.setPhase(.read, failed: false, completedPhases: [.select, .prepare])
        XCTAssertEqual(stepper.nodeStates[.select], .completed)
        XCTAssertEqual(stepper.nodeStates[.prepare], .completed)
        XCTAssertEqual(stepper.nodeStates[.read], .active)
        XCTAssertEqual(stepper.nodeStates[.merge], .upcoming)
        XCTAssertEqual(stepper.accessibilitySummary(for: .read).value, "in progress")
        XCTAssertEqual(stepper.accessibilitySummary(for: .prepare).value, "completed")

        stepper.setPhase(.merge, failed: true, completedPhases: [.select, .prepare, .read])
        XCTAssertEqual(stepper.nodeStates[.merge], .failed)
        XCTAssertEqual(stepper.accessibilitySummary(for: .merge).value, "failed")

        stepper.setPhase(.ready, failed: false, completedPhases: Set(ImportPhase.allCases))
        XCTAssertTrue(ImportPhase.allCases.allSatisfy { stepper.nodeStates[$0] == .completed })

        stepper.reset()
        XCTAssertEqual(stepper.currentPhase, .select)
        XCTAssertEqual(stepper.nodeStates[.select], .active)
        XCTAssertEqual(stepper.nodeStates[.ready], .upcoming)
    }

    // MARK: - ImportFlowView + Metal Shader

    @MainActor
    func testImportFlowViewSixPhasesFallbackAndPauseRules() throws {
        _ = NSApplication.shared
        let hero = ImportFlowView(frame: NSRect(x: 0, y: 0, width: 720, height: 152))
        hero.setReduceMotionOverride(true)

        for phase in ImportPhase.allCases {
            hero.setPhase(phase, progress: 0.5, running: true, failed: phase == .merge)
            XCTAssertEqual(hero.currentPhase, phase)
            XCTAssertEqual(hero.targetProgress, 0.5, accuracy: 0.001)
            XCTAssertEqual(hero.isFailed, phase == .merge)
            XCTAssertFalse(hero.isAnimating, "Reduce Motion or offscreen view must stay paused")
            // Verify static CoreGraphics fallback renders without throwing/crashing for all 6 phases.
            let bitmap = try XCTUnwrap(hero.bitmapImageRepForCachingDisplay(in: hero.bounds))
            hero.cacheDisplay(in: hero.bounds, to: bitmap)
            XCTAssertGreaterThan(bitmap.pixelsWide, 0)
        }

        let uniforms = hero.currentUniformsForTesting()
        XCTAssertEqual(uniforms.reducedMotion, 1.0)

        hero.setReduceMotionOverride(false)
        hero.setPhase(.read, progress: 0.75, running: false, failed: false)
        XCTAssertFalse(hero.isAnimating, "Paused/rest state must not animate")
        XCTAssertEqual(hero.currentUniformsForTesting().reducedMotion, 0.0)

        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        XCTAssertNotNil(MetalChartEngine.shared?.importPipeline)
        XCTAssertTrue(hero.renderOffscreen(size: CGSize(width: 360, height: 120)),
                      "Metal 6-phase import hero shader should compile and execute cleanly offscreen")
    }

    // MARK: - ImportView consuming v1 JSONL events

    @MainActor
    func testImportViewHappyPathReachesReadyWithSummaryAndDetailsToggle() throws {
        _ = NSApplication.shared
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        view.configure(steps: [], inputPath: "/synthetic/export", dataDir: "/synthetic/data")
        let driver = MockImportDriver()

        driver.stepAll(scenario: .happyPath) { event in
            view.apply(event: event)
        }

        XCTAssertEqual(view.currentPhase, .ready)
        XCTAssertEqual(view.stepperView.currentPhase, .ready)
        let summary = try XCTUnwrap(view.lastSummary)
        XCTAssertEqual(summary.totalHours, 3689)
        XCTAssertEqual(summary.distinctArtists, 2812)
        XCTAssertEqual(summary.distinctSongs, 8328)
        XCTAssertFalse(view.summaryStack.isHidden)
        XCTAssertFalse(view.openDashboardButton.isHidden)
        XCTAssertEqual(view.openDashboardButton.title, "Explore history")
        XCTAssertEqual(view.openDashboardButton.keyEquivalent, "\r")
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertTrue(view.returnToDashboardButton.isHidden)
        XCTAssertFalse(view.heroView.isAnimating, "Ready state must keep hero shader paused")

        XCTAssertFalse(view.isDetailsExpanded)
        view.apply(event: .progress(
            tsMs: 998,
            phase: .read,
            stage: "reconcile",
            fraction: 0.5,
            overallFraction: 0.5,
            metric: ImportMetric(label: "records read", value: 162_000, total: nil),
            cached: false
        ))
        XCTAssertEqual(view.metricLabel.stringValue, "162,000 records read")
        view.apply(event: .log(tsMs: 999, level: .info, stage: "build", message: "Details test line"))
        XCTAssertTrue(view.logText.contains("Details test line"))
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.bounds.contains(view.stepperView.frame), "Bottom 6-stage stepper must remain inside bounds")
        XCTAssertGreaterThan(view.logScrollView.frame.width, 300)
        XCTAssertGreaterThan(view.logScrollView.frame.height, 100)
    }

    @MainActor
    func testImportViewReimportFailureKeepsRecoveryActionsAndReturnToDashboard() {
        _ = NSApplication.shared
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        view.configure(steps: [], inputPath: "/synthetic/export", dataDir: "/synthetic/data")
        view.setHasExistingDashboard(true)

        let driver = MockImportDriver()
        driver.stepAll(scenario: .recoverableFailure) { event in
            view.apply(event: event)
        }

        XCTAssertEqual(view.currentPhase, .prepare)
        XCTAssertEqual(view.stepperView.nodeStates[.prepare], .failed)
        XCTAssertTrue(view.heroView.isFailed)
        XCTAssertFalse(view.errorBox.isHidden)
        XCTAssertFalse(view.retryButton.isHidden)
        XCTAssertFalse(view.chooseFolderButton.isHidden)
        XCTAssertFalse(view.returnToDashboardButton.isHidden)
        XCTAssertTrue(view.errorLabel.stringValue.contains("Apple Music Play Activity.csv"))

        var returned = false
        view.onReturnToDashboard = { returned = true }
        view.returnToDashboardButton.performClick(nil)
        XCTAssertTrue(returned)

        view.setHasExistingDashboard(false)
        XCTAssertTrue(view.returnToDashboardButton.isHidden)
    }

    // MARK: - WelcomeView .zip acceptance + Select stepper

    @MainActor
    func testWelcomeViewAcceptsZipArchiveAndShowsSelectStepper() throws {
        _ = NSApplication.shared
        let view = WelcomeView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("welcome-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let zipURL = root.appendingPathComponent("export.zip")
        try Data("PK".utf8).write(to: zipURL)
        let badURL = root.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: badURL)

        var droppedZips: [URL] = []
        var droppedFolders: [URL] = []
        view.onDropZipArchive = { droppedZips.append($0) }
        view.onDropExportFolder = { droppedFolders.append($0) }

        XCTAssertTrue(view.acceptDroppedURLs([zipURL]))
        XCTAssertEqual(droppedZips, [zipURL])
        XCTAssertTrue(droppedFolders.isEmpty)

        // Falls back to onDropExportFolder when onDropZipArchive is unset.
        view.onDropZipArchive = nil
        XCTAssertTrue(view.acceptDroppedURLs([zipURL]))
        XCTAssertEqual(droppedFolders, [zipURL])

        XCTAssertFalse(view.acceptDroppedURLs([badURL]))
        if case .error(let message) = view.state {
            XCTAssertTrue(message.contains(".zip"))
            XCTAssertTrue(message.contains(".json"))
        } else {
            XCTFail("Expected validation error for unsupported file")
        }

        XCTAssertEqual(view.stepperView.currentPhase, .select)
        XCTAssertFalse(view.heroWaveform.isAnimating, "Ambient Select emblem must stay paused at rest")

        // Verify stepper stays fully inside bounds even at minimum onboarding height with recent sources populated.
        view.setRecentSources([
            RecentSource(path: root.path, kind: .exportFolder, dataDir: nil, date: Date()),
            RecentSource(path: zipURL.path, kind: .exportFolder, dataDir: nil, date: Date())
        ])
        view.frame = NSRect(x: 0, y: 0, width: 860, height: 640)
        view.layoutSubtreeIfNeeded()
        let stepperInView = view.stepperView.convert(view.stepperView.bounds, to: view)
        XCTAssertTrue(view.bounds.contains(stepperInView), "Welcome stepper must not clip at minimum window height (640pt); got \(stepperInView)")
    }
}
