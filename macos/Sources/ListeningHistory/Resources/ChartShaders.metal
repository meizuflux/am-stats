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

// MARK: - Import Hero (Center Ripple + Particle-Fed Continuous Timeline)
// Purely decorative accompaniment synchronized to ImportPhase (0..5).
// Never depends on or reveals any user listening data or identifiers.

struct ImportHeroUniforms {
    float2 viewportSize;  // logical points
    float time;           // elapsed animation seconds
    float phase;          // 0 = select, 1..4 = active timeline fill/scroll, 5 = ready
    float stageProgress;  // 0.0..1.0 within current phase (used when static/reduced-motion)
    float failed;         // 0.0 normal, 1.0 failed tint & calm motion
    float intensity;      // 0.0..1.0 overall visual energy
    float reducedMotion;  // 0.0 animated, 1.0 static
};

struct ImportHeroVarying {
    float4 position [[position]];
    float2 logicalPos;
    float4 ink [[flat]];
};

constant float kIdlePeriod = 3.5;

constant float kImportWaveBaseHalfH[5] = { 0.22, 0.42, 0.62, 0.42, 0.22 };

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

static inline float4 ihCompositeOver(float4 dst, float3 rgb, float alpha) {
    float a = saturate(alpha);
    return float4(rgb * a + dst.rgb * (1.0 - a), a + dst.a * (1.0 - a));
}

// Restrained Liquid Glass specular bevel + subtle vertical depth on a rounded tile.
static inline float3 ihShadeGlassTile(
    float3 baseRGB,
    float2 localPos,
    float2 halfCell,
    float dist,
    float aa,
    float sheenBoost
) {
    float vGrad = saturate(0.5 + localPos.y / max(halfCell.y * 2.0, 0.001));
    float3 rgb = baseRGB * mix(1.04, 0.92, vGrad);
    float rim = 1.0 - smoothstep(0.0, 0.008 + aa, abs(dist + 0.003));
    float topCatch = saturate(-localPos.y / max(halfCell.y, 0.001));
    rgb += float3(1.0, 0.94, 0.96) * (rim * (0.035 + 0.105 * topCatch + 0.10 * sheenBoost));
    return saturate(rgb);
}

// Clean 5-bar crimson waveform capsule emblem (no outer circular ring, restrained glow).
static inline float4 ihRenderWaveformBars(
    float2 p,
    float2 center,
    float scale,
    float time,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 outCol = float4(0.0);
    float2 q = (p - center) / max(scale, 0.001);

    float barSpacing = 0.195;
    float barHalfW = 0.056;
    float glowAccum = 0.0;
    float barCov = 0.0;
    float barTopGrad = 0.0;
    float barHighlight = 0.0;

    for (int i = 0; i < 5; ++i) {
        float fi = float(i) - 2.0;
        float bx = fi * barSpacing;
        float wave = sin(time * 3.2 - fi * 0.85) * 0.085 * motion
                   + cos(time * 1.9 + fi * 1.2) * 0.025 * motion;
        float hh = max(0.10, kImportWaveBaseHalfH[i] + wave * (1.0 - 0.10 * abs(fi)));
        float d = sdRoundBox(q - float2(bx, 0.0), float2(barHalfW, hh), barHalfW);
        glowAccum = max(glowAccum, exp(-max(d, 0.0) * 10.5) * 0.075);
        float c = 1.0 - smoothstep(-aa / scale, aa / scale, d);
        if (c > barCov) {
            barCov = c;
            barTopGrad = saturate(0.5 - q.y / max(hh * 2.0, 0.01));
            barHighlight = 1.0 - smoothstep(0.0, 0.04, abs(fi));
        }
    }

    outCol = ihCompositeOver(outCol, core, glowAccum);
    if (barCov > 0.002) {
        float3 barRGB = mix(core, soft, barTopGrad * 0.65);
        barRGB = mix(barRGB, peak, barTopGrad * barTopGrad * (0.28 + 0.18 * barHighlight));
        outCol = ihCompositeOver(outCol, barRGB, barCov);
    }
    return outCol;
}

// Deterministic bijective permutation over 50 blocks (gcd(23, 50) = 1; inverse is 37 mod 50).
// Every single one of the 50 blocks is filled exactly once per cycle — zero skipped blocks.
static inline int ihRankForCell(int cellLinear, int cycleInt) {
    int shift = (cycleInt * 17 + 11) % 50;
    return (cellLinear * 23 + shift) % 50;
}

static inline int ihCellForRank(int rank, int cycleInt) {
    int shift = (cycleInt * 17 + 11) % 50;
    int delta = (rank - shift) % 50;
    if (delta < 0) delta += 50;
    return (delta * 37) % 50;
}

static inline float ihHeatForCell(int col, int row, int cycleInt) {
    float seed = ihHash21(float2(float(col), float(row)) + float2(float(cycleInt) * 17.3 + 5.7, float(cycleInt) * 9.1 + 11.3));
    float colBias = float(col) / 9.0;
    return saturate(0.18 + 0.62 * seed + 0.20 * colBias);
}

// Renders one 10x5 (50-block) page of timeline blocks centered vertically at `offsetY`.
static inline float4 ihRenderTimelinePage(
    float2 p,
    float offsetY,
    int cycleInt,
    float fillProgress,
    float flightFrac,
    float viewportMask,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 col = float4(0.0);
    if (viewportMask <= 0.002) return col;

    const float2 colsRows = float2(10.0, 5.0);
    const float2 pitch = float2(0.295, 0.255);
    const float2 halfCell = float2(0.118, 0.098);
    const float cornerR = 0.034;
    const float gridOriginY = -0.5 * colsRows.y * pitch.y; // -0.6375 (symmetric around y = 0)
    const float2 gridOrigin = float2(-0.50, gridOriginY + offsetY);

    float2 rel = p - gridOrigin;
    float2 rawIdx = floor(rel / pitch);
    if (rawIdx.x < 0.0 || rawIdx.x >= colsRows.x || rawIdx.y < 0.0 || rawIdx.y >= colsRows.y) {
        return col;
    }

    float2 cellCenter = gridOrigin + (rawIdx + 0.5) * pitch;
    float2 lp = p - cellCenter;

    int ci = int(rawIdx.x);
    int ri = int(rawIdx.y);
    int cellLinear = ri * 10 + ci;
    int rank = ihRankForCell(cellLinear, cycleInt);
    float arriveT = flightFrac + (float(rank) / 49.0) * (0.88 - flightFrac);

    // Begin lighting the destination block as the particle decelerates onto it so handoff never blinks.
    float localFill = smoothstep(arriveT - 0.014, arriveT + 0.004, fillProgress);

    // Subtle pop-in right as the particle lands; fully decayed before hold/scroll begins.
    float landAge = max(0.0, fillProgress - arriveT);
    float landFlash = exp(-landAge * landAge * 900.0) * step(arriveT - 0.012, fillProgress);
    float popScale = 1.0 + 0.032 * landFlash;
    float2 scaledHalf = halfCell * popScale;

    float cellD = sdRoundBox(lp, scaledHalf, cornerR);
    float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
    if (cellCov <= 0.002) return col;

    float heat = ihHeatForCell(ci, ri, cycleInt);
    float3 emptyWell = float3(0.125, 0.125, 0.138);
    float3 filledCol = ihHeatColor(heat, core, soft, peak);
    filledCol = mix(filledCol, peak, landFlash * 0.24);

    float3 baseCol = mix(emptyWell, filledCol, localFill);

    float3 finalTile;
    if (localFill > 0.05) {
        finalTile = ihShadeGlassTile(baseCol, lp, scaledHalf, cellD, aa, landFlash * 0.35);
    } else {
        float wellRim = 1.0 - smoothstep(0.0, 0.009 + aa, abs(cellD + 0.003));
        finalTile = baseCol + float3(0.042, 0.042, 0.050) * wellRim;
    }

    float tileAlpha = mix(0.56, 0.96, localFill) * viewportMask;
    col = ihCompositeOver(col, finalTile, cellCov * tileAlpha);
    return col;
}

// Phases 1..4: Left waveform emitting particles that fly into exact random slots in the
// centered 10x5 timeline grid; when all 50 blocks land, the filled page smoothly scrolls
// out the top while fresh empty wells glide up from below — zero top bar, zero leftover artifacts.
static inline float4 ihRenderTimeline(
    float2 p,
    float time,
    float phase,
    float staticProgress,
    float failed,
    float motion,
    float aa,
    float3 core,
    float3 soft,
    float3 peak
) {
    float4 col = float4(0.0);

    const float2 pitch = float2(0.295, 0.255);
    const float gridLeft = -0.50;
    const float gridHeight = 5.0 * pitch.y;               // 1.275
    const float gridOriginY = -gridHeight * 0.5;          // -0.6375 .. +0.6375
    const float pagePitchY = gridHeight + 0.34;           // 1.615 (clears fade window completely before wrap)
    const float flightFrac = 0.14;
    const float2 waveCenter = float2(-2.02, 0.0);

    // Cycle timing: fill 0..0.72, calm hold 0.72..0.80, clean upward scroll 0.80..1.00.
    int cycleInt = 0;
    float fillProgress = 1.0;
    float scrollFrac = 0.0;
    if (phase < 4.95) {
        if (motion > 0.01) {
            const float cycleDur = 2.75;
            cycleInt = int(floor(time / cycleDur));
            float u = fract(time / cycleDur);
            if (u < 0.72) {
                fillProgress = u / 0.72;
                scrollFrac = 0.0;
            } else if (u < 0.80) {
                fillProgress = 1.0;
                scrollFrac = 0.0;
            } else {
                fillProgress = 1.0;
                float s = (u - 0.80) / 0.20;
                scrollFrac = s * s * (3.0 - 2.0 * s);
            }
        } else {
            fillProgress = clamp(0.32 + 0.60 * staticProgress, 0.0, 1.0);
            scrollFrac = 0.0;
        }
    }

    // 1. Left waveform source (clean 5 bars, vertically aligned with the 5 rows).
    float4 wave = ihRenderWaveformBars(p, waveCenter, 0.84, time, motion, aa, core, soft, peak);
    col = wave;

    // 2. Scrollable 10x5 timeline pages with symmetric, generous vertical fade masks.
    //    At rest (offsetY = 0) the 5 rows sit in [-0.6375, +0.6375] where viewportMask == 1.0.
    //    During scroll, pageA clears -0.90 completely while pageB rises cleanly from below +0.90.
    float topClip = smoothstep(-0.90, -0.64, p.y);
    float botClip = 1.0 - smoothstep(0.64, 0.90, p.y);
    float viewportMask = topClip * botClip;

    float4 pageA = ihRenderTimelinePage(
        p, -scrollFrac * pagePitchY, cycleInt, fillProgress, flightFrac, viewportMask, aa, core, soft, peak
    );
    col = float4(pageA.rgb + col.rgb * (1.0 - pageA.a), pageA.a + col.a * (1.0 - pageA.a));

    if (scrollFrac > 0.002) {
        float4 pageB = ihRenderTimelinePage(
            p, (1.0 - scrollFrac) * pagePitchY, cycleInt + 1, 0.0, flightFrac, viewportMask, aa, core, soft, peak
        );
        col = float4(pageB.rgb + col.rgb * (1.0 - pageB.a), pageB.a + col.a * (1.0 - pageB.a));
    }

    // 3. Exact 1-to-1 flying particles traveling from waveform bars into their target grid slots.
    //    Gated on motion > 0.01 so paused / failed / reduced-motion states never freeze mid-air particles.
    if (motion > 0.01 && scrollFrac < 0.001 && fillProgress > 0.0 && fillProgress < 0.92) {
        float stepPerRank = (0.88 - flightFrac) / 49.0;
        int firstInFlight = max(0, int(floor((fillProgress - flightFrac) / stepPerRank)));
        for (int k = 0; k < 12; ++k) {
            int rank = firstInFlight + k;
            if (rank >= 50) break;
            float arriveT = flightFrac + float(rank) * stepPerRank;
            float launchT = arriveT - flightFrac;
            float u = (fillProgress - launchT) / flightFrac;
            if (u <= 0.0 || u >= 1.0) continue;

            int cellLinear = ihCellForRank(rank, cycleInt);
            int targetCol = cellLinear % 10;
            int targetRow = cellLinear / 10;

            float barSpreadY = (float(targetRow) - 2.0) * 0.14;
            float2 p0 = float2(waveCenter.x + 0.42, waveCenter.y + barSpreadY);
            float2 p2 = float2(
                gridLeft + (float(targetCol) + 0.5) * pitch.x,
                gridOriginY + (float(targetRow) + 0.5) * pitch.y
            );
            float arcSeed = ihHash21(float2(float(rank) * 3.7, float(cycleInt) * 5.1 + 1.3));
            float arcLift = (arcSeed - 0.5) * 0.44;
            float2 p1 = mix(p0, p2, 0.45) + float2(0.0, arcLift);

            float e = 1.0 - pow(1.0 - u, 2.2);
            float omt = 1.0 - e;
            float2 pos = omt * omt * p0 + 2.0 * omt * e * p1 + e * e * p2;

            float2 halfP = mix(float2(0.050, 0.042), float2(0.114, 0.094), e);
            float2 lp = p - pos;
            float pd = sdRoundBox(lp, halfP, mix(0.015, 0.032, e));
            float vis = smoothstep(0.0, 0.14, u) * (1.0 - smoothstep(0.92, 1.0, u));

            float heat = ihHeatForCell(targetCol, targetRow, cycleInt);
            float3 pCol = mix(ihHeatColor(heat, core, soft, peak), peak, 0.18 * (1.0 - e));

            col = ihCompositeOver(col, core, exp(-max(pd, 0.0) * 18.0) * 0.08 * vis);
            float pCov = 1.0 - smoothstep(-aa, aa, pd);
            if (pCov > 0.002) {
                float3 shaded = ihShadeGlassTile(pCol, lp, halfP, pd, aa, 0.18 * (1.0 - e));
                col = ihCompositeOver(col, shaded, pCov * vis);
            }
        }
    }

    // 4. Failed badge in lower-right corner when import encounters an error.
    if (failed > 0.01) {
        float2 badgeCenter = float2(gridLeft + 10.0 * pitch.x - 0.04, 0.56);
        float badgeR = 0.24 * mix(0.80, 1.0, failed);
        float bd = length(p - badgeCenter) - badgeR;
        float3 badgeCore = float3(0.88, 0.28, 0.24);
        float3 badgeLight = float3(1.0, 0.54, 0.48);

        col = ihCompositeOver(col, float3(0.07843, 0.07843, 0.08627), (1.0 - smoothstep(0.035, 0.060 + aa, bd)) * failed);
        col = ihCompositeOver(col, badgeCore, exp(-max(bd, 0.0) * 10.0) * 0.14 * failed);

        float discCov = (1.0 - smoothstep(-aa, aa, bd)) * failed;
        if (discCov > 0.002) {
            float topGrad = saturate(0.5 - (p.y - badgeCenter.y) / (badgeR * 1.8));
            float3 discCol = mix(badgeCore * 0.78, badgeLight, 0.25 + 0.55 * topGrad);
            col = ihCompositeOver(col, discCol, discCov);
        }
        float2 bp = p - badgeCenter;
        float glyphD = min(
            ihSdSegment(bp, float2(-0.078, -0.078), float2(0.078, 0.078)),
            ihSdSegment(bp, float2(-0.078,  0.078), float2(0.078, -0.078))
        );
        float glyphCov = (1.0 - smoothstep(0.026, 0.038 + aa, glyphD)) * failed;
        col = ihCompositeOver(col, float3(0.99, 0.99, 1.0), glyphCov);
    }

    return col;
}

vertex ImportHeroVarying importVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant ImportHeroUniforms& uniforms [[buffer(0)]]
) {
    float2 corner = kQuadCorners[vertexID];
    float2 logicalPos = corner * uniforms.viewportSize;
    ImportHeroVarying out;
    out.ink = float4(0.0);
    if (uniforms.phase < 0.5) {
        float2 extent = uniforms.viewportSize;
        float scale = min(extent.y * 0.56, extent.x * 0.44) * 0.78;
        bool animated = uniforms.reducedMotion == 0.0 && uniforms.failed == 0.0;
        float seconds = fmod(uniforms.time * 0.875, kIdlePeriod);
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
        float reach = extent.x * (0.42 - 0.36 * rank);
        float2 curl = extent.y * float2(0.12 * cos(angle), (0.23 + 0.08 * lane) * sin(angle));
        float2 offset = mix(home, side * (float2(reach, 0.0) + curl), flight);
        float2 local = corner * 2.0 - 1.0;
        float size = mix(1.24 + 0.12 * pulse, 0.85 + 0.88 * depth, flight);
        logicalPos = extent * 0.5 + offset + local * size;
        float light = mix(0.10 - home.y / scale * 0.22 + pulse * 0.12, lane * 0.35, flight);
        out.ink = float4(1.0, 0.22 + light, 0.36 + light, mix(0.53, 0.35 + 0.50 * depth, flight));
        out.logicalPos = local;
    } else {
        out.logicalPos = logicalPos;
    }
    out.position = float4(toClipSpace(logicalPos, uniforms.viewportSize), 0.0, 1.0);
    return out;
}

fragment float4 importFragment(
    ImportHeroVarying in [[stage_in]],
    constant ImportHeroUniforms& uniforms [[buffer(0)]]
) {
    if (uniforms.phase < 0.5) {
        float alpha = in.ink.a * (1.0 - smoothstep(0.35, 1.0, length(in.logicalPos)));
        return float4(in.ink.rgb * alpha, alpha);
    }
    float2 size = max(uniforms.viewportSize, float2(1.0));
    float phase = clamp(uniforms.phase, 0.0, 5.0);
    float failed = saturate(uniforms.failed);
    float motion = (1.0 - saturate(uniforms.reducedMotion)) * mix(1.0, 0.0, failed);
    float energy = saturate(uniforms.intensity);
    float prog = saturate(uniforms.stageProgress);
    float t = uniforms.time;

    float3 core = mix(float3(0.980, 0.220, 0.341), float3(1.000, 0.541, 0.478), failed * 0.72); // #FA3857 -> #FF8A7A
    float3 soft = mix(float3(1.000, 0.384, 0.482), float3(1.000, 0.706, 0.659), failed * 0.62); // #FF627B
    float3 peak = mix(float3(1.000, 0.537, 0.612), float3(1.000, 0.812, 0.776), failed * 0.52); // #FF899C

    float2 uv = in.logicalPos / size;
    float edgeMask = smoothstep(0.0, 0.05, min(uv.x, 1.0 - uv.x))
                   * smoothstep(0.0, 0.05, min(uv.y, 1.0 - uv.y));

    float scale = max(min(size.y / 2.10, size.x / 5.40), 1.0);
    float2 p = (in.logicalPos - size * 0.5) / scale;
    float aa = max(fwidth(p.x) * 0.85, 0.006);
    float4 hero = ihRenderTimeline(p, t, phase, prog, failed, motion, aa, core, soft, peak);

    hero *= (0.72 + 0.28 * energy) * edgeMask;
    return float4(hero.rgb, saturate(hero.a));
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
