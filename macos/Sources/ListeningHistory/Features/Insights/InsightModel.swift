import Foundation

/// Pure presentation helpers for the Replay archive and insight ranking.
enum InsightPresentation {
    static let replayCommand = "just replay"

    static func periodTitle(for key: String) -> String {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 1, key.count == 4, Int(key) != nil { return key }
        if parts.count == 2, key.count == 7, Int(parts[0]) != nil, let month = Int(parts[1]),
           (1...12).contains(month) {
            return "\(CivilDate.monthNames[month - 1]) \(parts[0])"
        }
        return key
    }

    static func calendarDayCount(for period: ReplayPeriod) -> Int? {
        guard let first = CivilDate.parseISO(period.firstDay),
              let last = CivilDate.parseISO(period.lastDay),
              last.dayNumber >= first.dayNumber else { return nil }
        return last.dayNumber - first.dayNumber + 1
    }

    static func rangeLabel(for period: ReplayPeriod) -> String {
        guard let first = CivilDate.parseISO(period.firstDay),
              let last = CivilDate.parseISO(period.lastDay),
              last.dayNumber >= first.dayNumber else {
            return "\(period.firstDay) – \(period.lastDay)"
        }
        return TimeRange.rangeLabel(start: first, end: last)
    }

    static func formattedDate(_ iso: String) -> String {
        CivilDate.parseISO(iso)?.monthDayYear ?? iso
    }

    static func rankedInsights(_ all: [ListeningInsight], periodKey: String?) -> [ListeningInsight] {
        guard let periodKey else { return [] }
        return all
            .filter { $0.period == periodKey }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.id < rhs.id
            }
    }

    static func kindLabel(_ kind: String) -> String {
        let trimmed = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Insight" }
        return trimmed
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    /// Robust singular/plural helper shared by insight headings. Counts of
    /// zero always take the plural form ("0 signals").
    static func pluralized(_ count: Int, singular: String, plural: String? = nil) -> String {
        let noun = count == 1 ? singular : (plural ?? singular + "s")
        return "\(count) \(noun)"
    }

    static func sectionCountText(displayed: Int, total: Int, filterName: String?, title: String) -> String {
        if let filterName {
            let noun = total == 1 ? "signal" : "signals"
            return "\(displayed) of \(total) \(filterName.lowercased()) \(noun) for \(title)"
        }
        return "\(pluralized(displayed, singular: "signal", plural: "signals")) for \(title)"
    }

    static func sourceSummary(sourcePath: String?, through: String, insightCount: Int) -> String {
        let archiveName = "replay.json"
        let insightName = "insights.json"
        let throughText = formattedDate(through)
        let entries = "\(formattedInteger(insightCount)) \(insightCount == 1 ? "insight" : "insights")"
        if let sourcePath, URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" {
            return "Source · \(archiveName) + \(insightName) beside dashboard.json · through \(throughText) · \(entries)"
        }
        return "Source · \(archiveName) + \(insightName) · through \(throughText) · \(entries)"
    }

    static func formattedInteger(_ value: Int) -> String {
        FormatSupport.groupedInteger(value)
    }

    static func isYearKey(_ key: String) -> Bool {
        key.count == 4 && Int(key) != nil
    }

    static func activeDayFraction(for period: ReplayPeriod) -> Double {
        let calendarDays = max(1, calendarDayCount(for: period) ?? max(period.activeDays, 1))
        return min(1, max(0, Double(max(0, period.activeDays)) / Double(calendarDays)))
    }

    static func coverageNote(for period: ReplayPeriod) -> String {
        let calendarDays = max(1, calendarDayCount(for: period) ?? max(period.activeDays, 1))
        let pct = Int((activeDayFraction(for: period) * 100).rounded())
        let gapDays = max(0, calendarDays - max(0, period.activeDays))
        if period.partial {
            if gapDays == 0 {
                return "Every day in span recorded"
            }
            return "\(pct)% active · \(formattedInteger(gapDays)) \(gapDays == 1 ? "day" : "days") without records"
        }
        if pct < 50 {
            return "Sparse coverage · \(pct)% active (\(formattedInteger(gapDays)) unrecorded \(gapDays == 1 ? "day" : "days"))"
        }
        if gapDays == 0 {
            return "Complete coverage · every calendar day recorded"
        }
        return "\(pct)% active · \(formattedInteger(gapDays)) \(gapDays == 1 ? "day" : "days") without records"
    }

    /// Deduplicates redundant verbatim "partial month"/"partial year" markers from card-level
    /// comparison pills when the period's coverage card already displays the "Partial" badge.
    static func displayComparison(_ raw: String?, periodIsPartial: Bool) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard periodIsPartial else { return trimmed }

        let parts = trimmed
            .split(separator: "|", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }

        let redundant: Set<String> = ["partial", "partial month", "partial year", "partial period"]
        let kept = parts.filter { !redundant.contains($0.lowercased()) }
        guard kept.count != parts.count else { return trimmed }
        guard !kept.isEmpty else { return nil }

        let joined = kept.joined(separator: " · ")
        if joined.lowercased().contains("provisional") { return joined }
        return "\(joined) · provisional"
    }

    /// Tightens redundant "Partial month through ..." wording in evidence text when the
    /// coverage card already carries the "Partial" badge, preserving all dates and facts.
    static func displayEvidence(_ raw: String, periodIsPartial: Bool) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard periodIsPartial else { return trimmed }
        var result = trimmed
        for prefix in ["Partial month through ", "Partial year through ", "Partial period through "] {
            if result.lowercased().hasPrefix(prefix.lowercased()) {
                let remainder = result.dropFirst(prefix.count)
                result = "Through \(remainder)"
                break
            }
        }
        for mid in ["; partial month through ", "; partial year through ", ". Partial month through ", ". Partial year through "] {
            if let range = result.range(of: mid, options: .caseInsensitive) {
                let replacement = mid.hasPrefix(";") ? "; through " : ". Through "
                result.replaceSubrange(range, with: replacement)
            }
        }
        return result
    }

    static func availableKinds(in insights: [ListeningInsight]) -> [String] {
        var counts: [String: Int] = [:]
        for item in insights {
            let key = item.kind.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            counts[key, default: 0] += 1
        }
        return counts.keys.sorted { lhs, rhs in
            if counts[lhs] != counts[rhs] { return counts[lhs]! > counts[rhs]! }
            return kindLabel(lhs) < kindLabel(rhs)
        }
    }

    /// Preserve archive ranking within each topic, including older kind names.
    static func highlights(_ ranked: [ListeningInsight]) -> [ListeningInsight] {
        let topics: [[String]] = [
            ["artist_rank_change", "artist_momentum"],
            ["rotation"],
            ["weekday_rhythm", "daily_rhythm"],
            ["year_over_year", "volume_comparison"],
            ["artist_dominance", "top_five_share"],
            ["breadth", "genre_shift"],
            ["streak_record", "streak", "daily_consistency"],
        ]
        var result: [ListeningInsight] = []
        for topic in topics {
            if let item = ranked.first(where: {
                topic.contains($0.kind.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "-", with: "_"))
            }) {
                result.append(item)
                if result.count == 4 { break }
            }
        }
        return result
    }

    static func filterInsights(_ ranked: [ListeningInsight], kind: String?) -> [ListeningInsight] {
        guard let kind, !kind.isEmpty else { return ranked }
        return ranked.filter { $0.kind.trimmingCharacters(in: .whitespacesAndNewlines) == kind }
    }

    /// Finds the nearest period (preferring newer on ties) that has at least one insight.
    static func nearestPeriodWithInsights(from currentKey: String?, in orderedPeriods: [ReplayPeriod], insights: [ListeningInsight]) -> ReplayPeriod? {
        let populated = Set(insights.map(\.period))
        guard !populated.isEmpty else { return nil }
        guard let currentKey, let currentIndex = orderedPeriods.firstIndex(where: { $0.key == currentKey }) else {
            return orderedPeriods.last { populated.contains($0.key) }
        }
        return orderedPeriods.enumerated()
            .filter { $0.element.key != currentKey && populated.contains($0.element.key) }
            .min { lhs, rhs in
                let dl = abs(lhs.offset - currentIndex)
                let dr = abs(rhs.offset - currentIndex)
                if dl != dr { return dl < dr }
                return lhs.offset > rhs.offset
            }?.element
    }
}

struct InsightCoverage: Equatable {
    let periodTitle: String
    let rangeText: String
    let recordedText: String
    let activeDaysText: String
    let activeDaysCaption: String
    let activeFraction: Double
    let coverageNote: String
    let playsText: String
    let artistsText: String
    let songsText: String
    let isPartial: Bool

    init(period: ReplayPeriod) {
        periodTitle = InsightPresentation.periodTitle(for: period.key)
        rangeText = InsightPresentation.rangeLabel(for: period)
        recordedText = FormatSupport.formatDuration(milliseconds: period.milliseconds)
        let calendarDays = InsightPresentation.calendarDayCount(for: period) ?? max(period.activeDays, 1)
        activeDaysText = "\(period.activeDays) / \(calendarDays)"
        activeDaysCaption = period.partial ? "Active days · partial" : "Active days"
        activeFraction = InsightPresentation.activeDayFraction(for: period)
        coverageNote = InsightPresentation.coverageNote(for: period)
        playsText = InsightPresentation.formattedInteger(period.plays)
        artistsText = InsightPresentation.formattedInteger(period.artistCount)
        songsText = InsightPresentation.formattedInteger(period.songCount)
        isPartial = period.partial
    }
}

// MARK: - Structured insight presentation payload

/// Optional, additive human-facing payload emitted by `analysis/insights.py`.
/// All properties are optional so older or partially populated archives decode.
struct InsightPresentationPayload: Codable, Equatable, Sendable {
    let version: Int?
    let kicker: String?
    let statement: String?
    let context: String?
    let delta: InsightDelta?
    let stat: InsightStat?
    let comparison: InsightComparison?
    let metrics: [InsightMetric]?
    let visual: InsightVisual?
    let drivers: [String]?
    let artists: InsightArtistComparison?

    static let supportedVersion = 1

    /// Clamps values, trims text and drops malformed pieces. Returns nil when
    /// the payload version is unsupported or no human content survives.
    func sanitized() -> InsightPresentationPayload? {
        guard version == Self.supportedVersion else { return nil }
        func clean(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  HandoffContract.isCleanText(trimmed) else { return nil }
            return trimmed
        }
        let kicker = clean(self.kicker)
        let statement = clean(self.statement)
        let context = clean(self.context)
        let delta = self.delta?.sanitized()
        let stat = self.stat?.sanitized()
        let comparison = self.comparison?.sanitized()
        let metrics = self.metrics?.compactMap { $0.sanitized() }.prefix(5).map { $0 }
        let drivers = self.drivers?.compactMap { clean($0) }.prefix(3).map { $0 }
        let artists = self.artists?.sanitized()
        let visual = self.visual?.sanitized()
        guard statement != nil || delta != nil || stat != nil || comparison != nil
            || !(metrics ?? []).isEmpty || visual != nil || !(drivers ?? []).isEmpty
            || !(artists?.movers ?? []).isEmpty else { return nil }
        return InsightPresentationPayload(
            version: Self.supportedVersion,
            kicker: kicker,
            statement: statement,
            context: context,
            delta: delta,
            stat: stat,
            comparison: comparison,
            metrics: metrics,
            visual: visual,
            drivers: drivers,
            artists: artists
        )
    }
}

struct InsightDelta: Codable, Equatable, Sendable {
    let text: String?
    let direction: String?
    let caption: String?

    func sanitized() -> InsightDelta? {
        guard let text = Self.clean(text) else { return nil }
        let direction = InsightPresentationPayload.normalizedDirection(self.direction)
        return InsightDelta(text: text, direction: direction, caption: Self.clean(caption))
    }

    static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              HandoffContract.isCleanText(trimmed) else { return nil }
        return trimmed
    }
}

struct InsightStat: Codable, Equatable, Sendable {
    let value: String?
    let label: String?
    let caption: String?

    func sanitized() -> InsightStat? {
        guard let label = Self.clean(label) else { return nil }
        guard let value = Self.clean(value) else { return nil }
        return InsightStat(value: value, label: label, caption: Self.clean(caption))
    }

    private static func clean(_ value: String?) -> String? { InsightDelta.clean(value) }
}

struct InsightComparison: Codable, Equatable, Sendable {
    struct Side: Codable, Equatable, Sendable {
        let label: String?
        let value: Double?
        let valueText: String?
    }

    let unit: String?
    let current: Side?
    let prior: Side?

    func sanitized() -> InsightComparison? {
        guard let current = current?.sanitized(), let prior = prior?.sanitized() else { return nil }
        return InsightComparison(unit: Self.clean(unit), current: current, prior: prior)
    }

    private static func clean(_ value: String?) -> String? { InsightDelta.clean(value) }
}

extension InsightComparison.Side {
    func sanitized() -> InsightComparison.Side? {
        guard let label = InsightDelta.clean(label), let valueText = InsightDelta.clean(valueText) else { return nil }
        let safeValue = value.flatMap { $0.isFinite ? max(0, $0) : nil }
        return InsightComparison.Side(label: label, value: safeValue, valueText: valueText)
    }
}

struct InsightMetric: Codable, Equatable, Sendable {
    let label: String?
    let value: String?
    let caption: String?
    let deltaText: String?
    let direction: String?

    func sanitized() -> InsightMetric? {
        guard let label = InsightDelta.clean(label), let value = InsightDelta.clean(value) else { return nil }
        return InsightMetric(
            label: label,
            value: value,
            caption: InsightDelta.clean(caption),
            deltaText: InsightDelta.clean(deltaText),
            direction: direction.map { InsightPresentationPayload.normalizedDirection($0) }
        )
    }
}

struct InsightVisualBar: Codable, Equatable, Sendable {
    let label: String?
    let valueText: String?
    let fraction: Double?
    let detail: String?
    let emphasis: Bool?

    func sanitized() -> InsightVisualBar? {
        guard let label = InsightDelta.clean(label) else { return nil }
        let safeFraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        return InsightVisualBar(
            label: label,
            valueText: InsightDelta.clean(valueText),
            fraction: safeFraction,
            detail: InsightDelta.clean(detail),
            emphasis: emphasis
        )
    }
}

struct InsightVisualSegment: Codable, Equatable, Sendable {
    let label: String?
    let valueText: String?
    let fraction: Double?
    let detail: String?
    let emphasis: Bool?
    let tone: String?

    func sanitized() -> InsightVisualSegment? {
        guard let label = InsightDelta.clean(label) else { return nil }
        let safeFraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        return InsightVisualSegment(
            label: label,
            valueText: InsightDelta.clean(valueText),
            fraction: safeFraction,
            detail: InsightDelta.clean(detail),
            emphasis: emphasis,
            tone: InsightDelta.clean(tone)
        )
    }
}

struct InsightVisualDay: Codable, Equatable, Sendable {
    let label: String?
    let valueText: String?
    let fraction: Double?
    let emphasis: Bool?
    let tone: String?

    func sanitized() -> InsightVisualDay? {
        guard let label = InsightDelta.clean(label) else { return nil }
        let safeFraction = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        return InsightVisualDay(
            label: label,
            valueText: InsightDelta.clean(valueText),
            fraction: safeFraction,
            emphasis: emphasis,
            tone: InsightDelta.clean(tone)
        )
    }
}

struct InsightVisualMovement: Codable, Equatable, Sendable {
    let label: String?
    let fromText: String?
    let toText: String?
    let direction: String?
    let detail: String?

    func sanitized() -> InsightVisualMovement? {
        guard let label = InsightDelta.clean(label),
              let fromText = InsightDelta.clean(fromText),
              let toText = InsightDelta.clean(toText) else { return nil }
        return InsightVisualMovement(
            label: label,
            fromText: fromText,
            toText: toText,
            direction: InsightPresentationPayload.normalizedDirection(direction),
            detail: InsightDelta.clean(detail)
        )
    }
}

struct InsightVisual: Codable, Equatable, Sendable {
    let type: String?
    let caption: String?
    let legend: String?
    let bars: [InsightVisualBar]?
    let segments: [InsightVisualSegment]?
    let days: [InsightVisualDay]?
    let rows: [InsightVisualMovement]?

    func sanitized() -> InsightVisual? {
        let cleanType = InsightDelta.clean(type)?.lowercased()
        let bars = self.bars?.compactMap { $0.sanitized() }.prefix(8).map { $0 }
        let segments = self.segments?.compactMap { $0.sanitized() }.prefix(12).map { $0 }
        let days = self.days?.compactMap { $0.sanitized() }.prefix(31).map { $0 }
        let rows = self.rows?.compactMap { $0.sanitized() }.prefix(6).map { $0 }
        guard let cleanType else { return nil }
        switch cleanType {
        case "comparison":
            return InsightVisual(type: cleanType, caption: InsightDelta.clean(caption), legend: InsightDelta.clean(legend), bars: nil, segments: nil, days: nil, rows: nil)
        case "bars":
            guard !(bars ?? []).isEmpty else { return nil }
            return InsightVisual(type: cleanType, caption: InsightDelta.clean(caption), legend: InsightDelta.clean(legend), bars: bars, segments: nil, days: nil, rows: nil)
        case "share":
            guard !(segments ?? []).isEmpty else { return nil }
            return InsightVisual(type: cleanType, caption: InsightDelta.clean(caption), legend: InsightDelta.clean(legend), bars: nil, segments: segments, days: nil, rows: nil)
        case "day_strip":
            guard !(days ?? []).isEmpty else { return nil }
            return InsightVisual(type: cleanType, caption: InsightDelta.clean(caption), legend: InsightDelta.clean(legend), bars: nil, segments: nil, days: days, rows: nil)
        case "movement":
            guard !(rows ?? []).isEmpty else { return nil }
            return InsightVisual(type: cleanType, caption: InsightDelta.clean(caption), legend: InsightDelta.clean(legend), bars: nil, segments: nil, days: nil, rows: rows)
        default:
            return nil
        }
    }
}

struct InsightArtistMover: Codable, Equatable, Sendable {
    let name: String?
    let status: String?
    let priorRank: Int?
    let currentRank: Int?
    let priorShare: Double?
    let currentShare: Double?
    let shareDeltaPct: Double?
    let direction: String?
    let rankText: String?
    let shareText: String?
    let timeText: String?
    let deltaText: String?

    func sanitized() -> InsightArtistMover? {
        guard let name = InsightDelta.clean(name) else { return nil }
        let status = InsightDelta.clean(self.status)?.lowercased() ?? "steady"
        func share(_ value: Double?) -> Double? {
            guard let value, value.isFinite else { return nil }
            return min(1, max(0, value))
        }
        let delta = shareDeltaPct.flatMap { $0.isFinite ? $0 : nil }
        return InsightArtistMover(
            name: name,
            status: ["top", "up", "down", "new", "dropped", "steady"].contains(status) ? status : "steady",
            priorRank: priorRank.flatMap { $0 > 0 ? $0 : nil },
            currentRank: currentRank.flatMap { $0 > 0 ? $0 : nil },
            priorShare: share(priorShare),
            currentShare: share(currentShare),
            shareDeltaPct: delta,
            direction: InsightPresentationPayload.normalizedDirection(direction),
            rankText: InsightDelta.clean(rankText),
            shareText: InsightDelta.clean(shareText),
            timeText: InsightDelta.clean(timeText),
            deltaText: InsightDelta.clean(deltaText)
        )
    }
}

struct InsightArtistComparison: Codable, Equatable, Sendable {
    let title: String?
    let subtitle: String?
    let movers: [InsightArtistMover]?
    let comparedCount: Int?
    let capped: Bool?

    func sanitized() -> InsightArtistComparison? {
        let movers = self.movers?.compactMap { $0.sanitized() }.prefix(6).map { $0 }
        guard let movers, !movers.isEmpty else { return nil }
        return InsightArtistComparison(
            title: InsightDelta.clean(title) ?? "Artist comparison",
            subtitle: InsightDelta.clean(subtitle),
            movers: movers,
            comparedCount: comparedCount.flatMap { $0 >= 0 ? $0 : nil },
            capped: capped
        )
    }
}

extension InsightPresentationPayload {
    static func normalizedDirection(_ raw: String?) -> String {
        switch raw?.lowercased() {
        case "up": return "up"
        case "down": return "down"
        default: return "flat"
        }
    }
}

// MARK: - Human presentation helpers

extension InsightPresentation {
    /// Human confidence cue shown instead of the raw ranking score.
    static func signalLabel(for score: Double) -> String {
        guard score.isFinite else { return "Subtle signal" }
        if score >= 75 { return "Strong signal" }
        if score >= 55 { return "Clear signal" }
        if score >= 35 { return "Steady signal" }
        return "Subtle signal"
    }

    static func signalExplanation(for score: Double) -> String {
        let base: String
        switch signalLabel(for: score) {
        case "Strong signal":
            base = "This pattern ranks near the top for how large and well-supported it is."
        case "Clear signal":
            base = "This pattern has solid support and a noticeable effect in your history."
        case "Steady signal":
            base = "This pattern is consistent, though smaller or less pronounced than the top signals."
        default:
            base = "This pattern is a quieter detail compared with the strongest signals."
        }
        return "\(base) Cards are ordered by this signal strength within the period. No listening data leaves this Mac."
    }

    static func signalSymbolName(for score: Double) -> String {
        switch signalLabel(for: score) {
        case "Strong signal": return "bolt.fill"
        case "Clear signal": return "circle.fill"
        case "Steady signal": return "circle.lefthalf.filled"
        default: return "circle"
        }
    }

    static func kindSymbolName(_ kind: String) -> String {
        switch kind.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "volume_comparison", "year_over_year": return "arrow.left.arrow.right"
        case "artist_dominance": return "crown"
        case "artist_rank_change": return "arrow.up.right"
        case "top_five_share": return "chart.pie"
        case "breadth": return "square.grid.2x2"
        case "rotation": return "arrow.triangle.2.circlepath"
        case "peak_month": return "calendar"
        case "active_day_intensity": return "clock"
        case "streak", "streak_record": return "flame"
        case "volume_record": return "trophy"
        case "weekday_rhythm": return "calendar.day.timeline.left"
        case "daily_consistency": return "waveform.path.ecg"
        default: return "sparkles"
        }
    }

    /// Plain-language methodology for the "How this is derived" disclosure.
    static func methodologyText(for kind: String) -> String {
        switch kind.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "volume_comparison":
            return "Compares listening time in the current window with the same calendar cutoff in the prior period, using recorded daily totals. A partial prior period is never used as a baseline."
        case "year_over_year":
            return "Compares the same calendar month one year apart over an equal day cutoff, using recorded daily totals. Both sides cover the same number of calendar days."
        case "artist_dominance":
            return "Share of the period's reported listening time attributed to the top-ranked retained artist. The share denominator is the full period total."
        case "artist_rank_change":
            return "Ranks retained artists by recorded listening time in each complete period, then compares positions inside the top 10. Only movements of two or more places are highlighted."
        case "top_five_share":
            return "Adds the listening time of the top five ranked artists and divides it by the period's reported total listening time."
        case "breadth":
            return "Divides the period's distinct artist and song counts by its active listening days."
        case "rotation":
            return "Compares the top 10 ranked songs in two consecutive complete periods and counts how many songs were not in the prior top list."
        case "peak_month":
            return "Finds the highest-volume month in the year from recorded daily rows. Months without daily rows are not ranked; ties go to the earlier month."
        case "active_day_intensity":
            return "Divides total listening time by active listening days rather than calendar days, then reports plays and average play length."
        case "streak":
            return "Finds the longest run of consecutive calendar days with recorded listening inside the period."
        case "weekday_rhythm":
            return "Splits recorded daily listening time between weekends and weekdays, then finds the highest-volume day of the week."
        case "daily_consistency":
            return "Measures how far active-day listening totals spread around their average using the coefficient of variation."
        case "volume_record":
            return "Compares the period's listening time with the best of the immediately preceding consecutive complete periods. Partial or missing periods are excluded."
        case "streak_record":
            return "Compares the period's longest streak with preceding consecutive complete periods. Partial or missing periods are excluded."
        default:
            return "Derived from recorded listening history and ranked against other patterns from the same period."
        }
    }

    static func directionSymbolName(_ direction: String?) -> String {
        switch InsightPresentationPayload.normalizedDirection(direction) {
        case "up": return "arrow.up.right"
        case "down": return "arrow.down.right"
        default: return "arrow.right"
        }
    }

    static func directionAccessibilityLabel(_ direction: String?) -> String {
        switch InsightPresentationPayload.normalizedDirection(direction) {
        case "up": return "up"
        case "down": return "down"
        default: return "flat"
        }
    }

    static func metricRows(_ metrics: [InsightMetric]) -> [[InsightMetric]] {
        if metrics.count <= 4 { return metrics.isEmpty ? [] : [metrics] }
        return [Array(metrics.prefix(3)), Array(metrics.dropFirst(3).prefix(2))]
    }

    /// Converts legacy `key=value; ...` evidence into labeled human lines so
    /// technical archives never show raw camelCase tokens in the card chrome.
    static func humanizedEvidence(_ raw: String) -> String {
        let labels: [String: String] = [
            "currentMs": "Current listening", "priorMs": "Prior listening",
            "changePct": "Change", "currentActiveDays": "Current active days",
            "priorActiveDays": "Prior active days", "currentPlays": "Current plays",
            "priorPlays": "Prior plays", "windowDays": "Matched window days",
            "priorWindowDays": "Prior window days", "priorCutoff": "Prior cutoff",
            "yearsApart": "Years apart", "priorPeriod": "Prior period",
            "topFiveMs": "Top five listening", "periodMs": "Period total",
            "sharePct": "Share", "topEntries": "Top entries", "listedArtists": "Listed artists",
            "artistCount": "Artists counted", "topNames": "Top names", "topArtistMs": "Top artist listening",
            "tie": "Tie", "totalMs": "Total listening", "activeDays": "Active days",
            "msPerActiveDay": "Listening per active day", "hoursPerActiveDay": "Hours per active day",
            "plays": "Plays", "playsPerActiveDay": "Plays per active day",
            "priorRank": "Prior rank", "currentRank": "Current rank", "rankDelta": "Rank change",
            "absRankDelta": "Places moved", "currentArtistMs": "Current artist listening",
            "peakMonth": "Peak month", "peakMs": "Peak month listening",
            "dailyObservedMs": "Observed daily total", "observedMonths": "Observed months",
            "peakActiveDays": "Peak month active days", "streakDays": "Streak days",
            "streakStart": "Streak start", "streakEnd": "Streak end",
            "datesValid": "Dates valid", "touchesBoundary": "Touches boundary",
            "topN": "Top list size", "entered": "New entries", "retained": "Retained",
            "turnoverPct": "Turnover", "currentListed": "Current listed", "priorListed": "Prior listed",
            "previousBestMs": "Previous best", "previousBestPeriod": "Previous best period",
            "marginPct": "Margin", "chainStart": "History starts", "priorCompletePeriods": "Prior complete periods",
            "granularity": "Period size", "currentStreakDays": "Current streak",
            "previousBestStreakDays": "Previous best streak", "marginDays": "Streak gain",
            "weekendMs": "Weekend listening", "weekdayMs": "Weekday listening",
            "weekendSharePct": "Weekend share",
            "weekdaySharePct": "Weekday share", "weekendActiveDays": "Weekend active days",
            "weekdayActiveDays": "Weekday active days", "weekendActiveSharePct": "Weekend active-day share",
            "observedDays": "Observed days", "peakWeekday": "Peak day", "peakWeekdayMs": "Peak day listening",
            "peakWeekdaySharePct": "Peak day share", "observedActiveDays": "Observed active days",
            "reportedActiveDays": "Reported active days", "meanActiveDayMs": "Mean active day",
            "stdDevMs": "Variation", "coefficientOfVariationPct": "Variation",
            "minActiveDayMs": "Lightest day", "maxActiveDayMs": "Heaviest day", "classification": "Rhythm"
        ]
        var parts: [String] = []
        for token in raw.split(separator: ";") {
            let piece = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let split = piece.firstIndex(of: "=") else { continue }
            let key = String(piece[..<split]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(piece[piece.index(after: split)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let label = labels[key], !value.isEmpty, value != "null" else { continue }
            var display = value
            if key.hasSuffix("Pct"), key != "marginPct", key != "turnoverPct", key != "changePct", key != "coefficientOfVariationPct" {
                display = value.hasSuffix("%") ? value : "\(value)%"
            } else if key == "changePct" || key == "marginPct" || key == "turnoverPct" || key == "coefficientOfVariationPct" {
                display = value.hasSuffix("%") ? value : "\(value)%"
            } else if key.hasSuffix("Ms"), let number = Double(value) {
                display = FormatSupport.formatDuration(milliseconds: Int64(max(0, number)))
            }
            if display.lowercased() == "true" { display = "yes" }
            if display.lowercased() == "false" { display = "no" }
            parts.append("\(label): \(display)")
        }
        if parts.isEmpty {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("="), HandoffContract.isCleanText(trimmed) {
                return trimmed
            }
            return "Recorded from your local Replay archive."
        }
        return parts.joined(separator: " · ")
    }
}
