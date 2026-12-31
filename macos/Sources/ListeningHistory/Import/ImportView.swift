import AppKit
import QuartzCore
import SwiftUI


@MainActor
private final class ImportStatusPill: NSView {
    private let iconView = NSImageView()
    private let textLabel = NSTextField(labelWithString: "")

    init(symbolName: String, text: String, tint: NSColor, fill: NSColor, border: NSColor) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border.cgColor

        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
        iconView.contentTintColor = tint
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setAccessibilityElement(false)

        textLabel.stringValue = text
        textLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        textLabel.textColor = Theme.textPrimary
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(textLabel)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),
            textLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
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


private struct ImportHeroGlassButtonView: View {
    let title: String
    let isEnabled: Bool
    let isDefaultAction: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "arrow.right")
                    .font(.system(size: 14, weight: .semibold))
            }
            .frame(minWidth: 220, minHeight: 36)
        }
        .amGlassButtonStyle(.prominent, controlSize: .large)
        .keyboardShortcut(isDefaultAction ? .defaultAction : nil)
        .disabled(!isEnabled)
        .accessibilityIdentifier("import.openDashboard")
    }
}

/// AppKit bridge around the SwiftUI glass hero button. Keeps the small
/// NSButton-like surface ImportView relies on (`title`, `keyEquivalent`,
/// `performClick`) while rendering through the shared SwiftUI glass system.
@MainActor
final class LiquidGlassHeroButton: NSView {
    private let hostingView: NSHostingView<ImportHeroGlassButtonView>
    private var buttonTitle: String
    private var buttonEnabled = true
    var onPress: (() -> Void)?

    override var intrinsicContentSize: NSSize { hostingView.fittingSize }

    var title: String {
        get { buttonTitle }
        set {
            guard buttonTitle != newValue else { return }
            buttonTitle = newValue
            rebuild()
        }
    }

    var keyEquivalent: String = "" {
        didSet { rebuild() }
    }

    var isEnabled: Bool {
        get { buttonEnabled }
        set {
            guard buttonEnabled != newValue else { return }
            buttonEnabled = newValue
            window?.invalidateCursorRects(for: self)
            rebuild()
        }
    }

    init(title: String) {
        buttonTitle = title
        hostingView = NSHostingView(rootView: ImportHeroGlassButtonView(
            title: title,
            isEnabled: true,
            isDefaultAction: false,
            action: {}
        ))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = [.intrinsicContentSize]
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        rebuild()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden { window?.invalidateCursorRects(for: self) }
        }
    }

    override func resetCursorRects() {
        if buttonEnabled && !isHidden {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func setAccessibilityIdentifier(_ accessibilityIdentifier: String?) {
        super.setAccessibilityIdentifier(accessibilityIdentifier)
        hostingView.setAccessibilityIdentifier(accessibilityIdentifier)
    }

    func performClick(_ sender: Any?) {
        guard buttonEnabled else { return }
        onPress?()
    }

    func refreshGlass() {
        rebuild()
    }

    private func rebuild() {
        hostingView.rootView = ImportHeroGlassButtonView(
            title: buttonTitle,
            isEnabled: buttonEnabled,
            isDefaultAction: keyEquivalent == "\r",
            action: { [weak self] in self?.onPress?() }
        )
        invalidateIntrinsicContentSize()
    }
}


private struct ImportGlassButtonView: View {
    let title: String
    let variant: GlassButtonVariant
    let isEnabled: Bool
    let accessibilityLabel: String?
    let accessibilityIdentifier: String?
    let action: () -> Void

    var body: some View {
        let base = Button(action: action) {
            Text(title)
                .lineLimit(1)
        }
        .amGlassButtonStyle(variant, controlSize: .large)
        .disabled(!isEnabled)

        if let accessibilityIdentifier, let accessibilityLabel {
            base
                .accessibilityIdentifier(accessibilityIdentifier)
                .accessibilityLabel(accessibilityLabel)
        } else if let accessibilityIdentifier {
            base.accessibilityIdentifier(accessibilityIdentifier)
        } else if let accessibilityLabel {
            base.accessibilityLabel(accessibilityLabel)
        } else {
            base
        }
    }
}

/// AppKit bridge around SwiftUI `.amGlassButtonStyle` so ImportView action buttons
/// match the shared Liquid Glass / solid fallback styling while keeping the small
/// NSButton-like surface relied on by tests and callers.
@MainActor
final class ImportGlassButton: NSView {
    private let hostingView: NSHostingView<ImportGlassButtonView>
    private let variant: GlassButtonVariant
    private var buttonTitle: String
    private var buttonEnabled = true
    private var accessibilityLabelText: String?
    private var accessibilityIdentifierText: String?
    var onPress: (() -> Void)?

    override var intrinsicContentSize: NSSize { hostingView.fittingSize }

    var title: String {
        get { buttonTitle }
        set {
            guard buttonTitle != newValue else { return }
            buttonTitle = newValue
            rebuild()
        }
    }

    var isEnabled: Bool {
        get { buttonEnabled }
        set {
            guard buttonEnabled != newValue else { return }
            buttonEnabled = newValue
            window?.invalidateCursorRects(for: self)
            rebuild()
        }
    }

    init(title: String, variant: GlassButtonVariant = .neutral) {
        self.buttonTitle = title
        self.variant = variant
        self.hostingView = NSHostingView(rootView: ImportGlassButtonView(
            title: title,
            variant: variant,
            isEnabled: true,
            accessibilityLabel: nil,
            accessibilityIdentifier: nil,
            action: {}
        ))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = [.intrinsicContentSize]
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        rebuild()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden { window?.invalidateCursorRects(for: self) }
        }
    }

    override func resetCursorRects() {
        if buttonEnabled && !isHidden {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func setAccessibilityIdentifier(_ accessibilityIdentifier: String?) {
        super.setAccessibilityIdentifier(accessibilityIdentifier)
        accessibilityIdentifierText = accessibilityIdentifier
        hostingView.setAccessibilityIdentifier(accessibilityIdentifier)
        rebuild()
    }

    override func setAccessibilityLabel(_ accessibilityLabel: String?) {
        super.setAccessibilityLabel(accessibilityLabel)
        accessibilityLabelText = accessibilityLabel
        hostingView.setAccessibilityLabel(accessibilityLabel)
        rebuild()
    }

    func performClick(_ sender: Any?) {
        guard buttonEnabled else { return }
        onPress?()
    }

    func refreshGlass() {
        rebuild()
    }

    private func rebuild() {
        hostingView.rootView = ImportGlassButtonView(
            title: buttonTitle,
            variant: variant,
            isEnabled: buttonEnabled,
            accessibilityLabel: accessibilityLabelText,
            accessibilityIdentifier: accessibilityIdentifierText,
            action: { [weak self] in self?.onPress?() }
        )
        invalidateIntrinsicContentSize()
    }
}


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
    /// When true, Python's ready/complete events are buffered in the finalizing
    /// state until the host calls apply(.succeeded) after publication.
    var gatesReadyOnPublication = false

    let titleLabel = NSTextField(labelWithString: "Importing your listening history")
    let statusLabel = NSTextField(wrappingLabelWithString: "Preparing…")
    let metricLabel = NSTextField(labelWithString: "")
    let progressIndicator = NSProgressIndicator()
    let determinateProgressBar = CrimsonProgressBar(frame: .zero)
    let errorBox = NSView()
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let errorDetailsLabel = NSTextField(wrappingLabelWithString: "")
    let errorDetailsToggleButton = NSButton(title: "Show details", target: nil, action: nil)
    let cancelButton = ImportGlassButton(title: "Cancel Import", variant: .neutral)
    let retryButton = ImportGlassButton(title: "Retry Import", variant: .prominent)
    let chooseFolderButton = ImportGlassButton(title: "Choose Another Folder", variant: .neutral)
    let backToWelcomeButton = ImportGlassButton(title: "Back to Welcome", variant: .neutral)
    let returnToDashboardButton = ImportGlassButton(title: "Return to Dashboard", variant: .neutral)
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
    private var isErrorDetailsExpanded = false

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
    private let readyGlassBackdrop = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 30,
        tintColor: NSColor(hex: 0x20151A, alpha: 0.14),
        interactive: false,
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
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        applyReadyCheckBadgeAppearance()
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
        openDashboardButton.isEnabled = true
        metricLabel.stringValue = ""
        metricLabel.isHidden = true
        determinateProgressBar.doubleValue = 0
        summaryStack.isHidden = true
        resetErrorDetails()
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
        applyReadyCheckBadgeAppearance()
    }

    private func applyReadyCheckBadgeAppearance() {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        readyCheckBadge.layer?.backgroundColor = resolvedCGColor(Theme.raspberry.withAlphaComponent(0.24))
        readyCheckBadge.layer?.borderColor = resolvedCGColor(
            increaseContrast ? Theme.borderStrong : Theme.raspberrySoft.withAlphaComponent(0.50)
        )
        readyCheckBadge.layer?.borderWidth = 1.0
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

        // Flat translucent circular checkmark badge inside the Ready glass card (avoids nested glass).
        readyCheckBadge.translatesAutoresizingMaskIntoConstraints = false
        readyCheckBadge.wantsLayer = true
        readyCheckBadge.layer?.cornerRadius = 28
        readyCheckBadge.layer?.cornerCurve = .circular
        readyCheckBadge.isHidden = true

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
        errorDetailsLabel.setAccessibilityIdentifier("import.errorDetails")

        errorDetailsToggleButton.target = self
        errorDetailsToggleButton.action = #selector(toggleErrorDetails)
        errorDetailsToggleButton.isBordered = false
        errorDetailsToggleButton.setButtonType(.momentaryChange)
        errorDetailsToggleButton.font = FontSupport.system(size: 12, weight: .semibold)
        errorDetailsToggleButton.contentTintColor = Theme.raspberry
        errorDetailsToggleButton.alignment = .left
        errorDetailsToggleButton.translatesAutoresizingMaskIntoConstraints = false
        errorDetailsToggleButton.setAccessibilityIdentifier("import.errorDetailsToggle")
        errorDetailsToggleButton.isHidden = true

        let errorStack = NSStackView(views: [errorLabel, errorDetailsToggleButton, errorDetailsLabel])
        errorStack.orientation = .vertical
        errorStack.alignment = .leading
        errorStack.spacing = 4
        errorStack.detachesHiddenViews = true
        errorStack.translatesAutoresizingMaskIntoConstraints = false
        errorBox.addSubview(errorStack)
        NSLayoutConstraint.activate([
            errorStack.leadingAnchor.constraint(equalTo: errorBox.leadingAnchor, constant: 14),
            errorStack.trailingAnchor.constraint(equalTo: errorBox.trailingAnchor, constant: -14),
            errorStack.topAnchor.constraint(equalTo: errorBox.topAnchor, constant: 12),
            errorStack.bottomAnchor.constraint(equalTo: errorBox.bottomAnchor, constant: -12),
            errorLabel.widthAnchor.constraint(equalTo: errorStack.widthAnchor),
            errorDetailsLabel.widthAnchor.constraint(equalTo: errorStack.widthAnchor)
        ])

        cancelButton.onPress = { [weak self] in self?.onCancel?() }
        cancelButton.setAccessibilityIdentifier("import.cancel")

        retryButton.onPress = { [weak self] in self?.onRetry?() }
        retryButton.setAccessibilityIdentifier("import.retry")

        chooseFolderButton.onPress = { [weak self] in self?.onChooseAnotherFolder?() }
        chooseFolderButton.setAccessibilityIdentifier("import.chooseFolder")
        chooseFolderButton.setAccessibilityLabel("Choose Another Folder")
        chooseFolderButton.toolTip = "Choose a different Apple Music export folder"

        backToWelcomeButton.onPress = { [weak self] in self?.onBackToWelcome?() }
        backToWelcomeButton.setAccessibilityIdentifier("import.backToWelcome")
        backToWelcomeButton.setAccessibilityLabel("Back to Welcome")
        backToWelcomeButton.toolTip = "Return to the Welcome screen"

        returnToDashboardButton.onPress = { [weak self] in self?.onReturnToDashboard?() }
        returnToDashboardButton.setAccessibilityIdentifier("import.returnToDashboard")
        returnToDashboardButton.setAccessibilityLabel("Return to Dashboard")
        returnToDashboardButton.toolTip = "Return to your existing dashboard"
        returnToDashboardButton.isHidden = true

        openDashboardButton.onPress = { [weak self] in self?.openDashboardClicked() }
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
            titleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 42),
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


    private static func detailsShouldCollapse(_ details: String) -> Bool {
        details.contains("\n") || details.count > 100
    }

    private func resetErrorDetails() {
        isErrorDetailsExpanded = false
        errorDetailsLabel.stringValue = ""
        errorDetailsLabel.isHidden = true
        errorDetailsToggleButton.isHidden = true
        errorDetailsToggleButton.title = "Show details"
        errorDetailsToggleButton.setAccessibilityLabel("Show details")
    }

    private func showErrorDetails(_ details: String) {
        errorDetailsLabel.stringValue = details
        isErrorDetailsExpanded = false
        let hasDetails = !details.isEmpty
        guard hasDetails else {
            errorDetailsLabel.isHidden = true
            errorDetailsToggleButton.isHidden = true
            return
        }
        if Self.detailsShouldCollapse(details) {
            errorDetailsLabel.isHidden = true
            errorDetailsToggleButton.isHidden = false
            errorDetailsToggleButton.title = "Show details"
            errorDetailsToggleButton.setAccessibilityLabel("Show details")
        } else {
            errorDetailsLabel.isHidden = false
            errorDetailsToggleButton.isHidden = true
        }
    }

    @objc private func toggleErrorDetails() {
        isErrorDetailsExpanded.toggle()
        errorDetailsLabel.isHidden = !isErrorDetailsExpanded
        let title = isErrorDetailsExpanded ? "Hide details" : "Show details"
        errorDetailsToggleButton.title = title
        errorDetailsToggleButton.setAccessibilityLabel(title)
    }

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
            let status = event.phaseStatus ?? .active
            if gatesReadyOnPublication && phase == .ready && status != .failed {
                showPublicationFinalizingState()
                return
            }
            currentPhase = phase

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
                    // Stepper already updated above for every active phase;
                    // only running phases rewrite visibility.
                    applyVisibility(
                        stepper: nil,
                        errorBoxHidden: true,
                        cancelHidden: false,
                        cancelEnabled: true,
                        retryHidden: true,
                        chooseFolderHidden: true,
                        backToWelcomeHidden: true,
                        returnToDashboardHidden: true,
                        openDashboardHidden: true,
                        openDashboardKeyEquivalent: nil
                    )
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
            let requestedPhase = event.phase ?? currentPhase
            let phase = (gatesReadyOnPublication && requestedPhase == .ready) ? .build : requestedPhase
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
                heroView.setPhase(phase, progress: Float(clamped), running: !heroView.isHidden, failed: false)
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
            if gatesReadyOnPublication {
                lastSummary = event.summary
                showPublicationFinalizingState()
                return
            }
            guard let summary = event.summary else {
                apply(.succeeded(dataDir: lastDataDir))
                return
            }
            lastSummary = summary
            completedPhases = Set(ImportPhase.allCases)
            currentPhase = .ready
            lastFraction = 1.0
            determinateProgressBar.doubleValue = 1.0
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


    /// Single visibility matrix for the error box and action buttons.
    /// `stepper == nil` leaves the stepper untouched; `cancelEnabled` and
    /// `openDashboardKeyEquivalent == nil` leave those properties untouched.
    private func applyVisibility(
        stepper: (phase: ImportPhase, failed: Bool, completedPhases: Set<ImportPhase>?)?,
        errorBoxHidden: Bool,
        cancelHidden: Bool,
        cancelEnabled: Bool?,
        retryHidden: Bool,
        chooseFolderHidden: Bool,
        backToWelcomeHidden: Bool,
        returnToDashboardHidden: Bool,
        openDashboardHidden: Bool,
        openDashboardKeyEquivalent: String?
    ) {
        if let stepper {
            stepperView.setPhase(stepper.phase, failed: stepper.failed, completedPhases: stepper.completedPhases)
        }
        errorBox.isHidden = errorBoxHidden
        cancelButton.isHidden = cancelHidden
        if let cancelEnabled {
            cancelButton.isEnabled = cancelEnabled
        }
        retryButton.isHidden = retryHidden
        chooseFolderButton.isHidden = chooseFolderHidden
        backToWelcomeButton.isHidden = backToWelcomeHidden
        returnToDashboardButton.isHidden = returnToDashboardHidden
        openDashboardButton.isHidden = openDashboardHidden
        if let openDashboardKeyEquivalent {
            openDashboardButton.keyEquivalent = openDashboardKeyEquivalent
        }
    }

    private func showPublicationFinalizingState() {
        currentPhase = .build
        lastFraction = 1.0
        determinateProgressBar.doubleValue = 1.0
        titleLabel.stringValue = "Finishing your import"
        statusLabel.stringValue = "Validating and publishing your dashboard…"
        progressIndicator.isHidden = false
        progressIndicator.startAnimation(nil)
        statusPillsStack.isHidden = true
        summaryStack.isHidden = true
        applyVisibility(
            stepper: nil,
            errorBoxHidden: true,
            cancelHidden: false,
            cancelEnabled: true,
            retryHidden: true,
            chooseFolderHidden: true,
            backToWelcomeHidden: true,
            returnToDashboardHidden: true,
            openDashboardHidden: true,
            openDashboardKeyEquivalent: ""
        )
        syncPresentationLayout()
        heroView.setPhase(.build, progress: 1, running: !heroView.isHidden, failed: false)
        refreshStatusPills()
    }

    func apply(_ newState: State) {
        state = newState
        switch newState {
        case .idle:
            currentPhase = .prepare
            titleLabel.stringValue = "Import your listening history"
            heroView.setPhase(.prepare, progress: 0, running: false, failed: false)
            statusLabel.stringValue = "Ready to import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            determinateProgressBar.doubleValue = 0
            statusPillsStack.isHidden = true
            summaryStack.isHidden = true
            errorLabel.stringValue = ""
            resetErrorDetails()
            applyVisibility(
                stepper: (phase: .prepare, failed: false, completedPhases: nil),
                errorBoxHidden: true,
                cancelHidden: true,
                cancelEnabled: nil,
                retryHidden: true,
                chooseFolderHidden: true,
                backToWelcomeHidden: true,
                returnToDashboardHidden: true,
                openDashboardHidden: true,
                openDashboardKeyEquivalent: ""
            )

        case .running(let stepIndex, let total, let stepTitle):
            titleLabel.stringValue = "Preparing your import"
            let fraction = Double(stepIndex) / Double(max(1, total))
            lastFraction = max(lastFraction, fraction)
            determinateProgressBar.doubleValue = min(max(lastFraction, 0), 1)
            let mappedPhase = inferredPhase(stepIndex: stepIndex, total: total)
            currentPhase = mappedPhase
            statusLabel.stringValue = total > 0
                ? "Step \(stepIndex + 1) of \(total): \(stepTitle)"
                : stepTitle
            progressIndicator.isHidden = false
            progressIndicator.startAnimation(nil)
            summaryStack.isHidden = true
            errorLabel.stringValue = ""
            resetErrorDetails()
            applyVisibility(
                stepper: (phase: mappedPhase, failed: false, completedPhases: completedPhases.count > 1 ? completedPhases : nil),
                errorBoxHidden: true,
                cancelHidden: false,
                cancelEnabled: true,
                retryHidden: true,
                chooseFolderHidden: true,
                backToWelcomeHidden: true,
                returnToDashboardHidden: true,
                openDashboardHidden: true,
                openDashboardKeyEquivalent: ""
            )
            syncPresentationLayout()
            heroView.setPhase(mappedPhase, progress: Float(min(max(lastFraction, 0), 1)), running: !heroView.isHidden, failed: false)
            return

        case .failed(let message, let details):
            titleLabel.stringValue = "Import failed"
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: false, failed: true)
            statusLabel.stringValue = "Choose another export folder or retry the import."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            summaryStack.isHidden = true
            lastSummary = nil
            errorLabel.stringValue = message
            showErrorDetails(details)
            applyVisibility(
                stepper: (phase: currentPhase, failed: true, completedPhases: completedPhases.count > 1 ? completedPhases : nil),
                errorBoxHidden: false,
                cancelHidden: true,
                cancelEnabled: nil,
                retryHidden: false,
                chooseFolderHidden: false,
                backToWelcomeHidden: false,
                returnToDashboardHidden: !hasExistingDashboard,
                openDashboardHidden: true,
                openDashboardKeyEquivalent: ""
            )
            retryButton.title = "Retry Import"

        case .succeeded:
            currentPhase = .ready
            titleLabel.stringValue = "Your history is ready"
            heroView.setPhase(.ready, progress: 1, running: false, failed: false)
            if let summary = lastSummary {
                populateSummaryStack(with: summary)
                statusLabel.stringValue = "Explore the music you've lived with."
                summaryStack.isHidden = false
            } else {
                statusLabel.stringValue = "Explore the music you've lived with."
                summaryStack.isHidden = true
            }
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            statusPillsStack.isHidden = true
            applyVisibility(
                stepper: (phase: .ready, failed: false, completedPhases: nil),
                errorBoxHidden: true,
                cancelHidden: true,
                cancelEnabled: nil,
                retryHidden: true,
                chooseFolderHidden: true,
                backToWelcomeHidden: true,
                returnToDashboardHidden: true,
                openDashboardHidden: false,
                openDashboardKeyEquivalent: "\r"
            )
            openDashboardButton.title = "Explore history"
            errorLabel.stringValue = ""
            resetErrorDetails()

        case .cancelled:
            titleLabel.stringValue = "Import cancelled"
            lastSummary = nil
            heroView.setPhase(currentPhase, progress: Float(lastFraction), running: false, failed: false)
            statusLabel.stringValue = "No dashboard was changed."
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            summaryStack.isHidden = true
            applyVisibility(
                stepper: nil,
                errorBoxHidden: true,
                cancelHidden: true,
                cancelEnabled: nil,
                retryHidden: true,
                chooseFolderHidden: false,
                backToWelcomeHidden: false,
                returnToDashboardHidden: !hasExistingDashboard,
                openDashboardHidden: true,
                openDashboardKeyEquivalent: ""
            )
        }
        syncPresentationLayout()
    }

    func setStep(_ progress: ImportProgress) {
        apply(.running(stepIndex: progress.index, total: progress.total, stepTitle: progress.stepTitle))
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
        let exportSymbol: String
        let exportText: String
        let exportTint: NSColor
        let exportFill: NSColor
        let exportBorder: NSColor
        switch preflightStatus {
        case .done:
            exportSymbol = "checkmark.circle.fill"
            exportText = "Apple Music export"
            exportTint = Theme.onboardingSuccessText
            exportFill = Theme.surfaceSubtle
            exportBorder = Theme.onboardingSuccessText.withAlphaComponent(0.35)
        case .failed:
            exportSymbol = "xmark.circle.fill"
            exportText = "Apple Music export missing required file"
            exportTint = Theme.onboardingFailureText
            exportFill = Theme.onboardingErrorBackground
            exportBorder = Theme.onboardingErrorBorder
        default:
            exportSymbol = "circle"
            exportText = "Checking Apple Music export"
            exportTint = Theme.raspberryDeep
            exportFill = Theme.surfaceSubtle
            exportBorder = Theme.border
        }
        statusPillsStack.addArrangedSubview(
            ImportStatusPill(symbolName: exportSymbol, text: exportText, tint: exportTint, fill: exportFill, border: exportBorder)
        )

        if let musicLibStatus = stageStatuses["music_library"] {
            let libSymbol: String
            let libText: String
            let libTint: NSColor
            switch musicLibStatus {
            case .done:
                libSymbol = "checkmark.circle.fill"
                libText = "Local Music library"
                libTint = Theme.onboardingSuccessText
            case .skipped:
                libSymbol = "minus.circle"
                libText = "Local Music library skipped"
                libTint = Theme.textTertiary
            default:
                libSymbol = "circle"
                libText = "Local Music library"
                libTint = Theme.textSecondary
            }
            statusPillsStack.addArrangedSubview(
                ImportStatusPill(
                    symbolName: libSymbol,
                    text: libText,
                    tint: libTint,
                    fill: Theme.surfaceSubtle,
                    border: Theme.borderSubtle
                )
            )
        }
    }

    private static func formatInteger(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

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
            applyReadyCheckBadgeAppearance()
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
        guard window != nil, !Motion.reducedMotion(reduceMotionOverride) else { return }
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
            ctx.duration = 0.48
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            readyAmbientBackdrop.animator().alphaValue = 1
            readyGlassBackdrop.animator().alphaValue = 1
            contentStack.animator().alphaValue = 1
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.48)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        applyScale(readyGlassBackdrop, 1.0)
        applyScale(contentStack, 1.0)
        CATransaction.commit()
    }

    // Keep the card visible while publication finishes and the dashboard lays out.
    @objc private func openDashboardClicked() {
        guard !isOpeningDashboard, let onOpenDashboard else { return }
        isOpeningDashboard = true
        openDashboardButton.isEnabled = false
        onOpenDashboard()
    }
}
