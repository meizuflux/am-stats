import AppKit

/// Pure-AppKit flat Top Playlists column displayed beside Genres on Home.
@MainActor
final class HomePlaylistsView: NSStackView {
    var onSeeAll: (() -> Void)? {
        didSet {
            let interactive = onSeeAll != nil
            seeAllButton.isHidden = isShowingLoading || !interactive || !hasLibraryPlaylists
            for row in rowViews { row.isInteractive = interactive }
        }
    }

    private var hasLibraryPlaylists = false
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let seeAllButton = HomeLinkButton(title: "Library", target: nil, action: nil)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let rowsStack = NSStackView()
    private let loadingView = ObsidianLoadingWellView(pattern: .playlistRows(count: 5), accessibilityLabel: "Loading playlist activity")
    private var isShowingLoading = false
    private var rowViews: [HomePlaylistRowButton] = []
    private weak var hoveredRow: HomePlaylistRowButton?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.group)
        setAccessibilityLabel("Top playlists")

        let title = NSTextField(labelWithString: "Top playlists")
        title.font = FontSupport.system(size: 14.5, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.setContentHuggingPriority(.required, for: .horizontal)

        subtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        subtitleLabel.textColor = Theme.textTertiary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.stringValue = ""
        subtitleLabel.isHidden = true

        seeAllButton.isBordered = false
        seeAllButton.font = FontSupport.system(size: 12, weight: .medium)
        seeAllButton.contentTintColor = Theme.raspberryDeep
        seeAllButton.focusRingType = .exterior
        seeAllButton.target = self
        seeAllButton.action = #selector(seeAllPressed)
        seeAllButton.setAccessibilityLabel("See library playlists")
        seeAllButton.setContentHuggingPriority(.required, for: .horizontal)
        seeAllButton.isHidden = true

        let titleRow = NSStackView(views: [title, NSView(), seeAllButton])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 8

        let header = NSStackView(views: [titleRow, subtitleLabel])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 2
        titleRow.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 2
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = FontSupport.system(size: 12, weight: .regular)
        emptyLabel.textColor = Theme.textTertiary
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.isHidden = true

        loadingView.translatesAutoresizingMaskIntoConstraints = false
        loadingView.isHidden = false
        loadingView.setLoading(true)
        isShowingLoading = true

        addFullWidth(header)
        addFullWidth(loadingView)
        addFullWidth(rowsStack)
        addFullWidth(emptyLabel)
        rowsStack.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func seeAllPressed() {
        onSeeAll?()
    }

    func clearHover() {
        hoveredRow?.setHovered(false)
        hoveredRow = nil
    }

    var isLoadingForTesting: Bool { isShowingLoading }
    var loadingViewForTesting: ObsidianLoadingWellView { loadingView }
    var subtitleTextForTesting: String { subtitleLabel.stringValue }
    var emptyTextForTesting: String { emptyLabel.isHidden ? "" : emptyLabel.stringValue }

    func update(insights: LibraryInsights?, covers: CoverLibrary? = nil, resolved: Bool) {
        // The independent library callback controls only the library link.
        hasLibraryPlaylists = resolved && (insights?.playlists.total ?? 0) > 0
        seeAllButton.isHidden = isShowingLoading || onSeeAll == nil || !hasLibraryPlaylists
    }

    func apply(_ state: HomeDatabaseState?, loading: Bool, covers: CoverLibrary?) {
        clearHover()
        let shouldShowLoading = loading && state?.playlists == nil
        if shouldShowLoading != isShowingLoading || loadingView.isHidden == shouldShowLoading {
            isShowingLoading = shouldShowLoading
            loadingView.isHidden = !shouldShowLoading
            loadingView.setLoading(shouldShowLoading)
        }
        if shouldShowLoading {
            rowsStack.isHidden = true
            emptyLabel.isHidden = true
            subtitleLabel.isHidden = true
            subtitleLabel.stringValue = ""
            seeAllButton.isHidden = true
            return
        }
        seeAllButton.isHidden = onSeeAll == nil || !hasLibraryPlaylists
        subtitleLabel.isHidden = false
        rowsStack.isHidden = true
        emptyLabel.isHidden = false
        subtitleLabel.toolTip = "Only plays with an explicit playlist ID in Play Activity are counted."
        guard let state, let items = state.playlists else {
            subtitleLabel.stringValue = "Playlist activity unavailable"
            emptyLabel.isHidden = false
            emptyLabel.stringValue = state == nil
                ? "No playlist data available for this selection."
                : "Reimport your export to include dated playlist activity."
            return
        }
        subtitleLabel.stringValue = state.current.activityCoverage == .partial
            ? "Listening time · Partial coverage" : "Playlist listening time"
        guard let leader = items.first else {
            emptyLabel.stringValue = state.current.activityCoverage == .none
                ? "No Play Activity coverage for this period."
                : "No plays with playlist IDs in this selection."
            return
        }
        emptyLabel.isHidden = true
        rowsStack.isHidden = false
        let maxMs = Double(max(1, leader.listenedMs))
        while rowViews.count < items.count {
            let row = HomePlaylistRowButton()
            row.isInteractive = onSeeAll != nil
            row.target = self
            row.action = #selector(rowPressed)
            row.onHoverChange = { [weak self, weak row] inside in
                guard let self, let row else { return }
                if inside {
                    if let previous = self.hoveredRow, previous !== row {
                        previous.setHovered(false)
                    }
                    self.hoveredRow = row
                } else if self.hoveredRow === row {
                    self.hoveredRow = nil
                }
            }
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            rowViews.append(row)
        }
        for (idx, row) in rowViews.enumerated() {
            if idx < items.count {
                let item = items[idx]
                row.configure(
                    rank: idx + 1,
                    item: item,
                    shareRatio: Double(item.listenedMs) / maxMs,
                    covers: covers
                )
                row.isHidden = false
            } else {
                row.isHidden = true
            }
        }
    }

    @objc private func rowPressed() {
        onSeeAll?()
    }
}

final class HomePlaylistRowButton: NSButton {
    var isInteractive: Bool = false {
        didSet {
            guard oldValue != isInteractive else { return }
            focusRingType = isInteractive ? .exterior : .none
            setAccessibilityRole(isInteractive ? .button : .staticText)
            window?.invalidateCursorRects(for: self)
        }
    }
    var onHoverChange: ((Bool) -> Void)?
    private let rankLabel = NSTextField(labelWithString: "")
    private let coverView = AlbumArtView(cornerStyle: .rounded(radius: 6))
    private let glint = HomeArtworkSheenView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let durationLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let barFill = NSView()
    private var barWidthConstraint: NSLayoutConstraint?
    private var shareRatio: CGFloat = 0
    private var isLeader = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        title = ""
        isBordered = false
        focusRingType = .none
        setAccessibilityRole(.staticText)
        translatesAutoresizingMaskIntoConstraints = false

        rankLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        rankLabel.textColor = Theme.textTertiary
        rankLabel.alignment = .right

        titleLabel.font = FontSupport.system(size: 13, weight: .medium)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        durationLabel.font = FontSupport.monospacedDigit(size: 12, weight: .medium)
        durationLabel.textColor = Theme.textSecondary
        durationLabel.alignment = .right
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        barTrack.translatesAutoresizingMaskIntoConstraints = false
        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 1
        barTrack.layer?.backgroundColor = resolvedCGColor(Theme.surfaceSubtle)

        barFill.translatesAutoresizingMaskIntoConstraints = false
        barFill.wantsLayer = true
        barFill.layer?.cornerRadius = 1
        barTrack.addSubview(barFill)

        glint.pin(to: coverView)
        glint.configure(cornerStyle: .rounded(radius: 6))
        for view in [rankLabel, coverView, titleLabel, durationLabel, barTrack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        let widthC = barFill.widthAnchor.constraint(equalToConstant: 0)
        barWidthConstraint = widthC

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 42),

            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rankLabel.widthAnchor.constraint(equalToConstant: 16),
            rankLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            coverView.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 8),
            coverView.widthAnchor.constraint(equalToConstant: 32),
            coverView.heightAnchor.constraint(equalToConstant: 32),
            coverView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            titleLabel.leadingAnchor.constraint(equalTo: coverView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            durationLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),

            barTrack.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            barTrack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            barTrack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            barTrack.heightAnchor.constraint(equalToConstant: 2),

            barFill.leadingAnchor.constraint(equalTo: barTrack.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barTrack.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barTrack.bottomAnchor),
            widthC
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        rank: Int,
        item: HomePlaylist,
        shareRatio: Double,
        covers: CoverLibrary?
    ) {
        self.shareRatio = CGFloat(max(0, min(1, shareRatio)))
        self.isLeader = rank == 1
        rankLabel.stringValue = String(rank)
        titleLabel.stringValue = item.title
        coverView.displayPlaylist(using: covers, playlistTitle: item.title)
        coverView.accessibilityText = "Cover for playlist \(item.title)"
        let metricText = FormatSupport.formatDuration(milliseconds: item.listenedMs)
        durationLabel.stringValue = metricText
        setAccessibilityLabel("\(rank), \(item.title), \(metricText)")
        if isHovered { setHovered(false) }
        barFill.setLayerBackground(Theme.raspberry.withAlphaComponent(isLeader ? 0.72 : 0.36))
        updateBarWidth()
    }

    override func layout() {
        super.layout()
        updateBarWidth()
    }

    private func updateBarWidth() {
        let w = barTrack.bounds.width
        if w > 0 {
            barWidthConstraint?.constant = shareRatio > 0.01 ? max(4, w * shareRatio) : 0
        }
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        let env = HomeInteractionEnvironment.current
        let wash = env.reduceTransparency ? Theme.surfaceHover : NSColor.white.withAlphaComponent(HomeInteractionMetrics.rowHoverWhite)
        layer?.backgroundColor = hovered ? resolvedCGColor(wash) : NSColor.clear.cgColor
        let baseAlpha: CGFloat = isLeader ? 0.72 : 0.36
        barFill.setLayerBackground(Theme.raspberry.withAlphaComponent(hovered ? min(1.0, baseAlpha + 0.16) : baseAlpha))
        HomeInteraction.setArtworkScale(coverView, hovered: hovered, environment: env)
        glint.setVisible(hovered, environment: env)
    }

    var rowHoverColorForTesting: CGColor? { layer?.backgroundColor }
    var coverScaleForTesting: CGFloat { coverView.layer?.transform.m11 ?? 1 }
    var glintOpacityForTesting: Float { glint.layer?.opacity ?? 0 }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let inside = HomeHoverTracker.refresh(on: self, replacing: &trackingArea)
        if inside != isHovered {
            setHovered(inside)
            onHoverChange?(inside)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
        onHoverChange?(false)
    }

    private func clearHoverAndNotify() {
        if isHovered { setHovered(false); onHoverChange?(false) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            clearHoverAndNotify()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    @objc private func windowResignedKey() { clearHoverAndNotify() }
    override func viewDidHide() { super.viewDidHide(); clearHoverAndNotify() }

    override var acceptsFirstResponder: Bool { isInteractive }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        super.mouseDown(with: event)
    }

    override func performClick(_ sender: Any?) {
        guard isInteractive else { return }
        super.performClick(sender)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isInteractive else { return false }
        return super.accessibilityPerformPress()
    }

    override func resetCursorRects() {
        if isInteractive {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}
