import Foundation

// MARK: - Shared progress JSONL contract (schemaVersion 1)

enum ImportPhase: String, Codable, Equatable, Sendable, CaseIterable {
    case select
    case prepare
    case read
    case merge
    case build
    case ready
}

struct ImportStageInfo: Codable, Equatable, Sendable {
    let id: String
    let phase: ImportPhase
    let title: String
    let tier: String
    let optional: Bool
    let enabled: Bool
}

struct ImportPlan: Codable, Equatable, Sendable {
    let tsMs: Int
    let mode: String
    let phases: [ImportPhase]
    let stages: [ImportStageInfo]
}

struct ImportPhaseEvent: Codable, Equatable, Sendable {
    let tsMs: Int
    let phase: ImportPhase
    let status: String
    let headline: String
    let detail: String
}

struct ImportProgressMetric: Codable, Equatable, Sendable {
    let label: String
    let value: Int
    let total: Int?
}

struct ImportProgressTick: Codable, Equatable, Sendable {
    let tsMs: Int
    let phase: ImportPhase
    let stage: String
    let fraction: Double
    let overallFraction: Double
    let metric: ImportProgressMetric?
    let cached: Bool
}

struct ImportStageEvent: Codable, Equatable, Sendable {
    let tsMs: Int
    let stage: String
    let phase: ImportPhase
    let status: String
    let durationMs: Int?
    let cached: Bool?
    let reasonCode: String?

    var isStarted: Bool { status == "started" }
    var isDone: Bool { status == "done" }
    var isSkipped: Bool { status == "skipped" }
    var isFailed: Bool { status == "failed" }
}

struct ImportLogEvent: Codable, Equatable, Sendable {
    let tsMs: Int
    let level: String
    let stage: String
    let message: String
}

struct ImportCompletionSummary: Codable, Equatable, Sendable {
    let totalMilliseconds: Int
    let totalHours: Double
    let distinctArtists: Int
    let distinctSongs: Int
    let distinctDays: Int
    let startDate: String?
    let endDate: String?
    let cacheHits: Int
    let skippedStages: [String]
    let disabledWipStages: [String]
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

enum ImportProgressEvent: Codable, Equatable, Sendable {
    case plan(ImportPlan)
    case phase(ImportPhaseEvent)
    case progress(ImportProgressTick)
    case stage(ImportStageEvent)
    case log(ImportLogEvent)
    case complete(ImportCompletionSummary)
    case error(ImportStructuredError)

    var typeName: String {
        switch self {
        case .plan: return "plan"
        case .phase: return "phase"
        case .progress: return "progress"
        case .stage: return "stage"
        case .log: return "log"
        case .complete: return "complete"
        case .error: return "error"
        }
    }

    var tsMs: Int {
        switch self {
        case .plan(let payload): return payload.tsMs
        case .phase(let payload): return payload.tsMs
        case .progress(let payload): return payload.tsMs
        case .stage(let payload): return payload.tsMs
        case .log(let payload): return payload.tsMs
        case .complete: return 0
        case .error(let payload): return payload.tsMs
        }
    }

    private enum CodingKeys: String, CodingKey {
        case v, type, tsMs
        case mode, phases, stages
        case phase, status, headline, detail
        case stage, fraction, overallFraction, metric, cached
        case durationMs, reasonCode
        case level, message
        case summary
        case code, details, recoverable
    }

    private enum PayloadKeys: String, CodingKey {
        case label, value, total
        case totalMilliseconds, totalHours, distinctArtists, distinctSongs, distinctDays
        case startDate, endDate, cacheHits, skippedStages, disabledWipStages
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .v)
        guard version == 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .v, in: container,
                debugDescription: "Unsupported import progress schema version \(version)"
            )
        }
        let type = try container.decode(String.self, forKey: .type)
        let tsMs = try container.decodeIfPresent(Int.self, forKey: .tsMs) ?? 0
        switch type {
        case "plan":
            self = .plan(ImportPlan(
                tsMs: tsMs,
                mode: try container.decode(String.self, forKey: .mode),
                phases: try container.decode([ImportPhase].self, forKey: .phases),
                stages: try container.decode([ImportStageInfo].self, forKey: .stages)
            ))
        case "phase":
            self = .phase(ImportPhaseEvent(
                tsMs: tsMs,
                phase: try container.decode(ImportPhase.self, forKey: .phase),
                status: try container.decode(String.self, forKey: .status),
                headline: try container.decode(String.self, forKey: .headline),
                detail: try container.decode(String.self, forKey: .detail)
            ))
        case "progress":
            self = .progress(ImportProgressTick(
                tsMs: tsMs,
                phase: try container.decode(ImportPhase.self, forKey: .phase),
                stage: try container.decode(String.self, forKey: .stage),
                fraction: try container.decode(Double.self, forKey: .fraction),
                overallFraction: try container.decode(Double.self, forKey: .overallFraction),
                metric: try container.decodeIfPresent(ImportProgressMetric.self, forKey: .metric),
                cached: try container.decodeIfPresent(Bool.self, forKey: .cached) ?? false
            ))
        case "stage":
            self = .stage(ImportStageEvent(
                tsMs: tsMs,
                stage: try container.decode(String.self, forKey: .stage),
                phase: try container.decode(ImportPhase.self, forKey: .phase),
                status: try container.decode(String.self, forKey: .status),
                durationMs: try container.decodeIfPresent(Int.self, forKey: .durationMs),
                cached: try container.decodeIfPresent(Bool.self, forKey: .cached),
                reasonCode: try container.decodeIfPresent(String.self, forKey: .reasonCode)
            ))
        case "log":
            self = .log(ImportLogEvent(
                tsMs: tsMs,
                level: try container.decode(String.self, forKey: .level),
                stage: try container.decode(String.self, forKey: .stage),
                message: try container.decode(String.self, forKey: .message)
            ))
        case "complete":
            let summary = try container.decode(ImportCompletionSummary.self, forKey: .summary)
            self = .complete(summary)
        case "error":
            self = .error(ImportStructuredError(
                tsMs: tsMs,
                phase: try container.decode(ImportPhase.self, forKey: .phase),
                stage: try container.decode(String.self, forKey: .stage),
                code: try container.decode(String.self, forKey: .code),
                message: try container.decode(String.self, forKey: .message),
                details: try container.decodeIfPresent(String.self, forKey: .details),
                recoverable: try container.decodeIfPresent(Bool.self, forKey: .recoverable) ?? true
            ))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container,
                debugDescription: "Unknown import progress event type: \(type)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(1, forKey: .v)
        try container.encode(typeName, forKey: .type)
        try container.encode(tsMs, forKey: .tsMs)
        switch self {
        case .plan(let payload):
            try container.encode(payload.mode, forKey: .mode)
            try container.encode(payload.phases, forKey: .phases)
            try container.encode(payload.stages, forKey: .stages)
        case .phase(let payload):
            try container.encode(payload.phase, forKey: .phase)
            try container.encode(payload.status, forKey: .status)
            try container.encode(payload.headline, forKey: .headline)
            try container.encode(payload.detail, forKey: .detail)
        case .progress(let payload):
            try container.encode(payload.phase, forKey: .phase)
            try container.encode(payload.stage, forKey: .stage)
            try container.encode(payload.fraction, forKey: .fraction)
            try container.encode(payload.overallFraction, forKey: .overallFraction)
            try container.encodeIfPresent(payload.metric, forKey: .metric)
            try container.encode(payload.cached, forKey: .cached)
        case .stage(let payload):
            try container.encode(payload.stage, forKey: .stage)
            try container.encode(payload.phase, forKey: .phase)
            try container.encode(payload.status, forKey: .status)
            try container.encodeIfPresent(payload.durationMs, forKey: .durationMs)
            try container.encodeIfPresent(payload.cached, forKey: .cached)
            try container.encodeIfPresent(payload.reasonCode, forKey: .reasonCode)
        case .log(let payload):
            try container.encode(payload.level, forKey: .level)
            try container.encode(payload.stage, forKey: .stage)
            try container.encode(payload.message, forKey: .message)
        case .complete(let summary):
            try container.encode(summary, forKey: .summary)
        case .error(let payload):
            try container.encode(payload.phase, forKey: .phase)
            try container.encode(payload.stage, forKey: .stage)
            try container.encode(payload.code, forKey: .code)
            try container.encode(payload.message, forKey: .message)
            try container.encodeIfPresent(payload.details, forKey: .details)
            try container.encode(payload.recoverable, forKey: .recoverable)
        }
    }
}

// MARK: - Export inspection

struct ExportFolderInspection: Codable, Equatable, Sendable {
    let isArchive: Bool
    let foundFiles: [String]
    let missingRequiredFiles: [String]
    let optionalFilesPresent: [String]
    let missingOptionalFiles: [String]
    let message: String

    var isValid: Bool { missingRequiredFiles.isEmpty }

    enum CodingKeys: String, CodingKey {
        case isArchive, foundFiles, missingRequiredFiles
        case optionalFilesPresent, missingOptionalFiles, message
    }
}
