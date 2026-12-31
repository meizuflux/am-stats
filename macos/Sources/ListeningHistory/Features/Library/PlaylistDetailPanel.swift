import AppKit
import SwiftUI

@MainActor
@Observable
final class PlaylistDetailModel {
    enum Phase: Equatable { case loading, loaded(PlaylistDetailData), failed }
    var title = ""
    var periodLabel = ""
    var phase: Phase = .loading
    @ObservationIgnored var covers: CoverLibrary?
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored var onOpenSong: ((PlaylistDetailSong) -> Void)?
}

/// Right-hand panel for one playlist, in the same flat style as the song panel.
@MainActor
final class PlaylistDetailPanel: NSView {
    private let model = PlaylistDetailModel()
    private let hosting: NSHostingView<PlaylistDetailRootView>
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private(set) var currentRequest: PlaylistDetailRequest?
    var onClose: (() -> Void)? { didSet { model.onClose = onClose } }
    var onOpenSong: ((PlaylistDetailSong) -> Void)? { didSet { model.onOpenSong = onOpenSong } }
    var phaseForTesting: PlaylistDetailModel.Phase { model.phase }

    init() {
        hosting = NSHostingView(rootView: PlaylistDetailRootView(model: model))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Playlist detail")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ request: PlaylistDetailRequest, databaseURL: URL?, covers: CoverLibrary?) {
        loadTask?.cancel()
        generation &+= 1
        let token = generation
        currentRequest = request
        model.covers = covers
        model.title = request.title
        model.periodLabel = request.periodLabel
        model.phase = .loading
        isHidden = false
        guard let databaseURL else {
            model.phase = .failed
            return
        }
        loadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                try? PlaylistDetailLoader.load(at: databaseURL, request: request)
            }.value
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.loadTask = nil
            if let result {
                self.model.title = result.title
                self.model.phase = .loaded(result)
            } else {
                self.model.phase = .failed
            }
        }
    }

    func hide() {
        loadTask?.cancel()
        loadTask = nil
        generation &+= 1
        currentRequest = nil
        isHidden = true
    }

    func waitForLoadForTesting() async { await loadTask?.value }
}

private struct PlaylistDetailRootView: View {
    var model: PlaylistDetailModel

    private func subtitle(_ data: PlaylistDetailData) -> String {
        var parts = ["Playlist"]
        if let count = data.trackCount { parts.append("\(count) \(count == 1 ? "song" : "songs")") }
        if let iso = data.createdISO, let civil = CivilDate.parseISO(iso) {
            parts.append("added \(civil.monthDayYear)")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    Spacer(minLength: 0)
                    Button { model.onClose?() } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                    .accessibilityLabel("Close")
                }
                Text("Showing \(model.periodLabel)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                HStack(alignment: .center, spacing: 14) {
                    HomeArtworkView(spec: .playlist(title: model.title), covers: model.covers)
                        .frame(width: 88, height: 88)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.title)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                            .lineLimit(3)
                        if case .loaded(let data) = model.phase {
                            Text(subtitle(data))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color(nsColor: Theme.textSecondary))
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                switch model.phase {
                case .loading:
                    Text("Loading playlist…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                case .failed:
                    Text("Playlist activity is unavailable for this selection.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(nsColor: Theme.textTertiary))
                case .loaded(let data):
                    loaded(data)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func loaded(_ data: PlaylistDetailData) -> some View {
        if data.listenedMs == 0 {
            Text("No plays from this playlist in \(model.periodLabel).")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
        } else {
            HStack(alignment: .top, spacing: 24) {
                stat("LISTENING TIME", FormatSupport.formatDuration(milliseconds: data.listenedMs))
                stat("SONGS HEARD", FormatSupport.groupedInteger(data.songsHeard))
                stat("ACTIVE DAYS", FormatSupport.groupedInteger(data.activeDays))
            }
            Text("Top songs")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
                .padding(.top, 4)
            let maxMs = Double(max(1, data.topSongs.first?.milliseconds ?? 1))
            VStack(spacing: 4) {
                ForEach(data.topSongs) { song in
                    Button { model.onOpenSong?(song) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(song.rank)")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color(nsColor: Theme.textTertiary))
                                .frame(width: 22, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(song.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                                            .lineLimit(1)
                                        if let artist = song.artist, !artist.isEmpty {
                                            Text(artist)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(Color(nsColor: Theme.textTertiary))
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Text(FormatSupport.formatDuration(milliseconds: song.milliseconds))
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(Color(nsColor: Theme.textSecondary))
                                }
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color(nsColor: Theme.surfaceSubtle))
                                        Capsule().fill(Color(nsColor: Theme.raspberry))
                                            .frame(width: max(3, proxy.size.width * Double(song.milliseconds) / maxMs))
                                    }
                                }
                                .frame(height: 4)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(song.rank), \(song.title), \(FormatSupport.formatDuration(milliseconds: song.milliseconds))")
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold))
                .kerning(0.75)
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
                .lineLimit(1)
        }
    }
}
