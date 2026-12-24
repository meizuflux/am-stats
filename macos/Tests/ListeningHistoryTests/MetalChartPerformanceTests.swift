import AppKit
import XCTest
@testable import ListeningHistory

/// Synthetic offline benchmark for the Metal chart views' CPU-side work.
/// It intentionally never claims frame rate: no GPU frames are timed here.
final class MetalChartPerformanceTests: XCTestCase {
    private func bucket(_ key: String, _ milliseconds: Int64) -> ChartBucket {
        ChartBucket(
            key: key,
            isoStart: key,
            isoEnd: key,
            shortLabel: key,
            weekdayLabel: key,
            tooltipLabel: "Synthetic \(key)",
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            topArtist: "Synthetic",
            topArtistMilliseconds: milliseconds,
            topArtistMinutes: Int(milliseconds / 60_000),
            artistCount: milliseconds > 0 ? 1 : 0,
            hasUnknownArtist: false
        )
    }

    private func genre(_ index: Int, _ milliseconds: Int64) -> GenreStat {
        GenreStat(
            index: index,
            key: "g\(index)",
            name: "Genre \(index)",
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            share: 0,
            windowMilliseconds: milliseconds,
            windowMinutes: Int(milliseconds / 60_000),
            shareOfWindowGenre: 0,
            isOther: false,
            isUnknown: false,
            memberCount: 1
        )
    }

    private func elapsedMilliseconds(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        let end = DispatchTime.now().uptimeNanoseconds
        return Double(end - start) / 1_000_000
    }

    private func bestOf(_ trials: Int, _ body: () -> Void) -> Double {
        var best = Double.greatestFiniteMagnitude
        for _ in 0..<trials {
            best = min(best, elapsedMilliseconds(body))
        }
        return best
    }

    @MainActor
    private func makeBar() -> MetalBarChartView {
        _ = NSApplication.shared
        let chart = MetalBarChartView(frame: CGRect(x: 0, y: 0, width: 640, height: 196))
        chart.animationsEnabledForTesting = true
        return chart
    }

    @MainActor
    private func makeDonut() -> MetalDonutChartView {
        _ = NSApplication.shared
        let chart = MetalDonutChartView(frame: CGRect(x: 0, y: 0, width: 360, height: 146))
        chart.animationsEnabledForTesting = true
        return chart
    }

    @MainActor
    func testSyntheticChartWorkloadBenchmark() {
        let series7 = (0..<7).map { bucket("d\($0)", Int64(60_000 * ($0 + 1))) }
        let series30 = (0..<30).map { bucket("d\($0)", Int64(30_000 * ($0 + 1))) }
        let series90 = (0..<90).map { bucket("d\($0)", Int64(10_000 * ($0 + 1))) }
        let bars = [series7, series30, series90]
        let ranges: [TimeRange] = [.days7, .days30, .days90]

        let donutSmall = (0..<4).map { genre($0, Int64(120_000 * ($0 + 1))) }
        let donutWide = (0..<14).map { genre($0, Int64(45_000 * ($0 + 1))) }
        let genreSets = [donutSmall, donutWide]

        let barUpdatesMs = bestOf(3) {
            let chart = makeBar()
            for index in 0..<180 {
                let slot = index % 3
                chart.update(
                    series: bars[slot],
                    range: ranges[slot],
                    granularity: .day,
                    selectedArtist: index % 4 == 0 ? "Synthetic" : nil,
                    dailyAverage: Double(index + 1),
                    yAxisUpperBound: Double(60 + (index % 5) * 20)
                )
            }
            chart.settleTransition()
        }

        let barHoverMs = bestOf(3) {
            let chart = makeBar()
            chart.update(
                series: series90,
                range: .days90,
                granularity: .day,
                selectedArtist: nil,
                dailyAverage: 30,
                yAxisUpperBound: 100
            )
            for index in 0..<1800 {
                chart.setHoveredIndex(index % 90)
            }
            chart.setHoveredIndex(nil)
        }

        let barResizeMs = bestOf(3) {
            let chart = makeBar()
            chart.update(
                series: series30,
                range: .days30,
                granularity: .day,
                selectedArtist: nil,
                dailyAverage: 20,
                yAxisUpperBound: 100
            )
            chart.setHoveredIndex(5)
            for index in 0..<200 {
                let width = 420 + CGFloat(index % 40) * 8
                chart.frame = CGRect(x: 0, y: 0, width: width, height: 196)
                chart.layout()
            }
        }

        let donutUpdatesMs = bestOf(3) {
            let chart = makeDonut()
            for index in 0..<180 {
                let set = genreSets[index % 2]
                chart.update(
                    genres: set,
                    totalMilliseconds: set.reduce(Int64(0)) { $0 + $1.milliseconds }
                )
            }
            chart.settleTransition()
        }

        let donutHoverMs = bestOf(3) {
            let chart = makeDonut()
            chart.update(genres: donutWide, totalMilliseconds: donutWide.reduce(Int64(0)) { $0 + $1.milliseconds })
            for index in 0..<1800 {
                chart.setHoveredGenre("g\(index % 14)")
            }
            chart.setHoveredGenre(nil)
        }

        let donutResizeMs = bestOf(3) {
            let chart = makeDonut()
            chart.update(genres: donutSmall, totalMilliseconds: donutSmall.reduce(Int64(0)) { $0 + $1.milliseconds })
            for index in 0..<200 {
                let side = 240 + CGFloat(index % 30) * 4
                chart.frame = CGRect(x: 0, y: 0, width: side, height: side)
                chart.layout()
            }
        }

        let barTransition = MetalBarTransition(
            keys: series90.map(\.key),
            fromMilliseconds: series90.map { Double($0.milliseconds) },
            toMilliseconds: series90.map { Double($0.milliseconds) * 2 },
            fromAverageMilliseconds: 10,
            toAverageMilliseconds: 20,
            startTime: 0
        )
        let barSamplingMs = bestOf(3) {
            var total = 0.0
            for index in 0..<2000 {
                total += barTransition.sample(at: Double(index % 100) / 100 * 0.32).averageMilliseconds
            }
            XCTAssertGreaterThan(total, 0)
        }

        let donutTransition = MetalDonutTransition(
            fromSegments: donutSmall.enumerated().map { index, item in
                MetalDonutSegmentRange(key: item.key, name: item.name, start: Float(index) * 0.5, end: Float(index + 1) * 0.5)
            },
            toSegments: donutSmall.enumerated().map { index, item in
                MetalDonutSegmentRange(key: item.key, name: item.name, start: Float(index) * 0.8, end: Float(index + 1) * 0.8)
            },
            startTime: 0
        )
        let donutSamplingMs = bestOf(3) {
            var total = 0
            for index in 0..<2000 {
                total += donutTransition.sample(at: Double(index % 100) / 100 * 0.32).segments.count
            }
            XCTAssertGreaterThan(total, 0)
        }

        // Correctness assertions keep the benchmark from silently exercising a no-op path.
        let finalBar = makeBar()
        for index in 0..<9 {
            let slot = index % 3
            finalBar.update(
                series: bars[slot],
                range: ranges[slot],
                granularity: .day,
                selectedArtist: nil,
                dailyAverage: 2,
                yAxisUpperBound: 100
            )
        }
        finalBar.update(
            series: series7,
            range: .days7,
            granularity: .day,
            selectedArtist: nil,
            dailyAverage: 2,
            yAxisUpperBound: 100
        )
        if let active = finalBar.activeTransition {
            finalBar.advanceTransition(to: active.startTime + active.duration + 1)
        }
        XCTAssertEqual(finalBar.displayedBarMilliseconds(at: 0), series7.map { Double($0.milliseconds) })
        XCTAssertNil(finalBar.activeTransition)

        let finalDonut = makeDonut()
        for index in 0..<9 {
            let set = genreSets[index % 2]
            finalDonut.update(genres: set, totalMilliseconds: set.reduce(Int64(0)) { $0 + $1.milliseconds })
        }
        finalDonut.update(genres: donutSmall, totalMilliseconds: donutSmall.reduce(Int64(0)) { $0 + $1.milliseconds })
        if let active = finalDonut.activeTransition {
            finalDonut.advanceTransition(to: active.startTime + active.duration + 1)
        }
        XCTAssertEqual(
            finalDonut.displayedSegmentRanges(at: 0).filter { $0.end - $0.start > 0.0001 }.map(\.key),
            donutSmall.map(\.key)
        )
        XCTAssertNil(finalDonut.activeTransition)

        print("BENCH barUpdates180_ms=\(String(format: "%.3f", barUpdatesMs))")
        print("BENCH barHover1800_ms=\(String(format: "%.3f", barHoverMs))")
        print("BENCH barResize200_ms=\(String(format: "%.3f", barResizeMs))")
        print("BENCH donutUpdates180_ms=\(String(format: "%.3f", donutUpdatesMs))")
        print("BENCH donutHover1800_ms=\(String(format: "%.3f", donutHoverMs))")
        print("BENCH donutResize200_ms=\(String(format: "%.3f", donutResizeMs))")
        print("BENCH barSample2000_ms=\(String(format: "%.3f", barSamplingMs))")
        print("BENCH donutSample2000_ms=\(String(format: "%.3f", donutSamplingMs))")
    }
}
