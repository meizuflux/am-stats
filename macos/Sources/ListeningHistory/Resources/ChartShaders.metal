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
constant float kImportWaveBaseHalfH[5] = { 0.22, 0.42, 0.62, 0.42, 0.22 };
constant float2 kImportPrepareTilePos[10] = {
    float2(1.48, -0.40),
    float2(1.06, -0.14), float2(1.48, -0.14), float2(1.90, -0.14),
    float2(0.68,  0.14), float2(1.06,  0.14), float2(1.48,  0.14), float2(1.90,  0.14), float2(2.26,  0.14),
    float2(1.48,  0.42)
};
constant float kImportSparklineKnots[14] = {
    0.16, -0.04, 0.08, -0.34, -0.10, -0.22, -0.02, -0.30, -0.14, -0.44, 0.22, -0.06, 0.14, -0.18
};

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
    float3 low = float3(0.245, 0.092, 0.138);   // deep burgundy
    float3 mid = float3(0.490, 0.145, 0.235);   // rich burgundy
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

// Liquid Glass specular bevel + subtle top-to-bottom depth on a rounded tile.
static inline float3 ihShadeGlassTile(
    float3 baseRGB,
    float2 localPos,
    float2 halfCell,
    float dist,
    float aa,
    float sheenBoost
) {
    float vGrad = saturate(0.5 + localPos.y / max(halfCell.y * 2.0, 0.001));
    float3 rgb = baseRGB * mix(1.08, 0.90, vGrad);
    float rim = 1.0 - smoothstep(0.0, 0.016 + aa, abs(dist + 0.005));
    float topCatch = saturate(-localPos.y / max(halfCell.y, 0.001));
    rgb += float3(1.0, 0.94, 0.96) * (rim * (0.10 + 0.24 * topCatch + 0.18 * sheenBoost));
    return saturate(rgb);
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
    bool showFileEmblem
) {
    float4 outCol = float4(0.0);
    float2 q = (p - center) / max(scale, 0.001);

    float haloR = length(q);
    float breathe = 1.0 + 0.08 * sin(time * 2.1) * motion;
    float halo = exp(-haloR * haloR * 1.75) * 0.22 * breathe;
    outCol = ihCompositeOver(outCol, core, halo);

    float barScale = 1.0;
    float2 barOffset = float2(0.0);
    if (showFileEmblem) {
        // Sleek Liquid Glass rounded document silhouette with folded top-right corner.
        float2 halfDoc = float2(0.58, 0.72);
        float docBase = sdRoundBox(q, halfDoc, 0.13);
        // Clip top-right corner diagonally for the subtle folded-page silhouette.
        float foldPlane = ((q.x - 0.24) + (-q.y - 0.38)) * 0.70710678;
        float docDist = max(docBase, foldPlane);
        float docCov = 1.0 - smoothstep(-aa, aa, docDist);
        float topSheen = saturate(0.50 - q.y * 0.65);
        float3 glassFill = mix(float3(0.165, 0.165, 0.180), float3(0.225, 0.220, 0.240), topSheen);
        outCol = ihCompositeOver(outCol, glassFill, docCov * 0.82);

        // Subtle glass rim + folded corner crease.
        float rim = 1.0 - smoothstep(0.0, 0.018 + aa, abs(docDist));
        float3 rimCol = mix(float3(0.55, 0.55, 0.60), float3(1.0, 0.96, 0.98), topSheen * 0.65);
        outCol = ihCompositeOver(outCol, rimCol, rim * (0.18 + 0.16 * topSheen));

        float2 foldCorner = float2(0.24, -0.38);
        float f1 = ihSdSegment(q, float2(0.24, -0.72), foldCorner);
        float f2 = ihSdSegment(q, foldCorner, float2(0.58, -0.38));
        float crease = (1.0 - smoothstep(0.008, 0.018 + aa, min(f1, f2))) * docCov;
        outCol = ihCompositeOver(outCol, float3(0.70, 0.70, 0.75), crease * 0.30);

        barScale = 0.66;
        barOffset = float2(0.0, 0.07);
    }

    float2 bq = (q - barOffset) / barScale;
    float barSpacing = 0.195;
    float barHalfW = 0.056;
    float glowAccum = 0.0;
    float barCov = 0.0;
    float barTopGrad = 0.0;
    float barHighlight = 0.0;

    for (int i = 0; i < 5; ++i) {
        float fi = float(i) - 2.0;
        float bx = fi * barSpacing;
        float wave = sin(time * 3.1 - fi * 0.85) * 0.095 * motion
                   + cos(time * 1.9 + fi * 1.2) * 0.032 * motion;
        float hh = max(0.10, kImportWaveBaseHalfH[i] + wave * (1.0 - 0.10 * abs(fi)));
        float d = sdRoundBox(bq - float2(bx, 0.0), float2(barHalfW, hh), barHalfW);
        float glow = exp(-max(d, 0.0) * 6.0) * (0.20 + 0.05 * (1.0 - abs(fi) * 0.35));
        glowAccum = max(glowAccum, glow);
        float c = 1.0 - smoothstep(-aa / barScale, aa / barScale, d);
        if (c > barCov) {
            barCov = c;
            barTopGrad = saturate(0.5 - bq.y / max(hh * 2.0, 0.01));
            barHighlight = 1.0 - smoothstep(0.0, 0.04, abs(fi));
        }
    }

    outCol = ihCompositeOver(outCol, core, glowAccum);
    if (barCov > 0.002) {
        float3 barRGB = mix(core, soft, barTopGrad * 0.80);
        barRGB = mix(barRGB, peak, barTopGrad * barTopGrad * (0.48 + 0.24 * barHighlight));
        outCol = ihCompositeOver(outCol, barRGB, barCov);
    }
    return outCol;
}

// Evaluates a borderless rounded-cell grid in O(1), returning local coords for glass shading.
static inline void ihEvalGrid(
    float2 p,
    float2 gridCenter,
    float2 cellCount,
    float2 pitch,
    float2 halfCell,
    float cornerR,
    thread float2& cellIdx,
    thread float2& localPos,
    thread float& dist
) {
    float2 totalSize = cellCount * pitch;
    float2 gridMin = gridCenter - totalSize * 0.5;
    float2 rel = p - gridMin;
    float2 rawIdx = floor(rel / pitch);
    cellIdx = clamp(rawIdx, float2(0.0), cellCount - 1.0);
    float2 cellCenter = gridMin + (cellIdx + 0.5) * pitch;
    localPos = p - cellCenter;
    dist = sdRoundBox(localPos, halfCell, cornerR);
}

// Phase 1: Prepare — floating waveform left, subtle luminous arrow center, constellation of floating tiles right.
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
    float4 col = ihRenderWaveform(p, float2(-1.46, 0.0), 0.88, time, motion, aa, core, soft, peak, false);

    // Clean minimal arrow with traveling light pulse.
    float shaftD = ihSdSegment(p, float2(-0.46, 0.0), float2(0.18, 0.0));
    float head1 = ihSdSegment(p, float2(0.02, -0.14), float2(0.18, 0.0));
    float head2 = ihSdSegment(p, float2(0.02,  0.14), float2(0.18, 0.0));
    float arrowD = min(shaftD, min(head1, head2));
    float pulseU = motion > 0.01 ? fract(time * 0.72) : 0.55;
    float pulseX = mix(-0.48, 0.22, pulseU);
    float pulseGlow = exp(-pow((p.x - pulseX) * 4.5, 2.0)) * 0.55;
    col = ihCompositeOver(col, core, exp(-max(arrowD, 0.0) * 14.0) * (0.14 + 0.24 * pulseGlow));
    float arrowCov = 1.0 - smoothstep(0.016, 0.028 + aa, arrowD);
    col = ihCompositeOver(col, mix(float3(0.46, 0.46, 0.50), peak, 0.30 + 0.70 * pulseGlow), arrowCov);

    // Floating constellation of rounded-square listening tiles (no outer box).
    float haloR = length((p - float2(1.46, 0.0)) * float2(0.85, 1.25));
    col = ihCompositeOver(col, core, exp(-haloR * haloR * 1.4) * 0.16);

    float activeThreshold = 0.35 + 0.65 * saturate(progress);
    for (int i = 0; i < 10; ++i) {
        float fi = float(i);
        float seed = ihHash21(float2(fi * 4.7, 9.3));
        float2 drift = float2(
            sin(time * 1.35 + seed * 6.28) * 0.024,
            cos(time * 1.60 + seed * 9.1) * 0.028
        ) * motion;
        float2 tp = kImportPrepareTilePos[i] + drift;
        float2 halfS = float2(0.115, 0.115);
        float2 lp = p - tp;
        float d = sdRoundBox(lp, halfS, 0.032);
        bool isDarkTile = (i == 1 || i == 7 || i == 8);
        float lit = isDarkTile ? 0.0 : smoothstep(fi / 10.0 - 0.20, fi / 10.0 + 0.14, activeThreshold);
        float3 baseCol = isDarkTile
            ? float3(0.24, 0.24, 0.26)
            : mix(float3(0.24, 0.20, 0.22), ihHeatColor(0.55 + 0.42 * seed, core, soft, peak), lit);
        col = ihCompositeOver(col, core, exp(-max(d, 0.0) * 10.0) * 0.22 * lit);
        float cov = 1.0 - smoothstep(-aa, aa, d);
        if (cov > 0.002) {
            float3 shaded = ihShadeGlassTile(baseCol, lp, halfS, d, aa, lit * 0.35);
            col = ihCompositeOver(col, shaded, cov * (isDarkTile ? 0.72 : (0.58 + 0.42 * lit)));
        }
    }
    return col;
}

// Phase 2: Read — waveform left, dense streaming particle arc, borderless 11x5 record matrix right.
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
    float4 col = ihRenderWaveform(p, float2(-2.22, 0.0), 0.84, time, motion, aa, core, soft, peak, false);

    // Rich flowing stream of 14 glowing rounded tiles arcing from waveform into the floating matrix.
    for (int i = 0; i < 14; ++i) {
        float fi = float(i);
        float seed = ihHash21(float2(fi * 5.3, 2.7));
        float lane = (seed - 0.5) * 1.85;
        float speed = 0.62 + 0.26 * seed;
        float u = motion > 0.01 ? fract(time * speed + fi / 14.0) : fract(0.08 + fi / 14.0);
        float sx = mix(-1.58, -0.32, u);
        float arc = sin(u * M_PI_F) * lane * 0.44 + sin(u * 4.5 - time * 2.4 + fi) * 0.055 * motion;
        float fade = smoothstep(0.0, 0.16, u) * (1.0 - smoothstep(0.84, 1.0, u));
        float sz = mix(0.034, 0.068, smoothstep(0.0, 0.75, u));
        float2 lp = p - float2(sx, arc);
        float d = sdRoundBox(lp, float2(sz, sz * 0.82), sz * 0.30);
        col = ihCompositeOver(col, core, exp(-max(d, 0.0) * 12.0) * 0.32 * fade);
        float cov = 1.0 - smoothstep(-aa, aa, d);
        if (cov > 0.002) {
            float3 pc = mix(float3(0.45, 0.20, 0.27), mix(core, peak, 0.35 + 0.45 * seed), fade);
            col = ihCompositeOver(col, pc, cov * (0.35 + 0.65 * fade));
        }
    }

    // Borderless 11x5 horizontal listening-record matrix assembling smoothly left-to-right.
    float2 matrixCenter = float2(1.08, 0.0);
    float2 colsRows = float2(11.0, 5.0);
    float2 pitch = float2(0.242, 0.232);
    float2 halfCell = float2(0.090, 0.082);
    float haloR = length((p - matrixCenter) * float2(0.55, 1.05));
    col = ihCompositeOver(col, core, exp(-haloR * haloR * 1.45) * 0.18);

    float2 idx;
    float2 lp;
    float cellD;
    ihEvalGrid(p, matrixCenter, colsRows, pitch, halfCell, 0.026, idx, lp, cellD);
    float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
    if (cellCov > 0.002) {
        float seed = ihHash21(idx + float2(11.3, 4.7));
        float frontier = 0.24 + 0.76 * saturate(progress);
        float colNorm = (idx.x + 0.5) / colsRows.x;
        float lit = 1.0 - smoothstep(frontier - 0.18, frontier + 0.06, colNorm + (seed - 0.5) * 0.08);
        float df = (colNorm - frontier) * 8.0;
        float edgePulse = exp(-df * df) * 0.48;
        float shimmer = 0.07 * sin(time * 2.8 + idx.x * 0.65 + idx.y * 1.0) * motion;
        float heat = saturate(0.26 + 0.68 * seed + shimmer + edgePulse * 0.35);
        float3 emptyWell = float3(0.165, 0.145, 0.158);
        float3 baseCol = mix(emptyWell, ihHeatColor(heat, core, soft, peak), lit);
        baseCol = mix(baseCol, peak, edgePulse * lit * 0.42);
        float3 shaded = ihShadeGlassTile(baseCol, lp, halfCell, cellD, aa, edgePulse * lit);
        col = ihCompositeOver(col, shaded, cellCov * mix(0.50, 0.98, lit));
    }
    return col;
}

// Phase 3: Merge — raw record matrix left condensing into crisp 4x4 library clusters right (borderless).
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
    float haloR = length(p * float2(0.45, 1.05));
    col = ihCompositeOver(col, core, exp(-haloR * haloR * 1.4) * 0.22);

    float settle = smoothstep(0.0, 1.0, saturate(progress));

    // Left: muted source record grid feeding into the merge stream.
    float2 srcCenter = float2(-1.68, 0.0);
    float2 srcIdx, srcLP;
    float srcD;
    ihEvalGrid(p, srcCenter, float2(7.0, 5.0), float2(0.218, 0.218), float2(0.080, 0.078), 0.024, srcIdx, srcLP, srcD);
    float srcCov = 1.0 - smoothstep(-aa, aa, srcD);
    if (srcCov > 0.002) {
        float seed = ihHash21(srcIdx + float2(3.1, 8.9));
        float fade = mix(0.70, 0.32, srcIdx.x / 7.0);
        float3 baseCol = ihHeatColor(0.18 + 0.38 * seed, core, soft, peak);
        col = ihCompositeOver(col, baseCol, srcCov * fade);
    }

    // Center: loose tiles pulling magnetically into alignment.
    for (int i = 0; i < 9; ++i) {
        float fi = float(i);
        float seed = ihHash21(float2(fi * 6.7, 1.9));
        float u = motion > 0.01 ? fract(time * 0.65 + fi / 9.0) : (0.18 + fi * 0.08);
        float sx = mix(-0.78, 0.32, u);
        float sy = (seed - 0.5) * 0.82 * (1.0 - 0.45 * u) + sin(time * 2.2 + fi) * 0.04 * motion;
        float fade = smoothstep(0.0, 0.18, u) * (1.0 - smoothstep(0.82, 1.0, u));
        float2 lp = p - float2(sx, sy);
        float d = sdRoundBox(lp, float2(0.072, 0.072), 0.022);
        col = ihCompositeOver(col, core, exp(-max(d, 0.0) * 11.0) * 0.22 * fade);
        float cov = 1.0 - smoothstep(-aa, aa, d);
        if (cov > 0.002) {
            float3 tc = ihHeatColor(0.32 + 0.60 * seed, core, soft, peak);
            col = ihCompositeOver(col, ihShadeGlassTile(tc, lp, float2(0.072), d, aa, 0.25), cov * (0.40 + 0.60 * fade));
        }
    }

    // Right: two crisp 4x4 organized library mosaic blocks (no outer boxes!).
    float clusterX[2] = { 0.88, 2.02 };
    float spread = mix(1.12, 1.0, settle);
    for (int c = 0; c < 2; ++c) {
        float fc = float(c);
        float2 center = float2(clusterX[c], 0.0);
        float2 pitch = float2(0.222 * spread, 0.222 * spread);
        float2 halfCell = float2(0.088, 0.088);
        float2 idx, lp;
        float cellD;
        ihEvalGrid(p, center, float2(4.0, 4.0), pitch, halfCell, 0.024, idx, lp, cellD);
        float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
        if (cellCov > 0.002) {
            float seed = ihHash21(idx + float2(fc * 7.3 + 2.1, fc * 3.7 + 5.3));
            float diag = (idx.x + idx.y) / 6.0;
            float sweepPos = fract(time * 0.48 + fc * 0.35);
            float ds = (diag - sweepPos) * 5.0;
            float pulse = exp(-ds * ds) * 0.34 * motion;
            float heat = saturate(0.42 + seed * 0.52 + pulse);
            float3 baseCol = ihHeatColor(heat, core, soft, peak);
            col = ihCompositeOver(col, ihShadeGlassTile(baseCol, lp, halfCell, cellD, aa, pulse), cellCov);
        }
    }
    return col;
}

// Crisp linear-interpolated sparkline over 14 musical-activity knots (matches real chart contour).
static inline float ihSparklineY(float tNorm) {
    float u = saturate(tNorm) * 13.0;
    int i0 = min(12, int(floor(u)));
    float f = u - float(i0);
    return mix(kImportSparklineKnots[i0], kImportSparklineKnots[i0 + 1], f);
}

// Phase 4: Build — borderless crimson calendar heatmap (left) + hairline + glowing sparkline (right).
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
    float fillProg = 0.30 + 0.70 * saturate(progress);

    // Soft ambient crimson glow behind heatmap & sparkline.
    col = ihCompositeOver(col, core, exp(-dot((p - float2(-1.35, 0.0)) * float2(0.85, 1.3), (p - float2(-1.35, 0.0)) * float2(0.85, 1.3)) * 1.4) * 0.18);
    col = ihCompositeOver(col, core, exp(-dot((p - float2(1.30, 0.05)) * float2(0.75, 1.3), (p - float2(1.30, 0.05)) * float2(0.75, 1.3)) * 1.4) * 0.14);

    // Left: borderless 7x5 crimson calendar heatmap lighting up left-to-right.
    float2 idx, lp;
    float cellD;
    ihEvalGrid(p, float2(-1.38, 0.0), float2(7.0, 5.0), float2(0.258, 0.244), float2(0.104, 0.096), 0.030, idx, lp, cellD);
    float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
    if (cellCov > 0.002) {
        float seed = ihHash21(idx + float2(5.1, 13.7));
        float colBias = idx.x / 6.0;
        float lit = 1.0 - smoothstep(fillProg - 0.22, fillProg + 0.06, colBias);
        float pulse = 0.07 * sin(time * 2.5 + idx.x * 0.7 - idx.y * 0.8) * motion;
        float heat = saturate(mix(0.12, 0.92, colBias * 0.65 + seed * 0.35) + pulse);
        float3 wellCol = float3(0.16, 0.13, 0.145);
        float3 baseCol = mix(wellCol, ihHeatColor(heat, core, soft, peak), lit);
        col = ihCompositeOver(col, ihShadeGlassTile(baseCol, lp, float2(0.104, 0.096), cellD, aa, lit * 0.25), cellCov * mix(0.60, 0.98, lit));
    }

    // Center whisper-fine hairline divider.
    float sepD = ihSdSegment(p, float2(-0.18, -0.62), float2(-0.18, 0.62));
    col = ihCompositeOver(col, float3(1.0, 0.95, 0.97), (1.0 - smoothstep(0.004, 0.011 + aa, sepD)) * 0.14);

    // Right: glowing crimson sparkline with horizontal guide lines, soft area wash, and crisp nodes.
    float xStart = 0.18;
    float xEnd = 2.48;
    float baseY = 0.54;
    float drawEndT = 0.38 + 0.62 * saturate(progress);

    for (int g = 0; g < 4; ++g) {
        float gy = mix(-0.46, 0.54, float(g) / 3.0);
        float gd = ihSdSegment(p, float2(xStart, gy), float2(xEnd, gy));
        col = ihCompositeOver(col, float3(1.0, 1.0, 1.0), (1.0 - smoothstep(0.003, 0.009 + aa, gd)) * 0.06);
    }

    float tHere = (p.x - xStart) / (xEnd - xStart);
    float curveYHere = ihSparklineY(tHere) + sin(time * 2.2 + tHere * 7.0) * 0.014 * motion;
    if (tHere >= 0.0 && tHere <= drawEndT && p.y >= curveYHere && p.y <= baseY) {
        float depth = saturate((baseY - p.y) / max(baseY - curveYHere, 0.08));
        float areaAlpha = depth * sqrt(depth) * 0.32 * smoothstep(drawEndT, drawEndT - 0.05, tHere);
        col = ihCompositeOver(col, core, areaAlpha);
    }

    float minCurveD = 10.0;
    float2 prevPt = float2(xStart, ihSparklineY(0.0) + sin(time * 2.2) * 0.014 * motion);
    for (int s = 1; s <= 13; ++s) {
        float curT = float(s) / 13.0;
        if (curT > drawEndT) {
            float prevT = float(s - 1) / 13.0;
            if (drawEndT > prevT) {
                float curX = mix(xStart, xEnd, drawEndT);
                float curY = ihSparklineY(drawEndT) + sin(time * 2.2 + drawEndT * 7.0) * 0.014 * motion;
                minCurveD = min(minCurveD, ihSdSegment(p, prevPt, float2(curX, curY)));
            }
            break;
        }
        float curX = mix(xStart, xEnd, curT);
        float curY = ihSparklineY(curT) + sin(time * 2.2 + curT * 7.0) * 0.014 * motion;
        float2 curPt = float2(curX, curY);
        minCurveD = min(minCurveD, ihSdSegment(p, prevPt, curPt));
        prevPt = curPt;
    }
    col = ihCompositeOver(col, core, exp(-max(minCurveD, 0.0) * 12.0) * 0.36);
    float strokeCov = 1.0 - smoothstep(0.014, 0.028 + aa, minCurveD);
    col = ihCompositeOver(col, mix(soft, peak, 0.45), strokeCov);

    // Crisp hollow-center nodes at the 14 knots (matches reference sparkline).
    for (int i = 0; i < 14; ++i) {
        float nt = float(i) / 13.0;
        if (nt <= drawEndT + 0.01) {
            float nx = mix(xStart, xEnd, nt);
            float ny = ihSparklineY(nt) + sin(time * 2.2 + nt * 7.0) * 0.014 * motion;
            float nd = length(p - float2(nx, ny));
            float vis = smoothstep(nt - 0.04, nt + 0.01, drawEndT);
            float ring = 1.0 - smoothstep(0.010, 0.020 + aa, abs(nd - 0.036));
            float centerDot = 1.0 - smoothstep(0.020, 0.030 + aa, nd);
            col = ihCompositeOver(col, float3(0.09, 0.08, 0.09), centerDot * vis);
            col = ihCompositeOver(col, peak, ring * vis);
        }
    }
    return col;
}

// Phase 5: Ready — borderless glowing crimson calendar heatmap hero + crimson checkmark medallion.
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
    float2 colsRows = float2(7.0, 5.0);
    float2 pitch = float2(0.285, 0.258);
    float2 halfCell = float2(0.114, 0.102);

    // Soft crimson halo behind the floating heatmap.
    float haloR = length((p - center) * float2(0.72, 1.05));
    float auraBreath = 1.0 + 0.05 * sin(time * 1.6) * motion;
    col = ihCompositeOver(col, core, exp(-haloR * haloR * 1.45) * 0.26 * auraBreath);

    float2 idx, lp;
    float cellD;
    ihEvalGrid(p, center, colsRows, pitch, halfCell, 0.034, idx, lp, cellD);
    float cellCov = 1.0 - smoothstep(-aa, aa, cellD);
    if (cellCov > 0.002) {
        float seed = ihHash21(idx + float2(19.1, 3.3));
        float colGrad = idx.x / 6.0;
        float wave = 0.04 * sin(time * 1.8 + idx.x * 0.55 + idx.y * 0.7) * motion;
        float heat = saturate(mix(0.14, 0.96, colGrad * 0.62 + seed * 0.38) + wave);
        float3 baseCol = ihHeatColor(heat, core, soft, peak);
        float sheen = saturate(1.0 - abs((idx.x + idx.y) * 0.14 - 0.85)) * 0.28;
        col = ihCompositeOver(col, ihShadeGlassTile(baseCol, lp, halfCell, cellD, aa, sheen), cellCov);
    }

    // Crisp circular crimson checkmark badge in lower-right corner (obsidian cutout ring).
    float2 badgeCenter = float2(0.96, 0.56);
    float badgeR = 0.26;
    float bd = length(p - badgeCenter) - badgeR;
    float3 badgeCore = mix(core, float3(0.88, 0.28, 0.24), failed);
    float3 badgeLight = mix(soft, float3(1.0, 0.54, 0.48), failed);

    col = ihCompositeOver(col, float3(0.07843, 0.07843, 0.08627), 1.0 - smoothstep(0.035, 0.060 + aa, bd));
    col = ihCompositeOver(col, badgeCore, exp(-max(bd, 0.0) * 7.0) * 0.38);

    float discCov = 1.0 - smoothstep(-aa, aa, bd);
    if (discCov > 0.002) {
        float topGrad = saturate(0.5 - (p.y - badgeCenter.y) / (badgeR * 1.8));
        float3 discCol = mix(badgeCore * 0.78, badgeLight, 0.25 + 0.55 * topGrad);
        col = ihCompositeOver(col, discCol, discCov);
    }
    float ringCov = 1.0 - smoothstep(0.0, 0.020 + aa, abs(bd + 0.010));
    col = ihCompositeOver(col, mix(peak, float3(1.0), 0.35), ringCov * 0.75);

    float2 bp = p - badgeCenter;
    float glyphD;
    if (failed > 0.5) {
        glyphD = min(
            ihSdSegment(bp, float2(-0.085, -0.085), float2(0.085, 0.085)),
            ihSdSegment(bp, float2(-0.085,  0.085), float2(0.085, -0.085))
        );
    } else {
        glyphD = min(
            ihSdSegment(bp, float2(-0.105, 0.010), float2(-0.025, 0.090)),
            ihSdSegment(bp, float2(-0.025, 0.090), float2( 0.120, -0.080))
        );
    }
    float glyphCov = 1.0 - smoothstep(0.028, 0.040 + aa, glyphD);
    col = ihCompositeOver(col, float3(0.99, 0.99, 1.0), glyphCov);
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
    float phase = clamp(uniforms.phase, 0.0, 5.0);
    // Select phase (0) is a compact vertical emblem; active phases (1..5) span wide horizontal compositions.
    float selectScale = max(min(size.y * 0.54, size.x * 0.42), 1.0);
    float stageScale = max(min(size.y * 0.50, size.x * 0.195), 1.0);
    float scale = mix(selectScale, stageScale, smoothstep(0.0, 0.85, phase));
    float2 p = (in.logicalPos - size * 0.5) / scale;
    float aa = max(fwidth(p.x) * 0.85, 0.007);

    float failed = saturate(uniforms.failed);
    float motion = (1.0 - saturate(uniforms.reducedMotion)) * mix(1.0, 0.18, failed);
    float energy = saturate(uniforms.intensity);
    float prog = saturate(uniforms.stageProgress);
    float t = uniforms.time;

    // Crimson / raspberry palette (NO purple, NO amber). Subtle coral shift on failure.
    float3 core = mix(float3(0.980, 0.220, 0.341), float3(1.000, 0.541, 0.478), failed * 0.72); // #FA3857 -> #FF8A7A
    float3 soft = mix(float3(1.000, 0.384, 0.482), float3(1.000, 0.706, 0.659), failed * 0.62); // #FF627B
    float3 peak = mix(float3(1.000, 0.537, 0.612), float3(1.000, 0.812, 0.776), failed * 0.52); // #FF899C

    // Pure premultiplied transparent output so the hero blends seamlessly over any surface with zero inset box.
    float2 uv = in.logicalPos / size;
    float edgeMask = smoothstep(0.0, 0.12, min(uv.x, 1.0 - uv.x))
                   * smoothstep(0.0, 0.12, min(uv.y, 1.0 - uv.y));
    float dome = exp(-dot(p * float2(0.42, 0.80), p * float2(0.42, 0.80)) * 1.65) * edgeMask;
    float bloomAlpha = 0.085 * dome * smoothstep(0.15, 0.9, phase);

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

    hero *= (0.58 + 0.42 * energy) * edgeMask;

    float3 bloomRGB = core * bloomAlpha;
    float3 finalRGB = hero.rgb + bloomRGB * (1.0 - hero.a);
    float finalAlpha = saturate(hero.a + bloomAlpha * (1.0 - hero.a));
    return float4(finalRGB, finalAlpha);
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
