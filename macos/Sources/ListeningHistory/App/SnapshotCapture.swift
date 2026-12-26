import AppKit
import Darwin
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

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func preparePrivateDirectory(_ url: URL) throws {
        let fileManager = FileManager.default
        let target = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: target.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw CocoaError(.fileWriteFileExists)
            }
            try fileManager.setAttributes(privateDirectoryAttributes, ofItemAtPath: target.path)
            return
        }

        // Collect every missing path component and create each one owner-only
        // from the moment it exists (including intermediate directories).
        var missing: [URL] = []
        var cursor = target
        while !fileManager.fileExists(atPath: cursor.path) {
            missing.append(cursor)
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        for directory in missing.reversed() {
            try createPrivateDirectory(directory)
        }
        try fileManager.setAttributes(privateDirectoryAttributes, ofItemAtPath: target.path)
    }

    private static func createPrivateDirectory(_ url: URL) throws {
        let path = url.path
        let created = path.withCString { mkdir($0, 0o700) }
        if created != 0 {
            let code = errno
            if code == EEXIST {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                   isDirectory.boolValue {
                    try FileManager.default.setAttributes(
                        privateDirectoryAttributes,
                        ofItemAtPath: path
                    )
                    return
                }
                throw CocoaError(.fileWriteFileExists)
            }
            throw posixError(code)
        }
        if path.withCString({ chmod($0, 0o700) }) != 0 {
            throw posixError(errno)
        }
    }

    static func writePrivatePNG(_ data: Data, to url: URL) throws {
        let target = url.standardizedFileURL
        let directory = target.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(
            ".\(target.lastPathComponent).\(UUID().uuidString).tmp"
        )
        let tempPath = tempURL.path
        let tempCString = tempPath.withCString { strdup($0) }
        guard let tempCString else { throw posixError(ENOMEM) }
        defer { free(tempCString) }
        let targetCString = strdup(target.path)
        guard let targetCString else { throw posixError(ENOMEM) }
        defer { free(targetCString) }

        let descriptor = open(tempCString, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw posixError(errno) }
        var closed = false
        func cleanup() {
            if !closed {
                _ = close(descriptor)
                closed = true
            }
            _ = unlink(tempCString)
        }
        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return
                }
                var offset = 0
                while offset < rawBuffer.count {
                    let written = write(descriptor, base.advanced(by: offset), rawBuffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw posixError(errno)
                    }
                    if written == 0 { throw posixError(EIO) }
                    offset += written
                }
            }
            if fchmod(descriptor, 0o600) != 0 { throw posixError(errno) }
            if close(descriptor) != 0 {
                closed = true
                throw posixError(errno)
            }
            closed = true
            if rename(tempCString, targetCString) != 0 {
                throw posixError(errno)
            }
        } catch {
            cleanup()
            throw error
        }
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
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660)
        ]
        let namePrefix = prefix.isEmpty ? "" : "\(prefix)-"
        let originalMinSize = window.minSize
        let originalContentMinSize = window.contentMinSize
        let originalCollapsed = controller.navigation.isSidebarCollapsed
        let originalSidebarCallback = controller.navigation.onSidebarCollapsedChanged
        controller.navigation.onSidebarCollapsedChanged = nil
        window.minSize = .zero
        window.contentMinSize = .zero
        defer {
            controller.navigation.setSidebarCollapsed(originalCollapsed, animated: false)
            controller.navigation.onSidebarCollapsedChanged = originalSidebarCallback
            window.minSize = originalMinSize
            window.contentMinSize = originalContentMinSize
        }

        controller.prepareForScreenshotCapture()

        func snap(_ name: String, at size: NSSize, section: HistorySection? = nil, collapsed: Bool? = nil) throws {
            if let section { controller.navigation.select(section) }
            controller.navigation.setSidebarCollapsed(collapsed ?? (size.width <= 708), animated: false)
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let file = dirURL.appendingPathComponent("\(namePrefix)\(name)-\(Int(size.width))x\(Int(size.height)).png")
            try autoreleasepool {
                try renderView(content, controller: controller, scale: 2.0, to: file)
            }
        }

        for size in sizes {
            try snap("overview", at: size, section: .overview)
        }

        // Collapsed sidebar at the minimum window size.
        try snap("overview-collapsed", at: NSSize(width: 900, height: 660), section: .overview, collapsed: true)

        let sections: [(HistorySection, String)] = [
            (.years, "years"),
            (.library, "library")
        ]
        for (section, name) in sections {
            for size in sizes {
                try snap(name, at: size, section: section)
            }
        }

        // Dedicated Songs destination.
        controller.navigation.select(.songs)
        for size in sizes {
            controller.navigation.setSidebarCollapsed(size.width <= 708, animated: false)
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let file = dirURL.appendingPathComponent("\(namePrefix)songs-\(Int(size.width))x\(Int(size.height)).png")
            try autoreleasepool {
                try renderView(content, controller: controller, scale: 2.0, to: file)
            }
        }

        // Overview day drilldown with persistent bar selection.
        controller.navigation.select(.overview)
        controller.loadDayDetailArchiveSynchronouslyIfPresent()
        if let targetDay = controller.store.snapshot.chartBuckets.last(where: { $0.hasUnknownArtist })?.key
            ?? controller.store.snapshot.peakDay?.isoDay {
            controller.selectDay(targetDay)
            for size in sizes {
                controller.navigation.setSidebarCollapsed(size.width <= 708, animated: false)
                window.setContentSize(size)
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                let dayFile = dirURL.appendingPathComponent("\(namePrefix)day-detail-\(Int(size.width))x\(Int(size.height)).png")
                try autoreleasepool {
                    try renderView(content, controller: controller, scale: 2.0, to: dayFile)
                }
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

        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try writePrivatePNG(png, to: url)
    }
}
