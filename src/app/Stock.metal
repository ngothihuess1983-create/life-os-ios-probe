#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Stationary fibres stay in paper space when a ticket is rotated.
[[ stitchable ]] half4 stock(float2 p, half4 ink) {
    float2 cell = floor(p * float2(1.35, 2.4));
    float grain = fract(52.982 * fract(dot(cell, float2(0.06711, 0.005837))));
    half fleck = half((grain - 0.5) * 0.034);
    return half4(clamp(ink.rgb + fleck * ink.a, half3(0), half3(ink.a)), ink.a);
}

// A finite wave packet. Displace the printed calendar and light the near slope.
[[ stitchable ]] half4 pool(float2 p, SwiftUI::Layer layer, float2 touch, float t) {
    float2 delta = p - touch;
    float radius = length(delta);
    float x = radius - t * 390.0;
    float envelope = exp(-x*x / 1720.0) * (1.0 - smoothstep(0.28, 1.12, t));
    float2 dir = delta / max(radius, 1.0);
    half4 c = layer.sample(p + dir * (3.6 * sin(x * 0.22) * envelope));
    half light = half(0.11 * envelope * cos(x * 0.22) * dot(dir, float2(-0.52, -0.85)));
    return half4(clamp(c.rgb + c.a * light, half3(0), half3(c.a)), c.a);
}

// MARK: - M4 Sky-in-Pool (天光入池) procedural helpers

static inline float skyHash12(float2 p) {
    float3 p3 = fract(float3(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float2 skyHash22(float2 p) {
    float3 p3 = fract(float3(p.x, p.y, p.x) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

static inline float skyNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = skyHash12(i);
    float b = skyHash12(i + float2(1.0, 0.0));
    float c = skyHash12(i + float2(0.0, 1.0));
    float d = skyHash12(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float skyFbm(float2 p) {
    float sum = 0.0;
    float amp = 0.52;
    for (int i = 0; i < 3; ++i) {
        sum += amp * skyNoise(p);
        p = float2(0.80 * p.x - 0.60 * p.y, 0.60 * p.x + 0.80 * p.y) * 2.04 + float2(17.1, 31.7);
        amp *= 0.5;
    }
    return sum;
}

static inline float2 skyRotate(float2 v, float angle) {
    float s = sin(angle);
    float c = cos(angle);
    return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

// Segment SDF for anti-aliased rain streaks.
static inline float skySegDist(float2 p, float2 a, float2 b) {
    float2 pa = p - a;
    float2 ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-5), 0.0, 1.0);
    return length(pa - ba * h);
}

// Exact regular hexagon SDF for crisp snow crystals.
static inline float skyHexDist(float2 p, float r) {
    const float3 k = float3(-0.866025404, 0.5, 0.577350269);
    p = abs(p);
    p -= 2.0 * min(dot(k.xy, p), 0.0) * k.xy;
    p -= float2(clamp(p.x, -k.z * r, k.z * r), r);
    return length(p) * sign(p.y);
}

struct SkyRainSample {
    float streak;
    float2 disp;
};

// Slanted SDF raindrop streaks with localized lensing refraction.
static inline SkyRainSample skyRainStreaks(
    float2 aspectUV,
    float t,
    float cols,
    float rows,
    float speed,
    float slant,
    float density,
    float seed
) {
    float2 sheared = float2(aspectUV.x - aspectUV.y * slant, aspectUV.y);
    float2 grid = float2(sheared.x * cols, sheared.y * rows - t * speed);
    float2 id = floor(grid);
    float2 f = fract(grid) - 0.5;

    float2 rnd = skyHash22(id + seed);
    float active = step(1.0 - density, rnd.x);
    float xOff = (rnd.y - 0.5) * 0.58;
    float yOff = (fract(rnd.x * 17.3) - 0.5) * 0.24;
    float halfLen = mix(0.14, 0.30, fract(rnd.y * 13.7));
    float2 q = f - float2(xOff, yOff);

    float d = skySegDist(q, float2(0.0, -halfLen), float2(0.0, halfLen));
    float width = mix(0.022, 0.036, fract(rnd.x * 9.1));
    float tailFade = smoothstep(-halfLen, halfLen, q.y);
    float body = (1.0 - smoothstep(width * 0.35, width * 1.45, d)) * mix(0.28, 1.0, tailFade);

    // Rounded droplet head catches a crisp highlight and refracts the layer slightly.
    float headD = length((q - float2(0.0, halfLen)) * float2(1.0, 1.4));
    float head = 1.0 - smoothstep(width * 0.7, width * 2.1, headD);

    float alpha = active * clamp(body + head * 0.65, 0.0, 1.0);
    float2 refractDir = float2(q.x, q.y - halfLen);
    float2 disp = refractDir * (alpha * 2.4);
    SkyRainSample out;
    out.streak = alpha;
    out.disp = disp;
    return out;
}

struct SkyRippleSample {
    float glint;
    float2 disp;
};

// Expanding concentric water-surface splash ripples from raindrop impacts.
static inline SkyRippleSample skySurfaceRipples(
    float2 aspectUV,
    float t,
    float gridScale,
    float cadence,
    float maxRadius,
    float rings,
    float strength,
    float seed
) {
    float2 scaled = aspectUV * gridScale;
    float2 baseId = floor(scaled);
    float2 cellUV = fract(scaled);

    float glintSum = 0.0;
    float2 dispSum = float2(0.0);

    for (int oy = -1; oy <= 1; ++oy) {
        for (int ox = -1; ox <= 1; ++ox) {
            float2 cell = baseId + float2(float(ox), float(oy));
            float2 h = skyHash22(cell + seed);
            float cycle = t * cadence + h.x * 6.0;
            float phase = fract(cycle);
            float epoch = floor(cycle);
            float2 pos = skyHash22(cell + float2(epoch * 19.37 + seed)) * 0.64 + 0.18;
            float2 delta = (cellUV - (float2(float(ox), float(oy)) + pos));
            float dist = length(delta);

            float radius = phase * maxRadius;
            float ringDelta = dist - radius;
            float env = exp(-ringDelta * ringDelta / 0.0045) * (1.0 - phase) * (1.0 - phase) * smoothstep(0.0, 0.08, phase);
            float wave = sin(ringDelta * rings);
            float slope = cos(ringDelta * rings);
            float2 dir = delta / max(dist, 0.002);

            dispSum += dir * (wave * env * strength);
            glintSum += max(0.0, slope * dot(dir, float2(-0.55, -0.83))) * env;
        }
    }

    SkyRippleSample out;
    out.glint = glintSum;
    out.disp = dispSum;
    return out;
}

// 6-fold rotating hexagonal / dendritic crystal or soft bokeh snowflake layer.
static inline float skySnowLayer(
    float2 aspectUV,
    float t,
    float scale,
    float fallSpeed,
    float swayAmp,
    float crystalDetail,
    float seed
) {
    float2 uv = aspectUV * scale;
    uv.y -= t * fallSpeed;
    uv.x += sin(uv.y * 0.55 + t * 0.75 + seed) * swayAmp;

    float2 id = floor(uv);
    float2 f = fract(uv) - 0.5;
    float2 h = skyHash22(id + seed);
    float present = step(0.32, h.x);

    float2 offset = (h - 0.5) * 0.56;
    offset.x += sin(t * (1.1 + h.y) + h.x * 6.28318) * 0.12;
    float2 q = f - offset;

    float size = mix(0.045, 0.095, fract(h.x * 13.1));
    float spin = t * mix(-1.4, 1.4, h.y) + h.x * 6.28318;
    float2 qr = skyRotate(q, spin);

    // Soft circular bokeh core for far flakes, blended with crisp rotating hex/star crystal for near flakes.
    float disc = 1.0 - smoothstep(size * 0.35, size * 1.15, length(qr));
    float hex = 1.0 - smoothstep(-0.008, 0.018, skyHexDist(qr, size * 0.72));

    // Three crossed axes create a delicate 6-point snow star inside the crystal radius.
    float2 r60 = skyRotate(qr, 1.04719755);
    float2 r120 = skyRotate(qr, 2.09439510);
    float arm1 = 1.0 - smoothstep(size * 0.08, size * 0.22, abs(qr.y));
    float arm2 = 1.0 - smoothstep(size * 0.08, size * 0.22, abs(r60.y));
    float arm3 = 1.0 - smoothstep(size * 0.08, size * 0.22, abs(r120.y));
    float spokes = max(arm1, max(arm2, arm3)) * (1.0 - smoothstep(size * 0.65, size * 1.12, length(qr)));
    float crystal = clamp(hex * 0.55 + spokes * 0.85, 0.0, 1.0);

    float shape = mix(disc, crystal, crystalDetail);
    float shimmer = mix(0.75, 1.0, 0.5 + 0.5 * sin(t * 2.1 + h.y * 12.0));
    return present * shape * shimmer;
}

// MARK: - M4 「天光入池」 9-mode Sky & Weather Water-Pool Shader
// weatherCode: <0=off, 0=clearDay, 1=clearNight, 2=partlyCloudy, 3=overcast,
//              4=fog, 5=lightRain, 6=heavyRain, 7=thunderstorm, 8=snow
[[ stitchable ]] half4 skyPool(float2 p, SwiftUI::Layer layer, float2 size, float2 touch, float rippleT, float time, float weatherCode, float darkMode) {
    const bool rippleActive = (rippleT > 0.0001 && rippleT < 1.12);
    const bool weatherActive = (weatherCode >= 0.0 && weatherCode <= 8.0 && weatherCode == floor(weatherCode));
    if (!rippleActive && !weatherActive) {
        return layer.sample(p);
    }

    float2 totalDisp = float2(0.0);
    float rippleLight = 0.0;

    if (rippleActive) {
        float2 delta = p - touch;
        float radius = length(delta);
        float x = radius - rippleT * 390.0;
        float envelope = exp(-x * x / 1720.0) * (1.0 - smoothstep(0.28, 1.12, rippleT));
        float2 dir = delta / max(radius, 1.0);
        totalDisp += dir * (3.2 * sin(x * 0.22) * envelope);
        rippleLight = 0.11 * envelope * cos(x * 0.22) * dot(dir, float2(-0.52, -0.85));
    }

    if (!weatherActive || size.x <= 1.0 || size.y <= 1.0) {
        float dLen = length(totalDisp);
        if (dLen > 3.8) totalDisp *= (3.8 / dLen);
        half4 c = layer.sample(p + totalDisp);
        return half4(clamp(c.rgb + c.a * half(rippleLight), half3(0.0), half3(c.a)), c.a);
    }

    float2 uv = p / size;
    float aspect = size.x / size.y;
    float2 aspectUV = float2((uv.x - 0.5) * aspect + 0.5, uv.y);
    float dark = clamp(darkMode, 0.0, 1.0);
    float t = fmod(max(time, 0.0), 3600.0);
    int mode = clamp(int(floor(weatherCode + 0.5)), 0, 8);

    float3 atmTint = float3(0.0);
    float atmMix = 0.0;
    float3 addGlow = float3(0.0);

    if (mode == 0) {
        // 0: clearDay — warm diagonal Tyndall sunbeams + delicate sunlit pool caustics.
        float2 sunPos = float2(0.86, 0.06);
        float2 toSun = float2((uv.x - sunPos.x) * aspect, uv.y - sunPos.y);
        float sunGlow = exp(-dot(toSun, toSun) * 3.2);

        float shaftCoord = uv.x * 5.2 + uv.y * 3.1;
        float rayA = 0.5 + 0.5 * sin(shaftCoord * 1.45 - t * 0.22);
        float rayB = 0.5 + 0.5 * sin(shaftCoord * 2.70 + t * 0.16 + 1.3);
        float rayMod = skyFbm(float2(shaftCoord * 0.55, uv.y * 1.4 - t * 0.06));
        float falloff = (1.0 - smoothstep(-0.05, 1.15, uv.y)) * smoothstep(-0.15, 0.95, uv.x);
        float beams = (rayA * 0.6 + rayB * 0.4) * smoothstep(0.28, 0.85, rayMod) * falloff;

        float caustic = sin(uv.x * 16.0 + t * 0.75 + sin(uv.y * 11.0 - t * 0.5)) *
                        cos(uv.y * 14.0 - t * 0.62 + cos(uv.x * 9.0 + t * 0.4));
        float causticGlow = smoothstep(0.55, 0.98, caustic) * (0.25 + 0.75 * uv.y);
        totalDisp += float2(caustic, -caustic * 0.7) * 0.35;

        float3 sunCol = mix(float3(1.00, 0.93, 0.76), float3(1.00, 0.82, 0.54), dark);
        float3 waterCol = mix(float3(0.76, 0.92, 1.00), float3(0.42, 0.68, 0.86), dark);
        addGlow += sunCol * (sunGlow * mix(0.18, 0.14, dark) + beams * mix(0.16, 0.13, dark));
        addGlow += waterCol * (causticGlow * mix(0.06, 0.07, dark));
    } else if (mode == 1) {
        // 1: clearNight — crescent moon reflection in water + 2-layer twinkling stars.
        float2 moonCenter = float2(0.5 + 0.34 * aspect, 0.17);
        float2 md = aspectUV - moonCenter;
        float outer = 1.0 - smoothstep(0.062, 0.068, length(md));
        float bite = 1.0 - smoothstep(0.052, 0.060, length(md - float2(0.026, -0.014)));
        float crescent = clamp(outer - bite, 0.0, 1.0);
        float moonHalo = exp(-dot(md, md) * 34.0);

        // Soft moonbeam shimmer column reflected across the lower water surface.
        float reflX = abs(aspectUV.x - moonCenter.x + sin(uv.y * 28.0 - t * 1.1) * 0.015);
        float reflMask = smoothstep(0.22, 0.95, uv.y) * exp(-reflX * reflX * 120.0);
        float reflRipple = 0.5 + 0.5 * sin(uv.y * 54.0 - t * 1.8);
        float moonReflection = reflMask * reflRipple * 0.20;

        float stars = 0.0;
        for (int layerIdx = 0; layerIdx < 2; ++layerIdx) {
            float scale = (layerIdx == 0) ? 14.0 : 23.0;
            float2 sg = aspectUV * scale;
            float2 sid = floor(sg);
            float2 sf = fract(sg) - 0.5;
            float2 sh = skyHash22(sid + float2(float(layerIdx) * 41.0, 7.3));
            float hasStar = step(layerIdx == 0 ? 0.72 : 0.78, sh.x);
            float2 sq = sf - (sh - 0.5) * 0.62;
            float sd = length(sq);
            float core = 1.0 - smoothstep(0.025, 0.085, sd);
            float crossH = (1.0 - smoothstep(0.0, 0.022, abs(sq.y))) * (1.0 - smoothstep(0.0, 0.16, abs(sq.x)));
            float crossV = (1.0 - smoothstep(0.0, 0.022, abs(sq.x))) * (1.0 - smoothstep(0.0, 0.16, abs(sq.y)));
            float sparkle = (layerIdx == 0) ? (crossH + crossV) * 0.45 : 0.0;
            float twinkle = 0.5 + 0.5 * sin(t * (1.6 + sh.y * 2.8) + sh.x * 19.0);
            stars += hasStar * (core + sparkle) * twinkle * (1.0 - smoothstep(0.05, 0.95, uv.y));
        }

        float3 moonCol = float3(0.94, 0.95, 0.86);
        float3 starCol = float3(0.82, 0.90, 1.00);
        addGlow += moonCol * (crescent * 0.46 + moonHalo * 0.14 + moonReflection);
        addGlow += starCol * (stars * 0.34);
    } else if (mode == 2) {
        // 2: partlyCloudy — soft drifting cumulus clouds with sunlit warm edges.
        float2 p1 = float2(aspectUV.x * 2.6 - t * 0.032, aspectUV.y * 2.6 + 1.4);
        float2 p2 = float2(aspectUV.x * 4.4 - t * 0.018 + 7.2, aspectUV.y * 4.0);
        float c1 = smoothstep(0.42, 0.78, skyFbm(p1));
        float c2 = smoothstep(0.46, 0.82, skyFbm(p2));
        float cloud = clamp(c1 * 0.72 + c2 * 0.40, 0.0, 1.0);
        float rim = smoothstep(0.38, 0.72, skyFbm(p1 + float2(-0.12, -0.10))) - c1;
        rim = max(0.0, rim);

        atmTint = mix(float3(0.96, 0.98, 1.00), float3(0.55, 0.62, 0.72), dark);
        atmMix = cloud * mix(0.20, 0.14, dark);
        addGlow += mix(float3(1.00, 0.96, 0.88), float3(0.75, 0.82, 0.92), dark) * (rim * 0.18);
    } else if (mode == 3) {
        // 3: overcast — gentle layered cloud veil and calm silver water sheen.
        float veilA = skyFbm(float2(aspectUV.x * 2.2 - t * 0.022, aspectUV.y * 3.1));
        float veilB = skyFbm(float2(aspectUV.x * 3.8 + t * 0.014 + 5.1, aspectUV.y * 4.4));
        float veil = smoothstep(0.25, 0.85, veilA * 0.65 + veilB * 0.35);
        float sheen = (0.5 + 0.5 * sin(uv.y * 10.0 - t * 0.42 + veilA * 3.0)) * 0.06;

        atmTint = mix(float3(0.84, 0.87, 0.90), float3(0.40, 0.44, 0.50), dark);
        atmMix = mix(0.08, 0.22, veil) * mix(1.0, 0.75, dark);
        addGlow += mix(float3(0.90, 0.93, 0.96), float3(0.52, 0.58, 0.65), dark) * sheen;
    } else if (mode == 4) {
        // 4: fog — luminous drifting mist ribbons with soft vertical depth haze.
        float m1 = skyFbm(float2(aspectUV.x * 1.7 - t * 0.025, aspectUV.y * 3.6 + 2.1));
        float m2 = skyFbm(float2(aspectUV.x * 2.9 + t * 0.019 + 9.4, aspectUV.y * 5.2));
        float band = smoothstep(0.32, 0.84, m1 * 0.6 + m2 * 0.4);
        float depth = mix(0.35, 1.0, smoothstep(0.05, 0.92, uv.y));
        float mist = band * depth;

        atmTint = mix(float3(0.95, 0.96, 0.95), float3(0.60, 0.66, 0.70), dark);
        atmMix = mist * mix(0.32, 0.22, dark);
        addGlow += mix(float3(0.98, 0.98, 0.96), float3(0.54, 0.60, 0.66), dark) * (mist * 0.08);
    } else if (mode == 5) {
        // 5: lightRain — soft anti-aliased SDF raindrop streaks + surface micro-ripples.
        SkyRainSample r1 = skyRainStreaks(aspectUV, t, 14.0, 4.2, 2.2, 0.16, 0.34, 1.7);
        SkyRainSample r2 = skyRainStreaks(aspectUV, t, 22.0, 6.0, 1.6, 0.14, 0.26, 9.3);
        SkyRippleSample rip = skySurfaceRipples(aspectUV, t, 4.2, 0.44, 0.42, 34.0, 0.85, 3.1);

        totalDisp += r1.disp * 0.35 + rip.disp;
        float streaks = r1.streak * 0.70 + r2.streak * 0.42;
        float3 rainCol = mix(float3(0.84, 0.92, 0.99), float3(0.68, 0.82, 0.96), dark);
        addGlow += rainCol * (streaks * mix(0.24, 0.28, dark) + rip.glint * mix(0.26, 0.32, dark));
        atmTint = mix(float3(0.74, 0.84, 0.92), float3(0.28, 0.40, 0.54), dark);
        atmMix = streaks * 0.08;
    } else if (mode == 6) {
        // 6: heavyRain — denser refracting raindrops + lively concentric splash ripples.
        SkyRainSample r1 = skyRainStreaks(aspectUV, t, 13.0, 3.6, 3.6, 0.24, 0.56, 2.3);
        SkyRainSample r2 = skyRainStreaks(aspectUV, t, 20.0, 5.2, 2.8, 0.22, 0.52, 11.7);
        SkyRainSample r3 = skyRainStreaks(aspectUV, t, 29.0, 7.2, 2.1, 0.20, 0.46, 23.1);
        SkyRippleSample rip1 = skySurfaceRipples(aspectUV, t, 4.8, 0.68, 0.48, 42.0, 1.25, 5.4);
        SkyRippleSample rip2 = skySurfaceRipples(aspectUV, t, 6.8, 0.86, 0.40, 36.0, 0.80, 19.8);

        totalDisp += (r1.disp * 0.55 + r2.disp * 0.30) + rip1.disp + rip2.disp * 0.65;
        float streaks = r1.streak * 0.82 + r2.streak * 0.55 + r3.streak * 0.34;
        float glints = rip1.glint + rip2.glint * 0.65;

        float3 rainCol = mix(float3(0.82, 0.91, 0.99), float3(0.70, 0.84, 0.98), dark);
        addGlow += rainCol * (streaks * mix(0.28, 0.34, dark) + glints * mix(0.32, 0.38, dark));
        atmTint = mix(float3(0.58, 0.72, 0.86), float3(0.20, 0.30, 0.46), dark);
        atmMix = mix(0.05, 0.14, smoothstep(0.0, 1.0, uv.y)) + streaks * 0.06;
    } else if (mode == 7) {
        // 7: thunderstorm — heavy slanted rain + splashes + periodic soft lightning water-surface flash.
        SkyRainSample r1 = skyRainStreaks(aspectUV, t, 13.0, 3.5, 4.1, 0.30, 0.62, 4.1);
        SkyRainSample r2 = skyRainStreaks(aspectUV, t, 21.0, 5.4, 3.1, 0.28, 0.54, 15.9);
        SkyRippleSample rip1 = skySurfaceRipples(aspectUV, t, 5.0, 0.78, 0.50, 44.0, 1.35, 8.2);
        SkyRippleSample rip2 = skySurfaceRipples(aspectUV, t, 7.2, 0.95, 0.42, 38.0, 0.85, 27.4);

        totalDisp += r1.disp * 0.60 + rip1.disp + rip2.disp * 0.65;
        float streaks = r1.streak * 0.85 + r2.streak * 0.52;
        float glints = rip1.glint + rip2.glint * 0.65;

        // Deterministic soft double-pulse lightning every 6.4s illuminating clouds & ripple crests.
        float cycle = fmod(t, 6.4);
        float p1 = exp(-(cycle - 4.75) * (cycle - 4.75) * 160.0);
        float p2 = 0.62 * exp(-(cycle - 5.02) * (cycle - 5.02) * 240.0);
        float flashPulse = clamp(p1 + p2, 0.0, 1.0);
        float cloudBreak = smoothstep(0.32, 0.85, skyFbm(float2(aspectUV.x * 2.4 - t * 0.05, aspectUV.y * 2.2)));
        float strikeIdx = floor(t / 6.4);
        float strikeOrigin = 0.5 + (skyHash12(float2(strikeIdx, 3.7)) - 0.5) * 0.65 * aspect;
        float boltX = aspectUV.x - strikeOrigin + sin(uv.y * 12.0 + strikeIdx * 5.0) * 0.08;
        float boltCorridor = exp(-boltX * boltX * 36.0) * (1.0 - smoothstep(0.0, 0.95, uv.y));
        float lightning = flashPulse * (0.38 * cloudBreak + 0.62 * boltCorridor + glints * 0.45);

        float3 stormCol = float3(0.76, 0.84, 0.98);
        float3 flashCol = float3(0.92, 0.94, 1.00);
        addGlow += stormCol * (streaks * 0.30 + glints * 0.34);
        addGlow += flashCol * (lightning * 0.36);
        atmTint = float3(0.22, 0.24, 0.40);
        atmMix = 0.08 * (1.0 - flashPulse * 0.5);
    } else if (mode == 8) {
        // 8: snow — 3-layer rotating hexagonal / dendritic snow crystals with soft parallax depth.
        float farFlakes  = skySnowLayer(aspectUV, t, 14.0, 0.34, 0.16, 0.15, 2.1);
        float midFlakes  = skySnowLayer(aspectUV, t,  9.5, 0.48, 0.22, 0.72, 13.7);
        float nearFlakes = skySnowLayer(aspectUV, t,  6.2, 0.64, 0.28, 1.00, 29.3);

        float snowMask = clamp(farFlakes * 0.45 + midFlakes * 0.72 + nearFlakes * 0.95, 0.0, 1.0);
        float frostSheen = smoothstep(0.45, 0.95, skyFbm(float2(aspectUV.x * 2.5, aspectUV.y * 2.5 - t * 0.04))) * 0.08;

        // Subtle cool winter undertone ensures pure white crystals stay crisp even in light mode.
        atmTint = mix(float3(0.72, 0.82, 0.94), float3(0.32, 0.42, 0.56), dark);
        atmMix = mix(0.14, 0.06, dark) + frostSheen;
        float3 crystalCol = mix(float3(0.98, 0.99, 1.00), float3(0.90, 0.96, 1.00), dark);
        addGlow += crystalCol * (snowMask * mix(0.42, 0.48, dark));
    }

    float dispLen = length(totalDisp);
    if (dispLen > 3.8) {
        totalDisp *= (3.8 / dispLen);
    }

    half4 base = layer.sample(p + totalDisp);
    if (base.a <= half(0.001)) {
        return base;
    }

    half3 rgb = mix(base.rgb, half3(atmTint) * base.a, half(clamp(atmMix, 0.0, 0.42)));
    rgb += half3(addGlow) * base.a;
    rgb += half(rippleLight) * base.a;
    return half4(clamp(rgb, half3(0.0), half3(base.a)), base.a);
}
