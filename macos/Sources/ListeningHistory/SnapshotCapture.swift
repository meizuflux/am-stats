import AppKit
import Metal

enum MetalCaptureHelper {
    static func cgImage(from texture: MTLTexture) -> CGImage? {
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(
            &bytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        // Swap BGRA -> RGBA and draw with standard premultipliedLast
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let b = bytes[i]
            bytes[i] = bytes[i + 2]
            bytes[i + 2] = b
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

@MainActor
enum SnapshotCapture {
    static let privateDirectoryAttributes: [FileAttributeKey: Any] = [
        .posixPermissions: 0o700
    ]
    static let privateFileAttributes: [FileAttributeKey: Any] = [
        .posixPermissions: 0o600
    ]

    static func preparePrivateDirectory(_ url: URL) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if exists && !isDirectory.boolValue {
            throw CocoaError(.fileWriteFileExists)
        }
        if !exists {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        // Only the explicit capture directory itself is restricted to owner-only.
        try fileManager.setAttributes(privateDirectoryAttributes, ofItemAtPath: url.path)
    }

    static func writePrivatePNG(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes(privateFileAttributes, ofItemAtPath: url.path)
    }

    static func capture(
        controller: DashboardWindowController,
        outputDir: String,
        prefix: String = ""
    ) throws {
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try preparePrivateDirectory(dirURL)
        guard let window = controller.window,
              let content = window.contentView else { return }

        let sizes = [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660)
        ]
        let namePrefix = prefix.isEmpty ? "" : "\(prefix)-"

        for size in sizes {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let file = dirURL.appendingPathComponent("\(namePrefix)overview-\(Int(size.width))x\(Int(size.height)).png")
            try renderView(content, controller: controller, scale: 2.0, to: file)
        }

        // Also capture collapsed-sidebar state at minimum window size.
        controller.toggleSidebar(animated: false)
        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        let collapsedFile = dirURL.appendingPathComponent("\(namePrefix)overview-collapsed-900x660.png")
        try renderView(content, controller: controller, scale: 2.0, to: collapsedFile)
        controller.toggleSidebar(animated: false)

        // Capture Listening eras view at both breakpoints.
        controller.navigation.select(.eras)
        for size in sizes {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let erasFile = dirURL.appendingPathComponent("\(namePrefix)eras-\(Int(size.width))x\(Int(size.height)).png")
            try renderView(content, controller: controller, scale: 2.0, to: erasFile)
        }

        // Capture Discovery state at 1140x854 (owned by separate worker; layout check only).
        controller.navigation.select(.discovery)
        window.setContentSize(NSSize(width: 1140, height: 854))
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        let discoveryFile = dirURL.appendingPathComponent("\(namePrefix)discovery-1140x854.png")
        try renderView(content, controller: controller, scale: 2.0, to: discoveryFile)

        // Capture Replay contained inside the sidebar pane at both breakpoints.
        controller.navigation.select(.replay)
        for size in sizes {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            (controller.replayView as? ReplayView)?.finishAnimations()
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let replayFile = dirURL.appendingPathComponent("\(namePrefix)replay-\(Int(size.width))x\(Int(size.height)).png")
            try renderView(content, controller: controller, scale: 2.0, to: replayFile)
        }

        // Capture Overview day drilldown with persistent bar selection.
        controller.navigation.select(.overview)
        controller.loadDayDetailArchiveSynchronouslyIfPresent()
        if let targetDay = controller.store.snapshot.chartBuckets.last(where: { $0.hasUnknownArtist })?.key
            ?? controller.store.snapshot.peakDay?.isoDay {
            controller.selectDay(targetDay)
            for size in sizes {
                window.setContentSize(size)
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                let dayFile = dirURL.appendingPathComponent("\(namePrefix)day-detail-\(Int(size.width))x\(Int(size.height)).png")
                try renderView(content, controller: controller, scale: 2.0, to: dayFile)
            }
            controller.clearSelectedDay()
        }
    }

    static func renderView(
        _ content: NSView,
        controller: DashboardWindowController,
        scale: CGFloat = 2.0,
        to url: URL
    ) throws {
        let size = content.bounds.size
        let pixelW = max(1, Int((size.width * scale).rounded()))
        let pixelH = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = size

        content.cacheDisplay(in: content.bounds, to: rep)

        guard let ctx = CGContext(
            data: rep.bitmapData,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: rep.bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        // Composite Metal charts accurately on top of their blank MTKView slots.
        func overlayMetalChart(_ view: NSView, image: CGImage?) {
            guard let image, !view.isHidden, view.window === content.window else { return }
            var cursor: NSView? = view
            while let node = cursor {
                if node.isHidden { return }
                if node === content { break }
                cursor = node.superview
            }
            let frameInContent = view.convert(view.bounds, to: content)
            guard frameInContent.width > 0, frameInContent.height > 0 else { return }
            let yBottom: CGFloat = content.isFlipped
                ? size.height - frameInContent.maxY
                : frameInContent.minY
            let target = CGRect(
                x: frameInContent.minX * scale,
                y: yBottom * scale,
                width: frameInContent.width * scale,
                height: frameInContent.height * scale
            )
            ctx.saveGState()
            ctx.draw(image, in: target)
            ctx.restoreGState()
        }

        overlayMetalChart(
            controller.barChartView.mtkView,
            image: controller.barChartView.renderCaptureImage(scale: scale)
        )
        overlayMetalChart(
            controller.donutChartView.mtkView,
            image: controller.donutChartView.renderCaptureImage(scale: scale)
        )

        // Redraw native AppKit label subviews over Metal charts (y/x ticks, donut center).
        func overlaySubviews(of container: NSView, excluding excluded: NSView) {
            guard !container.isHidden else { return }
            var cursor: NSView? = container
            while let node = cursor {
                if node.isHidden { return }
                if node === content { break }
                cursor = node.superview
            }
            for sub in container.subviews where sub !== excluded && !sub.isHidden {
                let rectInSub = sub.bounds
                guard rectInSub.width > 0, rectInSub.height > 0 else { continue }
                let sw = max(1, Int((rectInSub.width * scale).rounded()))
                let sh = max(1, Int((rectInSub.height * scale).rounded()))
                guard let subRep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: sw,
                    pixelsHigh: sh,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) else { continue }
                subRep.size = rectInSub.size
                sub.cacheDisplay(in: rectInSub, to: subRep)
                guard let cg = subRep.cgImage else { continue }
                let frameInContent = sub.convert(sub.bounds, to: content)
                let yBottom: CGFloat = content.isFlipped
                    ? size.height - frameInContent.maxY
                    : frameInContent.minY
                let target = CGRect(
                    x: frameInContent.minX * scale,
                    y: yBottom * scale,
                    width: frameInContent.width * scale,
                    height: frameInContent.height * scale
                )
                ctx.saveGState()
                ctx.draw(cg, in: target)
                ctx.restoreGState()
            }
        }

        overlaySubviews(of: controller.barChartView, excluding: controller.barChartView.mtkView)
        overlaySubviews(of: controller.donutChartView, excluding: controller.donutChartView.mtkView)

        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try writePrivatePNG(png, to: url)
    }
}
