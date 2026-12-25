import CoreGraphics
import Foundation
import Metal
import simd

// MARK: - Shared dark graphite / music-red Metal palette

enum InsightMetalPalette {
    static let surface = SIMD4<Float>(0.141, 0.141, 0.153, 1.0)       // #242427
    static let track = SIMD4<Float>(0.165, 0.165, 0.176, 1.0)         // #2A2A2D
    static let trackSubtle = SIMD4<Float>(0.165, 0.165, 0.176, 0.88)
    static let rail = SIMD4<Float>(0.220, 0.220, 0.231, 1.0)          // #38383B
    static let irisDeep = SIMD4<Float>(0.980, 0.220, 0.341, 1.0)      // #FA3857
    static let iris = SIMD4<Float>(1.0, 0.384, 0.482, 1.0)            // #FF627B
    static let irisBright = SIMD4<Float>(1.0, 0.537, 0.612, 1.0)      // #FF899C
    static let irisPale = SIMD4<Float>(1.0, 0.702, 0.753, 1.0)        // #FFB3C0
    static let mutedPrior = SIMD4<Float>(0.494, 0.494, 0.525, 0.92)   // #7E7E86
    static let mutedPriorBright = SIMD4<Float>(0.741, 0.741, 0.769, 1.0) // #BDBDC4
    static let positive = SIMD4<Float>(0.498, 0.878, 0.690, 1.0)      // #7FE0B0
    static let negative = SIMD4<Float>(1.0, 0.604, 0.549, 1.0)        // #FF9A8C
    static let coral = SIMD4<Float>(1.0, 0.435, 0.490, 1.0)           // #FF6F7D
    static let apricot = SIMD4<Float>(1.0, 0.702, 0.478, 1.0)         // #FFB37A
    static let neutralNode = SIMD4<Float>(0.655, 0.655, 0.682, 1.0)   // #A7A7AE
    static let white = SIMD4<Float>(1.0, 1.0, 1.0, 1.0)
}

// MARK: - Hero comparison model (pure payload -> geometry truth)

struct InsightComparisonFractions: Equatable, Sendable {
    let current: Double
    let prior: Double

    static let zero = InsightComparisonFractions(current: 0, prior: 0)
}

struct InsightComparisonModel: Equatable, Sendable {
    let currentValue: Double
    let priorValue: Double
    let maxValue: Double
    let currentFraction: Double
    let priorFraction: Double
    let deltaFraction: Double
    let direction: String

    var fractions: InsightComparisonFractions {
        InsightComparisonFractions(current: currentFraction, prior: priorFraction)
    }

    /// Maps the structured comparison payload onto fractions of the larger side.
    /// Returns nil when either side lacks a finite numeric value, so callers can
    /// keep the native text view instead of inventing bar lengths.
    init?(comparison: InsightComparison) {
        guard let rawCurrent = comparison.current?.value,
              let rawPrior = comparison.prior?.value,
              rawCurrent.isFinite, rawPrior.isFinite else { return nil }
        let current = max(0, rawCurrent)
        let prior = max(0, rawPrior)
        let maxValue = max(current, prior)
        self.currentValue = current
        self.priorValue = prior
        self.maxValue = maxValue
        if maxValue > 0 {
            currentFraction = min(1, max(0, current / maxValue))
            priorFraction = min(1, max(0, prior / maxValue))
            deltaFraction = (current - prior) / maxValue
        } else {
            currentFraction = 0
            priorFraction = 0
            deltaFraction = 0
        }
        if current > prior {
            direction = "up"
        } else if current < prior {
            direction = "down"
        } else {
            direction = "flat"
        }
    }

    init?(fractions: InsightComparisonFractions) {
        guard fractions.current.isFinite, fractions.prior.isFinite else { return nil }
        let current = min(1, max(0, fractions.current))
        let prior = min(1, max(0, fractions.prior))
        self.currentValue = current
        self.priorValue = prior
        self.maxValue = max(current, prior)
        self.currentFraction = current
        self.priorFraction = prior
        self.deltaFraction = current - prior
        if current > prior {
            direction = "up"
        } else if current < prior {
            direction = "down"
        } else {
            direction = "flat"
        }
    }

    static func pose(for comparison: InsightComparison) -> InsightComparisonFractions? {
        InsightComparisonModel(comparison: comparison)?.fractions
    }
}

enum InsightComparisonMetrics {
    static let panelHeight: CGFloat = 84
    static let currentLabelY: CGFloat = 0
    static let currentBarY: CGFloat = 20
    static let currentBarHeight: CGFloat = 12
    static let currentCornerRadius: CGFloat = 6
    static let bridgeCenterY: CGFloat = 41.5
    static let bridgeHeight: CGFloat = 4.4
    static let bridgeNodeRadius: CGFloat = 3.6
    static let priorLabelY: CGFloat = 50
    static let priorBarY: CGFloat = 70
    static let priorBarHeight: CGFloat = 10
    static let priorCornerRadius: CGFloat = 5
}

/// Concrete display geometry for one rendered comparison pose. Kept separate
/// from GPU rects so tests can assert exact proportional bar lengths.
struct InsightComparisonBarGeometry: Equatable, Sendable {
    let trackWidth: Double
    let currentFraction: Double
    let priorFraction: Double
    let currentBarWidth: Double
    let priorBarWidth: Double
    let currentEndX: Double
    let priorEndX: Double
    let bridgeMinX: Double
    let bridgeMaxX: Double
    let deltaFraction: Double
    let direction: String
}

enum InsightComparisonGeometry {
    static func barGeometry(
        model: InsightComparisonModel,
        pose: InsightComparisonFractions,
        width: CGFloat
    ) -> InsightComparisonBarGeometry {
        let trackWidth = max(0, Double(width))
        let currentFraction = min(1, max(0, pose.current))
        let priorFraction = min(1, max(0, pose.prior))
        func drawnWidth(_ fraction: Double) -> Double {
            guard fraction > 0 else { return 0 }
            return min(trackWidth, fraction * trackWidth)
        }
        let currentEnd = currentFraction * trackWidth
        let priorEnd = priorFraction * trackWidth
        return InsightComparisonBarGeometry(
            trackWidth: trackWidth,
            currentFraction: currentFraction,
            priorFraction: priorFraction,
            currentBarWidth: drawnWidth(currentFraction),
            priorBarWidth: drawnWidth(priorFraction),
            currentEndX: currentEnd,
            priorEndX: priorEnd,
            bridgeMinX: min(currentEnd, priorEnd),
            bridgeMaxX: max(currentEnd, priorEnd),
            deltaFraction: currentFraction - priorFraction,
            direction: model.direction
        )
    }

    static func directionColor(_ direction: String) -> SIMD4<Float> {
        switch direction {
        case "up": return InsightMetalPalette.positive
        case "down": return InsightMetalPalette.negative
        default: return InsightMetalPalette.irisBright
        }
    }

    /// Builds the paired bar + delta-bridge primitives. Rounded pill rects use
    /// the shared `RectInstance` pipeline (solid iris with a crisp sheen).
    static func makeRectInstances(
        model: InsightComparisonModel,
        pose: InsightComparisonFractions,
        width: CGFloat
    ) -> [RectInstance] {
        let geometry = barGeometry(model: model, pose: pose, width: width)
        let w = Float(width)
        guard w > 0.5 else { return [] }
        let m = InsightComparisonMetrics.self
        var rects: [RectInstance] = []
        rects.reserveCapacity(20)

        func add(
            x: Float, y: Float, width: Float, height: Float,
            color: SIMD4<Float>, corner: Float
        ) {
            guard width > 0, height > 0 else { return }
            rects.append(RectInstance(
                rect: SIMD4<Float>(x, y, width, height),
                color: color,
                params: SIMD4<Float>(0, 0, corner, 0)
            ))
        }

        func clampedCenter(_ x: Float, radius: Float) -> Float {
            guard w > radius * 2 + 1 else { return w / 2 }
            return min(max(x, radius + 0.5), w - radius - 0.5)
        }

        // Current track + iris fill.
        add(x: 0, y: Float(m.currentBarY), width: w, height: Float(m.currentBarHeight),
            color: InsightMetalPalette.track, corner: Float(m.currentCornerRadius))
        let currentW = Float(geometry.currentBarWidth)
        if currentW > 0 {
            add(x: 0, y: Float(m.currentBarY), width: currentW, height: Float(m.currentBarHeight),
                color: InsightMetalPalette.iris, corner: Float(m.currentCornerRadius))
            if currentW > 7 {
                add(x: 2.0, y: Float(m.currentBarY + 1.6), width: currentW - 4.0, height: 1.8,
                    color: SIMD4<Float>(1, 1, 1, 0.16), corner: 0.9)
            }
            // Crisp end-cap node makes the encoded value easy to read. Clamp
            // the decorative cap inside the track when the fill reaches an edge.
            let endX = clampedCenter(currentW, radius: 2.5)
            let endCapY = Float(m.currentBarY + m.currentBarHeight / 2)
            add(x: endX - 2.5, y: endCapY - 2.5,
                width: 5, height: 5, color: SIMD4<Float>(1.0, 0.70, 0.75, 0.30), corner: 2.5)
            add(x: endX - 1.9, y: endCapY - 1.9,
                width: 3.8, height: 3.8, color: InsightMetalPalette.irisPale, corner: 1.9)
        }

        // Prior track + muted fill.
        add(x: 0, y: Float(m.priorBarY), width: w, height: Float(m.priorBarHeight),
            color: InsightMetalPalette.trackSubtle, corner: Float(m.priorCornerRadius))
        let priorW = Float(geometry.priorBarWidth)
        if priorW > 0 {
            add(x: 0, y: Float(m.priorBarY), width: priorW, height: Float(m.priorBarHeight),
                color: InsightMetalPalette.mutedPrior, corner: Float(m.priorCornerRadius))
            if priorW > 7 {
                add(x: 2.0, y: Float(m.priorBarY + 1.4), width: priorW - 4.0, height: 1.4,
                    color: SIMD4<Float>(1, 1, 1, 0.10), corner: 0.7)
            }
            let endX = clampedCenter(priorW, radius: 2.0)
            let endCapY = Float(m.priorBarY + m.priorBarHeight / 2)
            add(x: endX - 2.0, y: endCapY - 2.0,
                width: 4.0, height: 4.0, color: InsightMetalPalette.mutedPriorBright, corner: 2.0)
        }

        // Delta bridge rail (dumbbell between the two encoded endpoints).
        let railY = Float(m.bridgeCenterY) - 0.7
        add(x: 0, y: railY, width: w, height: 1.4,
            color: SIMD4<Float>(0.29, 0.29, 0.31, 0.75), corner: 0.7)
        let dirColor = directionColor(geometry.direction)
        let bridgeMin = Float(geometry.bridgeMinX)
        let bridgeMax = Float(geometry.bridgeMaxX)
        let bridgeW = bridgeMax - bridgeMin
        let bridgeY = Float(m.bridgeCenterY) - Float(m.bridgeHeight) / 2
        if bridgeW > 1.2 {
            add(x: bridgeMin, y: bridgeY, width: bridgeW, height: Float(m.bridgeHeight),
                color: SIMD4<Float>(dirColor.x, dirColor.y, dirColor.z, 0.82), corner: Float(m.bridgeHeight) / 2)
        }

        // Endpoint nodes: prior muted, current carries the direction cue + halo.
        let priorX = clampedCenter(Float(geometry.priorEndX), radius: Float(m.bridgeNodeRadius) + 1.0)
        let halo = Float(m.bridgeNodeRadius) + 3.2
        let currentX = clampedCenter(Float(geometry.currentEndX), radius: halo)
        let nodeY = Float(m.bridgeCenterY)
        let r = Float(m.bridgeNodeRadius)
        add(x: priorX - r - 1.0, y: nodeY - r - 1.0, width: (r + 1.0) * 2, height: (r + 1.0) * 2,
            color: InsightMetalPalette.surface, corner: r + 1.0)
        add(x: priorX - r, y: nodeY - r, width: r * 2, height: r * 2,
            color: InsightMetalPalette.mutedPriorBright, corner: r)
        add(x: currentX - halo, y: nodeY - halo, width: halo * 2, height: halo * 2,
            color: SIMD4<Float>(dirColor.x, dirColor.y, dirColor.z, 0.22), corner: halo)
        add(x: currentX - r - 0.8, y: nodeY - r - 0.8, width: (r + 0.8) * 2, height: (r + 0.8) * 2,
            color: InsightMetalPalette.surface, corner: r + 0.8)
        add(x: currentX - r, y: nodeY - r, width: r * 2, height: r * 2,
            color: dirColor, corner: r)
        return rects
    }
}

// MARK: - Physical spring morph (deterministic, time-driven)

/// Underdamped spring used to morph encoded bar fractions. Displayed values are
/// clamped to the interval between the old and new truthful fractions, so a
/// transient frame never overshoots or misstates a value; the raw spring still
/// carries the physical overshoot for tests and future accent effects.
struct InsightSpring: Equatable, Sendable {
    static let stiffness: Double = 220
    static let damping: Double = 22
    static let mass: Double = 1

    let from: Double
    let to: Double
    let startTime: TimeInterval
    let stiffness: Double
    let damping: Double
    let mass: Double
    let duration: TimeInterval

    init(
        from: Double,
        to: Double,
        startTime: TimeInterval,
        stiffness: Double = InsightSpring.stiffness,
        damping: Double = InsightSpring.damping,
        mass: Double = InsightSpring.mass
    ) {
        self.from = from
        self.to = to
        self.startTime = startTime
        self.stiffness = max(1, stiffness)
        self.damping = max(0, damping)
        self.mass = max(0.001, mass)
        if abs(to - from) < 1e-9 || !to.isFinite || !from.isFinite {
            self.duration = 0
        } else {
            self.duration = Self.settlingDuration(
                from: from, to: to, stiffness: stiffness, damping: damping, mass: mass
            )
        }
    }

    private var omega0: Double { sqrt(stiffness / mass) }
    private var zeta: Double { damping / (2 * sqrt(stiffness * mass)) }

    func rawValue(at time: TimeInterval) -> Double {
        if abs(to - from) < 1e-9 { return to }
        let t = time - startTime
        if t <= 0 { return from }
        let difference = from - to
        let w0 = omega0
        let z = zeta
        if z >= 1 - 1e-6 {
            // Critically damped closed form (zero initial velocity).
            return to + difference * (1 + w0 * t) * exp(-w0 * t)
        }
        let wd = w0 * sqrt(1 - z * z)
        let envelope = exp(-z * w0 * t)
        return to + difference * envelope * (cos(wd * t) + (z * w0 / wd) * sin(wd * t))
    }

    /// Displayed fraction: exact endpoint at settle, clamped between from/to.
    func value(at time: TimeInterval) -> Double {
        if duration <= 0 || time >= startTime + duration { return to }
        if time <= startTime { return from }
        let low = min(from, to)
        let high = max(from, to)
        return min(high, max(low, rawValue(at: time)))
    }

    func isFinished(at time: TimeInterval) -> Bool {
        duration <= 0 || time >= startTime + duration
    }

    private static func settlingDuration(
        from: Double, to: Double, stiffness: Double, damping: Double, mass: Double
    ) -> TimeInterval {
        let probe = InsightSpring(
            from: from, to: to, startTime: 0, stiffness: stiffness, damping: damping, mass: mass,
            bypassSettle: true
        )
        let dt = 1.0 / 240.0
        let limit = 1.5
        var t = dt
        while t <= limit {
            let a = probe.rawValue(at: t)
            let b = probe.rawValue(at: t + dt)
            let velocity = abs(b - a) / dt
            if abs(a - to) < 0.0006 && velocity < 0.01 {
                return t + dt
            }
            t += dt
        }
        return limit
    }

    private init(
        from: Double, to: Double, startTime: TimeInterval,
        stiffness: Double, damping: Double, mass: Double, bypassSettle: Bool
    ) {
        self.from = from
        self.to = to
        self.startTime = startTime
        self.stiffness = max(1, stiffness)
        self.damping = max(0, damping)
        self.mass = max(0.001, mass)
        self.duration = bypassSettle ? 0 : 0
    }
}

struct InsightComparisonPose: Equatable, Sendable {
    let current: Double
    let prior: Double

    static let zero = InsightComparisonPose(current: 0, prior: 0)

    init(current: Double, prior: Double) {
        self.current = current
        self.prior = prior
    }

    init(_ fractions: InsightComparisonFractions) {
        self.current = fractions.current
        self.prior = fractions.prior
    }
}

struct InsightComparisonTransition: Equatable, Sendable {
    let from: InsightComparisonPose
    let to: InsightComparisonPose
    let startTime: TimeInterval
    let currentSpring: InsightSpring
    let priorSpring: InsightSpring

    init(from: InsightComparisonPose, to: InsightComparisonPose, startTime: TimeInterval) {
        self.from = from
        self.to = to
        self.startTime = startTime
        self.currentSpring = InsightSpring(from: from.current, to: to.current, startTime: startTime)
        self.priorSpring = InsightSpring(from: from.prior, to: to.prior, startTime: startTime)
    }

    var duration: TimeInterval {
        max(currentSpring.duration, priorSpring.duration)
    }

    var isUnchanged: Bool {
        abs(from.current - to.current) < 1e-9 && abs(from.prior - to.prior) < 1e-9
    }

    func isFinished(at time: TimeInterval) -> Bool {
        duration <= 0 || time >= startTime + duration
    }

    func pose(at time: TimeInterval) -> InsightComparisonPose {
        if duration <= 0 || time >= startTime + duration { return to }
        if time <= startTime { return from }
        return InsightComparisonPose(
            current: currentSpring.value(at: time),
            prior: priorSpring.value(at: time)
        )
    }
}

// MARK: - Artist mover flow model (payload -> alluvial geometry)

enum InsightArtistFlowSlotRole: String, Equatable, Sendable {
    case priorRank
    case entry
    case currentRank
    case exit
}

struct InsightArtistFlowSlot: Equatable, Sendable {
    let role: InsightArtistFlowSlotRole
    let rank: Int?
    let label: String
    let moverIndex: Int?
}

struct InsightArtistFlowRibbon: Equatable, Sendable {
    let moverIndex: Int
    let name: String
    let status: String
    let priorRank: Int?
    let currentRank: Int?
    let priorShare: Double?
    let currentShare: Double?
    let priorSlot: Int
    let currentSlot: Int
}

struct InsightArtistFlowModel: Equatable, Sendable {
    let ribbons: [InsightArtistFlowRibbon]
    let priorSlots: [InsightArtistFlowSlot]
    let currentSlots: [InsightArtistFlowSlot]
    let maxShare: Double

    init?(movers: [InsightArtistMover]) {
        guard !movers.isEmpty else { return nil }
        let maxShare = max(0.0001, movers.flatMap { [$0.priorShare ?? 0, $0.currentShare ?? 0] }.max() ?? 0.0001)
        self.maxShare = maxShare

        var priorSlots: [InsightArtistFlowSlot] = []
        let priorRanks = Array(Set(movers.compactMap(\.priorRank))).sorted()
        for rank in priorRanks {
            priorSlots.append(InsightArtistFlowSlot(role: .priorRank, rank: rank, label: "#\(rank)", moverIndex: nil))
        }
        let nilPriorMovers = movers.enumerated().filter { $0.element.priorRank == nil }
        var entrySlotIndex: Int?
        if !nilPriorMovers.isEmpty {
            let hasNew = nilPriorMovers.contains { ($0.element.status ?? "steady") == "new" }
            entrySlotIndex = priorSlots.count
            priorSlots.append(InsightArtistFlowSlot(
                role: .entry, rank: nil, label: hasNew ? "New" : "—", moverIndex: nil
            ))
        }

        var currentSlots: [InsightArtistFlowSlot] = []
        let currentRanks = Array(Set(movers.compactMap(\.currentRank))).sorted()
        for rank in currentRanks {
            currentSlots.append(InsightArtistFlowSlot(
                role: .currentRank, rank: rank, label: "#\(rank)", moverIndex: nil
            ))
        }
        var exitSlotByMover: [Int: Int] = [:]
        for (index, mover) in movers.enumerated() where mover.currentRank == nil {
            exitSlotByMover[index] = currentSlots.count
            currentSlots.append(InsightArtistFlowSlot(
                role: .exit, rank: nil, label: "Out", moverIndex: index
            ))
        }

        var ribbons: [InsightArtistFlowRibbon] = []
        for (index, mover) in movers.enumerated() {
            let priorSlot: Int
            if let rank = mover.priorRank, let slot = priorSlots.firstIndex(where: { $0.role == .priorRank && $0.rank == rank }) {
                priorSlot = slot
            } else {
                priorSlot = entrySlotIndex ?? 0
            }
            let currentSlot: Int
            if let rank = mover.currentRank,
               let slot = currentSlots.firstIndex(where: { $0.role == .currentRank && $0.rank == rank }) {
                currentSlot = slot
            } else {
                currentSlot = exitSlotByMover[index] ?? max(0, currentSlots.count - 1)
            }
            ribbons.append(InsightArtistFlowRibbon(
                moverIndex: index,
                name: mover.name ?? "",
                status: mover.status ?? "steady",
                priorRank: mover.priorRank,
                currentRank: mover.currentRank,
                priorShare: mover.priorShare,
                currentShare: mover.currentShare,
                priorSlot: priorSlot,
                currentSlot: currentSlot
            ))
        }
        self.ribbons = ribbons
        self.priorSlots = priorSlots
        self.currentSlots = currentSlots
    }
}

struct InsightArtistFlowLayout: Equatable, Sendable {
    let leftColumnWidth: Double
    let rightColumnWidth: Double
    let leftX: Double
    let rightX: Double
    let leftYs: [Double]
    let rightYs: [Double]
    let leftWidths: [Double]
    let rightWidths: [Double]
    let totalHeight: Double
}

enum InsightArtistFlowGeometry {
    static let leftColumnWidth: CGFloat = 58
    static let rightColumnGap: CGFloat = 12
    static let verticalPadding: CGFloat = 10
    static let slotSpacing: CGFloat = 30
    static let maxRibbonWidth: CGFloat = 20
    static let minVisibleRibbonWidth: CGFloat = 2
    static let missingShareRibbonWidth: CGFloat = 1.2

    static func preferredHeight(for model: InsightArtistFlowModel) -> CGFloat {
        let rows = max(2, max(model.priorSlots.count, model.currentSlots.count))
        return max(92, CGFloat(rows) * slotSpacing + verticalPadding * 2)
    }

    static func rightColumnWidth(forWidth width: CGFloat) -> CGFloat {
        min(240, max(152, max(0, width) * 0.44))
    }

    static func ribbonWidth(share: Double?, maxShare: Double) -> CGFloat {
        guard let share, share.isFinite, maxShare > 0 else { return missingShareRibbonWidth }
        let clamped = min(1, max(0, share / maxShare))
        guard clamped > 0 else { return 0 }
        return min(maxRibbonWidth, max(minVisibleRibbonWidth, CGFloat(clamped) * maxRibbonWidth))
    }

    static func layout(
        model: InsightArtistFlowModel,
        size: CGSize
    ) -> InsightArtistFlowLayout {
        let width = max(0, Double(size.width))
        let height = max(0, Double(size.height))
        let rightColumn = Double(rightColumnWidth(forWidth: CGFloat(width)))
        let leftX = Double(leftColumnWidth)
        let rightX = max(leftX + 30, width - rightColumn - Double(rightColumnGap))
        let usableHeight = max(1, height - Double(verticalPadding) * 2)
        func centers(_ count: Int) -> [Double] {
            guard count > 0 else { return [] }
            return (0..<count).map { index in
                Double(verticalPadding) + usableHeight * (Double(index) + 0.5) / Double(count)
            }
        }
        let leftWidths = model.ribbons.map { ribbonWidth(share: $0.priorShare, maxShare: model.maxShare) }
        let rightWidths = model.ribbons.map { ribbonWidth(share: $0.currentShare, maxShare: model.maxShare) }
        return InsightArtistFlowLayout(
            leftColumnWidth: Double(leftColumnWidth),
            rightColumnWidth: rightColumn,
            leftX: leftX,
            rightX: rightX,
            leftYs: centers(model.priorSlots.count),
            rightYs: centers(model.currentSlots.count),
            leftWidths: leftWidths.map(Double.init),
            rightWidths: rightWidths.map(Double.init),
            totalHeight: height
        )
    }

    static func statusColors(_ status: String) -> (source: SIMD4<Float>, target: SIMD4<Float>, node: SIMD4<Float>) {
        switch status {
        case "up":
            return (InsightMetalPalette.irisDeep, InsightMetalPalette.irisBright, InsightMetalPalette.irisBright)
        case "new":
            return (SIMD4<Float>(0.72, 0.46, 0.30, 1.0), InsightMetalPalette.apricot, InsightMetalPalette.apricot)
        case "down":
            return (InsightMetalPalette.coral, InsightMetalPalette.negative, InsightMetalPalette.negative)
        case "dropped":
            return (InsightMetalPalette.negative, SIMD4<Float>(0.70, 0.36, 0.40, 1.0), InsightMetalPalette.negative)
        case "top":
            return (InsightMetalPalette.irisDeep, InsightMetalPalette.iris, InsightMetalPalette.irisBright)
        default:
            return (InsightMetalPalette.mutedPrior, InsightMetalPalette.iris, InsightMetalPalette.neutralNode)
        }
    }

    static func ribbonInstances(
        model: InsightArtistFlowModel,
        layout: InsightArtistFlowLayout,
        highlightedIndex: Int?
    ) -> [RibbonInstance] {
        var instances: [RibbonInstance] = []
        instances.reserveCapacity(model.ribbons.count)
        let order: [Int]
        if let highlightedIndex, model.ribbons.indices.contains(highlightedIndex) {
            order = model.ribbons.indices.filter { $0 != highlightedIndex } + [highlightedIndex]
        } else {
            order = Array(model.ribbons.indices)
        }
        for index in order {
            let ribbon = model.ribbons[index]
            guard layout.leftYs.indices.contains(ribbon.priorSlot),
                  layout.rightYs.indices.contains(ribbon.currentSlot) else { continue }
            let colors = statusColors(ribbon.status)
            let isHighlighted = highlightedIndex == index
            let dimmed = highlightedIndex != nil && !isHighlighted
            let baseAlpha: Float = (ribbon.status == "steady" || ribbon.status == "top") ? 0.78 : 0.90
            let alpha: Float = isHighlighted ? 1.0 : (dimmed ? 0.20 : baseAlpha)
            let halfLeft = Float(layout.leftWidths[index] / 2)
            let halfRight = Float(layout.rightWidths[index] / 2)
            instances.append(RibbonInstance(
                p0: SIMD4<Float>(
                    Float(layout.leftX), Float(layout.leftYs[ribbon.priorSlot]), halfLeft, halfRight
                ),
                p1: SIMD4<Float>(Float(layout.rightX), Float(layout.rightYs[ribbon.currentSlot]), 0, 0),
                colorA: SIMD4<Float>(colors.source.x, colors.source.y, colors.source.z, 1),
                colorB: SIMD4<Float>(colors.target.x, colors.target.y, colors.target.z, 1),
                params: SIMD4<Float>(alpha, isHighlighted ? 1 : 0, 0, 0)
            ))
        }
        return instances
    }

    static func rectInstances(
        model: InsightArtistFlowModel,
        layout: InsightArtistFlowLayout,
        highlightedIndex: Int?
    ) -> [RectInstance] {
        var rects: [RectInstance] = []
        let leftX = Float(layout.leftX)
        let rightX = Float(layout.rightX)
        func addCircle(cx: Float, cy: Float, radius: Float, color: SIMD4<Float>) {
            guard radius > 0 else { return }
            rects.append(RectInstance(
                rect: SIMD4<Float>(cx - radius, cy - radius, radius * 2, radius * 2),
                color: color,
                params: SIMD4<Float>(0, 0, radius, 0)
            ))
        }
        // Short ticks linking slot labels to the flow rails.
        for y in layout.leftYs {
            rects.append(RectInstance(
                rect: SIMD4<Float>(leftX - 13, Float(y) - 0.5, 8, 1),
                color: SIMD4<Float>(0.29, 0.29, 0.31, 0.85),
                params: SIMD4<Float>(0, 0, 0.5, 0)
            ))
        }
        for y in layout.rightYs {
            rects.append(RectInstance(
                rect: SIMD4<Float>(rightX + 5, Float(y) - 0.5, 8, 1),
                color: SIMD4<Float>(0.29, 0.29, 0.31, 0.85),
                params: SIMD4<Float>(0, 0, 0.5, 0)
            ))
        }
        let order: [Int]
        if let highlightedIndex, model.ribbons.indices.contains(highlightedIndex) {
            order = model.ribbons.indices.filter { $0 != highlightedIndex } + [highlightedIndex]
        } else {
            order = Array(model.ribbons.indices)
        }
        for index in order {
            let ribbon = model.ribbons[index]
            guard layout.leftYs.indices.contains(ribbon.priorSlot),
                  layout.rightYs.indices.contains(ribbon.currentSlot) else { continue }
            let colors = statusColors(ribbon.status)
            let isHighlighted = highlightedIndex == index
            let dimmed = highlightedIndex != nil && !isHighlighted
            let nodeColor = SIMD4<Float>(colors.node.x, colors.node.y, colors.node.z, dimmed ? 0.45 : 1.0)
            let leftY = Float(layout.leftYs[ribbon.priorSlot])
            let rightY = Float(layout.rightYs[ribbon.currentSlot])
            let leftKnown = ribbon.priorShare != nil
            let rightKnown = ribbon.currentShare != nil
            let leftRadius: Float = isHighlighted ? 4.4 : (leftKnown ? 3.4 : 2.6)
            let rightRadius: Float = isHighlighted ? 4.4 : (rightKnown ? 3.4 : 2.6)
            if isHighlighted {
                addCircle(cx: leftX, cy: leftY, radius: 7.4,
                          color: SIMD4<Float>(colors.node.x, colors.node.y, colors.node.z, 0.22))
                addCircle(cx: rightX, cy: rightY, radius: 7.4,
                          color: SIMD4<Float>(colors.node.x, colors.node.y, colors.node.z, 0.22))
            }
            // Surface backing separates overlapping ribbons/nodes crisply.
            addCircle(cx: leftX, cy: leftY, radius: leftRadius + 1.3,
                      color: SIMD4<Float>(0.141, 0.141, 0.153, dimmed ? 0.6 : 1.0))
            addCircle(cx: leftX, cy: leftY, radius: leftRadius, color: nodeColor)
            addCircle(cx: rightX, cy: rightY, radius: rightRadius + 1.3,
                      color: SIMD4<Float>(0.141, 0.141, 0.153, dimmed ? 0.6 : 1.0))
            addCircle(cx: rightX, cy: rightY, radius: rightRadius, color: nodeColor)
        }
        return rects
    }

    static func bezierPoint(
        x0: CGFloat, y0: CGFloat, x1: CGFloat, y1: CGFloat, t: CGFloat
    ) -> CGPoint {
        let dx = x1 - x0
        let c0 = CGPoint(x: x0 + dx * 0.55, y: y0)
        let c1 = CGPoint(x: x1 - dx * 0.55, y: y1)
        let u = 1 - t
        let a = u * u * u
        let b = 3 * u * u * t
        let c = 3 * u * t * t
        let d = t * t * t
        return CGPoint(
            x: a * x0 + b * c0.x + c * c1.x + d * x1,
            y: a * y0 + b * c0.y + c * c1.y + d * y1
        )
    }

    /// Returns the closest ribbon to a point in the flow panel's coordinates.
    static func hitTest(
        model: InsightArtistFlowModel,
        size: CGSize,
        point: CGPoint
    ) -> Int? {
        let layout = layout(model: model, size: size)
        let leftX = CGFloat(layout.leftX)
        let rightX = CGFloat(layout.rightX)
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, ribbon) in model.ribbons.enumerated() {
            guard layout.leftYs.indices.contains(ribbon.priorSlot),
                  layout.rightYs.indices.contains(ribbon.currentSlot) else { continue }
            let y0 = CGFloat(layout.leftYs[ribbon.priorSlot])
            let y1 = CGFloat(layout.rightYs[ribbon.currentSlot])
            let halfThickness = max(
                CGFloat(layout.leftWidths[index]), CGFloat(layout.rightWidths[index])
            ) / 2
            let tolerance = max(6, halfThickness + 4)
            var minimum = CGFloat.greatestFiniteMagnitude
            for step in 0...28 {
                let t = CGFloat(step) / 28
                let p = bezierPoint(x0: leftX, y0: y0, x1: rightX, y1: y1, t: t)
                let distance = hypot(point.x - p.x, point.y - p.y)
                if distance < minimum { minimum = distance }
            }
            // Include padded end nodes so endpoints remain easy to hover.
            let leftNode = hypot(point.x - leftX, point.y - y0)
            let rightNode = hypot(point.x - rightX, point.y - y1)
            let adjusted = min(minimum, min(leftNode, rightNode) + 1.5)
            if adjusted <= tolerance, adjusted < bestDistance {
                bestDistance = adjusted
                bestIndex = index
            }
        }
        return bestIndex
    }
}
