import Foundation

/// One deterministic sample of an in-flight bar chart transition.
struct MetalBarTransitionSample: Equatable {
    let milliseconds: [Double]
    let averageMilliseconds: Double
    let isFinished: Bool
}

/// Pure, time-driven model for bar chart transitions.
///
/// Values are keyed to the destination series. Bars animate from the last
/// presented value for the same bucket key (or zero for newly visible keys)
/// to the exact destination milliseconds. Sampling at or after `duration`
/// returns the destination values verbatim, so endpoints stay truthful.
struct MetalBarTransition: Equatable {
    static let duration: TimeInterval = 0.32
    static let staggerFraction: Double = 0.30

    let keys: [String]
    let fromMilliseconds: [Double]
    let toMilliseconds: [Double]
    let fromAverageMilliseconds: Double
    let toAverageMilliseconds: Double
    let startTime: TimeInterval
    let duration: TimeInterval
    let staggerFraction: Double

    init(
        keys: [String],
        fromMilliseconds: [Double],
        toMilliseconds: [Double],
        fromAverageMilliseconds: Double,
        toAverageMilliseconds: Double,
        startTime: TimeInterval,
        duration: TimeInterval = MetalBarTransition.duration,
        staggerFraction: Double = MetalBarTransition.staggerFraction
    ) {
        self.keys = keys
        self.fromMilliseconds = keys.indices.map { index in
            index < fromMilliseconds.count ? fromMilliseconds[index] : 0
        }
        self.toMilliseconds = keys.indices.map { index in
            index < toMilliseconds.count ? toMilliseconds[index] : 0
        }
        self.fromAverageMilliseconds = fromAverageMilliseconds
        self.toAverageMilliseconds = toAverageMilliseconds
        self.startTime = startTime
        self.duration = max(0, duration)
        self.staggerFraction = min(max(0, staggerFraction), 0.95)
    }

    func isFinished(at time: TimeInterval) -> Bool {
        time - startTime >= duration
    }

    func sample(at time: TimeInterval) -> MetalBarTransitionSample {
        let elapsed = time - startTime
        if elapsed >= duration || duration <= 0 {
            return MetalBarTransitionSample(
                milliseconds: toMilliseconds,
                averageMilliseconds: toAverageMilliseconds,
                isFinished: true
            )
        }
        if elapsed <= 0 {
            return MetalBarTransitionSample(
                milliseconds: fromMilliseconds,
                averageMilliseconds: fromAverageMilliseconds,
                isFinished: false
            )
        }

        let count = toMilliseconds.count
        let itemDuration = duration * (1 - staggerFraction)
        let staggerWindow = duration * staggerFraction
        let values: [Double]
        if fromMilliseconds == toMilliseconds {
            values = toMilliseconds
        } else {
            var interpolated = [Double](repeating: 0, count: count)
            let staggerDenominator = count > 1 ? Double(count - 1) : 1
            for index in 0..<count {
                let from = fromMilliseconds[index]
                let to = toMilliseconds[index]
                if from == to {
                    interpolated[index] = to
                    continue
                }
                let delay = count > 1 ? staggerWindow * Double(index) / staggerDenominator : 0
                let local = Self.progress(elapsed: elapsed - delay, duration: itemDuration)
                if local >= 1 {
                    interpolated[index] = to
                } else {
                    interpolated[index] = from + (to - from) * Self.easeOutCubic(local)
                }
            }
            values = interpolated
        }

        let averageProgress = Self.progress(elapsed: elapsed, duration: duration)
        let average: Double
        if averageProgress >= 1 {
            average = toAverageMilliseconds
        } else if fromAverageMilliseconds == toAverageMilliseconds {
            average = toAverageMilliseconds
        } else {
            average = fromAverageMilliseconds
                + (toAverageMilliseconds - fromAverageMilliseconds) * Self.easeOutCubic(averageProgress)
        }

        return MetalBarTransitionSample(
            milliseconds: values,
            averageMilliseconds: average,
            isFinished: false
        )
    }

    private static func progress(elapsed: TimeInterval, duration: TimeInterval) -> Double {
        guard duration > 0 else { return 1 }
        return min(max(elapsed / duration, 0), 1)
    }

    private static func easeOutCubic(_ value: Double) -> Double {
        let inverse = 1 - value
        return 1 - inverse * inverse * inverse
    }
}
