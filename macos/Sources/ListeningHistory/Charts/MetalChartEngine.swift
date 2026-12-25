import Foundation
import Metal
import simd

struct ChartUniforms {
    var viewportSize: SIMD2<Float>
    var _pad: SIMD2<Float> = .zero
}

struct RectInstance {
    var rect: SIMD4<Float>
    var color: SIMD4<Float>
    var params: SIMD4<Float> // x = dashPeriod, y = dashLength, z = cornerRadius, w = mode (0=solid, 1=dashed)
}

struct BarInstance {
    var rect: SIMD4<Float>
    var topColor: SIMD4<Float>
    var bottomColor: SIMD4<Float>
    var params: SIMD4<Float> // x = topRadius, y = alpha, z = isHovered, w = unused
}

struct DonutSegment {
    var color: SIMD4<Float>
    var angles: SIMD4<Float> // x = startRad, y = endRad, z = cornerRadius, w = unused
    var basis: SIMD4<Float>  // x = cos(mid), y = sin(mid), z = sin(halfSpan), w = cos(halfSpan)

    init(color: SIMD4<Float>, angles: SIMD4<Float>) {
        self.color = color
        self.angles = angles
        let midAngle = 0.5 * (angles.x + angles.y)
        let halfSpan = 0.5 * (angles.y - angles.x)
        self.basis = SIMD4<Float>(cos(midAngle), sin(midAngle), sin(halfSpan), cos(halfSpan))
    }
}

struct DonutUniforms {
    var viewportSize: SIMD2<Float>
    var center: SIMD2<Float>
    var innerRadius: Float
    var outerRadius: Float
    var segmentCount: UInt32
    var gapPixels: Float
}

/// One alluvial flow ribbon (start/end nodes, share-derived half thicknesses,
/// straight sRGB endpoints and alpha/highlight params). 64 bytes, float4 packed.
struct RibbonInstance {
    var p0: SIMD4<Float>
    var p1: SIMD4<Float>
    var colorA: SIMD4<Float>
    var colorB: SIMD4<Float>
    var params: SIMD4<Float>
}

/// Shared Metal GPU context (single device, queue, library, and pipelines) to minimize memory and startup overhead.
@MainActor
final class MetalChartEngine {
    static let shared: MetalChartEngine? = MetalChartEngine()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let librarySourceKind: String
    let rectPipeline: MTLRenderPipelineState
    let barPipeline: MTLRenderPipelineState
    let donutPipeline: MTLRenderPipelineState
    let importPipeline: MTLRenderPipelineState?
    let contourPipeline: MTLRenderPipelineState?
    let ribbonPipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            return nil
        }

        guard let (library, sourceKind) = Self.loadLibrary(device: device) else {
            return nil
        }

        guard let rectVert = library.makeFunction(name: "rectVertex"),
              let rectFrag = library.makeFunction(name: "rectFragment"),
              let barVert = library.makeFunction(name: "barVertex"),
              let barFrag = library.makeFunction(name: "barFragment"),
              let donutVert = library.makeFunction(name: "donutVertex"),
              let donutFrag = library.makeFunction(name: "donutFragment"),
              let ribbonVert = library.makeFunction(name: "ribbonVertex"),
              let ribbonFrag = library.makeFunction(name: "ribbonFragment") else {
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

        guard let rectPipe = makePremultipliedPipeline(vertex: rectVert, fragment: rectFrag, label: "ChartRectPipeline"),
              let barPipe = makePremultipliedPipeline(vertex: barVert, fragment: barFrag, label: "ChartBarPipeline"),
              let donutPipe = makePremultipliedPipeline(vertex: donutVert, fragment: donutFrag, label: "ChartDonutPipeline"),
              let ribbonPipe = makePremultipliedPipeline(vertex: ribbonVert, fragment: ribbonFrag, label: "InsightRibbonPipeline") else {
            return nil
        }

        if let vertex = library.makeFunction(name: "importVertex"),
           let fragment = library.makeFunction(name: "importFragment") {
            importPipeline = makePremultipliedPipeline(vertex: vertex, fragment: fragment, label: "ImportFlow")
        } else {
            importPipeline = nil
        }
        if let vertex = library.makeFunction(name: "contourVertex"),
           let fragment = library.makeFunction(name: "contourFragment") {
            contourPipeline = makePremultipliedPipeline(vertex: vertex, fragment: fragment, label: "ListeningContours")
        } else {
            contourPipeline = nil
        }
        self.device = device
        self.commandQueue = queue
        self.librarySourceKind = sourceKind
        self.rectPipeline = rectPipe
        self.barPipeline = barPipe
        self.donutPipeline = donutPipe
        self.ribbonPipeline = ribbonPipe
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
