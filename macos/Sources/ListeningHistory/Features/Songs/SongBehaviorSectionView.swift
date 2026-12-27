import AppKit

/// Shared playback-behavior summary, mode selector, monthly heatmap, and hover
/// caption section composed by both `SongDetailView` (collapsible inside the
/// Songs Explorer card) and `SongDetailPageView` (expanded on All Time).
final class SongBehaviorSectionView: NSView {
    let summaryLabel = NSTextField(labelWithString: "")
    let captionLabel = NSTextField(labelWithString: "")
    let modeControl = SongBehaviorModeControl()
    let heatmapView = SongBehaviorHeatmapView()

    private(set) var behaviorArchive: SongBehaviorArchive?
    private(set) var behaviorLoadState: SongBehaviorLoadResult = .missing
    private(set) var behaviorHeatmap: SongBehaviorHeatmap?
    private(set) var behaviorMode: SongBehaviorHeatmapMode = .plays
    private(set) var behaviorSummaryText: String = ""

    private var behaviorLegendText = ""
    private var behaviorHeightConstraint: NSLayoutConstraint?
    private var currentSong: SongRecord?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = Typography.digits(11.5, .semibold)
        summaryLabel.textColor = Theme.textPrimary
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.maximumNumberOfLines = 1
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.setAccessibilityLabel("Song behavior summary")

        captionLabel.font = Typography.system(10, .regular)
        captionLabel.textColor = Theme.mutedInk
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.maximumNumberOfLines = 1
        captionLabel.translatesAutoresizingMaskIntoConstraints = false

        modeControl.onChange = { [weak self] mode in
            self?.setMode(mode)
        }
        modeControl.translatesAutoresizingMaskIntoConstraints = false

        heatmapView.translatesAutoresizingMaskIntoConstraints = false
        heatmapView.setAccessibilityRole(.image)
        heatmapView.onHover = { [weak self] cell in
            self?.showHover(cell)
        }

        let heightConstraint = heatmapView.heightAnchor.constraint(equalToConstant: 60)
        behaviorHeightConstraint = heightConstraint

        for view in [summaryLabel, modeControl, heatmapView, captionLabel] as [NSView] {
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            summaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            summaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            summaryLabel.topAnchor.constraint(equalTo: topAnchor),

            modeControl.leadingAnchor.constraint(equalTo: leadingAnchor),
            modeControl.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 6),
            modeControl.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

            heatmapView.leadingAnchor.constraint(equalTo: leadingAnchor),
            heatmapView.trailingAnchor.constraint(equalTo: trailingAnchor),
            heatmapView.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 3),
            heightConstraint,

            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            captionLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            captionLabel.topAnchor.constraint(equalTo: heatmapView.bottomAnchor, constant: 3),
            captionLabel.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setArchive(_ archive: SongBehaviorArchive?, loadState: SongBehaviorLoadResult) {
        behaviorArchive = archive
        behaviorLoadState = loadState
    }

    func setMode(_ mode: SongBehaviorHeatmapMode) {
        behaviorMode = mode
        modeControl.setMode(mode)
        if let song = currentSong {
            _ = update(song: song, archive: behaviorArchive, loadState: behaviorLoadState)
        }
    }

    func clear() {
        currentSong = nil
        behaviorHeatmap = nil
        behaviorSummaryText = ""
        behaviorLegendText = ""
    }

    /// Renders a neutral loading message while `song_behavior.json` is being
    /// decoded off the main actor.
    func showLoading() {
        behaviorHeatmap = nil
        behaviorSummaryText = ""
        behaviorLegendText = ""
        summaryLabel.stringValue = "Loading behavior data…"
        summaryLabel.textColor = Theme.textTertiary
        summaryLabel.toolTip = nil
        modeControl.isHidden = true
        heatmapView.update(heatmap: nil, mode: behaviorMode)
        heatmapView.isHidden = true
        behaviorHeightConstraint?.constant = 0
        captionLabel.stringValue = ""
        captionLabel.toolTip = nil
    }

    /// Updates the summary, mode selector, heatmap, and caption for `song`.
    /// Returns `true` when `archive` contains displayable behavior data for
    /// `song`; otherwise sets an explanatory placeholder message on
    /// `summaryLabel` and returns `false`.
    @discardableResult
    func update(song: SongRecord?, archive: SongBehaviorArchive?, loadState: SongBehaviorLoadResult) -> Bool {
        currentSong = song
        behaviorArchive = archive
        behaviorLoadState = loadState
        guard let song else {
            clear()
            return false
        }
        guard let archive else {
            switch loadState {
            case .invalid:
                applyPlaceholder("Behavior file could not be read · expected song_behavior.json schema version 1")
            case .missing:
                applyPlaceholder("Behavior data not available · run `just song-behavior` in the listening.duckdb snapshot folder")
            case .loaded:
                applyPlaceholder("No behavior data for this song in song_behavior.json")
            }
            return false
        }
        guard let behavior = archive.song(id: song.id), let summary = behavior.summary, behavior.hasAnyData else {
            let message: String
            if (archive.playActivity?.available ?? false) == false {
                message = "Not covered by behavior data · no play-end or monthly behavior rows for this song"
            } else {
                message = "Not enough behavior data for this song"
            }
            applyPlaceholder(message)
            return false
        }

        var parts: [String] = []
        if let rate = summary.skipRate, summary.resolvedAttempts > 0 {
            parts.append("\(Int((rate * 100).rounded()))% skip rate")
        }
        let repeats = summary.repeatPlays ?? 0
        parts.append("\(repeats) repeat\(repeats == 1 ? "" : "s")")
        if let activity = summary.playActivity {
            if let completion = activity.completionRate {
                parts.append("\(Int((completion * 100).rounded()))% to end")
            }
            if activity.skippedBackwardSegments > 0 {
                parts.append("\(activity.skippedBackwardSegments) skip-back\(activity.skippedBackwardSegments == 1 ? "" : "s")")
            }
        } else if let natural = summary.naturalEndDayRate, (summary.completionEvidenceDays ?? 0) > 0 {
            parts.append("\(Int((natural * 100).rounded()))% natural-end days")
        }
        if summary.confidence == "low" || summary.confidence == "none" {
            parts.append("low sample")
        }
        let summaryText = parts.joined(separator: " · ")
        behaviorSummaryText = summaryText
        summaryLabel.stringValue = summaryText
        summaryLabel.textColor = Theme.textPrimary
        let tooltip = [
            "Plays, skips and repeat plays come from Daily Tracks counters (plays + skips = attempts; skip rate = skips / attempts).",
            "Repeat plays = same-day plays beyond the first per song-day.",
            "To-end %, skip-backs and listen share come from matched Play Activity PLAY_END segments, not distinct plays.",
            "\(summary.evidenceGrade) · \(summary.activeDays ?? 0) active days",
            summary.firstDay.map { "First \($0)" } ?? "",
            summary.lastDay.map { "Last \($0)" } ?? ""
        ].filter { !$0.isEmpty }.joined(separator: " ")
        summaryLabel.toolTip = tooltip
        summaryLabel.setAccessibilityHelp(tooltip)

        let heatmap = SongBehaviorHeatmap(song: behavior, through: archive.through)
        behaviorHeatmap = heatmap
        let hasSkips = (behavior.months ?? []).contains { $0.skips > 0 }
        modeControl.isHidden = heatmap == nil
        heatmapView.isHidden = heatmap == nil
        if let heatmap {
            let rows = heatmap.years.count
            behaviorHeightConstraint?.constant = CGFloat(24 + rows * 33)
            heatmapView.update(heatmap: heatmap, mode: behaviorMode)
            heatmapView.setAccessibilityLabel(heatmap.accessibilitySummary(mode: behaviorMode))
            let modeName: String
            switch behaviorMode {
            case .plays: modeName = "plays"
            case .skips: modeName = "skips"
            case .replays: modeName = "replays"
            }
            let truncation = heatmap.truncatedYears ? " · showing most recent \(rows) years" : ""
            let skipNote = hasSkips && behaviorMode == .plays ? " · Dot = skips" : ""
            behaviorLegendText = "Monthly \(modeName) · Dim = no data\(skipNote)\(truncation)"
            captionLabel.textColor = Theme.mutedInk
            captionLabel.stringValue = behaviorLegendText
            captionLabel.toolTip = nil
        } else {
            behaviorHeightConstraint?.constant = 0
            heatmapView.update(heatmap: nil, mode: behaviorMode)
            behaviorLegendText = "Not enough monthly data for a heatmap."
            captionLabel.textColor = Theme.mutedInk
            captionLabel.stringValue = behaviorLegendText
            captionLabel.toolTip = nil
        }
        return true
    }

    private func applyPlaceholder(_ text: String) {
        behaviorHeatmap = nil
        behaviorSummaryText = ""
        summaryLabel.stringValue = text
        summaryLabel.textColor = Theme.mutedInk
        summaryLabel.toolTip = text
        modeControl.isHidden = true
        heatmapView.update(heatmap: nil, mode: behaviorMode)
        heatmapView.isHidden = true
        behaviorHeightConstraint?.constant = 0
        captionLabel.stringValue = ""
        captionLabel.toolTip = nil
        behaviorLegendText = ""
    }

    private func showHover(_ cell: SongBehaviorHeatmapCell?) {
        guard let cell else {
            captionLabel.stringValue = behaviorLegendText
            captionLabel.toolTip = nil
            return
        }
        let time = FormatSupport.formatDuration(milliseconds: cell.milliseconds)
        let monthLabel = FormatSupport.monthLabel(cell.monthKey)
        if cell.hasData {
            captionLabel.stringValue = "\(monthLabel) · \(cell.plays) plays · \(cell.skips) skips · \(cell.replays) repeats · \(time)"
            captionLabel.textColor = Theme.secondaryInk
        } else {
            captionLabel.stringValue = "\(monthLabel) · no listening recorded"
            captionLabel.textColor = Theme.mutedInk
        }
        captionLabel.toolTip = nil
    }
}
