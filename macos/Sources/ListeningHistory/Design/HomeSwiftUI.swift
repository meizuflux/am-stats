import SwiftUI
import AppKit

/// Shared SwiftUI bridge for AppKit-only views that still own rich rendering
/// (for example `AlbumArtView`, which manages async cover loading).
struct AppKitViewBridge<V: NSView>: NSViewRepresentable {
    let view: V
    func makeNSView(context: Context) -> V { view }
    func updateNSView(_ nsView: V, context: Context) {}
}

enum HomeArtworkSpec: Equatable {
    case song(id: String, title: String, artist: String?, circular: Bool)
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
        case .song(_, _, _, let circular), .artist(_, let circular):
            style = circular ? .circular : .rounded(radius: 6)
        case .playlist:
            style = .rounded(radius: 6)
        }
        return AlbumArtView(cornerStyle: style)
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
