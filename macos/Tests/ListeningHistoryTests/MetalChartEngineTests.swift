import Metal
import XCTest
@testable import ListeningHistory

final class MetalChartEngineTests: XCTestCase {
    @MainActor
    func testSharedEngineExposesPipelines() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let engine = try XCTUnwrap(MetalChartEngine.shared)
        XCTAssertFalse(engine.device.name.isEmpty)
        XCTAssertFalse(engine.librarySourceKind.isEmpty)
        XCTAssertEqual(engine.importPipeline?.label, "ImportFlow")
        XCTAssertEqual(engine.calendarDayPipeline?.label, "CalendarDayPipeline")
        XCTAssertEqual(engine.calendarGapPipeline?.label, "CalendarGapPipeline")
        XCTAssertEqual(engine.calendarStreakPipeline?.label, "CalendarStreakPipeline")
    }
}
