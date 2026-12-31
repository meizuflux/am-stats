import SwiftUI
import AppKit

/// Shared SwiftUI bridge for AppKit-only views that still own rich rendering
/// (for example `AlbumArtView`, which manages async cover loading).
struct AppKitViewBridge<V: NSView>: NSViewRepresentable {
    let view: V
    func makeNSView(context: Context) -> V { view }
    func updateNSView(_ nsView: V, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: V, context: Context) -> CGSize? {
        let fallback = nsView.intrinsicContentSize
        let fitting = nsView.fittingSize
        let width = (proposal.width.flatMap { $0.isFinite ? $0 : nil })
            ?? (fallback.width >= 0 ? fallback.width : fitting.width)
        let height = (proposal.height.flatMap { $0.isFinite ? $0 : nil })
            ?? (fallback.height >= 0 ? fallback.height : fitting.height)
        return CGSize(width: max(0, width), height: max(0, height))
    }
}

enum HomeArtworkSpec: Equatable {
    case song(id: String?, title: String, artist: String?, circular: Bool)
    case album(title: String, artist: String?, circular: Bool)
    case artist(name: String, circular: Bool)
    case playlist(title: String)
}

/// SwiftUI wrapper for `AlbumArtView` that reconfigures only when the spec or
/// cover library changes, avoiding redundant artwork requests on every update.
struct HomeArtworkView: NSViewRepresentable {
    let spec: HomeArtworkSpec
    let covers: CoverLibrary?

    final class Coordinator {
        var lastSpec: HomeArtworkSpec?
        var lastCovers: ObjectIdentifier?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AlbumArtView {
        let style: AlbumArtView.CornerStyle
        switch spec {
        case .song(_, _, _, let circular), .album(_, _, let circular), .artist(_, let circular):
            style = circular ? .circular : .rounded(radius: Radius.r6)
        case .playlist:
            style = .rounded(radius: Radius.r6)
        }
        return AlbumArtView(cornerStyle: style)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AlbumArtView, context: Context) -> CGSize? {
        let fallback = nsView.intrinsicContentSize
        let fitting = nsView.fittingSize
        let width = (proposal.width.flatMap { $0.isFinite ? $0 : nil })
            ?? (fallback.width >= 0 ? fallback.width : fitting.width)
        let height = (proposal.height.flatMap { $0.isFinite ? $0 : nil })
            ?? (fallback.height >= 0 ? fallback.height : fitting.height)
        return CGSize(width: max(0, width), height: max(0, height))
    }

    func updateNSView(_ nsView: AlbumArtView, context: Context) {
        let coversID = covers.map { ObjectIdentifier($0) }
        guard context.coordinator.lastSpec != spec || context.coordinator.lastCovers != coversID else { return }
        context.coordinator.lastSpec = spec
        context.coordinator.lastCovers = coversID
        switch spec {
        case .song(let id, let title, let artist, let circular):
            nsView.display(using: covers, id: id, title: title, artist: artist)
            nsView.accessibilityText = circular
                ? "Portrait artwork for \(title)"
                : "Cover artwork for \(title)"
        case .album(let title, let artist, let circular):
            nsView.display(using: covers, id: nil, title: nil, artist: artist, album: title)
            nsView.accessibilityText = circular
                ? "Portrait artwork for album \(title)"
                : "Cover artwork for album \(title)"
        case .artist(let name, let circular):
            nsView.display(using: covers, artist: name)
            nsView.accessibilityText = circular
                ? "Portrait for \(name)"
                : "Artwork for \(name)"
        case .playlist(let title):
            nsView.displayPlaylist(using: covers, playlistTitle: title)
            nsView.accessibilityText = "Cover for playlist \(title)"
        }
    }
}
