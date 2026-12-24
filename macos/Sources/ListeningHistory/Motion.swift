import AppKit
import QuartzCore

/// Centralized motion tokens and helpers for the app.
///
/// Tokens are plain values so pure chart models can reference them without
/// touching AppKit. AppKit-facing helpers live in the `@MainActor` extension.
enum Motion {
    /// Visual feedback for a direct press, hover, or immediate control change.
    static let micro: TimeInterval = 0.12
    /// Small content handoff (filter, search, detail refresh).
    static let quick: TimeInterval = 0.16
    /// Standard section/state transition.
    static let standard: TimeInterval = 0.20
    /// Deliberate moment (sidebar collapse, larger reveals).
    static let emphasis: TimeInterval = 0.30

    /// Chart data transitions settle slightly slower than control feedback.
    static let chartDuration: TimeInterval = 0.28
    static let chartStaggerFraction: Double = 0.22

    /// Subtle opacity floor used for content handoffs. Content never starts invisible.
    static let contentFadeFrom: Float = 0.78
    static let softFadeFrom: Float = 0.86

    static let transitionAnimationKey = "motion.transition"
    static let contentAnimationKey = "motion.content"

    enum Curve: Sendable {
        case standard
        case enter
        case exit
        case emphasis
    }

    /// Resolves Reduce Motion from an optional test override plus the system value.
    static func resolveReduceMotion(override: Bool?, systemEnabled: Bool) -> Bool {
        override ?? systemEnabled
    }

    /// Clamped linear progress for a time-driven transition.
    static func progress(elapsed: TimeInterval, duration: TimeInterval) -> Double {
        guard duration > 0 else { return 1 }
        return min(max(elapsed / duration, 0), 1)
    }

    /// Optional numeric interpolation for lightweight count-ups and chart transitions.
    static func interpolate(_ from: Double, _ to: Double, progress: Double) -> Double {
        let clamped = min(max(progress, 0), 1)
        if clamped >= 1 { return to }
        if clamped <= 0 { return from }
        return from + (to - from) * clamped
    }

    /// Decelerating cubic curve shared by native-feeling motion and chart models.
    static func easeOutCubic(_ value: Double) -> Double {
        let inverse = 1 - min(max(value, 0), 1)
        return 1 - inverse * inverse * inverse
    }
}

@MainActor
extension Motion {
    static var systemReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func reducedMotion(_ override: Bool?) -> Bool {
        resolveReduceMotion(override: override, systemEnabled: systemReduceMotion)
    }

    static func timingFunction(_ curve: Curve) -> CAMediaTimingFunction {
        switch curve {
        case .standard:
            return CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.2, 1.0)
        case .enter:
            return CAMediaTimingFunction(controlPoints: 0.0, 0.0, 0.2, 1.0)
        case .exit:
            return CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
        case .emphasis:
            return CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
        }
    }

    static func resolvedDuration(_ duration: TimeInterval, reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : max(0, duration)
    }

    /// Clears any in-flight layer transition and guarantees a fully visible view.
    static func settle(_ view: NSView?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view?.alphaValue = 1
        view?.layer?.opacity = 1
        view?.layer?.removeAnimation(forKey: transitionAnimationKey)
        view?.layer?.removeAnimation(forKey: contentAnimationKey)
        CATransaction.commit()
    }

    /// Subtle interruptible opacity pulse for content handoffs.
    ///
    /// The view's model alpha stays at 1 and the animation is purely additive:
    /// interrupting or reducing motion always leaves exact final state visible.
    @discardableResult
    static func pulse(
        _ view: NSView?,
        from: Float = Motion.contentFadeFrom,
        duration: TimeInterval = Motion.quick,
        curve: Curve = .enter,
        key: String = Motion.transitionAnimationKey,
        reduceMotion: Bool? = nil,
        requireVisibleWindow: Bool = true
    ) -> Bool {
        guard let view else { return false }
        let reduced = reducedMotion(reduceMotion)
        if reduced || duration <= 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer?.removeAnimation(forKey: key)
            view.alphaValue = 1
            view.layer?.opacity = 1
            CATransaction.commit()
            return false
        }
        if requireVisibleWindow, view.window?.isVisible != true || view.isHiddenOrHasHiddenAncestor {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer?.removeAnimation(forKey: key)
            view.alphaValue = 1
            view.layer?.opacity = 1
            CATransaction.commit()
            return false
        }
        view.alphaValue = 1
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return false }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = min(max(from, 0), 1)
        animation.toValue = 1
        animation.duration = duration
        animation.timingFunction = timingFunction(curve)
        animation.isRemovedOnCompletion = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.removeAnimation(forKey: key)
        layer.add(animation, forKey: key)
        CATransaction.commit()
        return true
    }

    /// Animates a layer's background color for hover/selection feedback.
    static func animateBackground(
        _ view: NSView,
        color: NSColor,
        duration: TimeInterval = Motion.micro,
        key: String = "motion.background",
        reduceMotion: Bool? = nil,
        requireVisibleWindow: Bool = true
    ) {
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }
        let reduced = reducedMotion(reduceMotion)
        let canAnimate = !reduced
            && duration > 0
            && (!requireVisibleWindow || (view.window?.isVisible == true && !view.isHiddenOrHasHiddenAncestor))
        let resolved = view.effectiveAppearance.resolvedCGColor(color)
        if !canAnimate {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: key)
            layer.backgroundColor = resolved
            CATransaction.commit()
            return
        }
        let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor ?? NSColor.clear.cgColor
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = from
        animation.toValue = resolved
        animation.duration = duration
        animation.timingFunction = timingFunction(.enter)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = resolved
        layer.removeAnimation(forKey: key)
        layer.add(animation, forKey: key)
        CATransaction.commit()
    }

    /// Crisp press feedback for custom controls. Scales about the view center.
    static func pressFeedback(_ view: NSView, pressed: Bool, reduceMotion: Bool? = nil) {
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }
        let reduced = reducedMotion(reduceMotion)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if reduced {
            layer.removeAnimation(forKey: "motion.press")
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }
        let scale: CGFloat = pressed ? 0.975 : 1
        let cx = view.bounds.midX
        let cy = view.bounds.midY
        let target = CATransform3DConcat(
            CATransform3DConcat(
                CATransform3DMakeTranslation(cx, cy, 0),
                CATransform3DMakeScale(scale, scale, 1)
            ),
            CATransform3DMakeTranslation(-cx, -cy, 0)
        )
        let current = layer.presentation()?.transform ?? layer.transform
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: current)
        animation.toValue = NSValue(caTransform3D: target)
        animation.duration = Motion.micro
        animation.timingFunction = timingFunction(.enter)
        layer.transform = target
        layer.removeAnimation(forKey: "motion.press")
        layer.add(animation, forKey: "motion.press")
        CATransaction.commit()
    }
}

/// Tracks one interruptible transition per control/host so rapid state changes
/// always settle the previous transition to its exact final state.
@MainActor
final class MotionSettler {
    private var generation = 0
    private var pendingSettle: (() -> Void)?
    private(set) var isAnimating = false

    func animate(
        duration: TimeInterval,
        curve: Motion.Curve = .standard,
        reduceMotion: Bool = false,
        changes: @escaping () -> Void,
        settle: @escaping () -> Void
    ) {
        pendingSettle?()
        pendingSettle = settle
        generation &+= 1
        let token = generation
        guard !reduceMotion, duration > 0 else {
            isAnimating = false
            settle()
            pendingSettle = nil
            return
        }
        isAnimating = true
        Timer.scheduledTimer(withTimeInterval: duration + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == token else { return }
                self.settle()
            }
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = Motion.timingFunction(curve)
            context.allowsImplicitAnimation = true
            changes()
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.settle()
            }
        })
    }

    /// Immediately settles any in-flight animation to its exact final state.
    func settle() {
        generation &+= 1
        isAnimating = false
        let handler = pendingSettle
        pendingSettle = nil
        handler?()
    }
}
