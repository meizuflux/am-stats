import Foundation

/// One angular slice of the donut chart, identified by its stable genre key.
struct MetalDonutSegmentRange: Equatable {
    let key: String
    let name: String
    let start: Float
    let end: Float
}

/// One deterministic sample of an in-flight donut chart transition.
struct MetalDonutTransitionSample: Equatable {
    let segments: [MetalDonutSegmentRange]
    let isFinished: Bool
}

/// Pure, time-driven model for donut chart transitions.
///
/// Slices are keyed to the destination genres. Existing genres interpolate
/// from their last presented angles to the exact destination angles, new
/// genres grow from zero span at their destination start, and removed genres
/// collapse to zero span. Sampling at or after `duration` returns the
/// destination slices verbatim, so endpoints stay truthful.
struct MetalDonutTransition: Equatable {
    static let duration: TimeInterval = 0.32

    let keys: [String]
    let names: [String]
    let fromSegments: [MetalDonutSegmentRange]
    let toSegments: [MetalDonutSegmentRange]
    let startTime: TimeInterval
    let duration: TimeInterval

    init(
        fromSegments: [MetalDonutSegmentRange],
        toSegments: [MetalDonutSegmentRange],
        startTime: TimeInterval,
        duration: TimeInterval = MetalDonutTransition.duration
    ) {
        let fromByKey = Dictionary(fromSegments.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        let toByKey = Dictionary(toSegments.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        var orderedKeys = toSegments.map(\.key)
        for segment in fromSegments where toByKey[segment.key] == nil {
            orderedKeys.append(segment.key)
        }

        self.keys = orderedKeys
        self.names = orderedKeys.map { key in
            toByKey[key]?.name ?? fromByKey[key]?.name ?? key
        }
        self.startTime = startTime
        self.duration = max(0, duration)

        var resolvedFrom: [MetalDonutSegmentRange] = []
        var resolvedTo: [MetalDonutSegmentRange] = []
        resolvedFrom.reserveCapacity(orderedKeys.count)
        resolvedTo.reserveCapacity(orderedKeys.count)
        for key in orderedKeys {
            if let target = toByKey[key] {
                let source = fromByKey[key]
                    ?? MetalDonutSegmentRange(key: target.key, name: target.name, start: target.start, end: target.start)
                resolvedFrom.append(source)
                resolvedTo.append(target)
            } else if let source = fromByKey[key] {
                resolvedFrom.append(source)
                resolvedTo.append(MetalDonutSegmentRange(
                    key: source.key,
                    name: source.name,
                    start: source.start,
                    end: source.start
                ))
            }
        }
        self.fromSegments = resolvedFrom
        self.toSegments = resolvedTo
    }

    func isFinished(at time: TimeInterval) -> Bool {
        time - startTime >= duration
    }

    func sample(at time: TimeInterval) -> MetalDonutTransitionSample {
        let elapsed = time - startTime
        if elapsed >= duration || duration <= 0 {
            return MetalDonutTransitionSample(segments: toSegments, isFinished: true)
        }
        if elapsed <= 0 {
            return MetalDonutTransitionSample(segments: fromSegments, isFinished: false)
        }

        let progress = Self.easeOutCubic(min(max(elapsed / duration, 0), 1))
        let interpolated = zip(fromSegments, toSegments).map { source, target in
            if source == target { return target }
            return MetalDonutSegmentRange(
                key: target.key,
                name: target.name,
                start: source.start + (target.start - source.start) * Float(progress),
                end: source.end + (target.end - source.end) * Float(progress)
            )
        }
        return MetalDonutTransitionSample(segments: interpolated, isFinished: false)
    }

    private static func easeOutCubic(_ value: Double) -> Double {
        let inverse = 1 - value
        return 1 - inverse * inverse * inverse
    }
}
