import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class StatePresentationTests: XCTestCase {
    private func host(_ view: NSView, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        return window
    }

    private func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { descendants(of: $0) }
    }

    func testUnifiedMissingStatesShareGrammarAndAccessibility() throws {
        let insight = InsightMissingStateView(
            title: "Insights need Replay data",
            message: "Generate the Replay archive beside dashboard.json. Run this from the repository root:"
        )
        let replay = InsightMissingStateView(
            title: "Replay archive not found",
            message: "Build the historical Replay archive beside dashboard.json. Run this from the repository root:",
            symbolName: "play.circle",
            style: .ink
        )
        let discovery = DiscoveryMissingStateView(title: "Discovery not found", message: "Place discovery.json beside dashboard.json.")
        let library = LibraryMissingStateView(title: "Library insights not found", message: "Place library_insights.json beside dashboard.json.")
        let statistics = StatisticsMissingStateView(title: "Statistics not found", message: "Place statistics.json beside dashboard.json.")

        var hostedWindows: [NSWindow] = []
        for view in [insight, replay, discovery, library, statistics] as [NSView] {
            let window = host(view, size: NSSize(width: 708, height: 660))
            hostedWindows.append(window)
        }
        defer { hostedWindows.forEach { $0.close() } }

        // Sibling pages share card grammar and privacy badge.
        XCTAssertEqual(insight.panel.card.cornerRadius, replay.panel.card.cornerRadius)
        XCTAssertEqual(insight.panel.badge.text, StatePresentation.privacyBadge)
        XCTAssertEqual(replay.panel.badge.text, StatePresentation.privacyBadge)

        // Commands and paths
        XCTAssertEqual(insight.commandLabel.stringValue, "just replay")
        XCTAssertEqual(replay.commandLabel.stringValue, "just replay")
        XCTAssertEqual(discovery.commandLabel.stringValue, "just discovery")
        XCTAssertEqual(library.commandLabel.stringValue, "just library-insights")
        XCTAssertEqual(statistics.pathLabel.stringValue, "analysis/local/statistics.json")
        XCTAssertTrue(statistics.pathLabel.isSelectable)
        XCTAssertEqual(insight.commandLabel.accessibilityLabel(), "Run just replay")
        XCTAssertEqual(statistics.pathLabel.accessibilityLabel(), "Expected path analysis/local/statistics.json")

        // Every missing state exposes a copy button with feedback.
        XCTAssertNotNil(insight.panel.copyButton)
        XCTAssertNotNil(replay.panel.copyButton)
        XCTAssertNotNil(discovery.panel.copyButton)
        XCTAssertNotNil(library.panel.copyButton)
        XCTAssertNotNil(statistics.panel.copyButton)

        // Accessibility
        XCTAssertTrue(insight.isAccessibilityElement())
        XCTAssertEqual(insight.accessibilityRole(), .group)
        XCTAssertEqual(insight.accessibilityLabel(), "Insights need Replay data. Generate the Replay archive beside dashboard.json. Run this from the repository root:")
        XCTAssertEqual(library.accessibilityLabel(), "Library unavailable")
        XCTAssertEqual(statistics.accessibilityLabel(), "Statistics unavailable")
        XCTAssertEqual(discovery.commandLabel.accessibilityLabel(), "Run just discovery")
        XCTAssertEqual(library.commandLabel.accessibilityLabel(), "Run just library-insights")
    }

    func testCopyButtonCopiesAndShowsFeedback() {
        let button = StateCopyButton(textToCopy: "just replay", accessibilityLabel: "Copy replay command")
        button.copyText()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "just replay")
        XCTAssertTrue(button.isShowingCopied)
        XCTAssertEqual(button.attributedTitle.string, "Copied")
        XCTAssertEqual(button.accessibilityLabel(), "Copied")
        button.resetCopyFeedback()
        XCTAssertFalse(button.isShowingCopied)
        XCTAssertEqual(button.attributedTitle.string, "Copy")
        XCTAssertEqual(button.accessibilityLabel(), "Copy replay command")
    }

    func testCompactLayoutIsScrollSafeWithoutClipping() throws {
        for size in [NSSize(width: 900, height: 660), NSSize(width: 360, height: 260)] {
            let panel = StatePanelView(
                title: "Library insights not found",
                message: "Place the private library_insights.json (schema version 1) beside dashboard.json, then reopen this section. It must include complete summary, additions, playlists, favorites, activity and listening fields. Run this from the repository root:",
                symbolName: "books.vertical",
                commandText: "just library-insights",
                prompt: "$",
                copyAccessibilityLabel: "Copy library insights command"
            )
            let window = host(panel, size: size)
            defer { window.close() }
            panel.layoutSubtreeIfNeeded()
            XCTAssertFalse(panel.hasAmbiguousLayout, "Ambiguous layout at \(size)")
            XCTAssertFalse(panel.card.hasAmbiguousLayout, "Ambiguous card layout at \(size)")
            XCTAssertGreaterThan(panel.card.frame.width, 0, "Zero-width card at \(size)")
            XCTAssertLessThanOrEqual(panel.card.frame.width, StatePresentation.cardMaxWidth + 0.5)
            XCTAssertGreaterThanOrEqual(panel.documentView.frame.height, panel.scrollView.contentView.bounds.height - 0.5)
            XCTAssertGreaterThanOrEqual(panel.documentView.frame.height, panel.card.frame.height + StatePresentation.cardVerticalMargin * 2 - 1)
            XCTAssertGreaterThanOrEqual(panel.card.frame.minX, StatePresentation.cardHorizontalMargin - 1)
            XCTAssertLessThanOrEqual(panel.card.frame.maxX, panel.documentView.frame.width - StatePresentation.cardHorizontalMargin + 1)
            // Wrapping labels must keep their full content height, never truncate.
            XCTAssertGreaterThan(panel.titleLabel.frame.height, 0)
            XCTAssertGreaterThan(panel.detailLabel.frame.height, 0)
            XCTAssertGreaterThanOrEqual(panel.detailLabel.frame.height, panel.detailLabel.intrinsicContentSize.height - 2)
            XCTAssertGreaterThanOrEqual(panel.card.frame.height, panel.commandBox.frame.height)
        }
    }

    func testInlinePanelMatchesCardWidthAndShowsActions() throws {
        var triggered = 0
        let panel = StatePanelView(
            title: "No ranked insights for Dec 2023",
            message: "Browse another period or open Replay for this period to explore its recorded listening history.",
            symbolName: "chart.line.uptrend.xyaxis",
            commandText: "",
            prompt: nil,
            actions: [
                StatePanelAction(title: "Open Replay", symbolName: "play.fill", style: .secondary) { triggered += 1 },
                StatePanelAction(title: "Show all signals", style: .quiet) { triggered += 1 }
            ],
            presentation: .inline
        )
        let window = host(panel, size: NSSize(width: 600, height: 600))
        defer { window.close() }
        panel.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.actionButtons.count, 2)
        XCTAssertEqual(panel.card.frame, panel.bounds)
        panel.actionButtons[0].performClick(nil)
        XCTAssertEqual(triggered, 1)
    }

}
