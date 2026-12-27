import AppKit
import SwiftUI

// MARK: - Onboarding palette (dark-only, compatibility aliases)

/// Compatibility aliases for tests; production code uses `Theme` tokens directly.
enum OnboardingPalette {
    static let errorBackground = Theme.onboardingErrorBackground
    static let errorBorder = Theme.onboardingErrorBorder
    static let errorText = Theme.onboardingErrorText
    static let errorDetailText = Theme.onboardingErrorDetailText
    static let successText = Theme.onboardingSuccessText
    static let failureText = Theme.onboardingFailureText
}

// MARK: - Recent sources

enum RecentSourceKind: String, Codable, Sendable {
    case exportFolder
    case snapshot
}

struct RecentSource: Codable, Equatable, Sendable {
    let path: String
    let kind: RecentSourceKind
    let dataDir: String?
    let date: Date

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }

    var displayName: String {
        switch kind {
        case .exportFolder:
            return "\(name) (export folder)"
        case .snapshot:
            return name
        }
    }

    var detail: String {
        let parent = url.deletingLastPathComponent().path
        if let dataDir, kind == .exportFolder {
            return "\(parent) → \((dataDir as NSString).abbreviatingWithTildeInPath)"
        }
        return (parent as NSString).abbreviatingWithTildeInPath
    }
}

final class RecentSourcesStore {
    static let maxCount = 8
    private let defaults: UserDefaults
    private let key = "amstats.recentSources.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [RecentSource] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([RecentSource].self, from: data)
        else { return [] }
        let fm = FileManager.default
        return decoded.filter { fm.fileExists(atPath: $0.path) }
    }

    @discardableResult
    func add(path: String, kind: RecentSourceKind, dataDir: String? = nil, date: Date = Date()) -> [RecentSource] {
        var sources = load().filter { !($0.path == path && $0.kind == kind) }
        sources.insert(RecentSource(path: path, kind: kind, dataDir: dataDir, date: date), at: 0)
        if sources.count > Self.maxCount {
            sources = Array(sources.prefix(Self.maxCount))
        }
        persist(sources)
        return sources
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }

    private func persist(_ sources: [RecentSource]) {
        if let data = try? JSONEncoder().encode(sources) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - Welcome view

@MainActor final class WelcomeStore: ObservableObject {
    @Published var state: WelcomeView.State = .idle
    @Published var recentSources: [RecentSource] = []
    @Published var showsUseExistingLocal = false
    @Published var fetchArtworkEnabled = true
}

@MainActor final class WelcomeView: NSView {
    enum State: Equatable { case idle, error(String), working(String) }
    var onImportFolder: (() -> Void)?
    var onOpenSnapshot: (() -> Void)?
    var onUseExistingLocal: (() -> Void)?
    var onOpenRecent: ((RecentSource) -> Void)?
    var onDropExportFolder: ((URL) -> Void)?
    var onDropZipArchive: ((URL) -> Void)?
    var onDropSnapshot: ((URL) -> Void)?
    var onToggleFetchArtwork: ((Bool) -> Void)?

    private let store = WelcomeStore()
    private var hostingView: NSHostingView<WelcomeRootView>!

    var state: State { store.state }
    var recentSources: [RecentSource] { store.recentSources }
    var showsUseExistingLocal: Bool { store.showsUseExistingLocal }

    let titleLabel = NSTextField(labelWithString: "Import your listening history")
    let brandBadge = BrandBadgeView(frame: .zero)
    let heroWaveform = ImportFlowView(frame: .zero)
    let dropZone = WelcomeDropZoneView()
    let stepperView = ImportStepperView()
    let importButton = NSButton(title: "Choose file…", target: nil, action: nil)
    let openSnapshotButton = NSButton(title: "Open Dashboard Snapshot…", target: nil, action: nil)
    let existingLocalButton = NSButton(title: "Use existing analysis/local", target: nil, action: nil)
    let fetchArtworkCheckbox = NSButton(checkboxWithTitle: ArtworkPrivacyCopy.toggleTitle, target: nil, action: nil)
    let fetchArtworkDisclosure = NSTextField(wrappingLabelWithString: ArtworkPrivacyCopy.shortDisclosure)
    let errorBox = NSView()
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let recentStack = NSStackView()
    let recentEmptyLabel = NSTextField(labelWithString: "No recent sources yet.")
    private(set) var recentRowButtons: [NSButton] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        wantsLayer = true
        appearance = DarkAppearance.aqua
        layer?.backgroundColor = Theme.canvas.cgColor
        dropZone.applyAppearance()

        heroWaveform.setAccessibilityElement(false)
        heroWaveform.setPhase(.select, progress: 0, running: false, failed: false)

        stepperView.setPhase(.select)

        titleLabel.font = FontSupport.system(size: 32, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configure(importButton, #selector(importFolderClicked), "welcome.importFolder", primary: true)
        configure(openSnapshotButton, #selector(openSnapshotClicked), "welcome.openSnapshot")
        configure(existingLocalButton, #selector(useExistingLocalClicked), "welcome.useExistingLocal")

        fetchArtworkCheckbox.state = .on
        fetchArtworkCheckbox.font = FontSupport.system(size: 12, weight: .medium)
        fetchArtworkCheckbox.target = self
        fetchArtworkCheckbox.action = #selector(fetchArtworkToggled(_:))
        fetchArtworkCheckbox.setAccessibilityIdentifier("welcome.fetchArtwork")
        fetchArtworkCheckbox.setAccessibilityHelp(ArtworkPrivacyCopy.disclosure)

        fetchArtworkDisclosure.font = FontSupport.system(size: 11)
        fetchArtworkDisclosure.textColor = Theme.textTertiary
        fetchArtworkDisclosure.maximumNumberOfLines = 2
        fetchArtworkDisclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        errorLabel.font = FontSupport.system(size: 12.5, weight: .semibold)
        errorLabel.textColor = Theme.onboardingErrorText
        errorLabel.maximumNumberOfLines = 0
        errorLabel.isSelectable = true

        errorBox.wantsLayer = true
        errorBox.layer?.cornerRadius = 10
        errorBox.layer?.cornerCurve = .continuous
        errorBox.layer?.borderWidth = 0.75
        errorBox.layer?.backgroundColor = Theme.onboardingErrorBackground.cgColor
        errorBox.layer?.borderColor = Theme.onboardingErrorBorder.cgColor
        errorBox.isHidden = true
        errorBox.setAccessibilityIdentifier("welcome.errorBox")

        recentEmptyLabel.isHidden = true
        registerForDraggedTypes([.fileURL])

        hostingView = NSHostingView(rootView: WelcomeRootView(store: store, owner: self))
        hostingView.sizingOptions = []
        hostingView.pin(to: self)
        applyStateAppearance()
    }

    private func configure(_ button: NSButton, _ action: Selector, _ id: String, primary: Bool = false) {
        if primary {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.font = FontSupport.system(size: 13.5, weight: .semibold)
            button.contentTintColor = .white
            button.bezelColor = Theme.raspberry
        } else {
            button.isBordered = false
            button.font = FontSupport.system(size: 12.5, weight: .medium)
            button.contentTintColor = Theme.textSecondary
        }
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.target = self
        button.action = action
        button.setAccessibilityIdentifier(id)
    }

    // MARK: State

    func setState(_ newState: State) {
        store.state = newState
        applyStateAppearance()
    }

    func setRecentSources(_ sources: [RecentSource]) {
        store.recentSources = sources
        recentRowButtons.forEach { $0.removeFromSuperview() }
        recentRowButtons = sources.enumerated().map { index, source in
            let button = NSButton(
                title: "\(source.displayName)   —   \(source.detail)",
                target: self,
                action: #selector(recentClicked(_:))
            )
            button.tag = index
            button.isBordered = false
            button.alignment = .left
            button.font = FontSupport.system(size: 12.5, weight: .medium)
            button.contentTintColor = Theme.raspberryDeep
            button.toolTip = source.path
            button.setAccessibilityLabel("Open recent \(source.displayName)")
            return button
        }
        recentStack.isHidden = sources.isEmpty
        recentEmptyLabel.isHidden = !sources.isEmpty
    }

    func setFetchArtworkEnabled(_ enabled: Bool) {
        fetchArtworkCheckbox.state = enabled ? .on : .off
        store.fetchArtworkEnabled = enabled
    }
    func setUseExistingLocalAvailable(_ available: Bool) { store.showsUseExistingLocal = available; applyStateAppearance() }

    private func applyStateAppearance() {
        let working: Bool
        switch store.state {
        case .idle:
            errorLabel.stringValue = ""
            errorBox.isHidden = true
            dropZone.isHighlighted = false
            working = false
        case .error(let message):
            errorLabel.stringValue = message
            errorBox.isHidden = message.isEmpty
            dropZone.isHighlighted = false
            working = false
        case .working:
            errorBox.isHidden = true
            working = true
        }
        importButton.isEnabled = !working
        openSnapshotButton.isEnabled = !working
        existingLocalButton.isEnabled = !working
        existingLocalButton.isHidden = !store.showsUseExistingLocal
    }

    // MARK: Actions

    @objc private func importFolderClicked() { onImportFolder?() }
    @objc private func openSnapshotClicked() { onOpenSnapshot?() }
    @objc private func useExistingLocalClicked() { onUseExistingLocal?() }
    @objc private func fetchArtworkToggled(_ sender: NSButton) {
        let enabled = sender.state == .on
        store.fetchArtworkEnabled = enabled
        onToggleFetchArtwork?(enabled)
    }
    @objc private func recentClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < store.recentSources.count else { return }
        onOpenRecent?(store.recentSources[sender.tag])
    }

    /// Shared drop validation so tests can exercise it without a drag session.
    @discardableResult
    func acceptDroppedURLs(_ urls: [URL]) -> Bool {
        guard let url = urls.first else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            setState(.error("That item could not be found. Choose an Apple Music export folder, .zip archive, or dashboard .json snapshot."))
            return false
        }
        if isDirectory.boolValue {
            onDropExportFolder?(url)
            return true
        }
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            if let onDropZipArchive {
                onDropZipArchive(url)
            } else {
                onDropExportFolder?(url)
            }
            return true
        }
        if ext == "json" {
            onDropSnapshot?(url)
            return true
        }
        setState(.error("That file isn't an Apple Music export folder, .zip archive, or dashboard .json snapshot. Drop a folder, a .zip archive, or a .json file to continue."))
        return false
    }

    private func droppedFileURLs(from sender: any NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let url = droppedFileURLs(from: sender).first else { return [] }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let ext = url.pathExtension.lowercased()
        let acceptable = exists && (isDirectory.boolValue || ext == "zip" || ext == "json")
        dropZone.isHighlighted = acceptable
        return acceptable ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropZone.isHighlighted = false }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropZone.isHighlighted = false
        return acceptDroppedURLs(droppedFileURLs(from: sender))
    }
}

@MainActor final class WelcomeDropZoneView: NSView {
    var isHighlighted = false { didSet { applyAppearance() } }
    private let dashedBorder = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.cornerCurve = .continuous
        dashedBorder.fillColor = NSColor.clear.cgColor
        dashedBorder.lineDashPattern = [7, 5]
        layer?.addSublayer(dashedBorder)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dashedBorder.frame = bounds
        let inset = bounds.insetBy(dx: 1, dy: 1)
        dashedBorder.path = CGPath(roundedRect: inset, cornerWidth: 17, cornerHeight: 17, transform: nil)
        CATransaction.commit()
    }

    func applyAppearance() {
        wantsLayer = true
        dashedBorder.strokeColor = (isHighlighted ? Theme.raspberry : NSColor(hex: 0xFFFFFF, alpha: 0.20)).cgColor
        dashedBorder.lineWidth = isHighlighted ? 2.0 : 1.25
        layer?.backgroundColor = (isHighlighted ? Theme.raspberryTint.withAlphaComponent(0.35) : NSColor.clear).cgColor
        layer?.shadowColor = isHighlighted ? Theme.raspberry.cgColor : NSColor.clear.cgColor
        layer?.shadowRadius = isHighlighted ? 18 : 0
        layer?.shadowOpacity = isHighlighted ? 0.35 : 0
        layer?.shadowOffset = .zero
    }
}

// MARK: - SwiftUI content

@MainActor private struct WelcomeAppKitView<V: NSView>: NSViewRepresentable {
    let view: V
    func makeNSView(context: Context) -> V { view }
    func updateNSView(_ nsView: V, context: Context) {}
}

@MainActor private struct WelcomeWrappingLabel: NSViewRepresentable {
    let label: NSTextField
    func makeNSView(context: Context) -> NSTextField { label }
    func updateNSView(_ nsView: NSTextField, context: Context) { nsView.needsLayout = true }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        nsView.preferredMaxLayoutWidth = width
        let attrHeight = ceil(nsView.attributedStringValue.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height)
        let cellHeight = nsView.cell.map {
            ceil($0.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height)
        } ?? 0
        return CGSize(width: width, height: max(attrHeight, cellHeight))
    }
}

@MainActor private extension View {
    func welcomeFont(_ size: CGFloat, _ weight: Font.Weight = .regular, color: NSColor) -> some View {
        font(.system(size: size, weight: weight)).foregroundStyle(Color(nsColor: color))
    }
}

@MainActor private struct WelcomeRootView: View {
    @ObservedObject var store: WelcomeStore
    weak var owner: WelcomeView?

    private var isWorking: Bool {
        if case .working = store.state { return true }
        return false
    }

    var body: some View {
        if let owner {
            VStack(spacing: 0) {
                Spacer(minLength: 20)

                VStack(alignment: .center, spacing: 14) {
                    VStack(spacing: 6) {
                        WelcomeAppKitView(view: owner.titleLabel)
                            .frame(maxWidth: 640)
                        Text("Choose your Apple Music data export.")
                            .welcomeFont(14, color: Theme.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 12) {
                        WelcomeAppKitView(view: owner.heroWaveform)
                            .frame(width: 148, height: 92)
                            .accessibilityHidden(true)

                        Button("Choose file…") { owner.onImportFolder?() }
                            .amGlassButtonStyle(.prominent, controlSize: .large)
                            .disabled(isWorking)
                            .accessibilityIdentifier("welcome.importFolder")

                        Text("or drag it here")
                            .welcomeFont(12.5, color: Theme.textSecondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .frame(maxWidth: 440, minHeight: 196)
                    .background(WelcomeAppKitView(view: owner.dropZone).frame(maxWidth: .infinity, maxHeight: .infinity))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Drop zone. Drop your Apple Music export folder, .zip archive, or saved dashboard snapshot here.")
                    .accessibilityHint("Or use the Choose file button.")

                    HStack(alignment: .center, spacing: 14) {
                        Button("Open Dashboard Snapshot…") { owner.onOpenSnapshot?() }
                            .amGlassButtonStyle(.neutral)
                            .disabled(isWorking)
                            .accessibilityIdentifier("welcome.openSnapshot")
                        if store.showsUseExistingLocal {
                            Rectangle()
                                .fill(Color(nsColor: Theme.border))
                                .frame(width: 1, height: 11)
                            Button("Use existing analysis/local") { owner.onUseExistingLocal?() }
                                .amGlassButtonStyle(.neutral)
                                .disabled(isWorking)
                                .accessibilityIdentifier("welcome.useExistingLocal")
                        }
                    }

                    if case .working(let message) = store.state, !message.isEmpty {
                        Text(message)
                            .welcomeFont(12.5, .medium, color: Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if case .error(let message) = store.state, !message.isEmpty {
                        WelcomeWrappingLabel(label: owner.errorLabel)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: 540, alignment: .leading)
                            .background(WelcomeAppKitView(view: owner.errorBox).frame(maxWidth: .infinity, maxHeight: .infinity))
                    }

                    if !store.recentSources.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Recent").welcomeFont(11, .semibold, color: Theme.textTertiary)
                            ForEach(Array(store.recentSources.prefix(2).enumerated()), id: \.offset) { _, source in
                                Button { owner.onOpenRecent?(source) } label: {
                                    HStack(spacing: 8) {
                                        Text(source.name)
                                            .welcomeFont(12, .medium, color: Theme.textSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        Text(source.kind == .exportFolder ? "Export" : "Snapshot")
                                            .welcomeFont(11, color: Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(nsColor: NSColor(hex: 0xFFFFFF, alpha: 0.035)))
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help(source.path)
                                .accessibilityLabel("Open recent \(source.displayName)")
                            }
                        }
                        .frame(maxWidth: 440, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(ArtworkPrivacyCopy.toggleTitle, isOn: Binding(
                            get: { store.fetchArtworkEnabled },
                            set: { enabled in
                                store.fetchArtworkEnabled = enabled
                                owner.onToggleFetchArtwork?(enabled)
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        .accessibilityIdentifier("welcome.fetchArtwork")
                        .accessibilityHint(ArtworkPrivacyCopy.disclosure)
                        WelcomeWrappingLabel(label: owner.fetchArtworkDisclosure)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: 440, alignment: .leading)
                }
                .padding(.horizontal, 36)

                Spacer(minLength: 14)

                WelcomeAppKitView(view: owner.stepperView)
                    .frame(height: ImportStepperView.preferredHeight)
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 40)
                    .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .background(Color(nsColor: Theme.canvas))
        }
    }
}
