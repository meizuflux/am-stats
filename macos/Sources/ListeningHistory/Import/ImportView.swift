import AppKit

// MARK: - Step row

enum ImportStepRowStatus: Equatable {
    case pending
    case active
    case done
    case failed
    case skipped
}

@MainActor
final class ImportStepRow: NSView {
    let indicatorLabel = NSTextField(labelWithString: "")
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    private(set) var status: ImportStepRowStatus = .pending

    init(title: String, isOptional: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous

        indicatorLabel.font = FontSupport.system(size: 12, weight: .semibold)
        indicatorLabel.alignment = .center
        indicatorLabel.translatesAutoresizingMaskIntoConstraints = false
        indicatorLabel.widthAnchor.constraint(equalToConstant: 18).isActive = true

        titleLabel.stringValue = title
        titleLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.stringValue = isOptional ? "optional" : ""
        detailLabel.font = FontSupport.system(size: 11)
        detailLabel.textColor = Theme.textTertiary
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(indicatorLabel)
        addSubview(titleLabel)
        addSubview(detailLabel)
        NSLayoutConstraint.activate([
            indicatorLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            indicatorLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: indicatorLabel.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            detailLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            heightAnchor.constraint(equalToConstant: 30)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setStatus(.pending)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setStatus(_ newStatus: ImportStepRowStatus) {
        status = newStatus
        let statusText: String
        switch newStatus {
        case .pending:
            indicatorLabel.stringValue = "○"
            statusText = "pending"
        case .active:
            indicatorLabel.stringValue = "●"
            statusText = "in progress"
        case .done:
            indicatorLabel.stringValue = "✓"
            statusText = "completed"
        case .failed:
            indicatorLabel.stringValue = "✕"
            statusText = "failed"
        case .skipped:
            indicatorLabel.stringValue = "–"
            statusText = "skipped"
        }
        indicatorLabel.setAccessibilityElement(false)
        let detail = detailLabel.stringValue
        setAccessibilityLabel(detail.isEmpty
            ? "\(titleLabel.stringValue), \(statusText)"
            : "\(titleLabel.stringValue), \(detail), \(statusText)")
        applyAppearance()
    }

    func applyAppearance() {
        wantsLayer = true
        switch status {
        case .pending:
            indicatorLabel.textColor = Theme.textTertiary
            titleLabel.textColor = Theme.textSecondary
            layer?.backgroundColor = NSColor.clear.cgColor
        case .active:
            indicatorLabel.textColor = Theme.raspberry
            titleLabel.textColor = Theme.textPrimary
            layer?.backgroundColor = Theme.raspberryTint.cgColor
        case .done:
            indicatorLabel.textColor = Theme.onboardingSuccessText
            titleLabel.textColor = Theme.textPrimary
            layer?.backgroundColor = NSColor.clear.cgColor
        case .failed:
            indicatorLabel.textColor = Theme.onboardingFailureText
            titleLabel.textColor = Theme.textPrimary
            layer?.backgroundColor = Theme.onboardingErrorBackground.cgColor
        case .skipped:
            indicatorLabel.textColor = Theme.textTertiary
            titleLabel.textColor = Theme.textTertiary
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - Glass status pill

@MainActor
private final class ImportStatusPill: NSView {
    private let iconLabel = NSTextField(labelWithString: "")
    private let textLabel = NSTextField(labelWithString: "")

    init(icon: String, text: String, tint: NSColor, fill: NSColor, border: NSColor) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border.cgColor

        iconLabel.stringValue = icon
        iconLabel.font = FontSupport.system(size: 11, weight: .semibold)
        iconLabel.textColor = tint
        iconLabel.translatesAutoresizingMaskIntoConstraints = false

        textLabel.stringValue = text
        textLabel.font = FontSupport.system(size: 11.5, weight: .medium)
        textLabel.textColor = Theme.textPrimary
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconLabel)
        addSubview(textLabel)
        NSLayoutConstraint.activate([
            iconLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            textLabel.leadingAnchor.constraint(equalTo: iconLabel.trailingAnchor, constant: 6),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 24)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Import view

@MainActor
final class ImportView: NSView {
    struct Step: Equatable {
        let id: String
        let title: String
        let isOptional: Bool
    }

    enum State: Equatable {
        case idle
        case running(stepIndex: Int, total: Int, stepTitle: String)
        case failed(message: String, details: String)
        case succeeded(dataDir: String)
        case cancelled
    }

    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?
    var onChooseAnotherFolder: (() -> Void)?
    var onBackToWelcome: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onOpenDashboard: (() -> Void)?
    var onReturnToDashboard: (() -> Void)?
    var onToggleFetchArtwork: ((Bool) -> Void)?

    let titleLabel = NSTextField(labelWithString: "Importing your listening history")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let statusLabel = NSTextField(wrappingLabelWithString: "Preparing…")
    let metricLabel = NSTextField(labelWithString: "")
    let progressIndicator = NSProgressIndicator()
    let determinateProgressBar = NSProgressIndicator()
    let fetchArtworkCheckbox = NSButton(checkboxWithTitle: ArtworkPrivacyCopy.toggleTitle, target: nil, action: nil)
    let fetchArtworkDisclosure = NSTextField(wrappingLabelWithString: ArtworkPrivacyCopy.shortDisclosure)
    let stepsStack = NSStackView()
    let logTextView = NSTextView()
    let logScrollView = NSScrollView()
    let errorBox = NSView()
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let errorDetailsLabel = NSTextField(wrappingLabelWithString: "")
    let cancelButton = NSButton(title: "Cancel Import", target: nil, action: nil)
    let retryButton = NSButton(title: "Retry Import", target: nil, action: nil)
    let chooseFolderButton = NSButton(title: "Choose Another Folder", target: nil, action: nil)
    let backToWelcomeButton = NSButton(title: "Back to Welcome", target: nil, action: nil)
    let returnToDashboardButton = NSButton(title: "Return to Dashboard", target: nil, action: nil)
    let openFolderButton = NSButton(title: "Open Data Folder", target: nil, action: nil)
    let openDashboardButton = NSButton(title: "Explore history", target: nil, action: nil)
    let stepperView = ImportStepperView()
    let heroView = ImportFlowView(frame: .zero)
    let statusPillsStack = NSStackView()
    let summaryStack = NSStackView()
    let contentStack = NSStackView()

    private(set) var steps: [Step] = []
    private(set) var stepRows: [ImportStepRow] = []
    private(set) var state: State = .idle
    private(set) var activeStepIndex: Int?
    private(set) var logText: String = ""
    private(set) var currentPhase: ImportPhase = .prepare
    private(set) var lastSummary: ImportSummary?
    private(set) var isDetailsExpanded: Bool = false
    private(set) var stageStatuses: [String: ImportStageStatus] = [:]
    private(set) var cachedStages: Set<String> = []
    private(set) var hasExistingDashboard: Bool = false

    private var skippedOptionalStepIndices: Set<Int> = []
    private var completedPhases: Set<ImportPhase> = [.select]
    private var logLines: [String] = []
    private var logFlushScheduled = false
    private var lastDataDir: String = ""
    private var lastFraction: Double = 0
    private static let maxLogLines = 500
    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private let glassCard = LiquidGlassSurfaceView(
        configuration: LiquidGlassSurfaceView.Configuration(
            style: .regular,
            cornerRadius: 20,
            tintColor: NSColor(hex: 0x1B1B1F, alpha: 0.65),
            interactive: false,
            fallbackMaterial: .hudWindow,
            fallbackColor: NSColor(hex: 0x1B1B1F, alpha: 0.94),
            fallbackBorderColor: NSColor(hex: 0xFFFFFF, alpha: 0.08),
            fallbackBorderWidth: 0.75
        )
    )
    private let diagnostics = NSStackView()
    private let diagnosticsMetaLabel = NSTextField(wrappingLabelWithString: "")
    private let detailsButton = NSButton(title: "View import details", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(steps: [Step], inputPath: String, dataDir: String) {
        lastDataDir = dataDir
        rebuildStepRows(from: steps)
        subtitleLabel.stringValue = "Source: \(inputPath)\nWriting to: \(dataDir)"
        logLines.removeAll()
        logFlushScheduled = false
        logText = ""
        logTextView.string = ""
        stageStatuses.removeAll()
        cachedStages.removeAll()
        completedPhases = [.select]
        lastSummary = nil
        lastFraction = 0
        metricLabel.stringValue = ""
        metricLabel.isHidden = true
        determinateProgressBar.doubleValue = 0
        diagnosticsMetaLabel.stringValue = ""
        diagnosticsMetaLabel.isHidden = true
        summaryStack.isHidden = true
        refreshStatusPills()
        detailsButton.state = .off
        toggleDetails()
        apply(.idle)
    }

    func setHasExistingDashboard(_ hasExisting: Bool) {
        hasExistingDashboard = hasExisting
        switch state {
        case .failed, .cancelled:
            returnToDashboardButton.isHidden = !hasExisting
        default:
            returnToDashboardButton.isHidden = true
        }
    }

    private func rebuildStepRows(from newSteps: [Step]) {
        self.steps = newSteps
        self.activeStepIndex = nil
        skippedOptionalStepIndices.removeAll()
        stepRows.forEach { $0.removeFromSuperview() }
        stepRows = newSteps.map { ImportStepRow(title: $0.title, isOptional: $0.isOptional) }
        for row in stepRows { stepsStack.addArrangedSubview(row) }
    }

    private func applyAppearanceColors() {
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor
        errorBox.layer?.backgroundColor = Theme.onboardingErrorBackground.cgColor
        errorBox.layer?.borderColor = Theme.onboardingErrorBorder.cgColor
        errorBox.layer?.borderWidth = 0.75
        errorLabel.textColor = Theme.onboardingErrorText
        errorDetailsLabel.textColor = Theme.onboardingErrorDetailText
        titleLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textSecondary
        statusLabel.textColor = Theme.textPrimary
        metricLabel.textColor = Theme.raspberryDeep
        diagnosticsMetaLabel.textColor = Theme.textTertiary
        logScrollView.backgroundColor = NSColor(hex: 0x151518)
        logScrollView.layer?.backgroundColor = NSColor(hex: 0x151518).cgColor
        logScrollView.layer?.borderColor = NSColor(hex: 0xFFFFFF, alpha: 0.06).cgColor
        logScrollView.layer?.borderWidth = 0.75
        logTextView.textColor = Theme.textSecondary
        cancelButton.contentTintColor = Theme.textPrimary
        retryButton.bezelColor = Theme.raspberry
        chooseFolderButton.contentTintColor = Theme.textPrimary
        backToWelcomeButton.contentTintColor = Theme.textPrimary
        returnToDashboardButton.contentTintColor = Theme.textPrimary
        openFolderButton.contentTintColor = Theme.textPrimary
        openDashboardButton.bezelColor = Theme.raspberry
        updateDetailsButtonAppearance()
        for row in stepRows { row.applyAppearance() }
    }

    private func updateDetailsButtonAppearance() {
        let expanded = detailsButton.state == .on
        let title = expanded ? "Hide import details" : "View import details"
        let color = expanded ? Theme.textPrimary : Theme.textSecondary
        detailsButton.title = title
        detailsButton.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: FontSupport.system(size: 11.5, weight: .medium),
            .foregroundColor: color
        ])
        detailsButton.image = NSImage(
            systemSymbolName: expanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: nil
        )
        detailsButton.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        detailsButton.imagePosition = .imageTrailing
        detailsButton.contentTintColor = color
        detailsButton.setAccessibilityLabel(title)
    }

    private func build() {
        wantsLayer = true
        appearance = DarkAppearance.aqua

        titleLabel.font = FontSupport.system(size: 26, weight: .semibold)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = FontSupport.system(size: 11.5)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.maximumNumberOfLines = 2
        subtitleLabel.isSelectable = true
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        statusLabel.font = FontSupport.system(size: 13, weight: .medium)
        statusLabel.textColor = Theme.textPrimary
        statusLabel.maximumNumberOfLines = 0

        metricLabel.font = FontSupport.monospacedDigit(size: 12.5, weight: .semibold)
        metricLabel.textColor = Theme.raspberryDeep
        metricLabel.isHidden = true

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isIndeterminate = true
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.widthAnchor.constraint(equalToConstant: 16).isActive = true
        progressIndicator.heightAnchor.constraint(equalToConstant: 16).isActive = true

        determinateProgressBar.style = .bar
        determinateProgressBar.controlSize = .small
        determinateProgressBar.isIndeterminate = false
        determinateProgressBar.minValue = 0
        determinateProgressBar.maxValue = 1
        determinateProgressBar.doubleValue = 0
        determinateProgressBar.wantsLayer = true
        determinateProgressBar.layer?.cornerRadius = 3
        determinateProgressBar.layer?.masksToBounds = true
        determinateProgressBar.translatesAutoresizingMaskIntoConstraints = false
        determinateProgressBar.setAccessibilityIdentifier("import.determinateProgress")
        determinateProgressBar.setAccessibilityLabel("Import progress")

        let statusRow = NSStackView(views: [progressIndicator, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8

        statusPillsStack.orientation = .horizontal
        statusPillsStack.alignment = .centerY
        statusPillsStack.spacing = 8
        statusPillsStack.isHidden = true

        summaryStack.orientation = .horizontal
        summaryStack.distribution = .fillEqually
        summaryStack.alignment = .centerY
        summaryStack.spacing = 12
        summaryStack.isHidden = true
        summaryStack.setAccessibilityIdentifier("import.summary")

        stepsStack.orientation = .vertical
        stepsStack.alignment = .leading
        stepsStack.spacing = 3
        stepsStack.translatesAutoresizingMaskIntoConstraints = false

        // Error details
        errorBox.wantsLayer = true
        errorBox.layer?.cornerRadius = 10
        errorBox.layer?.cornerCurve = .continuous
        errorBox.layer?.borderWidth = 0.75
        errorBox.translatesAutoresizingMaskIntoConstraints = false
        errorBox.isHidden = true

        errorLabel.font = FontSupport.system(size: 13, weight: .semibold)
        errorLabel.maximumNumberOfLines = 0
        errorLabel.isSelectable = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        errorDetailsLabel.font = FontSupport.system(size: 11)
        errorDetailsLabel.maximumNumberOfLines = 0
        errorDetailsLabel.isSelectable = true
        errorDetailsLabel.translatesAutoresizingMaskIntoConstraints = false

        errorBox.addSubview(errorLabel)
        errorBox.addSubview(errorDetailsLabel)
        NSLayoutConstraint.activate([
            errorLabel.leadingAnchor.constraint(equalTo: errorBox.leadingAnchor, constant: 12),
            errorLabel.trailingAnchor.constraint(equalTo: errorBox.trailingAnchor, constant: -12),
            errorLabel.topAnchor.constraint(equalTo: errorBox.topAnchor, constant: 10),
            errorDetailsLabel.leadingAnchor.constraint(equalTo: errorLabel.leadingAnchor),
            errorDetailsLabel.trailingAnchor.constraint(equalTo: errorLabel.trailingAnchor),
            errorDetailsLabel.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: 4),
            errorDetailsLabel.bottomAnchor.constraint(equalTo: errorBox.bottomAnchor, constant: -10)
        ])

        // Aggregate-only streaming log
        logScrollView.translatesAutoresizingMaskIntoConstraints = false
        logScrollView.hasVerticalScroller = true
        logScrollView.borderType = .noBorder
        logScrollView.drawsBackground = true
        logScrollView.backgroundColor = NSColor(hex: 0x151518)
        logScrollView.wantsLayer = true
        logScrollView.layer?.cornerRadius = 10
        logScrollView.layer?.cornerCurve = .continuous

        logTextView.isEditable = false
        logTextView.isSelectable = true
        logTextView.drawsBackground = false
        logTextView.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        logTextView.textColor = Theme.textSecondary
        logTextView.textContainerInset = NSSize(width: 10, height: 8)
        logTextView.isVerticallyResizable = true
        logTextView.isHorizontallyResizable = false
        logTextView.autoresizingMask = [.width]
        logTextView.textContainer?.widthTracksTextView = true
        logTextView.setAccessibilityIdentifier("import.log")
        logScrollView.documentView = logTextView

        diagnosticsMetaLabel.font = FontSupport.system(size: 11)
        diagnosticsMetaLabel.maximumNumberOfLines = 2
        diagnosticsMetaLabel.isHidden = true

        // Footer buttons
        style(primary: cancelButton, isPrimary: false)
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.setAccessibilityIdentifier("import.cancel")

        style(primary: retryButton, isPrimary: true)
        retryButton.target = self
        retryButton.action = #selector(retryClicked)
        retryButton.setAccessibilityIdentifier("import.retry")

        style(primary: chooseFolderButton, isPrimary: false)
        chooseFolderButton.target = self
        chooseFolderButton.action = #selector(chooseFolderClicked)
        chooseFolderButton.setAccessibilityIdentifier("import.chooseFolder")
        chooseFolderButton.setAccessibilityLabel("Choose Another Folder")
        chooseFolderButton.toolTip = "Choose a different Apple Music export folder"

        style(primary: backToWelcomeButton, isPrimary: false)
        backToWelcomeButton.target = self
        backToWelcomeButton.action = #selector(backToWelcomeClicked)
        backToWelcomeButton.setAccessibilityIdentifier("import.backToWelcome")
        backToWelcomeButton.setAccessibilityLabel("Back to Welcome")
        backToWelcomeButton.toolTip = "Return to the Welcome screen"

        style(primary: returnToDashboardButton, isPrimary: false)
        returnToDashboardButton.target = self
        returnToDashboardButton.action = #selector(returnToDashboardClicked)
        returnToDashboardButton.setAccessibilityIdentifier("import.returnToDashboard")
        returnToDashboardButton.setAccessibilityLabel("Return to Dashboard")
        returnToDashboardButton.toolTip = "Return to your existing dashboard"
        returnToDashboardButton.isHidden = true

        style(primary: openFolderButton, isPrimary: false)
        openFolderButton.target = self
        openFolderButton.action = #selector(openFolderClicked)
        openFolderButton.setAccessibilityIdentifier("import.openFolder")

        style(primary: openDashboardButton, isPrimary: true)
        openDashboardButton.target = self
        openDashboardButton.action = #selector(openDashboardClicked)
        openDashboardButton.setAccessibilityIdentifier("import.openDashboard")

        fetchArtworkCheckbox.state = .on
        fetchArtworkCheckbox.font = FontSupport.system(size: 12.5, weight: .medium)
        fetchArtworkCheckbox.target = self
        fetchArtworkCheckbox.action = #selector(fetchArtworkToggled(_:))
        fetchArtworkCheckbox.setAccessibilityIdentifier("import.fetchArtwork")
        fetchArtworkCheckbox.setAccessibilityHelp(ArtworkPrivacyCopy.disclosure)

        fetchArtworkDisclosure.font = FontSupport.system(size: 11)
        fetchArtworkDisclosure.textColor = Theme.textTertiary
        fetchArtworkDisclosure.maximumNumberOfLines = 2
        fetchArtworkDisclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let artworkOptionStack = NSStackView(views: [fetchArtworkCheckbox, fetchArtworkDisclosure])
        artworkOptionStack.orientation = .vertical
        artworkOptionStack.alignment = .leading
        artworkOptionStack.spacing = 2
        artworkOptionStack.translatesAutoresizingMaskIntoConstraints = false

        let buttons = NSStackView(views: [
            openDashboardButton, cancelButton, retryButton, chooseFolderButton,
            returnToDashboardButton, backToWelcomeButton, openFolderButton
        ])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 10

        detailsButton.isBordered = false
        detailsButton.setButtonType(.pushOnPushOff)
        detailsButton.font = FontSupport.system(size: 11.5, weight: .medium)
        detailsButton.contentTintColor = Theme.textSecondary
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails)
        updateDetailsButtonAppearance()
        detailsButton.setAccessibilityIdentifier("import.details")
        detailsButton.setAccessibilityHelp("Show import steps, cache hits, skipped stages, and aggregate logs")

        statusRow.addArrangedSubview(NSView())
        statusRow.addArrangedSubview(metricLabel)
        statusRow.addArrangedSubview(detailsButton)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stepScroll = NSScrollView()
        stepScroll.drawsBackground = false
        stepScroll.hasVerticalScroller = true
        stepScroll.documentView = stepsStack
        stepScroll.translatesAutoresizingMaskIntoConstraints = false
        diagnostics.orientation = .horizontal
        diagnostics.alignment = .top
        diagnostics.spacing = 12
        diagnostics.addArrangedSubview(stepScroll)
        diagnostics.addArrangedSubview(logScrollView)
        diagnostics.isHidden = true

        // Fixed footprint so toggling details keeps primary actions stationary.
        let preview = NSView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        for subview in [heroView, diagnostics] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            preview.addSubview(subview)
            NSLayoutConstraint.activate([
                subview.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
                subview.topAnchor.constraint(equalTo: preview.topAnchor),
                subview.bottomAnchor.constraint(equalTo: preview.bottomAnchor)
            ])
        }

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(preview)
        contentStack.addArrangedSubview(determinateProgressBar)
        contentStack.addArrangedSubview(statusPillsStack)
        contentStack.addArrangedSubview(summaryStack)
        contentStack.addArrangedSubview(statusRow)
        contentStack.addArrangedSubview(diagnosticsMetaLabel)
        contentStack.addArrangedSubview(errorBox)
        contentStack.addArrangedSubview(artworkOptionStack)
        contentStack.addArrangedSubview(buttons)

        glassCard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassCard)
        addSubview(contentStack)
        addSubview(stepperView)

        let preferredCardWidth = glassCard.widthAnchor.constraint(equalToConstant: 760)
        preferredCardWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            glassCard.centerXAnchor.constraint(equalTo: centerXAnchor),
            glassCard.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -24),
            glassCard.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            glassCard.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28),
            glassCard.widthAnchor.constraint(lessThanOrEqualToConstant: 760),
            preferredCardWidth,

            contentStack.topAnchor.constraint(equalTo: glassCard.topAnchor, constant: 26),
            contentStack.bottomAnchor.constraint(equalTo: glassCard.bottomAnchor, constant: -24),
            contentStack.leadingAnchor.constraint(equalTo: glassCard.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(equalTo: glassCard.trailingAnchor, constant: -28),

            titleLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            preview.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            preview.heightAnchor.constraint(equalToConstant: 152),
            determinateProgressBar.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            statusPillsStack.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            summaryStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            statusRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            diagnosticsMetaLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            errorBox.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            stepScroll.widthAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 0.4),
            stepScroll.heightAnchor.constraint(equalTo: preview.heightAnchor),
            stepsStack.widthAnchor.constraint(equalTo: stepScroll.contentView.widthAnchor),
            stepsStack.topAnchor.constraint(equalTo: stepScroll.contentView.topAnchor),
            stepsStack.leadingAnchor.constraint(equalTo: stepScroll.contentView.leadingAnchor),
            logScrollView.heightAnchor.constraint(equalTo: preview.heightAnchor),
            artworkOptionStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            fetchArtworkDisclosure.widthAnchor.constraint(equalTo: artworkOptionStack.widthAnchor),

            stepperView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stepperView.widthAnchor.constraint(equalTo: glassCard.widthAnchor),
            stepperView.heightAnchor.constraint(equalToConstant: ImportStepperView.preferredHeight),
            stepperView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
            stepperView.topAnchor.constraint(greaterThanOrEqualTo: glassCard.bottomAnchor, constant: 12)
        ])

        contentStack.setCustomSpacing(8, after: preview)
        contentStack.setCustomSpacing(14, after: errorBox)
        applyAppearanceColors()
        apply(.idle)
    }

    private func style(primary button: NSButton, isPrimary: Bool) {
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = FontSupport.system(size: 13, weight: isPrimary ? .semibold : .medium)
        if isPrimary {
            button.contentTintColor = .white
        }
        button.setContentHuggingPriority(.required, for: .horizontal)
    }

    // MARK: - Protocol v1 Event Handling

    func apply(event: ImportProgressEvent) {
        switch event.type {
        case .plan:
            guard let stageSpecs = event.stages else { return }
            stageStatuses.removeAll()
            cachedStages.removeAll()
            completedPhases = [.select]
            let visibleStages = stageSpecs.filter { $0.enabled || $0.optional }
            let mapped = visibleStages.map { spec in
                Step(id: spec.id, title: spec.title, isOptional: spec.optional)
            }
            rebuildStepRows(from: mapped)
            refreshStatusPills()
            updateDiagnosticsMetaLabel()

        case .phase:
            guard let phase = event.phase else { return }
            currentPhase = phase
            let status = event.phaseStatus ?? .active

            switch status {
            case .done:
                completedPhases.insert(phase)
                stepperView.setPhase(phase, failed: false, completedPhases: completedPhases)
            case .failed:
                stepperView.setPhase(phase, failed: true, completedPhases: completedPhases)
                heroView.setPhase(phase, progress: Float(lastFraction), running: false, failed: true)
            case .skipped:
                stepperView.setPhase(phase, failed: false, completedPhases: completedPhases)
            case .active:
                titleLabel.stringValue = event.headline ?? phase.defaultHeadline
                statusLabel.stringValue = event.detail ?? phase.defaultDetail
                Motion.pulse(titleLabel, duration: Motion.quick)
                stepperView.setPhase(phase, failed: false, completedPhases: completedPhases)
                let running = phase != .ready && phase != .select
                heroView.setPhase(
                    phase,
                    progress: phase == .ready ? 1 : Float(lastFraction),
                    running: running && !heroView.isHidden,
                    failed: false
                )
                statusPillsStack.isHidden = phase != .prepare
                summaryStack.isHidden = phase != .ready
                determinateProgressBar.isHidden = phase == .select || phase == .ready
                if running {
                    progressIndicator.isHidden = false
                    progressIndicator.startAnimation(nil)
                    cancelButton.isHidden = false
                    cancelButton.isEnabled = true
                    retryButton.isHidden = true
                    chooseFolderButton.isHidden = true
                    backToWelcomeButton.isHidden = true
                    returnToDashboardButton.isHidden = true
                    openFolderButton.isHidden = true
                    openDashboardButton.isHidden = true
                    errorBox.isHidden = true
                }
            }
            refreshStatusPills()

        case .progress:
            let phase = event.phase ?? currentPhase
            currentPhase = phase
            let rawFraction = event.overallFraction ?? event.fraction ?? lastFraction
            let clamped = min(max(rawFraction, 0), 1)
            lastFraction = clamped
            determinateProgressBar.doubleValue = clamped
            determinateProgressBar.isHidden = false

            if event.cached == true, let stageID = event.stage {
                cachedStages.insert(stageID)
            }

            if let metric = event.metric {
                let formattedValue = Self.formatInteger(metric.value)
                var text: String
                if let total = metric.total {
                    text = "\(formattedValue) / \(Self.formatInteger(total)) \(metric.label)"
                } else {
                    text = "\(formattedValue) \(metric.label)"
                }
                if event.cached == true {
                    text += " · cached"
                }
                metricLabel.stringValue = text
                metricLabel.isHidden = false
            }

            let stageProgress = Float(min(max(event.fraction ?? clamped, 0), 1))
            heroView.setPhase(phase, progress: stageProgress, running: !heroView.isHidden, failed: false)
            progressIndicator.isHidden = false
            progressIndicator.startAnimation(nil)
            updateDiagnosticsMetaLabel()

        case .stage:
            guard let stageID = event.stage else { return }
            let status = event.stageStatus ?? .started
            stageStatuses[stageID] = status
            if event.cached == true {
                cachedStages.insert(stageID)
            }

            if let index = steps.firstIndex(where: { $0.id == stageID }), index < stepRows.count {
                switch status {
                case .started:
                    activeStepIndex = index
                    stepRows[index].setStatus(.active)
                case .done:
                    stepRows[index].setStatus(.done)
                case .skipped:
                    skippedOptionalStepIndices.insert(index)
                    stepRows[index].setStatus(.skipped)
                case .failed:
                    activeStepIndex = index
                    stepRows[index].setStatus(.failed)
                }
            }
            refreshStatusPills()
            updateDiagnosticsMetaLabel()

        case .log:
            guard let message = event.message else { return }
            let line: String
            switch event.level {
            case .warn, .warning:
                line = "[WARN] \(message)"
            case .error:
                line = "[ERROR] \(message)"
            default:
                line = message
            }
            appendLog(line)

        case .complete:
            guard let summary = event.summary else {
                apply(.succeeded(dataDir: lastDataDir))
                return
            }
            lastSummary = summary
            completedPhases = Set(ImportPhase.allCases)
            currentPhase = .ready
            lastFraction = 1.0
            determinateProgressBar.doubleValue = 1.0
            determinateProgressBar.isHidden = true
            populateSummaryStack(with: summary)
            apply(.succeeded(dataDir: lastDataDir))
            let cacheSuffix = summary.cacheHits > 0 ? " · \(summary.cacheHits) cached" : ""
            statusLabel.stringValue = "\(summary.startDate) – \(summary.endDate) · \(Self.formatInteger(summary.distinctDays)) days\(cacheSuffix)"
            metricLabel.stringValue = ""
            metricLabel.isHidden = true
            summaryStack.isHidden = false
            statusPillsStack.isHidden = true
            stepperView.setPhase(.ready)
            heroView.setPhase(.ready, progress: 1, running: false, failed: false)
            updateDiagnosticsMetaLabel()

        case .error:
            let phase = event.phase ?? currentPhase
            currentPhase = phase
            if let stageID = event.stage {
                stageStatuses[stageID] = .failed
                if let index = steps.firstIndex(where: { $0.id == stageID }), index < stepRows.count {
                    activeStepIndex = index
                    stepRows[index].setStatus(.failed)
                }
            }
            let message = event.message ?? "Import failed."
            let details = event.details ?? ""
            apply(.failed(message: message, details: details))
            stepperView.setPhase(phase, failed: true, completedPhases: completedPhases.count > 1 ? completedPhases : nil)
            heroView.setPhase(phase, progress: Float(lastFraction), running: false, failed: true)
            updateDiagnosticsMetaLabel()
        }
    }

    // MARK: - State transitions

    func apply(_ newState: State) {
        state = newState
        switch newState {
        case .idle:
            currentPhase = .prepare
            titleLabel.stringValue = "Import your listening history"
            heroView.setPhase(.prepare, progress: 0, running: false, failed: false)
            stepperView.setPhase(.prepare)
            skippedOptionalStepIndices.removeAll()
            statusLabel.stringValue = "Ready to import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            determinateProgressBar.isHidden = true
            determinateProgressBar.doubleValue = 0
            statusPillsStack.isHidden = true
            summaryStack.isHidden = true
            errorBox.isHidden = true
            errorLabel.stringValue = ""
            errorDetailsLabel.stringValue = ""
            cancelButton.isHidden = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = true
            backToWelcomeButton.isHidden = true
            returnToDashboardButton.isHidden = true
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""
            resetRows(to: .pending)

        case .running(let stepIndex, let total, let stepTitle):
            titleLabel.stringValue = "Importing your listening history"
            let fraction = Double(stepIndex) / Double(max(1, total))
            lastFraction = max(lastFraction, fraction)
            determinateProgressBar.doubleValue = min(max(lastFraction, 0), 1)
            determinateProgressBar.isHidden = false
            let mappedPhase = inferredPhase(stepIndex: stepIndex, total: total)
            currentPhase = mappedPhase
            stepperView.setPhase(mappedPhase, failed: false, completedPhases: completedPhases.count > 1 ? completedPhases : nil)
            heroView.setPhase(mappedPhase, progress: Float(min(max(lastFraction, 0), 1)), running: !heroView.isHidden, failed: false)
            activeStepIndex = stepIndex
            statusLabel.stringValue = total > 0
                ? "Step \(stepIndex + 1) of \(total): \(stepTitle)"
                : stepTitle
            progressIndicator.isHidden = false
            progressIndicator.startAnimation(nil)
            summaryStack.isHidden = true
            errorBox.isHidden = true
            errorLabel.stringValue = ""
            errorDetailsLabel.stringValue = ""
            cancelButton.isHidden = false
            cancelButton.isEnabled = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = true
            backToWelcomeButton.isHidden = true
            returnToDashboardButton.isHidden = true
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""
            updateRows(active: stepIndex)

        case .failed(let message, let details):
            titleLabel.stringValue = "Import failed"
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: false, failed: true)
            stepperView.setPhase(currentPhase, failed: true, completedPhases: completedPhases.count > 1 ? completedPhases : nil)
            statusLabel.stringValue = "Choose another export folder or retry the import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            determinateProgressBar.isHidden = true
            summaryStack.isHidden = true
            errorLabel.stringValue = message
            errorDetailsLabel.stringValue = details
            errorDetailsLabel.isHidden = details.isEmpty
            errorBox.isHidden = false
            cancelButton.isHidden = true
            retryButton.isHidden = false
            retryButton.title = "Retry Import"
            chooseFolderButton.isHidden = false
            backToWelcomeButton.isHidden = false
            returnToDashboardButton.isHidden = !hasExistingDashboard
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""
            if let index = activeStepIndex, index < stepRows.count {
                stepRows[index].setStatus(.failed)
            }

        case .succeeded:
            currentPhase = .ready
            titleLabel.stringValue = "Your listening history is ready"
            heroView.setPhase(.ready, progress: 1, running: false, failed: false)
            stepperView.setPhase(.ready)
            statusLabel.stringValue = "Import complete. Your dashboard is ready to open."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            determinateProgressBar.isHidden = true
            errorBox.isHidden = true
            cancelButton.isHidden = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = true
            backToWelcomeButton.isHidden = true
            returnToDashboardButton.isHidden = true
            openFolderButton.isHidden = false
            openDashboardButton.isHidden = false
            openDashboardButton.title = "Explore history"
            openDashboardButton.keyEquivalent = "\r"
            errorLabel.stringValue = ""
            errorDetailsLabel.stringValue = ""
            for (index, row) in stepRows.enumerated() {
                row.setStatus(skippedOptionalStepIndices.contains(index) ? .skipped : .done)
            }

        case .cancelled:
            titleLabel.stringValue = "Import cancelled"
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: false, failed: false)
            statusLabel.stringValue = "No dashboard was changed."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            determinateProgressBar.isHidden = true
            summaryStack.isHidden = true
            errorBox.isHidden = true
            cancelButton.isHidden = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = false
            backToWelcomeButton.isHidden = false
            returnToDashboardButton.isHidden = !hasExistingDashboard
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""
            if let index = activeStepIndex, index < stepRows.count {
                stepRows[index].setStatus(.skipped)
            }
        }
    }

    /// Called as each pipeline step starts.
    func setStep(_ progress: ImportProgress) {
        apply(.running(stepIndex: progress.index, total: progress.total, stepTitle: progress.stepTitle))
    }

    /// Marks the currently active step complete without advancing to another step.
    func completeActiveStep() {
        guard let index = activeStepIndex, index < stepRows.count else { return }
        if skippedOptionalStepIndices.contains(index) { return }
        stepRows[index].setStatus(.done)
    }

    func appendLog(_ line: String) {
        recordOptionalStepSkipIfNeeded(in: line)
        logLines.append(line)
        if logLines.count > Self.maxLogLines {
            logLines.removeFirst(logLines.count - Self.maxLogLines)
        }
        logText = logLines.joined(separator: "\n")
        if window == nil || !logTextView.isHiddenOrHasHiddenAncestor {
            flushLogNow()
            return
        }
        guard !logFlushScheduled else { return }
        logFlushScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.flushLogNow()
        }
    }

    func setFetchArtworkEnabled(_ enabled: Bool) {
        fetchArtworkCheckbox.state = enabled ? .on : .off
    }

    // MARK: - Helpers

    private func flushLogNow() {
        logFlushScheduled = false
        guard logTextView.string != logText else { return }
        logTextView.string = logText
        logTextView.scrollToEndOfDocument(nil)
    }

    private func resetRows(to status: ImportStepRowStatus) {
        for row in stepRows { row.setStatus(status) }
    }

    private func updateRows(active index: Int) {
        for (i, row) in stepRows.enumerated() {
            if i < index {
                row.setStatus(skippedOptionalStepIndices.contains(i) ? .skipped : .done)
            } else if i == index {
                row.setStatus(.active)
            } else {
                row.setStatus(.pending)
            }
        }
    }

    private func inferredPhase(stepIndex: Int, total: Int) -> ImportPhase {
        guard total > 0 else { return .prepare }
        let ratio = Double(stepIndex) / Double(total)
        if ratio < 0.25 { return .prepare }
        if ratio < 0.55 { return .read }
        if ratio < 0.80 { return .merge }
        return .build
    }

    private func populateSummaryStack(with summary: ImportSummary) {
        summaryStack.arrangedSubviews.forEach { view in
            summaryStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let metrics: [(String, String)] = [
            ("\(Self.formatInteger(summary.totalHours)) hours", "Total listening"),
            ("\(Self.formatInteger(summary.distinctArtists)) artists", "Distinct artists"),
            ("\(Self.formatInteger(summary.distinctSongs)) songs", "Songs identified")
        ]
        for (value, label) in metrics {
            let cell = NSView()
            cell.translatesAutoresizingMaskIntoConstraints = false
            cell.wantsLayer = true
            cell.layer?.cornerRadius = 12
            cell.layer?.cornerCurve = .continuous
            cell.layer?.backgroundColor = NSColor(hex: 0xFFFFFF, alpha: 0.04).cgColor
            cell.layer?.borderColor = NSColor(hex: 0xFFFFFF, alpha: 0.08).cgColor
            cell.layer?.borderWidth = 0.75

            let valueField = NSTextField(labelWithString: value)
            valueField.font = FontSupport.monospacedDigit(size: 18, weight: .semibold)
            valueField.textColor = Theme.textPrimary
            valueField.alignment = .center
            valueField.translatesAutoresizingMaskIntoConstraints = false

            let labelField = NSTextField(labelWithString: label)
            labelField.font = FontSupport.system(size: 11, weight: .medium)
            labelField.textColor = Theme.textSecondary
            labelField.alignment = .center
            labelField.translatesAutoresizingMaskIntoConstraints = false

            cell.addSubview(valueField)
            cell.addSubview(labelField)
            NSLayoutConstraint.activate([
                valueField.topAnchor.constraint(equalTo: cell.topAnchor, constant: 10),
                valueField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                valueField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                labelField.topAnchor.constraint(equalTo: valueField.bottomAnchor, constant: 2),
                labelField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                labelField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                labelField.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -10)
            ])
            cell.setAccessibilityElement(true)
            cell.setAccessibilityRole(.staticText)
            cell.setAccessibilityLabel("\(value), \(label)")
            summaryStack.addArrangedSubview(cell)
        }
    }

    private func refreshStatusPills() {
        statusPillsStack.arrangedSubviews.forEach { view in
            statusPillsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let preflightStatus = stageStatuses["preflight"]
        let exportIcon: String
        let exportText: String
        let exportTint: NSColor
        let exportFill: NSColor
        let exportBorder: NSColor
        switch preflightStatus {
        case .done:
            exportIcon = "✓"
            exportText = "Apple Music export verified"
            exportTint = Theme.onboardingSuccessText
            exportFill = Theme.successFill
            exportBorder = Theme.onboardingSuccessText.withAlphaComponent(0.35)
        case .failed:
            exportIcon = "✕"
            exportText = "Apple Music export missing required file"
            exportTint = Theme.onboardingFailureText
            exportFill = Theme.onboardingErrorBackground
            exportBorder = Theme.onboardingErrorBorder
        default:
            exportIcon = "○"
            exportText = "Checking Apple Music export"
            exportTint = Theme.raspberryDeep
            exportFill = Theme.raspberryTint.withAlphaComponent(0.6)
            exportBorder = Theme.raspberryBorder.withAlphaComponent(0.6)
        }
        statusPillsStack.addArrangedSubview(
            ImportStatusPill(icon: exportIcon, text: exportText, tint: exportTint, fill: exportFill, border: exportBorder)
        )

        let musicLibStatus = stageStatuses["music_library"]
        let libIcon: String
        let libText: String
        let libTint: NSColor
        switch musicLibStatus {
        case .done:
            libIcon = "✓"
            libText = "Local Music library matched"
            libTint = Theme.onboardingSuccessText
        case .skipped:
            libIcon = "–"
            libText = "Local Music library — skipped"
            libTint = Theme.textTertiary
        default:
            libIcon = "–"
            libText = "Local Music library — optional"
            libTint = Theme.textSecondary
        }
        statusPillsStack.addArrangedSubview(
            ImportStatusPill(
                icon: libIcon,
                text: libText,
                tint: libTint,
                fill: NSColor(hex: 0xFFFFFF, alpha: 0.04),
                border: NSColor(hex: 0xFFFFFF, alpha: 0.10)
            )
        )
    }

    private func updateDiagnosticsMetaLabel() {
        var parts: [String] = []
        let cacheCount = lastSummary?.cacheHits ?? cachedStages.count
        if cacheCount > 0 {
            parts.append("Cache hits: \(cacheCount)")
        }
        let skipped = lastSummary?.skippedStages ?? stageStatuses.filter { $0.value == .skipped }.map(\.key).sorted()
        if !skipped.isEmpty {
            parts.append("Skipped optional: \(skipped.joined(separator: ", "))")
        }
        if let disabled = lastSummary?.disabledWipStages, !disabled.isEmpty {
            parts.append("Core mode (deferred: \(disabled.count) WIP stages)")
        }
        diagnosticsMetaLabel.stringValue = parts.joined(separator: "  ·  ")
        diagnosticsMetaLabel.isHidden = !isDetailsExpanded || diagnosticsMetaLabel.stringValue.isEmpty
    }

    /// ImportService reports an optional step failure only through the
    /// aggregate stream log. Record it so later steps and the final success
    /// state never repaint that row as completed.
    private func recordOptionalStepSkipIfNeeded(in line: String) {
        let prefix = "Optional step "
        guard line.hasPrefix(prefix) else { return }
        let remainder = line.dropFirst(prefix.count)
        for (index, step) in steps.enumerated() where step.isOptional && index < stepRows.count {
            if remainder.hasPrefix("\(step.title) skipped") {
                skippedOptionalStepIndices.insert(index)
                stepRows[index].setStatus(.skipped)
                return
            }
        }
    }

    private static func formatInteger(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    // MARK: - Actions

    @objc private func toggleDetails() {
        isDetailsExpanded = detailsButton.state == .on
        heroView.isHidden = isDetailsExpanded
        diagnostics.isHidden = !isDetailsExpanded
        subtitleLabel.isHidden = !isDetailsExpanded
        diagnosticsMetaLabel.isHidden = !isDetailsExpanded || diagnosticsMetaLabel.stringValue.isEmpty
        updateDetailsButtonAppearance()
        if case let .running(index, total, _) = state {
            let phase = inferredPhase(stepIndex: index, total: total)
            heroView.setPhase(phase, progress: Float(lastFraction), running: !heroView.isHidden, failed: false)
        }
        if isDetailsExpanded { flushLogNow() }
    }

    @objc private func cancelClicked() { onCancel?() }
    @objc private func retryClicked() { onRetry?() }
    @objc private func chooseFolderClicked() { onChooseAnotherFolder?() }
    @objc private func backToWelcomeClicked() { onBackToWelcome?() }
    @objc private func returnToDashboardClicked() { onReturnToDashboard?() }
    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func openDashboardClicked() { onOpenDashboard?() }
    @objc private func fetchArtworkToggled(_ sender: NSButton) {
        onToggleFetchArtwork?(sender.state == .on)
    }
}
