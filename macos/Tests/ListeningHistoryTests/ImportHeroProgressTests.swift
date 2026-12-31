import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class ImportHeroProgressTests: XCTestCase {
    func testProgressEventDrivesHeroWithOverallFraction() {
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 960, height: 720))
        view.apply(event: ImportProgressEvent.progress(tsMs: 1, phase: .read, stage: "reconcile", fraction: 0.9, overallFraction: 0.3))
        XCTAssertEqual(view.heroView.targetProgress, 0.3, accuracy: 0.001)
    }
}
