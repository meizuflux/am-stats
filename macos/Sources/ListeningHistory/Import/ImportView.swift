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
            indicatorLabel.textColor = OnboardingPalette.successText
            titleLabel.textColor = Theme.textPrimary
            layer?.backgroundColor = NSColor.clear.cgColor
        case .failed:
            indicatorLabel.textColor = OnboardingPalette.failureText
            titleLabel.textColor = Theme.textPrimary
            layer?.backgroundColor = OnboardingPalette.errorBackground.cgColor
        case .skipped:
            indicatorLabel.textColor = Theme.textTertiary
            titleLabel.textColor = Theme.textTertiary
            layer?.backgroundColor = NSColor.clear.cgColor
        }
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
    var onToggleFetchArtwork: ((Bool) -> Void)?

    let titleLabel = NSTextField(labelWithString: "Importing your listening history")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let statusLabel = NSTextField(wrappingLabelWithString: "Preparing…")
    let progressIndicator = NSProgressIndicator()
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
    let openFolderButton = NSButton(title: "Open Data Folder", target: nil, action: nil)
    let openDashboardButton = NSButton(title: "Open Dashboard", target: nil, action: nil)
    private(set) var steps: [Step] = []
    private(set) var stepRows: [ImportStepRow] = []
    private(set) var state: State = .idle
    private(set) var activeStepIndex: Int?
    private var skippedOptionalStepIndices: Set<Int> = []
    private(set) var logText: String = ""
    private var logLines: [String] = []
    private var logFlushScheduled = false
    private static let maxLogLines = 500
    let contentStack = NSStackView()
    private let flow = ImportFlowView(frame: .zero)
    private let diagnostics = NSStackView()
    private let detailsButton = NSButton(title: "Details", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(steps: [Step], inputPath: String, dataDir: String) {
        self.steps = steps
        self.activeStepIndex = nil
        skippedOptionalStepIndices.removeAll()
        stepRows.forEach { $0.removeFromSuperview() }
        stepRows = steps.map { ImportStepRow(title: $0.title, isOptional: $0.isOptional) }
        for row in stepRows { stepsStack.addArrangedSubview(row) }
        subtitleLabel.stringValue = "Source: \(inputPath)\nWriting to: \(dataDir)"
        logLines.removeAll()
        logFlushScheduled = false
        logText = ""
        logTextView.string = ""
        detailsButton.state = .off
        toggleDetails()
        apply(.idle)
    }

    private func applyAppearanceColors() {
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor
        errorBox.layer?.backgroundColor = OnboardingPalette.errorBackground.cgColor
        errorBox.layer?.borderColor = OnboardingPalette.errorBorder.cgColor
        errorBox.layer?.borderWidth = 0.75
        errorLabel.textColor = OnboardingPalette.errorText
        errorDetailsLabel.textColor = OnboardingPalette.errorDetailText
        titleLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textSecondary
        statusLabel.textColor = Theme.textPrimary
        logScrollView.backgroundColor = Theme.surfaceSubtle
        logScrollView.layer?.backgroundColor = Theme.surfaceSubtle.cgColor
        logTextView.textColor = Theme.textSecondary
        cancelButton.contentTintColor = Theme.textPrimary
        retryButton.bezelColor = Theme.raspberry
        chooseFolderButton.bezelColor = Theme.raspberry
        backToWelcomeButton.contentTintColor = Theme.textPrimary
        openFolderButton.contentTintColor = Theme.textPrimary
        openDashboardButton.bezelColor = Theme.raspberry
        updateDetailsButtonAppearance()
        for row in stepRows { row.applyAppearance() }
    }

    private func updateDetailsButtonAppearance() {
        let expanded = detailsButton.state == .on
        let color = expanded ? Theme.textPrimary : Theme.textSecondary
        detailsButton.attributedTitle = NSAttributedString(string: "Details", attributes: [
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
    }

    private func build() {
        wantsLayer = true

        titleLabel.font = FontSupport.system(size: 26, weight: .semibold)

        subtitleLabel.font = FontSupport.system(size: 11.5)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.maximumNumberOfLines = 2
        subtitleLabel.isSelectable = true
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        statusLabel.font = FontSupport.system(size: 13, weight: .medium)
        statusLabel.textColor = Theme.textPrimary
        statusLabel.maximumNumberOfLines = 0

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isIndeterminate = true
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.widthAnchor.constraint(equalToConstant: 16).isActive = true
        progressIndicator.heightAnchor.constraint(equalToConstant: 16).isActive = true

        let statusRow = NSStackView(views: [progressIndicator, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8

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
        logScrollView.backgroundColor = Theme.surfaceSubtle
        logScrollView.wantsLayer = true
        logScrollView.layer?.cornerRadius = 8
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
            cancelButton, retryButton, chooseFolderButton, backToWelcomeButton,
            openFolderButton, openDashboardButton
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
        detailsButton.setAccessibilityHelp("Show import steps and log in place of the animation")
        statusRow.addArrangedSubview(NSView())
        statusRow.addArrangedSubview(detailsButton)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stepScroll = NSScrollView()
        stepScroll.drawsBackground = false
        stepScroll.hasVerticalScroller = true
        stepScroll.documentView = stepsStack
        diagnostics.orientation = .horizontal
        diagnostics.alignment = .top
        diagnostics.spacing = 12
        diagnostics.addArrangedSubview(stepScroll)
        diagnostics.addArrangedSubview(logScrollView)
        diagnostics.isHidden = true

        // Both presentations share a fixed footprint so toggling keeps actions in place.
        let preview = NSView()
        for view in [flow, diagnostics] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            preview.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
                view.topAnchor.constraint(equalTo: preview.topAnchor),
                view.bottomAnchor.constraint(equalTo: preview.bottomAnchor)
            ])
        }

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(preview)
        contentStack.addArrangedSubview(statusRow)
        contentStack.addArrangedSubview(errorBox)
        contentStack.addArrangedSubview(artworkOptionStack)
        contentStack.addArrangedSubview(buttons)

        addSubview(contentStack)
        let preferredWidth = contentStack.widthAnchor.constraint(equalToConstant: 720)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 36),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -36),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            subtitleLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            errorBox.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            preferredWidth,
            statusRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            preview.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            preview.heightAnchor.constraint(equalToConstant: 145),
            stepScroll.widthAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 0.4),
            stepScroll.heightAnchor.constraint(equalTo: preview.heightAnchor),
            stepsStack.widthAnchor.constraint(equalTo: stepScroll.contentView.widthAnchor),
            stepsStack.topAnchor.constraint(equalTo: stepScroll.contentView.topAnchor),
            stepsStack.leadingAnchor.constraint(equalTo: stepScroll.contentView.leadingAnchor),
            logScrollView.heightAnchor.constraint(equalTo: preview.heightAnchor),
            artworkOptionStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            fetchArtworkDisclosure.widthAnchor.constraint(equalTo: artworkOptionStack.widthAnchor)
        ])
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

    // MARK: State transitions

    func apply(_ newState: State) {
        state = newState
        switch newState {
        case .idle:
            titleLabel.stringValue = "Import your listening history"
            flow.setProgress(step: 0, total: max(1, steps.count), running: false)
            skippedOptionalStepIndices.removeAll()
            statusLabel.stringValue = "Ready to import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            errorBox.isHidden = true
            errorLabel.stringValue = ""
            errorDetailsLabel.stringValue = ""
            cancelButton.isHidden = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = true
            backToWelcomeButton.isHidden = true
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
            resetRows(to: .pending)
        case .running(let stepIndex, let total, let stepTitle):
            titleLabel.stringValue = "Importing your listening history"
            flow.setProgress(step: stepIndex, total: total, running: !flow.isHidden)
            activeStepIndex = stepIndex
            statusLabel.stringValue = total > 0
                ? "Step \(stepIndex + 1) of \(total): \(stepTitle)"
                : stepTitle
            progressIndicator.isHidden = false
            progressIndicator.startAnimation(nil)
            errorBox.isHidden = true
            errorLabel.stringValue = ""
            errorDetailsLabel.stringValue = ""
            cancelButton.isHidden = false
            cancelButton.isEnabled = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = true
            backToWelcomeButton.isHidden = true
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
            updateRows(active: stepIndex)
        case .failed(let message, let details):
            titleLabel.stringValue = "Import failed"
            flow.setProgress(step: activeStepIndex ?? 0, total: max(1, steps.count), running: false)
            statusLabel.stringValue = "Choose another export folder or retry the import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            errorLabel.stringValue = message
            errorDetailsLabel.stringValue = details
            errorDetailsLabel.isHidden = details.isEmpty
            errorBox.isHidden = false
            cancelButton.isHidden = true
            retryButton.isHidden = false
            retryButton.title = "Retry Import"
            chooseFolderButton.isHidden = false
            backToWelcomeButton.isHidden = false
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
            if let index = activeStepIndex, index < stepRows.count {
                stepRows[index].setStatus(.failed)
            }
        case .succeeded:
            titleLabel.stringValue = "Your listening history is ready"
            flow.setProgress(step: max(0, steps.count - 1), total: max(1, steps.count), running: false)
            statusLabel.stringValue = "Import complete. Your dashboard is ready to open."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            errorBox.isHidden = true
            cancelButton.isHidden = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = true
            backToWelcomeButton.isHidden = true
            openFolderButton.isHidden = false
            openDashboardButton.isHidden = false
            errorLabel.stringValue = ""
            errorDetailsLabel.stringValue = ""
            for (index, row) in stepRows.enumerated() {
                row.setStatus(skippedOptionalStepIndices.contains(index) ? .skipped : .done)
            }
        case .cancelled:
            titleLabel.stringValue = "Import cancelled"
            flow.setProgress(step: activeStepIndex ?? 0, total: max(1, steps.count), running: false)
            statusLabel.stringValue = "No dashboard was changed."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            errorBox.isHidden = true
            cancelButton.isHidden = true
            // A user-cancelled job should not offer "Retry Import"; give clear
            // recovery paths to pick another folder or return to Welcome.
            retryButton.isHidden = true
            chooseFolderButton.isHidden = false
            backToWelcomeButton.isHidden = false
            openFolderButton.isHidden = true
            openDashboardButton.isHidden = true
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

    func setFetchArtworkEnabled(_ enabled: Bool) {
        fetchArtworkCheckbox.state = enabled ? .on : .off
    }

    @objc private func toggleDetails() {
        flow.isHidden = detailsButton.state == .on
        diagnostics.isHidden = !flow.isHidden
        subtitleLabel.isHidden = diagnostics.isHidden
        updateDetailsButtonAppearance()
        if case let .running(index, total, _) = state {
            flow.setProgress(step: index, total: total, running: !flow.isHidden)
        }
        if flow.isHidden { flushLogNow() }
    }

    @objc private func cancelClicked() { onCancel?() }
    @objc private func retryClicked() { onRetry?() }
    @objc private func chooseFolderClicked() { onChooseAnotherFolder?() }
    @objc private func backToWelcomeClicked() { onBackToWelcome?() }
    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func openDashboardClicked() { onOpenDashboard?() }
    @objc private func fetchArtworkToggled(_ sender: NSButton) {
        onToggleFetchArtwork?(sender.state == .on)
    }
}
