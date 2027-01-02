import AppKit
import SwiftUI


enum ExportHelpCopy {
    static let buttonLabel = "How to get your export"
    static let summary = "Request your Apple Music Activity from Apple’s Privacy Portal."
    static let details = "Go to privacy.apple.com, sign in with your Apple Account, and request a copy of your data. Select Apple Music Activity. Apple emails you a download link when the export is ready. Select all the ZIPs from that download here, or choose the extracted export folder. The app will find the Apple Music files."
}


enum RecentSourceKind: String, Codable, Sendable {
    case exportFolder
    case snapshot
}

struct RecentSource: Codable, Equatable, Sendable {
    let path: String
    let additionalPaths: [String]
    let kind: RecentSourceKind
    let dataDir: String?
    let date: Date

    init(
        path: String,
        kind: RecentSourceKind,
        dataDir: String? = nil,
        additionalPaths: [String] = [],
        date: Date = Date()
    ) {
        self.path = path
        self.additionalPaths = additionalPaths
        self.kind = kind
        self.dataDir = dataDir
        self.date = date
    }

    var url: URL { URL(fileURLWithPath: path) }
    var urls: [URL] { [url] + additionalPaths.map { URL(fileURLWithPath: $0) } }
    var name: String { url.lastPathComponent }

    var displayName: String {
        switch kind {
        case .exportFolder:
            if !additionalPaths.isEmpty {
                let suffix = additionalPaths.count == 1 ? "+1 ZIP" : "+\(additionalPaths.count) ZIPs"
                return "\(name) (\(suffix))"
            }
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
        return decoded.filter { source in
            source.urls.allSatisfy { fm.fileExists(atPath: $0.path) }
        }
    }

    @discardableResult
    func add(
        path: String,
        kind: RecentSourceKind,
        dataDir: String? = nil,
        additionalPaths: [String] = [],
        date: Date = Date()
    ) -> [RecentSource] {
        let normalizedKey = Set([path] + additionalPaths)
        var sources = load().filter { existing in
            !(existing.kind == kind && Set([existing.path] + existing.additionalPaths) == normalizedKey)
        }
        sources.insert(
            RecentSource(path: path, kind: kind, dataDir: dataDir, additionalPaths: additionalPaths, date: date),
            at: 0
        )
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


@MainActor @Observable final class WelcomeStore {
    var state: WelcomeView.State = .idle
    var recentSources: [RecentSource] = []
    var showsUseExistingLocal = false
    var fetchArtworkEnabled = true
}

@MainActor final class WelcomeView: NSView {
    enum State: Equatable { case idle, error(String), working(String) }
    var onImportFolder: (() -> Void)?
    var onOpenSnapshot: (() -> Void)?
    var onUseExistingLocal: (() -> Void)?
    var onOpenRecent: ((RecentSource) -> Void)?
    var onDropExportFolder: ((URL) -> Void)?
    var onDropZipArchives: (([URL]) -> Void)?
    var onDropSnapshot: ((URL) -> Void)?
    var onToggleFetchArtwork: ((Bool) -> Void)?

    private let store = WelcomeStore()
    private var hostingView: NSHostingView<WelcomeRootView>!

    var state: State { store.state }
    var recentSources: [RecentSource] { store.recentSources }
    var showsUseExistingLocal: Bool { store.showsUseExistingLocal }

    let titleLabel = NSTextField(labelWithString: "Import your listening history")
    let dropZone = WelcomeDropZoneView()
    let errorBox = NSView()
    let errorLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        wantsLayer = true
        appearance = DarkAppearance.aqua
        layer?.backgroundColor = Theme.canvas.cgColor
        dropZone.target = self
        dropZone.action = #selector(chooseExport)

        titleLabel.font = Typography.system(32, .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.cell?.usesSingleLineMode = false
        titleLabel.cell?.wraps = true
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        errorLabel.font = Typography.system(12.5, .semibold)
        errorLabel.textColor = Theme.onboardingErrorText
        errorLabel.maximumNumberOfLines = 0
        errorLabel.isSelectable = true

        errorBox.wantsLayer = true
        errorBox.layer?.cornerRadius = Radius.r10
        errorBox.layer?.cornerCurve = .continuous
        errorBox.layer?.borderWidth = 0.75
        errorBox.layer?.backgroundColor = Theme.onboardingErrorBackground.cgColor
        errorBox.layer?.borderColor = Theme.onboardingErrorBorder.cgColor
        errorBox.isHidden = true
        errorBox.setAccessibilityIdentifier("welcome.errorBox")

        registerForDraggedTypes([.fileURL])

        hostingView = NSHostingView(rootView: WelcomeRootView(store: store, owner: self))
        hostingView.sizingOptions = []
        hostingView.pin(to: self)
        applyStateAppearance()
    }


    func setState(_ newState: State) {
        store.state = newState
        applyStateAppearance()
    }

    func setRecentSources(_ sources: [RecentSource]) {
        store.recentSources = sources
    }

    func setFetchArtworkEnabled(_ enabled: Bool) {
        store.fetchArtworkEnabled = enabled
    }
    func setUseExistingLocalAvailable(_ available: Bool) { store.showsUseExistingLocal = available; applyStateAppearance() }

    private func applyStateAppearance() {
        switch store.state {
        case .idle:
            errorLabel.stringValue = ""
            errorBox.isHidden = true
            dropZone.isEnabled = true
        case .error(let message):
            errorLabel.stringValue = message
            errorBox.isHidden = message.isEmpty
            dropZone.isEnabled = true
        case .working:
            dropZone.isEnabled = false
            errorBox.isHidden = true
        }
    }


    @objc private func chooseExport() {
        guard dropZone.isEnabled else { return }
        onImportFolder?()
    }

    private enum DropKind { case folder, archive, snapshot }

    private func dropKind(for url: URL) -> DropKind? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return .folder }
        switch url.pathExtension.lowercased() {
        case "zip": return .archive
        case "duckdb": return .snapshot
        default: return nil
        }
    }

    @discardableResult
    func acceptDroppedURLs(_ urls: [URL]) -> Bool {
        guard dropZone.isEnabled, let url = urls.first else { return false }
        if urls.count > 1 && !urls.allSatisfy({ dropKind(for: $0) == .archive }) {
            setState(.error("please only import one export"))
            return false
        }
        switch dropKind(for: url) {
        case .folder: onDropExportFolder?(url)
        case .archive: onDropZipArchives?(urls)
        case .snapshot: onDropSnapshot?(url)
        case nil:
            setState(.error("Choose an Apple Music export folder, ZIP archive, or .duckdb dashboard."))
            return false
        }
        return true
    }

    private func droppedFileURLs(from sender: any NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard dropZone.isEnabled, let url = droppedFileURLs(from: sender).first else { return [] }
        let acceptable = dropKind(for: url) != nil
        dropZone.isDropTarget = acceptable
        return acceptable ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropZone.isDropTarget = false }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropZone.isDropTarget = false
        return acceptDroppedURLs(droppedFileURLs(from: sender))
    }
}

@MainActor final class WelcomeDropZoneView: NSButton {
    var isDropTarget = false { didSet { applyAppearance() } }
    var isHovered = false { didSet { applyAppearance() } }
    override var isEnabled: Bool {
        didSet {
            window?.invalidateCursorRects(for: self)
            applyAppearance()
        }
    }
    private let dashedBorder = CAShapeLayer()
    let wave = ImportFlowView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        setAccessibilityIdentifier("welcome.importFolder")
        setAccessibilityLabel("Choose file or drag here")
        setAccessibilityHelp("Choose an Apple Music export folder or one or more ZIPs. You can also drop a dashboard snapshot.")
        wantsLayer = true
        layer?.cornerRadius = Radius.r18
        layer?.cornerCurve = .continuous
        dashedBorder.fillColor = NSColor.clear.cgColor
        dashedBorder.lineDashPattern = [7, 5]
        layer?.addSublayer(dashedBorder)

        wave.setPhase(.select, running: true)
        wave.setAccessibilityElement(false)
        let prompt = NSTextField(labelWithString: "Choose file or drag here")
        prompt.font = Typography.system(14, .medium)
        prompt.textColor = Theme.textPrimary
        prompt.setAccessibilityElement(false)
        let stack = NSStackView(views: [wave, prompt])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            wave.widthAnchor.constraint(equalToConstant: 296),
            wave.heightAnchor.constraint(equalToConstant: 92),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        return sendAction(action, to: target)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dashedBorder.frame = bounds
        let inset = bounds.insetBy(dx: 1, dy: 1)
        dashedBorder.path = CGPath(roundedRect: inset, cornerWidth: 17, cornerHeight: 17, transform: nil)
        CATransaction.commit()
    }

    private func applyAppearance() {
        let active = isEnabled && (isHovered || isDropTarget)
        dashedBorder.strokeColor = (active ? Theme.raspberry : NSColor.white.withAlphaComponent(0.24)).cgColor
        dashedBorder.lineWidth = isDropTarget ? 2 : 1.25
        layer?.backgroundColor = Theme.raspberry.withAlphaComponent(active ? (isDropTarget ? 0.14 : 0.06) : 0).cgColor
    }
}


@MainActor private struct WelcomeAppKitView<V: NSView>: NSViewRepresentable {
    let view: V
    func makeNSView(context: Context) -> V { view }
    func updateNSView(_ nsView: V, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: V, context: Context) -> CGSize? {
        let fallback = nsView.intrinsicContentSize
        let fallbackWidth = fallback.width != NSView.noIntrinsicMetric ? fallback.width : 0
        let fallbackHeight = fallback.height != NSView.noIntrinsicMetric ? fallback.height : 0
        let width = (proposal.width.flatMap { $0.isFinite ? $0 : nil }) ?? fallbackWidth
        let height = (proposal.height.flatMap { $0.isFinite ? $0 : nil }) ?? fallbackHeight
        return CGSize(width: width, height: height)
    }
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
    var store: WelcomeStore
    weak var owner: WelcomeView?

    @State private var showsArtworkHelp = false
    @State private var showsExportHelp = false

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
                        WelcomeWrappingLabel(label: owner.titleLabel)
                            .frame(maxWidth: 640)
                        HStack(spacing: 6) {
                            Text("Apple Music export folder or ZIPs")
                                .welcomeFont(14, color: Theme.textSecondary)
                            Button {
                                showsExportHelp.toggle()
                            } label: {
                                Image(systemName: "questionmark.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(ExportHelpCopy.buttonLabel)
                            .accessibilityIdentifier("welcome.exportHelp")
                            .help(ExportHelpCopy.summary)
                            .popover(isPresented: $showsExportHelp) {
                                Text(ExportHelpCopy.details)
                                    .font(.callout)
                                    .frame(width: 320, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(14)
                            }
                        }
                    }

                    WelcomeAppKitView(view: owner.dropZone)
                        .frame(maxWidth: 440)
                        .frame(height: 196)
                        .onHover { owner.dropZone.isHovered = $0 }

                    HStack(spacing: 16) {
                        Menu("Open") {
                            Button("Open Dashboard Snapshot…") { owner.onOpenSnapshot?() }
                                .accessibilityIdentifier("welcome.openSnapshot")
                            if store.showsUseExistingLocal {
                                Button("Open Local Dashboard") { owner.onUseExistingLocal?() }
                                    .accessibilityIdentifier("welcome.useExistingLocal")
                            }
                            if !store.recentSources.isEmpty {
                                Section("Recent") {
                                    ForEach(Array(store.recentSources.enumerated()), id: \.offset) { _, source in
                                        Button(source.displayName) { owner.onOpenRecent?(source) }
                                            .help(source.path)
                                    }
                                }
                            }
                        }
                        .fixedSize()
                        .disabled(isWorking)

                        HStack(spacing: 5) {
                            Toggle("Fetch artwork from Apple", isOn: Binding(
                                get: { store.fetchArtworkEnabled },
                                set: { enabled in
                                    store.fetchArtworkEnabled = enabled
                                    owner.onToggleFetchArtwork?(enabled)
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("welcome.fetchArtwork")
                            .accessibilityHint(ArtworkPrivacyCopy.shortDisclosure)

                            Button {
                                showsArtworkHelp.toggle()
                            } label: {
                                Image(systemName: "questionmark.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("About fetching artwork from Apple")
                            .help(ArtworkPrivacyCopy.shortDisclosure)
                            .popover(isPresented: $showsArtworkHelp) {
                                Text(ArtworkPrivacyCopy.disclosure)
                                    .font(.callout)
                                    .frame(width: 300, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(14)
                            }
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
                }
                .padding(.horizontal, 36)

                Spacer(minLength: 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .background(Color(nsColor: Theme.canvas))
        }
    }
}
