import AppKit

/// Visual state of a single node in the 6-stage horizontal import stepper.
enum ImportStepperNodeState: Equatable, Sendable {
    case upcoming
    case active
    case completed
    case failed
    case skipped
}

/// Dark-only horizontal 6-stage stepper docked at the bottom of the Welcome and Import views.
///
/// Stages are driven directly by `ImportPhase.allCases`:
/// `Select` → `Prepare` → `Read` → `Merge` → `Build` → `Ready`.
@MainActor
final class ImportStepperView: NSView {
    static let preferredHeight: CGFloat = 56

    private(set) var currentPhase: ImportPhase = .select
    private(set) var nodeStates: [ImportPhase: ImportStepperNodeState] = [:]

    private let nodeRadius: CGFloat = 8.5
    private let horizontalInset: CGFloat = 34
    private let nodeCenterYOffset: CGFloat = 10
    private let labelGapFromNode: CGFloat = 9
    private var accessibilityNodes: [ImportPhase: NSAccessibilityElement] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Import progress steps")
        setAccessibilityElement(false)
        setupAccessibilityNodes()
        reset()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.preferredHeight)
    }

    override var isFlipped: Bool { false }

    // MARK: - Public API

    func setPhase(
        _ phase: ImportPhase,
        failed: Bool = false,
        completedPhases: Set<ImportPhase>? = nil
    ) {
        currentPhase = phase
        var next: [ImportPhase: ImportStepperNodeState] = [:]

        if phase == .ready && !failed {
            for item in ImportPhase.allCases {
                next[item] = .completed
            }
        } else if let completedPhases {
            for item in ImportPhase.allCases {
                if item == phase {
                    if failed {
                        next[item] = .failed
                    } else if completedPhases.contains(item) {
                        next[item] = .completed
                    } else {
                        next[item] = .active
                    }
                } else if completedPhases.contains(item) {
                    next[item] = .completed
                } else if item.index < phase.index {
                    next[item] = .skipped
                } else {
                    next[item] = .upcoming
                }
            }
        } else {
            for item in ImportPhase.allCases {
                if item.index < phase.index {
                    next[item] = .completed
                } else if item == phase {
                    next[item] = failed ? .failed : .active
                } else {
                    next[item] = .upcoming
                }
            }
        }

        nodeStates = next
        updateAccessibilityNodes()
        needsDisplay = true
    }

    func reset() {
        setPhase(.select)
    }

    func accessibilitySummary(for phase: ImportPhase) -> (label: String, value: String) {
        let total = ImportPhase.allCases.count
        let label = "\(phase.title), step \(phase.index + 1) of \(total)"
        let value: String
        switch nodeStates[phase] ?? .upcoming {
        case .upcoming: value = "upcoming"
        case .active: value = "in progress"
        case .completed: value = "completed"
        case .failed: value = "failed"
        case .skipped: value = "skipped"
        }
        return (label, value)
    }

    // MARK: - Accessibility

    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Import progress steps" }
    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        updateAccessibilityNodeFrames()
        return ImportPhase.allCases.compactMap { accessibilityNodes[$0] }
    }

    private func setupAccessibilityNodes() {
        for phase in ImportPhase.allCases {
            let element = NSAccessibilityElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.staticText)
            accessibilityNodes[phase] = element
        }
    }

    private func updateAccessibilityNodes() {
        for phase in ImportPhase.allCases {
            guard let element = accessibilityNodes[phase] else { continue }
            let summary = accessibilitySummary(for: phase)
            element.setAccessibilityLabel(summary.label)
            element.setAccessibilityValue(summary.value)
        }
        updateAccessibilityNodeFrames()
    }

    private func updateAccessibilityNodeFrames() {
        let centers = nodeCenters()
        for (index, phase) in ImportPhase.allCases.enumerated() {
            guard index < centers.count, let element = accessibilityNodes[phase] else { continue }
            let center = centers[index]
            let hitRect = NSRect(x: center.x - 36, y: 0, width: 72, height: bounds.height)
            element.setAccessibilityFrameInParentSpace(hitRect)
        }
    }

    // MARK: - Layout & drawing

    override func layout() {
        super.layout()
        updateAccessibilityNodeFrames()
    }

    private func nodeCenters() -> [CGPoint] {
        let phases = ImportPhase.allCases
        guard phases.count > 1 else {
            return [CGPoint(x: bounds.midX, y: bounds.midY + nodeCenterYOffset)]
        }
        let usableWidth = max(0, bounds.width - horizontalInset * 2)
        let startX = horizontalInset
        let stepX = usableWidth / CGFloat(phases.count - 1)
        let centerY = bounds.midY + nodeCenterYOffset
        return phases.enumerated().map { index, _ in
            CGPoint(x: startX + CGFloat(index) * stepX, y: centerY)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 40 else { return }

        let phases = ImportPhase.allCases
        let centers = nodeCenters()
        guard centers.count == phases.count else { return }

        // Connecting hairline tracks
        ctx.saveGState()
        ctx.setLineCap(.round)
        for index in 0..<(phases.count - 1) {
            let leftPhase = phases[index]
            let rightPhase = phases[index + 1]
            let leftState = nodeStates[leftPhase] ?? .upcoming
            let rightState = nodeStates[rightPhase] ?? .upcoming

            let start = CGPoint(x: centers[index].x + nodeRadius + 4, y: centers[index].y)
            let end = CGPoint(x: centers[index + 1].x - nodeRadius - 4, y: centers[index + 1].y)
            guard end.x > start.x else { continue }

            let isActiveTrack = leftState == .completed && (rightState == .completed || rightState == .active || rightState == .failed)
            let trackColor: NSColor
            if isActiveTrack {
                trackColor = rightState == .failed
                    ? Theme.onboardingFailureText.withAlphaComponent(0.75)
                    : Theme.raspberry
            } else {
                trackColor = NSColor(hex: 0xFFFFFF, alpha: 0.14)
            }

            ctx.setStrokeColor(trackColor.cgColor)
            ctx.setLineWidth(isActiveTrack ? 2.0 : 1.0)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Nodes and labels
        for (index, phase) in phases.enumerated() {
            let center = centers[index]
            let state = nodeStates[phase] ?? .upcoming
            drawNode(at: center, state: state, in: ctx)
            drawLabel(for: phase, centeredAt: center, state: state)
        }
    }

    private func drawNode(at center: CGPoint, state: ImportStepperNodeState, in ctx: CGContext) {
        let diameter = nodeRadius * 2
        let rect = CGRect(x: center.x - nodeRadius, y: center.y - nodeRadius, width: diameter, height: diameter)

        ctx.saveGState()
        switch state {
        case .upcoming:
            ctx.setFillColor(Theme.canvas.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(NSColor(hex: 0xFFFFFF, alpha: 0.24).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: rect.insetBy(dx: 0.6, dy: 0.6))

        case .active:
            // Soft outer crimson glow ring
            let glowRect = rect.insetBy(dx: -4.5, dy: -4.5)
            ctx.setFillColor(Theme.raspberry.withAlphaComponent(0.20).cgColor)
            ctx.fillEllipse(in: glowRect)

            ctx.setFillColor(Theme.canvas.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(Theme.raspberry.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1.0, dy: 1.0))

            let dotSize: CGFloat = 6.0
            let dotRect = CGRect(x: center.x - dotSize * 0.5, y: center.y - dotSize * 0.5, width: dotSize, height: dotSize)
            ctx.setFillColor(Theme.raspberry.cgColor)
            ctx.fillEllipse(in: dotRect)

        case .completed:
            ctx.setFillColor(Theme.raspberry.cgColor)
            ctx.fillEllipse(in: rect)

            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let p1 = CGPoint(x: center.x - 3.6, y: center.y - 0.3)
            let p2 = CGPoint(x: center.x - 1.1, y: center.y - 2.9)
            let p3 = CGPoint(x: center.x + 3.9, y: center.y + 2.8)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.addLine(to: p3)
            ctx.strokePath()

        case .failed:
            let glowRect = rect.insetBy(dx: -3.5, dy: -3.5)
            ctx.setFillColor(Theme.onboardingFailureText.withAlphaComponent(0.18).cgColor)
            ctx.fillEllipse(in: glowRect)

            ctx.setFillColor(Theme.onboardingErrorBackground.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(Theme.onboardingFailureText.cgColor)
            ctx.setLineWidth(1.75)
            ctx.strokeEllipse(in: rect.insetBy(dx: 0.9, dy: 0.9))

            ctx.setStrokeColor(Theme.onboardingFailureText.cgColor)
            ctx.setLineWidth(1.7)
            ctx.setLineCap(.round)
            let d: CGFloat = 3.2
            ctx.move(to: CGPoint(x: center.x - d, y: center.y - d))
            ctx.addLine(to: CGPoint(x: center.x + d, y: center.y + d))
            ctx.move(to: CGPoint(x: center.x - d, y: center.y + d))
            ctx.addLine(to: CGPoint(x: center.x + d, y: center.y - d))
            ctx.strokePath()

        case .skipped:
            ctx.setFillColor(Theme.surfaceSubtle.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(NSColor(hex: 0xFFFFFF, alpha: 0.16).cgColor)
            ctx.setLineWidth(1.1)
            ctx.strokeEllipse(in: rect.insetBy(dx: 0.6, dy: 0.6))

            ctx.setStrokeColor(Theme.textTertiary.cgColor)
            ctx.setLineWidth(1.6)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: center.x - 3.6, y: center.y))
            ctx.addLine(to: CGPoint(x: center.x + 3.6, y: center.y))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawLabel(for phase: ImportPhase, centeredAt center: CGPoint, state: ImportStepperNodeState) {
        let color: NSColor
        let weight: NSFont.Weight
        switch state {
        case .upcoming, .skipped:
            color = Theme.textTertiary
            weight = .regular
        case .active:
            color = Theme.textPrimary
            weight = .semibold
        case .completed:
            color = Theme.textPrimary
            weight = .medium
        case .failed:
            color = Theme.onboardingFailureText
            weight = .semibold
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 11, weight: weight),
            .foregroundColor: color
        ]
        let text = NSAttributedString(string: phase.title, attributes: attributes)
        let size = text.size()
        let drawPoint = CGPoint(
            x: center.x - size.width * 0.5,
            y: center.y - nodeRadius - labelGapFromNode - size.height + 2
        )
        text.draw(at: drawPoint)
    }
}
