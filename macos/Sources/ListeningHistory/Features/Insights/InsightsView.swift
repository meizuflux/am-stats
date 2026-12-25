import AppKit
import QuartzCore

// MARK: - Insights view

final class InsightsView: NSView {
    let archive: ReplayArchive?
    let allInsights: [ListeningInsight]
    let sourcePath: String?
    var onOpenReplay: ((String) -> Void)?

    private(set) var periods: [ReplayPeriod] = []
    private(set) var selectedPeriodKey: String?
    private(set) var selectedKindFilter: String?
    private(set) var displayedInsights: [ListeningInsight] = []
    private(set) var cards: [InsightCardView] = []
    let missingStateView: InsightMissingStateView?

    let scrollView = NSScrollView()
    let document = FlippedView()
    let openReplayButton = InsightReplayButton(title: "Open Replay", symbolName: "play.fill", style: .primary)
    let previousButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older period (←)")
    let nextButton = InsightIconButton(symbolName: "chevron.right", accessibilityLabel: "Newer period", toolTip: "Newer period (→)")
    let periodButton = InsightPeriodPickerButton()
    let latestButton = InsightReplayButton(title: "Latest", style: .quiet)
    let coverageCard = InsightCoverageCard()
    let cardsStack = NSStackView()
    let emptyPeriodCard = InsightSurfaceView()
    let emptyPeriodTitle = NSTextField(labelWithString: "")
    let emptyPeriodDetail = NSTextField(wrappingLabelWithString: "")
    private let emptyOpenReplayButton = InsightReplayButton(title: "Open Replay", symbolName: "play.fill", style: .secondary)
    private let emptyJumpButton = InsightReplayButton(title: "", style: .quiet)
    private var emptyJumpTargetKey: String?

    let timelineScroll = InsightTimelineScrollView()
    let timelineBackButton = NSButton()
    let timelineForwardButton = NSButton()
    private let timelineStack = NSStackView()
    private var timelineChips: [InsightTimelineChip] = []
    private var timelineBackWidth: NSLayoutConstraint?
    private var timelineForwardWidth: NSLayoutConstraint?
    private var timelineBackGap: NSLayoutConstraint?
    private var timelineBoundsObserver: NSObjectProtocol?

    private var rankedByPeriod: [String: [ListeningInsight]] = [:]
    private var cachedCardsByPeriod: [String: [InsightCardView]] = [:]
    private var cachedCardPeriodOrder: [String] = []
    private let filterRow = InsightFilterRow()
    private let clearFilterButton = InsightReplayButton(title: "Clear filter", style: .quiet)

    private let titleLabel = NSTextField(labelWithString: "Listening insights")
    private let subtitleLabel = NSTextField(labelWithString: "Patterns, shifts and standouts inferred from your local Replay archive.")
    private let periodPositionLabel = NSTextField(labelWithString: "")
    private let sectionCountLabel = NSTextField(labelWithString: "")
    private let rankHintLabel = NSTextField(labelWithString: "Strongest signals first")
    private let contentStack = NSStackView()
    private let sectionGroup = NSStackView()
    private var isCompactLayout = false
    private var contentTopConstraint: NSLayoutConstraint?
    private var controlsTopConstraint: NSLayoutConstraint?
    private var dividerTopConstraint: NSLayoutConstraint?
    private var stripTopConstraint: NSLayoutConstraint?
    private var stripBottomConstraint: NSLayoutConstraint?

    init(archive: ReplayArchive?, insights: [ListeningInsight], sourcePath: String?, insightsReadable: Bool? = nil) {
        self.archive = archive
        self.allInsights = insights
        self.sourcePath = sourcePath
        let orderedPeriods = (archive?.periods ?? []).sorted { $0.key < $1.key }
        let hasInsights = archive != nil && !insights.isEmpty

        if orderedPeriods.isEmpty || !hasInsights {
            let title: String
            let message: String
            if orderedPeriods.isEmpty {
                if HandoffContract.siblingExists("replay.json", beside: sourcePath) {
                    title = "Replay archive could not be read"
                    message = "replay.json beside dashboard.json could not be read as schema version 1. Rebuild it from the repository root:"
                } else {
                    title = "Insights need Replay data"
                    message = "Generate the Replay archive and ranked insights beside dashboard.json. Run this from the repository root:"
                }
            } else {
                let readable = insightsReadable
                    ?? archive.map { $0.loadInsights(beside: sourcePath).isReadable } ?? false
                if archive != nil,
                   HandoffContract.siblingExists("insights.json", beside: sourcePath),
                   !readable {
                    title = "Ranked insights unavailable"
                    message = "insights.json beside dashboard.json could not be read or has no matching entries. Rebuild the archive and insights from the repository root:"
                } else {
                    title = "No ranked insights yet"
                    message = "The Replay archive is ready, but insights.json has no matching entries. Rebuild the archive and insights from the repository root:"
                }
            }
            missingStateView = InsightMissingStateView(title: title, message: message, symbolName: "sparkles")
            super.init(frame: .zero)
            wantsLayer = true
            setLayerBackground(InsightsTone.canvas)
            setAccessibilityLabel("Insights unavailable")
            let missing = missingStateView!
            missing.translatesAutoresizingMaskIntoConstraints = false
            addSubview(missing)

            let privacyNote = NSTextField(labelWithString: "Private by default · stays offline on this Mac")
            privacyNote.font = InsightType.system(11.5, .medium)
            privacyNote.textColor = InsightsTone.tertiary
            privacyNote.translatesAutoresizingMaskIntoConstraints = false
            addSubview(privacyNote)

            NSLayoutConstraint.activate([
                missing.leadingAnchor.constraint(equalTo: leadingAnchor),
                missing.trailingAnchor.constraint(equalTo: trailingAnchor),
                missing.topAnchor.constraint(equalTo: topAnchor),
                missing.bottomAnchor.constraint(equalTo: bottomAnchor),
                privacyNote.centerXAnchor.constraint(equalTo: centerXAnchor),
                privacyNote.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24)
            ])
            clipsToBounds = true
            layer?.masksToBounds = true
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            return
        }

        missingStateView = nil
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        setLayerBackground(InsightsTone.canvas)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setAccessibilityLabel("Insights")
        periods = orderedPeriods
        selectedPeriodKey = orderedPeriods.last?.key
        for period in orderedPeriods {
            rankedByPeriod[period.key] = InsightPresentation.rankedInsights(allInsights, periodKey: period.key)
        }
        buildContent()
        if let key = selectedPeriodKey {
            applyPeriod(key: key, scrollToTop: false, animated: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        if layer != nil { setLayerBackground(InsightsTone.canvas) }
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }

    override func keyDown(with event: NSEvent) {
        let blocked: NSEvent.ModifierFlags = [.command, .option, .control]
        if event.modifierFlags.intersection(blocked).isEmpty, missingStateView == nil {
            switch event.keyCode {
            case 123: // Left arrow
                if stepPeriod(-1) { return }
            case 124: // Right arrow
                if stepPeriod(1) { return }
            case 33: // [
                if stepPeriod(-1) { return }
            case 30: // ]
                if stepPeriod(1) { return }
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    private func refocus() {
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    // MARK: Construction

    private func buildContent() {
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        // Header: editorial scale with a quiet privacy pill and single primary action.
        titleLabel.font = InsightType.system(30, .bold)
        titleLabel.textColor = InsightsTone.ink
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let privateBadge = InsightBadgeLabel(
            text: "Local · Private",
            textColor: InsightsTone.tertiary,
            background: InsightsTone.evidenceFill,
            font: InsightType.system(10.5, .medium),
            horizontalInset: 8, verticalInset: 3
        )
        privateBadge.toolTip = "All Replay and Insight files remain local on this Mac."

        let titleRow = NSStackView(views: [titleLabel, privateBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 10

        subtitleLabel.font = InsightType.system(13, .regular)
        subtitleLabel.textColor = InsightsTone.secondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [titleRow, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 5
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        openReplayButton.target = self
        openReplayButton.action = #selector(openCurrentReplay)
        openReplayButton.translatesAutoresizingMaskIntoConstraints = false
        openReplayButton.setContentHuggingPriority(.required, for: .horizontal)
        openReplayButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        headerRow.addSubview(openReplayButton)
        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: openReplayButton.leadingAnchor, constant: -16),
            openReplayButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            openReplayButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])

        // Period browser with stepper, menu picker, Latest shortcut, and compact timeline strip.
        let periodBar = InsightSurfaceView()
        periodBar.cornerRadius = 15
        periodBar.fillColor = InsightsTone.surface
        periodBar.borderColor = InsightsTone.cardBorder
        periodBar.borderWidth = 0.5
        periodBar.shadowOpacity = 0.025
        periodBar.translatesAutoresizingMaskIntoConstraints = false

        previousButton.target = self
        previousButton.action = #selector(showOlderPeriod)
        previousButton.translatesAutoresizingMaskIntoConstraints = false

        periodButton.translatesAutoresizingMaskIntoConstraints = false
        periodButton.onSelect = { [weak self] key in
            self?.selectPeriod(key: key)
            self?.refocus()
        }

        nextButton.target = self
        nextButton.action = #selector(showNewerPeriod)
        nextButton.translatesAutoresizingMaskIntoConstraints = false

        latestButton.target = self
        latestButton.action = #selector(jumpToLatest)
        latestButton.toolTip = "Return to the most recent period"
        latestButton.setAccessibilityLabel("Jump to latest period")
        latestButton.isHidden = true
        latestButton.translatesAutoresizingMaskIntoConstraints = false

        periodPositionLabel.font = InsightType.digits(11.5, .medium)
        periodPositionLabel.textColor = InsightsTone.tertiary
        periodPositionLabel.alignment = .right
        periodPositionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        periodPositionLabel.translatesAutoresizingMaskIntoConstraints = false

        let controlsRow = NSView()
        controlsRow.translatesAutoresizingMaskIntoConstraints = false
        controlsRow.addSubview(previousButton)
        controlsRow.addSubview(periodButton)
        controlsRow.addSubview(nextButton)
        controlsRow.addSubview(latestButton)
        controlsRow.addSubview(periodPositionLabel)

        let stripDivider = HairlineView(axis: .horizontal, color: InsightsTone.hairline)

        timelineScroll.hasHorizontalScroller = false
        timelineScroll.hasVerticalScroller = false
        timelineScroll.drawsBackground = false
        timelineScroll.borderType = .noBorder
        timelineScroll.horizontalScrollElasticity = .automatic
        timelineScroll.verticalScrollElasticity = .none
        timelineScroll.translatesAutoresizingMaskIntoConstraints = false
        timelineScroll.contentView.postsBoundsChangedNotifications = true
        timelineBoundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: timelineScroll.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateTimelineScrollAffordances() }
        }
        configureTimelineButton(
            timelineBackButton,
            symbol: "chevron.left",
            label: "Scroll periods earlier",
            toolTip: "Show earlier periods",
            action: #selector(scrollTimelineEarlier)
        )
        configureTimelineButton(
            timelineForwardButton,
            symbol: "chevron.right",
            label: "Scroll periods later",
            toolTip: "Show later periods",
            action: #selector(scrollTimelineLater)
        )

        timelineStack.orientation = .horizontal
        timelineStack.alignment = .centerY
        timelineStack.spacing = 4
        timelineStack.translatesAutoresizingMaskIntoConstraints = false
        let timelineDoc = FlippedView()
        timelineDoc.translatesAutoresizingMaskIntoConstraints = false
        timelineDoc.addSubview(timelineStack)
        timelineScroll.documentView = timelineDoc

        timelineChips = periods.map { period in
            let count = rankedByPeriod[period.key]?.count ?? 0
            let chip = InsightTimelineChip(period: period, signalCount: count)
            chip.target = self
            chip.action = #selector(selectTimelineChip(_:))
            timelineStack.addArrangedSubview(chip)
            return chip
        }

        let dotLegend = NSTextField(labelWithString: "Dot = insights · amber = in progress")
        dotLegend.font = InsightType.system(10.5, .regular)
        dotLegend.textColor = InsightsTone.tertiary
        dotLegend.setContentHuggingPriority(.required, for: .horizontal)
        dotLegend.setContentCompressionResistancePriority(.required, for: .horizontal)
        dotLegend.translatesAutoresizingMaskIntoConstraints = false

        let stripRow = NSView()
        stripRow.translatesAutoresizingMaskIntoConstraints = false
        stripRow.addSubview(timelineBackButton)
        stripRow.addSubview(timelineScroll)
        stripRow.addSubview(timelineForwardButton)
        stripRow.addSubview(dotLegend)

        periodBar.addSubview(controlsRow)
        periodBar.addSubview(stripDivider)
        periodBar.addSubview(stripRow)

        let controlsTop = controlsRow.topAnchor.constraint(equalTo: periodBar.topAnchor, constant: 10)
        let dividerTop = stripDivider.topAnchor.constraint(equalTo: controlsRow.bottomAnchor, constant: 8)
        let stripTop = stripRow.topAnchor.constraint(equalTo: stripDivider.bottomAnchor, constant: 6)
        let stripBottom = stripRow.bottomAnchor.constraint(equalTo: periodBar.bottomAnchor, constant: -7)
        controlsTopConstraint = controlsTop
        dividerTopConstraint = dividerTop
        stripTopConstraint = stripTop
        stripBottomConstraint = stripBottom

        NSLayoutConstraint.activate([
            controlsRow.leadingAnchor.constraint(equalTo: periodBar.leadingAnchor, constant: 12),
            controlsRow.trailingAnchor.constraint(equalTo: periodBar.trailingAnchor, constant: -14),
            controlsTop,
            controlsRow.heightAnchor.constraint(equalToConstant: 32),

            previousButton.leadingAnchor.constraint(equalTo: controlsRow.leadingAnchor),
            previousButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            periodButton.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 8),
            periodButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            nextButton.leadingAnchor.constraint(equalTo: periodButton.trailingAnchor, constant: 8),
            nextButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            latestButton.leadingAnchor.constraint(greaterThanOrEqualTo: nextButton.trailingAnchor, constant: 10),
            latestButton.trailingAnchor.constraint(equalTo: periodPositionLabel.leadingAnchor, constant: -10),
            latestButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            periodPositionLabel.trailingAnchor.constraint(equalTo: controlsRow.trailingAnchor),
            periodPositionLabel.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),

            stripDivider.leadingAnchor.constraint(equalTo: periodBar.leadingAnchor, constant: 12),
            stripDivider.trailingAnchor.constraint(equalTo: periodBar.trailingAnchor, constant: -12),
            dividerTop,
            stripDivider.heightAnchor.constraint(equalToConstant: 1),

            stripRow.leadingAnchor.constraint(equalTo: periodBar.leadingAnchor, constant: 12),
            stripRow.trailingAnchor.constraint(equalTo: periodBar.trailingAnchor, constant: -14),
            stripTop,
            stripBottom,
            stripRow.heightAnchor.constraint(equalToConstant: 26),

            timelineBackButton.leadingAnchor.constraint(equalTo: stripRow.leadingAnchor),
            timelineBackButton.centerYAnchor.constraint(equalTo: stripRow.centerYAnchor),
            timelineBackButton.heightAnchor.constraint(equalToConstant: 24),
            timelineScroll.topAnchor.constraint(equalTo: stripRow.topAnchor),
            timelineScroll.bottomAnchor.constraint(equalTo: stripRow.bottomAnchor),
            timelineScroll.trailingAnchor.constraint(equalTo: timelineForwardButton.leadingAnchor, constant: -4),
            timelineForwardButton.centerYAnchor.constraint(equalTo: stripRow.centerYAnchor),
            timelineForwardButton.heightAnchor.constraint(equalToConstant: 24),
            timelineForwardButton.trailingAnchor.constraint(equalTo: dotLegend.leadingAnchor, constant: -8),
            dotLegend.trailingAnchor.constraint(equalTo: stripRow.trailingAnchor),
            dotLegend.centerYAnchor.constraint(equalTo: stripRow.centerYAnchor),

            timelineStack.leadingAnchor.constraint(equalTo: timelineDoc.leadingAnchor),
            timelineStack.trailingAnchor.constraint(equalTo: timelineDoc.trailingAnchor),
            timelineStack.topAnchor.constraint(equalTo: timelineDoc.topAnchor),
            timelineStack.bottomAnchor.constraint(equalTo: timelineDoc.bottomAnchor),
            timelineDoc.heightAnchor.constraint(equalTo: timelineScroll.contentView.heightAnchor)
        ])

        let backWidth = timelineBackButton.widthAnchor.constraint(equalToConstant: 0)
        let forwardWidth = timelineForwardButton.widthAnchor.constraint(equalToConstant: 0)
        let backGap = timelineScroll.leadingAnchor.constraint(equalTo: timelineBackButton.trailingAnchor, constant: 0)
        timelineBackWidth = backWidth
        timelineForwardWidth = forwardWidth
        timelineBackGap = backGap
        NSLayoutConstraint.activate([backWidth, forwardWidth, backGap])

        coverageCard.translatesAutoresizingMaskIntoConstraints = false

        // Section heading + reversible kind filter row.
        let sectionTitle = NSTextField(labelWithString: "Ranked insights")
        sectionTitle.font = InsightType.system(16, .semibold)
        sectionTitle.textColor = InsightsTone.ink

        sectionCountLabel.font = InsightType.system(12.5, .regular)
        sectionCountLabel.textColor = InsightsTone.secondary
        sectionCountLabel.lineBreakMode = .byTruncatingTail
        sectionCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        rankHintLabel.font = InsightType.system(11.5, .medium)
        rankHintLabel.textColor = InsightsTone.tertiary
        rankHintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let sectionRow = NSView()
        sectionRow.translatesAutoresizingMaskIntoConstraints = false
        let sectionLeft = NSStackView(views: [sectionTitle, sectionCountLabel])
        sectionLeft.orientation = .horizontal
        sectionLeft.alignment = .firstBaseline
        sectionLeft.spacing = 10
        sectionLeft.translatesAutoresizingMaskIntoConstraints = false
        rankHintLabel.translatesAutoresizingMaskIntoConstraints = false
        sectionRow.addSubview(sectionLeft)
        sectionRow.addSubview(rankHintLabel)
        NSLayoutConstraint.activate([
            sectionLeft.leadingAnchor.constraint(equalTo: sectionRow.leadingAnchor),
            sectionLeft.topAnchor.constraint(equalTo: sectionRow.topAnchor),
            sectionLeft.bottomAnchor.constraint(equalTo: sectionRow.bottomAnchor),
            sectionLeft.trailingAnchor.constraint(lessThanOrEqualTo: rankHintLabel.leadingAnchor, constant: -12),
            rankHintLabel.trailingAnchor.constraint(equalTo: sectionRow.trailingAnchor),
            rankHintLabel.centerYAnchor.constraint(equalTo: sectionRow.centerYAnchor)
        ])

        filterRow.translatesAutoresizingMaskIntoConstraints = false
        clearFilterButton.target = self
        clearFilterButton.action = #selector(clearFilter)
        clearFilterButton.isHidden = true

        sectionGroup.addArrangedSubview(sectionRow)
        sectionGroup.addArrangedSubview(filterRow)
        sectionGroup.orientation = .vertical
        sectionGroup.alignment = .leading
        sectionGroup.spacing = 9
        sectionGroup.translatesAutoresizingMaskIntoConstraints = false
        sectionRow.widthAnchor.constraint(equalTo: sectionGroup.widthAnchor).isActive = true
        filterRow.widthAnchor.constraint(equalTo: sectionGroup.widthAnchor).isActive = true

        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = 14
        cardsStack.translatesAutoresizingMaskIntoConstraints = false

        buildEmptyPeriodCard()

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 15
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let arranged: [NSView] = [headerRow, periodBar, coverageCard, sectionGroup, cardsStack, emptyPeriodCard]
        for view in arranged {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)

        let contentTop = contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 18)
        contentTopConstraint = contentTop

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentTop,
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 960)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func buildEmptyPeriodCard() {
        emptyPeriodCard.cornerRadius = StatePresentation.cardRadius
        emptyPeriodCard.fillColor = StatePresentation.surface
        emptyPeriodCard.borderColor = StatePresentation.border
        emptyPeriodCard.borderWidth = StatePresentation.cardBorderWidth
        emptyPeriodCard.shadowOpacity = StatePresentation.cardShadowOpacity
        emptyPeriodCard.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.isHidden = true

        let iconWell = NSView()
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = StatePresentation.iconWellRadius
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(StatePresentation.accentSoft)
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        let icon = StateSymbolView(image: NSImage(systemSymbolName: "chart.line.uptrend.xyaxis", accessibilityDescription: nil)!)
        icon.contentTintColor = StatePresentation.accent
        icon.symbolConfiguration = .init(pointSize: StatePresentation.iconPointSize, weight: .semibold)
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        emptyPeriodTitle.font = InsightType.system(17, .semibold)
        emptyPeriodTitle.textColor = StatePresentation.ink
        emptyPeriodTitle.lineBreakMode = .byWordWrapping
        emptyPeriodTitle.maximumNumberOfLines = 0

        emptyPeriodDetail.font = InsightType.system(13, .regular)
        emptyPeriodDetail.textColor = StatePresentation.secondary
        emptyPeriodDetail.maximumNumberOfLines = 0
        emptyPeriodDetail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyOpenReplayButton.target = self
        emptyOpenReplayButton.action = #selector(openCurrentReplay)
        emptyJumpButton.target = self
        emptyJumpButton.action = #selector(performEmptyJump)

        let actions = NSStackView(views: [emptyOpenReplayButton, emptyJumpButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10

        let textStack = NSStackView(views: [emptyPeriodTitle, emptyPeriodDetail, actions])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 6
        textStack.setCustomSpacing(12, after: emptyPeriodDetail)

        let row = NSStackView(views: [iconWell, textStack])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.addSubview(row)
        NSLayoutConstraint.activate([
            iconWell.widthAnchor.constraint(equalToConstant: 36),
            iconWell.heightAnchor.constraint(equalToConstant: 36),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: emptyPeriodCard.leadingAnchor, constant: 22),
            row.trailingAnchor.constraint(equalTo: emptyPeriodCard.trailingAnchor, constant: -22),
            row.topAnchor.constraint(equalTo: emptyPeriodCard.topAnchor, constant: 20),
            row.bottomAnchor.constraint(equalTo: emptyPeriodCard.bottomAnchor, constant: -20),
            emptyPeriodTitle.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),
            emptyPeriodDetail.widthAnchor.constraint(equalTo: textStack.widthAnchor)
        ])
    }

    private func updateCompactLayout() {
        guard missingStateView == nil, bounds.width > 0, bounds.height > 0 else { return }
        let compact = bounds.width <= 760 || bounds.height <= 700
        guard compact != isCompactLayout else { return }
        isCompactLayout = compact
        titleLabel.font = InsightType.system(compact ? 24 : 30, .bold)
        titleLabel.toolTip = compact ? subtitleLabel.stringValue : nil
        subtitleLabel.isHidden = compact
        rankHintLabel.isHidden = compact
        contentTopConstraint?.constant = compact ? 12 : 18
        contentStack.spacing = compact ? 10 : 15
        sectionGroup.spacing = compact ? 6 : 9
        controlsTopConstraint?.constant = compact ? 7 : 10
        dividerTopConstraint?.constant = compact ? 5 : 8
        stripTopConstraint?.constant = compact ? 4 : 6
        stripBottomConstraint?.constant = compact ? -5 : -7
        coverageCard.setCompact(compact)
    }

    override func layout() {
        updateCompactLayout()
        super.layout()
        updateTimelineScrollAffordances()
    }

    private func configureTimelineButton(
        _ button: NSButton,
        symbol: String,
        label: String,
        toolTip: String,
        action: Selector
    ) {
        button.isBordered = false
        button.bezelStyle = .inline
        button.setButtonType(.momentaryChange)
        button.focusRingType = .default
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        button.contentTintColor = InsightsTone.secondary
        button.toolTip = toolTip
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func updateTimelineScrollAffordances() {
        guard timelineScroll.documentView != nil else { return }
        let docWidth = timelineScroll.documentView?.frame.width ?? 0
        let viewport = timelineScroll.contentView.bounds.width
        let overflow = docWidth > viewport + 1 && viewport > 1
        let x = timelineScroll.contentView.bounds.origin.x
        let maxX = max(0, docWidth - viewport)
        let canBack = overflow && x > 1
        let canForward = overflow && x < maxX - 1
        timelineBackButton.isHidden = !overflow
        timelineForwardButton.isHidden = !overflow
        timelineBackWidth?.constant = overflow ? 22 : 0
        timelineForwardWidth?.constant = overflow ? 22 : 0
        timelineBackGap?.constant = overflow ? 4 : 0
        timelineBackButton.isEnabled = canBack
        timelineForwardButton.isEnabled = canForward
        timelineBackButton.contentTintColor = canBack ? InsightsTone.secondary : InsightsTone.tertiary
        timelineForwardButton.contentTintColor = canForward ? InsightsTone.secondary : InsightsTone.tertiary
    }

    @objc private func scrollTimelineEarlier() {
        scrollTimeline(by: -1)
    }

    @objc private func scrollTimelineLater() {
        scrollTimeline(by: 1)
    }

    private func scrollTimeline(by direction: CGFloat) {
        guard let document = timelineScroll.documentView else { return }
        let clip = timelineScroll.contentView
        let maxX = max(0, document.frame.width - clip.bounds.width)
        let step = max(120, clip.bounds.width * 0.6)
        let target = min(max(0, clip.bounds.origin.x + direction * step), maxX)
        clip.scroll(to: NSPoint(x: target, y: clip.bounds.origin.y))
        timelineScroll.reflectScrolledClipView(clip)
        updateTimelineScrollAffordances()
    }

    // MARK: Period & filter state

    var periodKeys: [String] { periods.map(\.key) }

    var timelineChipViews: [NSView] { timelineChips }

    func timelineChipView(for key: String) -> NSView? {
        timelineChips.first { $0.periodKey == key }
    }

    func selectPeriod(key: String) {
        guard periods.contains(where: { $0.key == key }) else { return }
        applyPeriod(key: key, scrollToTop: true, animated: true)
    }

    func setKindFilter(_ kind: String?) {
        let normalized = kind?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (normalized?.isEmpty == true) ? nil : normalized
        guard target != selectedKindFilter else {
            selectedKindFilter = nil
            renderCurrentPeriodInsights(animated: true)
            return
        }
        selectedKindFilter = target
        renderCurrentPeriodInsights(animated: true)
    }

    /// Negative step moves to an older period; positive moves newer.
    @discardableResult
    func stepPeriod(_ delta: Int) -> Bool {
        guard let key = selectedPeriodKey, let index = periods.firstIndex(where: { $0.key == key }) else { return false }
        let target = index + delta
        guard periods.indices.contains(target) else { return false }
        applyPeriod(key: periods[target].key, scrollToTop: true, animated: true)
        return true
    }

    private func applyPeriod(key: String, scrollToTop: Bool, animated: Bool) {
        guard let index = periods.firstIndex(where: { $0.key == key }) else { return }
        let period = periods[index]
        selectedPeriodKey = key
        let title = InsightPresentation.periodTitle(for: key)
        periodButton.setTitle(title)
        periodButton.menuItems = periods.reversed().map { item in
            let count = rankedByPeriod[item.key]?.count ?? 0
            let suffix = count == 0 ? "no insights" : "\(count) \(count == 1 ? "insight" : "insights")"
            let kindTag = InsightPresentation.isYearKey(item.key) ? " · Year" : ""
            let partialTag = item.partial ? " · Partial" : ""
            return InsightPeriodPickerButton.InsightPeriodMenuItem(
                key: item.key,
                title: "\(InsightPresentation.periodTitle(for: item.key))\(kindTag)\(partialTag) · \(suffix)",
                selected: item.key == key
            )
        }
        previousButton.isEnabled = index > 0
        nextButton.isEnabled = index < periods.count - 1
        latestButton.isHidden = index == periods.count - 1
        periodPositionLabel.stringValue = "Period \(index + 1) of \(periods.count)"

        for chip in timelineChips {
            chip.isCurrent = chip.periodKey == key
        }
        if let activeChip = timelineChips.first(where: { $0.periodKey == key }) {
            timelineScroll.selectedChip = activeChip
            timelineScroll.layoutSubtreeIfNeeded()
            timelineScroll.revealSelection()
        }
        updateTimelineScrollAffordances()

        let through = archive?.through ?? ""
        let throughText = InsightPresentation.formattedDate(through)
        let countLabel = "\(allInsights.count) \(allInsights.count == 1 ? "insight" : "insights")"
        let sourceSummary = "Through \(throughText) · \(countLabel)"
        let provenance = InsightPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: through,
            insightCount: allInsights.count
        )
        let tooltip = sourcePath.map {
            "\(provenance)\n\($0)\nreplay.json (recorded totals) + insights.json (derived signals)"
        } ?? provenance
        coverageCard.update(period: period, sourceSummary: sourceSummary, sourceToolTip: tooltip)

        // Reset filter only if switching periods leaves the active filter with zero results across this period.
        let ranked = rankedByPeriod[key] ?? []
        if let activeFilter = selectedKindFilter,
           InsightPresentation.filterInsights(ranked, kind: activeFilter).isEmpty {
            selectedKindFilter = nil
        }

        openReplayButton.setAccessibilityLabel("Open Replay for \(title)")
        openReplayButton.toolTip = "Open Replay at \(title)"
        emptyOpenReplayButton.title = "Open \(title) Replay"
        emptyOpenReplayButton.setAccessibilityLabel("Open Replay for \(title)")
        emptyOpenReplayButton.invalidateIntrinsicContentSize()

        renderCurrentPeriodInsights(animated: animated)

        if scrollToTop {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func renderCurrentPeriodInsights(animated: Bool) {
        guard let key = selectedPeriodKey else { return }
        let title = InsightPresentation.periodTitle(for: key)
        let ranked = rankedByPeriod[key] ?? []
        let kinds = InsightPresentation.availableKinds(in: ranked)

        // Capture the currently displayed hero fractions before the card set
        // changes so a period or filter switch can spring from what was visible.
        var previousComparisonFractions: [String: InsightComparisonFractions] = [:]
        if animated && !InsightMetalRuntime.reduceMotion {
            for card in cards where previousComparisonFractions[card.insight.kind] == nil {
                if let fractions = card.visibleComparisonFractions {
                    previousComparisonFractions[card.insight.kind] = fractions
                }
            }
        }

        rebuildFilterBar(kinds: kinds, totalCount: ranked.count)

        displayedInsights = InsightPresentation.filterInsights(ranked, kind: selectedKindFilter)
        for view in cardsStack.arrangedSubviews {
            cardsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let periodIsPartial = periods.first(where: { $0.key == key })?.partial ?? false
        if selectedKindFilter == nil, let cached = cachedCardsByPeriod[key], cached.count == displayedInsights.count {
            cards = cached
        } else {
            let built = displayedInsights.enumerated().map { index, insight -> InsightCardView in
                let card = InsightCardView(insight: insight, rank: index + 1, periodIsPartial: periodIsPartial)
                card.onOpenReplay = { [weak self] item in
                    self?.onOpenReplay?(item.period)
                }
                return card
            }
            if selectedKindFilter == nil {
                cachedCardsByPeriod[key] = built
                cachedCardPeriodOrder.removeAll { $0 == key }
                cachedCardPeriodOrder.append(key)
                while cachedCardPeriodOrder.count > 4 {
                    let evicted = cachedCardPeriodOrder.removeFirst()
                    cachedCardsByPeriod.removeValue(forKey: evicted)
                }
            }
            cards = built
        }
        for card in cards {
            cardsStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
        }
        if !previousComparisonFractions.isEmpty {
            for card in cards {
                if let from = previousComparisonFractions[card.insight.kind] {
                    card.applyComparisonMorph(from: from, animated: animated)
                }
            }
        }

        let count = displayedInsights.count
        sectionCountLabel.stringValue = InsightPresentation.sectionCountText(
            displayed: count,
            total: ranked.count,
            filterName: selectedKindFilter.map(InsightPresentation.kindLabel),
            title: title
        )

        cardsStack.isHidden = count == 0
        emptyPeriodCard.isHidden = count > 0

        if let filter = selectedKindFilter, ranked.count > 0 {
            emptyPeriodTitle.stringValue = "No \(InsightPresentation.kindLabel(filter)) insights for \(title)"
            emptyPeriodDetail.stringValue = "Clear the active filter to view all \(ranked.count) ranked insights for this period."
            emptyJumpTargetKey = nil
            emptyJumpButton.title = "Show all signals"
            emptyJumpButton.isHidden = false
        } else {
            emptyPeriodTitle.stringValue = "No ranked insights for \(title)"
            emptyPeriodDetail.stringValue = "Browse another period or open Replay for this period to explore its recorded listening history."
            if let nearest = InsightPresentation.nearestPeriodWithInsights(from: key, in: periods, insights: allInsights) {
                emptyJumpTargetKey = nearest.key
                emptyJumpButton.title = "Jump to \(InsightPresentation.periodTitle(for: nearest.key)) →"
                emptyJumpButton.isHidden = false
                emptyJumpButton.invalidateIntrinsicContentSize()
            } else {
                emptyJumpTargetKey = nil
                emptyJumpButton.isHidden = true
            }
        }

        guard animated, !Motion.systemReduceMotion else {
            Motion.settle(cardsStack)
            Motion.settle(emptyPeriodCard)
            return
        }
        Motion.pulse(cardsStack, from: 0.72, duration: Motion.quick, curve: .enter)
        Motion.pulse(emptyPeriodCard, from: 0.72, duration: Motion.quick, curve: .enter)
    }

    private func rebuildFilterBar(kinds: [String], totalCount: Int) {
        filterRow.subviews.forEach { $0.removeFromSuperview() }
        filterRow.needsLayout = true
        guard kinds.count > 1, totalCount > 1 else {
            filterRow.isHidden = true
            return
        }
        filterRow.isHidden = false
        let allPill = InsightFilterPill(title: "All (\(totalCount))", filterKey: nil)
        allPill.isSelectedPill = selectedKindFilter == nil
        allPill.target = self
        allPill.action = #selector(selectFilterPill(_:))
        filterRow.addSubview(allPill)

        for kind in kinds {
            let pill = InsightFilterPill(title: InsightPresentation.kindLabel(kind), filterKey: kind)
            pill.isSelectedPill = selectedKindFilter == kind
            pill.target = self
            pill.action = #selector(selectFilterPill(_:))
            filterRow.addSubview(pill)
        }
        if selectedKindFilter != nil {
            clearFilterButton.isHidden = false
            filterRow.addSubview(clearFilterButton)
        } else {
            clearFilterButton.isHidden = true
        }
    }

    /// Restores the newest-period default state used when the section is entered.
    func resetForReentry() {
        guard let latest = periods.last?.key else { return }
        if selectedPeriodKey == latest && selectedKindFilter == nil { return }
        selectedKindFilter = nil
        applyPeriod(key: latest, scrollToTop: false, animated: false)
    }

    // MARK: Actions

    @objc private func showOlderPeriod() {
        _ = stepPeriod(-1)
        refocus()
    }

    @objc private func showNewerPeriod() {
        _ = stepPeriod(1)
        refocus()
    }

    @objc private func jumpToLatest() {
        guard let latest = periods.last?.key else { return }
        selectPeriod(key: latest)
        refocus()
    }

    @objc private func selectTimelineChip(_ sender: InsightTimelineChip) {
        selectPeriod(key: sender.periodKey)
        refocus()
    }

    @objc private func selectFilterPill(_ sender: InsightFilterPill) {
        setKindFilter(sender.filterKey)
        refocus()
    }

    @objc private func clearFilter() {
        setKindFilter(nil)
        refocus()
    }

    @objc private func performEmptyJump() {
        if let target = emptyJumpTargetKey {
            selectPeriod(key: target)
        } else {
            setKindFilter(nil)
        }
        refocus()
    }

    @objc private func openCurrentReplay() {
        guard let key = selectedPeriodKey else { return }
        onOpenReplay?(key)
    }
}
