import AppKit
import SwiftUI


struct SettingsGlassCard<Content: View>: View {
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

struct SettingsCardDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }
}

struct SettingsCardRow<Content: View>: View {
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

struct SettingsGlassContainer<Content: View>: View {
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

/// Canonical glass button variant lives in `GlassSurface.swift`; the
/// alias keeps the Settings API (`settingsGlassButton`, `.prominent`, ...)
/// source-compatible.
typealias SettingsGlassButtonVariant = GlassButtonVariant

/// Settings buttons delegate to the shared style in `GlassSurface.swift`.
/// Its defaults are the Settings direct-use parameters: `large == false`
/// (radii 9/11, fonts 12/12.5, paddings 11x5 / 13x6.5), variant-palette
/// glass tint, interactivity tied to `isEnabled`, and the glass-mode
/// border stroke overlay. A typealias (not a forwarding wrapper) keeps
/// `@Environment`/`@State` attached to the style SwiftUI applies.
typealias SettingsGlassButtonStyle = SharedGlassButtonStyle

struct SettingsGlassButtonModifier: ViewModifier {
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
final class SettingsGlassDropdownButton: NSButton {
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

        captionLabel.font = Typography.system(12.5, .medium)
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
            .font: Typography.system(12.5, .medium)
        ]).width)
        return NSSize(width: max(96, 12 + textWidth + 8 + 12 + 10), height: 30)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        HoverTracker.refresh(on: self, replacing: &trackingAreaRef)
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
        menu.font = Typography.system(13, .regular)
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

struct SettingsGlassDropdownControl<Selection: Hashable>: NSViewRepresentable {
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

struct SettingsKeyValueRow: View {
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


@MainActor
final class SettingsWindowBackdropView: NSView {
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


struct AlwaysVisibleScrollerConfigurator: NSViewRepresentable {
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
