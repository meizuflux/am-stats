import Foundation

/// Maps heatmap cell totals to a 0...1 ramp position. Blends the cell's linear
/// position against the true maximum with its rank among covered cells, so one
/// outlier cannot black out the rest, busy cells still separate, and only the
/// real peak reaches 1.
struct HomeHeatScale: Sendable {
    private let positives: [Int64]
    private let floorValue: Int64
    private let ceilingValue: Int64
    private let useRank: Bool

    init(cells: [[Int64?]], maxMilliseconds: Int64) {
        var values: [Int64] = []
        values.reserveCapacity(168)
        for row in cells { for ms in row.compactMap({ $0 }) where ms > 0 { values.append(ms) } }
        values.sort()
        positives = values
        useRank = values.count >= 12
        if useRank {
            let index = Int((Double(values.count - 1) * 0.05).rounded())
            floorValue = values[max(0, min(values.count - 1, index))]
        } else {
            floorValue = values.first ?? 0
        }
        ceilingValue = max(maxMilliseconds, values.last ?? 0)
    }

    /// True when every covered cell has the same value (no gradient to draw).
    var isFlat: Bool { ceilingValue == floorValue }

    func position(_ ms: Int64) -> Double {
        let denom = max(1.0, Double(ceilingValue - floorValue))
        let linear = max(0, min(1, Double(ms - floorValue) / denom))
        guard useRank, positives.count > 1 else { return pow(linear, 0.9) }
        var lo = 0, hi = positives.count
        while lo < hi { let mid = (lo + hi) / 2; if positives[mid] < ms { lo = mid + 1 } else { hi = mid } }
        let firstIndex = lo
        hi = positives.count
        while lo < hi { let mid = (lo + hi) / 2; if positives[mid] <= ms { lo = mid + 1 } else { hi = mid } }
        let lastIndex = max(firstIndex, lo - 1)
        let rank = (Double(firstIndex) + Double(lastIndex)) / 2 / Double(positives.count - 1)
        return max(0, min(1, 0.4 * linear + 0.6 * min(1, rank)))
    }
}
