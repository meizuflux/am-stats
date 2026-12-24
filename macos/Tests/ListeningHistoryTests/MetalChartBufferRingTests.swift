import Metal
import XCTest
@testable import ListeningHistory

final class MetalChartBufferRingTests: XCTestCase {
    @MainActor
    func testInvalidInitializationAndRequestsFailSafely() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertNil(MetalChartBufferRing(device: device, maxInFlight: 0))
        let ring = try XCTUnwrap(MetalChartBufferRing(device: device))
        XCTAssertNil(ring.acquire(minimumLength: 0))
        XCTAssertNil(ring.buffer(at: -1))
        XCTAssertNil(ring.buffer(at: 0))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        XCTAssertFalse(ring.bindCompletion(to: commandBuffer, slot: 0))
    }

    @MainActor
    func testSlotStaysOwnedByGPUUntilCommandBufferSignalsCompletion() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let ring = try XCTUnwrap(MetalChartBufferRing(device: device, maxInFlight: 2))

        var pending: [MTLCommandBuffer] = []
        var acquired: [Int] = []
        for _ in 0..<2 {
            let slot = try XCTUnwrap(ring.acquire(minimumLength: 256))
            acquired.append(slot)
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertTrue(ring.bindCompletion(to: commandBuffer, slot: slot))
            XCTAssertFalse(ring.bindCompletion(to: commandBuffer, slot: slot), "slot already in flight")
            pending.append(commandBuffer)
        }
        XCTAssertEqual(Set(acquired).count, 2)
        XCTAssertEqual(ring.allocatedSlotCount, 2)
        XCTAssertNil(ring.acquire(minimumLength: 256), "all slots in flight must not block or overwrite")

        for commandBuffer in pending {
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(commandBuffer.status, .completed)
        }
        let reused = try XCTUnwrap(ring.acquire(minimumLength: 256))
        XCTAssertTrue(acquired.contains(reused))
        XCTAssertEqual(ring.allocatedSlotCount, 2)
    }

    @MainActor
    func testBufferGrowsWhenFreeAndReusesLargerSlot() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let ring = try XCTUnwrap(MetalChartBufferRing(device: device, maxInFlight: 1))
        let slot = try XCTUnwrap(ring.acquire(minimumLength: 64))
        let small = try XCTUnwrap(ring.buffer(at: slot))
        XCTAssertGreaterThanOrEqual(small.length, 64)

        let larger = try XCTUnwrap(ring.acquire(minimumLength: 4096))
        XCTAssertEqual(larger, slot)
        let big = try XCTUnwrap(ring.buffer(at: larger))
        XCTAssertGreaterThanOrEqual(big.length, 4096)
        XCTAssertEqual(ring.allocatedSlotCount, 1)

        let reused = try XCTUnwrap(ring.acquire(minimumLength: 64))
        XCTAssertTrue(ring.buffer(at: reused) === big, "free large slot should be reused without reallocating")
    }
}
