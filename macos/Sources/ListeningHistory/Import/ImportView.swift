import AppKit
import QuartzCore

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
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border.cgColor

        iconLabel.stringValue = icon
        iconLabel.font = FontSupport.system(size: 11.5, weight: .bold)
        iconLabel.textColor = tint
        iconLabel.translatesAutoresizingMaskIntoConstraints = false

        textLabel.stringValue = text
        textLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        textLabel.textColor = Theme.textPrimary
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconLabel)
        addSubview(textLabel)
        NSLayoutConstraint.activate([
            iconLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            iconLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            textLabel.leadingAnchor.constraint(equalTo: iconLabel.trailingAnchor, constant: 8),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            textLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 32)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Crimson capsule progress bar

@MainActor
final class CrimsonProgressBar: NSView {
    private let trackLayer = CALayer()
    private let fillLayer = CAGradientLayer()

    var doubleValue: Double = 0 {
        didSet {
            let clamped = min(max(doubleValue, 0), 1)
            if clamped != doubleValue { doubleValue = clamped }
            updateFillFrame(animated: window != nil && !Motion.systemReduceMotion)
            setAccessibilityValue(Int((clamped * 100).rounded()))
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Import progress")
        setAccessibilityIdentifier("import.determinateProgress")

        trackLayer.backgroundColor = NSColor(hex: 0x2B2B30).cgColor
        trackLayer.cornerRadius = 3
        trackLayer.masksToBounds = true

        fillLayer.colors = [
            Theme.raspberry.cgColor,
            NSColor(hex: 0xFF5A75).cgColor
        ]
        fillLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fillLayer.cornerRadius = 3
        fillLayer.shadowColor = Theme.raspberry.cgColor
        fillLayer.shadowRadius = 6
        fillLayer.shadowOpacity = 0.45
        fillLayer.shadowOffset = .zero

        layer?.addSublayer(trackLayer)
        trackLayer.addSublayer(fillLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 6)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = bounds
        trackLayer.cornerRadius = bounds.height * 0.5
        fillLayer.cornerRadius = bounds.height * 0.5
        CATransaction.commit()
        updateFillFrame(animated: false)
    }

    private func updateFillFrame(animated: Bool) {
        let width = bounds.width * CGFloat(min(max(doubleValue, 0), 1))
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        fillLayer.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        CATransaction.commit()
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
    let determinateProgressBar = CrimsonProgressBar(frame: .zero)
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
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()

    private let diagnosticsCard = NSView()
    private let diagnostics = NSStackView()
    private let diagnosticsMetaLabel = NSTextField(wrappingLabelWithString: "")
    private let artworkOptionStack = NSStackView()
    private let detailsButton = NSButton(title: "View import details", target: nil, action: nil)
    private let previewContainer = NSView()
    private let progressMetaSlot = NSView()
    private let summaryContainer = NSView()
    private let readyCheckBadge = NSView()
    private let readyGlassBackdrop = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 24,
        tintColor: nil,
        interactive: false,
        fallbackMaterial: .hudWindow,
        fallbackColor: Theme.surfaceRaised,
        fallbackBorderColor: Theme.border,
        fallbackBorderWidth: 0.75,
        groupingSpacing: nil
    ))
    private var contentPreferredWidthConstraint: NSLayoutConstraint?
    private var contentCenterYConstraint: NSLayoutConstraint?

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
        diagnosticsCard.layer?.backgroundColor = NSColor(hex: 0x1A1A1E).cgColor
        diagnosticsCard.layer?.borderColor = NSColor(hex: 0xFFFFFF, alpha: 0.08).cgColor
        diagnosticsCard.layer?.borderWidth = 0.75
        errorBox.layer?.backgroundColor = Theme.onboardingErrorBackground.cgColor
        errorBox.layer?.borderColor = Theme.onboardingErrorBorder.cgColor
        errorBox.layer?.borderWidth = 0.75
        errorLabel.textColor = Theme.onboardingErrorText
        errorDetailsLabel.textColor = Theme.onboardingErrorDetailText
        titleLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textTertiary
        statusLabel.textColor = Theme.textSecondary
        metricLabel.textColor = Theme.textSecondary
        diagnosticsMetaLabel.textColor = Theme.textTertiary
        logScrollView.backgroundColor = NSColor(hex: 0x131316)
        logScrollView.layer?.backgroundColor = NSColor(hex: 0x131316).cgColor
        logScrollView.layer?.borderColor = NSColor(hex: 0xFFFFFF, alpha: 0.06).cgColor
        logScrollView.layer?.borderWidth = 0.75
        logTextView.textColor = Theme.textSecondary
        cancelButton.contentTintColor = Theme.textSecondary
        retryButton.bezelColor = Theme.raspberry
        chooseFolderButton.contentTintColor = Theme.textPrimary
        backToWelcomeButton.contentTintColor = Theme.textPrimary
        returnToDashboardButton.contentTintColor = Theme.textPrimary
        openFolderButton.contentTintColor = Theme.textSecondary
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
            .font: FontSupport.system(size: 13, weight: .medium),
            .foregroundColor: color
        ])
        detailsButton.image = nil
        detailsButton.contentTintColor = color
        detailsButton.setAccessibilityLabel(title)
    }

    private func build() {
        wantsLayer = true
        appearance = DarkAppearance.aqua

        titleLabel.font = FontSupport.system(size: 30, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = FontSupport.system(size: 11)
        subtitleLabel.textColor = Theme.textTertiary
        subtitleLabel.alignment = .center
        subtitleLabel.maximumNumberOfLines = 2
        subtitleLabel.isSelectable = true
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        statusLabel.font = FontSupport.system(size: 14.5, weight: .regular)
        statusLabel.textColor = Theme.textSecondary
        statusLabel.alignment = .center
        statusLabel.maximumNumberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail

        metricLabel.font = FontSupport.monospacedDigit(size: 14, weight: .medium)
        metricLabel.textColor = Theme.textSecondary
        metricLabel.alignment = .center
        metricLabel.isHidden = true
        metricLabel.translatesAutoresizingMaskIntoConstraints = false

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isIndeterminate = true
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.widthAnchor.constraint(equalToConstant: 14).isActive = true
        progressIndicator.heightAnchor.constraint(equalToConstant: 14).isActive = true

        let statusRow = NSStackView(views: [progressIndicator, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        statusRow.detachesHiddenViews = true
        statusRow.setHuggingPriority(.required, for: .horizontal)
        statusRow.setContentHuggingPriority(.required, for: .horizontal)
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        statusPillsStack.orientation = .horizontal
        statusPillsStack.alignment = .centerY
        statusPillsStack.spacing = 10
        statusPillsStack.detachesHiddenViews = true
        statusPillsStack.setHuggingPriority(.required, for: .horizontal)
        statusPillsStack.setContentHuggingPriority(.required, for: .horizontal)
        statusPillsStack.translatesAutoresizingMaskIntoConstraints = false
        statusPillsStack.isHidden = true

        // Fixed-height metadata slot shared by prepare pills and live record counters
        // so phase transitions during import cause zero vertical layout shift.
        progressMetaSlot.translatesAutoresizingMaskIntoConstraints = false
        progressMetaSlot.addSubview(statusPillsStack)
        progressMetaSlot.addSubview(metricLabel)
        NSLayoutConstraint.activate([
            progressMetaSlot.heightAnchor.constraint(equalToConstant: 32),
            statusPillsStack.centerXAnchor.constraint(equalTo: progressMetaSlot.centerXAnchor),
            statusPillsStack.centerYAnchor.constraint(equalTo: progressMetaSlot.centerYAnchor),
            statusPillsStack.leadingAnchor.constraint(greaterThanOrEqualTo: progressMetaSlot.leadingAnchor),
            statusPillsStack.trailingAnchor.constraint(lessThanOrEqualTo: progressMetaSlot.trailingAnchor),
            metricLabel.centerXAnchor.constraint(equalTo: progressMetaSlot.centerXAnchor),
            metricLabel.centerYAnchor.constraint(equalTo: progressMetaSlot.centerYAnchor),
            metricLabel.leadingAnchor.constraint(greaterThanOrEqualTo: progressMetaSlot.leadingAnchor),
            metricLabel.trailingAnchor.constraint(lessThanOrEqualTo: progressMetaSlot.trailingAnchor)
        ])

        // Subtle crimson glass checkmark medallion for the solo Ready card.
        readyCheckBadge.translatesAutoresizingMaskIntoConstraints = false
        readyCheckBadge.wantsLayer = true
        readyCheckBadge.layer?.cornerRadius = 22
        readyCheckBadge.layer?.backgroundColor = Theme.raspberry.withAlphaComponent(0.16).cgColor
        readyCheckBadge.layer?.borderColor = Theme.raspberrySoft.withAlphaComponent(0.42).cgColor
        readyCheckBadge.layer?.borderWidth = 1.0
        readyCheckBadge.isHidden = true
        let checkImageView = NSImageView()
        checkImageView.translatesAutoresizingMaskIntoConstraints = false
        if let sym = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Import complete")?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .semibold)) {
            checkImageView.image = sym
        }
        checkImageView.contentTintColor = Theme.raspberrySoft
        readyCheckBadge.addSubview(checkImageView)
        NSLayoutConstraint.activate([
            readyCheckBadge.widthAnchor.constraint(equalToConstant: 44),
            readyCheckBadge.heightAnchor.constraint(equalToConstant: 44),
            checkImageView.centerXAnchor.constraint(equalTo: readyCheckBadge.centerXAnchor),
            checkImageView.centerYAnchor.constraint(equalTo: readyCheckBadge.centerYAnchor)
        ])

        summaryStack.orientation = .horizontal
        summaryStack.alignment = .centerY
        summaryStack.spacing = 0
        summaryStack.detachesHiddenViews = true
        summaryStack.setHuggingPriority(.required, for: .horizontal)
        summaryStack.setContentHuggingPriority(.required, for: .horizontal)
        summaryStack.translatesAutoresizingMaskIntoConstraints = false
        summaryStack.isHidden = true
        summaryStack.setAccessibilityIdentifier("import.summary")

        summaryContainer.translatesAutoresizingMaskIntoConstraints = false
        summaryContainer.wantsLayer = true
        summaryContainer.layer?.cornerRadius = 14
        summaryContainer.layer?.cornerCurve = .continuous
        summaryContainer.layer?.backgroundColor = NSColor(hex: 0xFFFFFF, alpha: 0.04).cgColor
        summaryContainer.layer?.borderColor = NSColor(hex: 0xFFFFFF, alpha: 0.09).cgColor
        summaryContainer.layer?.borderWidth = 0.75
        summaryContainer.isHidden = true
        summaryContainer.addSubview(summaryStack)
        NSLayoutConstraint.activate([
            summaryStack.leadingAnchor.constraint(equalTo: summaryContainer.leadingAnchor, constant: 8),
            summaryStack.trailingAnchor.constraint(equalTo: summaryContainer.trailingAnchor, constant: -8),
            summaryStack.topAnchor.constraint(equalTo: summaryContainer.topAnchor, constant: 10),
            summaryStack.bottomAnchor.constraint(equalTo: summaryContainer.bottomAnchor, constant: -10)
        ])

        stepsStack.orientation = .vertical
        stepsStack.alignment = .leading
        stepsStack.spacing = 3
        stepsStack.translatesAutoresizingMaskIntoConstraints = false

        // Error details
        errorBox.wantsLayer = true
        errorBox.layer?.cornerRadius = 12
        errorBox.layer?.cornerCurve = .continuous
        errorBox.layer?.borderWidth = 0.75
        errorBox.translatesAutoresizingMaskIntoConstraints = false
        errorBox.isHidden = true

        errorLabel.font = FontSupport.system(size: 13.5, weight: .semibold)
        errorLabel.maximumNumberOfLines = 0
        errorLabel.isSelectable = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        errorDetailsLabel.font = FontSupport.system(size: 11.5)
        errorDetailsLabel.maximumNumberOfLines = 0
        errorDetailsLabel.isSelectable = true
        errorDetailsLabel.translatesAutoresizingMaskIntoConstraints = false

        errorBox.addSubview(errorLabel)
        errorBox.addSubview(errorDetailsLabel)
        NSLayoutConstraint.activate([
            errorLabel.leadingAnchor.constraint(equalTo: errorBox.leadingAnchor, constant: 14),
            errorLabel.trailingAnchor.constraint(equalTo: errorBox.trailingAnchor, constant: -14),
            errorLabel.topAnchor.constraint(equalTo: errorBox.topAnchor, constant: 12),
            errorDetailsLabel.leadingAnchor.constraint(equalTo: errorLabel.leadingAnchor),
            errorDetailsLabel.trailingAnchor.constraint(equalTo: errorLabel.trailingAnchor),
            errorDetailsLabel.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: 4),
            errorDetailsLabel.bottomAnchor.constraint(equalTo: errorBox.bottomAnchor, constant: -12)
        ])

        // Aggregate-only streaming log
        logScrollView.translatesAutoresizingMaskIntoConstraints = false
        logScrollView.hasVerticalScroller = true
        logScrollView.borderType = .noBorder
        logScrollView.drawsBackground = true
        logScrollView.backgroundColor = NSColor(hex: 0x131316)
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
        diagnosticsMetaLabel.alignment = .center
        diagnosticsMetaLabel.maximumNumberOfLines = 2
        diagnosticsMetaLabel.isHidden = true

        // Action buttons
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

        openFolderButton.isBordered = false
        openFolderButton.font = FontSupport.system(size: 13, weight: .medium)
        openFolderButton.contentTintColor = Theme.textSecondary
        openFolderButton.setContentHuggingPriority(.required, for: .horizontal)
        openFolderButton.target = self
        openFolderButton.action = #selector(openFolderClicked)
        openFolderButton.setAccessibilityIdentifier("import.openFolder")

        style(primary: openDashboardButton, isPrimary: true)
        openDashboardButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 164).isActive = true
        openDashboardButton.target = self
        openDashboardButton.action = #selector(openDashboardClicked)
        openDashboardButton.setAccessibilityIdentifier("import.openDashboard")

        detailsButton.isBordered = false
        detailsButton.setButtonType(.pushOnPushOff)
        detailsButton.font = FontSupport.system(size: 13, weight: .medium)
        detailsButton.contentTintColor = Theme.textSecondary
        detailsButton.setContentHuggingPriority(.required, for: .horizontal)
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails)
        updateDetailsButtonAppearance()
        detailsButton.setAccessibilityIdentifier("import.details")
        detailsButton.setAccessibilityHelp("Show import steps, cache hits, skipped stages, and aggregate logs")

        fetchArtworkCheckbox.state = .on
        fetchArtworkCheckbox.font = FontSupport.system(size: 12, weight: .medium)
        fetchArtworkCheckbox.target = self
        fetchArtworkCheckbox.action = #selector(fetchArtworkToggled(_:))
        fetchArtworkCheckbox.setAccessibilityIdentifier("import.fetchArtwork")
        fetchArtworkCheckbox.setAccessibilityHelp(ArtworkPrivacyCopy.disclosure)

        fetchArtworkDisclosure.font = FontSupport.system(size: 11)
        fetchArtworkDisclosure.textColor = Theme.textTertiary
        fetchArtworkDisclosure.maximumNumberOfLines = 2
        fetchArtworkDisclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        artworkOptionStack.orientation = .vertical
        artworkOptionStack.alignment = .leading
        artworkOptionStack.spacing = 2
        artworkOptionStack.translatesAutoresizingMaskIntoConstraints = false
        artworkOptionStack.addArrangedSubview(fetchArtworkCheckbox)
        artworkOptionStack.addArrangedSubview(fetchArtworkDisclosure)
        artworkOptionStack.isHidden = true

        // Keep bordered .large buttons and borderless text links on separate centered rows
        // so bezel metrics never cause vertical misalignment between controls.
        let primaryButtons = NSStackView(views: [
            openDashboardButton, retryButton, chooseFolderButton,
            returnToDashboardButton, backToWelcomeButton, cancelButton
        ])
        primaryButtons.orientation = .horizontal
        primaryButtons.alignment = .centerY
        primaryButtons.distribution = .fill
        primaryButtons.spacing = 12
        primaryButtons.detachesHiddenViews = true
        primaryButtons.setHuggingPriority(.required, for: .horizontal)
        primaryButtons.setContentHuggingPriority(.required, for: .horizontal)
        primaryButtons.translatesAutoresizingMaskIntoConstraints = false

        let secondaryLinks = NSStackView(views: [detailsButton, openFolderButton])
        secondaryLinks.orientation = .horizontal
        secondaryLinks.alignment = .firstBaseline
        secondaryLinks.distribution = .fill
        secondaryLinks.spacing = 20
        secondaryLinks.detachesHiddenViews = true
        secondaryLinks.setHuggingPriority(.required, for: .horizontal)
        secondaryLinks.setContentHuggingPriority(.required, for: .horizontal)
        secondaryLinks.translatesAutoresizingMaskIntoConstraints = false

        let actionsStack = NSStackView(views: [primaryButtons, secondaryLinks])
        actionsStack.orientation = .vertical
        actionsStack.alignment = .centerX
        actionsStack.spacing = 10
        actionsStack.detachesHiddenViews = true
        actionsStack.translatesAutoresizingMaskIntoConstraints = false

        // Diagnostics panel (replaces hero cleanly when View import details is expanded)
        let stepScroll = NSScrollView()
        stepScroll.drawsBackground = false
        stepScroll.hasVerticalScroller = true
        stepScroll.documentView = stepsStack
        stepScroll.translatesAutoresizingMaskIntoConstraints = false

        diagnostics.orientation = .horizontal
        diagnostics.alignment = .top
        diagnostics.spacing = 12
        diagnostics.translatesAutoresizingMaskIntoConstraints = false
        diagnostics.addArrangedSubview(stepScroll)
        diagnostics.addArrangedSubview(logScrollView)

        diagnosticsCard.wantsLayer = true
        diagnosticsCard.layer?.cornerRadius = 14
        diagnosticsCard.layer?.cornerCurve = .continuous
        diagnosticsCard.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsCard.addSubview(diagnostics)
        diagnosticsCard.isHidden = true
        NSLayoutConstraint.activate([
            diagnostics.leadingAnchor.constraint(equalTo: diagnosticsCard.leadingAnchor, constant: 14),
            diagnostics.trailingAnchor.constraint(equalTo: diagnosticsCard.trailingAnchor, constant: -14),
            diagnostics.topAnchor.constraint(equalTo: diagnosticsCard.topAnchor, constant: 14),
            diagnostics.bottomAnchor.constraint(equalTo: diagnosticsCard.bottomAnchor, constant: -14)
        ])

        // Full-bleed hero stage container (zero card border, seamless obsidian canvas)
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        heroView.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(heroView)
        NSLayoutConstraint.activate([
            heroView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
            heroView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
            heroView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            heroView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor)
        ])

        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = 12
        contentStack.detachesHiddenViews = true
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(previewContainer)
        contentStack.addArrangedSubview(readyCheckBadge)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(statusRow)
        contentStack.addArrangedSubview(progressMetaSlot)
        contentStack.addArrangedSubview(determinateProgressBar)
        contentStack.addArrangedSubview(summaryContainer)
        contentStack.addArrangedSubview(errorBox)
        contentStack.addArrangedSubview(actionsStack)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(diagnosticsMetaLabel)
        contentStack.addArrangedSubview(artworkOptionStack)

        readyGlassBackdrop.isHidden = true
        addSubview(readyGlassBackdrop)
        addSubview(contentStack)
        addSubview(diagnosticsCard)
        addSubview(stepperView)

        let preferredContentWidth = contentStack.widthAnchor.constraint(equalToConstant: 820)
        preferredContentWidth.priority = .defaultHigh
        contentPreferredWidthConstraint = preferredContentWidth

        let centerY = contentStack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -24)
        contentCenterYConstraint = centerY

        let progressBarWidth = determinateProgressBar.widthAnchor.constraint(equalToConstant: 460)
        progressBarWidth.priority = .defaultHigh
        let stepperPreferredWidth = stepperView.widthAnchor.constraint(equalToConstant: 640)
        stepperPreferredWidth.priority = .defaultHigh
        let diagPreferredWidth = diagnosticsCard.widthAnchor.constraint(equalToConstant: 740)
        diagPreferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerY,
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 40),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 860),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 44),
            preferredContentWidth,

            readyGlassBackdrop.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor, constant: -38),
            readyGlassBackdrop.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor, constant: 38),
            readyGlassBackdrop.topAnchor.constraint(equalTo: contentStack.topAnchor, constant: -34),
            readyGlassBackdrop.bottomAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: 30),

            previewContainer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            previewContainer.heightAnchor.constraint(equalToConstant: 268),

            // Diagnostics card overlays the exact 740x268 hero stage slot and stays sized even
            // when previewContainer is detached in solo Ready mode.
            diagnosticsCard.centerXAnchor.constraint(equalTo: contentStack.centerXAnchor),
            diagnosticsCard.topAnchor.constraint(equalTo: contentStack.topAnchor),
            diagnosticsCard.heightAnchor.constraint(equalToConstant: 268),
            diagnosticsCard.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -80),
            diagPreferredWidth,

            titleLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            titleLabel.heightAnchor.constraint(equalToConstant: 38),
            statusRow.heightAnchor.constraint(equalToConstant: 22),
            statusRow.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            progressMetaSlot.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            determinateProgressBar.heightAnchor.constraint(equalToConstant: 6),
            determinateProgressBar.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            progressBarWidth,
            errorBox.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            errorBox.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            diagnosticsMetaLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            artworkOptionStack.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            fetchArtworkDisclosure.widthAnchor.constraint(equalTo: artworkOptionStack.widthAnchor),

            stepScroll.widthAnchor.constraint(equalTo: diagnostics.widthAnchor, multiplier: 0.38),
            stepScroll.heightAnchor.constraint(equalTo: diagnostics.heightAnchor),
            stepsStack.widthAnchor.constraint(equalTo: stepScroll.contentView.widthAnchor),
            stepsStack.topAnchor.constraint(equalTo: stepScroll.contentView.topAnchor),
            stepsStack.leadingAnchor.constraint(equalTo: stepScroll.contentView.leadingAnchor),
            logScrollView.heightAnchor.constraint(equalTo: diagnostics.heightAnchor),

            stepperView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stepperView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 40),
            stepperView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            stepperPreferredWidth,
            stepperView.heightAnchor.constraint(equalToConstant: ImportStepperView.preferredHeight),
            stepperView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            stepperView.topAnchor.constraint(greaterThanOrEqualTo: contentStack.bottomAnchor, constant: 16)
        ])

        contentStack.setCustomSpacing(18, after: previewContainer)
        contentStack.setCustomSpacing(16, after: readyCheckBadge)
        contentStack.setCustomSpacing(6, after: titleLabel)
        contentStack.setCustomSpacing(12, after: statusRow)
        contentStack.setCustomSpacing(12, after: progressMetaSlot)
        contentStack.setCustomSpacing(16, after: determinateProgressBar)
        contentStack.setCustomSpacing(22, after: summaryContainer)
        contentStack.setCustomSpacing(14, after: errorBox)
        applyAppearanceColors()
        apply(.idle)
    }

    private func style(primary button: NSButton, isPrimary: Bool) {
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = FontSupport.system(size: 13.5, weight: isPrimary ? .semibold : .medium)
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
                statusPillsStack.isHidden = phase != .prepare
                if phase == .prepare {
                    metricLabel.isHidden = true
                }
                summaryStack.isHidden = phase != .ready
                summaryContainer.isHidden = phase != .ready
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
                syncPresentationLayout()
                heroView.setPhase(
                    phase,
                    progress: phase == .ready ? 1 : Float(lastFraction),
                    running: running && !heroView.isHidden,
                    failed: false
                )
            }
            refreshStatusPills()

        case .progress:
            let phase = event.phase ?? currentPhase
            currentPhase = phase
            let rawFraction = event.overallFraction ?? event.fraction ?? lastFraction
            let clamped = min(max(rawFraction, 0), 1)
            lastFraction = clamped
            determinateProgressBar.doubleValue = clamped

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
                statusPillsStack.isHidden = true
            }

            if case .succeeded = state {
                // Keep Ready presentation intact if a trailing/test progress event arrives.
            } else {
                syncPresentationLayout()
                let stageProgress = Float(min(max(event.fraction ?? clamped, 0), 1))
                heroView.setPhase(phase, progress: stageProgress, running: !heroView.isHidden, failed: false)
                progressIndicator.isHidden = false
                progressIndicator.startAnimation(nil)
            }

        case .stage:
            guard let stageID = event.stage, let stageStatus = event.stageStatus else { return }
            stageStatuses[stageID] = stageStatus
            if event.cached == true {
                cachedStages.insert(stageID)
            }
            if let index = steps.firstIndex(where: { $0.id == stageID }), index < stepRows.count {
                switch stageStatus {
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
            populateSummaryStack(with: summary)
            apply(.succeeded(dataDir: lastDataDir))
            statusLabel.stringValue = "Explore the music you've lived with."
            metricLabel.stringValue = ""
            metricLabel.isHidden = true
            summaryStack.isHidden = false
            summaryContainer.isHidden = false
            statusPillsStack.isHidden = true
            stepperView.setPhase(.ready)
            heroView.setPhase(.ready, progress: 1, running: false, failed: false)
            syncPresentationLayout()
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
            determinateProgressBar.doubleValue = 0
            statusPillsStack.isHidden = true
            summaryStack.isHidden = true
            summaryContainer.isHidden = true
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
            titleLabel.stringValue = "Preparing your import"
            let fraction = Double(stepIndex) / Double(max(1, total))
            lastFraction = max(lastFraction, fraction)
            determinateProgressBar.doubleValue = min(max(lastFraction, 0), 1)
            let mappedPhase = inferredPhase(stepIndex: stepIndex, total: total)
            currentPhase = mappedPhase
            stepperView.setPhase(mappedPhase, failed: false, completedPhases: completedPhases.count > 1 ? completedPhases : nil)
            activeStepIndex = stepIndex
            statusLabel.stringValue = total > 0
                ? "Step \(stepIndex + 1) of \(total): \(stepTitle)"
                : stepTitle
            progressIndicator.isHidden = false
            progressIndicator.startAnimation(nil)
            summaryStack.isHidden = true
            summaryContainer.isHidden = true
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
            syncPresentationLayout()
            heroView.setPhase(mappedPhase, progress: Float(min(max(lastFraction, 0), 1)), running: !heroView.isHidden, failed: false)
            return

        case .failed(let message, let details):
            titleLabel.stringValue = "Import failed"
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: false, failed: true)
            stepperView.setPhase(currentPhase, failed: true, completedPhases: completedPhases.count > 1 ? completedPhases : nil)
            statusLabel.stringValue = "Choose another export folder or retry the import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            summaryStack.isHidden = true
            summaryContainer.isHidden = true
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
            titleLabel.stringValue = "Your history is ready"
            heroView.setPhase(.ready, progress: 1, running: false, failed: false)
            stepperView.setPhase(.ready)
            if lastSummary != nil {
                statusLabel.stringValue = "Explore the music you've lived with."
                summaryStack.isHidden = false
                summaryContainer.isHidden = false
            } else {
                statusLabel.stringValue = "Import complete. Your dashboard is ready to open."
                summaryStack.isHidden = true
                summaryContainer.isHidden = true
            }
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            statusPillsStack.isHidden = true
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
            summaryStack.isHidden = true
            summaryContainer.isHidden = true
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
        syncPresentationLayout()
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
            (Self.formatInteger(summary.totalHours), "hours"),
            (Self.formatInteger(summary.distinctArtists), "artists"),
            (Self.formatInteger(summary.distinctSongs), "songs")
        ]
        for (idx, item) in metrics.enumerated() {
            if idx > 0 {
                let divider = NSView()
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.wantsLayer = true
                divider.layer?.backgroundColor = NSColor(hex: 0xFFFFFF, alpha: 0.14).cgColor
                NSLayoutConstraint.activate([
                    divider.widthAnchor.constraint(equalToConstant: 1),
                    divider.heightAnchor.constraint(equalToConstant: 24)
                ])
                summaryStack.addArrangedSubview(divider)
            }

            let cell = NSStackView()
            cell.orientation = .horizontal
            cell.alignment = .firstBaseline
            cell.spacing = 6
            cell.edgeInsets = NSEdgeInsets(top: 4, left: 22, bottom: 4, right: 22)

            let valueField = NSTextField(labelWithString: item.0)
            valueField.font = FontSupport.monospacedDigit(size: 20, weight: .semibold)
            valueField.textColor = Theme.textPrimary

            let labelField = NSTextField(labelWithString: item.1)
            labelField.font = FontSupport.system(size: 14, weight: .regular)
            labelField.textColor = Theme.textSecondary

            cell.addArrangedSubview(valueField)
            cell.addArrangedSubview(labelField)
            cell.setAccessibilityElement(true)
            cell.setAccessibilityRole(.staticText)
            cell.setAccessibilityLabel("\(item.0) \(item.1)")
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
            exportText = "Apple Music export"
            exportTint = Theme.onboardingSuccessText
            exportFill = NSColor(hex: 0x1A1B1E)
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
            exportFill = NSColor(hex: 0x1A1A1E)
            exportBorder = NSColor(hex: 0xFFFFFF, alpha: 0.12)
        }
        statusPillsStack.addArrangedSubview(
            ImportStatusPill(icon: exportIcon, text: exportText, tint: exportTint, fill: exportFill, border: exportBorder)
        )

        if let musicLibStatus = stageStatuses["music_library"] {
            let libIcon: String
            let libText: String
            let libTint: NSColor
            switch musicLibStatus {
            case .done:
                libIcon = "✓"
                libText = "Local Music library"
                libTint = Theme.onboardingSuccessText
            case .skipped:
                libIcon = "–"
                libText = "Local Music library skipped"
                libTint = Theme.textTertiary
            default:
                libIcon = "○"
                libText = "Local Music library"
                libTint = Theme.textSecondary
            }
            statusPillsStack.addArrangedSubview(
                ImportStatusPill(
                    icon: libIcon,
                    text: libText,
                    tint: libTint,
                    fill: NSColor(hex: 0x1A1A1E),
                    border: NSColor(hex: 0xFFFFFF, alpha: 0.10)
                )
            )
        }
    }

    private func updateDiagnosticsMetaLabel() {
        var parts: [String] = []
        if let summary = lastSummary {
            if !summary.startDate.isEmpty && !summary.endDate.isEmpty {
                parts.append("\(summary.startDate) – \(summary.endDate) (\(Self.formatInteger(summary.distinctDays)) days)")
            }
        }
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

    /// Synchronizes visibility, glass backing, and layout slots across active import,
    /// solo Liquid Glass Ready, error/cancelled, and expanded diagnostics modes.
    private func syncPresentationLayout() {
        let isReady: Bool = {
            if case .succeeded = state { return true }
            return false
        }()
        let isActiveImport: Bool = {
            if isReady { return false }
            switch state {
            case .running:
                return true
            case .failed, .cancelled:
                return false
            case .idle:
                return !cancelButton.isHidden
            case .succeeded:
                return false
            }
        }()
        let isSoloReady = isReady && !isDetailsExpanded

        previewContainer.isHidden = isSoloReady
        heroView.isHidden = isSoloReady || isDetailsExpanded
        diagnosticsCard.isHidden = !isDetailsExpanded

        readyGlassBackdrop.isHidden = !isSoloReady
        readyCheckBadge.isHidden = !isSoloReady
        stepperView.isHidden = isSoloReady

        // Keep fixed-height progress slot & progress bar mounted continuously throughout active import
        // (prepare -> read -> merge -> build) so phase changes never cause vertical layout shift.
        progressMetaSlot.isHidden = !isActiveImport
        determinateProgressBar.isHidden = !isActiveImport

        summaryContainer.isHidden = !isReady || lastSummary == nil
        summaryStack.isHidden = !isReady || lastSummary == nil

        subtitleLabel.isHidden = !isDetailsExpanded
        artworkOptionStack.isHidden = !isDetailsExpanded
        diagnosticsMetaLabel.isHidden = !isDetailsExpanded || diagnosticsMetaLabel.stringValue.isEmpty

        contentPreferredWidthConstraint?.constant = isSoloReady ? 540 : 820
        contentCenterYConstraint?.constant = isSoloReady ? 0 : -24
    }

    // MARK: - Actions

    @objc private func toggleDetails() {
        isDetailsExpanded = detailsButton.state == .on
        updateDetailsButtonAppearance()
        syncPresentationLayout()
        let isActive: Bool = {
            switch state {
            case .running:
                return true
            case .idle:
                return currentPhase != .ready && currentPhase != .select && !cancelButton.isHidden
            case .failed, .cancelled, .succeeded:
                return false
            }
        }()
        if isActive {
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: !heroView.isHidden, failed: false)
        } else if heroView.isHidden {
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: false, failed: heroView.isFailed)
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

private extension NSLayoutConstraint {
    func withLowPriority() -> NSLayoutConstraint {
        priority = .defaultHigh
        return self
    }
}
