import AppKit

/// Minimal Home card backed by the optional embedded DuckDB snapshot. It uses
/// the same parameterized inclusive start/end query for 7/30/90-day and custom
/// Home ranges as for hand-entered dates; when the database is absent, Home
/// keeps its existing JSON presentation.
@MainActor
final class HomeListeningDatabaseView: NSView {
    private let startField = NSTextField(string: "")
    private let endField = NSTextField(string: "")
    private let artistField = NSTextField(string: "")
    private let applyButton = NSButton(title: "Query", target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let metricsLabel = NSTextField(wrappingLabelWithString: "")
    private let topSongsLabel = NSTextField(wrappingLabelWithString: "")
    private let topArtistsLabel = NSTextField(wrappingLabelWithString: "")
    private let dailyStrip = ListeningDailyStripView()
    private let heatmapView = ListeningHeatmapView()
    private let heatmapTitle = NSTextField(labelWithString: "Weekday × local hour")
    private let dailyTitle = NSTextField(labelWithString: "Daily activity")
    private var task: Task<Void, Never>?
    private var activeKey: String?
    private var sourceURL: URL?
    private var currentQuery: ListeningQuery?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let card = CardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let title = NSTextField(labelWithString: "Listening database")
        title.font = FontSupport.system(size: 16, weight: .semibold)
        title.textColor = Theme.textPrimary
        statusLabel.font = FontSupport.system(size: 11.5, weight: .medium)
        statusLabel.textColor = Theme.textSecondary

        for (field, placeholder, width) in [
            (startField, "YYYY-MM-DD", 96.0),
            (endField, "YYYY-MM-DD", 96.0),
            (artistField, "All artists", 150.0)
        ] {
            field.placeholderString = placeholder
            field.font = FontSupport.system(size: 12, weight: .regular)
            field.controlSize = .small
            field.target = self
            field.action = #selector(applyClicked(_:))
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        applyButton.target = self
        applyButton.action = #selector(applyClicked(_:))
        applyButton.controlSize = .small
        applyButton.bezelStyle = .rounded
        applyButton.setAccessibilityLabel("Query listening database")
        let controls = NSStackView(views: [startField, endField, artistField, applyButton])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 6

        for label in [metricsLabel, topSongsLabel, topArtistsLabel] {
            label.font = FontSupport.system(size: 12, weight: .regular)
            label.textColor = Theme.textSecondary
            label.isSelectable = false
            label.isHidden = true
        }
        let rankings = NSStackView(views: [topSongsLabel, topArtistsLabel])
        rankings.orientation = .horizontal
        rankings.alignment = .top
        rankings.distribution = .fillEqually
        rankings.spacing = 18

        for label in [dailyTitle, heatmapTitle] {
            label.font = FontSupport.system(size: 12, weight: .semibold)
            label.textColor = Theme.textPrimary
        }
        dailyStrip.translatesAutoresizingMaskIntoConstraints = false
        heatmapView.translatesAutoresizingMaskIntoConstraints = false
        dailyStrip.heightAnchor.constraint(equalToConstant: 46).isActive = true
        heatmapView.heightAnchor.constraint(equalToConstant: 118).isActive = true

        let stack = NSStackView(views: [
            title, controls, statusLabel, metricsLabel,
            dailyTitle, dailyStrip, heatmapTitle, heatmapView, rankings
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            controls.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            metricsLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rankings.widthAnchor.constraint(equalTo: stack.widthAnchor),
            dailyStrip.widthAnchor.constraint(equalTo: stack.widthAnchor),
            heatmapView.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    func configure(sourcePath: String?, query: ListeningQuery) {
        guard let url = ListeningDatabaseLocation.url(beside: sourcePath) else {
            task?.cancel()
            task = nil
            activeKey = nil
            sourceURL = nil
            currentQuery = nil
            isHidden = true
            return
        }
        let changed = sourceURL != url || currentQuery != query
        sourceURL = url
        currentQuery = query
        isHidden = false
        guard changed else { return }
        startField.stringValue = query.startDate
        endField.stringValue = query.endDate
        artistField.stringValue = query.artist ?? ""
        load(url: url, query: query)
    }

    @objc private func applyClicked(_ sender: Any?) {
        guard let url = sourceURL else { return }
        let start = startField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let end = endField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artistField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = ListeningQuery(
            startDate: start,
            endDate: end,
            artist: artist.isEmpty ? nil : artist
        )
        currentQuery = query
        load(url: url, query: query)
    }

    private func load(url: URL, query: ListeningQuery) {
        task?.cancel()
        let key = "\(url.path)|\(query.startDate)|\(query.endDate)|\(query.artist ?? "")"
        activeKey = key
        statusLabel.stringValue = "Loading listening database…"
        for label in [metricsLabel, topSongsLabel, topArtistsLabel] { label.isHidden = true }
        dailyStrip.values = []
        heatmapView.heatmap = .empty(coverage: .none)
        task = Task { [weak self] in
            do {
                let summary = try await ListeningDatabase.loadAsync(at: url, query: query)
                guard !Task.isCancelled, let self, self.activeKey == key else { return }
                self.apply(summary)
            } catch {
                guard !Task.isCancelled, let self, self.activeKey == key else { return }
                let message = (error as? LocalizedError)?.errorDescription
                    ?? "Listening database unavailable."
                self.statusLabel.stringValue = message
                self.dailyStrip.values = []
                self.heatmapView.heatmap = .empty(coverage: .none)
            }
        }
    }

    private func apply(_ summary: ListeningSummary) {
        let activityText: String
        switch summary.activityCoverage {
        case .full: activityText = "Play Activity covered"
        case .partial: activityText = "Play Activity partially covered"
        case .none: activityText = "Play Activity out of coverage"
        }
        let playsText: String
        switch summary.dailyTracksCoverage {
        case .full: playsText = "Daily Tracks covered"
        case .partial: playsText = "Daily Tracks partially covered"
        case .none: playsText = "Daily Tracks unavailable for range"
        }
        let range = "\(summary.query.startDate) – \(summary.query.endDate)"
        statusLabel.stringValue = "\(range) · \(activityText) · \(playsText)"

        let duration = summary.durationMilliseconds.map {
            FormatSupport.formatDuration(milliseconds: $0)
        } ?? "not covered"
        let plays = summary.plays.map {
            "\(FormatSupport.groupedInteger(Int($0))) \($0 == 1 ? "play" : "plays")"
        } ?? "plays not covered"
        let artists = summary.distinctArtists.map {
            "\(FormatSupport.groupedInteger($0)) \($0 == 1 ? "artist" : "artists")"
        } ?? "artists not covered"
        let songs = summary.distinctSongs.map {
            "\(FormatSupport.groupedInteger($0)) \($0 == 1 ? "song" : "songs")"
        } ?? "songs not covered"
        metricsLabel.stringValue = "\(duration) · \(plays) · \(artists) · \(songs)"
        metricsLabel.isHidden = false

        topSongsLabel.stringValue = rankingText(
            title: "Top 5 songs",
            items: summary.topSongs,
            empty: summary.activityCoverage == .none && summary.dailyTracksCoverage == .none
                ? "No coverage in this range."
                : "No songs in this range.",
            primaryPlays: true
        )
        topArtistsLabel.stringValue = rankingText(
            title: "Top 5 artists",
            items: summary.topArtists,
            empty: summary.activityCoverage == .none && summary.dailyTracksCoverage == .none
                ? "No coverage in this range."
                : "No artists in this range.",
            primaryPlays: false
        )
        topSongsLabel.isHidden = false
        topArtistsLabel.isHidden = false

        dailyStrip.values = summary.dailyActivity
        let missingDays = summary.dailyActivity.filter { $0.milliseconds == nil }.count
        dailyStrip.setAccessibilityLabel(
            "Daily activity, \(summary.dailyActivity.count) days, \(missingDays) outside Play Activity coverage."
        )
        heatmapView.heatmap = summary.heatmap
        let peak = summary.heatmap.peakMilliseconds
        let peakText = peak > 0 ? FormatSupport.formatDuration(milliseconds: peak) : "no covered activity"
        let coverageText: String
        switch summary.heatmap.coverage {
        case .full: coverageText = "full coverage"
        case .partial: coverageText = "partial coverage"
        case .none: coverageText = "no coverage"
        }
        heatmapTitle.stringValue = "Weekday × local hour · \(coverageText) · peak \(peakText)"
        heatmapView.setAccessibilityLabel("Weekday by local hour heatmap, \(coverageText).")
    }

    private func rankingText(
        title: String,
        items: [ListeningRankItem],
        empty: String,
        primaryPlays: Bool
    ) -> String {
        guard !items.isEmpty else { return "\(title)\n\(empty)" }
        func playsText(_ item: ListeningRankItem) -> String {
            item.plays.map {
                "\(FormatSupport.groupedInteger(Int($0))) \($0 == 1 ? "play" : "plays")"
            } ?? "plays not covered"
        }
        func timeText(_ item: ListeningRankItem) -> String {
            item.milliseconds.map { FormatSupport.formatDuration(milliseconds: $0) }
                ?? "time not covered"
        }
        let lines = items.enumerated().map { index, item in
            let titleText = primaryPlays ? item.title : (item.artist ?? item.title)
            let sub = primaryPlays ? item.artist : nil
            let primary = primaryPlays ? playsText(item) : timeText(item)
            let secondary = primaryPlays ? timeText(item) : playsText(item)
            let label = sub.map { "\(titleText) — \($0)" } ?? titleText
            return "\(index + 1). \(label) · \(primary) · \(secondary)"
        }
        return ([title] + lines).joined(separator: "\n")
    }
}

/// Compact daily bars. Missing days draw a hollow baseline mark; covered zero
/// days stay empty; positive days draw a bar.
@MainActor
final class ListeningDailyStripView: NSView {
    var values: [ListeningDayActivity] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Theme.canvas.setFill()
        bounds.fill()
        guard !values.isEmpty else { return }
        let inset: CGFloat = 2
        let width = max(1, bounds.width - inset * 2)
        let slot = width / CGFloat(values.count)
        let barWidth = max(1, min(8, slot * 0.72))
        let maxValue = max(1, values.compactMap(\.milliseconds).max() ?? 0)
        let baseline = bounds.height - 2
        for (index, day) in values.enumerated() {
            let x = inset + CGFloat(index) * slot + (slot - barWidth) / 2
            if let milliseconds = day.milliseconds {
                if milliseconds > 0 {
                    let height = max(2, (baseline - 2) * CGFloat(milliseconds) / CGFloat(maxValue))
                    Theme.raspberrySoft.setFill()
                    NSBezierPath(
                        roundedRect: NSRect(x: x, y: baseline - height, width: barWidth, height: height),
                        xRadius: 1.5,
                        yRadius: 1.5
                    ).fill()
                } else {
                    Theme.borderSubtle.setFill()
                    NSRect(x: x, y: baseline - 1, width: barWidth, height: 1).fill()
                }
            } else {
                Theme.textTertiary.setStroke()
                let path = NSBezierPath(rect: NSRect(x: x, y: baseline - 3, width: barWidth, height: 3))
                path.lineWidth = 1
                path.stroke()
            }
        }
    }
}

/// Compact 7 (Monday...Sunday) × 24 local-hour heatmap.
@MainActor
final class ListeningHeatmapView: NSView {
    var heatmap: ListeningHeatmap = .empty(coverage: .none) {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Theme.canvas.setFill()
        bounds.fill()
        let labelWidth: CGFloat = 24
        let topInset: CGFloat = 4
        let rowGap: CGFloat = 2
        let columnGap: CGFloat = 1
        let rows = 7
        let columns = 24
        let gridWidth = max(1, bounds.width - labelWidth)
        let gridHeight = bounds.height - topInset * 2
        let cellWidth = max(1, (gridWidth - CGFloat(columns - 1) * columnGap) / CGFloat(columns))
        let cellHeight = max(1, (gridHeight - CGFloat(rows - 1) * rowGap) / CGFloat(rows))
        let labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let maxValue = max(1, heatmap.peakMilliseconds)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        let attributes: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 9, weight: .medium),
            .foregroundColor: Theme.textTertiary
        ]
        for row in 0..<rows {
            let y = topInset + CGFloat(row) * (cellHeight + rowGap)
            (labels[row] as NSString).draw(
                in: NSRect(x: 0, y: y + max(0, (cellHeight - 10) / 2), width: labelWidth - 4, height: 11),
                withAttributes: attributes
            )
            for column in 0..<columns {
                let x = labelWidth + CGFloat(column) * (cellWidth + columnGap)
                let rect = NSRect(x: x, y: y, width: cellWidth, height: cellHeight)
                let value = heatmap.values[row][column]
                let fill: NSColor
                if let value, heatmap.coverage != .none {
                    if value > 0 {
                        let intensity = 0.22 + 0.78 * CGFloat(value) / CGFloat(maxValue)
                        fill = Theme.raspberrySoft.withAlphaComponent(intensity)
                    } else {
                        fill = Theme.surfaceSubtle
                    }
                } else {
                    fill = Theme.surface
                }
                fill.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
                if value == nil || heatmap.coverage == .none {
                    Theme.borderSubtle.setStroke()
                    let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
                    path.lineWidth = 0.75
                    path.stroke()
                }
            }
        }
    }
}
