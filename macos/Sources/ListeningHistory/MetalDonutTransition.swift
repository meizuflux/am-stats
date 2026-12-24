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
    static let duration: TimeInterval = Motion.chartDuration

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
        if fromSegments == toSegments {
            return MetalDonutTransitionSample(segments: toSegments, isFinished: false)
        }

        let progress = Float(Motion.easeOutCubic(Motion.progress(elapsed: elapsed, duration: duration)))
        var interpolated: [MetalDonutSegmentRange] = []
        interpolated.reserveCapacity(toSegments.count)
        for index in toSegments.indices {
            let target = toSegments[index]
            if fromSegments[index] == target {
                interpolated.append(target)
            } else {
                let span = interpolatedSpan(at: index, progress: progress)
                interpolated.append(MetalDonutSegmentRange(
                    key: target.key,
                    name: target.name,
                    start: span.start,
                    end: span.end
                ))
            }
        }
        return MetalDonutTransitionSample(segments: interpolated, isFinished: false)
    }

    private func interpolatedSpan(at index: Int, progress: Float) -> (start: Float, end: Float) {
        let target = toSegments[index]
        let source = fromSegments[index]
        if source == target { return (target.start, target.end) }
        return (
            source.start + (target.start - source.start) * progress,
            source.end + (target.end - source.end) * progress
        )
    }

    /// Allocation-free angular hit test matching `sample(at:)` and draw-order precedence.
    func segmentKey(atAngle angle: Float, at time: TimeInterval) -> String? {
        let elapsed = time - startTime
        if elapsed >= duration || duration <= 0 {
            return Self.firstSegment(in: toSegments, atAngle: angle)
        }
        if elapsed <= 0 {
            return Self.firstSegment(in: fromSegments, atAngle: angle)
        }
        let progress = Float(Motion.easeOutCubic(Motion.progress(elapsed: elapsed, duration: duration)))
        // The shader composites segments in ascending index order with later
        // segments on top, so the highest matching index wins the hit test.
        for index in toSegments.indices.reversed() {
            let span = interpolatedSpan(at: index, progress: progress)
            if span.end - span.start > 0.0001, angle >= span.start, angle <= span.end {
                return toSegments[index].key
            }
        }
        return nil
    }

    private static func firstSegment(in segments: [MetalDonutSegmentRange], atAngle angle: Float) -> String? {
        for segment in segments where segment.end - segment.start > 0.0001 {
            if angle >= segment.start, angle <= segment.end {
                return segment.key
            }
        }
        return nil
    }
}
