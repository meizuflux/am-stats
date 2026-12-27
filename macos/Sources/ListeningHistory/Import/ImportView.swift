import AppKit
import QuartzCore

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
            heightAnchor.constraint(equalToConstant: 28)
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

// MARK: - Ambient refractive backdrop for Ready Liquid Glass card

@MainActor
private final class ReadyAmbientBackdropView: NSView {
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.isOpaque = false
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              bounds.width > 0, bounds.height > 0 else { return }
        ctx.clear(dirtyRect)

        let colorSpace = CGColorSpaceCreateDeviceRGB()

        func drawBloom(center: CGPoint, radius: CGFloat, colors: [CGColor], locations: [CGFloat]) {
            guard let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: colors as CFArray,
                locations: locations
            ) else { return }
            ctx.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: radius,
                options: []
            )
        }

        let w = bounds.width
        let h = bounds.height
        let baseR = min(w, h)

        // Upper-left sculptural crimson light pool so the Liquid Glass card catches real top-left refraction.
        drawBloom(
            center: CGPoint(x: w * 0.42, y: h * 0.59),
            radius: baseR * 0.56,
            colors: [
                NSColor(hex: 0xFA3857, alpha: 0.22).cgColor,
                NSColor(hex: 0xA6203E, alpha: 0.11).cgColor,
                NSColor(hex: 0x3A101B, alpha: 0.03).cgColor,
                NSColor.clear.cgColor
            ],
            locations: [0.0, 0.38, 0.72, 1.0]
        )

        // Lower-right soft rose counterweight behind the pill CTA and lower rim.
        drawBloom(
            center: CGPoint(x: w * 0.61, y: h * 0.37),
            radius: baseR * 0.48,
            colors: [
                NSColor(hex: 0xFF627B, alpha: 0.14).cgColor,
                NSColor(hex: 0xC2274A, alpha: 0.06).cgColor,
                NSColor.clear.cgColor
            ],
            locations: [0.0, 0.48, 1.0]
        )
    }
}

// MARK: - Big interactive Liquid Glass capsule CTA

@MainActor
final class LiquidGlassHeroButton: NSButton {
    private let glassBacking: LiquidGlassSurfaceView
    private let sheenOverlay = CAGradientLayer()
    private let hoverOverlay = CALayer()
    private let contentRow = NSStackView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let arrowImageView = NSImageView()
    private var arrowLeadingConstraint: NSLayoutConstraint?
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isDepressed = false

    override var title: String {
        didSet {
            captionLabel.stringValue = title
            setAccessibilityTitle(title)
        }
    }

    init(title: String) {
        glassBacking = LiquidGlassSurfaceView(configuration: .init(
            style: .regular,
            cornerRadius: 25,
            tintColor: Theme.raspberryDeepFill.withAlphaComponent(0.84),
            interactive: true,
            fallbackMaterial: .hudWindow,
            fallbackColor: Theme.raspberryDeepFill,
            fallbackBorderColor: NSColor(hex: 0xFF8A9E, alpha: 0.28),
            fallbackBorderWidth: 0.75,
            groupingSpacing: nil
        ))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        focusRingType = .exterior
        wantsLayer = true
        layer?.cornerRadius = 25
        layer?.cornerCurve = .continuous

        glassBacking.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassBacking)

        sheenOverlay.colors = [
            NSColor(hex: 0xFFFFFF, alpha: 0.10).cgColor,
            NSColor(hex: 0xFFFFFF, alpha: 0.02).cgColor,
            NSColor(hex: 0x000000, alpha: 0.14).cgColor
        ]
        sheenOverlay.locations = [0.0, 0.48, 1.0]
        sheenOverlay.startPoint = CGPoint(x: 0.5, y: 1.0)
        sheenOverlay.endPoint = CGPoint(x: 0.5, y: 0.0)
        sheenOverlay.cornerRadius = 25
        sheenOverlay.masksToBounds = true
        layer?.addSublayer(sheenOverlay)

        hoverOverlay.backgroundColor = NSColor(hex: 0xFFFFFF, alpha: 0.0).cgColor
        hoverOverlay.cornerRadius = 25
        layer?.addSublayer(hoverOverlay)

        captionLabel.font = FontSupport.system(size: 16, weight: .semibold)
        captionLabel.textColor = .white
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.setAccessibilityElement(false)

        arrowImageView.translatesAutoresizingMaskIntoConstraints = false
        arrowImageView.contentTintColor = NSColor(hex: 0xFFFFFF, alpha: 0.92)
        if let sym = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold)) {
            arrowImageView.image = sym
        }
        arrowImageView.setAccessibilityElement(false)

        contentRow.orientation = .horizontal
        contentRow.alignment = .centerY
        contentRow.spacing = 0
        contentRow.translatesAutoresizingMaskIntoConstraints = false
        contentRow.addArrangedSubview(captionLabel)
        contentRow.addArrangedSubview(arrowImageView)
        addSubview(contentRow)

        let arrowGap = arrowImageView.leadingAnchor.constraint(equalTo: captionLabel.trailingAnchor, constant: 9)
        arrowLeadingConstraint = arrowGap

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 256),
            heightAnchor.constraint(equalToConstant: 50),

            glassBacking.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassBacking.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassBacking.topAnchor.constraint(equalTo: topAnchor),
            glassBacking.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentRow.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentRow.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentRow.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            contentRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            arrowGap
        ])

        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        // Custom Liquid Glass surface + label subviews handle all rendering.
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = bounds.height * 0.5
        layer?.cornerRadius = r
        sheenOverlay.frame = bounds
        sheenOverlay.cornerRadius = r
        hoverOverlay.frame = bounds
        hoverOverlay.cornerRadius = r
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateInteractionVisuals()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isDepressed = false
        updateInteractionVisuals()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isDepressed = true
        updateInteractionVisuals()
        defer {
            isDepressed = false
            updateInteractionVisuals()
        }
        super.mouseDown(with: event)
    }

    func refreshGlass() {
        glassBacking.refreshSurface()
    }

    private func updateInteractionVisuals() {
        let animate = window != nil && !Motion.systemReduceMotion
        let targetGap: CGFloat = isHovered ? 13 : 9
        let overlayAlpha: CGFloat = isDepressed ? 0.14 : (isHovered ? 0.09 : 0.0)
        let scale: CGFloat = isDepressed ? 0.975 : 1.0

        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                arrowLeadingConstraint?.animator().constant = targetGap
            }
        } else {
            arrowLeadingConstraint?.constant = targetGap
        }

        CATransaction.begin()
        CATransaction.setAnimationDuration(animate ? 0.15 : 0)
        hoverOverlay.backgroundColor = NSColor(hex: 0xFFFFFF, alpha: overlayAlpha).cgColor
        if let layer {
            let cx = bounds.midX
            let cy = bounds.midY
            var transform = CATransform3DIdentity
            if scale != 1.0 {
                transform = CATransform3DTranslate(transform, cx, cy, 0)
                transform = CATransform3DScale(transform, scale, scale, 1)
                transform = CATransform3DTranslate(transform, -cx, -cy, 0)
            }
            layer.transform = transform
        }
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
    var onOpenDashboard: (() -> Void)?
    var onReturnToDashboard: (() -> Void)?
    /// Overrides system Reduce Motion for deterministic tests or previews.
    var reduceMotionOverride: Bool?

    let titleLabel = NSTextField(labelWithString: "Importing your listening history")
    let statusLabel = NSTextField(wrappingLabelWithString: "Preparing…")
    let metricLabel = NSTextField(labelWithString: "")
    let progressIndicator = NSProgressIndicator()
    let determinateProgressBar = CrimsonProgressBar(frame: .zero)
    let errorBox = NSView()
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let errorDetailsLabel = NSTextField(wrappingLabelWithString: "")
    let cancelButton = NSButton(title: "Cancel Import", target: nil, action: nil)
    let retryButton = NSButton(title: "Retry Import", target: nil, action: nil)
    let chooseFolderButton = NSButton(title: "Choose Another Folder", target: nil, action: nil)
    let backToWelcomeButton = NSButton(title: "Back to Welcome", target: nil, action: nil)
    let returnToDashboardButton = NSButton(title: "Return to Dashboard", target: nil, action: nil)
    let openDashboardButton = LiquidGlassHeroButton(title: "Explore history")
    let stepperView = ImportStepperView()
    let heroView = ImportFlowView(frame: .zero)
    let statusPillsStack = NSStackView()
    let summaryStack = NSStackView()
    let contentStack = NSStackView()

    private(set) var steps: [Step] = []
    private(set) var state: State = .idle
    private(set) var currentPhase: ImportPhase = .prepare
    private(set) var lastSummary: ImportSummary?
    private(set) var stageStatuses: [String: ImportStageStatus] = [:]
    private(set) var cachedStages: Set<String> = []
    private(set) var hasExistingDashboard: Bool = false

    private var completedPhases: Set<ImportPhase> = [.select]
    private var lastDataDir: String = ""
    private var lastFraction: Double = 0
    private var wasShowingSoloReady = false
    private var isOpeningDashboard = false
    private static let importExitAnimationKey = "motion.importExit"

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()

    private let previewContainer = NSView()
    private let progressMetaSlot = NSView()
    private let readyAmbientBackdrop = ReadyAmbientBackdropView(frame: .zero)
    private let readyCheckBadge = NSView()
    private let readyCheckGlass = LiquidGlassSurfaceView(configuration: .init(
        style: .clear,
        cornerRadius: 28,
        tintColor: Theme.raspberry.withAlphaComponent(0.32),
        interactive: false,
        fallbackMaterial: .hudWindow,
        fallbackColor: Theme.raspberry.withAlphaComponent(0.24),
        fallbackBorderColor: Theme.raspberrySoft.withAlphaComponent(0.50),
        fallbackBorderWidth: 1.0,
        groupingSpacing: nil
    ))
    private let readyGlassBackdrop = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 30,
        tintColor: NSColor(hex: 0x20151A, alpha: 0.14),
        interactive: false,
        fallbackMaterial: .hudWindow,
        fallbackColor: NSColor(hex: 0x1D1A1D, alpha: 0.92),
        fallbackBorderColor: NSColor(hex: 0xFFFFFF, alpha: 0.14),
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
        self.steps = steps
        lastDataDir = dataDir
        stageStatuses.removeAll()
        cachedStages.removeAll()
        completedPhases = [.select]
        lastSummary = nil
        lastFraction = 0
        wasShowingSoloReady = false
        isOpeningDashboard = false
        resetReadyCardAppearance()
        metricLabel.stringValue = ""
        metricLabel.isHidden = true
        determinateProgressBar.doubleValue = 0
        summaryStack.isHidden = true
        refreshStatusPills()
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

    private func applyAppearanceColors() {
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor
        errorBox.layer?.backgroundColor = Theme.onboardingErrorBackground.cgColor
        errorBox.layer?.borderColor = Theme.onboardingErrorBorder.cgColor
        errorBox.layer?.borderWidth = 0.75
        errorLabel.textColor = Theme.onboardingErrorText
        errorDetailsLabel.textColor = Theme.onboardingErrorDetailText
        titleLabel.textColor = Theme.textPrimary
        statusLabel.textColor = Theme.textSecondary
        metricLabel.textColor = Theme.textSecondary
        cancelButton.contentTintColor = Theme.textSecondary
        retryButton.bezelColor = Theme.raspberry
        chooseFolderButton.contentTintColor = Theme.textPrimary
        backToWelcomeButton.contentTintColor = Theme.textPrimary
        returnToDashboardButton.contentTintColor = Theme.textPrimary
    }

    private func build() {
        wantsLayer = true
        appearance = DarkAppearance.aqua

        titleLabel.font = FontSupport.system(size: 30, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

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
            progressMetaSlot.heightAnchor.constraint(equalToConstant: 28),
            statusPillsStack.centerXAnchor.constraint(equalTo: progressMetaSlot.centerXAnchor),
            statusPillsStack.centerYAnchor.constraint(equalTo: progressMetaSlot.centerYAnchor),
            statusPillsStack.leadingAnchor.constraint(greaterThanOrEqualTo: progressMetaSlot.leadingAnchor),
            statusPillsStack.trailingAnchor.constraint(lessThanOrEqualTo: progressMetaSlot.trailingAnchor),
            metricLabel.centerXAnchor.constraint(equalTo: progressMetaSlot.centerXAnchor),
            metricLabel.centerYAnchor.constraint(equalTo: progressMetaSlot.centerYAnchor),
            metricLabel.leadingAnchor.constraint(greaterThanOrEqualTo: progressMetaSlot.leadingAnchor),
            metricLabel.trailingAnchor.constraint(lessThanOrEqualTo: progressMetaSlot.trailingAnchor)
        ])

        // Circular Liquid Glass checkmark lens for the Ready card.
        // Container keeps the checkmark above the glass view across refreshSurface() calls.
        readyCheckBadge.translatesAutoresizingMaskIntoConstraints = false
        readyCheckBadge.wantsLayer = true
        readyCheckBadge.isHidden = true
        readyCheckGlass.translatesAutoresizingMaskIntoConstraints = false
        readyCheckBadge.addSubview(readyCheckGlass)

        let checkImageView = NSImageView()
        checkImageView.translatesAutoresizingMaskIntoConstraints = false
        checkImageView.imageScaling = .scaleNone
        if let sym = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Import complete")?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .bold)) {
            checkImageView.image = sym
        }
        checkImageView.contentTintColor = .white
        readyCheckBadge.addSubview(checkImageView)
        NSLayoutConstraint.activate([
            readyCheckBadge.widthAnchor.constraint(equalToConstant: 56),
            readyCheckBadge.heightAnchor.constraint(equalToConstant: 56),
            readyCheckGlass.leadingAnchor.constraint(equalTo: readyCheckBadge.leadingAnchor),
            readyCheckGlass.trailingAnchor.constraint(equalTo: readyCheckBadge.trailingAnchor),
            readyCheckGlass.topAnchor.constraint(equalTo: readyCheckBadge.topAnchor),
            readyCheckGlass.bottomAnchor.constraint(equalTo: readyCheckBadge.bottomAnchor),
            checkImageView.centerXAnchor.constraint(equalTo: readyCheckBadge.centerXAnchor),
            checkImageView.centerYAnchor.constraint(equalTo: readyCheckBadge.centerYAnchor)
        ])

        // Open stacked stats row sitting directly on the sculpted Liquid Glass card (no inner box).
        summaryStack.orientation = .horizontal
        summaryStack.alignment = .centerY
        summaryStack.spacing = 0
        summaryStack.detachesHiddenViews = true
        summaryStack.setHuggingPriority(.required, for: .horizontal)
        summaryStack.setContentHuggingPriority(.required, for: .horizontal)
        summaryStack.translatesAutoresizingMaskIntoConstraints = false
        summaryStack.isHidden = true
        summaryStack.setAccessibilityIdentifier("import.summary")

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

        openDashboardButton.target = self
        openDashboardButton.action = #selector(openDashboardClicked)
        openDashboardButton.setAccessibilityIdentifier("import.openDashboard")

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
        contentStack.addArrangedSubview(summaryStack)
        contentStack.addArrangedSubview(errorBox)
        contentStack.addArrangedSubview(primaryButtons)

        readyAmbientBackdrop.isHidden = true
        readyGlassBackdrop.isHidden = true
        addSubview(readyAmbientBackdrop)
        addSubview(readyGlassBackdrop)
        addSubview(contentStack)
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

        NSLayoutConstraint.activate([
            readyAmbientBackdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            readyAmbientBackdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            readyAmbientBackdrop.topAnchor.constraint(equalTo: topAnchor),
            readyAmbientBackdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerY,
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 40),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 860),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 44),
            preferredContentWidth,

            readyGlassBackdrop.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor, constant: -44),
            readyGlassBackdrop.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor, constant: 44),
            readyGlassBackdrop.topAnchor.constraint(equalTo: contentStack.topAnchor, constant: -42),
            readyGlassBackdrop.bottomAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: 38),

            previewContainer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            previewContainer.heightAnchor.constraint(equalToConstant: 268),

            titleLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            titleLabel.heightAnchor.constraint(equalToConstant: 42),
            statusRow.heightAnchor.constraint(equalToConstant: 22),
            statusRow.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            progressMetaSlot.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            determinateProgressBar.heightAnchor.constraint(equalToConstant: 6),
            determinateProgressBar.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            progressBarWidth,
            errorBox.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            errorBox.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),

            stepperView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stepperView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 40),
            stepperView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            stepperPreferredWidth,
            stepperView.heightAnchor.constraint(equalToConstant: ImportStepperView.preferredHeight),
            stepperView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            stepperView.topAnchor.constraint(greaterThanOrEqualTo: contentStack.bottomAnchor, constant: 16)
        ])

        contentStack.setCustomSpacing(18, after: previewContainer)
        contentStack.setCustomSpacing(20, after: readyCheckBadge)
        contentStack.setCustomSpacing(6, after: titleLabel)
        contentStack.setCustomSpacing(12, after: statusRow)
        contentStack.setCustomSpacing(12, after: progressMetaSlot)
        contentStack.setCustomSpacing(16, after: determinateProgressBar)
        contentStack.setCustomSpacing(32, after: summaryStack)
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
            steps = visibleStages.map { spec in
                Step(id: spec.id, title: spec.title, isOptional: spec.optional)
            }
            refreshStatusPills()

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
                if running {
                    progressIndicator.isHidden = false
                    progressIndicator.startAnimation(nil)
                    cancelButton.isHidden = false
                    cancelButton.isEnabled = true
                    retryButton.isHidden = true
                    chooseFolderButton.isHidden = true
                    backToWelcomeButton.isHidden = true
                    returnToDashboardButton.isHidden = true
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
                // Keep Ready presentation intact if a trailing progress event arrives.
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
            refreshStatusPills()

        case .log:
            break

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
            statusPillsStack.isHidden = true
            stepperView.setPhase(.ready)
            heroView.setPhase(.ready, progress: 1, running: false, failed: false)
            syncPresentationLayout()

        case .error:
            let phase = event.phase ?? currentPhase
            currentPhase = phase
            if let stageID = event.stage {
                stageStatuses[stageID] = .failed
            }
            let message = event.message ?? "Import failed."
            let details = event.details ?? ""
            apply(.failed(message: message, details: details))
            stepperView.setPhase(phase, failed: true, completedPhases: completedPhases.count > 1 ? completedPhases : nil)
            heroView.setPhase(phase, progress: Float(lastFraction), running: false, failed: true)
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
            statusLabel.stringValue = "Ready to import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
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
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""

        case .running(let stepIndex, let total, let stepTitle):
            titleLabel.stringValue = "Preparing your import"
            let fraction = Double(stepIndex) / Double(max(1, total))
            lastFraction = max(lastFraction, fraction)
            determinateProgressBar.doubleValue = min(max(lastFraction, 0), 1)
            let mappedPhase = inferredPhase(stepIndex: stepIndex, total: total)
            currentPhase = mappedPhase
            stepperView.setPhase(mappedPhase, failed: false, completedPhases: completedPhases.count > 1 ? completedPhases : nil)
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
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""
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
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""

        case .succeeded:
            currentPhase = .ready
            resetReadyCardAppearance()
            titleLabel.stringValue = "Your history is ready"
            heroView.setPhase(.ready, progress: 1, running: false, failed: false)
            stepperView.setPhase(.ready)
            if lastSummary != nil {
                statusLabel.stringValue = "Explore the music you've lived with."
                summaryStack.isHidden = false
            } else {
                statusLabel.stringValue = "Explore the music you've lived with."
                summaryStack.isHidden = true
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
            openDashboardButton.isHidden = false
            openDashboardButton.title = "Explore history"
            openDashboardButton.keyEquivalent = "\r"
            errorLabel.stringValue = ""
            errorDetailsLabel.stringValue = ""

        case .cancelled:
            titleLabel.stringValue = "Import cancelled"
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: false, failed: false)
            statusLabel.stringValue = "No dashboard was changed."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            summaryStack.isHidden = true
            errorBox.isHidden = true
            cancelButton.isHidden = true
            retryButton.isHidden = true
            chooseFolderButton.isHidden = false
            backToWelcomeButton.isHidden = false
            returnToDashboardButton.isHidden = !hasExistingDashboard
            openDashboardButton.isHidden = true
            openDashboardButton.keyEquivalent = ""
        }
        syncPresentationLayout()
    }

    /// Called as each pipeline step starts.
    func setStep(_ progress: ImportProgress) {
        apply(.running(stepIndex: progress.index, total: progress.total, stepTitle: progress.stepTitle))
    }

    // MARK: - Helpers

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
            (Self.formatInteger(summary.totalHours), "HOURS"),
            (Self.formatInteger(summary.distinctArtists), "ARTISTS"),
            (Self.formatInteger(summary.distinctSongs), "SONGS")
        ]
        for (idx, item) in metrics.enumerated() {
            if idx > 0 {
                let divider = NSView()
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.wantsLayer = true
                divider.layer?.backgroundColor = NSColor(hex: 0xFFFFFF, alpha: 0.11).cgColor
                NSLayoutConstraint.activate([
                    divider.widthAnchor.constraint(equalToConstant: 1),
                    divider.heightAnchor.constraint(equalToConstant: 36)
                ])
                summaryStack.addArrangedSubview(divider)
            }

            let cell = NSStackView()
            cell.orientation = .vertical
            cell.alignment = .centerX
            cell.spacing = 4
            cell.edgeInsets = NSEdgeInsets(top: 2, left: 26, bottom: 2, right: 26)

            let valueField = NSTextField(labelWithString: item.0)
            valueField.attributedStringValue = NSAttributedString(string: item.0, attributes: [
                .font: FontSupport.monospacedDigit(size: 27, weight: .semibold),
                .foregroundColor: Theme.textPrimary,
                .kern: -0.4
            ])
            valueField.alignment = .center

            let labelField = NSTextField(labelWithString: item.1)
            labelField.attributedStringValue = NSAttributedString(string: item.1, attributes: [
                .font: FontSupport.system(size: 10.5, weight: .semibold),
                .foregroundColor: Theme.textTertiary,
                .kern: 1.0
            ])
            labelField.alignment = .center

            cell.addArrangedSubview(valueField)
            cell.addArrangedSubview(labelField)
            cell.setAccessibilityElement(true)
            cell.setAccessibilityRole(.staticText)
            cell.setAccessibilityLabel("\(item.0) \(item.1.lowercased())")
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

    private static func formatInteger(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// Synchronizes visibility, glass backing, and layout slots across active import,
    /// solo sculpted Liquid Glass Ready card, and error/cancelled modes.
    private func syncPresentationLayout() {
        let isReady: Bool = {
            if case .succeeded = state { return true }
            return currentPhase == .ready
        }()
        let isActiveImport: Bool = {
            if isReady { return false }
            switch state {
            case .running:
                return true
            case .failed, .cancelled, .succeeded:
                return false
            case .idle:
                return !cancelButton.isHidden
            }
        }()

        previewContainer.isHidden = isReady
        heroView.isHidden = isReady

        readyAmbientBackdrop.isHidden = !isReady
        readyGlassBackdrop.isHidden = !isReady
        readyCheckBadge.isHidden = !isReady
        stepperView.isHidden = isReady

        // Keep fixed-height progress slot & progress bar mounted continuously throughout active import
        // (prepare -> read -> merge -> build) so phase changes never cause vertical layout shift.
        progressMetaSlot.isHidden = !isActiveImport
        determinateProgressBar.isHidden = !isActiveImport

        summaryStack.isHidden = !isReady || lastSummary == nil

        titleLabel.font = isReady
            ? FontSupport.system(size: 34, weight: .bold)
            : FontSupport.system(size: 30, weight: .semibold)
        statusLabel.font = FontSupport.system(size: isReady ? 15 : 14.5, weight: .regular)

        contentStack.setCustomSpacing(isReady ? 28 : 12, after: statusLabel.superview ?? statusLabel)
        contentPreferredWidthConstraint?.constant = isReady ? 464 : 820
        contentCenterYConstraint?.constant = isReady ? 0 : -24

        if isReady {
            readyGlassBackdrop.refreshSurface()
            readyCheckGlass.refreshSurface()
            openDashboardButton.refreshGlass()
            readyAmbientBackdrop.needsDisplay = true

            if !wasShowingSoloReady {
                wasShowingSoloReady = true
                animateReadyEntranceIfAppropriate()
            }
        } else {
            wasShowingSoloReady = false
        }
    }

    private func animateReadyEntranceIfAppropriate() {
        guard window != nil, !Motion.systemReduceMotion else { return }
        layoutSubtreeIfNeeded()
        readyAmbientBackdrop.alphaValue = 0
        readyGlassBackdrop.alphaValue = 0
        contentStack.alphaValue = 0

        let applyScale: (NSView, CGFloat) -> Void = { view, s in
            guard let layer = view.layer else { return }
            var t = CATransform3DIdentity
            if s != 1.0 {
                let cx = view.bounds.midX
                let cy = view.bounds.midY
                t = CATransform3DTranslate(t, cx, cy, 0)
                t = CATransform3DScale(t, s, s, 1)
                t = CATransform3DTranslate(t, -cx, -cy, 0)
            }
            layer.transform = t
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyScale(readyGlassBackdrop, 0.965)
        applyScale(contentStack, 0.965)
        CATransaction.commit()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.34
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            readyAmbientBackdrop.animator().alphaValue = 1
            readyGlassBackdrop.animator().alphaValue = 1
            contentStack.animator().alphaValue = 1
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.34)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        applyScale(readyGlassBackdrop, 1.0)
        applyScale(contentStack, 1.0)
        CATransaction.commit()
    }

    // MARK: - Ready → Home expand-morph

    private var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? Motion.systemReduceMotion
    }

    private func resetReadyCardAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let views: [NSView] = [readyAmbientBackdrop, readyGlassBackdrop, contentStack]
        for view in views {
            view.layer?.removeAnimation(forKey: Self.importExitAnimationKey)
            view.layer?.opacity = 1
            view.layer?.transform = CATransform3DIdentity
            view.alphaValue = 1
        }
        CATransaction.commit()
    }

    private func scaledTransform(for view: NSView, scale: CGFloat) -> CATransform3D {
        let cx = view.bounds.midX, cy = view.bounds.midY
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, cx, cy, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -cx, -cy, 0)
        return transform
    }

    /// Expands and fades the Liquid Glass Ready card toward the incoming Home window.
    /// Uses one-shot Core Animation transforms on existing layers; no Metal frame loop.
    private func animateReadyCardOpenExit(completion: @escaping () -> Void) {
        layoutSubtreeIfNeeded()
        let duration = Motion.standard
        let timing = Motion.timingFunction(.enter)
        let glassExit = scaledTransform(for: readyGlassBackdrop, scale: 1.06)
        let contentExit = scaledTransform(for: contentStack, scale: 1.03)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        readyAmbientBackdrop.layer?.opacity = 0
        readyGlassBackdrop.layer?.transform = glassExit
        readyGlassBackdrop.layer?.opacity = 0
        contentStack.layer?.transform = contentExit
        contentStack.layer?.opacity = 0
        CATransaction.commit()

        func addExitAnimation(
            to layer: CALayer?,
            fromTransform: CATransform3D?,
            toTransform: CATransform3D?
        ) {
            guard let layer else { return }
            var animations: [CAAnimation] = []
            if let fromTransform, let toTransform {
                let zoom = CABasicAnimation(keyPath: "transform")
                zoom.fromValue = NSValue(caTransform3D: fromTransform)
                zoom.toValue = NSValue(caTransform3D: toTransform)
                animations.append(zoom)
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            animations.append(fade)
            let group = CAAnimationGroup()
            group.animations = animations
            group.duration = duration
            group.timingFunction = timing
            layer.add(group, forKey: Self.importExitAnimationKey)
        }

        addExitAnimation(to: readyAmbientBackdrop.layer, fromTransform: nil, toTransform: nil)
        addExitAnimation(
            to: readyGlassBackdrop.layer,
            fromTransform: CATransform3DIdentity,
            toTransform: glassExit
        )
        addExitAnimation(
            to: contentStack.layer,
            fromTransform: CATransform3DIdentity,
            toTransform: contentExit
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            completion()
        }
    }

    var isOpeningDashboardForTesting: Bool { isOpeningDashboard }
    var readyExitAnimationForTesting: CAAnimation? {
        readyGlassBackdrop.layer?.animation(forKey: Self.importExitAnimationKey)
    }

    // MARK: - Actions

    @objc private func cancelClicked() { onCancel?() }
    @objc private func retryClicked() { onRetry?() }
    @objc private func chooseFolderClicked() { onChooseAnotherFolder?() }
    @objc private func backToWelcomeClicked() { onBackToWelcome?() }
    @objc private func returnToDashboardClicked() { onReturnToDashboard?() }

    @objc private func openDashboardClicked() {
        guard !isOpeningDashboard else { return }
        guard window?.isVisible == true, !effectiveReduceMotion else {
            onOpenDashboard?()
            return
        }
        isOpeningDashboard = true
        let handler = onOpenDashboard
        animateReadyCardOpenExit {
            handler?()
        }
    }
}
