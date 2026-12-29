import AppKit
import SwiftUI

final class HomeLinkButton: NSButton {
    override func resetCursorRects() {
        if isEnabled && !isHidden {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled { window?.invalidateCursorRects(for: self) }
        }
    }

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden { window?.invalidateCursorRects(for: self) }
        }
    }
}

@MainActor
private final class HomeRankingColumnModel: ObservableObject {
    let loadingView: ObsidianLoadingWellView
    @Published var isLoading = false
    @Published var title: String
    @Published var subtitle: String?
    @Published var rows: [HomeRankItem] = []
    @Published var covers: CoverLibrary?
    @Published var emptyMessage: String?
    @Published var emptyActionTitle: String?
    @Published var showsSeeAll = false
    @Published var isInteractive = false
    @Published var hoverResetToken = 0

    let artworkStyle: AlbumArtView.CornerStyle
    var onSelect: ((MusicRoute) -> Void)?
    var onSeeAll: (() -> Void)?
    var onEmptyAction: (() -> Void)?

    init(title: String, artworkStyle: AlbumArtView.CornerStyle) {
        loadingView = ObsidianLoadingWellView(
            pattern: .rankingRows(count: 5, artworkCircular: artworkStyle == .circular),
            accessibilityLabel: "Loading \(title.lowercased())"
        )
        loadingView.isHidden = true
        self.title = title
        self.artworkStyle = artworkStyle
    }
}

final class HomeRankingColumn: NSView {
    var onSelect: ((MusicRoute) -> Void)? {
        didSet {
            model.onSelect = onSelect
            model.isInteractive = onSelect != nil
        }
    }
    var onSeeAll: (() -> Void)? {
        didSet {
            model.onSeeAll = onSeeAll
            model.showsSeeAll = onSeeAll != nil && (totalItemCount > currentLimit || hasMoreItems)
        }
    }
    var environmentOverride: InteractionEnvironment?

    private var totalItemCount = 0
    private var currentLimit = 5
    private var hasMoreItems = false
    private var visibleItems: [HomeRankItem] = []
    private let model: HomeRankingColumnModel
    private let hostingView: NSHostingView<HomeRankingColumnRootView>

    init(title: String, artworkStyle: AlbumArtView.CornerStyle = .rounded(radius: 6)) {
        let model = HomeRankingColumnModel(title: title, artworkStyle: artworkStyle)
        self.model = model
        self.hostingView = NSHostingView(rootView: HomeRankingColumnRootView(model: model))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = [.intrinsicContentSize]
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: hostingView.fittingSize.height)
    }

    func clearHover() {
        model.hoverResetToken &+= 1
    }

    func setSubtitle(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        model.subtitle = trimmed.isEmpty ? nil : trimmed
        invalidateIntrinsicContentSize()
    }

    var isLoadingForTesting: Bool { model.isLoading }
    var loadingViewForTesting: ObsidianLoadingWellView { model.loadingView }
    var emptyMessageForTesting: String? { model.emptyMessage }
    var titleForTesting: String { model.title }
    var subtitleForTesting: String? { model.subtitle }
    var showsSeeAllForTesting: Bool { model.showsSeeAll }
    var isInteractiveForTesting: Bool { model.isInteractive }

    func selectRow(at index: Int) {
        guard model.rows.indices.contains(index) else { return }
        model.onSelect?(model.rows[index].route)
    }

    var accessibilityLabelsForTesting: [String] {
        model.rows.map { item in
            [String(item.rank), item.title, item.subtitle, item.value]
                .compactMap { $0 }
                .joined(separator: ", ")
        }
    }

    func update(
        items: [HomeRankItem],
        limit: Int,
        covers: CoverLibrary?,
        emptyMessage: String? = nil,
        emptyActionTitle: String? = nil,
        onEmptyAction: (() -> Void)? = nil,
        loading: Bool = false,
        hasMore: Bool = false
    ) {
        totalItemCount = items.count
        currentLimit = limit
        hasMoreItems = hasMore
        model.showsSeeAll = onSeeAll != nil && (items.count > limit || hasMore)
        let visible = Array(items.prefix(max(0, limit)))
        let loadingMessage = emptyMessage?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Loading ") == true
        model.isLoading = visible.isEmpty && (loading || loadingMessage)
        model.loadingView.isHidden = !model.isLoading
        model.loadingView.setLoading(model.isLoading)
        defer { invalidateIntrinsicContentSize() }
        if let emptyMessage, visible.isEmpty, !model.isLoading {
            model.emptyMessage = emptyMessage
            model.emptyActionTitle = emptyActionTitle
            model.onEmptyAction = onEmptyAction
        } else {
            model.emptyMessage = nil
            model.emptyActionTitle = nil
            model.onEmptyAction = nil
        }
        guard visibleItems != visible || model.covers !== covers else { return }
        visibleItems = visible
        model.covers = covers
        model.rows = visible
    }
}

private struct HomeRankingColumnRootView: View {
    @ObservedObject var model: HomeRankingColumnModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: 24)
                .padding(.bottom, 8)
            if model.isLoading {
                AppKitViewBridge(view: model.loadingView)
                    .frame(height: model.loadingView.intrinsicContentSize.height)
            } else if !model.rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.offset) { pair in
                        HomeRankingRowView(
                            item: pair.element,
                            artworkStyle: model.artworkStyle,
                            covers: model.covers,
                            isInteractive: model.isInteractive,
                            resetToken: model.hoverResetToken,
                            onPress: { model.onSelect?(pair.element.route) }
                        )
                    }
                }
            } else if let emptyMessage = model.emptyMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text(emptyMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let title = model.emptyActionTitle, let action = model.onEmptyAction {
                        Button(title, action: action)
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(model.title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
                .lineLimit(1)
            if let subtitle = model.subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.showsSeeAll {
                Button("See all") { model.onSeeAll?() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                    .accessibilityLabel("See all \(model.title)")
            }
        }
    }
}

private struct HomeRankingRowView: View {
    let item: HomeRankItem
    let artworkStyle: AlbumArtView.CornerStyle
    let covers: CoverLibrary?
    let isInteractive: Bool
    let resetToken: Int
    let onPress: () -> Void

    @State private var isHovered = false
    @State private var hoverPeakFraction: CGFloat = 0.5
    @State private var rowWidth: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hoverBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Group {
            if reduceTransparency {
                shape.fill(Color(nsColor: Theme.sidebarHover))
            } else {
                let peak = reduceMotion ? 0.5 : hoverPeakFraction
                shape.fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0), location: 0),
                            .init(color: Color.white.opacity(InteractionMetrics.sidebarHoverPeakOpacity), location: peak),
                            .init(color: Color.white.opacity(0), location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            }
        }
        .opacity(isHovered ? 1 : 0)
        .animation(
            reduceMotion ? nil : .easeOut(duration: isHovered ? InteractionMetrics.sidebarHoverIn : InteractionMetrics.sidebarHoverOut),
            value: isHovered
        )
    }

    private var shareAlpha: CGFloat {
        let base: CGFloat = item.rank == 1 ? 0.68 : 0.30
        return isHovered ? min(1.0, base + 0.16) : base
    }

    private var artworkSpec: HomeArtworkSpec {
        let circular = artworkStyle == .circular
        if case let .artist(_, name) = item.route {
            return .artist(name: name, circular: circular)
        }
        if let song = item.song {
            return .song(id: song.id, title: song.title, artist: song.displayArtist ?? song.artist, circular: circular)
        }
        switch item.route {
        case .song(_, _, let id, let title, let artist):
            return .song(id: id, title: title ?? item.title, artist: artist ?? item.subtitle, circular: circular)
        case .artist(_, let name):
            return .artist(name: name, circular: circular)
        case .album(_, let title, let artist, _):
            return .album(title: title, artist: artist, circular: circular)
        }
    }

    private var accessibilityText: String {
        [String(item.rank), item.title, item.subtitle, item.value]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    @ViewBuilder private var rowContent: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 0) {
                Text(String(item.rank))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                    .frame(width: 18, alignment: .trailing)
                    .padding(.leading, 2)
                HomeArtworkView(spec: artworkSpec, covers: covers)
                    .frame(width: HomeLayout.rankingArtworkSize, height: HomeLayout.rankingArtworkSize)
                    .scaleEffect(isHovered ? 1.012 : 1)
                    .padding(.leading, 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: Theme.textSecondary))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.leading, 10)
                Spacer(minLength: 10)
                Text(item.value)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .lineLimit(1)
                    .padding(.trailing, 4)
            }
            .frame(height: HomeLayout.rankingRowHeight)
            .padding(.bottom, 1)

            if item.shareRatio > 0.01 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color(nsColor: Theme.surfaceSubtle).opacity(0.35))
                        Rectangle()
                            .fill(Color(nsColor: Theme.raspberry).opacity(shareAlpha))
                            .frame(width: max(4, proxy.size.width * item.shareRatio))
                    }
                }
                .frame(height: 2)
                .padding(.leading, 2 + 18 + 8 + HomeLayout.rankingArtworkSize + 10)
                .padding(.trailing, 4)
            }
        }
        .contentShape(Rectangle())
    }

    var body: some View {
        Group {
            if isInteractive {
                Button(action: onPress) { rowContent }
                    .buttonStyle(.plain)
            } else {
                rowContent
            }
        }
        .background(hoverBackground)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .onContinuousHover(coordinateSpace: .local) { phase in
            guard isInteractive else {
                isHovered = false
                return
            }
            switch phase {
            case .active(let location):
                if !reduceMotion, !reduceTransparency, rowWidth > 0 {
                    hoverPeakFraction = min(0.98, max(0.02, location.x / rowWidth))
                } else {
                    hoverPeakFraction = 0.5
                }
                isHovered = true
            case .ended:
                isHovered = false
            }
        }
        .onChange(of: resetToken) { _, _ in isHovered = false }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isInteractive ? .isButton : [])
    }
}
