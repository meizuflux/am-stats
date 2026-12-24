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
