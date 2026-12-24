import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class UIQualityCleanupTests: XCTestCase {
    func testReplayPanelsShareClampedRevealProgress() {
        let panel = ReplayRecapPanel(tiles: [])
        XCTAssertEqual(panel.revealProgress, 1)
        panel.setRevealProgress(0.4)
        XCTAssertEqual(panel.revealProgress, 0.4, accuracy: 0.0001)
        panel.setRevealProgress(-1)
        XCTAssertEqual(panel.revealProgress, 0)
        panel.setRevealProgress(2)
        XCTAssertEqual(panel.revealProgress, 1)
    }
}
