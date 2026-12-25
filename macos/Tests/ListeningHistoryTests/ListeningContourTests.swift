import XCTest
import Metal
@testable import ListeningHistory

final class ListeningContourTests: XCTestCase {
    func testLateNightPeakUsesHoursAcrossMonthsDown() {
        let plot = CGRect(x: 38, y: 10, width: 480, height: 120)
        XCTAssertEqual(topographyCellCenter(month: 1, hour: 23, in: plot), CGPoint(x: 508, y: 25))
    }

    @MainActor
    func testMetalPeakAndMidnightWrap() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        var grid = Array(repeating: Array(repeating: Int64(0), count: 24), count: 12)
        grid[1][23] = 100
        let result: CGImage? = await withCheckedContinuation { continuation in
            ListeningContours.render(grid) { continuation.resume(returning: $0) }
        }
        let image = try XCTUnwrap(result)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        func red(_ x: Int, _ y: Int) -> UInt8 {
            bytes[y * image.bytesPerRow + 4 * x]
        }
        let row = image.height / 8
        XCTAssertGreaterThan(red(image.width * 47 / 48, row), 215)
        XCTAssertLessThan(red(image.width * 47 / 48, image.height - row), 50)
        XCTAssertGreaterThan(red(0, row), red(image.width / 2, row))
    }
}
