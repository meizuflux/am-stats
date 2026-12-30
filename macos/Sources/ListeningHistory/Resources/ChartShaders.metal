#include <metal_stdlib>
using namespace metal;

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

static inline float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// MARK: - Import Hero (Waveform, import tiles and dashboard reveal)
// Filled tiles show overall import progress. The opening overlay receives chart coordinates only.

struct ImportHeroUniforms {
    float2 viewportSize;  // logical points
    float time;           // elapsed animation seconds
    float phase;          // 0 = select, 1..4 = active import, 5 = ready
    float progress;       // 0.0..1.0 across the whole import
    float failed;         // 0.0 normal, 1.0 failed tint & calm motion
    float intensity;      // 0.0..1.0 overall visual energy
    float reducedMotion;
    float welcomeTime;
};

struct ImportHeroVarying {
    float4 position [[position]];
    float2 local;
    float tile [[flat]];
    float4 ink [[flat]];
};

constant float kIdlePeriod = 3.5;

static inline float ihHash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float3 ihHeatColor(float t, float3 core, float3 soft, float3 peak) {
    float3 low = float3(0.280, 0.095, 0.148);   // deep burgundy
    float3 mid = float3(0.510, 0.142, 0.232);   // rich burgundy
    float u = saturate(t);
    if (u < 0.38) {
        return mix(low, mid, u / 0.38);
    } else if (u < 0.78) {
        return mix(mid, core, (u - 0.38) / 0.40);
    } else if (u < 0.94) {
        return mix(core, soft, (u - 0.78) / 0.16);
    }
    return mix(soft, peak, (u - 0.94) / 0.06);
}

// Match ImportFlowView.drawHero: an 8 × 6 grid, then the wave and its stream.
constant uint kGridCells = 48;
constant uint kWaveSamples = 288;

// Each consecutive group of six samples fills one tile in reading order.
static inline float2 importCell(uint group) {
    return float2(0.7 + float(group % 8), float(group / 8) - 2.5);
}

// Tiles hold real import progress: tile n is full once progress passes (n + 1) / 48.
static inline ImportHeroVarying importGrid(float2 corner, uint group, float2 extent, float pitch,
                                         float filled, float time, float entrance, bool moving, float failed) {
    float2 cell = importCell(group);
    float seed = ihHash21(cell + 9.0);
    float fill = saturate(filled - float(group));
    float since = filled - float(group) - 1.0;
    float landed = moving && since >= 0.0 ? exp(-1.5 * since) : 0.0;
    bool frontier = fill > 0.0 && fill < 1.0;
    float beat = frontier && moving ? 0.5 + 0.5 * sin(time * 9.0) : 0.0;
    // A slow sheen crosses settled tiles, so a long stage still looks alive.
    float sweep = fract(time * 0.22) * 15.0 - 1.5;
    float sheen = moving ? fill * exp(-1.1 * pow(cell.x - 0.7 + 0.45 * (cell.y + 2.5) - sweep, 2.0)) : 0.0;
    float3 peak = float3(1.0, 0.44, 0.54);
    float3 heat = ihHeatColor(0.32 + 0.60 * seed, float3(0.98,0.22,0.34),
                              float3(1.0,0.38,0.48), float3(1.0,0.54,0.61));
    heat = mix(heat, peak, saturate(0.75 * landed + 0.22 * sheen + 0.30 * beat));
    float grey = dot(heat, float3(0.30, 0.59, 0.11));
    heat = mix(heat, mix(float3(grey), heat, 0.30) * 0.80, failed);
    float lit = frontier ? mix(0.25, 1.0, fill) : fill;
    // Mark where a failed import stopped, even when progress lands on a tile boundary.
    if (failed > 0.0 && group == min(uint(filled), kGridCells - 1)) { heat = float3(1.0, 0.38, 0.48); lit = 1.0; }
    float2 point = extent * 0.5 + pitch * (cell + corner * (0.43 + 0.030 * landed));
    ImportHeroVarying out;
    out.position = float4(toClipSpace(point, extent), 0.0, 1.0);
    out.local = corner;
    out.tile = 1.0;
    // Fade in heat by alpha over the empty tile color, never through grey.
    out.ink = float4(mix(float3(0.19,0.17,0.20), heat, lit), entrance * mix(0.46, 1.0, lit));
    return out;
}

// Each quad follows the same waveform sample from the drop zone into the import grid.
vertex ImportHeroVarying importVertex(
    uint vertexID [[vertex_id]],
    uint drawID [[instance_id]],
    constant ImportHeroUniforms& uniforms [[buffer(0)]]
) {
    float2 extent = uniforms.viewportSize;
    bool importing = uniforms.phase >= 0.5;
    bool moving = uniforms.reducedMotion == 0.0 && uniforms.failed == 0.0 && uniforms.phase < 4.95;
    float pitch = min(extent.x / 18.5, extent.y / 7.8);
    float gather = moving ? smoothstep(0.0, 0.68, uniforms.time) : 1.0;
    float progress = saturate(uniforms.progress);
    float filled = progress * float(kGridCells);
    if (importing && drawID < kGridCells) {
        return importGrid(kQuadCorners[vertexID] * 2.0 - 1.0, drawID, extent, pitch,
                          filled, uniforms.time, gather, moving, uniforms.failed);
    }
    uint instanceID = importing ? (drawID - kGridCells) % kWaveSamples : drawID;
    bool welcome = !importing;
    float2 source = welcome ? extent : min(extent, float2(296.0, 92.0));
    float scale = min(source.y * 0.56, source.x * 0.44) * 0.78;
    bool animated = uniforms.reducedMotion == 0.0 && uniforms.failed == 0.0;
    float seconds = fmod((uniforms.time + uniforms.welcomeTime) * 0.875, kIdlePeriod);
    float lane = ihHash21(float2(float(instanceID), 4.7));
    float side = (instanceID & 1) ? -1.0 : 1.0;
    // Sample the resting curve more densely near its steep center.
    float u = (float(instanceID / 2) + 0.5) / 144.0;
    // Wrap the ripple across the loop boundary while the outer particles return.
    float ripple = abs(seconds - 0.32 * u);
    ripple = min(ripple, kIdlePeriod - ripple) / 0.38;
    float pulse = animated ? 0.5 + 0.5 * cos(M_PI_F * saturate(ripple)) : 0.0;
    float x = u * (0.72 + 0.28 * u);
    float y = sin(x * 10.4) * exp(-4.3 * x * x) * (0.41 + 0.14 * pulse);
    float2 home = side * scale * float2(x * 1.12, y);

    // Release the ends first, then settle the center just before the ends.
    float rank = 0.84 * (1.0 - u) + 0.16 * lane;
    float elapsed = fmod(seconds + kIdlePeriod - 0.96 * rank, kIdlePeriod);
    float age = animated ? saturate(elapsed / (kIdlePeriod - 1.20 * rank)) : 0.0;
    float flight = sin(M_PI_F * age);
    flight *= flight;
    float angle = 10.0 * age + 10.0 * rank + lane * 0.55;
    float depth = 0.5 + 0.5 * cos(angle);
    float reach = source.x * (0.42 - 0.36 * rank);
    float2 curl = source.y * float2(0.12 * cos(angle), (0.23 + 0.08 * lane) * sin(angle));
    float2 offset = mix(home, side * (float2(reach, 0.0) + curl), flight);
    float size = mix(1.24 + 0.12 * pulse, 0.85 + 0.88 * depth, flight);
    float light = mix(0.10 - home.y / scale * 0.22 + pulse * 0.12, lane * 0.35, flight);
    float4 ink = float4(1.0, 0.22 + light, 0.36 + light, mix(0.53, 0.35 + 0.50 * depth, flight));

    float2 axis = float2(1.0, 0.0);
    float stretch = 1.0;
    if (importing) {
        // The wave is the work left: samples right of the edge have already gone into the grid.
        float breath = moving ? sin(1.35 * uniforms.time) : 0.0;
        float edge = mix(1.0, -1.0, progress);
        bool stream = drawID >= kGridCells + kWaveSamples;
        float2 path;
        float alpha;
        float weight;
        if (!stream) {
            float s = side * x;
            path = float2(-5.65 + s * 2.55, sin(s * 10.4) * exp(-4.3 * s * s) * (1.65 + 0.18 * breath));
            float spent = smoothstep(edge - 0.03, edge + 0.03, s);
            alpha = mix(0.90, 0.16, spent);
            weight = mix(0.083, 0.045, spent);
            if (uniforms.failed > 0.0) alpha *= 0.55;
        } else {
            // A steady stream from the wave edge to the tile being filled.
            float index = float(instanceID);
            float lane2 = ihHash21(float2(index, 8.3));
            float age = fract(uniforms.time * 0.62 + index / 288.0 * 7.0 + 0.10 * lane2);
            uint tile = min(uint(filled), kGridCells - 1);
            float2 target = mix(importCell(tile), importCell(min(tile + 1, kGridCells - 1)),
                                smoothstep(0.85, 1.0, filled - float(tile)));
            float2 from = float2(-5.65 + edge * 2.55, sin(edge * 10.4) * exp(-4.3 * edge * edge) * 1.65);
            float2 at[2];
            for (int i = 0; i < 2; i++) {
                float t = saturate(age + 0.02 * float(i));
                float eased = mix(t, t * t * (3.0 - 2.0 * t), 0.55);
                float arc = sin(M_PI_F * t);
                at[i] = float2(mix(from.x, target.x, eased),
                               mix(from.y, target.y, smoothstep(0.10, 0.95, eased))
                               + arc * (0.42 * sin(6.28 * eased - 1.1 * uniforms.time) + 0.95 * (lane - 0.5) * arc));
            }
            path = at[0];
            float2 heading = at[1] - at[0];
            float speed = length(heading);
            axis = speed > 1e-4 ? heading / speed : axis;
            stretch = 1.0 + min(2.2, speed * 11.0);
            weight = 0.022 + 0.030 * lane2;
            alpha = smoothstep(0.0, 0.08, age) * (1.0 - smoothstep(0.92, 1.0, age)) * (0.45 + 0.55 * lane2);
            alpha *= moving ? smoothstep(0.5, 1.2, uniforms.time) * (1.0 - smoothstep(0.985, 1.0, progress)) : 0.0;
        }
        offset = mix(offset, path * pitch, gather);
        size = mix(size, pitch * weight, gather);
        float3 color = float3(1.0, 0.29, 0.42) + float3(0.0, 0.18, 0.15) * (0.5 - path.y * 0.28);
        if (uniforms.failed > 0.0) color = mix(float3(dot(color, float3(0.30, 0.59, 0.11))), color, 0.30);
        ink = mix(ink, float4(color, alpha), stream ? 1.0 : gather);
    }

    ImportHeroVarying out;
    out.local = kQuadCorners[vertexID] * 2.0 - 1.0;
    float2 point = extent * 0.5 + offset
        + size * (axis * out.local.x * stretch + float2(-axis.y, axis.x) * out.local.y);
    out.position = float4(toClipSpace(point, extent), 0.0, 1.0);
    out.tile = 0.0;
    out.ink = ink;
    return out;
}

fragment float4 importFragment(ImportHeroVarying in [[stage_in]]) {
    float coverage = 1.0 - smoothstep(0.35, 1.0, length(in.local));
    if (in.tile > 0.0) {
        float d = sdRoundBox(in.local, float2(0.94), 0.24);
        float aa = max(fwidth(d), 0.01);
        coverage = mix(coverage, 1.0 - smoothstep(-aa, aa, d), in.tile);
    }
    float alpha = in.ink.a * coverage;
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
