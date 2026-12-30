import AppKit
import SwiftUI


enum HomeLayout {
    static let metricsHeight: CGFloat = 78
    static let metricsCompactThreshold: CGFloat = 720
    static let secondaryMetricAlpha: CGFloat = 0.86

    static let chartsHeight: CGFloat = 215
    static let chartsStackThreshold: CGFloat = 700
    static let chartsGutter: CGFloat = 24

    static let rankingRowHeight: CGFloat = 50
    static let rankingArtworkSize: CGFloat = 40
    static let rankingColumnGutter: CGFloat = 48
    static let rankingsStackThreshold: CGFloat = 600
}


enum HomeListeningCoverageState: Equatable, Sendable {
    case idle
    case loading
    case loaded(ListeningActivityCoverageBreakdown)
    case failed(String)
}

@MainActor
private final class HomeMetricsModel: ObservableObject {
    @Published var data: HomeMetricsData?
    @Published var isCompact = false
    @Published var suspendHover = false
    @Published var hoverResetToken = 0
    @Published var canOpenPlays = false
    @Published var canOpenArtists = false
    @Published var canOpenSongs = false
    @Published var coverageScope: HomeListeningCoverageScope?
    @Published var canLoadCoverageBreakdown = false
    @Published var showsCoveragePopover = false
    @Published var coverageState: HomeListeningCoverageState = .idle

    var onOpenPlays: (() -> Void)?
    var onOpenArtists: (() -> Void)?
    var onOpenSongs: (() -> Void)?
    var onLoadCoverageBreakdown: ((HomeListeningCoverageScope) async -> Result<ListeningActivityCoverageBreakdown, ListeningDatabaseError>)?
    private var coverageTask: Task<Void, Never>?
    private var coverageGeneration = 0

    var canOpenCoverageBreakdown: Bool {
        canLoadCoverageBreakdown && coverageScope != nil
    }

    func updateCoverageScope(_ next: HomeListeningCoverageScope?) {
        if coverageScope != next {
            cancelCoverageLoad()
            showsCoveragePopover = false
            coverageState = .idle
            coverageScope = next
        }
    }

    func toggleCoveragePopover() {
        if showsCoveragePopover {
            dismissCoveragePopover()
        } else {
            showCoveragePopover()
        }
    }

    func showCoveragePopover() {
        guard canOpenCoverageBreakdown, let scope = coverageScope, let loader = onLoadCoverageBreakdown else { return }
        showsCoveragePopover = true
        if case .loaded(let existing) = coverageState, existing.query == scope.query {
            return
        }
        cancelCoverageLoad()
        coverageGeneration &+= 1
        let generation = coverageGeneration
        coverageState = .loading
        coverageTask = Task { [weak self] in
            let result = await loader(scope)
            guard !Task.isCancelled,
                  let self,
                  self.coverageGeneration == generation,
                  self.coverageScope == scope else { return }
            switch result {
            case .success(let breakdown):
                self.coverageState = .loaded(breakdown)
            case .failure(let error):
                self.coverageState = .failed(error.errorDescription ?? "Coverage breakdown could not be read.")
            }
            self.coverageTask = nil
        }
    }

    func dismissCoveragePopover() {
        cancelCoverageLoad()
        showsCoveragePopover = false
    }

    func cancelCoverageLoad() {
        coverageGeneration &+= 1
        coverageTask?.cancel()
        coverageTask = nil
    }
}

private struct HomeMetricsRowView: View {
    @ObservedObject var model: HomeMetricsModel

    var body: some View {
        Group {
            if let data = model.data {
                if model.isCompact {
                    compact(data)
                } else {
                    wide(data)
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func wide(_ data: HomeMetricsData) -> some View {
        GeometryReader { proxy in
            let dividerGap: CGFloat = 18
            let dividerCount: CGFloat = 3
            let reserved = dividerCount * (1 + dividerGap * 2)
            let unit = max(0, (proxy.size.width - reserved) / 4.32)
            HStack(spacing: dividerGap) {
                listeningTile(data).frame(width: unit * 1.32)
                divider
                playsTile(data).frame(width: unit)
                divider
                artistsTile(data).frame(width: unit)
                divider
                songsTile(data).frame(width: unit)
            }
            .frame(height: HomeLayout.metricsHeight)
        }
        .frame(height: HomeLayout.metricsHeight)
    }

    private func compact(_ data: HomeMetricsData) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                listeningTile(data)
                playsTile(data)
            }
            HStack(spacing: 16) {
                artistsTile(data)
                songsTile(data)
            }
        }
        .frame(height: 156)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(nsColor: Theme.hairline))
            .frame(width: 1, height: 42)
    }

    private func listeningTile(_ data: HomeMetricsData) -> some View {
        let canInspect = model.canOpenCoverageBreakdown
        let help = canInspect
            ? "\(data.listeningHelp) Press to inspect matched vs unmatched listening breakdown."
            : data.listeningHelp
        return HomeMetricTile(
            title: "Listening time",
            value: data.listeningTime,
            footnote: data.listeningFootnote,
            delta: data.listeningDelta,
            interactive: canInspect,
            help: help,
            isDimmed: false,
            style: .primary,
            trailingSymbol: "info.circle",
            alwaysShowTrailingSymbol: canInspect,
            accessibilityID: "home.metrics.listeningTime",
            resetToken: model.hoverResetToken,
            suspendHover: model.suspendHover,
            onPress: { [weak model] in model?.toggleCoveragePopover() }
        )
        .popover(
            isPresented: Binding(
                get: { model.showsCoveragePopover },
                set: { presented in
                    if presented {
                        model.showCoveragePopover()
                    } else {
                        model.dismissCoveragePopover()
                    }
                }
            ),
            arrowEdge: .bottom
        ) { [model] in
            HomeListeningCoveragePopoverView(
                scope: model.coverageScope,
                state: model.coverageState,
                onClose: { model.dismissCoveragePopover() }
            )
        }
    }

    private func playsTile(_ data: HomeMetricsData) -> some View {
        HomeMetricTile(
            title: "Total plays",
            value: data.totalPlays,
            footnote: data.playsFootnote,
            delta: data.playsDelta,
            interactive: model.canOpenPlays && data.playsAvailable,
            help: data.playsHelp,
            isDimmed: !data.playsAvailable,
            style: .secondary,
            resetToken: model.hoverResetToken,
            suspendHover: model.suspendHover,
            onPress: { [weak model] in model?.onOpenPlays?() }
        )
    }

    private func artistsTile(_ data: HomeMetricsData) -> some View {
        HomeMetricTile(
            title: "Unique artists",
            value: data.uniqueArtists,
            footnote: data.artistsFootnote,
            delta: data.artistsDelta,
            interactive: model.canOpenArtists,
            help: data.artistsHelp,
            isDimmed: false,
            style: .secondary,
            resetToken: model.hoverResetToken,
            suspendHover: model.suspendHover,
            onPress: { [weak model] in model?.onOpenArtists?() }
        )
    }

    private func songsTile(_ data: HomeMetricsData) -> some View {
        HomeMetricTile(
            title: "Unique songs",
            value: data.uniqueSongs,
            footnote: data.songsFootnote,
            delta: data.songsDelta,
            interactive: model.canOpenSongs && data.songsAvailable,
            help: data.songsHelp,
            isDimmed: !data.songsAvailable,
            style: .secondary,
            resetToken: model.hoverResetToken,
            suspendHover: model.suspendHover,
            onPress: { [weak model] in model?.onOpenSongs?() }
        )
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id, !id.isEmpty {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

private struct HomeMetricTile: View {
    struct Style {
        let valueSize: CGFloat
        let valueWeight: Font.Weight
        let valueAlpha: CGFloat
        let deltaSize: CGFloat

        static let primary = Style(valueSize: 36, valueWeight: .bold, valueAlpha: 1.0, deltaSize: 11.5)
        static let secondary = Style(valueSize: 30, valueWeight: .semibold, valueAlpha: HomeLayout.secondaryMetricAlpha, deltaSize: 11)
    }

    let title: String
    let value: String
    let footnote: String
    let delta: HomeMetricDelta?
    let interactive: Bool
    let help: String
    let isDimmed: Bool
    let style: Style
    var trailingSymbol: String = "chevron.right"
    var alwaysShowTrailingSymbol: Bool = false
    var accessibilityID: String? = nil
    let resetToken: Int
    let suspendHover: Bool
    let onPress: () -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    private var active: Bool { interactive && (isHovered || isFocused) }

    var body: some View {
        Group {
            if interactive {
                Button(action: onPress) { content }
                    .buttonStyle(.plain)
                    .focusable(true)
                    .focused($isFocused)
            } else {
                content
            }
        }
        .onHover { inside in
            isHovered = interactive && !suspendHover && inside
        }
        .onChange(of: resetToken) { _, _ in isHovered = false }
        .onChange(of: suspendHover) { _, suspended in
            if suspended { isHovered = false }
        }
        .background {
            if active {
                GlassSurfaceBackground(
                    cornerRadius: 13,
                    tint: nil,
                    interactive: false,
                    fallbackFill: Color(nsColor: Theme.surfaceRaised),
                    fallbackBorder: Color(nsColor: Theme.borderSubtle),
                    fallbackBorderWidth: 0.75
                )
                .padding(.horizontal, -15)
                .padding(.vertical, -9)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(help)
        .accessibilityAddTraits(interactive ? .isButton : [])
        .modifier(OptionalAccessibilityIdentifier(id: accessibilityID))
        .help(help)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .center, spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(0.7)
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: trailingSymbol)
                    .font(.system(size: trailingSymbol == "info.circle" ? 11 : 10, weight: .semibold))
                    .foregroundStyle(Color(nsColor: active ? Theme.textSecondary : Theme.textTertiary))
                    .opacity(active ? 1 : (alwaysShowTrailingSymbol ? 0.72 : 0))
                    .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("0")
                    .font(.system(size: HomeMetricTile.Style.primary.valueSize, weight: HomeMetricTile.Style.primary.valueWeight))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: 0)
                    .hidden()
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(value)
                        .font(.system(size: style.valueSize, weight: style.valueWeight).monospacedDigit())
                        .foregroundStyle(
                            isDimmed
                                ? Color(nsColor: Theme.textTertiary)
                                : Color(nsColor: Theme.textPrimary).opacity(style.valueAlpha)
                        )
                        .lineLimit(1)
                    if let delta, !delta.text.isEmpty {
                        Text(compactDelta(delta.text))
                            .font(.system(size: style.deltaSize, weight: .semibold).monospacedDigit())
                            .foregroundStyle(deltaColor(delta.direction))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            Text(footnote)
                .font(.system(size: 11.5))
                .foregroundStyle(isDimmed ? Color(nsColor: Theme.textTertiary) : Color(nsColor: Theme.textSecondary))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var accessibilityText: String {
        let parts = [title, value, delta?.text, footnote].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.joined(separator: ", ")
    }

    private func compactDelta(_ text: String) -> String {
        text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? text
    }

    private func deltaColor(_ direction: HomeMetricDelta.Direction) -> Color {
        switch direction {
        case .up: return Color(nsColor: Theme.successText)
        case .down: return Color(nsColor: Theme.raspberrySoft)
        case .flat: return Color(nsColor: Theme.textTertiary)
        }
    }
}

@MainActor
final class HomeMetricsRow: NSView {
    var onOpenPlays: (() -> Void)? {
        didSet { model.onOpenPlays = onOpenPlays; model.canOpenPlays = onOpenPlays != nil }
    }
    var onOpenArtists: (() -> Void)? {
        didSet { model.onOpenArtists = onOpenArtists; model.canOpenArtists = onOpenArtists != nil }
    }
    var onOpenSongs: (() -> Void)? {
        didSet { model.onOpenSongs = onOpenSongs; model.canOpenSongs = onOpenSongs != nil }
    }
    var onClearArtistFilter: (() -> Void)?
    var onLoadCoverageBreakdown: ((HomeListeningCoverageScope) async -> Result<ListeningActivityCoverageBreakdown, ListeningDatabaseError>)? {
        didSet {
            model.onLoadCoverageBreakdown = onLoadCoverageBreakdown
            model.canLoadCoverageBreakdown = onLoadCoverageBreakdown != nil
        }
    }

    private let model = HomeMetricsModel()
    private let hostingView: NSHostingView<HomeMetricsRowView>
    private var heightConstraint: NSLayoutConstraint?

    static let compactThreshold: CGFloat = HomeLayout.metricsCompactThreshold
    static let standardHeight: CGFloat = HomeLayout.metricsHeight

    var suspendHover: Bool {
        get { model.suspendHover }
        set { model.suspendHover = newValue }
    }

    var accessibilityLabelsForTesting: [String] {
        guard let data = model.data else { return [] }
        return [
            ["Listening time", data.listeningTime, data.listeningDelta?.text, data.listeningFootnote],
            ["Total plays", data.totalPlays, data.playsDelta?.text, data.playsFootnote],
            ["Unique artists", data.uniqueArtists, data.artistsDelta?.text, data.artistsFootnote],
            ["Unique songs", data.uniqueSongs, data.songsDelta?.text, data.songsFootnote],
        ].map { $0.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }
    }

    func clearHover() {
        model.hoverResetToken &+= 1
    }

    override init(frame frameRect: NSRect) {
        hostingView = NSHostingView(rootView: HomeMetricsRowView(model: model))
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = []
        addSubview(hostingView)
        let height = heightAnchor.constraint(equalToConstant: Self.standardHeight)
        heightConstraint = height
        NSLayoutConstraint.activate([
            height,
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let compact = bounds.width < Self.compactThreshold
        if compact != model.isCompact {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.bounds.width > 0 else { return }
                let latestCompact = self.bounds.width < Self.compactThreshold
                guard self.model.isCompact != latestCompact else { return }
                self.model.isCompact = latestCompact
                self.heightConstraint?.constant = latestCompact ? 156 : Self.standardHeight
                self.superview?.needsLayout = true
            }
        }
    }

    var isCoveragePopoverPresentedForTesting: Bool {
        model.showsCoveragePopover
    }

    var coverageStateForTesting: HomeListeningCoverageState {
        model.coverageState
    }

    var coverageScopeForTesting: HomeListeningCoverageScope? {
        model.coverageScope
    }

    func showCoverageBreakdown() {
        model.showCoveragePopover()
    }

    func dismissCoverageBreakdown() {
        model.dismissCoveragePopover()
    }

    func update(data: HomeMetricsData, coverageScope: HomeListeningCoverageScope? = nil) {
        model.updateCoverageScope(coverageScope)
        model.data = data
    }
}

private struct HomeListeningCoveragePopoverView: View {
    let scope: HomeListeningCoverageScope?
    let state: HomeListeningCoverageState
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening Time Breakdown")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    if let scope {
                        Text(scope.displayLabel)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: Theme.textSecondary))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close coverage breakdown")
                .accessibilityIdentifier("home.coverage.close")
            }

            switch state {
            case .idle, .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Calculating listening breakdown…")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: Theme.textSecondary))
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            case .failed(let message):
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            case .loaded(let breakdown):
                breakdownContent(breakdown)
            }
        }
        .padding(14)
        .frame(width: 390, alignment: .leading)
        .background(Color(nsColor: Theme.surface))
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("home.coverage.popover")
    }

    @ViewBuilder
    private func breakdownContent(_ breakdown: ListeningActivityCoverageBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if breakdown.activityCoverage == .partial {
                Text("Partial listening history coverage in this period.")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: Theme.raspberrySoft))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(breakdown.explanationText)
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: Theme.textSecondary))
                .fixedSize(horizontal: false, vertical: true)

            Rectangle()
                .fill(Color(nsColor: Theme.hairline))
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 10) {
                bucketRow(
                    title: "Matched songs",
                    subtitle: "Songs linked to a confirmed release or recording",
                    bucket: breakdown.linked,
                    share: breakdown.share(of: breakdown.linked),
                    shareLabel: breakdown.formattedShare(breakdown.linked),
                    barColor: Color(nsColor: Theme.raspberrySoft),
                    detailNote: nil
                )
                if (breakdown.unconfirmedRelease.milliseconds ?? 0) > 0 {
                    bucketRow(
                        title: "Songs with unconfirmed release",
                        subtitle: "Named songs reported in listening history without a matched release",
                        bucket: breakdown.unconfirmedRelease,
                        share: breakdown.share(of: breakdown.unconfirmedRelease),
                        shareLabel: breakdown.formattedShare(breakdown.unconfirmedRelease),
                        barColor: Color(nsColor: Theme.textSecondary),
                        detailNote: nil
                    )
                }
                if (breakdown.inferredLocal.milliseconds ?? 0) > 0 {
                    bucketRow(
                        title: "Inferred local music",
                        subtitle: "Matched by exact unique media length, with no invented play counts",
                        bucket: breakdown.inferredLocal,
                        share: breakdown.share(of: breakdown.inferredLocal),
                        shareLabel: breakdown.formattedShare(breakdown.inferredLocal),
                        barColor: Color(nsColor: Theme.textSecondary),
                        detailNote: nil
                    )
                }
                bucketRow(
                    title: "Non-catalog aggregate",
                    subtitle: "Untitled summary listening not tied to individual songs",
                    bucket: breakdown.unlinkedNonCatalog,
                    share: breakdown.share(of: breakdown.unlinkedNonCatalog),
                    shareLabel: breakdown.formattedShare(breakdown.unlinkedNonCatalog),
                    barColor: Color(nsColor: Theme.textTertiary),
                    detailNote: nil
                )
                bucketRow(
                    title: "Streams and radio",
                    subtitle: "Continuous playback without an individual song match",
                    bucket: breakdown.unlinkedStream,
                    share: breakdown.share(of: breakdown.unlinkedStream),
                    shareLabel: breakdown.formattedShare(breakdown.unlinkedStream),
                    barColor: Color(nsColor: Theme.textTertiary),
                    detailNote: nil
                )
                bucketRow(
                    title: "Other unlinked",
                    subtitle: "Metadata pings, untitled rows, and unlinked entries",
                    bucket: breakdown.unlinkedOther,
                    share: breakdown.share(of: breakdown.unlinkedOther),
                    shareLabel: breakdown.formattedShare(breakdown.unlinkedOther),
                    barColor: Color(nsColor: Theme.textTertiary),
                    detailNote: breakdown.namedMissingMetadataNote
                )
            }

            Rectangle()
                .fill(Color(nsColor: Theme.hairline))
                .frame(height: 1)

            HStack(alignment: .firstTextBaseline) {
                Text("Total listening time")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary))
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(ListeningActivityCoverageBreakdown.formattedDuration(breakdown.totalMilliseconds))
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    Text("\(ListeningActivityCoverageBreakdown.formattedMilliseconds(breakdown.totalMilliseconds)) · \(ListeningActivityCoverageBreakdown.formattedEventCount(breakdown.totalEventCount))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                }
            }
            .accessibilityElement(children: .combine)

            Text("Entry counts are listening history rows, not play counts. Unavailable data is shown as — rather than 0.")
                .font(.system(size: 10.5))
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bucketRow(
        title: String,
        subtitle: String,
        bucket: ListeningActivityCoverageBreakdown.Bucket,
        share: Double?,
        shareLabel: String,
        barColor: Color,
        detailNote: String?
    ) -> some View {
        let durationText = ListeningActivityCoverageBreakdown.formattedDuration(bucket.milliseconds)
        let msText = ListeningActivityCoverageBreakdown.formattedMilliseconds(bucket.milliseconds)
        let eventsText = ListeningActivityCoverageBreakdown.formattedEventCount(bucket.eventCount)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(durationText)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        Text(shareLabel)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(Color(nsColor: Theme.textSecondary))
                            .frame(minWidth: 28, alignment: .trailing)
                    }
                    Text("\(msText) · \(eventsText)")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                }
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(nsColor: Theme.surfaceSubtle))
                        .frame(height: 3.5)
                    if let share, share > 0 {
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(2, proxy.size.width * min(max(share, 0), 1)), height: 3.5)
                    }
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)

            if let detailNote {
                Text(detailNote)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private final class OverviewDatePopUpButton: NSPopUpButton {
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
final class HomeHeaderView: NSView {
    var onClearArtistFilter: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let spanLabel = NSTextField(labelWithString: "")
    private let filterChip = FilterChipButton()
    private let datePill = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 9,
        tintColor: Theme.controlGlassTint,
        interactive: true,
        fallbackColor: Theme.surfaceSubtle,
        fallbackBorderColor: Theme.border,
        fallbackBorderWidth: 0.75,
        groupingSpacing: nil
    ))
    let dateButton: NSPopUpButton = OverviewDatePopUpButton(frame: .zero, pullsDown: true)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = FontSupport.system(size: 22, weight: .bold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)

        spanLabel.font = FontSupport.system(size: 12.5, weight: .regular)
        spanLabel.textColor = Theme.textTertiary
        spanLabel.lineBreakMode = .byTruncatingTail
        spanLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        filterChip.target = self
        filterChip.action = #selector(clearArtistPressed)
        filterChip.isHidden = true
        filterChip.translatesAutoresizingMaskIntoConstraints = false

        datePill.translatesAutoresizingMaskIntoConstraints = false
        datePill.setContentHuggingPriority(.required, for: .horizontal)
        dateButton.controlSize = .regular
        dateButton.isBordered = false
        dateButton.font = FontSupport.system(size: 12.5, weight: .medium)
        dateButton.contentTintColor = Theme.textPrimary
        dateButton.imagePosition = .imageLeading
        dateButton.setAccessibilityLabel("Listening period")
        dateButton.toolTip = "Choose a year, rolling range, or custom days"
        dateButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        dateButton.translatesAutoresizingMaskIntoConstraints = false
        dateButton.addItem(withTitle: "All Time")
        if let symbol = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) {
            symbol.isTemplate = true
            dateButton.item(at: 0)?.image = symbol
        }
        let dateContent = NSView()
        dateContent.translatesAutoresizingMaskIntoConstraints = false
        dateContent.addSubview(dateButton)
        datePill.setContentView(dateContent)

        let left = NSStackView(views: [titleLabel, spanLabel])
        left.orientation = .horizontal
        left.alignment = .firstBaseline
        left.spacing = 10
        left.translatesAutoresizingMaskIntoConstraints = false

        let right = NSStackView(views: [filterChip, datePill])
        right.orientation = .horizontal
        right.alignment = .centerY
        right.spacing = 10
        right.detachesHiddenViews = true
        right.translatesAutoresizingMaskIntoConstraints = false

        addSubview(left)
        addSubview(right)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            left.leadingAnchor.constraint(equalTo: leadingAnchor),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: trailingAnchor),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),

            datePill.heightAnchor.constraint(equalToConstant: 28),
            dateButton.leadingAnchor.constraint(equalTo: dateContent.leadingAnchor, constant: 8),
            dateButton.trailingAnchor.constraint(equalTo: dateContent.trailingAnchor, constant: -5),
            dateButton.centerYAnchor.constraint(equalTo: dateContent.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func clearArtistPressed() {
        onClearArtistFilter?()
    }

    func update(title: String, span: String, activeArtist: String?) {
        titleLabel.stringValue = title
        spanLabel.stringValue = span
        spanLabel.isHidden = span.isEmpty
        if let activeArtist, !activeArtist.isEmpty {
            filterChip.setArtist(activeArtist)
            filterChip.isHidden = false
        } else {
            filterChip.isHidden = true
        }
    }

    func updateDate(title: String, activeTag: Int) {
        dateButton.item(at: 0)?.title = title
        dateButton.setAccessibilityValue(title)
        for item in dateButton.itemArray.dropFirst() where !item.isSeparatorItem {
            item.state = item.tag == activeTag ? .on : .off
        }
        needsLayout = true
    }

    func refreshAppearance() {
        titleLabel.textColor = Theme.textPrimary
        spanLabel.textColor = Theme.textTertiary
        dateButton.contentTintColor = Theme.textPrimary
        datePill.refreshSurface()
    }
}
