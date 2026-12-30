import Foundation

//
// Transport: `--progress-jsonl <path|->` (one compact UTF-8 JSON object per line, flushed immediately).
// Privacy invariant: Counts, durations, ISO dates, and fixed enum IDs ONLY.
// Never emit artist names, song titles, album names, playlist titles, raw file paths, or catalog IDs.

enum ImportPhase: String, Codable, CaseIterable, Equatable, Sendable {
    case select
    case prepare
    case read
    case merge
    case build
    case ready

    var index: Int {
        switch self {
        case .select: return 0
        case .prepare: return 1
        case .read: return 2
        case .merge: return 3
        case .build: return 4
        case .ready: return 5
        }
    }

    var title: String {
        switch self {
        case .select: return "Select"
        case .prepare: return "Prepare"
        case .read: return "Read"
        case .merge: return "Merge"
        case .build: return "Build"
        case .ready: return "Ready"
        }
    }

    /// Continuous phase coordinate fed to the custom Metal import hero shader.
    var shaderPhaseValue: Float {
        Float(index)
    }

    var defaultHeadline: String {
        switch self {
        case .select: return "Explore your listening history"
        case .prepare: return "Checking export files"
        case .read: return "Reading listening history"
        case .merge: return "Matching songs and removing duplicate records"
        case .build: return "Building your history"
        case .ready: return "Your listening history is ready"
        }
    }

    var defaultDetail: String {
        switch self {
        case .select: return "Drop an Apple Music export folder or .zip archive."
        case .prepare: return "Verifying export structure and optional local library."
        case .read: return "Scanning play activity and library tracks."
        case .merge: return "Reconciling records and deduplicating plays."
        case .build: return "Creating your calendar and statistics."
        case .ready: return "All aggregate views are ready to explore."
        }
    }
}

enum ImportEventType: String, Codable, Equatable, Sendable {
    case plan
    case phase
    case progress
    case stage
    case log
    case complete
    case error
}

enum ImportPhaseStatus: String, Codable, Equatable, Sendable {
    case active
    case done
    case skipped
    case failed
}

enum ImportStageStatus: String, Codable, Equatable, Sendable {
    case started
    case done
    case skipped
    case failed
}

enum ImportReasonCode: String, Codable, Equatable, Sendable {
    case missingOptionalFile = "missing_optional_file"
    case error
}

enum ImportLogLevel: String, Codable, Equatable, Sendable {
    case debug
    case info
    case warn
    case warning
    case error
}

struct ImportStageSpec: Codable, Equatable, Sendable {
    let id: String
    let phase: ImportPhase
    let title: String
    let tier: String?
    let optional: Bool
    let enabled: Bool

    init(
        id: String,
        phase: ImportPhase,
        title: String,
        tier: String? = nil,
        optional: Bool,
        enabled: Bool
    ) {
        self.id = id
        self.phase = phase
        self.title = title
        self.tier = tier
        self.optional = optional
        self.enabled = enabled
    }
}

struct ImportMetric: Codable, Equatable, Sendable {
    let label: String
    let value: Int
    let total: Int?

    init(label: String, value: Int, total: Int? = nil) {
        self.label = label
        self.value = value
        self.total = total
    }
}

struct ImportSummary: Codable, Equatable, Sendable {
    let totalMilliseconds: Int64
    let totalHours: Int
    let distinctArtists: Int
    let distinctSongs: Int
    let distinctDays: Int
    let startDate: String
    let endDate: String
    let cacheHits: Int
    let skippedStages: [String]

    init(
        totalMilliseconds: Int64,
        totalHours: Int,
        distinctArtists: Int,
        distinctSongs: Int,
        distinctDays: Int,
        startDate: String,
        endDate: String,
        cacheHits: Int,
        skippedStages: [String],
    ) {
        self.totalMilliseconds = totalMilliseconds
        self.totalHours = totalHours
        self.distinctArtists = distinctArtists
        self.distinctSongs = distinctSongs
        self.distinctDays = distinctDays
        self.startDate = startDate
        self.endDate = endDate
        self.cacheHits = cacheHits
        self.skippedStages = skippedStages
    }

    private enum CodingKeys: String, CodingKey {
        case totalMilliseconds, totalHours, distinctArtists, distinctSongs, distinctDays
        case startDate, endDate, cacheHits, skippedStages
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalMilliseconds = try container.decode(Int64.self, forKey: .totalMilliseconds)
        if let intHours = try? container.decode(Int.self, forKey: .totalHours) {
            totalHours = intHours
        } else {
            let doubleHours = try container.decode(Double.self, forKey: .totalHours)
            totalHours = Int(doubleHours.rounded())
        }
        distinctArtists = try container.decode(Int.self, forKey: .distinctArtists)
        distinctSongs = try container.decode(Int.self, forKey: .distinctSongs)
        distinctDays = try container.decode(Int.self, forKey: .distinctDays)
        startDate = try container.decodeIfPresent(String.self, forKey: .startDate) ?? ""
        endDate = try container.decodeIfPresent(String.self, forKey: .endDate) ?? ""
        cacheHits = try container.decodeIfPresent(Int.self, forKey: .cacheHits) ?? 0
        skippedStages = try container.decodeIfPresent([String].self, forKey: .skippedStages) ?? []
    }
}

struct ImportStructuredError: Codable, Equatable, Sendable, LocalizedError {
    let tsMs: Int
    let phase: ImportPhase
    let stage: String
    let code: String
    let message: String
    let details: String?
    let recoverable: Bool

    init(
        tsMs: Int = 0,
        phase: ImportPhase,
        stage: String,
        code: String,
        message: String,
        details: String? = nil,
        recoverable: Bool = true
    ) {
        self.tsMs = tsMs
        self.phase = phase
        self.stage = stage
        self.code = code
        self.message = message
        self.details = details
        self.recoverable = recoverable
    }

    var errorDescription: String? { message }
}

struct ExportFolderInspection: Codable, Equatable, Sendable {
    let isArchive: Bool
    let foundFiles: [String]
    let missingRequiredFiles: [String]
    let optionalFilesPresent: [String]
    let missingOptionalFiles: [String]
    let message: String

    var isValid: Bool { missingRequiredFiles.isEmpty }
}

enum ImportProgressProtocolError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedVersion(Int)
    case malformedJSON(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return "Unsupported import progress schema version: \(version)"
        case .malformedJSON(let detail):
            return "Malformed import progress event: \(detail)"
        }
    }
}

/// Wire format for schemaVersion 1 JSONL import progress events.
/// One compact UTF-8 JSON object per line. Contains aggregate counts, durations,
/// ISO dates, and fixed enum identifiers only.
struct ImportProgressEvent: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let v: Int
    let type: ImportEventType
    let tsMs: Int

    let mode: String?
    let phases: [ImportPhase]?
    let stages: [ImportStageSpec]?

    // phase / progress / stage / error
    let phase: ImportPhase?
    let phaseStatus: ImportPhaseStatus?
    let stageStatus: ImportStageStatus?
    let stage: String?
    let headline: String?
    let detail: String?

    let fraction: Double?
    let overallFraction: Double?
    let metric: ImportMetric?
    let cached: Bool?

    let durationMs: Int?
    let reasonCode: ImportReasonCode?

    // log / error
    let level: ImportLogLevel?
    let message: String?

    let summary: ImportSummary?

    // error
    let code: String?
    let details: String?
    let recoverable: Bool?

    var typeName: String { type.rawValue }

    func withTimestamp(_ newTsMs: Int) -> ImportProgressEvent {
        guard newTsMs != tsMs else { return self }
        return ImportProgressEvent(
            v: v,
            type: type,
            tsMs: newTsMs,
            mode: mode,
            phases: phases,
            stages: stages,
            phase: phase,
            phaseStatus: phaseStatus,
            stageStatus: stageStatus,
            stage: stage,
            headline: headline,
            detail: detail,
            fraction: fraction,
            overallFraction: overallFraction,
            metric: metric,
            cached: cached,
            durationMs: durationMs,
            reasonCode: reasonCode,
            level: level,
            message: message,
            summary: summary,
            code: code,
            details: details,
            recoverable: recoverable
        )
    }

    var structuredError: ImportStructuredError? {
        guard type == .error else { return nil }
        return ImportStructuredError(
            tsMs: tsMs,
            phase: phase ?? .prepare,
            stage: stage ?? "pipeline",
            code: code ?? "pipeline_error",
            message: message ?? "The import failed.",
            details: details,
            recoverable: recoverable ?? true
        )
    }

    private enum CodingKeys: String, CodingKey {
        case v, type, tsMs
        case mode, phases, stages
        case phase, status, stage, headline, detail
        case fraction, overallFraction, metric, cached
        case durationMs, reasonCode
        case level, message
        case summary
        case code, details, recoverable
    }

    init(
        v: Int = ImportProgressEvent.currentSchemaVersion,
        type: ImportEventType,
        tsMs: Int,
        mode: String? = nil,
        phases: [ImportPhase]? = nil,
        stages: [ImportStageSpec]? = nil,
        phase: ImportPhase? = nil,
        phaseStatus: ImportPhaseStatus? = nil,
        stageStatus: ImportStageStatus? = nil,
        stage: String? = nil,
        headline: String? = nil,
        detail: String? = nil,
        fraction: Double? = nil,
        overallFraction: Double? = nil,
        metric: ImportMetric? = nil,
        cached: Bool? = nil,
        durationMs: Int? = nil,
        reasonCode: ImportReasonCode? = nil,
        level: ImportLogLevel? = nil,
        message: String? = nil,
        summary: ImportSummary? = nil,
        code: String? = nil,
        details: String? = nil,
        recoverable: Bool? = nil
    ) {
        self.v = v
        self.type = type
        self.tsMs = tsMs
        self.mode = mode
        self.phases = phases
        self.stages = stages
        self.phase = phase
        self.phaseStatus = phaseStatus
        self.stageStatus = stageStatus
        self.stage = stage
        self.headline = headline
        self.detail = detail
        self.fraction = fraction
        self.overallFraction = overallFraction
        self.metric = metric
        self.cached = cached
        self.durationMs = durationMs
        self.reasonCode = reasonCode
        self.level = level
        self.message = message
        self.summary = summary
        self.code = code
        self.details = details
        self.recoverable = recoverable
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .v)
        guard version == Self.currentSchemaVersion else {
            throw ImportProgressProtocolError.unsupportedVersion(version)
        }
        v = version
        type = try container.decode(ImportEventType.self, forKey: .type)
        tsMs = try container.decodeIfPresent(Int.self, forKey: .tsMs) ?? 0
        mode = try container.decodeIfPresent(String.self, forKey: .mode)
        phases = try container.decodeIfPresent([ImportPhase].self, forKey: .phases)
        stages = try container.decodeIfPresent([ImportStageSpec].self, forKey: .stages)
        phase = try container.decodeIfPresent(ImportPhase.self, forKey: .phase)
        stage = try container.decodeIfPresent(String.self, forKey: .stage)
        headline = try container.decodeIfPresent(String.self, forKey: .headline)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        fraction = try container.decodeIfPresent(Double.self, forKey: .fraction)
        overallFraction = try container.decodeIfPresent(Double.self, forKey: .overallFraction)
        metric = try container.decodeIfPresent(ImportMetric.self, forKey: .metric)
        cached = try container.decodeIfPresent(Bool.self, forKey: .cached)
        durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs)
        reasonCode = (try? container.decodeIfPresent(ImportReasonCode.self, forKey: .reasonCode)) ?? nil
        level = try container.decodeIfPresent(ImportLogLevel.self, forKey: .level)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        summary = try container.decodeIfPresent(ImportSummary.self, forKey: .summary)
        code = try container.decodeIfPresent(String.self, forKey: .code)
        details = try container.decodeIfPresent(String.self, forKey: .details)
        recoverable = try container.decodeIfPresent(Bool.self, forKey: .recoverable)

        switch type {
        case .phase:
            phaseStatus = try container.decodeIfPresent(ImportPhaseStatus.self, forKey: .status)
            stageStatus = nil
        case .stage:
            phaseStatus = nil
            stageStatus = try container.decodeIfPresent(ImportStageStatus.self, forKey: .status)
        default:
            phaseStatus = nil
            stageStatus = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(v, forKey: .v)
        try container.encode(type, forKey: .type)
        try container.encode(tsMs, forKey: .tsMs)
        try container.encodeIfPresent(mode, forKey: .mode)
        try container.encodeIfPresent(phases, forKey: .phases)
        try container.encodeIfPresent(stages, forKey: .stages)
        try container.encodeIfPresent(phase, forKey: .phase)
        switch type {
        case .phase:
            try container.encodeIfPresent(phaseStatus, forKey: .status)
        case .stage:
            try container.encodeIfPresent(stageStatus, forKey: .status)
        default:
            break
        }
        try container.encodeIfPresent(stage, forKey: .stage)
        try container.encodeIfPresent(headline, forKey: .headline)
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encodeIfPresent(fraction, forKey: .fraction)
        try container.encodeIfPresent(overallFraction, forKey: .overallFraction)
        try container.encodeIfPresent(metric, forKey: .metric)
        try container.encodeIfPresent(cached, forKey: .cached)
        try container.encodeIfPresent(durationMs, forKey: .durationMs)
        try container.encodeIfPresent(reasonCode, forKey: .reasonCode)
        try container.encodeIfPresent(level, forKey: .level)
        try container.encodeIfPresent(message, forKey: .message)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encodeIfPresent(code, forKey: .code)
        try container.encodeIfPresent(details, forKey: .details)
        try container.encodeIfPresent(recoverable, forKey: .recoverable)
    }


    static func plan(
        tsMs: Int = 0,
        mode: String = "core",
        phases: [ImportPhase] = [.prepare, .read, .merge, .build],
        stages: [ImportStageSpec]
    ) -> ImportProgressEvent {
        ImportProgressEvent(type: .plan, tsMs: tsMs, mode: mode, phases: phases, stages: stages)
    }

    static func phase(
        tsMs: Int,
        phase: ImportPhase,
        status: ImportPhaseStatus,
        headline: String? = nil,
        detail: String? = nil
    ) -> ImportProgressEvent {
        ImportProgressEvent(
            type: .phase,
            tsMs: tsMs,
            phase: phase,
            phaseStatus: status,
            headline: headline,
            detail: detail
        )
    }

    static func progress(
        tsMs: Int,
        phase: ImportPhase,
        stage: String,
        fraction: Double,
        overallFraction: Double,
        metric: ImportMetric? = nil,
        cached: Bool = false
    ) -> ImportProgressEvent {
        ImportProgressEvent(
            type: .progress,
            tsMs: tsMs,
            phase: phase,
            stage: stage,
            fraction: fraction,
            overallFraction: overallFraction,
            metric: metric,
            cached: cached
        )
    }

    static func stage(
        tsMs: Int,
        stage: String,
        phase: ImportPhase,
        status: ImportStageStatus,
        durationMs: Int? = nil,
        cached: Bool? = nil,
        reasonCode: ImportReasonCode? = nil
    ) -> ImportProgressEvent {
        ImportProgressEvent(
            type: .stage,
            tsMs: tsMs,
            phase: phase,
            stageStatus: status,
            stage: stage,
            cached: cached,
            durationMs: durationMs,
            reasonCode: reasonCode
        )
    }

    static func log(
        tsMs: Int,
        level: ImportLogLevel = .info,
        stage: String? = nil,
        message: String
    ) -> ImportProgressEvent {
        ImportProgressEvent(type: .log, tsMs: tsMs, stage: stage, level: level, message: message)
    }

    static func complete(
        tsMs: Int,
        summary: ImportSummary
    ) -> ImportProgressEvent {
        ImportProgressEvent(type: .complete, tsMs: tsMs, summary: summary)
    }

    static func error(
        tsMs: Int,
        phase: ImportPhase,
        stage: String? = nil,
        code: String,
        message: String,
        details: String = "",
        recoverable: Bool = true
    ) -> ImportProgressEvent {
        ImportProgressEvent(
            type: .error,
            tsMs: tsMs,
            phase: phase,
            stage: stage,
            message: message,
            code: code,
            details: details,
            recoverable: recoverable
        )
    }


    func encodedLine() throws -> String {
        let encoder = JSONEncoder()
        let data = try encoder.encode(self)
        guard let line = String(data: data, encoding: .utf8) else {
            throw ImportProgressProtocolError.malformedJSON("Could not encode UTF-8 JSON line")
        }
        return line
    }

    /// Decodes a single UTF-8 JSONL line into an `ImportProgressEvent`, validating schema version `v == 1`.
    static func decodeLine(_ line: String) throws -> ImportProgressEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw ImportProgressProtocolError.malformedJSON("Empty progress line")
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(ImportProgressEvent.self, from: data)
        } catch let error as ImportProgressProtocolError {
            throw error
        } catch {
            throw ImportProgressProtocolError.malformedJSON(error.localizedDescription)
        }
    }
}
