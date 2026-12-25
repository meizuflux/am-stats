import Foundation
import Metal

/// Bounded ring of shared upload buffers reused only after GPU completion.
///
/// Slots are indexed by the caller and may be refreshed with larger allocations
/// while free. If every slot is still in flight, `acquire` returns nil so the
/// caller can skip or defer the frame instead of overwriting GPU-owned memory.
@MainActor
final class MetalChartBufferRing {
    struct Slot {
        let buffer: MTLBuffer
        let capacity: Int
        fileprivate var completionValue: UInt64
    }

    let maxInFlight: Int
    private let device: MTLDevice
    private let completionEvent: MTLSharedEvent
    private var slots: [Slot?]
    private var cursor = 0
    private var nextSignalValue: UInt64 = 0

    init?(device: MTLDevice, maxInFlight: Int = 3) {
        guard maxInFlight > 0,
              let event = device.makeSharedEvent() else {
            return nil
        }
        self.device = device
        self.maxInFlight = maxInFlight
        self.completionEvent = event
        self.slots = Array(repeating: nil, count: maxInFlight)
    }

    var allocatedSlotCount: Int {
        slots.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
    }

    /// Returns a free slot index with at least `minimumLength` bytes, or nil when
    /// request is invalid, allocation fails, or all slots are still in flight.
    func acquire(minimumLength: Int) -> Int? {
        guard minimumLength > 0 else { return nil }
        let signaled = completionEvent.signaledValue
        for offset in 0..<maxInFlight {
            let index = (cursor + offset) % maxInFlight
            if let slot = slots[index] {
                guard slot.isAvailable(signaledValue: signaled) else { continue }
                if slot.capacity >= minimumLength {
                    cursor = (index + 1) % maxInFlight
                    return index
                }
                guard let buffer = device.makeBuffer(length: minimumLength, options: .storageModeShared) else {
                    continue
                }
                slots[index] = Slot(buffer: buffer, capacity: minimumLength, completionValue: 0)
                cursor = (index + 1) % maxInFlight
                return index
            }
            guard let buffer = device.makeBuffer(length: minimumLength, options: .storageModeShared) else {
                continue
            }
            slots[index] = Slot(buffer: buffer, capacity: minimumLength, completionValue: 0)
            cursor = (index + 1) % maxInFlight
            return index
        }
        return nil
    }

    func buffer(at index: Int) -> MTLBuffer? {
        guard slots.indices.contains(index) else { return nil }
        return slots[index]?.buffer
    }

    /// Marks a slot as GPU-owned until `commandBuffer` completes. Returns false
    /// for invalid, unallocated, or already in-flight slots.
    @discardableResult
    func bindCompletion(to commandBuffer: MTLCommandBuffer, slot index: Int) -> Bool {
        guard slots.indices.contains(index),
              var slot = slots[index],
              slot.isAvailable(signaledValue: completionEvent.signaledValue) else {
            return false
        }
        nextSignalValue &+= 1
        let value = nextSignalValue == 0 ? 1 : nextSignalValue
        nextSignalValue = value
        slot.completionValue = value
        slots[index] = slot
        commandBuffer.encodeSignalEvent(completionEvent, value: value)
        return true
    }
}

private extension MetalChartBufferRing.Slot {
    func isAvailable(signaledValue: UInt64) -> Bool {
        completionValue == 0 || signaledValue >= completionValue
    }
}
