import AppKit
import Combine
import SwiftUI

// MARK: - Filter

enum ArtworkCacheFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case local
    case remote
    case playlists

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .local: return "Music.app"
        case .remote: return "Apple CDN"
        case .playlists: return "Playlists"
        }
    }

    var bucket: ArtworkCacheBucket? {
        switch self {
        case .all: return nil
        case .local: return .local
        case .remote: return .remote
        case .playlists: return .playlists
        }
    }
}

// MARK: - Model

@MainActor
final class ArtworkCacheInspectorModel: ObservableObject {
    @Published private(set) var stats: ArtworkCacheStats?
    @Published private(set) var entries: [ArtworkCachePreviewItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var prefetchMessage: String?
    @Published var filter: ArtworkCacheFilter = .all
    @Published var isInspectorPresented = false
    let inspector: ArtworkCacheInspector

    init(inspector: ArtworkCacheInspector = .shared) {
        self.inspector = inspector
    }

    var filteredEntries: [ArtworkCachePreviewItem] {
        guard let bucket = filter.bucket else { return entries }
        return entries.filter { $0.bucket == bucket }
    }

    var cacheDirectoryURL: URL { inspector.cacheDirectoryURL }

    func refresh(limit: Int = 200) async {
        isLoading = true
        defer { isLoading = false }
        let loadedStats = await inspector.stats()
        let loadedEntries = await inspector.cachedEntries(limit: limit)
        guard !Task.isCancelled else { return }
        stats = loadedStats
        entries = loadedEntries
        errorMessage = nil
    }

    func clearRemoteCache() async {
        do {
            try await inspector.clearRemoteCache()
        } catch {
            errorMessage = "Could not clear remote artwork cache."
            return
        }
        await refresh()
    }

    func clearAllCache() async {
        do {
            try await inspector.clearAllCache()
        } catch {
            errorMessage = "Could not clear artwork cache."
            return
        }
        await refresh()
    }

    func revealInFinder(_ item: ArtworkCachePreviewItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }

    func revealCacheDirectoryInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([cacheDirectoryURL])
    }

    @discardableResult
    func prefetchTopCovers(beside sourcePath: String?) async -> ArtworkPrefetchSummary {
        let summary = await ArtworkPrefetchCoordinator.shared.prefetchTopCovers(
            beside: sourcePath,
            includeTier2: true
        )
        if summary.requestedCatalogCount == 0 && summary.warmedCatalogIDs.isEmpty && summary.warmedPlaylistTitles.isEmpty {
            if !ArtworkFetchPolicy.isLiveFetchingAllowed() {
                prefetchMessage = "Artwork lookup is off. Turn on Fetch missing artwork from Apple in General to prefetch covers."
            } else {
                prefetchMessage = "No missing top covers to prefetch."
            }
        } else {
            prefetchMessage = "Warmed \(summary.warmedCatalogIDs.count) of \(summary.requestedCatalogCount) top covers."
        }
        return summary
    }
}

// MARK: - Sheet

@MainActor
struct ArtworkCacheInspectorSheet: View {
    @ObservedObject var model: ArtworkCacheInspectorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
                .overlay(Color.white.opacity(0.08))
            filterBar
            content
        }
        .padding(20)
        .frame(minWidth: 760, idealWidth: 860, minHeight: 560, idealHeight: 640)
        .background(Color(nsColor: Theme.canvas))
        .preferredColorScheme(.dark)
        .task {
            if model.stats == nil {
                await model.refresh()
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Text("Artwork Cache")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(nsColor: Theme.textPrimary))
                Text(usageSummary)
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
                Spacer(minLength: 12)
                Button {
                    model.revealCacheDirectoryInFinder()
                } label: {
                    Label("Reveal Cache Folder", systemImage: "folder")
                }
                .buttonStyle(SettingsGlassButtonStyle(variant: .neutral, compact: true))
                .accessibilityLabel("Reveal cache folder")

                Button {
                    model.isInspectorPresented = false
                } label: {
                    Label("Close", systemImage: "xmark")
                }
                .buttonStyle(SettingsGlassButtonStyle(variant: .neutral, compact: true))
                .accessibilityLabel("Close artwork cache")
            }

            Text(model.cacheDirectoryURL.path)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color(nsColor: Theme.textSecondary))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(model.cacheDirectoryURL.path)

            if let errorMessage = model.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var usageSummary: String {
        guard let stats = model.stats else { return "Calculating…" }
        let bytes = ByteCountFormatter.string(fromByteCount: stats.totalBytes, countStyle: .file)
        let count = "\(stats.totalCount) \(stats.totalCount == 1 ? "cover" : "covers")"
        return "\(bytes) · \(count)"
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(ArtworkCacheFilter.allCases) { filter in
                let isSelected = model.filter == filter
                Button {
                    model.filter = filter
                } label: {
                    Text(filter.title)
                }
                .buttonStyle(SettingsGlassButtonStyle(variant: isSelected ? .prominent : .neutral, compact: true))
                .accessibilityLabel(filter.title)
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
            }
            Spacer(minLength: 8)
            if model.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading artwork cache")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.filteredEntries.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                    .accessibilityHidden(true)
                Text(emptyStateMessage)
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 40)
        } else {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(model.filteredEntries) { item in
                        ArtworkCacheCard(item: item) {
                            model.revealInFinder(item)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var emptyStateMessage: String {
        model.filter == .all ? "No cached artwork yet." : "No cached covers match this filter."
    }
}

// MARK: - Card

@MainActor
private struct ArtworkCacheCard: View {
    let item: ArtworkCachePreviewItem
    let onReveal: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkCacheThumbnail(fileURL: item.fileURL)

            HStack(alignment: .center, spacing: 6) {
                SettingsStatusBadge(
                    text: item.bucket.title,
                    tint: bucketTint,
                    background: bucketBackground
                )
                Spacer(minLength: 4)
                Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(nsColor: Theme.textSecondary))
            }

            Text(item.pixelDescription)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color(nsColor: Theme.textSecondary))

            Text(item.fileName)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(nsColor: Theme.textTertiary))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.fileName)

            Button {
                onReveal()
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .buttonStyle(SettingsGlassButtonStyle(variant: .neutral, compact: true))
            .help("Reveal \(item.fileName) in Finder")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: Theme.surfaceSubtle).opacity(0.75))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        }
    }

    private var bucketTint: Color {
        switch item.bucket {
        case .local:
            return Color(nsColor: Theme.successText)
        case .remote:
            return Color(nsColor: Theme.raspberryDeep)
        case .playlists:
            return Color(nsColor: Theme.textSecondary)
        }
    }

    private var bucketBackground: Color {
        switch item.bucket {
        case .local:
            return Color(nsColor: Theme.successFill)
        case .remote:
            return Color(nsColor: Theme.raspberryTint)
        case .playlists:
            return Color.white.opacity(0.08)
        }
    }
}

@MainActor
private struct ArtworkCacheThumbnail: View {
    let fileURL: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: Theme.surface))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 132)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
        .task(id: fileURL) {
            let url = fileURL
            let loaded: NSImage? = await Task.detached(priority: .utility) { () -> NSImage? in
                NSImage(contentsOf: url)
            }.value
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}
