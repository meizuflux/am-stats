import Foundation
import Metal
import simd

// MARK: - Physical Calendar Journal GPU structs (matching ChartShaders.metal)

struct CalendarDayFlags {
    static let inRange: UInt32     = 1 << 0
    static let focused: UInt32     = 1 << 3
    static let gapStretch: UInt32  = 1 << 4
    static let peakDay: UInt32     = 1 << 5
    static let dimmed: UInt32      = 1 << 6
    static let weekend: UInt32     = 1 << 7
    static let inQuietBand: UInt32 = 1 << 8
}

struct CalendarUniforms {
    var viewportSize: SIMD2<Float>
    var scrollOffset: SIMD2<Float>
    var pointerDocPos: SIMD2<Float>
    var pointerActive: Float
    var shimmerPhase: Float
    var scrollVelocity: Float
    var timeSeconds: Float
    var reducedMotion: Float
    var _pad: Float = 0
    var ramp0: SIMD4<Float>        // rgb + stop position in w
    var ramp1: SIMD4<Float>
    var ramp2: SIMD4<Float>
    var ramp3: SIMD4<Float>
    var ramp4: SIMD4<Float>
    var emptyWeekday: SIMD4<Float> // rgb + alpha
    var emptyWeekend: SIMD4<Float> // rgb + alpha
}

struct CalendarDayInstance {
    var rect: SIMD4<Float>    // x, y, width, height in document-space logical points
    var metrics: SIMD4<Float> // x = rawIntensity, y = logPercentile, z = cornerRadius, w = flags
    var colors: SIMD4<Float>  // xyz = accent RGB, w = hoverBlend
    var extra: SIMD4<Float>   // x = selectionBlend, y = shimmerAmount, z = gapHatchPhase, w = seed
}

struct CalendarGapInstance {
    var rect: SIMD4<Float>    // x, y, width, height in document-space logical points
    var color: SIMD4<Float>   // straight sRGB RGBA
    var params: SIMD4<Float>  // x = tickSpacing, y = tickWidth, z = cornerRadius, w = softEdgeFade
}

struct CalendarStreakUniforms {
    var viewportSize: SIMD2<Float>
    var velocity: Float
    var reducedMotion: Float
}

/// Uniforms for the 6-phase Liquid Glass crimson import hero shader (matching ChartShaders.metal).
struct ImportHeroUniforms {
    var viewportSize: SIMD2<Float>
    var time: Float
    var phase: Float          // 0.0...5.0 smoothly damped
    var stageProgress: Float  // 0.0...1.0 within current phase
    var failed: Float         // 0 or 1
    var intensity: Float      // 0...1 visual energy
    var reducedMotion: Float  // 0 or 1
    var welcomeTime: Float = 0
    var dashboardReveal: Float = 0
}

/// Shared Metal GPU context (single device, queue, library, and pipelines) to minimize memory and startup overhead.
@MainActor
final class MetalChartEngine {
    static let shared: MetalChartEngine? = MetalChartEngine()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let librarySourceKind: String
    let importPipeline: MTLRenderPipelineState?
    let calendarDayPipeline: MTLRenderPipelineState?
    let calendarGapPipeline: MTLRenderPipelineState?
    let calendarStreakPipeline: MTLRenderPipelineState?

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            return nil
        }

        guard let (library, sourceKind) = Self.loadLibrary(device: device) else {
            return nil
        }

        func makePremultipliedPipeline(
            vertex: MTLFunction,
            fragment: MTLFunction,
            label: String
        ) -> MTLRenderPipelineState? {
            let desc = MTLRenderPipelineDescriptor()
            desc.label = label
            desc.vertexFunction = vertex
            desc.fragmentFunction = fragment
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].rgbBlendOperation = .add
            desc.colorAttachments[0].alphaBlendOperation = .add
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: desc)
        }

        if let vertex = library.makeFunction(name: "importVertex"),
           let fragment = library.makeFunction(name: "importFragment") {
            importPipeline = makePremultipliedPipeline(vertex: vertex, fragment: fragment, label: "ImportFlow")
        } else {
            importPipeline = nil
        }
        if let vertex = library.makeFunction(name: "calendarDayVertex"),
           let fragment = library.makeFunction(name: "calendarDayFragment") {
            calendarDayPipeline = makePremultipliedPipeline(vertex: vertex, fragment: fragment, label: "CalendarDayPipeline")
        } else {
            calendarDayPipeline = nil
        }
        if let vertex = library.makeFunction(name: "calendarGapVertex"),
           let fragment = library.makeFunction(name: "calendarGapFragment") {
            calendarGapPipeline = makePremultipliedPipeline(vertex: vertex, fragment: fragment, label: "CalendarGapPipeline")
        } else {
            calendarGapPipeline = nil
        }
        if let vertex = library.makeFunction(name: "calendarStreakVertex"),
           let fragment = library.makeFunction(name: "calendarStreakFragment") {
            calendarStreakPipeline = makePremultipliedPipeline(vertex: vertex, fragment: fragment, label: "CalendarStreakPipeline")
        } else {
            calendarStreakPipeline = nil
        }
        self.device = device
        self.commandQueue = queue
        self.librarySourceKind = sourceKind
    }

    private static func loadLibrary(device: MTLDevice) -> (MTLLibrary, String)? {
        // 1. Prefer precompiled default.metallib in app bundle Resources (instant startup, no compiler XPC).
        if let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
           let lib = try? device.makeLibrary(URL: url) {
            return (lib, "precompiled-metallib")
        }

        // 2. Fallback: compile ChartShaders.metal bundled in app Resources or SwiftPM resource bundle.
        let candidateURLs: [URL?] = [
            Bundle.main.url(forResource: "ChartShaders", withExtension: "metal"),
            Bundle.main.resourceURL
                .map { $0.appendingPathComponent("ListeningHistory_ListeningHistory.bundle") }
                .flatMap { Bundle(url: $0)?.url(forResource: "ChartShaders", withExtension: "metal") },
            Bundle.module.url(forResource: "ChartShaders", withExtension: "metal")
        ]

        for case let url? in candidateURLs {
            if let source = try? String(contentsOf: url, encoding: .utf8) {
                let options = MTLCompileOptions()
                if #available(macOS 15.0, *) {
                    options.mathMode = .fast
                }
                if let lib = try? device.makeLibrary(source: source, options: options) {
                    return (lib, "runtime-compiled-metal")
                }
            }
        }

        return nil
    }
}
