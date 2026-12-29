import Foundation

/// Deterministic scenarios replaying realistic v1 `ImportProgressEvent` streams
/// for unit tests and live UI previews.
///
/// Privacy invariant: events contain aggregate counts, durations, ISO dates,
/// and fixed enum identifiers only — never track/artist/album/playlist names
/// or personal file paths.
enum MockImportScenario: String, CaseIterable, Equatable, Sendable {
    case happyPath
    case cachedFastPath
    case recoverableFailure
    case mergeFailure
}

@MainActor
final class MockImportDriver {
    private(set) var isRunning: Bool = false
    private var replayTask: Task<Void, Never>?

    deinit {
        replayTask?.cancel()
    }


    static let coreStages: [ImportStageSpec] = [
        ImportStageSpec(id: "preflight", phase: .prepare, title: "Checking export files", tier: "core", optional: false, enabled: true),
        ImportStageSpec(id: "music_library", phase: .prepare, title: "Local Music library", tier: "core", optional: true, enabled: true),
        ImportStageSpec(id: "reconcile", phase: .merge, title: "Building listening database", tier: "core", optional: false, enabled: true),
        ImportStageSpec(id: "songs", phase: .build, title: "Installing song views", tier: "core", optional: false, enabled: true),
        ImportStageSpec(id: "library_insights", phase: .build, title: "Library insights", tier: "core", optional: false, enabled: true),
        ImportStageSpec(id: "staged_database", phase: .build, title: "Finalizing listening database", tier: "core", optional: false, enabled: true),
        ImportStageSpec(id: "replay", phase: .build, title: "Replay archive", tier: "wip", optional: true, enabled: false),
        ImportStageSpec(id: "statistics", phase: .build, title: "Statistics", tier: "wip", optional: true, enabled: false),
        ImportStageSpec(id: "topography", phase: .build, title: "Topography", tier: "wip", optional: true, enabled: false),
        ImportStageSpec(id: "insights", phase: .build, title: "Insights", tier: "wip", optional: true, enabled: false),
        ImportStageSpec(id: "song_behavior", phase: .build, title: "Song behavior", tier: "wip", optional: true, enabled: false),
        ImportStageSpec(id: "eras", phase: .build, title: "Eras", tier: "wip", optional: true, enabled: false),
        ImportStageSpec(id: "discovery", phase: .build, title: "Discovery", tier: "wip", optional: true, enabled: false)
    ]

    static let disabledWipStageIDs: [String] = [
        "replay", "statistics", "topography", "insights", "song_behavior", "eras", "discovery"
    ]

    static func events(for scenario: MockImportScenario) -> [ImportProgressEvent] {
        switch scenario {
        case .happyPath:
            return happyPathEvents()
        case .cachedFastPath:
            return cachedFastPathEvents()
        case .recoverableFailure:
            return recoverableFailureEvents()
        case .mergeFailure:
            return mergeFailureEvents()
        }
    }

    static func jsonlLines(for scenario: MockImportScenario) throws -> [String] {
        try events(for: scenario).map { try $0.encodedLine() }
    }


    func stepAll(scenario: MockImportScenario, into handler: (ImportProgressEvent) -> Void) {
        let stream = Self.events(for: scenario)
        for event in stream {
            handler(event)
        }
    }

    func replay(
        scenario: MockImportScenario,
        interval: TimeInterval = 0.04,
        onEvent: @escaping @MainActor (ImportProgressEvent) -> Void,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        cancel()
        isRunning = true
        let stream = Self.events(for: scenario)
        let delayNs = UInt64(max(0, interval) * 1_000_000_000)

        replayTask = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.isRunning = false
                    self.replayTask = nil
                }
            }
            for (index, event) in stream.enumerated() {
                if Task.isCancelled { return }
                onEvent(event)
                if delayNs > 0 && index < stream.count - 1 {
                    try? await Task.sleep(nanoseconds: delayNs)
                    if Task.isCancelled { return }
                }
            }
            if !Task.isCancelled {
                onComplete?()
            }
        }
    }

    func cancel() {
        replayTask?.cancel()
        replayTask = nil
        isRunning = false
    }


    private static func happyPathEvents() -> [ImportProgressEvent] {
        var events: [ImportProgressEvent] = [
            .plan(tsMs: 0, mode: "core", phases: [.prepare, .merge, .build], stages: coreStages),

            .phase(
                tsMs: 40,
                phase: .prepare,
                status: .active,
                headline: "Checking export files",
                detail: "Verifying Apple Music export structure and optional local library."
            ),
            .stage(tsMs: 80, stage: "preflight", phase: .prepare, status: .started),
            .progress(
                tsMs: 140,
                phase: .prepare,
                stage: "preflight",
                fraction: 0.6,
                overallFraction: 0.06,
                metric: ImportMetric(label: "archive entries checked", value: 18, total: 30)
            ),
            .stage(tsMs: 210, stage: "preflight", phase: .prepare, status: .done, durationMs: 130, cached: false),
            .log(tsMs: 220, level: .info, stage: "preflight", message: "Export structure validated."),
            .stage(
                tsMs: 260,
                stage: "music_library",
                phase: .prepare,
                status: .skipped,
                durationMs: 20,
                reasonCode: .missingOptionalFile
            ),
            .log(tsMs: 270, level: .info, stage: "music_library", message: "Optional local Music library not present; continuing."),
            .phase(tsMs: 290, phase: .prepare, status: .done),

            .phase(
                tsMs: 1020,
                phase: .merge,
                status: .active,
                headline: "Building listening database",
                detail: "Reconciling play records with catalog metadata."
            ),
            .stage(tsMs: 1060, stage: "reconcile", phase: .merge, status: .started),
            .progress(
                tsMs: 1200,
                phase: .merge,
                stage: "reconcile",
                fraction: 0.5,
                overallFraction: 0.42,
                metric: ImportMetric(label: "songs identified", value: 4_164, total: 8_328)
            ),
            .progress(
                tsMs: 1380,
                phase: .merge,
                stage: "reconcile",
                fraction: 1.0,
                overallFraction: 0.70,
                metric: ImportMetric(label: "songs identified", value: 8_328, total: 8_328)
            ),
            .stage(tsMs: 1400, stage: "reconcile", phase: .merge, status: .done, durationMs: 340, cached: false),
            .log(tsMs: 1420, level: .info, stage: "reconcile", message: "Built normalized v2 listening database."),
            .phase(tsMs: 1440, phase: .merge, status: .done),

            .phase(
                tsMs: 1480,
                phase: .build,
                status: .active,
                headline: "Building your history",
                detail: "Installing song views and finalizing listening database."
            ),
            .stage(tsMs: 1500, stage: "songs", phase: .build, status: .started),
            .progress(
                tsMs: 1580,
                phase: .build,
                stage: "songs",
                fraction: 1.0,
                overallFraction: 0.82,
                metric: ImportMetric(label: "song views installed", value: 37, total: 37)
            ),
            .stage(tsMs: 1600, stage: "songs", phase: .build, status: .done, durationMs: 100, cached: false),
            .stage(tsMs: 1620, stage: "library_insights", phase: .build, status: .started),
            .progress(
                tsMs: 1700,
                phase: .build,
                stage: "library_insights",
                fraction: 1.0,
                overallFraction: 0.90,
                metric: ImportMetric(label: "library entries read", value: 11_480, total: 11_480),
                cached: true
            ),
            .stage(tsMs: 1720, stage: "library_insights", phase: .build, status: .done, durationMs: 100, cached: true),
            .stage(tsMs: 1760, stage: "staged_database", phase: .build, status: .started),
            .progress(
                tsMs: 1840,
                phase: .build,
                stage: "staged_database",
                fraction: 1.0,
                overallFraction: 0.99,
                metric: ImportMetric(label: "days aggregated", value: 1_420, total: 1_420)
            ),
            .stage(tsMs: 1860, stage: "staged_database", phase: .build, status: .done, durationMs: 100, cached: false),
            .log(tsMs: 1880, level: .info, stage: "staged_database", message: "Wrote listening.duckdb snapshot."),
            .phase(tsMs: 1910, phase: .build, status: .done),

            .phase(
                tsMs: 1940,
                phase: .ready,
                status: .active,
                headline: "Your listening history is ready",
                detail: "All aggregate views are ready to explore."
            ),
            .complete(
                tsMs: 1980,
                summary: ImportSummary(
                    totalMilliseconds: Int64(3_689) * 3_600_000,
                    totalHours: 3_689,
                    distinctArtists: 2_812,
                    distinctSongs: 8_328,
                    distinctDays: 1_420,
                    startDate: "2019-06-01",
                    endDate: "2026-12-20",
                    cacheHits: 2,
                    skippedStages: ["music_library"],
                    disabledWipStages: disabledWipStageIDs
                )
            )
        ]

        // Mark disabled WIP stages explicitly skipped before closing the build phase.
        let wipSkipEvents = disabledWipStageIDs.map { id in
            ImportProgressEvent.stage(tsMs: 1900, stage: id, phase: .build, status: .skipped, reasonCode: .wipDisabled)
        }
        if let buildDoneIndex = events.firstIndex(where: { $0.type == .phase && $0.phase == .build && $0.phaseStatus == .done }) {
            events.insert(contentsOf: wipSkipEvents, at: buildDoneIndex)
        } else {
            events.insert(contentsOf: wipSkipEvents, at: max(0, events.count - 1))
        }
        return events
    }

    private static func cachedFastPathEvents() -> [ImportProgressEvent] {
        [
            .plan(tsMs: 0, mode: "core", phases: [.prepare, .merge, .build], stages: coreStages),
            .phase(tsMs: 20, phase: .prepare, status: .active, headline: "Checking export files", detail: "Verifying cached import fingerprints."),
            .stage(tsMs: 40, stage: "preflight", phase: .prepare, status: .started),
            .progress(tsMs: 60, phase: .prepare, stage: "preflight", fraction: 1.0, overallFraction: 0.15, metric: ImportMetric(label: "archive entries checked", value: 30, total: 30), cached: true),
            .stage(tsMs: 70, stage: "preflight", phase: .prepare, status: .done, durationMs: 30, cached: true),
            .stage(tsMs: 80, stage: "music_library", phase: .prepare, status: .skipped, durationMs: 5, reasonCode: .missingOptionalFile),
            .phase(tsMs: 90, phase: .prepare, status: .done),

            .phase(tsMs: 230, phase: .merge, status: .active, headline: "Building listening database", detail: "Reconciling records."),
            .stage(tsMs: 240, stage: "reconcile", phase: .merge, status: .started),
            .progress(tsMs: 270, phase: .merge, stage: "reconcile", fraction: 1.0, overallFraction: 0.70, metric: ImportMetric(label: "songs identified", value: 8_328, total: 8_328), cached: false),
            .stage(tsMs: 280, stage: "reconcile", phase: .merge, status: .done, durationMs: 40, cached: false),
            .phase(tsMs: 290, phase: .merge, status: .done),

            .phase(tsMs: 310, phase: .build, status: .active, headline: "Building your history", detail: "Installing song views and finalizing database."),
            .stage(tsMs: 320, stage: "songs", phase: .build, status: .started),
            .progress(tsMs: 335, phase: .build, stage: "songs", fraction: 1.0, overallFraction: 0.82, metric: ImportMetric(label: "song views installed", value: 37, total: 37), cached: false),
            .stage(tsMs: 340, stage: "songs", phase: .build, status: .done, durationMs: 20, cached: false),
            .stage(tsMs: 345, stage: "library_insights", phase: .build, status: .started),
            .progress(tsMs: 355, phase: .build, stage: "library_insights", fraction: 1.0, overallFraction: 0.90, metric: ImportMetric(label: "library entries read", value: 11_480, total: 11_480), cached: true),
            .stage(tsMs: 360, stage: "library_insights", phase: .build, status: .done, durationMs: 15, cached: true),
            .stage(tsMs: 365, stage: "staged_database", phase: .build, status: .started),
            .progress(tsMs: 375, phase: .build, stage: "staged_database", fraction: 1.0, overallFraction: 0.99, metric: ImportMetric(label: "days aggregated", value: 1_420, total: 1_420), cached: false),
            .stage(tsMs: 378, stage: "staged_database", phase: .build, status: .done, durationMs: 13, cached: false),
            .log(tsMs: 380, level: .info, stage: "staged_database", message: "Fast path complete using cached library insights."),
            .phase(tsMs: 390, phase: .build, status: .done),

            .phase(tsMs: 410, phase: .ready, status: .active, headline: "Your listening history is ready", detail: "Loaded cleanly from cache."),
            .complete(
                tsMs: 430,
                summary: ImportSummary(
                    totalMilliseconds: Int64(3_689) * 3_600_000,
                    totalHours: 3_689,
                    distinctArtists: 2_812,
                    distinctSongs: 8_328,
                    distinctDays: 1_420,
                    startDate: "2019-06-01",
                    endDate: "2026-12-20",
                    cacheHits: 4,
                    skippedStages: ["music_library"],
                    disabledWipStages: disabledWipStageIDs
                )
            )
        ]
    }

    private static func recoverableFailureEvents() -> [ImportProgressEvent] {
        [
            .plan(tsMs: 0, mode: "core", phases: [.prepare, .merge, .build], stages: coreStages),
            .phase(
                tsMs: 40,
                phase: .prepare,
                status: .active,
                headline: "Checking export files",
                detail: "Inspecting archive contents."
            ),
            .stage(tsMs: 80, stage: "preflight", phase: .prepare, status: .started),
            .progress(
                tsMs: 140,
                phase: .prepare,
                stage: "preflight",
                fraction: 0.4,
                overallFraction: 0.04,
                metric: ImportMetric(label: "archive entries checked", value: 4, total: 10)
            ),
            .log(tsMs: 190, level: .error, stage: "preflight", message: "Required play activity CSV missing from export."),
            .stage(tsMs: 210, stage: "preflight", phase: .prepare, status: .failed, durationMs: 130, reasonCode: .error),
            .phase(tsMs: 220, phase: .prepare, status: .failed, headline: "Checking export files", detail: "Required export file missing."),
            .error(
                tsMs: 240,
                phase: .prepare,
                stage: "preflight",
                code: "missing_play_activity",
                message: "Apple Music Play Activity.csv was not found in this export.",
                details: "Found: Apple Music Library Tracks.json.zip\nMissing: Apple Music Play Activity.csv",
                recoverable: true
            )
        ]
    }

    private static func mergeFailureEvents() -> [ImportProgressEvent] {
        [
            .plan(tsMs: 0, mode: "core", phases: [.prepare, .merge, .build], stages: coreStages),
            .phase(tsMs: 40, phase: .prepare, status: .active, headline: "Checking export files", detail: "Export verified."),
            .stage(tsMs: 60, stage: "preflight", phase: .prepare, status: .started),
            .stage(tsMs: 120, stage: "preflight", phase: .prepare, status: .done, durationMs: 60),
            .stage(tsMs: 130, stage: "music_library", phase: .prepare, status: .skipped, reasonCode: .missingOptionalFile),
            .phase(tsMs: 140, phase: .prepare, status: .done),

            .phase(tsMs: 420, phase: .merge, status: .active, headline: "Building listening database", detail: "Reconciling records."),
            .stage(tsMs: 440, stage: "reconcile", phase: .merge, status: .started),
            .progress(tsMs: 520, phase: .merge, stage: "reconcile", fraction: 0.32, overallFraction: 0.62, metric: ImportMetric(label: "songs identified", value: 2_664, total: 8_328)),
            .log(tsMs: 580, level: .error, stage: "reconcile", message: "Unexpected timestamp format encountered during reconciliation."),
            .stage(tsMs: 600, stage: "reconcile", phase: .merge, status: .failed, durationMs: 160, reasonCode: .error),
            .phase(tsMs: 610, phase: .merge, status: .failed, headline: "Matching songs and removing duplicate records", detail: "Reconciliation did not complete."),
            .error(
                tsMs: 630,
                phase: .merge,
                stage: "reconcile",
                code: "reconcile_failed",
                message: "Could not reconcile listening records with library metadata.",
                details: "Stage: reconcile\nReason: Unexpected timestamp format in 14 aggregate records.\nYou can retry or choose another export folder.",
                recoverable: true
            )
        ]
    }
}
