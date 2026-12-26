#include <metal_stdlib>
using namespace metal;

struct ChartUniforms {
    float2 viewportSize;
    float2 _pad;
};

struct RectInstance {
    float4 rect;   // x, y, width, height in top-left logical points
    float4 color;  // straight sRGB RGBA
    float4 params; // x = dashPeriod, y = dashLength, z = cornerRadius, w = mode (0=solid, 1=dashed H-line)
};

struct BarInstance {
    float4 rect;        // x, y, width, height in top-left logical points
    float4 topColor;    // straight sRGB RGBA
    float4 bottomColor; // straight sRGB RGBA
    float4 params;      // x = topRadius, y = alpha, z = isHovered, w = unused
};

struct DonutSegment {
    float4 color;  // straight sRGB RGBA
    float4 angles; // x = startRad, y = endRad (clockwise from 12 o'clock), z = cornerRadius, w = unused
    float4 basis;  // x = cos(mid), y = sin(mid), z = sin(halfSpan), w = cos(halfSpan)
};

struct DonutUniforms {
    float2 viewportSize;
    float2 center;
    float innerRadius;
    float outerRadius;
    uint segmentCount;
    float gapPixels;
};

constant float2 kQuadCorners[4] = {
    float2(0.0, 0.0),
    float2(1.0, 0.0),
    float2(0.0, 1.0),
    float2(1.0, 1.0)
};

static inline float2 toClipSpace(float2 logicalPos, float2 viewportSize) {
    float2 ndc = (logicalPos / max(viewportSize, float2(1.0))) * 2.0 - 1.0;
    return float2(ndc.x, -ndc.y);
}

// MARK: - Solid / Dashed Rects (Gridlines, Axes, Hover Band, Dashed Average Rule)

struct RectVarying {
    float4 position [[position]];
    float2 localPos;
    float2 size;
    float4 color;
    float4 params;
};

vertex RectVarying rectVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant ChartUniforms& uniforms [[buffer(0)]],
    constant RectInstance* instances [[buffer(1)]]
) {
    RectInstance inst = instances[instanceID];
    float2 corner = kQuadCorners[vertexID];
    float pad = 1.0;
    float2 expandedOrigin = inst.rect.xy - pad;
    float2 expandedSize = inst.rect.zw + pad * 2.0;
    float2 worldPos = expandedOrigin + corner * expandedSize;

    RectVarying out;
    out.position = float4(toClipSpace(worldPos, uniforms.viewportSize), 0.0, 1.0);
    out.localPos = worldPos - inst.rect.xy;
    out.size = inst.rect.zw;
    out.color = inst.color;
    out.params = inst.params;
    return out;
}

static inline float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

fragment float4 rectFragment(RectVarying in [[stage_in]]) {
    float2 halfSize = in.size * 0.5;
    float2 p = in.localPos - halfSize;
    float aa = max(fwidth(p.x) * 0.6, 0.5);

    if (in.params.w > 0.5) {
        // Horizontal dashed reference line with crisp caps
        float period = max(in.params.x, 1.0);
        float dashLen = max(in.params.y, 0.5);
        float xInPeriod = fmod(max(in.localPos.x, 0.0), period);
        float dDash = max(abs(xInPeriod - dashLen * 0.5) - dashLen * 0.5, abs(p.y) - halfSize.y);
        float cov = 1.0 - smoothstep(-aa, aa, dDash);
        // Clip to horizontal bounds
        float hClip = 1.0 - smoothstep(-aa, aa, abs(p.x) - halfSize.x);
        float alpha = in.color.a * cov * hClip;
        if (alpha < 0.002) discard_fragment();
        return float4(in.color.rgb * alpha, alpha);
    }

    float r = min(in.params.z, min(halfSize.x, halfSize.y));
    float dist = sdRoundBox(p, halfSize, r);
    float aaDist = max(fwidth(dist) * 0.65, 0.45);
    float cov = 1.0 - smoothstep(-aaDist, aaDist, dist);
    float alpha = in.color.a * cov;
    if (alpha < 0.002) discard_fragment();
    return float4(in.color.rgb * alpha, alpha);
}

// MARK: - Instanced Daily Listening Bars (Rounded Top Corners SDF + Vertical Gradient)

struct BarVarying {
    float4 position [[position]];
    float2 localPos;
    float2 size;
    float4 topColor;
    float4 bottomColor;
    float4 params;
};

vertex BarVarying barVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant ChartUniforms& uniforms [[buffer(0)]],
    constant BarInstance* instances [[buffer(1)]]
) {
    BarInstance inst = instances[instanceID];
    float2 corner = kQuadCorners[vertexID];
    float pad = 1.0;
    float2 expandedOrigin = inst.rect.xy - pad;
    float2 expandedSize = inst.rect.zw + pad * 2.0;
    float2 worldPos = expandedOrigin + corner * expandedSize;

    BarVarying out;
    out.position = float4(toClipSpace(worldPos, uniforms.viewportSize), 0.0, 1.0);
    out.localPos = worldPos - inst.rect.xy;
    out.size = inst.rect.zw;
    out.topColor = inst.topColor;
    out.bottomColor = inst.bottomColor;
    out.params = inst.params;
    return out;
}

static inline float sdTopRoundedBox(float2 p, float2 halfSize, float topRadius) {
    float r = (p.y < 0.0) ? topRadius : 0.0;
    float2 q = abs(p) - halfSize + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

fragment float4 barFragment(BarVarying in [[stage_in]]) {
    float2 halfSize = in.size * 0.5;
    float2 p = in.localPos - halfSize;
    float clampedRadius = min(in.params.x, min(halfSize.x, in.size.y));

    float dist = sdTopRoundedBox(p, halfSize, clampedRadius);
    float aa = max(fwidth(dist) * 0.65, 0.45);
    float coverage = 1.0 - smoothstep(-aa, aa, dist);
    if (coverage < 0.002) discard_fragment();

    float t = clamp(in.localPos.y / max(in.size.y, 1.0), 0.0, 1.0);
    float3 rgb = mix(in.topColor.rgb, in.bottomColor.rgb, t);

    // Subtle crisp top highlight on hovered bar
    if (in.params.z > 0.5 && in.localPos.y < 2.2) {
        rgb = mix(rgb, float3(1.0), 0.14 * (1.0 - smoothstep(0.0, 2.2, in.localPos.y)));
    }

    float baseAlpha = mix(in.topColor.a, in.bottomColor.a, t) * in.params.y;
    float alpha = baseAlpha * coverage;
    return float4(rgb * alpha, alpha);
}

// MARK: - Analytical SDF Genre Donut Chart

struct DonutVarying {
    float4 position [[position]];
    float2 logicalPos;
};

vertex DonutVarying donutVertex(
    uint vertexID [[vertex_id]],
    constant DonutUniforms& uniforms [[buffer(0)]]
) {
    float2 corner = kQuadCorners[vertexID];
    float2 pos = corner * uniforms.viewportSize;
    DonutVarying out;
    out.position = float4(toClipSpace(pos, uniforms.viewportSize), 0.0, 1.0);
    out.logicalPos = pos;
    return out;
}

static inline float sdSectorRounded(
    float2 rel,
    float innerR,
    float outerR,
    float4 angles,
    float4 basis,
    float halfGapPx,
    float cornerR
) {
    const float kTwoPi = 6.28318530718;
    float span = angles.y - angles.x;
    if (span >= kTwoPi - 0.002) {
        float r = length(rel);
        float midR = 0.5 * (innerR + outerR);
        float halfT = 0.5 * (outerR - innerR);
        return abs(r - midR) - halfT;
    }

    // Rotate into sector-local space where +Y (12 o'clock) maps to angle 0, clockwise positive.
    // Standard clockwise-from-top coords: x = sin(a), y = cos(a) (flipping screen Y).
    float halfSpan = 0.5 * span;
    float c = basis.x;
    float s = basis.y;
    float2 oriented = float2(rel.x, -rel.y);
    float2 p = float2(oriented.x * c - oriented.y * s, oriented.x * s + oriented.y * c);
    p.x = abs(p.x);

    float r = length(p);
    float midR = 0.5 * (innerR + outerR);
    float halfT = 0.5 * (outerR - innerR);
    float dRing = abs(r - midR) - halfT;

    // Parallel half-plane along the radial edge, shifted inward by halfGapPx for uniform pixel gap.
    float sinH = basis.z;
    float cosH = basis.w;
    float2 edgeNormal = float2(cosH, -sinH); // points outward from sector interior
    float dEdge = dot(p, edgeNormal) + halfGapPx;

    // Clamp corner rounding cleanly when segment is narrow
    float maxCorner = max(0.0, min(halfT - 0.5, midR * halfSpan - halfGapPx - 0.5));
    float cr = clamp(cornerR, 0.0, maxCorner);

    if (cr > 0.01) {
        float2 q = float2(dRing + cr, dEdge + cr);
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - cr;
    }
    return max(dRing, dEdge);
}

fragment float4 donutFragment(
    DonutVarying in [[stage_in]],
    constant DonutUniforms& uniforms [[buffer(0)]],
    constant DonutSegment* segments [[buffer(1)]]
) {
    float2 rel = in.logicalPos - uniforms.center;
    float r = length(rel);
    float aa = max(fwidth(r) * 0.7, 0.45);

    // Quick reject outside annulus bounds
    if (r < uniforms.innerRadius - 2.0 || r > uniforms.outerRadius + 2.0) {
        discard_fragment();
    }

    float halfGap = uniforms.segmentCount > 1 ? uniforms.gapPixels * 0.5 : 0.0;
    float4 accum = float4(0.0);

    for (uint i = 0; i < uniforms.segmentCount; ++i) {
        DonutSegment seg = segments[i];
        float d = sdSectorRounded(
            rel,
            uniforms.innerRadius,
            uniforms.outerRadius,
            seg.angles,
            seg.basis,
            halfGap,
            seg.angles.z
        );
        float cov = 1.0 - smoothstep(-aa, aa, d);
        if (cov > 0.001) {
            float a = seg.color.a * cov;
            accum = float4(seg.color.rgb * a, a) + accum * (1.0 - a);
        }
    }

    if (accum.a < 0.002) discard_fragment();
    return accum;
}

// MARK: - Insight Flow Ribbons (Alluvial artist movers)

struct RibbonInstance {
    float4 p0;      // start x, y, half thickness left, half thickness right
    float4 p1;      // end x, y, reserved, reserved
    float4 colorA;  // source color RGBA (straight)
    float4 colorB;  // destination color RGBA (straight)
    float4 params;  // x = alpha, y = highlight 0..1, z/w reserved
};

struct RibbonVarying {
    float4 position [[position]];
    float across;
    float halfT;
    float t;
    float4 colorA;
    float4 colorB;
    float4 params;
};

vertex RibbonVarying ribbonVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant ChartUniforms& uniforms [[buffer(0)]],
    constant RibbonInstance* instances [[buffer(1)]]
) {
    const uint segments = 40;
    RibbonInstance inst = instances[instanceID];
    uint seg = min(vertexID / 2, segments);
    float t = float(seg) / float(segments);
    float2 p0 = inst.p0.xy;
    float2 p1 = inst.p1.xy;
    float dx = p1.x - p0.x;
    float2 c0 = float2(p0.x + dx * 0.55, p0.y);
    float2 c1 = float2(p1.x - dx * 0.55, p1.y);
    float u = 1.0 - t;
    float2 center = u * u * u * p0 + 3.0 * u * u * t * c0 + 3.0 * u * t * t * c1 + t * t * t * p1;
    float2 deriv = 3.0 * u * u * (c0 - p0) + 6.0 * u * t * (c1 - c0) + 3.0 * t * t * (p1 - c1);
    float2 tangent = normalize(deriv + float2(0.0001, 0.0));
    float2 normal = float2(-tangent.y, tangent.x);
    float halfT = max(0.0, mix(inst.p0.z, inst.p0.w, t));
    float side = (vertexID & 1u) == 0u ? -1.0 : 1.0;
    float pad = 1.25;
    float2 pos = center + normal * side * (halfT + pad);

    RibbonVarying out;
    out.position = float4(toClipSpace(pos, uniforms.viewportSize), 0.0, 1.0);
    out.across = side * (halfT + pad);
    out.halfT = halfT;
    out.t = t;
    out.colorA = inst.colorA;
    out.colorB = inst.colorB;
    out.params = inst.params;
    return out;
}

fragment float4 ribbonFragment(RibbonVarying in [[stage_in]]) {
    float dist = abs(in.across) - in.halfT;
    float aa = max(fwidth(in.across) * 0.75, 0.5);
    float cov = 1.0 - smoothstep(-aa, aa, dist);
    if (cov < 0.002) discard_fragment();
    float3 rgb = mix(in.colorA.rgb, in.colorB.rgb, clamp(in.t, 0.0, 1.0));
    // Soft centerline sheen keeps translucent ribbons crisp on graphite.
    float sheen = 1.0 - smoothstep(0.0, max(in.halfT, 0.5), abs(in.across));
    rgb += 0.07 * sheen;
    float highlight = clamp(in.params.y, 0.0, 1.0);
    rgb += 0.10 * highlight;
    float alpha = in.params.x * cov;
    alpha = min(alpha, 1.0);
    return float4(rgb * alpha, alpha);
}

struct ContourPoint {
    float4 position [[position]];
    float2 uv;
};

vertex ContourPoint contourVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
}

fragment float4 contourFragment(ContourPoint in [[stage_in]],
                                constant float *samples [[buffer(0)]],
                                constant float4 *ramp [[buffer(1)]]) {
    // Samples sit at hour/month centers. Midnight wraps, January and December clamp.
    float2 p = in.uv * float2(24, 12) - 0.5;
    int2 cell = int2(floor(p));
    int x = (cell.x + 24) % 24, next = (x + 1) % 24;
    int a = clamp(cell.y, 0, 11) * 24, b = clamp(cell.y + 1, 0, 11) * 24;
    float2 f = fract(p);
    float value = mix(mix(samples[a+x], samples[a+next], f.x),
                      mix(samples[b+x], samples[b+next], f.x), f.y);
    float t = sqrt(saturate(value));
    float3 ink = ramp[0].rgb;
    for (int i = 1; i < 5; ++i) {
        ink = mix(ink, ramp[i].rgb, saturate((t-ramp[i-1].w)/(ramp[i].w-ramp[i-1].w)));
    }
    // Isolines at each tenth of peak duration, with screen-space antialiasing.
    float level = value * 10;
    float nearest = round(level);
    float width = max(fwidth(level), 0.0001);
    float line = 1 - smoothstep(0.25, 1.35, abs(level-nearest)/width);
    if (nearest > 0 && nearest < 10) ink = mix(ink, float3(1), line * 0.40);
    return float4(ink, 1);
}

// MARK: - 6-Phase Liquid Glass Import Hero (Crimson / Obsidian Analytical SDF)
// Purely decorative accompaniment synchronized to ImportPhase (0..5).
// Never depends on or reveals any user listening data or identifiers.

struct ImportHeroUniforms {
    float2 viewportSize;  // logical points
    float time;           // elapsed animation seconds
    float phase;          // 0.0..5.0 smoothly damped (select, prepare, read, merge, build, ready)
    float stageProgress;  // 0.0..1.0 within current phase
    float failed;         // 0.0 normal, 1.0 failed tint & calm motion
    float intensity;      // 0.0..1.0 overall visual energy
    float reducedMotion;  // 0.0 animated, 1.0 static
};

struct ImportHeroVarying {
    float4 position [[position]];
    float2 logicalPos;
};

// Shared constant tables for the 6-phase import hero shader (program scope matches MSL rules).
constant float kImportWaveBaseHalfH[5] = { 0.23, 0.40, 0.56, 0.39, 0.21 };
constant float2 kImportPrepareTilePos[12] = {
    float2(0.92, -0.34), float2(1.24, -0.46), float2(1.58, -0.28), float2(1.94, -0.40),
    float2(0.84,  0.04), float2(1.18, -0.06), float2(1.52,  0.12), float2(1.88, -0.04),
    float2(1.02,  0.40), float2(1.38,  0.34), float2(1.74,  0.44), float2(2.14,  0.18)
};
constant float kImportMergeClusterX[3] = { -1.42, 0.0, 1.42 };
constant float kImportMergeClusterScale[3] = { 0.84, 1.0, 0.84 };
constant float kImportSparklineKnots[8] = { 0.34, 0.20, 0.30, -0.02, 0.10, -0.32, -0.14, -0.38 };
constant float kImportSparklineNodeT[5] = { 0.14, 0.43, 0.71, 0.86, 1.0 };

static inline float ihHash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float ihSdSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a;
    float2 ba = b - a;
    float h = saturate(dot(pa, ba) / max(dot(ba, ba), 0.00001));
    return length(pa - ba * h);
}

static inline float ihPhaseWeight(float phase, float index) {
    float x = saturate(1.0 - abs(phase - index));
    return x * x * (3.0 - 2.0 * x);
}

static inline float3 ihHeatColor(float t, float3 core, float3 soft, float3 peak) {
    float3 low = float3(0.290, 0.098, 0.157);   // #4A1928 deep burgundy
    float3 mid = float3(0.435, 0.125, 0.216);   // #6F2037 rich burgundy
    float u = saturate(t);
    if (u < 0.35) {
        return mix(low, mid, u / 0.35);
    } else if (u < 0.72) {
        return mix(mid, core, (u - 0.35) / 0.37);
    } else if (u < 0.90) {
        return mix(core, soft, (u - 0.72) / 0.18);
    }
    return mix(soft, peak, (u - 0.90) / 0.10);
}

static inline float4 ihCompositeOver(float4 dst, float3 rgb, float alpha) {
    float a = saturate(alpha);
    return float4(rgb * a + dst.rgb * (1.0 - a), a + dst.a * (1.0 - a));
}

// 5-bar crimson waveform capsule emblem centered at `center`.
static inline float4 ihRenderWaveform(
    float2 p,
    float2 center,
    float scale,
    float time,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak,
    bool showMedallion
) {
    float4 outCol = float4(0.0);
    float2 q = (p - center) / max(scale, 0.001);

    // Ambient crimson halo behind the waveform.
    float haloR = length(q);
    float breathe = 1.0 + 0.08 * sin(time * 2.0) * motion;
    float halo = exp(-haloR * haloR * 1.45) * 0.26 * breathe;
    outCol = ihCompositeOver(outCol, core, halo);

    if (showMedallion) {
        float medR = 0.84;
        float medDist = haloR - medR;
        float discCov = 1.0 - smoothstep(-aa, aa, medDist);
        float3 glassFill = mix(float3(0.115, 0.095, 0.108), float3(0.165, 0.115, 0.135), saturate(0.5 - q.y * 0.55));
        outCol = ihCompositeOver(outCol, glassFill, discCov * 0.62);

        float rim = 1.0 - smoothstep(0.0, 0.022 + aa, abs(medDist));
        float topSheen = saturate(0.35 - q.y * 0.85);
        float3 rimCol = mix(soft, float3(1.0, 0.93, 0.95), topSheen * 0.55);
        outCol = ihCompositeOver(outCol, rimCol, rim * (0.14 + 0.22 * topSheen));
    }

    float barSpacing = 0.185;
    float barHalfW = 0.056;
    float glowAccum = 0.0;
    float barCov = 0.0;
    float barTopGrad = 0.0;
    float barHighlight = 0.0;

    for (int i = 0; i < 5; ++i) {
        float fi = float(i) - 2.0;
        float bx = fi * barSpacing;
        float wave = sin(time * 2.8 - fi * 0.82) * 0.085 * motion
                   + cos(time * 1.7 + fi * 1.15) * 0.030 * motion;
        float hh = max(0.10, kImportWaveBaseHalfH[i] + wave * (1.0 - 0.12 * abs(fi)));
        float d = sdRoundBox(q - float2(bx, 0.0), float2(barHalfW, hh), barHalfW);
        float glow = exp(-max(d, 0.0) * 6.5) * (0.18 + 0.05 * (1.0 - abs(fi) * 0.4));
        glowAccum = max(glowAccum, glow);
        float c = 1.0 - smoothstep(-aa, aa, d);
        if (c > barCov) {
            barCov = c;
            barTopGrad = saturate(0.5 - q.y / max(hh * 2.0, 0.01));
            barHighlight = 1.0 - smoothstep(0.0, 0.04, abs(fi));
        }
    }

    outCol = ihCompositeOver(outCol, core, glowAccum);
    if (barCov > 0.002) {
        float3 barRGB = mix(core, soft, barTopGrad * 0.85);
        float tipPow = barTopGrad * barTopGrad;
        barRGB = mix(barRGB, peak, tipPow * (0.45 + 0.25 * barHighlight));
        outCol = ihCompositeOver(outCol, barRGB, barCov);
    }
    return outCol;
}

// Evaluates a rounded-cell grid in O(1) without clipping seams.
static inline void ihEvalGrid(
    float2 p,
    float2 gridCenter,
    float2 cellCount,
    float2 pitch,
    float2 halfCell,
    float cornerR,
    thread float2& cellIdx,
    thread float& dist,
    thread float& inGridMask
) {
    float2 totalSize = cellCount * pitch;
    float2 gridMin = gridCenter - totalSize * 0.5;
    float2 rel = p - gridMin;
    float2 rawIdx = floor(rel / pitch);
    cellIdx = clamp(rawIdx, float2(0.0), cellCount - 1.0);
    float2 cellCenter = gridMin + (cellIdx + 0.5) * pitch;
    dist = sdRoundBox(p - cellCenter, halfCell, cornerR);
    float plateDist = sdRoundBox(p - gridCenter, totalSize * 0.5, cornerR + 0.04);
    inGridMask = 1.0 - step(0.001, plateDist);
}

// Phase 1: Prepare — waveform left, animated directional arrow center, scattered tiles right.
static inline float4 ihRenderPrepare(
    float2 p,
    float time,
    float progress,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 col = ihRenderWaveform(p, float2(-1.62, 0.0), 0.82, time, motion, aa, core, soft, peak, false);

    // Directional flow rail and animated chevron pulses from waveform to tiles.
    float railD = ihSdSegment(p, float2(-0.84, 0.0), float2(0.46, 0.0));
    float railCov = 1.0 - smoothstep(0.006, 0.016 + aa, railD);
    col = ihCompositeOver(col, soft, railCov * 0.28);

    for (int i = 0; i < 3; ++i) {
        float fi = float(i);
        float travel = motion > 0.01 ? fract(time * 0.58 + fi * 0.3333) : (0.20 + fi * 0.30);
        float cx = mix(-0.76, 0.42, travel);
        float edgeFade = smoothstep(0.0, 0.16, travel) * (1.0 - smoothstep(0.84, 1.0, travel));
        float d1 = ihSdSegment(p, float2(cx - 0.11, -0.11), float2(cx, 0.0));
        float d2 = ihSdSegment(p, float2(cx - 0.11,  0.11), float2(cx, 0.0));
        float chevD = min(d1, d2);
        float glow = exp(-max(chevD, 0.0) * 14.0) * 0.30 * edgeFade;
        float stroke = (1.0 - smoothstep(0.016, 0.028 + aa, chevD)) * (0.45 + 0.55 * edgeFade);
        col = ihCompositeOver(col, core, glow);
        col = ihCompositeOver(col, peak, stroke);
    }

    // Scattered rounded-square listening tiles on the right.
    float haloR = length((p - float2(1.48, 0.0)) * float2(0.9, 1.25));
    col = ihCompositeOver(col, core, exp(-haloR * haloR * 1.4) * 0.16);

    float activeThreshold = 0.25 + 0.75 * saturate(progress);
    for (int i = 0; i < 12; ++i) {
        float fi = float(i);
        float seed = ihHash21(float2(fi * 3.1, 7.7));
        float2 drift = float2(
            sin(time * 1.2 + seed * 6.28) * 0.028,
            cos(time * 1.45 + seed * 9.1) * 0.032
        ) * motion;
        float2 tp = kImportPrepareTilePos[i] + drift;
        float halfS = 0.072 + 0.022 * seed;
        float d = sdRoundBox(p - tp, float2(halfS), 0.026);
        float lit = smoothstep(fi / 12.0 - 0.14, fi / 12.0 + 0.12, activeThreshold);
        float3 tileCol = mix(float3(0.21, 0.14, 0.17), ihHeatColor(0.32 + 0.62 * seed, core, soft, peak), lit);
        float glow = exp(-max(d, 0.0) * 12.0) * 0.20 * lit;
        col = ihCompositeOver(col, core, glow);
        float cov = 1.0 - smoothstep(-aa, aa, d);
        if (cov > 0.002) {
            float rim = 1.0 - smoothstep(0.0, 0.015 + aa, abs(d + 0.006));
            tileCol = mix(tileCol, peak, rim * 0.26 * lit);
            col = ihCompositeOver(col, tileCol, cov * (0.55 + 0.45 * lit));
        }
    }
    return col;
}

// Phase 2: Read — waveform left, traveling particle stream, dense horizontal matrix right.
static inline float4 ihRenderRead(
    float2 p,
    float time,
    float progress,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 col = ihRenderWaveform(p, float2(-2.06, 0.0), 0.74, time, motion, aa, core, soft, peak, false);

    // Curved stream of glowing rounded tiles moving from waveform into matrix.
    for (int i = 0; i < 8; ++i) {
        float fi = float(i);
        float lane = (fi - 3.5) / 3.5;
        float u = motion > 0.01 ? fract(time * 0.85 + fi * 0.125) : (0.14 + fi * 0.105);
        float sx = mix(-1.46, -0.34, u);
        float arc = sin(u * M_PI_F) * lane * 0.34 + sin(u * 5.0 - time * 2.5 + fi) * 0.045 * motion;
        float fade = smoothstep(0.0, 0.14, u) * (1.0 - smoothstep(0.86, 1.0, u));
        float d = sdRoundBox(p - float2(sx, arc), float2(0.046, 0.036), 0.016);
        float glow = exp(-max(d, 0.0) * 14.0) * 0.34 * fade;
        col = ihCompositeOver(col, core, glow);
        float cov = 1.0 - smoothstep(-aa, aa, d);
        col = ihCompositeOver(col, mix(core, peak, 0.45 + 0.4 * fade), cov * (0.45 + 0.55 * fade));
    }

    // Dense 12x5 horizontal listening-record matrix assembling left-to-right.
    float2 matrixCenter = float2(1.06, 0.0);
    float2 colsRows = float2(12.0, 5.0);
    float2 pitch = float2(0.212, 0.212);
    float2 halfCell = float2(0.078, 0.078);
    float plateDist = sdRoundBox(p - matrixCenter, colsRows * pitch * 0.5 + float2(0.11, 0.11), 0.11);
    float plateCov = 1.0 - smoothstep(-aa, aa, plateDist);
    float plateGlow = exp(-max(plateDist, 0.0) * 2.6) * 0.14;
    col = ihCompositeOver(col, core, plateGlow);
    col = ihCompositeOver(col, float3(0.105, 0.095, 0.105), plateCov * 0.76);
    float plateRim = 1.0 - smoothstep(0.0, 0.012 + aa, abs(plateDist));
    col = ihCompositeOver(col, float3(1.0, 0.90, 0.93), plateRim * 0.11);

    float2 idx;
    float cellD;
    float inGrid;
    ihEvalGrid(p, matrixCenter, colsRows, pitch, halfCell, 0.024, idx, cellD, inGrid);
    float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
    if (cellCov > 0.002) {
        float seed = ihHash21(idx + float2(11.3, 4.7));
        float frontier = 0.28 + 0.72 * saturate(progress);
        float colNorm = (idx.x + 0.5) / colsRows.x;
        float lit = 1.0 - smoothstep(frontier - 0.14, frontier + 0.04, colNorm + (seed - 0.5) * 0.06);
        float df = (colNorm - frontier) * 9.0;
        float edgePulse = exp(-df * df) * 0.42;
        float shimmer = 0.06 * sin(time * 2.6 + idx.x * 0.7 + idx.y * 1.1) * motion;
        float heat = saturate(0.28 + 0.64 * seed + shimmer + edgePulse * 0.35);
        float3 emptyWell = float3(0.155, 0.125, 0.138);
        float3 tileCol = mix(emptyWell, ihHeatColor(heat, core, soft, peak), lit);
        tileCol = mix(tileCol, peak, edgePulse * lit * 0.45);
        col = ihCompositeOver(col, tileCol, cellCov * mix(0.65, 0.98, lit));
    }
    return col;
}

// Phase 3: Merge — three crisp 4x4 clustered library mosaic blocks condensing & reconciling.
static inline float4 ihRenderMerge(
    float2 p,
    float time,
    float progress,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 col = float4(0.0);
    float haloR = length(p * float2(0.55, 1.1));
    col = ihCompositeOver(col, core, exp(-haloR * haloR * 1.45) * 0.22);

    // Subtle horizontal reconciliation thread behind the three 4x4 clusters.
    float railD = ihSdSegment(p, float2(-1.6, 0.0), float2(1.6, 0.0));
    col = ihCompositeOver(col, soft, (1.0 - smoothstep(0.004, 0.015 + aa, railD)) * 0.22);

    float settle = smoothstep(0.0, 1.0, saturate(progress));
    float spreadFactor = mix(1.16, 1.0, settle);

    for (int c = 0; c < 3; ++c) {
        float fc = float(c);
        float sc = kImportMergeClusterScale[c];
        float2 center = float2(kImportMergeClusterX[c], 0.0);
        float2 pitch = float2(0.242 * sc * spreadFactor, 0.242 * sc * spreadFactor);
        float2 halfCell = float2(0.094 * sc, 0.094 * sc);
        float2 gridSize = float2(4.0) * pitch;

        float plateDist = sdRoundBox(p - center, gridSize * 0.5 + float2(0.08 * sc), 0.09 * sc);
        float plateCov = 1.0 - smoothstep(-aa, aa, plateDist);
        float glowBoost = (c == 1) ? 0.24 : 0.14;
        col = ihCompositeOver(col, core, exp(-max(plateDist, 0.0) * 3.0) * glowBoost);
        col = ihCompositeOver(col, float3(0.11, 0.095, 0.105), plateCov * 0.78);
        float plateRim = 1.0 - smoothstep(0.0, 0.012 + aa, abs(plateDist));
        col = ihCompositeOver(col, mix(soft, float3(1.0, 0.92, 0.95), 0.45), plateRim * ((c == 1) ? 0.22 : 0.13));

        float2 idx;
        float cellD;
        float inGrid;
        ihEvalGrid(p, center, float2(4.0), pitch, halfCell, 0.026 * sc, idx, cellD, inGrid);
        float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
        if (cellCov > 0.002) {
            float seed = ihHash21(idx + float2(fc * 7.3 + 2.1, fc * 3.7 + 5.3));
            float diag = (idx.x + idx.y) / 6.0;
            float sweepPos = fract(time * 0.42 + fc * 0.28);
            float ds = (diag - sweepPos) * 5.0;
            float pulse = exp(-ds * ds) * 0.28 * motion;
            float heat = saturate((c == 1 ? 0.36 : 0.24) + seed * 0.62 + pulse);
            float3 tileCol = ihHeatColor(heat, core, soft, peak);
            float innerEdge = 1.0 - smoothstep(0.0, 0.014 + aa, abs(cellD + 0.006));
            tileCol = mix(tileCol, float3(1.0, 0.92, 0.95), innerEdge * 0.18);
            col = ihCompositeOver(col, tileCol, cellCov);
        }
    }
    return col;
}

// Smooth sparkline evaluation over 8 knots in local coordinates.
static inline float ihSparklineY(float tNorm) {
    float u = saturate(tNorm) * 7.0;
    int i0 = min(6, int(floor(u)));
    float f = u - float(i0);
    float s = f * f * (3.0 - 2.0 * f);
    return mix(kImportSparklineKnots[i0], kImportSparklineKnots[i0 + 1], s);
}

// Phase 4: Build — dual-panel calendar intensity heatmap (left) + hairline + animated sparkline (right).
static inline float4 ihRenderBuild(
    float2 p,
    float time,
    float progress,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 col = float4(0.0);
    float fillProg = 0.28 + 0.72 * saturate(progress);

    // Subtle frosted dual-panel outer plate glow.
    float leftPlateD = sdRoundBox(p - float2(-1.38, 0.0), float2(1.16, 0.66), 0.12);
    float rightPlateD = sdRoundBox(p - float2(1.38, 0.0), float2(1.16, 0.66), 0.12);
    col = ihCompositeOver(col, core, exp(-max(leftPlateD, 0.0) * 2.4) * 0.14);
    col = ihCompositeOver(col, core, exp(-max(rightPlateD, 0.0) * 2.4) * 0.14);
    col = ihCompositeOver(col, float3(0.105, 0.095, 0.105), (1.0 - smoothstep(-aa, aa, leftPlateD)) * 0.78);
    col = ihCompositeOver(col, float3(0.105, 0.095, 0.105), (1.0 - smoothstep(-aa, aa, rightPlateD)) * 0.78);
    float leftRim = 1.0 - smoothstep(0.0, 0.012 + aa, abs(leftPlateD));
    float rightRim = 1.0 - smoothstep(0.0, 0.012 + aa, abs(rightPlateD));
    col = ihCompositeOver(col, float3(1.0, 0.91, 0.94), max(leftRim, rightRim) * 0.12);

    // Left panel: 9x5 glowing crimson calendar heatmap.
    float2 idx;
    float cellD;
    float inGrid;
    ihEvalGrid(p, float2(-1.38, 0.0), float2(9.0, 5.0), float2(0.222, 0.214), float2(0.084, 0.080), 0.024, idx, cellD, inGrid);
    float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
    if (cellCov > 0.002) {
        float seed = ihHash21(idx + float2(5.1, 13.7));
        float diag = (idx.x * 0.72 + idx.y * 0.28) / 8.0;
        float lit = 1.0 - smoothstep(fillProg - 0.18, fillProg + 0.05, diag);
        float pulse = 0.08 * sin(time * 2.4 + idx.x * 0.65 - idx.y * 0.8) * motion;
        float heat = saturate(0.20 + 0.78 * seed + pulse);
        float3 wellCol = float3(0.155, 0.125, 0.138);
        float3 tileCol = mix(wellCol, ihHeatColor(heat, core, soft, peak), lit);
        col = ihCompositeOver(col, tileCol, cellCov * mix(0.68, 0.98, lit));
    }

    // Center vertical glass hairline separator.
    float sepD = ihSdSegment(p, float2(0.0, -0.58), float2(0.0, 0.58));
    col = ihCompositeOver(col, float3(1.0, 0.92, 0.95), (1.0 - smoothstep(0.004, 0.012 + aa, sepD)) * 0.16);

    // Right panel: animated crimson sparkline curve with area glow & peak nodes.
    float xStart = 0.44;
    float xEnd = 2.32;
    float baseY = 0.48;
    float drawEndT = 0.35 + 0.65 * saturate(progress);

    // Horizontal faint guide hairlines inside sparkline panel.
    for (int g = 0; g < 3; ++g) {
        float gy = mix(-0.34, 0.48, float(g) * 0.5);
        float gd = ihSdSegment(p, float2(xStart, gy), float2(xEnd, gy));
        col = ihCompositeOver(col, float3(1.0, 1.0, 1.0), (1.0 - smoothstep(0.003, 0.009 + aa, gd)) * 0.055);
    }

    float tHere = (p.x - xStart) / (xEnd - xStart);
    float curveYHere = ihSparklineY(tHere) + sin(time * 2.2 + tHere * 6.0) * 0.018 * motion;
    if (tHere >= 0.0 && tHere <= drawEndT && p.y >= curveYHere && p.y <= baseY) {
        float depth = saturate((baseY - p.y) / max(baseY - curveYHere, 0.08));
        float areaAlpha = depth * sqrt(depth) * 0.30 * smoothstep(drawEndT, drawEndT - 0.06, tHere);
        col = ihCompositeOver(col, core, areaAlpha);
    }

    float minCurveD = 10.0;
    const int kSegs = 20;
    float2 prevPt = float2(xStart, ihSparklineY(0.0) + sin(time * 2.2) * 0.018 * motion);
    for (int s = 1; s <= kSegs; ++s) {
        float curT = float(s) / float(kSegs) * drawEndT;
        float curX = mix(xStart, xEnd, curT);
        float curY = ihSparklineY(curT) + sin(time * 2.2 + curT * 6.0) * 0.018 * motion;
        float2 curPt = float2(curX, curY);
        minCurveD = min(minCurveD, ihSdSegment(p, prevPt, curPt));
        prevPt = curPt;
    }
    col = ihCompositeOver(col, core, exp(-max(minCurveD, 0.0) * 12.0) * 0.36);
    float strokeCov = 1.0 - smoothstep(0.016, 0.032 + aa, minCurveD);
    col = ihCompositeOver(col, mix(soft, peak, 0.5), strokeCov);

    // Glowing data nodes at key sparkline peaks.
    for (int i = 0; i < 5; ++i) {
        float nt = kImportSparklineNodeT[i];
        if (nt <= drawEndT + 0.02) {
            float nx = mix(xStart, xEnd, nt);
            float ny = ihSparklineY(nt) + sin(time * 2.2 + nt * 6.0) * 0.018 * motion;
            float nd = length(p - float2(nx, ny));
            float nodeVis = smoothstep(nt - 0.04, nt + 0.02, drawEndT);
            col = ihCompositeOver(col, core, exp(-nd * 9.0) * 0.35 * nodeVis);
            col = ihCompositeOver(col, peak, (1.0 - smoothstep(0.038, 0.052 + aa, nd)) * nodeVis);
            col = ihCompositeOver(col, float3(1.0, 0.96, 0.97), (1.0 - smoothstep(0.018, 0.028 + aa, nd)) * nodeVis);
        }
    }
    return col;
}

// Phase 5: Ready — settled glowing crimson heatmap hero + crisp circular checkmark badge.
static inline float4 ihRenderReady(
    float2 p,
    float time,
    float failed,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 col = float4(0.0);
    float2 center = float2(0.0, -0.02);
    float2 colsRows = float2(10.0, 5.0);
    float2 pitch = float2(0.282, 0.228);
    float2 halfCell = float2(0.108, 0.084);
    float plateDist = sdRoundBox(p - center, colsRows * pitch * 0.5 + float2(0.16, 0.14), 0.14);

    // Warm settled crimson aura around the completed heatmap plate.
    float auraBreath = 1.0 + 0.06 * sin(time * 1.6) * motion;
    col = ihCompositeOver(col, core, exp(-max(plateDist, 0.0) * 1.85) * 0.28 * auraBreath);
    col = ihCompositeOver(col, float3(0.11, 0.095, 0.108), (1.0 - smoothstep(-aa, aa, plateDist)) * 0.84);
    float plateRim = 1.0 - smoothstep(0.0, 0.014 + aa, abs(plateDist));
    col = ihCompositeOver(col, mix(soft, float3(1.0, 0.94, 0.96), 0.5), plateRim * 0.24);

    float2 idx;
    float cellD;
    float inGrid;
    ihEvalGrid(p, center, colsRows, pitch, halfCell, 0.028, idx, cellD, inGrid);
    float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
    if (cellCov > 0.002) {
        float seed = ihHash21(idx + float2(19.1, 3.3));
        float wave = 0.05 * sin(time * 1.8 + idx.x * 0.55 + idx.y * 0.7) * motion;
        float heat = saturate(0.24 + 0.76 * seed + wave);
        float3 tileCol = ihHeatColor(heat, core, soft, peak);
        float edge = 1.0 - smoothstep(0.0, 0.015 + aa, abs(cellD + 0.006));
        tileCol = mix(tileCol, float3(1.0, 0.93, 0.95), edge * 0.18);
        col = ihCompositeOver(col, tileCol, cellCov);
    }

    // Crisp circular checkmark badge in lower-right corner (Theme.onboardingSuccessText #6FD69A).
    float2 badgeCenter = float2(1.42, 0.48);
    float badgeR = 0.30;
    float bd = length(p - badgeCenter) - badgeR;
    float3 badgeAccent = mix(float3(0.435, 0.839, 0.604), float3(1.0, 0.541, 0.478), failed);
    float3 badgeDeep = mix(float3(0.157, 0.435, 0.286), float3(0.560, 0.200, 0.180), failed);

    // Subtle obsidian cutout halo + luminous outer glow ring.
    col = ihCompositeOver(col, float3(0.078, 0.078, 0.086), 1.0 - smoothstep(0.04, 0.07 + aa, bd));
    col = ihCompositeOver(col, badgeAccent, exp(-max(bd, 0.0) * 6.5) * 0.44);

    float discCov = 1.0 - smoothstep(-aa, aa, bd);
    if (discCov > 0.002) {
        float topGrad = saturate(0.5 - (p.y - badgeCenter.y) / (badgeR * 1.8));
        float3 discCol = mix(badgeDeep, badgeAccent, 0.42 + 0.50 * topGrad);
        col = ihCompositeOver(col, discCol, discCov);
    }
    float ringCov = 1.0 - smoothstep(0.0, 0.022 + aa, abs(bd + 0.012));
    col = ihCompositeOver(col, mix(badgeAccent, float3(1.0), 0.45), ringCov * 0.85);

    // Solid crisp white checkmark (or X when failed).
    float2 bp = p - badgeCenter;
    float glyphD;
    if (failed > 0.5) {
        glyphD = min(
            ihSdSegment(bp, float2(-0.10, -0.10), float2(0.10, 0.10)),
            ihSdSegment(bp, float2(-0.10,  0.10), float2(0.10, -0.10))
        );
    } else {
        glyphD = min(
            ihSdSegment(bp, float2(-0.125, 0.015), float2(-0.032, 0.108)),
            ihSdSegment(bp, float2(-0.032, 0.108), float2( 0.145, -0.095))
        );
    }
    float glyphCov = 1.0 - smoothstep(0.034, 0.046 + aa, glyphD);
    col = ihCompositeOver(col, float3(0.985, 1.0, 0.992), glyphCov);
    return col;
}

vertex ImportHeroVarying importVertex(
    uint vertexID [[vertex_id]],
    constant ImportHeroUniforms& uniforms [[buffer(0)]]
) {
    float2 corner = kQuadCorners[vertexID];
    float2 logicalPos = corner * uniforms.viewportSize;
    ImportHeroVarying out;
    out.position = float4(toClipSpace(logicalPos, uniforms.viewportSize), 0.0, 1.0);
    out.logicalPos = logicalPos;
    return out;
}

fragment float4 importFragment(
    ImportHeroVarying in [[stage_in]],
    constant ImportHeroUniforms& uniforms [[buffer(0)]]
) {
    float2 size = max(uniforms.viewportSize, float2(1.0));
    float scale = max(min(size.y * 0.42, size.x * 0.155), 1.0);
    float2 p = (in.logicalPos - size * 0.5) / scale;
    float aa = max(fwidth(p.x) * 0.85, 0.008);

    float failed = saturate(uniforms.failed);
    float motion = (1.0 - saturate(uniforms.reducedMotion)) * mix(1.0, 0.18, failed);
    float energy = saturate(uniforms.intensity);
    float phase = clamp(uniforms.phase, 0.0, 5.0);
    float prog = saturate(uniforms.stageProgress);
    float t = uniforms.time;

    // Crimson / raspberry palette (NO purple, NO amber). Subtle coral shift on failure.
    float3 core = mix(float3(0.980, 0.220, 0.341), float3(1.000, 0.541, 0.478), failed * 0.72); // #FA3857 -> #FF8A7A
    float3 soft = mix(float3(1.000, 0.384, 0.482), float3(1.000, 0.706, 0.659), failed * 0.62); // #FF627B
    float3 peak = mix(float3(1.000, 0.537, 0.612), float3(1.000, 0.812, 0.776), failed * 0.52); // #FF899C
    float3 obsidian = float3(0.078, 0.078, 0.086);                                               // #141416

    // Quiet obsidian Liquid Glass horizon dome.
    float dome = exp(-dot(p * float2(0.32, 0.72), p * float2(0.32, 0.72)) * 1.15);
    float4 accum = float4(mix(obsidian, obsidian + float3(0.024, 0.014, 0.019), dome), 1.0);

    float4 hero = float4(0.0);
    float w0 = ihPhaseWeight(phase, 0.0);
    float w1 = ihPhaseWeight(phase, 1.0);
    float w2 = ihPhaseWeight(phase, 2.0);
    float w3 = ihPhaseWeight(phase, 3.0);
    float w4 = ihPhaseWeight(phase, 4.0);
    float w5 = ihPhaseWeight(phase, 5.0);
    float wSum = max(w0 + w1 + w2 + w3 + w4 + w5, 0.0001);

    if (w0 > 0.002) hero += ihRenderWaveform(p, float2(0.0, 0.0), 1.0, t, motion, aa, core, soft, peak, true) * (w0 / wSum);
    if (w1 > 0.002) hero += ihRenderPrepare(p, t, prog, motion, aa, core, soft, peak) * (w1 / wSum);
    if (w2 > 0.002) hero += ihRenderRead(p, t, prog, motion, aa, core, soft, peak) * (w2 / wSum);
    if (w3 > 0.002) hero += ihRenderMerge(p, t, prog, motion, aa, core, soft, peak) * (w3 / wSum);
    if (w4 > 0.002) hero += ihRenderBuild(p, t, prog, motion, aa, core, soft, peak) * (w4 / wSum);
    if (w5 > 0.002) hero += ihRenderReady(p, t, failed, motion, aa, core, soft, peak) * (w5 / wSum);

    // Gentle edge vignette keeps the hero floating cleanly inside the obsidian sheet.
    float2 uv = in.logicalPos / size;
    float edgeFade = smoothstep(0.0, 0.07, min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y)));
    hero *= (0.45 + 0.55 * energy) * mix(0.65, 1.0, edgeFade);

    float3 finalRGB = hero.rgb + accum.rgb * (1.0 - hero.a);
    return float4(finalRGB, 1.0);
}

// MARK: - Physical Calendar Journal (Instanced SDF Day Cells, Gap Hatch, Peak Shimmer, Scroll Streak)

struct CalendarUniforms {
    float2 viewportSize;  // logical points
    float2 scrollOffset;  // x = unused, y = vertical scroll offset in logical points
    float2 pointerDocPos; // document-space logical cursor position
    float pointerActive;  // 1.0 when cursor is inside the calendar viewport, 0.0 otherwise
    float shimmerPhase;   // 0..1 diagonal sweep phase (advances only during active interaction)
    float scrollVelocity; // signed normalized scroll velocity (-1..1); 0 at rest
    float timeSeconds;    // interaction-only clock (0 at rest)
    float reducedMotion;  // 1.0 disables hover lift, sweep motion, and velocity streaks
    float _pad;
    float4 ramp0;         // rgb + stop position in w
    float4 ramp1;
    float4 ramp2;
    float4 ramp3;
    float4 ramp4;
    float4 emptyWeekday;  // rgb + alpha
    float4 emptyWeekend;  // rgb + alpha
};

struct CalendarDayInstance {
    float4 rect;    // x, y, width, height in document-space logical points
    float4 metrics; // x = rawIntensity (0..1), y = logPercentile (0..1), z = cornerRadius, w = flags bitmask
    float4 colors;  // xyz = accent sRGB straight color, w = hoverBlend (0..1)
    float4 extra;   // x = selectionBlend (0..1), y = shimmerAmount (0..1), z = gapHatchPhase (0..1), w = seed (0..1)
};

struct CalendarGapInstance {
    float4 rect;    // x, y, width, height in document-space logical points
    float4 color;   // straight sRGB RGBA
    float4 params;  // x = tickSpacing, y = tickWidth, z = cornerRadius, w = softEdgeFade
};

struct CalendarStreakUniforms {
    float2 viewportSize;
    float velocity;       // signed normalized vertical velocity (-1..1); 0 at rest
    float reducedMotion;  // 1.0 disables streak rendering completely
};

constant uint kCalFlagInRange     = 1u;
constant uint kCalFlagFocused     = 8u;
constant uint kCalFlagGapStretch  = 16u;
constant uint kCalFlagPeakDay     = 32u;
constant uint kCalFlagDimmed      = 64u;
constant uint kCalFlagWeekend     = 128u;
constant uint kCalFlagInQuietBand = 256u;

static inline bool calHasFlag(float bits, uint mask) {
    return (uint(bits + 0.5) & mask) != 0u;
}

static inline float3 calendarIntensityRamp(float t, constant CalendarUniforms& uniforms) {
    float u = saturate(t);
    if (u <= uniforms.ramp1.w) {
        return mix(uniforms.ramp0.rgb, uniforms.ramp1.rgb, saturate((u - uniforms.ramp0.w) / max(0.0001, uniforms.ramp1.w - uniforms.ramp0.w)));
    } else if (u <= uniforms.ramp2.w) {
        return mix(uniforms.ramp1.rgb, uniforms.ramp2.rgb, saturate((u - uniforms.ramp1.w) / max(0.0001, uniforms.ramp2.w - uniforms.ramp1.w)));
    } else if (u <= uniforms.ramp3.w) {
        return mix(uniforms.ramp2.rgb, uniforms.ramp3.rgb, saturate((u - uniforms.ramp2.w) / max(0.0001, uniforms.ramp3.w - uniforms.ramp2.w)));
    } else {
        return mix(uniforms.ramp3.rgb, uniforms.ramp4.rgb, saturate((u - uniforms.ramp3.w) / max(0.0001, uniforms.ramp4.w - uniforms.ramp3.w)));
    }
}

struct CalendarDayVarying {
    float4 position [[position]];
    float2 localPos;
    float2 docPos;
    float2 size;
    float4 metrics;
    float4 colors;
    float4 extra;
    float shimmerPhase;
    float scrollVelocity;
    float reducedMotion;
};

vertex CalendarDayVarying calendarDayVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant CalendarUniforms& uniforms [[buffer(0)]],
    constant CalendarDayInstance* instances [[buffer(1)]]
) {
    CalendarDayInstance inst = instances[instanceID];
    float2 corner = kQuadCorners[vertexID];

    float hoverBlend = saturate(inst.colors.w);
    float motionScale = uniforms.reducedMotion > 0.5 ? 0.0 : 1.0;
    float cellMin = min(inst.rect.z, inst.rect.w);
    float compactScale = smoothstep(16.0, 34.0, cellMin);
    // Subtle hover lens expansion scaled to tile size so compact overview tiles don't crowd neighbors.
    float lift = mix(0.55, 1.15, compactScale) * hoverBlend * motionScale;
    float2 cellOrigin = inst.rect.xy - lift;
    float2 cellSize = inst.rect.zw + lift * 2.0;

    // Extra quad padding reserves room for selection halo, focus ring, and AA fringes.
    float pad = 4.0;
    float2 expandedOrigin = cellOrigin - pad;
    float2 expandedSize = cellSize + pad * 2.0;
    float2 docPos = expandedOrigin + corner * expandedSize;
    float2 viewPos = docPos - uniforms.scrollOffset;

    CalendarDayVarying out;
    out.position = float4(toClipSpace(viewPos, uniforms.viewportSize), 0.0, 1.0);
    out.localPos = docPos - cellOrigin;
    out.docPos = docPos;
    out.size = cellSize;
    out.metrics = inst.metrics;
    out.colors = inst.colors;
    out.extra = inst.extra;
    out.shimmerPhase = uniforms.shimmerPhase;
    out.scrollVelocity = uniforms.scrollVelocity;
    out.reducedMotion = uniforms.reducedMotion;
    return out;
}

fragment float4 calendarDayFragment(
    CalendarDayVarying in [[stage_in]],
    constant CalendarUniforms& uniforms [[buffer(0)]]
) {
    float2 halfSize = in.size * 0.5;
    float2 p = in.localPos - halfSize;
    float cornerR = min(in.metrics.z, min(halfSize.x, halfSize.y));
    float dist = sdRoundBox(p, halfSize, cornerR);
    float aa = max(fwidth(dist) * 0.65, 0.45);

    bool inRange = calHasFlag(in.metrics.w, kCalFlagInRange);
    bool isGap = calHasFlag(in.metrics.w, kCalFlagGapStretch);
    bool inQuietBand = calHasFlag(in.metrics.w, kCalFlagInQuietBand);
    bool isPeak = calHasFlag(in.metrics.w, kCalFlagPeakDay);
    bool isFocused = calHasFlag(in.metrics.w, kCalFlagFocused);
    bool isDimmed = calHasFlag(in.metrics.w, kCalFlagDimmed);
    bool isWeekend = calHasFlag(in.metrics.w, kCalFlagWeekend);

    float hoverBlend = saturate(in.colors.w);
    float selectionBlend = saturate(in.extra.x);
    float shimmerAmt = saturate(in.extra.y);
    float motionOn = in.reducedMotion > 0.5 ? 0.0 : 1.0;

    float cellMin = min(in.size.x, in.size.y);
    float compactScale = smoothstep(16.0, 34.0, cellMin);

    // Out-of-range cells: ultra-faint dashed physical journal slot border, zero fill.
    if (!inRange) {
        float ring = 1.0 - smoothstep(0.35 - aa, 0.35 + aa, abs(dist + 0.6));
        float perim = in.localPos.x + in.localPos.y;
        float dash = step(0.45, fract(perim / 5.0));
        float alpha = ring * dash * 0.12;
        if (alpha < 0.002) discard_fragment();
        return float4(float3(0.75, 0.75, 0.78) * alpha, alpha);
    }

    float bodyCov = 1.0 - smoothstep(-aa, aa, dist);
    float3 accent = in.colors.xyz;
    float logPct = saturate(in.metrics.y);
    float rawInt = saturate(in.metrics.x);
    bool isEmpty = (rawInt <= 0.0005 && logPct <= 0.0005);

    // Base fill: calm graphite well for zero days, calibrated Theme ramp for active days.
    float3 baseRGB;
    float baseAlpha;
    if (isEmpty) {
        float4 emptyColor = isWeekend ? uniforms.emptyWeekend : uniforms.emptyWeekday;
        baseRGB = emptyColor.rgb;
        // Let full quiet-week spanning bands show cleanly through recessed slots without double-hatching.
        baseAlpha = (isGap && inQuietBand) ? 0.32 : emptyColor.a;
    } else {
        baseRGB = calendarIntensityRamp(logPct, uniforms);
        // Subtle vertical tonal falloff gives journal tiles pressed-tile depth without muddying overview cells.
        float vGrad = clamp(in.localPos.y / max(in.size.y, 1.0), 0.0, 1.0);
        float gradRange = mix(0.015, 0.035, compactScale);
        baseRGB *= mix(1.0 + gradRange, 1.0 - gradRange, vGrad);
        baseAlpha = 0.98;
    }

    // Gentle tactile micro-grain variance per day cell (deterministic, zero animation).
    float microTint = (in.extra.w - 0.5) * mix(0.004, 0.009, compactScale);
    baseRGB = saturate(baseRGB + microTint);

    if (isDimmed) {
        float luma = dot(baseRGB, float3(0.299, 0.587, 0.114));
        baseRGB = mix(baseRGB, float3(luma), 0.55) * 0.72;
    }

    // Subtle inner bevel hairline scaled down on compact overview cells so small tiles stay crisp.
    float bevelStrength = mix(0.22, 0.85, compactScale);
    float bezelBand = smoothstep(-1.25, -0.55, dist) * (1.0 - smoothstep(-0.25, 0.15, dist));
    float topBias = clamp(-p.y / max(halfSize.y, 1.0), -1.0, 1.0);
    float topCatch = max(topBias, 0.0);
    float botShade = max(-topBias, 0.0);
    baseRGB += float3(1.0) * (bezelBand * (0.028 + 0.036 * topCatch) * bevelStrength);
    baseRGB -= float3(1.0) * (bezelBand * 0.042 * botShade * bevelStrength);

    // Subtle outer hairline border anchoring each tile on the graphite page.
    float innerEdge = 1.0 - smoothstep(0.40 - aa * 0.5, 0.40 + aa * 0.5, abs(dist + 0.42));
    float3 edgeColor = !isEmpty ? mix(baseRGB * 1.15, float3(1.0), 0.10) : float3(0.30, 0.30, 0.34);
    float edgeAlpha = !isEmpty ? mix(0.10, 0.18, compactScale) : mix(0.18, 0.28, compactScale);
    baseRGB = mix(baseRGB, edgeColor, innerEdge * edgeAlpha);

    // Partial-week gap-hatch micro-ticks aligned in document space to match Pass 1's 7.0pt spanning bands.
    if (isGap && isEmpty && !inQuietBand) {
        float diag = (in.docPos.x + in.docPos.y) * 0.70710678;
        float spacing = 7.0;
        float stripe = abs(fract(diag / spacing + 0.5) - 0.5) * spacing;
        float hatchAA = max(fwidth(diag) * 0.70, 0.40);
        float hatchCov = 1.0 - smoothstep(0.42 - hatchAA, 0.42 + hatchAA, stripe);
        float insetClip = 1.0 - smoothstep(-1.2, -0.5, dist);
        baseRGB = mix(baseRGB, float3(0.50, 0.50, 0.55), hatchCov * insetClip * 0.20);
    }

    // Soft cursor-following specular shine + gentle nearby rim illumination.
    float fillLuma = dot(baseRGB, float3(0.2126, 0.7152, 0.0722));
    if (uniforms.pointerActive > 0.5) {
        float cursorDist = length(in.docPos - uniforms.pointerDocPos);
        float shineRadius = mix(52.0, 148.0, compactScale);
        float softPool = exp(-pow(cursorDist / (shineRadius * 0.56), 2.0));
        float interiorBoost = mix(0.070, 0.024, smoothstep(0.04, 0.22, fillLuma));
        baseRGB = saturate(baseRGB + float3(1.0, 0.94, 0.96) * (softPool * interiorBoost));

        float rimFalloff = exp(-pow(cursorDist / (shineRadius * 0.44), 2.0));
        float3 cursorRimInk = float3(1.0, 0.93, 0.96);
        baseRGB = mix(baseRGB, cursorRimInk, innerEdge * rimFalloff * 0.34);
    }

    if (hoverBlend > 0.002) {
        float hoverRim = 1.0 - smoothstep(0.48 - aa * 0.5, 0.48 + aa * 0.5, abs(dist + 0.45));
        float3 rimInk = fillLuma > 0.24 ? float3(1.0, 0.97, 0.98) : float3(1.0, 0.92, 0.95);
        baseRGB = mix(baseRGB, rimInk, hoverRim * 0.32 * hoverBlend);
    }

    // Peak-day / marathon-session refined inner gold rim (low-amplitude diagonal sweep on interaction).
    if (isPeak) {
        float rimWidth = mix(1.05, 1.45, compactScale);
        float rimMask = smoothstep(-rimWidth, -rimWidth * 0.45, dist) * (1.0 - smoothstep(-0.18, 0.25, dist));
        float diagCoord = (p.x * 0.65 - p.y * 0.76) / max(halfSize.x + halfSize.y, 1.0);
        float sweepCenter = mix(-0.85, 0.85, in.shimmerPhase) * motionOn;
        float sweep = exp(-pow((diagCoord - sweepCenter) * 4.2, 2.0));
        float interactionGate = max(hoverBlend, selectionBlend);
        float restAmp = mix(0.14, 0.22, compactScale);
        float activeAmp = 0.45 * shimmerAmt;
        float shimmerPower = mix(restAmp, restAmp + activeAmp, interactionGate);
        if (motionOn < 0.5) {
            sweep = 0.65;
            shimmerPower = mix(0.14, 0.30, interactionGate);
        }
        float3 shimmerInk = float3(1.0, 0.82, 0.62);
        baseRGB = mix(baseRGB, shimmerInk, rimMask * sweep * shimmerPower);
    }

    // Premultiply interior cell.
    float outAlpha = baseAlpha * bodyCov;
    float3 outRGB = baseRGB * outAlpha;

    // Selection ring + soft outer halo scaled tightly so Year Overview cells never collide.
    if (selectionBlend > 0.002) {
        float ringOffset = mix(0.85, 1.35, compactScale);
        float ringHalfW = mix(0.62, 0.80, compactScale);
        float selRing = 1.0 - smoothstep(ringHalfW - aa * 0.6, ringHalfW + aa * 0.6, abs(dist - ringOffset));
        float selAlpha = selRing * 0.94 * selectionBlend;
        float3 selColor = float3(0.96, 0.96, 0.98);
        outRGB = selColor * selAlpha + outRGB * (1.0 - selAlpha);
        outAlpha = selAlpha + outAlpha * (1.0 - selAlpha);

        float glowSpread = mix(1.1, 1.8, compactScale);
        float glowBand = exp(-pow(max(dist - (ringOffset + 0.2), 0.0) / glowSpread, 2.0)) * step(0.35, dist);
        float glowAlpha = glowBand * mix(0.14, 0.22, compactScale) * selectionBlend;
        outRGB = accent * glowAlpha + outRGB * (1.0 - glowAlpha);
        outAlpha = glowAlpha + outAlpha * (1.0 - glowAlpha);
    }

    // Keyboard / VoiceOver focus ring (distinct crisp outer accent ring; suppressed on already-selected cell).
    if (isFocused) {
        float focusOffset = mix(1.05, 1.95, compactScale);
        float focusHalfW = mix(0.58, 0.72, compactScale);
        float focusRing = 1.0 - smoothstep(focusHalfW - aa * 0.6, focusHalfW + aa * 0.6, abs(dist - focusOffset));
        float focusAlpha = focusRing * 0.88;
        float3 focusColor = mix(accent, float3(1.0), 0.42);
        outRGB = focusColor * focusAlpha + outRGB * (1.0 - focusAlpha);
        outAlpha = focusAlpha + outAlpha * (1.0 - focusAlpha);
    }

    if (outAlpha < 0.002) discard_fragment();
    return float4(outRGB, outAlpha);
}

// MARK: - Standalone Gap-Hatch / Quiet-Stretch Band Shader

struct CalendarGapVarying {
    float4 position [[position]];
    float2 localPos;
    float2 docPos;
    float2 size;
    float4 color;
    float4 params;
};

vertex CalendarGapVarying calendarGapVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant CalendarUniforms& uniforms [[buffer(0)]],
    constant CalendarGapInstance* instances [[buffer(1)]]
) {
    CalendarGapInstance inst = instances[instanceID];
    float2 corner = kQuadCorners[vertexID];
    float pad = 1.5;
    float2 expandedOrigin = inst.rect.xy - pad;
    float2 expandedSize = inst.rect.zw + pad * 2.0;
    float2 docPos = expandedOrigin + corner * expandedSize;
    float2 viewPos = docPos - uniforms.scrollOffset;

    CalendarGapVarying out;
    out.position = float4(toClipSpace(viewPos, uniforms.viewportSize), 0.0, 1.0);
    out.localPos = docPos - inst.rect.xy;
    out.docPos = docPos;
    out.size = inst.rect.zw;
    out.color = inst.color;
    out.params = inst.params;
    return out;
}

fragment float4 calendarGapFragment(CalendarGapVarying in [[stage_in]]) {
    float2 halfSize = in.size * 0.5;
    float2 p = in.localPos - halfSize;
    float r = min(in.params.z, min(halfSize.x, halfSize.y));
    float dist = sdRoundBox(p, halfSize, r);
    float aa = max(fwidth(dist) * 0.65, 0.45);
    float boxCov = 1.0 - smoothstep(-aa, aa, dist);
    if (boxCov < 0.002) discard_fragment();

    float spacing = max(in.params.x, 3.0);
    float tickW = max(in.params.y, 0.4);
    float diag = (in.docPos.x + in.docPos.y) * 0.70710678;
    float stripe = abs(fract(diag / spacing + 0.5) - 0.5) * spacing;
    float hatchAA = max(fwidth(diag) * 0.7, 0.4);
    float hatch = 1.0 - smoothstep(tickW * 0.5 - hatchAA, tickW * 0.5 + hatchAA, stripe);

    // Subtle soft horizontal fade at the outer margins keeps stretches quiet and refined.
    float fadeAmt = saturate(in.params.w);
    float edgeX = min(in.localPos.x, in.size.x - in.localPos.x);
    float hFade = mix(1.0, smoothstep(0.0, min(14.0, halfSize.x), edgeX), fadeAmt);

    float outline = 1.0 - smoothstep(0.35 - aa * 0.5, 0.35 + aa * 0.5, abs(dist + 0.45));
    float alpha = in.color.a * boxCov * hFade * max(hatch, outline * 0.45);
    if (alpha < 0.002) discard_fragment();
    return float4(in.color.rgb * alpha, alpha);
}

// MARK: - Interaction-Only Scroll-Velocity Momentum Streak

struct CalendarStreakVarying {
    float4 position [[position]];
    float2 logicalPos;
};

vertex CalendarStreakVarying calendarStreakVertex(
    uint vertexID [[vertex_id]],
    constant CalendarStreakUniforms& uniforms [[buffer(0)]]
) {
    float2 corner = kQuadCorners[vertexID];
    float2 pos = corner * uniforms.viewportSize;
    CalendarStreakVarying out;
    out.position = float4(toClipSpace(pos, uniforms.viewportSize), 0.0, 1.0);
    out.logicalPos = pos;
    return out;
}

fragment float4 calendarStreakFragment(
    CalendarStreakVarying in [[stage_in]],
    constant CalendarStreakUniforms& uniforms [[buffer(0)]]
) {
    float speed = saturate(abs(uniforms.velocity));
    if (speed < 0.08 || uniforms.reducedMotion > 0.5) discard_fragment();

    // Gentle quadratic ramp keeps normal scrolling calm and only whispers on fast flicks.
    float easedSpeed = speed * speed;
    float2 uv = in.logicalPos / max(uniforms.viewportSize, float2(1.0));
    float dir = uniforms.velocity >= 0.0 ? 1.0 : -1.0;

    // Tight, subtle directional edge sheen at the leading edge.
    float leadEdge = dir > 0.0 ? (1.0 - uv.y) : uv.y;
    float edgeWash = exp(-leadEdge * 22.0) * 0.030 * easedSpeed;

    // Whisper-faint outer hairline along viewport edges (no flashing dashes).
    float leftDist = in.logicalPos.x;
    float rightDist = uniforms.viewportSize.x - in.logicalPos.x;
    float gutterDist = min(leftDist, rightDist);
    float gutterMask = 1.0 - smoothstep(0.0, 5.0, gutterDist);
    float streakAlpha = gutterMask * 0.025 * easedSpeed;

    float alpha = saturate(edgeWash + streakAlpha);
    if (alpha < 0.002) discard_fragment();
    float3 tint = mix(float3(0.94, 0.42, 0.52), float3(0.86, 0.86, 0.90), 0.65);
    return float4(tint * alpha, alpha);
}
