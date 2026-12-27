import AppKit
import SwiftUI

// MARK: - Sections

enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general
    case data
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .data: return "Data"
        case .diagnostics: return "Diagnostics"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .data: return "folder"
        case .diagnostics: return "stethoscope"
        }
    }
}

struct SettingsActions {
    var revealSnapshot: @MainActor () -> Void
    var copySnapshotPath: @MainActor () -> Void
    var copyDiagnostics: @MainActor () -> Void
    var items: [SnapshotDataControls.Item] = []
    var status = ""
    var current: SnapshotDataControls.Item?
    var reimport: @MainActor () -> Void = {}
    var reveal: @MainActor (SnapshotDataControls.Item) -> Void = { _ in }
    var remove: @MainActor (SnapshotDataControls.Item) -> Void = { _ in }
    var removeAll: @MainActor () -> Void = {}
    var inspectArtworkCache: @MainActor () -> Void = {}
    var prefetchTopCovers: @MainActor () -> Void = {}
}

// MARK: - Liquid Glass SwiftUI helpers

private struct SettingsGlassCard<Content: View>: View {
    let title: String?
    let footer: String?
    let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        _ title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    private var surfaceKind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
            }

            cardSurface

            if let footer {
                Text(footer)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 12)
                    .padding(.trailing, 8)
            }
        }
    }

    @ViewBuilder
    private var cardSurface: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let inner = VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        switch surfaceKind {
        case .glass:
            inner
                .glassEffect(.regular.tint(Color(white: 0.14, opacity: 0.18)), in: shape)
        case .solidFallback:
            inner
                .background(Color(nsColor: Theme.surface), in: shape)
                .overlay(
                    shape.strokeBorder(
                        Color(nsColor: contrast == .increased ? Theme.borderStrong : Theme.borderSubtle),
                        lineWidth: 1
                    )
                )
        }
    }
}

private struct SettingsCardDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }
}

private struct SettingsCardRow<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsGlassContainer<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(spacing: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    private var surfaceKind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: spacing) {
            content
        }
        if surfaceKind == .glass {
            GlassEffectContainer(spacing: spacing) {
                stack
            }
        } else {
            stack
        }
    }
}

private struct SettingsLiquidGlassBackground: NSViewRepresentable {
    var cornerRadius: CGFloat = 10
    var style: LiquidGlassSurfaceView.Style = .regular
    var tintColor: NSColor? = Theme.controlGlassTint
    var interactive: Bool = true
    var fallbackColor: NSColor = Theme.controlSurface
    var fallbackBorderColor: NSColor? = Theme.borderStrong.withAlphaComponent(0.65)
    var fallbackBorderWidth: CGFloat = 0.75

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> LiquidGlassSurfaceView {
        LiquidGlassSurfaceView(configuration: .init(
            style: style,
            cornerRadius: cornerRadius,
            tintColor: tintColor,
            interactive: interactive,
            fallbackColor: fallbackColor,
            fallbackBorderColor: fallbackBorderColor,
            fallbackBorderWidth: fallbackBorderWidth
        ))
    }

    func updateNSView(_ nsView: LiquidGlassSurfaceView, context: Context) {
        nsView.apply(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased
        )
    }
}

enum SettingsGlassButtonVariant {
    case neutral
    case prominent
    case destructive
}

struct SettingsGlassButtonStyle: ButtonStyle {
    var variant: SettingsGlassButtonVariant = .neutral
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    private var surfaceKind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    func makeBody(configuration: Configuration) -> some View {
        let cornerRadius: CGFloat = compact ? 9 : 11
        configuration.label
            .font(.system(size: compact ? 12 : 12.5, weight: variant == .prominent ? .semibold : .medium))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? 11 : 13)
            .padding(.vertical, compact ? 5 : 6.5)
            .background {
                ZStack {
                    SettingsLiquidGlassBackground(
                        cornerRadius: cornerRadius,
                        style: .regular,
                        tintColor: tintColor,
                        interactive: isEnabled,
                        fallbackColor: fallbackFill(isPressed: configuration.isPressed),
                        fallbackBorderColor: borderColor,
                        fallbackBorderWidth: 0.75
                    )
                    if isEnabled && (configuration.isPressed || isHovered) {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.07))
                    }
                    if surfaceKind == .glass {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color(nsColor: borderColor), lineWidth: 0.75)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.975 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in isHovered = hovering }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var foregroundColor: Color {
        switch variant {
        case .prominent:
            return .white
        case .neutral:
            return Color(nsColor: Theme.textPrimary)
        case .destructive:
            return Color(nsColor: Theme.raspberryDeep)
        }
    }

    private var tintColor: NSColor {
        switch variant {
        case .prominent:
            return Theme.raspberryDeepFill.withAlphaComponent(0.55)
        case .neutral:
            return Theme.controlGlassTint
        case .destructive:
            return Theme.raspberryTint.withAlphaComponent(0.72)
        }
    }

    private func fallbackFill(isPressed: Bool) -> NSColor {
        switch variant {
        case .prominent:
            return isPressed ? Theme.raspberryDeepFill : Theme.raspberryDeepFill.withAlphaComponent(0.88)
        case .neutral:
            return isPressed ? Theme.controlSurfacePressed : (isHovered ? Theme.controlSurfaceHover : Theme.controlSurface)
        case .destructive:
            return isPressed ? Theme.raspberryTint.withAlphaComponent(0.95) : Theme.raspberryTint.withAlphaComponent(0.75)
        }
    }

    private var borderColor: NSColor {
        switch variant {
        case .prominent:
            return NSColor(hex: 0xFF8A9E, alpha: 0.34)
        case .neutral:
            return NSColor(hex: 0xFFFFFF, alpha: 0.13)
        case .destructive:
            return Theme.raspberryBorder.withAlphaComponent(0.9)
        }
    }
}

private struct SettingsGlassButtonModifier: ViewModifier {
    var variant: SettingsGlassButtonVariant
    var compact: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var surfaceKind: LiquidGlassSurfaceKind {
        LiquidGlassPolicy.surfaceKind(
            reduceTransparency: reduceTransparency,
            increaseContrast: contrast == .increased,
            forceFallback: LiquidGlassPolicy.environmentForcesFallback()
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if surfaceKind == .glass {
            switch variant {
            case .prominent:
                content
                    .buttonStyle(.glass)
                    .controlSize(compact ? .small : .regular)
                    .tint(Color(nsColor: Theme.raspberryDeepFill.withAlphaComponent(0.45)))
            case .neutral:
                content
                    .buttonStyle(.glass)
                    .controlSize(compact ? .small : .regular)
            case .destructive:
                content
                    .buttonStyle(.glass)
                    .controlSize(compact ? .small : .regular)
                    .tint(Color(nsColor: Theme.raspberryTint.withAlphaComponent(0.85)))
            }
        } else {
            content.buttonStyle(SettingsGlassButtonStyle(variant: variant, compact: compact))
        }
    }
}

extension View {
    func settingsGlassButton(_ variant: SettingsGlassButtonVariant = .neutral, compact: Bool = false) -> some View {
        modifier(SettingsGlassButtonModifier(variant: variant, compact: compact))
    }
}

/// Native interactive Liquid Glass dropdown button backed by `LiquidGlassSurfaceView`
/// and a real `NSMenu` so SwiftUI never strips the glass capsule chrome.
@MainActor
private final class SettingsGlassDropdownButton: NSButton {
    private let glassBacking: LiquidGlassSurfaceView
    private let captionLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    var optionTitles: [String] = []
    var selectedIndex: Int = 0 {
        didSet { updateDisplay() }
    }
    var onSelectIndex: ((Int) -> Void)?

    init() {
        glassBacking = LiquidGlassSurfaceView(configuration: .init(
            style: .regular,
            cornerRadius: 15,
            tintColor: NSColor.white.withAlphaComponent(0.08),
            interactive: true,
            fallbackColor: Theme.controlSurface,
            fallbackBorderColor: NSColor.white.withAlphaComponent(0.16),
            fallbackBorderWidth: 0.75
        ))
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        title = ""
        image = nil
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        focusRingType = .exterior
        translatesAutoresizingMaskIntoConstraints = false
        target = self
        action = #selector(openMenu)
        setAccessibilityRole(.popUpButton)

        glassBacking.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassBacking)

        captionLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        captionLabel.textColor = Theme.textPrimary
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.setAccessibilityElement(false)
        addSubview(captionLabel)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.contentTintColor = Theme.textSecondary
        chevronView.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
        chevronView.setAccessibilityElement(false)
        addSubview(chevronView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            glassBacking.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassBacking.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassBacking.topAnchor.constraint(equalTo: topAnchor),
            glassBacking.bottomAnchor.constraint(equalTo: bottomAnchor),

            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            captionLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            chevronView.leadingAnchor.constraint(equalTo: captionLabel.trailingAnchor, constant: 8),
            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private var currentTitle: String {
        guard optionTitles.indices.contains(selectedIndex) else { return "" }
        return optionTitles[selectedIndex]
    }

    private func updateDisplay() {
        captionLabel.stringValue = currentTitle
        setAccessibilityValue(currentTitle)
        invalidateIntrinsicContentSize()
    }

    func refreshSurfaceIfNeeded() {
        let desired = LiquidGlassPolicy.currentSurfaceKind()
        if glassBacking.effectiveSurfaceKind != desired {
            glassBacking.applySurface(kind: desired)
        }
    }

    override var intrinsicContentSize: NSSize {
        let textWidth = ceil((currentTitle as NSString).size(withAttributes: [
            .font: FontSupport.system(size: 12.5, weight: .medium)
        ]).width)
        return NSSize(width: max(96, 12 + textWidth + 8 + 12 + 10), height: 30)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        chevronView.contentTintColor = Theme.textPrimary
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        chevronView.contentTintColor = Theme.textSecondary
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func openMenu() {
        let menu = NSMenu()
        menu.font = FontSupport.system(size: 13, weight: .regular)
        for (index, title) in optionTitles.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(menuItemPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = index == selectedIndex ? .on : .off
            menu.addItem(item)
        }
        let selectedItem = menu.items.indices.contains(selectedIndex) ? menu.items[selectedIndex] : nil
        menu.popUp(positioning: selectedItem, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

    @objc private func menuItemPicked(_ sender: NSMenuItem) {
        let index = sender.tag
        guard optionTitles.indices.contains(index) else { return }
        selectedIndex = index
        onSelectIndex?(index)
    }
}

private struct SettingsGlassDropdownControl<Selection: Hashable>: NSViewRepresentable {
    let title: String
    let options: [Selection]
    let selectedIndex: Int
    let labels: [String]
    let accessibilityHint: String?
    let onSelectIndex: (Int) -> Void

    func makeNSView(context: Context) -> SettingsGlassDropdownButton {
        let button = SettingsGlassDropdownButton()
        button.optionTitles = labels
        button.selectedIndex = selectedIndex
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(accessibilityHint)
        button.onSelectIndex = onSelectIndex
        return button
    }

    func updateNSView(_ nsView: SettingsGlassDropdownButton, context: Context) {
        nsView.optionTitles = labels
        if nsView.selectedIndex != selectedIndex {
            nsView.selectedIndex = selectedIndex
        }
        nsView.setAccessibilityLabel(title)
        nsView.setAccessibilityHelp(accessibilityHint)
        nsView.onSelectIndex = onSelectIndex
        nsView.refreshSurfaceIfNeeded()
    }
}

struct SettingsGlassMenuPicker<Selection: Hashable>: View {
    let title: String
    let options: [Selection]
    let selection: Binding<Selection>
    let label: (Selection) -> String
    var accessibilityHint: String?

    var body: some View {
        let labels = options.map(label)
        let selectedIndex = options.firstIndex(of: selection.wrappedValue) ?? 0
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
            Spacer(minLength: 12)
            SettingsGlassDropdownControl(
                title: title,
                options: options,
                selectedIndex: selectedIndex,
                labels: labels,
                accessibilityHint: accessibilityHint
            ) { index in
                guard options.indices.contains(index) else { return }
                selection.wrappedValue = options[index]
            }
            .fixedSize()
        }
    }
}

struct SettingsStatusBadge: View {
    let text: String
    var tint: Color = Color(nsColor: Theme.textSecondary)
    var background: Color = Color.white.opacity(0.08)

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(background, in: Capsule())
    }
}

private struct SettingsKeyValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Full-window Liquid Glass backdrop

@MainActor
private final class SettingsWindowBackdropView: NSView {
    private let surfaceView = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 0,
        tintColor: Theme.settingsShellTint,
        interactive: false,
        fallbackColor: Theme.canvas,
        fallbackBorderColor: nil
    ))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(surfaceView)
        NSLayoutConstraint.activate([
            surfaceView.leadingAnchor.constraint(equalTo: leadingAnchor),
            surfaceView.trailingAnchor.constraint(equalTo: trailingAnchor),
            surfaceView.topAnchor.constraint(equalTo: topAnchor),
            surfaceView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshSurface() {
        surfaceView.refreshSurface()
    }
}

// MARK: - SwiftUI content

private struct AlwaysVisibleScrollerConfigurator: NSViewRepresentable {
    final class ProbeView: NSView {
        private func applyScrollerPolicy() {
            guard let scrollView = enclosingScrollView else { return }
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = false
            if scrollView.scrollerStyle != .legacy {
                scrollView.scrollerStyle = .legacy
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyScrollerPolicy()
            DispatchQueue.main.async { [weak self] in
                self?.applyScrollerPolicy()
            }
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            applyScrollerPolicy()
        }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        DispatchQueue.main.async {
            guard let scrollView = nsView.enclosingScrollView else { return }
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = false
            if scrollView.scrollerStyle != .legacy {
                scrollView.scrollerStyle = .legacy
            }
        }
    }
}

@MainActor
struct SettingsRootView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var artworkCache: ArtworkCacheInspectorModel
    let section: SettingsSection
    let store: DashboardStore
    let actions: SettingsActions

    var body: some View {
        ScrollView {
            SettingsGlassContainer(spacing: 18) {
                switch section {
                case .general:
                    GeneralSettingsSection(settings: settings)
                case .data:
                    DataSettingsSection(
                        settings: settings,
                        artworkCache: artworkCache,
                        store: store,
                        actions: actions
                    )
                case .diagnostics:
                    DiagnosticsSettingsSection(store: store, actions: actions)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 22)
            .background(AlwaysVisibleScrollerConfigurator())
        }
        .scrollIndicators(.visible)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 280, idealHeight: 590)
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $artworkCache.isInspectorPresented) {
            ArtworkCacheInspectorSheet(model: artworkCache)
        }
    }
}

@MainActor
private struct GeneralSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @State private var showResetConfirmation = false

    var body: some View {
        SettingsGlassCard(
            "Startup",
            footer: "Preferences are stored locally in your user defaults."
        ) {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsGlassMenuPicker(
                        title: "Default time range",
                        options: TimeRange.allCases,
                        selection: Binding(
                            get: { settings.defaultRange },
                            set: { settings.defaultRange = $0 }
                        ),
                        label: rangeTitle,
                        accessibilityHint: "The overview opens with this range each time the app launches."
                    )
                    Text("Applied when a window opens and whenever you change it while viewing the overview or years sections.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsCardDivider()

            SettingsCardRow {
                HStack(spacing: 12) {
                    Text("Start with sidebar collapsed")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    Spacer(minLength: 12)
                    Toggle(
                        "Start with sidebar collapsed",
                        isOn: Binding(
                            get: { settings.startWithSidebarCollapsed },
                            set: { settings.startWithSidebarCollapsed = $0 }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Start with sidebar collapsed")
                    .accessibilityHint("Applies the next time the app launches.")
                }
            }
        }

        SettingsGlassCard("Accessibility") {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsGlassMenuPicker(
                        title: "Reduce motion",
                        options: ReduceMotionPolicy.allCases,
                        selection: Binding(
                            get: { settings.reduceMotionPolicy },
                            set: { settings.reduceMotionPolicy = $0 }
                        ),
                        label: \.title,
                        accessibilityHint: "Controls animations across charts, navigation, and transitions."
                    )
                    Text(settings.reduceMotionPolicy.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        SettingsGlassCard("Artwork lookup") {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        Text(ArtworkPrivacyCopy.toggleTitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        Spacer(minLength: 12)
                        Toggle(
                            ArtworkPrivacyCopy.toggleTitle,
                            isOn: Binding(
                                get: { settings.fetchMissingArtworkFromApple },
                                set: { settings.fetchMissingArtworkFromApple = $0 }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Color(nsColor: Theme.raspberry))
                        .accessibilityLabel(ArtworkPrivacyCopy.toggleTitle)
                        .accessibilityHint(ArtworkPrivacyCopy.disclosure)
                    }

                    Text(ArtworkPrivacyCopy.disclosure)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        SettingsGlassCard(
            "Reset",
            footer: "Restores the default time range (30 Days), Follow System motion, artwork lookup, and an expanded sidebar."
        ) {
            SettingsCardRow {
                Button("Reset All Settings to Defaults…", role: .destructive) {
                    showResetConfirmation = true
                }
                .settingsGlassButton(.destructive, compact: true)
                .accessibilityLabel("Reset all settings to defaults")
            }
        }
        .alert("Reset all settings to defaults?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive) {
                settings.resetToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your snapshot data is not affected.")
        }
    }

    private func rangeTitle(_ range: TimeRange) -> String {
        switch range {
        case .days7: return "Last 7 Days"
        case .days30: return "Last 30 Days"
        case .days90: return "Last 90 Days"
        case .allTime: return "All Time"
        case .custom: return "Custom"
        }
    }
}

@MainActor
private struct DataSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var artworkCache: ArtworkCacheInspectorModel
    @State private var showClearAllConfirmation = false
    let store: DashboardStore
    let actions: SettingsActions

    var body: some View {
        let snapshotPath = store.sourcePath
        let directoryPath = SettingsDataInspector.dataDirectoryURL(for: snapshotPath)?.path
        let snapshotExists = SettingsDataInspector.snapshotExists(for: snapshotPath)
        let statuses = SettingsDataInspector.siblingStatuses(for: snapshotPath)
        let otherItems = actions.items.filter { $0.id != actions.current?.id }
        let removableItems = actions.items.filter(\.removable)
        let totalBytes = actions.items.reduce(Int64(0)) { $0 + $1.bytes }

        SettingsGlassCard(
            "Open dashboard",
            footer: actions.current?.removable == false
                ? "An unsafe legacy dashboard prevents deletion. You can still reimport."
                : "Reimport creates a fresh snapshot. Your original export stays untouched."
        ) {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 12) {
                    if let current = actions.current {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .center, spacing: 8) {
                                Text(current.date.formatted(date: .long, time: .standard))
                                    .font(.system(size: 13.5, weight: .semibold))
                                SettingsStatusBadge(
                                    text: current.active ? "Current" : "Open saved",
                                    tint: current.active ? Color(nsColor: Theme.raspberryDeep) : Color(nsColor: Theme.textSecondary),
                                    background: current.active ? Color(nsColor: Theme.raspberryTint.withAlphaComponent(0.75)) : Color.white.opacity(0.08)
                                )
                            }
                            Text(ByteCountFormatter.string(fromByteCount: current.bytes, countStyle: .file))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(actions.status)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Button {
                            actions.reimport()
                        } label: {
                            Label("Reimport…", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .settingsGlassButton(.prominent)
                        .accessibilityHint("Choose the same export or a different folder to build a fresh import.")

                        Spacer(minLength: 8)

                        if let current = actions.current {
                            Button {
                                actions.reveal(current)
                            } label: {
                                Label("Show in Folder", systemImage: "folder")
                            }
                            .settingsGlassButton(.neutral)
                        }

                        Button(role: .destructive) {
                            if let current = actions.current { actions.remove(current) }
                        } label: {
                            Label("Delete…", systemImage: "trash")
                        }
                        .settingsGlassButton(.destructive)
                        .disabled(actions.current?.removable != true)
                    }
                }
            }
        }

        SettingsGlassCard(
            "Artwork cache",
            footer: "Covers are stored once in an app-wide cache. Apple CDN covers are only fetched when Fetch missing artwork from Apple is on."
        ) {
            SettingsCardRow {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let stats = artworkCache.stats {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ByteCountFormatter.string(fromByteCount: stats.totalBytes, countStyle: .file))
                                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                            Text("\(stats.totalCount) cached \(stats.totalCount == 1 ? "cover" : "covers")")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    } else if let errorMessage = artworkCache.errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Calculating…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                }
            }

            if let stats = artworkCache.stats {
                ForEach(ArtworkCacheBucket.allCases) { bucket in
                    let count = stats.count(for: bucket)
                    let bytes = ByteCountFormatter.string(fromByteCount: stats.bytes(for: bucket), countStyle: .file)
                    SettingsCardDivider()
                    SettingsCardRow {
                        HStack(spacing: 8) {
                            SettingsStatusBadge(text: bucket.title)
                            Spacer(minLength: 8)
                            Text("\(count)")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(bytes)
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(bucket.title), \(count) \(count == 1 ? "cover" : "covers"), \(bytes)")
                    }
                }
            }

            if let errorMessage = artworkCache.errorMessage, artworkCache.stats != nil {
                SettingsCardDivider()
                SettingsCardRow {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsCardDivider()

            SettingsCardRow {
                SettingsGlassMenuPicker(
                    title: "Max cache size",
                    options: ArtworkCacheLimit.allCases,
                    selection: Binding(
                        get: { settings.artworkCacheLimit },
                        set: { settings.artworkCacheLimit = $0 }
                    ),
                    label: \.title,
                    accessibilityHint: "Limits disk space used by downloaded Apple CDN covers. Oldest covers are evicted first."
                )
            }

            SettingsCardDivider()

            SettingsCardRow {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            actions.inspectArtworkCache()
                        } label: {
                            Label("Inspect Cache…", systemImage: "photo.on.rectangle.angled")
                        }
                        .settingsGlassButton(.prominent)
                        .accessibilityLabel("Inspect artwork cache")

                        Button {
                            actions.prefetchTopCovers()
                        } label: {
                            Label("Prefetch Top Covers", systemImage: "arrow.down.circle")
                        }
                        .settingsGlassButton(.neutral)
                        .accessibilityLabel("Prefetch top covers")

                        Spacer(minLength: 8)
                    }

                    HStack(spacing: 8) {
                        Button {
                            Task { @MainActor in
                                await artworkCache.clearRemoteCache()
                            }
                        } label: {
                            Label("Clear Remote Cache", systemImage: "trash")
                        }
                        .settingsGlassButton(.neutral)
                        .accessibilityLabel("Clear remote artwork cache")

                        Button(role: .destructive) {
                            showClearAllConfirmation = true
                        } label: {
                            Label("Clear All…", systemImage: "trash.fill")
                        }
                        .settingsGlassButton(.destructive)
                        .accessibilityLabel("Clear all artwork cache")

                        Spacer(minLength: 8)
                    }

                    if let prefetchMessage = artworkCache.prefetchMessage {
                        Text(prefetchMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(prefetchMessage)
                    }
                }
            }
        }
        .task {
            if artworkCache.stats == nil {
                await artworkCache.refresh()
            }
        }
        .alert("Clear all cached artwork?", isPresented: $showClearAllConfirmation) {
            Button("Clear All", role: .destructive) {
                Task { @MainActor in
                    await artworkCache.clearAllCache()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cached covers from Music.app, Apple CDN, and playlists will be removed. Your listening history and snapshots are not affected.")
        }

        if !actions.items.isEmpty {
            SettingsGlassCard(otherItems.isEmpty ? "Manage snapshots" : "Other managed imports") {
                ForEach(otherItems) { item in
                    let title = item.date.formatted(date: .abbreviated, time: .standard)
                    SettingsCardRow {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(title)
                                        .font(.system(size: 13, weight: .medium))
                                    if item.active {
                                        SettingsStatusBadge(
                                            text: "Active",
                                            tint: Color(nsColor: Theme.raspberryDeep),
                                            background: Color(nsColor: Theme.raspberryTint.withAlphaComponent(0.75))
                                        )
                                    }
                                }
                                Text("\(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)) · \(item.id.uuidString.prefix(8))")
                                    .foregroundStyle(.secondary)
                                    .font(.system(size: 11.5).monospacedDigit())
                            }
                            Spacer(minLength: 8)
                            Button {
                                actions.reveal(item)
                            } label: {
                                Label("Show in Folder", systemImage: "folder")
                            }
                            .settingsGlassButton(.neutral, compact: true)
                            .accessibilityLabel("Show snapshot from \(title) in folder")

                            Button(role: .destructive) {
                                actions.remove(item)
                            } label: {
                                Text("Delete…")
                            }
                            .settingsGlassButton(.destructive, compact: true)
                            .disabled(!item.removable)
                            .accessibilityLabel("Delete snapshot from \(title)")
                        }
                    }
                    SettingsCardDivider()
                }

                SettingsCardRow {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(actions.items.count) managed \(actions.items.count == 1 ? "snapshot" : "snapshots")")
                                .font(.system(size: 12.5, weight: .medium))
                            Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) + " total")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(role: .destructive) {
                            actions.removeAll()
                        } label: {
                            Label("Delete All…", systemImage: "trash")
                        }
                        .settingsGlassButton(.destructive, compact: true)
                        .disabled(removableItems.isEmpty)
                        .accessibilityLabel("Delete all snapshots")
                    }
                }
            }
        }

        SettingsGlassCard(
            "Listening database",
            footer: SettingsWindowController.snapshotFooterText
        ) {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsPathRow(
                        title: "Database file",
                        value: snapshotPath ?? "No database path was supplied."
                    )
                    HStack(spacing: 8) {
                        Button {
                            actions.revealSnapshot()
                        } label: {
                            Label("Show in Folder", systemImage: "folder")
                        }
                        .settingsGlassButton(.neutral, compact: true)
                        .disabled(!snapshotExists)
                        .accessibilityLabel("Show database in folder")

                        Button {
                            actions.copySnapshotPath()
                        } label: {
                            Label("Copy Path", systemImage: "doc.on.doc")
                        }
                        .settingsGlassButton(.neutral, compact: true)
                        .disabled(snapshotPath == nil)
                        .accessibilityLabel("Copy database path")
                    }
                }
            }

            SettingsCardDivider()

            SettingsCardRow {
                SettingsPathRow(
                    title: "Data directory",
                    value: directoryPath ?? "Unavailable"
                )
            }
        }

        SettingsGlassCard(
            "Optional sibling files",
            footer: "Availability only. Report contents are never displayed here."
        ) {
            ForEach(Array(statuses.enumerated()), id: \.element.id) { index, status in
                if index > 0 {
                    SettingsCardDivider()
                }
                SettingsCardRow {
                    HStack(spacing: 8) {
                        Image(systemName: status.isAvailable ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(status.isAvailable ? Color(nsColor: Theme.successText) : Color.secondary)
                            .accessibilityHidden(true)
                        Text(status.fileName)
                            .font(.system(size: 12.5, design: .monospaced))
                        Spacer(minLength: 12)
                        SettingsStatusBadge(
                            text: status.isAvailable ? "Available" : "Not found",
                            tint: status.isAvailable ? Color(nsColor: Theme.successText) : Color(nsColor: Theme.textTertiary),
                            background: status.isAvailable ? Color(nsColor: Theme.successFill.withAlphaComponent(0.8)) : Color.white.opacity(0.06)
                        )
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(status.fileName), \(status.isAvailable ? "available" : "not found")")
                }
            }
        }
    }
}

@MainActor
private struct DiagnosticsSettingsSection: View {
    let store: DashboardStore
    let actions: SettingsActions
    @State private var didCopy = false

    var body: some View {
        let summary = SettingsDiagnostics.summary(store: store)

        SettingsGlassCard("Summary") {
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "App version",
                    value: "\(SettingsDiagnostics.appVersion) (\(SettingsDiagnostics.buildNumber))"
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Snapshot schema",
                    value: "\(SettingsDiagnostics.supportedSchemaVersion)"
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Aggregate rows",
                    value: "\(store.entries.count)"
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Date span",
                    value: dateSpanText
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Total duration",
                    value: FormatSupport.formatDuration(minutes: store.computeTotalMinutes(for: .allTime))
                )
            }
        }

        SettingsGlassCard("Export") {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        actions.copyDiagnostics()
                        didCopy = true
                    } label: {
                        Label("Copy Diagnostics", systemImage: "doc.on.doc")
                    }
                    .settingsGlassButton(.neutral, compact: true)
                    .accessibilityLabel("Copy aggregate diagnostics to clipboard")

                    if didCopy {
                        Text("Copied aggregate summary to the clipboard.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Diagnostics copied to clipboard")
                    }

                    Text(summary)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var dateSpanText: String {
        guard store.loadError == nil, store.entries.count > 0 else { return "Unavailable" }
        let start = CivilDate.fromDayNumber(store.allTimeStartDayNumber).isoString
        let end = CivilDate.fromDayNumber(store.endDayNumber).isoString
        return "\(start) to \(end) (\(store.allTimeDayCount) days)"
    }
}

private struct SettingsPathRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }
}

// MARK: - Window controller

@MainActor
final class SettingsWindowController: NSWindowController {
    static let snapshotFooterText = "Loads listening.duckdb and verified optional sibling files from this directory."

    let settings: AppSettings
    private(set) var artworkCacheModel: ArtworkCacheInspectorModel
    private(set) var store: DashboardStore

    private var hostingView: NSHostingView<SettingsRootView>!
    private var controls: SnapshotDataControls?
    private var items: [SnapshotDataControls.Item] = []
    private var status = ""
    private var revision = UUID()
    var canModify: () -> Bool = { false }
    var didRemove: (SnapshotDataControls, SnapshotDataControls.Item) -> Void = { _, _ in }
    var didRemoveAll: (SnapshotDataControls, [SnapshotDataControls.Item]) -> Void = { _, _ in }
    var onReimport: () -> Void = {}
    private var opened: SnapshotDataControls.OpenDashboard?
    private var current: SnapshotDataControls.Item? {
        items.first { opened?.belongs(to: $0) == true }
    }

    func refresh(store: DashboardStore, controls: SnapshotDataControls?, opened: SnapshotDataControls.OpenDashboard?) {
        self.store = store
        self.opened = opened
        self.controls = controls
        reload()
        Task { [weak self] in
            await self?.artworkCacheModel.refresh()
        }
    }

    private func reload() {
        revision = UUID()
        let token = revision
        items = []
        status = "Checking imports…"
        hostingView.rootView = makeRootView()
        guard let controls else {
            status = "No managed folder is configured. Only verified app imports can be deleted."
            hostingView.rootView = makeRootView()
            return
        }
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { try? controls.list() }.value
            guard let self, revision == token else { return }
            items = result ?? []
            status = current == nil
                ? "This database is external or could not be verified. Only verified app imports can be deleted."
                : ""
            hostingView.rootView = makeRootView()
        }
    }

    private func confirm(_ item: SnapshotDataControls.Item) {
        guard let window, let controls, canModify() else { return unavailable() }
        let alert = NSAlert()
        alert.messageText = "Delete snapshot from \(item.date.formatted(date: .abbreviated, time: .standard))?"
        let effect = current == item ? "This dashboard will close and Welcome will open." :
            item.active ? "The default import will be removed. This dashboard will stay open." :
            "This saved snapshot will be removed. This dashboard will stay open."
        alert.informativeText = "\(item.id.uuidString)\n\(effect) Your original export and other snapshots will stay untouched."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            guard canModify(), items.contains(item) else { return unavailable() }
            do {
                try controls.moveToTrash(item)
                reload()
                didRemove(controls, item)
            } catch SnapshotDataControls.Failure.rollback {
                unavailable("Could not restore the active pointer. Reopen a verified import before continuing.")
            } catch { unavailable() }
        }
    }

    private func confirmDeleteAll() {
        let targets = items.filter(\.removable)
        guard !targets.isEmpty, let window, let controls, canModify() else { return unavailable() }
        let alert = NSAlert()
        let count = targets.count
        let includesCurrent = current.map { c in targets.contains(c) } ?? false
        alert.messageText = count == 1 ? "Delete 1 snapshot?" : "Delete all \(count) snapshots?"
        let skipped = items.count - targets.count
        let effect = includesCurrent
            ? "This dashboard will close and Welcome will open."
            : "This dashboard will stay open."
        let skippedNote = skipped > 0 ? " \(skipped) protected legacy \(skipped == 1 ? "snapshot" : "snapshots") will be skipped." : ""
        alert.informativeText = "\(effect) Your original export will stay untouched.\(skippedNote)"
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: count == 1 ? "Delete" : "Delete All").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            guard canModify(), targets.allSatisfy({ self.items.contains($0) }) else { return unavailable() }
            do {
                try controls.moveAllToTrash(targets)
                reload()
                didRemoveAll(controls, targets)
            } catch SnapshotDataControls.Failure.rollback {
                unavailable("Could not restore the active pointer. Reopen a verified import before continuing.")
            } catch { unavailable() }
        }
    }

    private func unavailable(_ message: String = "Data changed, is busy, or cannot be deleted safely. Reopen Settings to refresh.") {
        items = []
        status = message
        hostingView.rootView = makeRootView()
    }
    private let shellView = NSView()
    private let backdropView = SettingsWindowBackdropView()
    let tabBar = SettingsTabBarView()
    let contentContainer = NSView()
    private(set) var selectedSection: SettingsSection = .general

    init(
        store: DashboardStore,
        settings: AppSettings = .shared,
        artworkCache: ArtworkCacheInspector = .shared
    ) {
        self.store = store
        self.settings = settings
        self.artworkCacheModel = ArtworkCacheInspectorModel(inspector: artworkCache)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        DarkAppearance.apply(to: window)
        window.contentMinSize = NSSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        buildShell()
        hostingView = NSHostingView(rootView: makeRootView())
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])
        window.contentView = shellView
        window.setContentSize(NSSize(width: 640, height: 650))

        tabBar.onSelect = { [weak self] section in
            self?.selectSection(section)
        }

        Task { [weak self] in
            await self?.artworkCacheModel.refresh()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildShell() {
        shellView.wantsLayer = true
        shellView.translatesAutoresizingMaskIntoConstraints = true
        shellView.layer?.backgroundColor = NSColor.clear.cgColor
        shellView.frame = NSRect(x: 0, y: 0, width: 640, height: 650)
        shellView.autoresizingMask = [.width, .height]

        contentContainer.wantsLayer = true
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor

        shellView.addSubview(backdropView)
        shellView.addSubview(tabBar)
        shellView.addSubview(contentContainer)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: shellView.topAnchor),
            backdropView.leadingAnchor.constraint(equalTo: shellView.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: shellView.trailingAnchor),
            backdropView.bottomAnchor.constraint(equalTo: shellView.bottomAnchor),

            tabBar.topAnchor.constraint(equalTo: shellView.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: shellView.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: shellView.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: SettingsTabBarView.preferredHeight),

            contentContainer.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: shellView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: shellView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: shellView.bottomAnchor)
        ])
    }

    func makeRootView() -> SettingsRootView {
        SettingsRootView(
            settings: settings,
            artworkCache: artworkCacheModel,
            section: selectedSection,
            store: store,
            actions: SettingsActions(
                revealSnapshot: { [weak self] in self?.revealSnapshotInFinder() },
                copySnapshotPath: { [weak self] in self?.copySnapshotPath() },
                copyDiagnostics: { [weak self] in self?.copyDiagnostics() },
                items: items, status: status, current: current,
                reimport: { [weak self] in self?.onReimport() },
                reveal: { [weak self] item in
                    guard let url = try? self?.controls?.verifiedURL(item) else {
                        self?.unavailable()
                        return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                },
                remove: { [weak self] in self?.confirm($0) },
                removeAll: { [weak self] in self?.confirmDeleteAll() },
                inspectArtworkCache: { [weak self] in self?.showArtworkCacheInspector() },
                prefetchTopCovers: { [weak self] in self?.requestTopCoversPrefetch() }
            )
        )
    }

    // MARK: Sections

    func selectSection(_ section: SettingsSection) {
        selectedSection = section
        tabBar.setSelectedSection(section)
        hostingView?.rootView = makeRootView()
        if section == .data {
            Task { [weak self] in
                await self?.artworkCacheModel.refresh()
            }
        }
    }

    // MARK: Artwork cache

    func showArtworkCacheInspector() {
        artworkCacheModel.isInspectorPresented = true
        Task { [weak self] in
            await self?.artworkCacheModel.refresh()
        }
    }

    func requestTopCoversPrefetch() {
        let path = store.sourcePath
        Task { [weak self] in
            _ = await self?.artworkCacheModel.prefetchTopCovers(beside: path)
        }
    }

    // MARK: Actions
    func revealSnapshotInFinder() {
        guard let snapshotPath = store.sourcePath,
              SettingsDataInspector.snapshotExists(for: snapshotPath) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: snapshotPath)])
    }

    @discardableResult
    func copySnapshotPath() -> String? {
        guard let snapshotPath = store.sourcePath else { return nil }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snapshotPath, forType: .string)
        return snapshotPath
    }

    @discardableResult
    func copyDiagnostics() -> String {
        let summary = SettingsDiagnostics.summary(store: store)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(summary, forType: .string)
        return summary
    }
}
