import AppKit
import Metal
import QuartzCore
import XCTest
@testable import ListeningHistory

final class MetalChartEngineTests: XCTestCase {
    private func bucket(_ key: String, _ milliseconds: Int64) -> ChartBucket {
        ChartBucket(
            key: key,
            isoStart: key,
            isoEnd: key,
            shortLabel: key,
            weekdayLabel: key,
            tooltipLabel: key,
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            topArtist: "Synthetic",
            topArtistMilliseconds: milliseconds,
            topArtistMinutes: Int(milliseconds / 60_000),
            artistCount: milliseconds > 0 ? 1 : 0,
            hasUnknownArtist: false
        )
    }

    private func genre(_ index: Int, milliseconds: Int64) -> GenreStat {
        GenreStat(
            index: index,
            key: "genre-\(index)",
            name: "Genre \(index)",
            milliseconds: milliseconds,
            minutes: Int(milliseconds / 60_000),
            share: 0.01,
            windowMilliseconds: milliseconds,
            windowMinutes: Int(milliseconds / 60_000),
            shareOfWindowGenre: 0.01,
            isOther: false,
            isUnknown: false,
            memberCount: 1
        )
    }

    @MainActor
    func testSharedEngineExposesPipelines() throws {
        let engine = try XCTUnwrap(MetalChartEngine.shared)
        XCTAssertFalse(engine.device.name.isEmpty)
        XCTAssertFalse(engine.librarySourceKind.isEmpty)
        XCTAssertEqual(engine.rectPipeline.label, "ChartRectPipeline")
        XCTAssertEqual(engine.barPipeline.label, "ChartBarPipeline")
        XCTAssertEqual(engine.donutPipeline.label, "ChartDonutPipeline")
    }

    func testInstanceStructsUsePackedFloat4Layout() {
        XCTAssertEqual(MemoryLayout<ChartUniforms>.stride, 16)
        XCTAssertEqual(MemoryLayout<RectInstance>.stride, 48)
        XCTAssertEqual(MemoryLayout<BarInstance>.stride, 64)
        XCTAssertEqual(MemoryLayout<DonutUniforms>.stride, 32)
        XCTAssertEqual(MemoryLayout<DonutSegment>.stride, 48)
        XCTAssertEqual(MemoryLayout<DonutSegment>.alignment, 16)
    }

    @MainActor
    func testRapidSyntheticChartUpdatesStayResponsive() throws {
        _ = NSApplication.shared
        let bar = MetalBarChartView(frame: CGRect(x: 0, y: 0, width: 760, height: 360))
        let donut = MetalDonutChartView(frame: CGRect(x: 0, y: 0, width: 420, height: 360))
        bar.animationsEnabledForTesting = false
        donut.animationsEnabledForTesting = false

        let windows: [[ChartBucket]] = [
            (0..<7).map { bucket("d\($0)", Int64(60_000 * ($0 + 1))) },
            (0..<30).map { bucket("d\($0)", Int64(30_000 * ($0 + 1))) },
            (0..<90).map { bucket("d\($0)", Int64(10_000 * ($0 + 1))) }
        ]
        let genres = (0..<12).map { genre($0, milliseconds: Int64(60_000 * ($0 + 1))) }

        let barStart = CACurrentMediaTime()
        for index in 0..<120 {
            bar.update(
                series: windows[index % windows.count],
                range: .days90,
                granularity: .day,
                selectedArtist: nil,
                dailyAverage: Double(index + 1),
                yAxisUpperBound: 100
            )
        }
        let barElapsed = CACurrentMediaTime() - barStart

        let donutStart = CACurrentMediaTime()
        for index in 0..<120 {
            let shifted = genres.enumerated().map { offset, stat in
                genre(offset, milliseconds: stat.milliseconds + Int64(index * 1_000))
            }
            donut.update(genres: shifted, totalMilliseconds: shifted.reduce(0) { $0 + $1.milliseconds })
        }
        let donutElapsed = CACurrentMediaTime() - donutStart

        print(String(format: "[bench] view-update bar=%.2fms/120 donut=%.2fms/120", barElapsed * 1000, donutElapsed * 1000))
        XCTAssertLessThan(barElapsed, 5)
        XCTAssertLessThan(donutElapsed, 5)
    }

    @MainActor
    func testOffscreenShaderBenchmark() throws {
        let engine = try XCTUnwrap(MetalChartEngine.shared)
        let device = engine.device
        let width = 900
        let height = 520

        let textureDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        textureDesc.usage = [.renderTarget]
        textureDesc.storageMode = .private
        let texture = try XCTUnwrap(device.makeTexture(descriptor: textureDesc))

        var rects: [RectInstance] = []
        for tick in 0..<5 {
            rects.append(RectInstance(
                rect: SIMD4<Float>(42, 40 + Float(tick) * 70, 840, 1),
                color: SIMD4<Float>(0.93, 0.93, 0.95, 1),
                params: SIMD4<Float>(0, 0, 0, 0)
            ))
        }
        rects.append(RectInstance(
            rect: SIMD4<Float>(120, 20, 90, 450),
            color: SIMD4<Float>(0.94, 0.93, 1, 0.72),
            params: SIMD4<Float>(0, 0, 4, 0)
        ))
        let rectBuffer = try XCTUnwrap(device.makeBuffer(
            bytes: rects,
            length: rects.count * MemoryLayout<RectInstance>.stride,
            options: .storageModeShared
        ))

        var bars: [BarInstance] = []
        for index in 0..<90 {
            let h = Float(20 + (index * 37) % 360)
            bars.append(BarInstance(
                rect: SIMD4<Float>(46 + Float(index) * 9.3, 480 - h, 7, h),
                topColor: SIMD4<Float>(0.41, 0.27, 0.90, 1),
                bottomColor: SIMD4<Float>(0.61, 0.52, 0.96, 0.92),
                params: SIMD4<Float>(4, index == 10 ? 1 : 0.8, index == 10 ? 1 : 0, 0)
            ))
        }
        let barBuffer = try XCTUnwrap(device.makeBuffer(
            bytes: bars,
            length: bars.count * MemoryLayout<BarInstance>.stride,
            options: .storageModeShared
        ))

        var segments: [DonutSegment] = []
        let segmentCount = 12
        for index in 0..<segmentCount {
            let start = Float(index) / Float(segmentCount) * (2 * .pi)
            let end = Float(index + 1) / Float(segmentCount) * (2 * .pi)
            segments.append(DonutSegment(
                color: SIMD4<Float>(Float(index) / 12, 0.4, 0.8 - Float(index) / 24, index == 3 ? 0.25 : 1),
                angles: SIMD4<Float>(start, end, 3.5, 0)
            ))
        }
        let segmentBuffer = try XCTUnwrap(device.makeBuffer(
            bytes: segments,
            length: segments.count * MemoryLayout<DonutSegment>.stride,
            options: .storageModeShared
        ))

        var chartUniforms = ChartUniforms(viewportSize: SIMD2<Float>(Float(width), Float(height)))
        let rectInstanceCount = rects.count
        let barInstanceCount = bars.count
        var donutUniforms = DonutUniforms(
            viewportSize: SIMD2<Float>(Float(width), Float(height)),
            center: SIMD2<Float>(Float(width) * 0.5, Float(height) * 0.5),
            innerRadius: 70,
            outerRadius: 205,
            segmentCount: UInt32(segmentCount),
            gapPixels: 3
        )

        func makePass() -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
            return pass
        }

        func renderBars() throws {
            let commandBuffer = try XCTUnwrap(engine.commandQueue.makeCommandBuffer())
            let encoder = try XCTUnwrap(commandBuffer.makeRenderCommandEncoder(descriptor: makePass()))
            encoder.setRenderPipelineState(engine.rectPipeline)
            encoder.setVertexBytes(&chartUniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(rectBuffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: rectInstanceCount)
            encoder.setRenderPipelineState(engine.barPipeline)
            encoder.setVertexBytes(&chartUniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
            encoder.setVertexBuffer(barBuffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: barInstanceCount)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(commandBuffer.status, .completed)
        }

        func renderDonut() throws {
            let commandBuffer = try XCTUnwrap(engine.commandQueue.makeCommandBuffer())
            let encoder = try XCTUnwrap(commandBuffer.makeRenderCommandEncoder(descriptor: makePass()))
            encoder.setRenderPipelineState(engine.donutPipeline)
            encoder.setVertexBytes(&donutUniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&donutUniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
            encoder.setFragmentBuffer(segmentBuffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(commandBuffer.status, .completed)
        }

        func measure(isDonut: Bool, _ body: () throws -> Void) rethrows -> (cpuMs: Double, gpuMs: Double) {
            for _ in 0..<80 { try body() }
            var cpu: [Double] = []
            var gpu: [Double] = []
            for _ in 0..<60 {
                let start = CACurrentMediaTime()
                try body()
                cpu.append((CACurrentMediaTime() - start) * 1000)
            }
            for _ in 0..<60 {
                let commandBuffer = engine.commandQueue.makeCommandBuffer()!
                let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: makePass())!
                if isDonut {
                    encoder.setRenderPipelineState(engine.donutPipeline)
                    encoder.setVertexBytes(&donutUniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
                    encoder.setFragmentBytes(&donutUniforms, length: MemoryLayout<DonutUniforms>.stride, index: 0)
                    encoder.setFragmentBuffer(segmentBuffer, offset: 0, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                } else {
                    encoder.setRenderPipelineState(engine.rectPipeline)
                    encoder.setVertexBytes(&chartUniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
                    encoder.setVertexBuffer(rectBuffer, offset: 0, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: rectInstanceCount)
                    encoder.setRenderPipelineState(engine.barPipeline)
                    encoder.setVertexBytes(&chartUniforms, length: MemoryLayout<ChartUniforms>.stride, index: 0)
                    encoder.setVertexBuffer(barBuffer, offset: 0, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: barInstanceCount)
                }
                encoder.endEncoding()
                commandBuffer.commit()
                commandBuffer.waitUntilCompleted()
                gpu.append((commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000)
            }
            return (median(cpu), median(gpu))
        }

        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return sorted[sorted.count / 2]
        }

        let barMetrics = try measure(isDonut: false, renderBars)
        let donutMetrics = try measure(isDonut: true, renderDonut)

        // Measure upload/encode cost of one chart frame with a persistent shared buffer.
        let uploadBuffer = try XCTUnwrap(device.makeBuffer(
            length: bars.count * MemoryLayout<BarInstance>.stride,
            options: .storageModeShared
        ))
        let uploadStart = CACurrentMediaTime()
        for _ in 0..<200 {
            bars.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress { memcpy(uploadBuffer.contents(), base, ptr.count) }
            }
        }
        let uploadMs = (CACurrentMediaTime() - uploadStart) * 1000

        print(String(
            format: "[bench] offscreen bars cpuSubmit=%.4fms gpu=%.4fms | donut cpuSubmit=%.4fms gpu=%.4fms | upload90Bars=%.4fms/200",
            barMetrics.cpuMs, barMetrics.gpuMs,
            donutMetrics.cpuMs, donutMetrics.gpuMs,
            uploadMs
        ))
        XCTAssertGreaterThan(barMetrics.gpuMs, 0)
        XCTAssertGreaterThan(donutMetrics.gpuMs, 0)
    }
}
