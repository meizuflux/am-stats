import AppKit
import Foundation

private enum BehaviorTone {
    static let mutedInk = NSColor(hex: 0xA9A7B4)
    static let secondaryInk = NSColor(hex: 0xC0BEC9)
}

// MARK: - Sibling song_behavior.json handoff

/// Per-song playback behavior at `analysis/local/song_behavior.json` beside
/// `dashboard.json`. Linked to `songs.json` records by exact song id. Optional
/// fields are honest: `nil` means the source did not cover that signal.
struct SongBehaviorArchive: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let through: String
    let playActivity: SongBehaviorCoverage?
    let thresholds: SongBehaviorThresholds?
    let songs: [SongBehavior]
    let outliers: SongBehaviorOutliers?

    static let fileName = "song_behavior.json"
    private var lookup: [String: SongBehavior] {
        Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion && lhs.through == rhs.through
            && lhs.songs == rhs.songs && lhs.outliers == rhs.outliers
    }

    static func siblingURL(beside path: String?) -> URL? {
        guard let path, URL(fileURLWithPath: path).lastPathComponent == "dashboard.json" else { return nil }
        return URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(fileName)
    }

    static func load(beside path: String?) -> SongBehaviorLoadResult {
        guard let file = siblingURL(beside: path) else { return .missing }
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let data = try? Data(contentsOf: file) else { return .invalid }
        guard let archive = decode(data) else { return .invalid }
        return .loaded(archive)
    }

    static func decode(_ data: Data) -> SongBehaviorArchive? {
        guard let archive = try? JSONDecoder().decode(SongBehaviorArchive.self, from: data) else { return nil }
        return archive.validated()
    }

    /// Validates schema v1, ISO through date, unique non-empty ids, valid
    /// months on or before `through`, and non-negative counters/outlier samples.
    func validated() -> SongBehaviorArchive? {
        guard schemaVersion == 1,
              let throughDay = CivilDate.parseISO(through),
              CivilDate.isSupported(throughDay) else { return nil }
        let throughMonth = String(through.prefix(7))
        var ids = Set<String>()
        for song in songs {
            guard !song.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(song.id).inserted else { return nil }
            for month in song.months ?? [] {
                guard SongsArchive.validMonth(month.month), month.month <= throughMonth,
                      month.plays >= 0, month.skips >= 0, month.milliseconds >= 0,
                      (month.repeatPlays ?? 0) >= 0, (month.naturalEndDays ?? 0) >= 0 else { return nil }
            }
            if let summary = song.summary {
                guard summary.totalPlays >= 0, summary.totalSkips >= 0,
                      (summary.repeatPlays ?? 0) >= 0, (summary.activeDays ?? 0) >= 0,
                      (summary.milliseconds ?? 0) >= 0 else { return nil }
                if let rate = summary.skipRate, !(0...1).contains(rate) { return nil }
                if let rate = summary.repeatRate, !(0...1).contains(rate) { return nil }
                if let rate = summary.naturalEndDayRate, !(0...1).contains(rate) { return nil }
                if let activity = summary.playActivity {
                    guard activity.segments >= 0, activity.naturalEndSegments >= 0,
                          activity.skippedForwardSegments >= 0, activity.skippedBackwardSegments >= 0,
                          activity.repeatPlaySegments >= 0,
                          activity.naturalEndSegments <= activity.segments else { return nil }
                }
            }
        }
        return self
    }

    func song(id: String?) -> SongBehavior? {
        guard let id else { return nil }
        return songs.first { $0.id == id }
    }

    func outliers(_ category: SongBehaviorOutlierCategory) -> [SongBehaviorOutlier] {
        guard let outliers else { return [] }
        switch category {
        case .mostSkipped: return outliers.mostSkipped
        case .mostReplayed: return outliers.mostReplayed
        case .heldToEnd: return outliers.heldToEnd
        case .skipBacks: return outliers.skipBacks
        case .recentShifts: return outliers.recentShifts
        }
    }

    var playActivityAvailable: Bool { playActivity?.available == true }
}

enum SongBehaviorLoadResult: Sendable {
    case missing
    case invalid
    case loaded(SongBehaviorArchive)
}

struct SongBehaviorCoverage: Codable, Sendable, Equatable {
    let available: Bool?
    let rowsScanned: Int?
    let playEndAudioRows: Int?
    let matchedRows: Int?
    let unmatchedRows: Int?
    let unavailableReason: String?
}

struct SongBehaviorThresholds: Codable, Sendable, Equatable {
    let minOutlierAttempts: Int?
    let minOutlierSkips: Int?
    let minReplayPlays: Int?
    let minReplayRepeatPlays: Int?
    let minCompletionSegments: Int?
    let minSkipBackSegments: Int?
    let minSkipBackCount: Int?
    let minRecentAttemptsPerWindow: Int?
    let recentWindowDays: Int?
    let minSkipRateShift: Double?
    let maxOutliersPerCategory: Int?
}

struct SongBehavior: Codable, Sendable, Equatable {
    let id: String
    let summary: SongBehaviorSummary?
    let months: [SongBehaviorMonth]?
    let hours: [String: Int]?
    let monthsTruncated: Bool?

    var hasAnyData: Bool {
        guard let summary else { return !(months ?? []).isEmpty }
        return summary.totalPlays > 0 || summary.totalSkips > 0 || !(months ?? []).isEmpty
    }
}

struct SongBehaviorSummary: Codable, Sendable, Equatable {
    let totalPlays: Int
    let totalSkips: Int
    let attempts: Int?
    let skipRate: Double?
    let repeatPlays: Int?
    let repeatDays: Int?
    let repeatRate: Double?
    let naturalEndDays: Int?
    let completionEvidenceDays: Int?
    let naturalEndDayRate: Double?
    let milliseconds: Int64?
    let avgPlayDurationMs: Double?
    let activeDays: Int?
    let firstDay: String?
    let lastDay: String?
    let confidence: String?
    let playActivity: SongBehaviorPlayActivity?

    var resolvedAttempts: Int { attempts ?? (totalPlays + totalSkips) }
    var evidenceGrade: String {
        switch confidence?.lowercased() {
        case "high": return "High confidence"
        case "medium": return "Medium confidence"
        case "low": return "Low sample"
        case "none": return "No plays"
        default: return "Sample: \(activeDays ?? 0) active days"
        }
    }
}

struct SongBehaviorPlayActivity: Codable, Sendable, Equatable {
    let segments: Int
    let naturalEndSegments: Int
    let completionRate: Double?
    let skippedForwardSegments: Int
    let skippedBackwardSegments: Int
    let repeatPlaySegments: Int
    let averageListenShare: Double?
}

struct SongBehaviorMonth: Codable, Sendable, Equatable {
    let month: String
    let plays: Int
    let skips: Int
    let milliseconds: Int64
    let repeatPlays: Int?
    let naturalEndDays: Int?
}

struct SongBehaviorOutliers: Codable, Sendable, Equatable {
    let mostSkipped: [SongBehaviorOutlier]
    let mostReplayed: [SongBehaviorOutlier]
    let heldToEnd: [SongBehaviorOutlier]
    let skipBacks: [SongBehaviorOutlier]
    let recentShifts: [SongBehaviorOutlier]

    private enum CodingKeys: String, CodingKey {
        case mostSkipped, mostReplayed, heldToEnd, skipBacks, recentShifts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mostSkipped = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .mostSkipped) ?? []
        mostReplayed = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .mostReplayed) ?? []
        heldToEnd = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .heldToEnd) ?? []
        skipBacks = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .skipBacks) ?? []
        recentShifts = try container.decodeIfPresent([SongBehaviorOutlier].self, forKey: .recentShifts) ?? []
    }
}

struct SongBehaviorOutlier: Codable, Sendable, Equatable {
    let id: String
    let value: Double?
    let skipRate: Double?
    let skips: Int?
    let plays: Int?
    let attempts: Int?
    let repeatPlays: Int?
    let repeatRate: Double?
    let completionRate: Double?
    let naturalEndSegments: Int?
    let segments: Int?
    let skippedBackwardSegments: Int?
    let direction: String?
    let recentSkipRate: Double?
    let priorSkipRate: Double?
    let recentAttempts: Int?
    let priorAttempts: Int?
    let recentWindowDays: Int?
}

enum SongBehaviorOutlierCategory: String, CaseIterable, Sendable {
    case mostSkipped
    case mostReplayed
    case heldToEnd
    case skipBacks
    case recentShifts

    var title: String {
        switch self {
        case .mostSkipped: return "Most skipped"
        case .mostReplayed: return "Most replayed"
        case .heldToEnd: return "Held to the end"
        case .skipBacks: return "Skip-backs"
        case .recentShifts: return "Recent skip shift"
        }
    }

    var shortTitle: String {
        switch self {
        case .mostSkipped: return "Most skipped"
        case .mostReplayed: return "Most replayed"
        case .heldToEnd: return "Held to the end"
        case .skipBacks: return "Skip-backs"
        case .recentShifts: return "Recent shift"
        }
    }

    func metricText(for entry: SongBehaviorOutlier) -> String {
        switch self {
        case .mostSkipped:
            let rate = entry.skipRate ?? entry.value ?? 0
            return "\(Int((rate * 100).rounded()))% skipped"
        case .mostReplayed:
            let repeats = entry.repeatPlays ?? Int(entry.value ?? 0)
            return "\(repeats) repeat\(repeats == 1 ? "" : "s")"
        case .heldToEnd:
            let rate = entry.completionRate ?? entry.value ?? 0
            return "\(Int((rate * 100).rounded()))% to end"
        case .skipBacks:
            let count = entry.skippedBackwardSegments ?? Int(entry.value ?? 0)
            return "\(count) skip-back\(count == 1 ? "" : "s")"
        case .recentShifts:
            let recent = entry.recentSkipRate ?? 0
            let prior = entry.priorSkipRate ?? 0
            let arrow = (entry.direction ?? "higher") == "higher" ? "↑" : "↓"
            return "\(arrow) \(Int((prior * 100).rounded()))→\(Int((recent * 100).rounded()))%"
        }
    }

    func detailText(for entry: SongBehaviorOutlier) -> String {
        switch self {
        case .mostSkipped:
            return "\(entry.skips ?? 0) skips / \(entry.attempts ?? 0) plays+skips"
        case .mostReplayed:
            return "\(entry.repeatPlays ?? 0) repeat plays across \(entry.plays ?? 0) plays"
        case .heldToEnd:
            return "\(entry.naturalEndSegments ?? 0) of \(entry.segments ?? 0) play-end segments"
        case .skipBacks:
            return "\(entry.skippedBackwardSegments ?? 0) of \(entry.segments ?? 0) play-end segments"
        case .recentShifts:
            return "last \(entry.recentWindowDays ?? 30)d: \(entry.recentAttempts ?? 0) attempts vs \(entry.priorAttempts ?? 0) prior"
        }
    }

    func thresholdCaption(_ thresholds: SongBehaviorThresholds?) -> String {
        let t = thresholds
        switch self {
        case .mostSkipped:
            return "At least \(t?.minOutlierAttempts ?? 10) plays+skips and \(t?.minOutlierSkips ?? 3) skips"
        case .mostReplayed:
            return "At least \(t?.minReplayPlays ?? 10) plays and \(t?.minReplayRepeatPlays ?? 2) same-day repeats"
        case .heldToEnd:
            return "At least \(t?.minCompletionSegments ?? 10) matched play-end segments"
        case .skipBacks:
            return "At least \(t?.minSkipBackSegments ?? 5) segments and \(t?.minSkipBackCount ?? 2) skip-backs"
        case .recentShifts:
            let days = t?.recentWindowDays ?? 30
            let shift = Int(((t?.minSkipRateShift ?? 0.25) * 100).rounded())
            let minAttempts = t?.minRecentAttemptsPerWindow ?? 5
            return "Last \(days) days vs prior, ≥\(minAttempts) attempts each, ≥\(shift)-point skip-rate shift"
        }
    }
}

// MARK: - Heatmap data

enum SongBehaviorHeatmapMode: String, CaseIterable, Sendable {
    case plays = "Plays"
    case skips = "Skips"
    case replays = "Replays"
}

struct SongBehaviorHeatmapCell: Equatable, Sendable {
    let year: Int
    let monthIndex: Int       // 0..11
    let monthKey: String
    let hasData: Bool
    let plays: Int
    let skips: Int
    let replays: Int
    let milliseconds: Int64
    let naturalEndDays: Int

    func value(for mode: SongBehaviorHeatmapMode) -> Int {
        switch mode {
        case .plays: return plays
        case .skips: return skips
        case .replays: return replays
        }
    }
}

struct SongBehaviorHeatmap: Equatable, Sendable {
    let years: [Int]
    let cells: [SongBehaviorHeatmapCell]
    let truncatedYears: Bool
    let maxValue: [SongBehaviorHeatmapMode: Int]

    init?(song: SongBehavior, through: String, maxYears: Int = 6) {
        let months = song.months ?? []
        guard !months.isEmpty else { return nil }
        let sorted = months.sorted { $0.month < $1.month }
        guard let earliest = sorted.first?.month, let earliestYear = Int(earliest.prefix(4)),
              let throughYear = Int(through.prefix(4)) else { return nil }
        let latestYear = max(throughYear, Int(sorted.last?.month.prefix(4) ?? "") ?? throughYear)
        var startYear = min(earliestYear, latestYear)
        var truncated = false
        if latestYear - startYear + 1 > maxYears {
            startYear = latestYear - maxYears + 1
            truncated = true
        }
        let years = Array(startYear...latestYear)
        let byMonth = Dictionary(sorted.map { ($0.month, $0) }, uniquingKeysWith: { first, _ in first })
        var cells: [SongBehaviorHeatmapCell] = []
        cells.reserveCapacity(years.count * 12)
        var maxima: [SongBehaviorHeatmapMode: Int] = [:]
        for year in years {
            for monthIndex in 0..<12 {
                let key = String(format: "%04d-%02d", year, monthIndex + 1)
                if let entry = byMonth[key] {
                    let cell = SongBehaviorHeatmapCell(
                        year: year,
                        monthIndex: monthIndex,
                        monthKey: key,
                        hasData: true,
                        plays: entry.plays,
                        skips: entry.skips,
                        replays: entry.repeatPlays ?? 0,
                        milliseconds: entry.milliseconds,
                        naturalEndDays: entry.naturalEndDays ?? 0
                    )
                    cells.append(cell)
                    for mode in SongBehaviorHeatmapMode.allCases {
                        maxima[mode] = max(maxima[mode] ?? 0, cell.value(for: mode))
                    }
                } else {
                    cells.append(SongBehaviorHeatmapCell(
                        year: year,
                        monthIndex: monthIndex,
                        monthKey: key,
                        hasData: false,
                        plays: 0,
                        skips: 0,
                        replays: 0,
                        milliseconds: 0,
                        naturalEndDays: 0
                    ))
                }
            }
        }
        self.years = years
        self.cells = cells
        self.truncatedYears = truncated
        self.maxValue = maxima
    }

    func cell(year: Int, monthIndex: Int) -> SongBehaviorHeatmapCell? {
        cells.first { $0.year == year && $0.monthIndex == monthIndex }
    }

    func accessibilitySummary(mode: SongBehaviorHeatmapMode) -> String {
        let active = cells.filter { $0.hasData && $0.value(for: mode) > 0 }
        let peak = active.max { lhs, rhs in
            lhs.value(for: mode) < rhs.value(for: mode)
        }
        let unit: String
        switch mode {
        case .plays: unit = "plays"
        case .skips: unit = "skips"
        case .replays: unit = "replay plays"
        }
        let range = "\(years.first ?? 0) to \(years.last ?? 0)"
        if let peak {
            return "Monthly \(unit) heatmap, \(range). \(active.count) active months; peak \(peak.monthKey) with \(peak.value(for: mode)) \(unit)."
        }
        return "Monthly \(unit) heatmap, \(range). No recorded \(unit)."
    }
}

// MARK: - Small custom controls

/// Interactive heatmap: draws year × month cells with numeric labels and
/// action-driven hover text (no timers, display links, or idle animation).
final class SongBehaviorHeatmapView: NSView {
    private(set) var heatmap: SongBehaviorHeatmap?
    private(set) var mode: SongBehaviorHeatmapMode = .plays
    var onHover: ((SongBehaviorHeatmapCell?) -> Void)?
    private var hoveredCell: SongBehaviorHeatmapCell?
    private var trackingArea: NSTrackingArea?
    private var lastLayoutSize: NSSize = .zero

    private let monthLabels = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private let yearLabelWidth: CGFloat = 42
    private let cellGap: CGFloat = 5
    private let headerHeight: CGFloat = 20
    private let rowHeight: CGFloat = 33

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(heatmap: SongBehaviorHeatmap?, mode: SongBehaviorHeatmapMode) {
        let changed = self.heatmap != heatmap || self.mode != mode
        self.heatmap = heatmap
        self.mode = mode
        if hoveredCell != nil {
            hoveredCell = nil
            onHover?(nil)
        }
        if changed {
            invalidateIntrinsicContentSize()
            needsDisplay = true
            updateTrackingAreas()
        }
    }

    override var intrinsicContentSize: NSSize {
        guard let heatmap, !heatmap.years.isEmpty else { return NSSize(width: NSView.noIntrinsicMetric, height: 64) }
        let rows = CGFloat(heatmap.years.count)
        return NSSize(width: NSView.noIntrinsicMetric, height: headerHeight + rows * rowHeight + 4)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func layout() {
        super.layout()
        if abs(bounds.width - lastLayoutSize.width) > 0.5 || abs(bounds.height - lastLayoutSize.height) > 0.5 {
            lastLayoutSize = bounds.size
            needsDisplay = true
        }
    }

    private func cellRects(heatmap: SongBehaviorHeatmap) -> [(rect: NSRect, cell: SongBehaviorHeatmapCell)] {
        guard !heatmap.years.isEmpty else { return [] }
        let gridWidth = max(10, bounds.width - yearLabelWidth)
        let cellWidth = max(18, (gridWidth - cellGap * 11) / 12)
        var result: [(NSRect, SongBehaviorHeatmapCell)] = []
        for (row, year) in heatmap.years.enumerated() {
            let y = headerHeight + CGFloat(row) * rowHeight
            for monthIndex in 0..<12 {
                guard let cell = heatmap.cell(year: year, monthIndex: monthIndex) else { continue }
                let x = yearLabelWidth + CGFloat(monthIndex) * (cellWidth + cellGap)
                let rect = NSRect(x: x, y: y, width: cellWidth, height: rowHeight - cellGap)
                result.append((rect, cell))
            }
        }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let heatmap, !heatmap.years.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: InsightType.digits(11, .medium),
            .foregroundColor: BehaviorTone.mutedInk
        ]
        let monthAttrs: [NSAttributedString.Key: Any] = [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: BehaviorTone.mutedInk
        ]
        let gridWidth = max(10, bounds.width - yearLabelWidth)
        let cellWidth = max(18, (gridWidth - cellGap * 11) / 12)
        for monthIndex in 0..<12 {
            let text = cellWidth >= 30 ? monthLabels[monthIndex] : String(monthLabels[monthIndex].prefix(1))
            let label = text as NSString
            let size = label.size(withAttributes: monthAttrs)
            let x = yearLabelWidth + CGFloat(monthIndex) * (cellWidth + cellGap) + (cellWidth - size.width) / 2
            label.draw(at: NSPoint(x: x, y: 2), withAttributes: monthAttrs)
        }
        let maxValue = max(heatmap.maxValue[mode] ?? 0, 1)
        for (rect, cell) in cellRects(heatmap: heatmap) {
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            let value = cell.value(for: mode)
            if !cell.hasData {
                NSColor(hex: 0x1E1E26).setFill()
                path.fill()
                NSColor(hex: 0x2B2B36).setStroke()
                path.lineWidth = 0.75
                path.stroke()
                continue
            }
            if value <= 0 {
                NSColor(hex: 0x252530).setFill()
                path.fill()
                NSColor(hex: 0x383846).setStroke()
                path.lineWidth = 0.75
                path.stroke()
                if cell.skips > 0 && mode == .plays {
                    NSColor(hex: 0xB9A7FF, alpha: 0.75).setFill()
                    NSBezierPath(ovalIn: NSRect(x: rect.midX - 2.2, y: rect.midY - 2.2, width: 4.4, height: 4.4)).fill()
                }
                continue
            }
            let ratio = min(1.0, sqrt(Double(value) / Double(maxValue)))
            let alpha = 0.22 + 0.72 * ratio
            let fill: NSColor
            switch mode {
            case .plays: fill = NSColor(hex: 0x8E7BFF, alpha: alpha)
            case .skips: fill = NSColor(hex: 0xE27A6A, alpha: alpha)
            case .replays: fill = NSColor(hex: 0x6FCF97, alpha: alpha)
            }
            fill.setFill()
            path.fill()
            if hoveredCell == cell {
                NSColor.white.withAlphaComponent(0.9).setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
            let text = "\(value)" as NSString
            let textColor: NSColor = ratio > 0.58 ? NSColor(hex: 0x0F0F14) : NSColor(hex: 0xF5F3FA)
            let textAttrs: [NSAttributedString.Key: Any] = [
                .font: InsightType.digits(11, .semibold),
                .foregroundColor: textColor
            ]
            let size = text.size(withAttributes: textAttrs)
            if size.width <= rect.width - 4 {
                text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: textAttrs)
            }
        }
        for (row, year) in heatmap.years.enumerated() {
            let label = "\(year)" as NSString
            let size = label.size(withAttributes: attrs)
            let y = headerHeight + CGFloat(row) * rowHeight + ((rowHeight - cellGap) - size.height) / 2
            label.draw(at: NSPoint(x: 0, y: y), withAttributes: attrs)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let heatmap else { return }
        let point = convert(event.locationInWindow, from: nil)
        let hit = cellRects(heatmap: heatmap).first { $0.rect.contains(point) }?.cell
        if hit != hoveredCell {
            hoveredCell = hit
            onHover?(hit)
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredCell != nil {
            hoveredCell = nil
            onHover?(nil)
            needsDisplay = true
        }
    }

    override func accessibilityLabel() -> String? {
        guard let heatmap else { return "Song behavior heatmap. No data." }
        return heatmap.accessibilitySummary(mode: mode)
    }
}

/// Text-only mode selector for the heatmap (Plays / Skips / Replays) with
/// underline selection; no stock segmented control chrome.
final class SongBehaviorModeControl: NSControl {
    var onChange: ((SongBehaviorHeatmapMode) -> Void)?
    private(set) var selectedMode: SongBehaviorHeatmapMode = .plays
    private var buttons: [SongBehaviorModeButton] = []

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        for mode in SongBehaviorHeatmapMode.allCases {
            let button = SongBehaviorModeButton(mode: mode)
            button.target = self
            button.action = #selector(selectMode(_:))
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Heatmap metric")
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setMode(_ mode: SongBehaviorHeatmapMode, notify: Bool = false) {
        selectedMode = mode
        refresh()
        if notify { onChange?(mode) }
    }

    @objc private func selectMode(_ sender: SongBehaviorModeButton) {
        selectedMode = sender.mode
        refresh()
        onChange?(selectedMode)
    }

    private func refresh() {
        for button in buttons {
            button.isSelectedMode = button.mode == selectedMode
            button.setAccessibilityValue(button.isSelectedMode ? "selected" : "not selected")
        }
    }
}

final class SongBehaviorModeButton: NSButton {
    let mode: SongBehaviorHeatmapMode
    var isSelectedMode = false { didSet { refreshAppearance() } }

    init(mode: SongBehaviorHeatmapMode) {
        self.mode = mode
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        title = mode.rawValue
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel("\(mode.rawValue) heatmap")
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        let color = isSelectedMode ? InsightPalette.violet : BehaviorTone.secondaryInk
        attributedTitle = NSAttributedString(string: mode.rawValue, attributes: [
            .font: InsightType.system(10, isSelectedMode ? .semibold : .medium),
            .foregroundColor: color
        ])
        toolTip = "Show monthly \(mode.rawValue.lowercased()) in the heatmap"
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Outlier strip

/// Compact clickable outlier strip above the explorer body. Each column shows
/// one labeled finding; clicking selects that song. Threshold/sample text is
/// exposed in the tooltip and accessibility help.
final class SongBehaviorOutliersStrip: NSView {
    var onSelectSong: ((String) -> Void)?
    let titleLabel = NSTextField(labelWithString: "PATTERNS")
    private let columnsStack = NSStackView()
    private let messageLabel = NSTextField(labelWithString: "")
    let availableCategories: [SongBehaviorOutlierCategory] = [
        .mostSkipped, .mostReplayed, .heldToEnd, .skipBacks
    ]
    private(set) var buttons: [SongBehaviorOutlierButton] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.attributedStringValue = NSAttributedString(string: "PATTERNS", attributes: [
            .font: InsightType.system(9, .semibold),
            .foregroundColor: BehaviorTone.mutedInk,
            .kern: 0.7
        ])
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = InsightType.system(10.5, .regular)
        messageLabel.textColor = BehaviorTone.mutedInk
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        columnsStack.orientation = .horizontal
        columnsStack.alignment = .centerY
        columnsStack.spacing = 14
        columnsStack.distribution = .fillEqually
        columnsStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(columnsStack)
        addSubview(messageLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            titleLabel.widthAnchor.constraint(equalToConstant: 58),
            columnsStack.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            columnsStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            columnsStack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            columnsStack.heightAnchor.constraint(equalToConstant: 30),
            heightAnchor.constraint(equalToConstant: 36),
            messageLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            messageLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        messageLabel.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(
        archive: SongBehaviorArchive?,
        loadState: SongBehaviorLoadResult?,
        songsByID: [String: SongRecord]
    ) {
        for view in columnsStack.arrangedSubviews {
            columnsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        buttons = []
        guard let archive else {
            columnsStack.isHidden = true
            messageLabel.isHidden = false
            switch loadState {
            case .invalid:
                messageLabel.stringValue = "Behavior file could not be read (schema v1 expected)."
            case .missing, .none:
                messageLabel.stringValue = "No behavior data yet · run `just song-behavior`."
            case .loaded:
                messageLabel.stringValue = "No behavior data."
            }
            setAccessibilityLabel("Song patterns. \(messageLabel.stringValue)")
            return
        }
        let categories = availableCategories.filter { !archive.outliers($0).isEmpty }
        if categories.isEmpty {
            columnsStack.isHidden = true
            messageLabel.isHidden = false
            if !archive.playActivityAvailable {
                messageLabel.stringValue = "Patterns appear once songs have enough plays and skips (Play Activity was unavailable, so completion/skip-back findings are omitted)."
            } else {
                messageLabel.stringValue = "No songs meet the current minimum-sample pattern thresholds yet."
            }
            setAccessibilityLabel("Song patterns. \(messageLabel.stringValue)")
            return
        }
        columnsStack.isHidden = false
        messageLabel.isHidden = true
        for category in categories {
            let entries = archive.outliers(category).filter { songsByID[$0.id] != nil }
            guard let top = entries.first, let song = songsByID[top.id] else { continue }
            let column = NSView()
            column.translatesAutoresizingMaskIntoConstraints = false
            let caption = NSTextField(labelWithString: category.shortTitle.uppercased())
            caption.attributedStringValue = NSAttributedString(string: category.shortTitle.uppercased(), attributes: [
                .font: InsightType.system(8.5, .semibold),
                .foregroundColor: BehaviorTone.mutedInk,
                .kern: 0.55
            ])
            caption.translatesAutoresizingMaskIntoConstraints = false
            caption.toolTip = "\(category.title): \(category.thresholdCaption(archive.thresholds))"
            let button = SongBehaviorOutlierButton(
                title: "\(song.title) · \(category.metricText(for: top))",
                songID: song.id
            )
            button.target = self
            button.action = #selector(outlierClicked(_:))
            button.toolTip = "\(category.title) — \(song.title): \(category.metricText(for: top)) (\(category.detailText(for: top))). Threshold: \(category.thresholdCaption(archive.thresholds))."
            button.setAccessibilityHelp("Selects \(song.title) in Song Explorer. \(category.detailText(for: top)). Threshold: \(category.thresholdCaption(archive.thresholds)).")
            button.translatesAutoresizingMaskIntoConstraints = false
            buttons.append(button)
            column.addSubview(caption)
            column.addSubview(button)
            NSLayoutConstraint.activate([
                caption.leadingAnchor.constraint(equalTo: column.leadingAnchor),
                caption.topAnchor.constraint(equalTo: column.topAnchor),
                caption.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor),
                button.leadingAnchor.constraint(equalTo: column.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: column.trailingAnchor),
                button.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 1),
                button.heightAnchor.constraint(equalToConstant: 18),
                button.bottomAnchor.constraint(equalTo: column.bottomAnchor)
            ])
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            columnsStack.addArrangedSubview(column)
            column.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        }
        let summary = categories.map { category in
            "\(category.title): \(category.thresholdCaption(archive.thresholds))"
        }.joined(separator: ". ")
        setAccessibilityLabel("Song patterns. \(summary)")
    }

    @objc private func outlierClicked(_ sender: SongBehaviorOutlierButton) {
        onSelectSong?(sender.songID)
    }
}

final class SongBehaviorOutlierButton: NSButton {
    let songID: String
    let displayTitle: String
    private var isHovered = false

    init(title: String, songID: String) {
        self.songID = songID
        self.displayTitle = title
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        alignment = .left
        lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: InsightType.system(11, .medium),
            .foregroundColor: InsightPalette.graphite
        ])
        setAccessibilityLabel(title)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshTint()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshTint()
        needsDisplay = true
    }

    private func refreshTint() {
        attributedTitle = NSAttributedString(string: displayTitle, attributes: [
            .font: InsightType.system(11, isHovered ? .semibold : .medium),
            .foregroundColor: isHovered ? InsightPalette.violet : InsightPalette.graphite
        ])
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
