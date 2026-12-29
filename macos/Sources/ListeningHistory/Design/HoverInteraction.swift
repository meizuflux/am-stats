import AppKit
import QuartzCore


@MainActor
enum HoverTracker {
    @discardableResult
    static func refresh(
        on view: NSView,
        replacing existing: inout NSTrackingArea?,
        options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
    ) -> Bool {
        // AppKit keeps .inVisibleRect areas in sync through scrolling and layout.
        if existing?.options != options {
            if let existing { view.removeTrackingArea(existing) }
            let area = NSTrackingArea(rect: .zero, options: options, owner: view, userInfo: nil)
            view.addTrackingArea(area)
            existing = area
        }
        guard let window = view.window, !view.isHidden else { return false }
        let local = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.visibleRect.contains(local)
    }
}


@MainActor
enum HoverShine {
    static func makeLayer(cornerRadius: CGFloat) -> CAGradientLayer {
        let layer = CAGradientLayer()
        layer.type = .axial
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.opacity = 0
        return layer
    }

    static func apply(
        to layer: CAGradientLayer,
        in view: NSView,
        active: Bool,
        peakFraction: CGFloat,
        key: String,
        environment: InteractionEnvironment
    ) {
        if environment.reduceTransparency {
            let opaque = view.resolvedCGColor(Theme.sidebarHover)
            layer.colors = [opaque, opaque, opaque]
            layer.locations = [0, 0.5, 1]
        } else {
            let peak = environment.reduceMotion ? 0.5 : peakFraction
            let clear = view.resolvedCGColor(NSColor.white.withAlphaComponent(0))
            layer.colors = [
                clear,
                view.resolvedCGColor(
                    NSColor.white.withAlphaComponent(
                        InteractionMetrics.sidebarHoverPeakOpacity
                    )
                ),
                clear
            ]
            layer.locations = [0, NSNumber(value: Double(peak)), 1]
        }
        Interaction.setOpacity(
            layer,
            to: active ? 1 : 0,
            inDuration: InteractionMetrics.sidebarHoverIn,
            outDuration: InteractionMetrics.sidebarHoverOut,
            curve: active ? .enter : .exit,
            key: key,
            environment: environment,
            windowVisible: view.window?.isVisible == true
        )
    }

    static func updatePeak(
        in view: NSView,
        layer: CAGradientLayer,
        event: NSEvent,
        rect: CGRect? = nil,
        peakFraction: inout CGFloat,
        environment: InteractionEnvironment
    ) {
        let target = rect ?? view.bounds
        guard !environment.reduceMotion, !environment.reduceTransparency, target.width > 0 else {
            peakFraction = 0.5
            return
        }
        let x = view.convert(event.locationInWindow, from: nil).x - target.minX
        let fraction = min(0.98, max(0.02, x / target.width))
        peakFraction = fraction
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.locations = [0, NSNumber(value: Double(fraction)), 1]
        CATransaction.commit()
    }

    static func reset(_ layer: CAGradientLayer, key: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: key)
        layer.opacity = 0
        CATransaction.commit()
    }
}
