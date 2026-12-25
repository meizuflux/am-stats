import AppKit

/// Preserve first appearance (best match) for artists and rank within each credit.
struct DiscoveryConnections {
    let groups: [[DiscoveryResolvedNeighbor]]

    init(_ matches: [DiscoveryResolvedNeighbor]) {
        var indices: [String: Int] = [:]
        var result: [[DiscoveryResolvedNeighbor]] = []
        for match in matches {
            let artist = DiscoveryPresentation.artistText(match.track.artist)
            if let index = indices[artist] {
                result[index].append(match)
            } else {
                indices[artist] = result.count
                result.append([match])
            }
        }
        groups = result
    }
}

@MainActor
private final class ConnectionCanvas: InsightMetalCanvasView {
    var links: [(start: CGFloat, end: CGFloat, score: Double)] = []

    override func makeScene(time: TimeInterval) -> InsightMetalScene {
        let start = Theme.simdColor(Theme.raspberrySoft)
        let end = Theme.simdColor(Theme.raspberryDeep)
        let ribbons = links.map { link in
            let weight = Float((link.score + 1) / 2)
            let radius = 0.75 + 3 * weight
            return RibbonInstance(
                p0: SIMD4(0, Float(link.start), radius, radius),
                p1: SIMD4(Float(bounds.width), Float(link.end), 0, 0),
                colorA: start, colorB: end, params: SIMD4(0.35 + weight * 0.55, 0, 0, 0))
        }
        return InsightMetalScene(ribbons: ribbons)
    }
}

@MainActor
final class DiscoveryConnectionView: FlippedView {
    private let canvas = ConnectionCanvas(frame: .zero)
    private var artists: [NSView] = []
    private var songs: [NSButton] = []
    private let rowHeight: CGFloat = 36
    var onSelect: ((String) -> Void)?
    var onOpenArtist: ((MusicRoute) -> Void)?
    var available: Bool { canvas.supportsMetal }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: rowHeight * CGFloat(songs.count))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        canvas.translatesAutoresizingMaskIntoConstraints = true
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ matches: [DiscoveryResolvedNeighbor]) {
        artists.forEach { $0.removeFromSuperview() }
        songs.forEach { $0.removeFromSuperview() }
        artists = []
        songs = []
        canvas.links = []
        for group in DiscoveryConnections(matches).groups {
            guard let first = group.first else { continue }
            let name = DiscoveryPresentation.artistText(first.track.artist)
            let artistView: NSView
            if MusicRoute.artistLink(first.track.artist) != nil, onOpenArtist != nil {
                let artistButton = NSButton(title: name, target: self, action: #selector(openArtist(_:)))
                artistButton.identifier = .init(name)
                artistButton.isBordered = false
                artistButton.alignment = .left
                artistButton.font = .systemFont(ofSize: 13, weight: .semibold)
                artistButton.contentTintColor = InsightPalette.graphite
                if let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold)) {
                    chevron.isTemplate = true
                    artistButton.image = chevron
                    artistButton.imagePosition = .imageTrailing
                    artistButton.imageHugsTitle = true
                }
                artistButton.lineBreakMode = .byTruncatingTail
                artistButton.focusRingType = .exterior
                artistButton.toolTip = "Open artist page for \(name)"
                artistButton.setAccessibilityLabel("Open artist page for \(name)")
                artistView = artistButton
            } else {
                let label = NSTextField(labelWithString: name)
                label.font = .systemFont(ofSize: 13, weight: .semibold)
                label.lineBreakMode = .byTruncatingTail
                label.toolTip = name
                artistView = label
            }
            let start = (CGFloat(songs.count) + CGFloat(group.count) / 2) * rowHeight
            artistView.frame.origin.y = start - 9
            addSubview(artistView)
            artists.append(artistView)
            for match in group {
                let end = (CGFloat(songs.count) + 0.5) * rowHeight
                canvas.links.append((start, end, match.score))
                let button = NSButton(title: "\(match.track.title) · \(match.explanation)", target: self, action: #selector(pivot(_:)))
                button.identifier = .init(match.track.id)
                button.isBordered = false
                button.alignment = .left
                button.lineBreakMode = .byTruncatingTail
                button.contentTintColor = Theme.raspberryDeep
                button.toolTip = "Explore \(match.track.title) · \(name)\n\(match.explanation)\n\(match.scoreHelp)"
                button.setAccessibilityLabel("Explore \(match.track.title) by \(name), \(match.explanation)")
                addSubview(button)
                songs.append(button)
            }
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        canvas.requestRedraw()
    }

    @objc private func pivot(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { onSelect?(id) }
    }

    @objc private func openArtist(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue, let route = MusicRoute.artistLink(name) else { return }
        onOpenArtist?(route)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        canvas.frame = CGRect(x: width * 0.28, y: 0, width: width * 0.22, height: intrinsicContentSize.height)
        for label in artists { label.frame.size = NSSize(width: max(0, canvas.frame.minX - 10), height: 18) }
        for (i, song) in songs.enumerated() {
            song.frame = CGRect(x: canvas.frame.maxX + 10, y: CGFloat(i) * rowHeight,
                                width: max(0, width - canvas.frame.maxX - 10), height: rowHeight)
        }
        canvas.refreshVisibility()
    }
}
