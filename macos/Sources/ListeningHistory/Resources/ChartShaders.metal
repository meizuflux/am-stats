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

// A decorative field of particles, independent of any listening measurements.
// As pipeline stages finish, strands settle into twelve evenly spaced columns.
struct ImportDot {
    float4 position [[position]];
    float2 local;
    float4 ink;
};

vertex ImportDot importVertex(uint v [[vertex_id]], uint id [[instance_id]],
                              constant float4 &frame [[buffer(0)]]) {
    float2 corner = float2(v & 1, v >> 1) * 2 - 1;
    float t = frame.z, phase = frame.w;
    float n = float(id);
    float seed = fract(sin(n * 13.71 + 0.31) * 4375.31);
    float lane = float(id % 12);
    float x = fract(n * 0.618034 + t * (0.024 + 0.012 * seed));
    float envelope = sin(M_PI_F * x);
    float wave = sin(10.0 * x - t + lane * 0.19) * 0.23
               + cos(17.0 * x + t * 0.7) * 0.07;
    float y = 0.5 + envelope * (wave + (seed - 0.5) * 0.29);
    float2 column = float2((lane + 0.5) / 12.0 + (seed - 0.5) * 0.036,
                           0.18 + 0.64 * fract(n * 0.137));
    float gather = smoothstep(seed * 0.55, 1.0, phase);
    float2 center = mix(float2(x, y), column, gather);
    float radius = 0.85 + seed * seed * 1.8;
    float2 pos = (center * 2 - 1) + corner * radius * 2 / frame.xy;
    float3 rgb = mix(float3(0.43, 0.32, 0.96), float3(0.79, 0.75, 1), seed);
    if (id % 23 == 0) rgb = float3(1, 0.71, 0.43);
    float opacity = (0.24 + seed * 0.68) * smoothstep(0.0, 0.12, min(center.x, 1-center.x));
    return {float4(pos, 0, 1), corner, float4(rgb, opacity)};
}

fragment float4 importFragment(ImportDot in [[stage_in]]) {
    float alpha = in.ink.a * (1 - smoothstep(0.45, 1.0, length(in.local)));
    return float4(in.ink.rgb * alpha, alpha);
}
