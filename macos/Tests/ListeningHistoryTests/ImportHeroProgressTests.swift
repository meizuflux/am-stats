import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class ImportHeroProgressTests: XCTestCase {
    private let size = CGSize(width: 820, height: 268)

    func testMetalGridFillsWithProgressAndFailureStaysDistinct() throws {
        guard MetalChartEngine.shared?.importPipeline != nil else { throw XCTSkip("Metal is unavailable") }
        try assertProgressIsVisible { view in
            NSBitmapImageRep(cgImage: try XCTUnwrap(view.renderOffscreenCGImage(size: self.size)))
        }
    }

    func testFallbackGridFillsWithProgressAndFailureStaysDistinct() throws {
        try assertProgressIsVisible { view in
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }
    }

    func testProgressEventDrivesHeroWithOverallFraction() {
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 960, height: 720))
        view.apply(event: ImportProgressEvent.progress(tsMs: 1, phase: .read, stage: "reconcile", fraction: 0.9, overallFraction: 0.3))
        XCTAssertEqual(view.heroView.targetProgress, 0.3, accuracy: 0.001)
    }

    private func assertProgressIsVisible(_ render: (ImportFlowView) throws -> NSBitmapImageRep) throws {
        func litTiles(_ progress: Float, failed: Bool = false) throws -> Int {
            let view = ImportFlowView(frame: NSRect(origin: .zero, size: size))
            view.setReduceMotionOverride(true)
            view.setPhase(.merge, progress: progress, running: false, failed: failed)
            let rep = try render(view)
            let scale = CGFloat(rep.pixelsWide) / size.width
            let pitch = min(size.width / 18.5, size.height / 7.8)
            return (0..<48).filter { tile in
                let x = size.width / 2 + pitch * (0.7 + CGFloat(tile % 8))
                let y = size.height / 2 + pitch * (CGFloat(tile / 8) - 2.5)
                guard let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)
                else { return false }
                return color.alphaComponent > 0.9 && color.redComponent - color.greenComponent > 0.2
            }.count
        }
        XCTAssertEqual(try litTiles(0), 0)
        XCTAssertEqual(try litTiles(0.25), 12)
        XCTAssertEqual(try litTiles(0.75), 36)
        XCTAssertEqual(try litTiles(1), 48)
        XCTAssertEqual(try litTiles(0.5, failed: true), 1, "Only the stopping tile stays bright")
    }
}
