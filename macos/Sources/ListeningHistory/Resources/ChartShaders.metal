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
