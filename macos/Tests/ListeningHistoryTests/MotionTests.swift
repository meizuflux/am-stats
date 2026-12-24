import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class MotionTests: XCTestCase {
    private func host(_ view: NSView, size: NSSize = NSSize(width: 240, height: 160)) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        window.orderFrontRegardless()
        return window
    }

    func testReduceMotionResolutionPrefersExplicitOverride() {
        XCTAssertTrue(Motion.resolveReduceMotion(override: true, systemEnabled: false))
        XCTAssertFalse(Motion.resolveReduceMotion(override: false, systemEnabled: true))
        XCTAssertTrue(Motion.resolveReduceMotion(override: nil, systemEnabled: true))
        XCTAssertFalse(Motion.resolveReduceMotion(override: nil, systemEnabled: false))
    }

    func testMotionTokensStayRestrainedAndOrdered() {
        XCTAssertGreaterThanOrEqual(Motion.micro, 0.08)
        XCTAssertLessThanOrEqual(Motion.micro, 0.15)
        XCTAssertGreaterThanOrEqual(Motion.standard, 0.16)
        XCTAssertLessThanOrEqual(Motion.standard, 0.24)
        XCTAssertGreaterThanOrEqual(Motion.emphasis, 0.28)
        XCTAssertLessThanOrEqual(Motion.emphasis, 0.34)
        XCTAssertGreaterThan(Motion.quick, Motion.micro)
        XCTAssertGreaterThan(Motion.standard, Motion.quick)
        XCTAssertLessThan(Motion.contentFadeFrom, 1)
        XCTAssertGreaterThanOrEqual(Motion.contentFadeFrom, 0.7)
        XCTAssertFalse(Motion.timingFunction(.standard).description.isEmpty)
    }

    func testInterpolationAndEasingClampEndpoints() {
        XCTAssertEqual(Motion.interpolate(10, 30, progress: -1), 10)
        XCTAssertEqual(Motion.interpolate(10, 30, progress: 0), 10)
        XCTAssertEqual(Motion.interpolate(10, 30, progress: 0.5), 20)
        XCTAssertEqual(Motion.interpolate(10, 30, progress: 1), 30)
        XCTAssertEqual(Motion.interpolate(10, 30, progress: 4), 30)

        XCTAssertEqual(Motion.easeOutCubic(0), 0)
        XCTAssertEqual(Motion.easeOutCubic(1), 1)
        XCTAssertEqual(Motion.easeOutCubic(0.5), 0.875, accuracy: 0.0001)
        XCTAssertEqual(Motion.easeOutCubic(-1), 0)
        XCTAssertEqual(Motion.easeOutCubic(2), 1)

        XCTAssertEqual(Motion.progress(elapsed: -1, duration: 0.2), 0)
        XCTAssertEqual(Motion.progress(elapsed: 0.1, duration: 0.2), 0.5)
        XCTAssertEqual(Motion.progress(elapsed: 1, duration: 0.2), 1)
        XCTAssertEqual(Motion.progress(elapsed: 0, duration: 0), 1)
    }

    func testPulseNeverStartsInvisibleAndSettlesExact() {
        let view = NSView()
        let window = host(view)
        defer { window.close() }

        let animated = Motion.pulse(view, from: 0.78, duration: Motion.quick)
        XCTAssertTrue(animated)
        XCTAssertEqual(view.alphaValue, 1)
        XCTAssertEqual(view.layer?.opacity, 1)
        let animation = view.layer?.animation(forKey: Motion.transitionAnimationKey) as? CABasicAnimation
        XCTAssertEqual(animation?.fromValue as? Float, 0.78)
        XCTAssertEqual(animation?.toValue as? Float, 1)
        XCTAssertEqual(animation?.duration ?? 0, Motion.quick, accuracy: 0.0001)

        Motion.settle(view)
        XCTAssertEqual(view.alphaValue, 1)
        XCTAssertEqual(view.layer?.opacity, 1)
        XCTAssertNil(view.layer?.animation(forKey: Motion.transitionAnimationKey))
    }

    func testPulseRespectsReduceMotionAndVisibility() {
        let view = NSView()
        let window = host(view)
        defer { window.close() }

        XCTAssertFalse(Motion.pulse(view, from: 0.5, duration: Motion.quick, reduceMotion: true))
        XCTAssertEqual(view.alphaValue, 1)
        XCTAssertNil(view.layer?.animation(forKey: Motion.transitionAnimationKey))

        view.isHidden = true
        XCTAssertFalse(Motion.pulse(view, from: 0.5, duration: Motion.quick))
        XCTAssertEqual(view.alphaValue, 1)
        XCTAssertNil(view.layer?.animation(forKey: Motion.transitionAnimationKey))

        view.isHidden = false
        XCTAssertFalse(Motion.pulse(view, from: 0.5, duration: 0))
        XCTAssertEqual(view.alphaValue, 1)
    }

    func testRapidRepeatedPulsesDoNotLeaveHiddenOrTransparentViews() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 160))
        let views = (0..<6).map { _ -> NSView in
            let child = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
            container.addSubview(child)
            return child
        }
        let window = host(container)
        defer { window.close() }

        for index in 0..<40 {
            let view = views[index % views.count]
            Motion.pulse(view, from: index % 2 == 0 ? 0.72 : 0.9, duration: Motion.micro)
            XCTAssertEqual(view.alphaValue, 1)
            XCTAssertEqual(view.layer?.opacity, 1)
            XCTAssertNotEqual(view.isHidden, true)
        }
        for view in views {
            Motion.settle(view)
            XCTAssertEqual(view.alphaValue, 1)
            XCTAssertEqual(view.layer?.opacity, 1)
            XCTAssertNil(view.layer?.animation(forKey: Motion.transitionAnimationKey))
            XCTAssertNil(view.layer?.animation(forKey: Motion.contentAnimationKey))
        }
    }

    func testMotionSettlerAppliesReducedMotionImmediatelyToFinalState() {
        let settler = MotionSettler()
        var state = 0
        settler.animate(
            duration: Motion.standard,
            reduceMotion: true,
            changes: { state = 1 },
            settle: { state = 2 }
        )
        XCTAssertEqual(state, 2)
        XCTAssertFalse(settler.isAnimating)
    }

    func testMotionSettlerRapidTransitionsOnlyLastFinalStateWins() {
        let settler = MotionSettler()
        var finalState = 0
        for step in 1...8 {
            settler.animate(
                duration: Motion.standard,
                reduceMotion: false,
                changes: {},
                settle: { finalState = step }
            )
        }
        // Starting the next animation settles the previous one synchronously.
        XCTAssertEqual(finalState, 7)
        XCTAssertTrue(settler.isAnimating)

        settler.settle()
        XCTAssertEqual(finalState, 8)
        XCTAssertFalse(settler.isAnimating)

        // Settling again is harmless and never resurrects an older completion.
        settler.settle()
        XCTAssertEqual(finalState, 8)
        XCTAssertFalse(settler.isAnimating)
    }

    func testInterruptedChartModelsSettleToLatestDestination() {
        let targets: [[Double]] = [
            [100, 200, 300],
            [50, 400, 0],
            [500, 100, 250],
            [0, 0, 900]
        ]
        var presented = [0.0, 0.0, 0.0]
        var time = 0.0
        var current: MetalBarTransition?
        for (index, target) in targets.enumerated() {
            current = MetalBarTransition(
                keys: ["a", "b", "c"],
                fromMilliseconds: presented,
                toMilliseconds: target,
                fromAverageMilliseconds: presented.reduce(0, +) / 3,
                toAverageMilliseconds: target.reduce(0, +) / 3,
                startTime: time
            )
            time += 0.07
            if index < targets.count - 1 {
                presented = current!.sample(at: time).milliseconds
            }
        }
        let settled = current!.sample(at: time + current!.duration)
        XCTAssertEqual(settled.milliseconds, targets.last!)
        XCTAssertTrue(settled.isFinished)

        var ranges: [MetalDonutSegmentRange] = [
            MetalDonutSegmentRange(key: "a", name: "A", start: 0, end: 1.2),
            MetalDonutSegmentRange(key: "b", name: "B", start: 1.2, end: 2),
            MetalDonutSegmentRange(key: "c", name: "C", start: 2, end: .pi * 2)
        ]
        var donutTime = 0.0
        var donut: MetalDonutTransition?
        let donutTargets: [[MetalDonutSegmentRange]] = [
            [
                MetalDonutSegmentRange(key: "a", name: "A", start: 0, end: 0.6),
                MetalDonutSegmentRange(key: "b", name: "B", start: 0.6, end: 2),
                MetalDonutSegmentRange(key: "c", name: "C", start: 2, end: .pi * 2)
            ],
            [
                MetalDonutSegmentRange(key: "a", name: "A", start: 0, end: 2),
                MetalDonutSegmentRange(key: "c", name: "C", start: 2, end: .pi * 2),
                MetalDonutSegmentRange(key: "d", name: "D", start: 0, end: 0)
            ]
        ]
        for (index, target) in donutTargets.enumerated() {
            donut = MetalDonutTransition(
                fromSegments: ranges,
                toSegments: target,
                startTime: donutTime
            )
            donutTime += 0.09
            if index < donutTargets.count - 1 {
                ranges = donut!.sample(at: donutTime).segments
            }
        }
        let finalDonut = donut!.sample(at: donutTime + donut!.duration)
        XCTAssertTrue(finalDonut.isFinished)
        let visible = finalDonut.segments.filter { $0.end - $0.start > 0.0001 }
        XCTAssertEqual(visible.map(\.key), ["a", "c"])
        XCTAssertEqual(visible[0].end, 2, accuracy: 0.0001)
        XCTAssertEqual(visible[1].start, 2, accuracy: 0.0001)
        XCTAssertEqual(visible[1].end, Float.pi * 2, accuracy: 0.0001)
    }

    func testRapidSidebarToggleSettlesToExactWidthAndLeavesNoStaleAlpha() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let nav = HistoryNavigation(store: store)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
        window.contentView = container
        nav.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(nav)
        NSLayoutConstraint.activate([
            nav.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            nav.topAnchor.constraint(equalTo: container.topAnchor),
            nav.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        window.orderFrontRegardless()
        container.layoutSubtreeIfNeeded()
        defer { window.close() }

        nav.reduceMotionOverride = false
        for _ in 0..<8 {
            nav.setSidebarCollapsed(!nav.isSidebarCollapsed, animated: true)
        }
        nav.setSidebarCollapsed(true, animated: true)
        // Let the in-flight AppKit animation finish naturally, then settle the
        // test seam so assertions never depend on MainActor timer delivery.
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        nav.settleSidebarAnimationForTesting()
        container.layoutSubtreeIfNeeded()
        XCTAssertTrue(nav.isSidebarCollapsed)
        XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
        XCTAssertEqual(nav.alphaValue, 1)

        // Reduce Motion jumps straight to final layout.
        nav.reduceMotionOverride = true
        nav.setSidebarCollapsed(false, animated: true)
        container.layoutSubtreeIfNeeded()
        XCTAssertFalse(nav.isSidebarCollapsed)
        XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
        XCTAssertEqual(nav.alphaValue, 1)
    }

    func testSidebarAnimatedExpandSettlesWidthBeforeRevealingTitle() throws {
        _ = NSApplication.shared
        let dir = try InsightTestSupport.makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let nav = HistoryNavigation(store: store)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
        window.contentView = container
        nav.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(nav)
        NSLayoutConstraint.activate([
            nav.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            nav.topAnchor.constraint(equalTo: container.topAnchor),
            nav.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        window.orderFrontRegardless()
        defer { window.close() }
        container.layoutSubtreeIfNeeded()
        nav.reduceMotionOverride = false
        let brandTitle = try XCTUnwrap(InsightTestSupport.allViews(nav).compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "Listening" })

        nav.setSidebarCollapsed(true, animated: false)
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
        XCTAssertTrue(brandTitle.isHidden)

        nav.setSidebarCollapsed(false, animated: true)
        // Deterministic seam settles the animated transition without waiting on timers.
        nav.settleSidebarAnimationForTesting()
        container.layoutSubtreeIfNeeded()
        XCTAssertFalse(nav.isSidebarCollapsed)
        XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
        XCTAssertFalse(brandTitle.isHidden)
        XCTAssertGreaterThan(brandTitle.frame.width, 0)
        XCTAssertLessThanOrEqual(brandTitle.frame.maxX, nav.bounds.width + 0.5)
        XCTAssertFalse(nav.hasAmbiguousLayout)
    }
}
