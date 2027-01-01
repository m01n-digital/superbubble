// Bubblehead Lab – Metal-Port der Shader aus visualizer.html (Original, nur gelesen).
// Zuordnung: BODY_VS -> body_vs / shadow_vs, SHADOW_FS -> entfällt (reiner Depth-Pass),
// BODY_FS -> body_fs, QUAD_VS -> quad_vs, FS_FINAL -> final_fs.
// Formeln und Zahlenwerte sind 1:1 übernommen. Abweichungen vom Original sind mit "LAB:" markiert.
#include <metal_stdlib>
using namespace metal;

// ---------------------------------------------------------------------------------------------
// Uniforms (nur float4, damit das Swift-Layout ein flaches Float-Array bleibt)
// ---------------------------------------------------------------------------------------------
struct BodyUniforms {
    float4 body;       // uBody: head.xy, head radius, z depth
    float4 shape;      // uShape: neckPinch, bellyWidth, bellyStart, spineCurve
    float4 spine[12];  // uSpine
    float4 ripple[3];  // uRipple
    float4 face;       // uFace: shock, smile, sleepy, blink
    float4 expr;       // uExpr: gazeX, gazeY, joy, stretch
    float4 dirHalf;    // uDir.xy, uHalf.xy
    float4 faceTB;     // uFaceOff.xy, uTilt, uBreath
    float4 misc;       // uTime, uEncode, uTalk, uTalkShape
    float4 ids;        // uId (Farbvariante), LAB: think (0..1 Nachdenk-Ausdruck), anger (0..1 Wut/Schreien), whisper (0..1 Flüstern)
    float4 reac;       // LAB: aha (0..1), confused (0..1), Reaktions-Fortschritt 0..1, Grübelkringel-Aufbau 0..1
    float4 sym;        // LAB: Kopfmitte (Welt) xy, sichtbarer Kopfradius, LAB Notch: halbe Notch-Breite (Welt), 0 = kein Notch-Modus
    float4 pose;       // LAB Positionen: Symbolseite x/y (±1, (1, 1) = oben links wie im Original), waagrechte Seite der Wut-Gruppe
                       // (Ader + Dampf, ±1), Dampf-Versatz zur Bildmitte (Kopfradien, nur Seitenmitten). Gespiegelte Körperlagen
                       // brauchen keine Normalen-Korrektur: die Seitenrichtung des Netzes ist immer perp(Tangente).
    float4 edgeAO;     // LAB Rahmen & Notch: anliegende Kante x/y (±1 = rechts/oben bzw. links/unten, 0 = keine), z = 1 aktiv,
                       // w = Standby-Gesicht (0..1), unabhängig vom Rahmenschatten.
    float4 light[5];   // LAB Licht: [0] LD, [1] L_COAT, [2] rimUp.xy + lightUp.zw, [3].x dome-Mischung, [3].yz LD.xy/LD.z,
                       // [3].w 1 = verstellt (0 = Standard-Literale wie a3bdfb6), [4] Richtung des Satin-Glanzes (L3)
    float4 jelly[2];   // LAB Götterspeise: [0] Gel-Dichte 0..1, Hintergrund vorhanden (1/0), Zielgröße in Pixeln;
                       // [1] Hintergrund-UV-Ausschnitt (Ursprung xy, Größe zw) relativ zum Panel
    float4 bezel;       // Stärke, Weichheit, Tiefe, verstellt (0 = Variante B/F3)
    float4 own[13];     // Eigene Farbe (Farb-ID 6), Palette aus CustomBubbleColor.shaderUniforms (Swift). Nur die Einstiege im
                        // Block SUPERBUBBLE_CUSTOM_PASS lesen sie: [0] Kern, [1].xyz Gel-Mitte + .w Rotanteil (Wut-Variante),
                        // [2].xyz Glüh-Rand + .w Blauanteil (Wut-Mitte entsättigen), [3] Schattenseite, [4] Tönung der abgewandten
                        // Seite, [5] Satin, [6] Klarlack, [7] Fresnel, [8] Rim, [9] Symbol-Satin, [10] Symbol-Klarlack,
                        // [11].xyz Lichtbrechung: Absorption (Beer-Lambert) + .w Fluoreszenz-Verstärkung
};

struct FinalUniforms {
    float4 resSrc;     // uRes.xy, uSrcSize.xy
    float4 params;     // uDec, uTime, uExposure, frei
    float4 bloomL;     // uBloomL.xyz, frei
};

// LAB Licht: LD und L_COAT kommen aus U.light. Standard (a3bdfb6): LD = (-0.3197922, 0.5796234, 0.7495130),
// L_COAT = (-0.2182179, 0.7201190, 0.6581805), rimUp = (-0.35, 0.94), lightUp = (0, 1), dome-Mischung 0.
// Im Standardfall rechnet body_fs mit genau diesen Literalen (zur Übersetzungszeit gefaltet, bitgleich).
/// Himmelslicht-Richtung: k = 0 exakt n.y wie bisher (eigener Zweig, damit der Standard bitgleich bleibt).
static float domeUp(float3 n, float2 up, float k) { return k > 0.f ? mix(n.y, dot(n.xy, up), k) : n.y; }
#define PERSP_D      20.0
#define RIPPLE_K     7.8
#define RIPPLE_C     2.7
#define RIPPLE_DECAY 2.25
#define RIPPLE_FALL  0.38
// LAB Notch (nur `oben-mitte` direkt unter einer MacBook-Notch, sym.w > 0; sonst wird nichts davon ausgeführt):
#define NOTCH_FILL   0.88   // Körperansatz an der Notch-Kante höchstens 88 % der halben Notch-Breite (Rest = Luft zu den Ecken)
#define NOTCH_FLARE  0.85   // Trichter: erlaubte halbe Breite wächst nach unten um 0,85 je Einheit Abstand (weiche Schulter)
#define NOTCH_TAPER  2.10   // Einzug blendet bis ~180 pt unter der Notch-Kante ganz aus (Welt-Einheiten, 86,7 pt je Einheit)

// ---------------------------------------------------------------------------------------------
// Körper: Vertex
// ---------------------------------------------------------------------------------------------
struct BodyVertexIn {
    float2 uv [[attribute(0)]];
};

struct BodyVaryings {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float2 paint;
    float  front;
    float  axial;
    float  wave;
    float  strain;
};

struct JellyVaryings {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 skinNormal;
    float2 paint;
    float  front;
    float  axial;
    float  wave;
    float  strain;
};

static float4 lightClipGL(float3 p, float3 LD) {
    float3 R = normalize(float3(LD.z, 0., -LD.x));
    float3 Uv = cross(LD, R);
    return float4(dot(p, R) / 11., dot(p, Uv) / 11., -dot(p, LD) / 18., 1.);
}

static float axialU(float t) {
    float c = clamp(t, 0., 1.);
    return 16. * (.16 * c * c + .84 * c * c * c);
}

static float2 spineRest(float u, constant BodyUniforms &U) {
    float r = U.body.z, s = (u - 1.) * r;
    float2 dir = U.dirHalf.xy;
    float2 perp0 = float2(-dir.y, dir.x);
    float ub = max(0., u - .75);
    float bend = r * U.shape.w * (ub * ub * ub) / (1. + ub + .24 * ub * ub);
    return U.body.xy + dir * s + perp0 * bend;
}

static void profileRadii(float u, constant BodyUniforms &U, thread float &rr, thread float &rz) {
    float r = U.body.z;
    float decay = 1.42 + U.shape.x * .45;
    float headSq = (2. * u + 2. * u * u + .482 * u * u * u) * exp(-decay * u);
    float bs = smoothstep(U.shape.z, U.shape.z + 5.2, u);
    float bellySq = U.shape.y * U.shape.y * bs;
    float bellyZ = mix(1., clamp(U.shape.y, .85, 1.06), bs);
    rr = r * sqrt(max(0., headSq + bellySq));
    rz = r * sqrt(max(0., headSq + bellyZ * bellyZ * bs));
}

static float4 spineAt(float s, constant BodyUniforms &U) {
    float u = clamp((s + U.body.z) / 1.1, 0., 11.), t = fract(u);
    int i = int(floor(u));
    float4 a = U.spine[max(0, i - 1)], b = U.spine[i], c = U.spine[min(11, i + 1)], d = U.spine[min(11, i + 2)];
    return .5 * (2. * b + (-a + c) * t + (2. * a - 5. * b + 4. * c - d) * t * t + (-a + 3. * b - 3. * c + d) * t * t * t);
}

static float rippleAt(float2 q, constant BodyUniforms &U) {
    float w = 0.;
    for (int i = 0; i < 3; i++) {
        float4 R = U.ripple[i];
        float d = length(q - R.xy), front = R.z * RIPPLE_C - d;
        float env = smoothstep(-.07, .36, front) * exp(-R.z * RIPPLE_DECAY - d * RIPPLE_FALL);
        w += R.w * env * sin(RIPPLE_K * front);
    }
    return w;
}

static float3 surfacePoint(float2 uv, constant BodyUniforms &U, thread float2 &restXY, thread float &waveOut, thread float &strainOut, float rippleStrength = 1.) {
    float u = axialU(uv.x), r = U.body.z, s = (u - 1.) * r;
    float uBreath = U.faceTB.w;
    float2 c0 = spineRest(u, U);
    float2 tang = normalize(spineRest(u + .0025, U) - spineRest(max(0., u - .0025), U));
    float2 side = float2(-tang.y, tang.x);
    float rr, rz;
    profileRadii(u, U, rr, rz);
    float cs = cos(uv.y), sn = sin(uv.y);
    restXY = c0 + side * rr * cs;
    float4 motion = spineAt(s, U);
    float breathing = uBreath * mix(.014, .045, smoothstep(.6, 3.2, u));
    float width = 1. + motion.z + breathing;
    float2 center = c0 + motion.xy + float2(0., .032 * r * uBreath * (1. - smoothstep(1.2, 4.5, u)));
    // Stirn-Kanten-Fix aus dem Original: KEIN 1.08-Deckel auf der Tiefe.
    float depth = rz / max(.55, width);
    float wave = rippleStrength * rippleAt(restXY, U) * mix(.48, 1., smoothstep(-.3, .5, sn));
    waveOut = wave;
    strainOut = motion.z;
    float persp = PERSP_D / (PERSP_D - clamp(motion.w, -6., 6.));
    return float3((center + side * rr * cs * (width + wave)) * persp, U.body.w + motion.w + depth * (1. + wave) * sn);
}

// LAB Notch: der Gel-Körper quillt aus der Notch-Öffnung. Dicht unter der Notch-Kante (Panel-Oberkante, y = uHalf.y,
// waagrecht x = 0 = Notch-Mitte) wird er weich in die Öffnung eingezogen: x / (1 + (x/L)^4)^(1/4) lässt die Mitte
// praktisch unverändert und bleibt immer unter L. L wächst nach unten (Trichter) und der Einzug blendet über
// NOTCH_TAPER aus -> runde Schulter statt Knick. Eigene Vertex-Funktionen (body_notch_vs/shadow_notch_vs), damit der
// Weg ohne Notch Zeichen für Zeichen der bisherige bleibt (bitgleiche Bilder). Wirkt auf Lage UND Normalen.
static float3 surfacePointNotch(float2 uv, constant BodyUniforms &U, thread float2 &restXY, thread float &waveOut, thread float &strainOut, float rippleStrength = 1.) {
    float3 p = surfacePoint(uv, U, restXY, waveOut, strainOut, rippleStrength);
    float nh = max(U.sym.w, 1e-3);
    float d = max(0., U.dirHalf.w - p.y);
    float L = nh * NOTCH_FILL + NOTCH_FLARE * d;
    float q = p.x / L, q2 = q * q;
    float limited = p.x * rsqrt(sqrt(1. + q2 * q2));
    p.x = mix(p.x, limited, 1. - smoothstep(0., NOTCH_TAPER, d));
    return p;
}

static BodyVaryings bodyVertex(float2 aUV, constant BodyUniforms &U, bool shadowPass) {
    BodyVaryings o;
    float2 restXY, dummy;
    float w0, st0, dw, dst;
    float3 p = surfacePoint(aUV, U, restXY, w0, st0);
    float2 baseUV = float2(max(aUV.x, .0014), aUV.y);
    float3 du = surfacePoint(baseUV + float2(.00065, 0.), U, dummy, dw, dst) - surfacePoint(baseUV - float2(.00065, 0.), U, dummy, dw, dst);
    float3 dv = surfacePoint(baseUV + float2(0., .0016), U, dummy, dw, dst) - surfacePoint(baseUV - float2(0., .0016), U, dummy, dw, dst);
    float3 n = cross(dv, du);
    o.normal = length(n) > 1e-8 ? normalize(n) : float3(0., 0., 1.);
    o.world = p;
    o.paint = (restXY - U.body.xy) / U.body.z;
    o.front = sin(aUV.y);
    o.axial = axialU(aUV.x);
    o.wave = w0;
    o.strain = st0;
    // GL-Clipspace (z in -1..1) -> Metal-Clipspace (z in 0..1): z*0.5+0.5 ergibt exakt den GL-Tiefenpufferwert.
    float4 gl = shadowPass ? lightClipGL(p, U.light[0].xyz) : float4(p.xy / U.dirHalf.zw, -p.z / 18., 1.);
    o.position = float4(gl.xy, gl.z * .5 + .5, 1.);
    return o;
}

vertex BodyVaryings body_vs(BodyVertexIn in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    return bodyVertex(in.uv, U, false);
}

// LAB Notch: wie bodyVertex, nur mit surfacePointNotch (nur bei `oben-mitte` unter einer Notch, sym.w > 0).
static BodyVaryings bodyVertexNotch(float2 aUV, constant BodyUniforms &U, bool shadowPass) {
    BodyVaryings o;
    float2 restXY, dummy;
    float w0, st0, dw, dst;
    float3 p = surfacePointNotch(aUV, U, restXY, w0, st0);
    float2 baseUV = float2(max(aUV.x, .0014), aUV.y);
    float3 du = surfacePointNotch(baseUV + float2(.00065, 0.), U, dummy, dw, dst) - surfacePointNotch(baseUV - float2(.00065, 0.), U, dummy, dw, dst);
    float3 dv = surfacePointNotch(baseUV + float2(0., .0016), U, dummy, dw, dst) - surfacePointNotch(baseUV - float2(0., .0016), U, dummy, dw, dst);
    float3 n = cross(dv, du);
    o.normal = length(n) > 1e-8 ? normalize(n) : float3(0., 0., 1.);
    o.world = p;
    o.paint = (restXY - U.body.xy) / U.body.z;
    o.front = sin(aUV.y);
    o.axial = axialU(aUV.x);
    o.wave = w0;
    o.strain = st0;
    float4 gl = shadowPass ? lightClipGL(p, U.light[0].xyz) : float4(p.xy / U.dirHalf.zw, -p.z / 18., 1.);
    o.position = float4(gl.xy, gl.z * .5 + .5, 1.);
    return o;
}

vertex BodyVaryings body_notch_vs(BodyVertexIn in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    return bodyVertexNotch(in.uv, U, false);
}

// Dieselbe Geometrie wie beim klassischen Gel, mit einer zweiten Normalen ohne Oberflächenwellen.
template <bool NOTCH>
static float3 skinPoint(float2 uv, constant BodyUniforms &U) {
    float2 rest;
    float wave, strain;
    return NOTCH ? surfacePointNotch(uv, U, rest, wave, strain, 0.)
                 : surfacePoint(uv, U, rest, wave, strain, 0.);
}

template <bool NOTCH>
static JellyVaryings jellyVertex(float2 uv, constant BodyUniforms &U) {
    BodyVaryings b = NOTCH ? bodyVertexNotch(uv, U, false) : bodyVertex(uv, U, false);
    float2 centre = float2(max(uv.x, .0014), uv.y);
    float2 u = float2(.0013, 0.), v = float2(0., .004);
    float3 du = skinPoint<NOTCH>(centre + u, U) - skinPoint<NOTCH>(centre - u, U);
    float3 dv = skinPoint<NOTCH>(centre + v, U) - skinPoint<NOTCH>(centre - v, U);
    float3 skin = cross(dv, du);
    return {b.position, b.world, b.normal, length(skin) > 1e-9 ? normalize(skin) : b.normal,
            b.paint, b.front, b.axial, b.wave, b.strain};
}

vertex JellyVaryings body_jelly_vs(BodyVertexIn in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    return jellyVertex<false>(in.uv, U);
}

vertex JellyVaryings body_jelly_notch_vs(BodyVertexIn in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    return jellyVertex<true>(in.uv, U);
}

struct ShadowOut {
    float4 position [[position]];
};

vertex ShadowOut shadow_vs(BodyVertexIn in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    ShadowOut o;
    o.position = bodyVertex(in.uv, U, true).position;
    return o;
}

vertex ShadowOut shadow_notch_vs(BodyVertexIn in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    ShadowOut o;
    o.position = bodyVertexNotch(in.uv, U, true).position;
    return o;
}

// ---------------------------------------------------------------------------------------------
// Körper: Fragment
// ---------------------------------------------------------------------------------------------
constexpr sampler shadowSampler(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);

static float3 lightPosFS(float3 p, float3 LD) {
    float3 R = normalize(float3(LD.z, 0., -LD.x));
    return float3(dot(p, R) / 11., dot(p, cross(LD, R)) / 11., -dot(p, LD) / 18.) * .5 + .5;
}

static float shadowTerm(float3 p, float3 n, float2 fragCoord, depth2d<float> shadowMap, float3 LD) {
    float3 q = lightPosFS(p + n * .036, LD);
    if (any(q < float3(0.)) || any(q > float3(1.))) return 1.;
    float bias = .0014 + .0018 * (1. - max(dot(n, LD), 0.));
    float ign = fract(52.9829189 * fract(dot(fragCoord, float2(.06711056, .00583715)))) * 6.2831853;
    float radius = .0056, lit = 0.;
    for (int i = 0; i < 16; i++) {
        float fi = float(i);
        float r = sqrt((fi + .5) / 16.) * radius;
        float a = fi * 2.3999632 + ign;
        float2 uv = q.xy + float2(cos(a), sin(a)) * r;
        // Metal-Texturkoordinaten haben den Ursprung oben links -> v spiegeln.
        lit += shadowMap.sample_compare(shadowSampler, float2(uv.x, 1. - uv.y), q.z - bias);
    }
    return smoothstep(.02, .98, lit / 16.);
}

static float lineMask(float d) {
    float aa = max(fwidth(d), .00135);
    return 1. - smoothstep(-aa, aa, d);
}

static float smax(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.) / max(k, 1e-4);
    return max(a, b) + h * h * k * .25;
}

static float morphCapsule(float2 p, float rx, float ry, float lidTop, float bend) {
    if (rx <= .0012 || ry <= .0012) return 1.;
    float xn = clamp(p.x / rx, -1.3, 1.3);
    float slope = -2. * bend * xn / rx;
    float yCurve = bend * (.66 - xn * xn);
    float dy = (p.y - yCurve) * rsqrt(1. + .75 * slope * slope);
    float rad = min(rx, ry);
    float2 ext = max(float2(rx, ry) - rad, 0.);
    float dBase = length(max(abs(float2(p.x, dy)) - ext, 0.)) - rad;
    return smax(dBase, dy - lidTop, .006);
}

// LAB: Hilfs-SDFs für die neuen Gesichtsschichten.
static float sdSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0., 1.);
    return length(pa - ba * h);
}

static float2 rot2(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(p.x * c + p.y * s, -p.x * s + p.y * c);
}

/// LAB: Gesichtsmaske (eine Tinten-Schicht wie im Original). Exakt die bisherige Maske, solange
/// anger/whisper/aha/confused/think 0 sind.
template <bool STANDBY>
static float faceInk(BodyVaryings in, constant BodyUniforms &U) {
    float2 uFaceOff = U.faceTB.xy;
    float uTilt = U.faceTB.z;
    float uTalk = U.misc.z, uTalkShape = U.misc.w;
    float2 p = in.paint - uFaceOff;
    float tc = cos(uTilt), ts = sin(uTilt);
    p = float2(p.x * tc + p.y * ts, -p.x * ts + p.y * tc);
    float wShock = U.face.x, wSmile = U.face.y, wSleepy = U.face.z, blink = clamp(U.face.w, 0., 1.);
    float wSleep = max(0., 1. - wShock - wSmile - wSleepy);
    float awake = clamp(1. - wSleep, 0., 1.);
    float2 gaze = clamp(U.expr.xy, float2(-.048), float2(.048)) * awake;
    float joy = clamp(U.expr.z, 0., 1.) * awake;
    float stretch = clamp(U.expr.w, 0., 1.) * awake;
    // LAB: Nachdenk-Ausdruck während der Transkription (Entscheidung 17.11.2026).
    // Gleiches Schichtprinzip wie joy/stretch im Original; die Zahlenwerte sind NEU (keine Vorlage).
    float think = clamp(U.ids.y, 0., 1.) * awake;
    // LAB (Ausdrucks-Ausbau): Wut, Flüstern, Aha, Hä? – alle 0 => exakt der bisherige Stil.
    float anger = clamp(U.ids.z, 0., 1.) * awake;
    float whisper = clamp(U.ids.w, 0., 1.) * awake;
    float conf = clamp(U.reac.y, 0., 1.) * awake;

    float eyeRx   = .092 * wSleep + .049 * wShock + .052 * wSmile + .084 * wSleepy;
    float eyeRy   = .021 * wSleep + .088 * wShock + .056 * wSmile + .034 * wSleepy;
    float eyeLid  = .050 * wSleep + .122 * wShock + .084 * wSmile + .007 * wSleepy;
    float eyeBend = -.031 * wSleep + .000 * wShock + .013 * wSmile - .015 * wSleepy;
    float eyeY    = .022 * wSleep + .058 * wShock + .046 * wSmile + .022 * wSleepy;
    float eyeSep  = .165 * wSleep + .158 * wShock + .162 * wSmile + .164 * wSleepy;

    eyeRx   = mix(eyeRx,   .080, joy * .88);
    eyeRy   = mix(eyeRy,   .027, joy * .88);
    eyeLid  = mix(eyeLid,  .060, joy * .88);
    eyeBend = mix(eyeBend, .034, joy * .88);

    eyeRx   = mix(eyeRx,   .064, stretch * .65);
    eyeRy   = mix(eyeRy,   .044, stretch * .65);
    eyeBend = mix(eyeBend, -.012, stretch * .55);

    // LAB think: wache, runde Augen ohne Lächel-Bogen.
    eyeRx   = mix(eyeRx,   .054, think * .90);
    eyeRy   = mix(eyeRy,   .052, think * .90);
    eyeLid  = mix(eyeLid,  .078, think * .90);
    eyeBend = mix(eyeBend, .002, think * .90);

    if (whisper > .001) {
        // LAB Flüstern: kleinere, aufmerksame, runde Augen.
        eyeRx   = mix(eyeRx,   .043, whisper * .85);
        eyeRy   = mix(eyeRy,   .041, whisper * .85);
        eyeLid  = mix(eyeLid,  .060, whisper * .85);
        eyeBend = mix(eyeBend, .002, whisper * .85);
    }
    if (anger > .001) {
        // LAB Wut: groß aufgerissene, runde Augen; die schräge Lid-Kante unten macht sie grimmig.
        eyeRx   = mix(eyeRx,   .066, anger * .92);
        eyeRy   = mix(eyeRy,   .064, anger * .92);
        eyeLid  = mix(eyeLid,  .120, anger * .92);
        eyeBend = mix(eyeBend, .000, anger * .92);
        eyeY    = mix(eyeY,    .052, anger * .92);
    }
    if (conf > .001) {
        // LAB Hä?: runde, offene Augen (Größe je Auge unten verschieden).
        eyeRx   = mix(eyeRx,   .052, conf * .92);
        eyeRy   = mix(eyeRy,   .054, conf * .92);
        eyeLid  = mix(eyeLid,  .090, conf * .92);
        eyeBend = mix(eyeBend, .000, conf * .92);
    }

    float standby = U.edgeAO.w;
    if (STANDBY) {
        eyeRx   = mix(eyeRx,   .071, standby);
        eyeRy   = mix(eyeRy,   .044, standby);
        eyeLid  = mix(eyeLid,  .020, standby);
        eyeBend = mix(eyeBend, .009, standby);
    }

    eyeRx   = mix(eyeRx,   .090, blink);
    eyeRy   = mix(eyeRy,   .020, blink);
    eyeLid  = mix(eyeLid,  .040, blink);
    eyeBend = mix(eyeBend, mix(-.028, .026, max(wSmile, joy)), blink);

    float2 pE = p - gaze;
    // LAB think: ein Auge deutlich zugekniffen (skeptisch-grübelnd), das andere offen. Ohne think identisch zum Original.
    float squint = think * (1. - blink);
    float dEyeL, dEyeR;
    if (conf > .001 || squint > .001) {
        float sL = 1. + .48 * conf, sR = 1. - .30 * conf;
        dEyeL = morphCapsule(pE - float2(-eyeSep, eyeY + .012 * conf), eyeRx * sL, eyeRy * sL, eyeLid * sL, eyeBend);
        dEyeR = morphCapsule(pE - float2( eyeSep, eyeY - .010 * squint - .008 * conf), eyeRx * sR, eyeRy * (1. - .50 * squint) * sR,
                             (eyeLid - .066 * squint) * sR, eyeBend + .010 * squint);
    } else {
        dEyeL = morphCapsule(pE - float2(-eyeSep, eyeY), eyeRx, eyeRy, eyeLid, eyeBend);
        dEyeR = morphCapsule(pE - float2( eyeSep, eyeY), eyeRx, eyeRy, eyeLid, eyeBend);
    }
    if (anger > .001) {
        // Grimmige Lid-Kante: schräg nach innen heruntergezogen (innen tiefer als außen).
        float2 qL = pE - float2(-eyeSep, eyeY), qR = pE - float2(eyeSep, eyeY);
        float lidH = mix(.20, .018, anger);
        float cutL = (qL.y - (lidH - .62 * qL.x)) * .85;
        float cutR = (qR.y - (lidH + .62 * qR.x)) * .85;
        dEyeL = smax(dEyeL, cutL, .006);
        dEyeR = smax(dEyeR, cutR, .006);
    }
    float dEyes = min(dEyeL, dEyeR);

    // LAB: Augenbrauen (nur bei Wut, Grübeln, Hä?). Endpunkte je Ausdruck, gewichtet gemischt.
    float browW = max(anger, max(think, conf));
    float dBrows = 1.;
    if (browW > .001) {
        float wsum = max(anger + think + conf, 1e-4);
        float2 eL = float2(-eyeSep, eyeY), eR = float2(eyeSep, eyeY);
        // Wut: beide nach innen unten, kräftig.
        float2 aLa = eL + float2(-.085, .118), aLb = eL + float2(.070, .050);
        float2 aRa = eR + float2(-.070, .050), aRb = eR + float2(.085, .118);
        // Grübeln: links hochgezogen und gewölbt, rechts flach heruntergedrückt über dem zugekniffenen Auge.
        float2 tLa = eL + float2(-.070, .112), tLb = eL + float2(.062, .150);
        float2 tRa = eR + float2(-.066, .060), tRb = eR + float2(.080, .072);
        // Hä?: links (großes Auge) hoch, rechts schräg nach außen unten.
        float2 cLa = eL + float2(-.066, .150), cLb = eL + float2(.064, .168);
        float2 cRa = eR + float2(-.062, .110), cRb = eR + float2(.074, .068);
        float2 La = (aLa * anger + tLa * think + cLa * conf) / wsum, Lb = (aLb * anger + tLb * think + cLb * conf) / wsum;
        float2 Ra = (aRa * anger + tRa * think + cRa * conf) / wsum, Rb = (aRb * anger + tRb * think + cRb * conf) / wsum;
        // Leichte Wölbung: Mittelpunkt etwas angehoben.
        float2 Lm = (La + Lb) * .5 + float2(0., .014 + .010 * think), Rm = (Ra + Rb) * .5 + float2(0., .012 - .006 * think);
        float th = mix(.0135, .019, anger);
        float dL = min(sdSegment(pE, La, Lm), sdSegment(pE, Lm, Lb)) - th;
        float dR = min(sdSegment(pE, Ra, Rm), sdSegment(pE, Rm, Rb)) - th;
        dBrows = min(dL, dR) + (1. - smoothstep(0., .6, browW)) * .06;
    }

    float awakeMouth = smoothstep(.04, .20, awake);
    float talk = clamp(uTalk, 0., 1.) * awakeMouth;
    float baseRx   = (.072 * wShock + .128 * wSmile + .040 * wSleepy) * awakeMouth;
    float baseRy   = (.095 * wShock + .022 * wSmile + .026 * wSleepy) * awakeMouth;
    float baseBend = -.004 * wShock - .056 * wSmile + .004 * wSleepy;
    float mY       = -.172 * wShock - .155 * wSmile - .158 * wSleepy - .158 * wSleep - .012 * talk;

    baseRx   = mix(baseRx,   .142 * awakeMouth, joy * .85);
    baseRy   = mix(baseRy,   .038 * awakeMouth, joy * .85);
    baseBend = mix(baseBend, -.066, joy * .85);

    baseRx   = mix(baseRx,   .052 * awakeMouth, stretch * .80);
    baseRy   = mix(baseRy,   .070 * awakeMouth, stretch * .80);
    baseBend = mix(baseBend, -.006, stretch * .80);

    // LAB think: kleiner, geschlossener "Hm"-Mund, leicht zur Seite geschoben.
    baseRx   = mix(baseRx,   .044 * awakeMouth, think * .90);
    baseRy   = mix(baseRy,   .017 * awakeMouth, think * .90);
    baseBend = mix(baseBend, .008, think * .90);

    float talkRx   = mix(.142, .088, .5 + .5 * uTalkShape) * awakeMouth;
    float talkRy   = (.024 + .086 * talk) * awakeMouth;
    float talkBend = mix(-.058, -.018, talk * (.6 + .4 * uTalkShape));

    float mRx   = mix(baseRx, talkRx, smoothstep(0.02, 0.35, talk));
    float mRy   = max(baseRy, talkRy * (1. - think));   // LAB: (1-think) verhindert Rest-Mundöffnung beim Nachdenken; think=0 -> Original
    float mBend = mix(baseBend, talkBend, smoothstep(0.02, 0.35, talk));

    // LAB Schrei: weit aufgerissener, runder/ovaler Mund, einfarbig in Tinte wie beim Plappern – nur deutlich größer,
    // Winkel leicht nach unten gezogen; öffnet mit der Lautstärke noch weiter.
    float scream = smoothstep(.10, .55, anger);
    if (scream > .001) {
        mRx   = mix(mRx,   (.140 + .012 * talk) * awakeMouth, scream);
        mRy   = mix(mRy,   (.112 + .034 * talk) * awakeMouth, scream);
        mBend = mix(mBend, .020, scream);
        mY   -= .040 * scream;
    }
    if (whisper > .001) {
        // LAB Flüstern / leises Sprechen: kleiner, gespitzter Mund ("o"), der sich aber klar im Sprechrhythmus öffnet und
        // schließt. Die Simulation dämpft `talk` beim Flüstern (chatter * (1 - 0,5 whisper)); das wird hier für die Form
        // zurückgerechnet, die Flüster-Form bleibt trotzdem kleiner und schmaler als beim normalen Sprechen (Höhe höchstens 0,094 statt 0,110, Breite höchstens 0,066 statt 0,142).
        float tw = min(1., talk / max(.5, 1. - .5 * whisper));
        mRx   = mix(mRx, (.036 + .030 * tw) * awakeMouth, whisper * .9);
        mRy   = mix(mRy, (.022 + .072 * tw) * awakeMouth, whisper * .9);
        mBend = mix(mBend, .000, whisper * .9);
    }

    float2 pM = p - gaze * .38 - float2(.030 * think, .004 * think);
    float dMouth = morphCapsule(pM - float2(0., mY), mRx, mRy, mRy + .05, mBend);
    if (think > .001) {
        // LAB Grübeln: schiefer, gekräuselter "Hmm"-Mund (gewellte Linie, schräg).
        float2 mm = rot2(pM - float2(.036, mY + .004), -.24);
        float wav = .0125 * sin(mm.x * 58. + 1.2);
        float dx = max(abs(mm.x) - .078, 0.);
        float dHmm = length(float2(dx, mm.y - wav)) - .0135;
        dMouth = mix(dMouth, dHmm, think * .94);
    }
    if (conf > .001) {
        // LAB Hä?: kleiner, schräger Mund, zur Seite geschoben.
        float2 mm = rot2(pM - float2(.040, mY + .010), .40);
        float dConf = morphCapsule(mm, .052, .019, .072, .006);
        dMouth = mix(dMouth, dConf, conf * .95);
    }

    if (STANDBY) {
        float2 mouth = pM - float2(0., mY);
        float2 a = float2(.062, .062), b = float2(.062, -.062);
        float cross = min(sdSegment(mouth, -a, a), sdSegment(mouth, -b, b)) - .019;
        dMouth = mix(dMouth, cross, standby);
    }

    float vis = (1. - smoothstep(2.0, 2.25, in.axial)) * smoothstep(.02, .12, in.front);
    return lineMask(min(min(dEyes, dMouth), dBrows)) * vis;
}

static float faceMask(BodyVaryings in, constant BodyUniforms &U) {
    if (U.edgeAO.w > .001) { return faceInk<true>(in, U); }
    return faceInk<false>(in, U);
}

static float specGGX(float3 n, float3 v, float3 l, float rough) {
    float3 h = normalize(v + l);
    float nh = max(dot(n, h), 0.), nl = max(dot(n, l), 0.), nv = clamp(dot(n, v), .001, 1.);
    float a = rough * rough, a2 = a * a;
    float dd = nh * nh * (a2 - 1.) + 1.;
    float D = a2 / (3.14159265 * dd * dd);
    float k = a * .5;
    float G = (nl / (nl * (1. - k) + k)) * (nv / (nv * (1. - k) + k));
    return D * G / (4. * nv);
}

struct BodyFragmentOut {
    float4 color [[color(0)]];
    float4 phase [[color(1)]];
};

// ---------------------------------------------------------------------------------------------
// LAB Rahmen & Notch: 3D-Schlagschatten und 3D-Umgebungsverdeckung AUF der Figur
// ---------------------------------------------------------------------------------------------
// Der Bildschirmrand ist eine endliche Schicht zwischen BEZEL_BACK und BEZEL_TOP (Welt-z) direkt hinter den anliegenden
// Panelkanten (dirHalf.zw). Unter einer MacBook-Notch steht mittig ein Block der Breite 2 × sym.w, seitlich bleibt die
// Menüleiste offen, der durchgehende obere Rahmen beginnt BEZEL_MENU weiter oben. Notch und Rahmen haben dort eine gemeinsame
// Vorderfläche bei BEZEL_TOP + BEZEL_NOTCH_EXTRA. Pro Fragment: Sichtbarkeit der rechteckigen Flächenlichtquelle um LD
// (Strahl gegen die Vorderfläche bzw. die Notch-Seitenflächen) und kosinusgewichteter verdeckter Anteil der Hemisphäre über
// (world, normal). Außerhalb der Figur wird nichts gezeichnet: Alpha kommt im Abschluss allein aus der MSAA-Silhouette.
constant float BEZEL_TOP         = 1.020000000f;   // Vorderfläche des Rahmens (Welt-z)
constant float BEZEL_NOTCH_EXTRA = 0.150000000f;   // Notch und oberer Rahmen stehen so viel weiter vor
constant float BEZEL_SPREAD      = 0.210000000f;   // halbe Breite der Flächenlichtquelle als Strahlsteigung (Penumbra)
constant float BEZEL_AO_GAIN     = 0.960000000f;   // Gewicht des verdeckten Hemisphärenanteils
constant float BEZEL_BACK        = -0.820000000f;  // Rückfläche des Rahmens (Welt-z)
constant float BEZEL_MENU        = 0.438461538f;   // Menüleiste: 38 pt in 520-pt-Weltkoordinaten (6 / 520 Welt je pt)
constant float BEZEL_EXTENT      = 256.f;          // seitliche Rechengrenze der langen Wände, weit außerhalb des Sichtfelds

/// Bogen a→b eines sphärischen Polygons, projiziert auf die Empfängernormale n (Vektorformfaktor einer Kante).
static float bezelArc(float3 a, float3 b, float3 n) {
    float3 v = cross(a, b);
    float magnitude = length(v);
    return dot(n, v) * (atan2(magnitude, dot(a, b)) / max(magnitude, 1.e-12f));
}
/// Kante a→b, an der Horizontebene des Empfängers abgeschnitten (da, db = Höhe über der Ebene). Merkt Ein- und Austrittspunkt.
static float bezelClippedArc(float3 a, float3 b, float da, float db, float3 n,
                             thread float3 &enter, thread float3 &leave) {
    if (da <= 0.f && db <= 0.f) return 0.f;
    if (da > 0.f && db > 0.f) return bezelArc(a, b, n);
    float3 cut = mix(a, b, da / (da - db));
    if (da <= 0.f) { enter = cut; return bezelArc(cut, b, n); }
    leave = cut; return bezelArc(a, cut, n);
}
/// Kosinusgewichteter Raumwinkelanteil (0..1) eines Vierecks, an der oberen Hemisphäre n·ω > 0 abgeschnitten.
static float bezelQuad(float3 a, float3 b, float3 c, float3 d, float3 n) {
    float4 h = float4(dot(n, a), dot(n, b), dot(n, c), dot(n, d));
    if (all(h <= 0.f)) return 0.f;
    float sum;
    if (all(h > 0.f)) {
        sum = bezelArc(a, b, n) + bezelArc(b, c, n) + bezelArc(c, d, n) + bezelArc(d, a, n);
    } else {
        float3 enter = 0.f, leave = 0.f;
        sum = bezelClippedArc(a, b, h.x, h.y, n, enter, leave);
        sum += bezelClippedArc(b, c, h.y, h.z, n, enter, leave);
        sum += bezelClippedArc(c, d, h.z, h.w, n, enter, leave);
        sum += bezelClippedArc(d, a, h.w, h.x, n, enter, leave);
        sum += bezelArc(leave, enter, n);
    }
    return abs(sum) / (2.f * M_PI_F);
}
/// Senkrechte Innenwand von a nach b (Empfängerkoordinaten), z von bot bis top.
static float bezelWall(float2 a, float2 b, float bot, float top, float3 n) {
    return bezelQuad(float3(a, bot), float3(b, bot), float3(b, top), float3(a, top), n);
}
/// Waagrechte Deckfläche bei z (für Empfänger vor bzw. hinter der Rahmenschicht).
static float bezelCap(float2 lo, float2 hi, float z, float3 n) {
    return bezelQuad(float3(lo, z), float3(hi.x, lo.y, z), float3(hi, z), float3(lo.x, hi.y, z), n);
}
/// Direktes Licht unter der Notch: vier Gauss-Legendre-Stützstellen über die waagrechte Strahlsteigung der Flächenlichtquelle,
/// für jede Steigung wird die senkrechte Abdeckung durch Notch-Block und oberen Rahmen exakt integriert.
static float bezelNotchDirect(float3 p, float h, float w, float top, float bottom, float spread, float2 slopeXY) {
    if (p.z >= top) return 1.f;
    float farZ = top - p.z, nearZ = max(0.f, bottom - p.z);
    float2 slope = slopeXY;
    float node[4] = {-.861136312f, -.339981044f, .339981044f, .861136312f};
    float weight[4] = {.173927423f, .326072577f, .326072577f, .173927423f};
    float thresholdFrame = (h + BEZEL_MENU - p.y) / farZ;
    float visibility = 0.f;
    for (int i = 0; i < 4; ++i) {
        float sx = slope.x + spread * node[i];   // verstellbares Licht: auch 0 oder winzig
        float leave, enter;
        if (abs(sx) < 1.e-6f) {
            // Senkrechter Strahl (in x): liegt p.x in [-w, w], läuft er über die ganze Tiefe unter der Notch-Unterkante,
            // sonst trifft er nur den oberen Rahmen (kein Notch-Intervall). Keine Division durch 0.
            enter = nearZ;
            leave = abs(p.x) <= w ? farZ : -1.f;
        } else {
            float2 tx = (float2(-w, w) - p.x) / sx;
            leave = min(farZ, max(tx.x, tx.y));
            enter = max(nearZ, min(tx.x, tx.y));
        }
        float threshold = thresholdFrame;
        if (leave > enter) threshold = min(threshold, (h - p.y) / leave);
        visibility += weight[i] * saturate((threshold - slope.y + spread) / (2.f * spread));
    }
    return visibility;
}
/// Elevationsintegral des Kosinusgewichts über [interval.x, interval.y] bei festem Azimut (horizontal = n·Azimutrichtung).
static float bezelElevationIntegral(float2 interval, float horizontal, float nz) {
    float lo = interval.x, hi = interval.y;
    if (abs(nz) < 1.e-6f) { if (horizontal <= 0.f) return 0.f; }
    else {
        float horizon = atan(-horizontal / nz);
        if (nz > 0.f) lo = max(lo, horizon); else hi = min(hi, horizon);
    }
    if (hi <= lo) return 0.f;
    float sl = sin(lo), sh = sin(hi);
    return .5f * (horizontal * (hi - lo + sh * cos(hi) - sl * cos(lo)) + nz * (sh * sh - sl * sl));
}
static float2 bezelElevationRange(float a, float b, float z0, float z1) {
    return float2(atan2(z0, z0 > 0.f ? b : a), atan2(z1, z1 > 0.f ? a : b));
}
/// Notch-Empfänger außerhalb der z-Schicht: ein Strahl kann über die Notch hinweg noch den oberen Rahmen treffen. Pro Azimut
/// (32 Richtungen, nur die obere Hälfte: beide Verdecker liegen bei y ≥ h) die Vereinigung beider Elevationsintervalle.
static float bezelNotchBeyondSlab(float3 p, float3 n, float h, float w, float z0, float z1) {
    float result = 0.f;
    for (int i = 0; i < 32; ++i) {
        float phi = (float(i) + .5f) * (M_PI_F / 32.f);   // dir.x, dir.y sind nie 0
        float2 dir = float2(cos(phi), sin(phi));
        float horiz = dot(n.xy, dir);
        float2 frame = bezelElevationRange(max(0.f, (h + BEZEL_MENU - p.y) / dir.y), 1.e18f, z0, z1);
        float value = bezelElevationIntegral(frame, horiz, n.z);
        float2 sides = (float2(-w, w) - p.x) / dir.x;
        float start = max(max(0.f, (h - p.y) / dir.y), min(sides.x, sides.y)), end = max(sides.x, sides.y);
        if (start < end) {
            float2 notch = bezelElevationRange(start, end, z0, z1);
            value += bezelElevationIntegral(notch, horiz, n.z)
                   - bezelElevationIntegral(float2(max(frame.x, notch.x), min(frame.y, notch.y)), horiz, n.z);
        }
        result += value;
    }
    return result / 32.f;
}
/// direct: Sichtbarkeit der Flächenlichtquelle (0..1), ambient: 1 − Gewicht × verdeckter Hemisphärenanteil.
struct BezelLight { float direct, ambient; };
template <bool CUSTOM>
static BezelLight bezelLight(float3 p, float3 n, constant BodyUniforms &U, float2 slopeXY) {
    const float extent = BEZEL_EXTENT;
    bool notch = U.sym.w > 0.f;
    if (CUSTOM && U.bezel.x <= 1.e-4f) return {1.f, 1.f};
    float spread = CUSTOM ? max(U.bezel.y, .02f) : BEZEL_SPREAD;
    float top = (CUSTOM ? U.bezel.z : BEZEL_TOP) + (notch ? BEZEL_NOTCH_EXTRA : 0.f), bot = CUSTOM ? min(BEZEL_BACK, top - .1f) : BEZEL_BACK;
    float z0 = bot - p.z, z1 = top - p.z;
    float2 s = U.edgeAO.xy, halfSize = U.dirHalf.zw;
    float blocked = 0.f, visibility = 1.f;
    if (notch) {
        float h = halfSize.y, w = U.sym.w;
        float dy = max(.00001f, h - p.y), dy2 = dy + BEZEL_MENU;
        float l = -w - p.x, r = w - p.x;
        if (z0 > 0.f || z1 < 0.f) {
            blocked = bezelNotchBeyondSlab(p, n, h, w, z0, z1);
        } else {
            blocked = bezelWall(float2(l, dy), float2(r, dy), z0, z1, n);
            if (l > 0.f || r < 0.f) {
                float side = l > 0.f ? l : r;
                blocked += bezelWall(float2(side, dy), float2(side, dy2), z0, z1, n);
            }
            // Sichtbare Stücke der oberen Rahmenlippe, an den Sichtlinien zu den Notch-Ecken begrenzt.
            float xl = max(-extent, min(l, l * dy2 / dy)), xr = min(extent, max(r, r * dy2 / dy));
            if (xl > -extent) blocked += bezelWall(float2(-extent, dy2), float2(xl, dy2), z0, z1, n);
            if (xr < extent) blocked += bezelWall(float2(xr, dy2), float2(extent, dy2), z0, z1, n);
        }
        visibility = bezelNotchDirect(p, h, w, top, bot, spread, slopeXY);
    } else {
        // In lokale Koordinaten spiegeln, die zur anliegenden Kante zeigen.
        float2 signXY = float2(s.x == 0.f ? 1.f : s.x, s.y == 0.f ? 1.f : s.y);
        float2 d = max(halfSize - p.xy * signXY, .00001f);
        float3 N = float3(n.xy * signXY, n.z);
        if (s.x != 0.f) blocked += bezelWall(float2(d.x, -extent), float2(d.x, s.y != 0.f ? d.y : extent), z0, z1, N);
        if (s.y != 0.f) blocked += bezelWall(float2(-extent, d.y), float2(s.x != 0.f ? d.x : extent, d.y), z0, z1, N);
        // Penumbra-Halbbreite BEZEL_SPREAD × z1: erst ab z1 > 1e-5 teilen (nie 0 / 0, auch bei p.z ≈ BEZEL_TOP).
        if (z1 > 1.e-5f) {
            float2 center = p.xy * signXY + z1 * slopeXY * signXY;
            float2 vis = saturate(.5f + (halfSize - center) / (2.f * spread * z1));
            visibility = (s.x != 0.f ? vis.x : 1.f) * (s.y != 0.f ? vis.y : 1.f);
        }
        if (z0 > 0.f || z1 < 0.f) {
            float z = z0 > 0.f ? z0 : z1;
            if (s.x != 0.f) blocked += bezelCap(float2(d.x, -extent), float2(extent, extent), z, N);
            if (s.y != 0.f) blocked += bezelCap(float2(-extent, d.y), float2(s.x != 0.f ? d.x : extent, extent), z, N);
        }
    }
    if (CUSTOM) {
        float strength = U.bezel.x;
        float direct = strength <= 1.f ? mix(1.f, visibility, strength) : pow(max(visibility, 0.f), strength);
        return {direct, 1.f - saturate(BEZEL_AO_GAIN * strength * saturate(blocked))};
    }
    return {visibility, 1.f - BEZEL_AO_GAIN * saturate(blocked)};
}

template <bool ADJUSTABLE>
static BezelLight sceneBezel(float3 p, float3 n, constant BodyUniforms &U, float2 slopeXY) {
    if (ADJUSTABLE && U.bezel.w > 0.f) return bezelLight<true>(p, n, U, slopeXY);
    return bezelLight<false>(p, n, U, slopeXY);
}

struct BellyUniforms {
    float4 header;
    float4 tiles[16]; // two vectors per item: centre/half extents, rotation/atlas index
};

static float4 bellyLayer(float3 world, float3 normal, constant BellyUniforms &B, texture2d<float> atlas) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 n = normal * rsqrt(max(dot(normal, normal), 1.e-12f));
    float4 layer = 0.;
    for (int i = 0; i < min(8, int(B.header.x)); ++i) {
        float4 bounds = B.tiles[i*2], tile = B.tiles[i*2+1];
        float2 delta = world.xy - bounds.xy - n.xy * (.021 + .004 * tile.z + .009 * saturate(world.z));
        float2 axis = float2(cos(tile.w), sin(tile.w));
        delta -= axis * dot(delta, axis) * (1. - bounds.w / bounds.z);
        float2 uv = float2(dot(delta, tile.xy), dot(delta, float2(-tile.y, tile.x))) / (2. * bounds.w) + .5;
        if (all(uv > 0.) && all(uv < 1.)) {
            uv.y = 1. - uv.y;
            float2 pixel = float2(tile.z * 128., 0.) + .5 + uv * 127.;
            float4 sample = atlas.sample(linearSampler, pixel / float2(atlas.get_width(), 128.));
            layer = sample + (1. - sample.a) * layer;
        }
    }
    return layer;
}

static float3 submerged(float3 gel, float4 layer) {
    return gel * (1. - .84 * layer.a) + .9 * layer.rgb * (.77 + .23 * saturate(gel));
}

/// MOVED = false: Standardlicht. Satin rechnet dann wie bisher direkt mit LD; ein eigener Richtungswert änderte die
/// Codeerzeugung um ±1/255 in einzelnen Pixeln (gemessen). Der Template-Parameter faltet die Wahl schon beim Übersetzen.
/// OWNCOLOR = true: eigene Farbe aus U.own (nur Einstiege im Block SUPERBUBBLE_CUSTOM_PASS). false = die 6 festen Farben
/// unverändert (der Zweig fällt beim Übersetzen weg).
template <bool MOVED, bool FACE = true, bool VOLUME_ONLY = false, bool ADJUSTABLE = true, bool BELLY = false, bool OWNCOLOR = false>
static BodyFragmentOut bodyShade(BodyVaryings in, constant BodyUniforms &U, depth2d<float> shadowMap,
                                 float3 LD, float3 L_COAT, float3 L_SAT, float2 rimDir, float2 lightUp, float domeK, float2 slopeXY, float4 layer = 0.) {
    float2 uFaceOff = U.faceTB.xy;
    float uBreath = U.faceTB.w;
    float uEncode = U.misc.y;
    int uId = int(U.ids.x + .5);
    float vAxial = in.axial, vWave = in.wave, vStrain = in.strain;
    float2 vPaint = in.paint;

    float3 n = normalize(in.normal), V = float3(0., 0., 1.);
    float nv = clamp(dot(n, V), .001, 1.), nl = max(dot(n, LD), 0.);
    float shSoft = shadowTerm(in.world, n, in.position.xy, shadowMap, LD);
    // LAB Rahmen & Notch: 3D-Schatten und 3D-Umgebungsverdeckung durch Bildschirmrand bzw. Notch. Ohne anliegende Kante und
    // ohne Notch-Modus (FigurePreview, Prüfläufe gegen ältere Stände) bleibt alles bei 1: kein Aufruf, Pixel bitgleich.
    BezelLight bezel = {1.f, 1.f};
    float ambient = 1.f;
    bool bezelActive = U.sym.w > 0.f || U.edgeAO.x != 0.f || U.edgeAO.y != 0.f;
    if (bezelActive) {
        bezel = sceneBezel<ADJUSTABLE>(in.world, n, U, slopeXY);
        shSoft *= bezel.direct;
        // Zwei diffuse Übertragungen durch das Gel. Die schwarze Notch schluckt zusätzlich Umgebungslicht.
        float pass = bezel.ambient;
        ambient = pass * mix(1.f, pass, .78f);
        if (U.sym.w > 0.f) ambient *= mix(1.f, pass, .85f);
    }
    float wrap = clamp((dot(n, LD) + .64) / 1.64, 0., 1.) * mix(.56, 1., shSoft);
    float dome = clamp(.5 + .5 * domeUp(n, lightUp, domeK), 0., 1.) * ambient;
    float thin = 1. - nv;
    float fres = pow(thin, 2.35);

    float2 pFace = (vPaint - (uFaceOff + float2(0., -.035))) / float2(.46, .38);
    float faceSafe = smoothstep(.65, 1.32, length(pFace));

    float satin = bezel.direct * specGGX(n, V, MOVED ? L_SAT : LD, .45) * (.32 + .68 * shSoft) * mix(.62, 1., faceSafe);
    float rawCoat = bezel.direct * specGGX(n, V, L_COAT, .30) * (.22 + .78 * shSoft) * faceSafe;
    float coat = rawCoat / (1. + .48 * rawCoat) * mix(.42, 1., 1. - smoothstep(1.2, 4.8, vAxial));

    if (VOLUME_ONLY) { satin = 0.; coat = 0.; }

    float2 qC = vPaint * 1.65 + float2(0., vAxial * .22);
    float cWave = sin(qC.x * 2.9 + qC.y * 1.8 + uBreath * .85) * cos(qC.y * 2.5 - qC.x * 1.4 - vStrain * 2.8);
    float caustic = (.5 + .5 * cWave) * smoothstep(.08, .75, wrap) * nv * (.055 + .28 * abs(vWave));
    float waveGlint = clamp(vWave * 3.6, -.15, .45);

    // Die stilisierte Lichtpalette enthält Umgebungs- und gerichtetes Licht. Nur den Umgebungsanteil verdecken,
    // vor Glanz, Klarlack, Gesichtszeichnung und Tonemapping.
    float diffuseFill = 1.f;
    if (bezelActive) diffuseFill = mix(ambient, 1.f, .55f * nl * bezel.direct);
    float3 c = float3(0.);
    if (OWNCOLOR) {
        // Eigene Farbe: gleicher Aufbau wie die festen Farben (Kern -> Gel-Mitte -> Glüh-Rand, Satin, Klarlack, Fresnel),
        // Palette in Swift aus der Wunschfarbe abgeleitet; [4] zieht die abgewandte Seite tiefer (helle Töne bleiben plastisch).
        float3 litCol = mix(U.own[0].xyz, U.own[1].xyz, clamp(.60 * wrap + .24 * dome, 0., 1.));
        litCol = mix(litCol, U.own[2].xyz, clamp(.34 * fres + .30 * wrap * wrap + caustic, 0., 1.));
        float3 shdCol = U.own[3].xyz * (.76 + .24 * dome);
        c = mix(shdCol * ambient, litCol * diffuseFill * (.80 + .24 * wrap), .24 + .76 * shSoft);
        c = mix(c * U.own[4].xyz, c, smoothstep(.10, .80, wrap));
        if (BELLY) c = submerged(c, layer);
        c += U.own[5].xyz * satin * (1.08 + waveGlint * .40);
        c += U.own[6].xyz * coat * (.66 + waveGlint * .45);
        c += U.own[7].xyz * ambient * fres * .42;
    } else if (uId == 0) {
        // LAB (23.11.2026, Vorgabe): Farbe 0 ist nicht mehr Obsidian, sondern leuchtendes Mint/Türkis-Smaragd –
        // gleicher Aufbau wie Kobalt (Kern, Gel-Mitte, Glüh-Rand, Satin, Klarlack, Fresnel), immer mit dunkler Tinte.
        // Echter Farbton-Shift über die Wölbung (wie bei Kobalt/Lava): Petrol-Kern -> Smaragd-Türkis -> Mint-Limetten-Glow.
        float3 deepJade = float3(.0004, .13, .27);
        float3 midMint  = float3(.0020, .50, .40);
        float3 glowMint = float3(.075, 2.10, .90);
        float3 litCol = mix(deepJade, midMint, clamp(.60 * wrap + .24 * dome, 0., 1.));
        litCol = mix(litCol, glowMint, clamp(.34 * fres + .30 * wrap * wrap + caustic, 0., 1.));
        float3 shdCol = float3(.0003, .08, .16) * (.76 + .24 * dome);
        c = mix(shdCol * ambient, litCol * diffuseFill * (.80 + .24 * wrap), .24 + .76 * shSoft);
        // Grün liegt bei der Helligkeit hoch und wird von ACES flachgedrückt: die abgewandte Seite deshalb deutlich
        // tiefer ins Petrol ziehen, damit die Wölbung so plastisch wirkt wie bei Kobalt und Lava.
        c = mix(c * float3(.35, .50, .85), c, smoothstep(.10, .80, wrap));
        // Knackige, fast weiße Nassglanz-Highlights.
        if (BELLY) c = submerged(c, layer);
        c += float3(.55, 1.10, .95) * satin * (1.10 + waveGlint * .40);
        c += float3(1.05, 1.45, 1.30) * coat * (.70 + waveGlint * .45);
        c += float3(.01, .85, .95) * ambient * fres * .42;
    } else if (uId == 1) {
        float3 deepCore = float3(.00048, .036, 2.48);
        float3 midGel   = float3(.0020, .122, 2.94);
        float3 glowGel  = float3(.012, .285, 3.16);
        float3 litCol = mix(deepCore, midGel, clamp(.60 * wrap + .24 * dome, 0., 1.));
        litCol = mix(litCol, glowGel, clamp(.36 * fres + .32 * wrap * wrap + caustic, 0., 1.));
        float3 shdCol = float3(.0004, .025, 1.42) * (.76 + .24 * dome);
        c = mix(shdCol * ambient, litCol * diffuseFill * (.80 + .24 * wrap), .24 + .76 * shSoft);
        if (BELLY) c = submerged(c, layer);
        c += float3(.062, .39, .98) * satin * (1.05 + waveGlint * .40);
        c += float3(.12, .52, 1.18) * coat * (.62 + waveGlint * .45);
        c += float3(.009, .31, 1.22) * ambient * fres * .42;
    } else if (uId == 2) {
        float3 deepAmber = float3(2.50, .240, .0020);
        float3 sunGold   = float3(3.26, .765, .0060);
        float3 lemonGlow = float3(3.42, .980, .038);
        float3 litCol = mix(deepAmber, sunGold, clamp(.65 * wrap + .22 * dome + .14 * fres, 0., 1.));
        litCol = mix(litCol, lemonGlow, clamp(.25 * fres * wrap + caustic, 0., 1.));
        float3 shdCol = mix(float3(1.42, .138, .0022), float3(1.94, .260, .0032), clamp(.5 * dome + .5 * thin, 0., 1.));
        c = mix(shdCol * ambient, litCol * diffuseFill * (.81 + .22 * wrap), .18 + .82 * shSoft);
        if (BELLY) c = submerged(c, layer);
        c += float3(.96, .78, .17) * satin * (1.0 + waveGlint * .36);
        c += float3(1.08, .90, .28) * coat * (.56 + waveGlint * .42);
        c += float3(1.16, .47, .013) * ambient * fres * .30;
    } else if (uId == 4) {
        // LAB (23.11.2026, Vorgabe): SlimeGrün – Moos-/Waldgrün-Kern -> saftiges Slime-Grün -> gelb-grüner Gift-Glow.
        // Wie bei Mint: Grün wird von ACES flachgedrückt, deshalb tiefe Kernwerte und eine dunkel gezogene Schattenseite.
        float3 deepMoss  = float3(.010, .11, .004);
        float3 midSlime  = float3(.065, .62, .010);
        float3 toxicGlow = float3(.80, 2.30, .050);
        float3 litCol = mix(deepMoss, midSlime, clamp(.60 * wrap + .24 * dome, 0., 1.));
        litCol = mix(litCol, toxicGlow, clamp(.34 * fres + .30 * wrap * wrap + caustic, 0., 1.));
        float3 shdCol = float3(.004, .045, .003) * (.76 + .24 * dome);
        c = mix(shdCol * ambient, litCol * diffuseFill * (.80 + .24 * wrap), .24 + .76 * shSoft);
        c = mix(c * float3(.40, .45, .60), c, smoothstep(.10, .80, wrap));
        // Knackiger Nassglanz (fast weiß, leicht gelbgrün) und gelbgrüner Fresnel.
        if (BELLY) c = submerged(c, layer);
        c += float3(.95, 1.25, .70) * satin * (1.10 + waveGlint * .40);
        c += float3(1.30, 1.55, 1.05) * coat * (.70 + waveGlint * .45);
        c += float3(.55, 1.10, .02) * ambient * fres * .42;
    } else if (uId == 5) {
        // LAB (23.11.2026, Vorgabe): Himbeere – Beeren-Weinrot-Kern -> leuchtendes Himbeer-Pink -> warmer Pink-Korallen-Glow.
        float3 deepBerry = float3(.15, .0015, .028);
        float3 midRasp   = float3(1.05, .016, .26);
        float3 coralGlow = float3(2.70, .26, .62);
        float3 litCol = mix(deepBerry, midRasp, clamp(.60 * wrap + .24 * dome, 0., 1.));
        litCol = mix(litCol, coralGlow, clamp(.30 * fres + .26 * wrap * wrap + caustic, 0., 1.));
        float3 shdCol = float3(.070, .0008, .016) * (.76 + .24 * dome);
        c = mix(shdCol * ambient, litCol * diffuseFill * (.80 + .24 * wrap), .24 + .76 * shSoft);
        c = mix(c * float3(.55, .45, .60), c, smoothstep(.10, .80, wrap));
        // Knackiger Nassglanz (fast weiß, leicht rosé) und pinker Fresnel.
        if (BELLY) c = submerged(c, layer);
        c += float3(1.20, .70, .85) * satin * (1.08 + waveGlint * .40);
        c += float3(1.50, 1.05, 1.15) * coat * (.66 + waveGlint * .45);
        c += float3(1.10, .05, .42) * ambient * fres * .40;
    } else {
        float3 rubyCore  = float3(2.54, .044, .0038);
        float3 vermilion = float3(3.38, .156, .0090);
        float3 tangGlow  = float3(3.58, .295, .024);
        float3 litCol = mix(rubyCore, vermilion, clamp(.56 * wrap + .22 * dome + .18 * fres, 0., 1.));
        litCol = mix(litCol, tangGlow, clamp(.28 * fres + caustic, 0., 1.));
        float3 shdCol = float3(1.30, .028, .0028) * (.78 + .22 * dome);
        c = mix(shdCol * ambient, litCol * diffuseFill * (.82 + .21 * wrap), .22 + .78 * shSoft);
        if (BELLY) c = submerged(c, layer);
        c += float3(.84, .19, .056) * satin * (.96 + waveGlint * .38);
        c += float3(1.06, .42, .12) * coat * (.58 + waveGlint * .44);
        c += float3(1.06, .125, .014) * ambient * fres * .40;
    }
    float rimSoft = pow(thin, 2.35), rimHot = pow(thin, 5.0);
    float rimUp = .64 + .36 * clamp(dot(normalize(n.xy + float2(1e-4)), rimDir), -1., 1.);
    {
        float3 rimCol = OWNCOLOR ? U.own[8].xyz : uId == 3 ? float3(3.45, 1.52, .32) : uId == 2 ? float3(3.05, 2.60, 1.30)
                      : uId == 0 ? float3(.65, 3.20, 2.10) : uId == 4 ? float3(2.10, 3.40, .30)
                      : uId == 5 ? float3(3.60, .95, 2.10) : float3(.58, 2.38, 3.68);
        c += rimCol * (rimSoft * .15 + rimHot * .58) * rimUp * mix(.52 * ambient, 1., shSoft) * diffuseFill;
    }

    // LAB: Wut-Rot steigt vom Kopf her (vAxial klein) in die Gel-Farbe, mit heißem Rim-Glow. Ohne Wut unverändert.
    float uTime = U.misc.x;
    float anger = clamp(U.ids.z, 0., 1.);
    float heat = 0.;
    if (anger > .001) {
        // Butterweicher, langer Verlauf: Kopf voll rot, dann über den ganzen sichtbaren Körper sanft in die Grundfarbe.
        // Räumlicher Verlauf statt Querschnitt: Abstand im Kopf-Raum vom Glutkern (zwischen Kopfmitte und Gesicht),
        // ergänzt um die Tiefe der Wölbung (in.front: 1 = zum Betrachter, 0 = Silhouette, <0 = Rückseite). Dadurch
        // läuft das Rot rundlich-perspektivisch um Kopf und Rand herum und verliert sich weich weit unten im Körper.
        float2 core = uFaceOff * .55;
        float dPlane = length(vPaint - core);
        float dDepth = (1. - clamp(in.front, -1., 1.)) * .55;
        float d3 = sqrt(dPlane * dPlane + dDepth * dDepth) + .10 * max(0., vAxial - 1.);
        float reach = 1.10 + 1.45 * smoothstep(0., 1., anger);
        heat = smoothstep(0., .35, anger) * (1. - smoothstep(.40, reach, d3));
        float pulse = .88 + .12 * sin(uTime * 8.7) * sin(uTime * 3.1 + 1.);
        // Gesättigtes Wut-Rot (eher dunkel gehalten, damit es nach ACES rot bleibt und nicht ins Rosa kippt).
        // Lava ist schon rot: dort ein tieferes Karmin mit gelb-weißer Glut.
        float3 hotCore = OWNCOLOR ? mix(float3(.95, .0060, .0030), float3(.62, .0030, .0110), U.own[1].w)
                       : uId == 3 ? float3(.62, .0030, .0110) : float3(.95, .0060, .0030);
        float3 hotLit  = OWNCOLOR ? mix(float3(1.85, .0300, .0080), float3(1.30, .0110, .0250), U.own[1].w)
                       : uId == 3 ? float3(1.30, .0110, .0250) : float3(1.85, .0300, .0080);
        float3 angerCol = mix(hotCore * (.40 + .60 * shSoft), hotLit, clamp(.62 * wrap + .22 * dome + .16 * fres, 0., 1.));
        if (BELLY) angerCol = submerged(angerCol, layer);
        angerCol += float3(.80, .10, .03) * satin + float3(.95, .26, .09) * coat;
        // Wahrnehmungsnah mischen (im Wurzel-Raum statt linear), damit die Mitte nicht grell wird. Bei Kobalt liegt
        // zwischen Rot und Blau sonst ein knalliges Magenta: dort die Mitte leicht entsättigen (gleiche Helligkeit, kein Dunkelband).
        float3 a0 = sqrt(max(c, 0.)), a1 = sqrt(max(angerCol * pulse, 0.));
        float3 mixed = mix(a0, a1, heat);
        mixed *= mixed;
        if (uId == 1) {
            float mid = 4. * heat * (1. - heat);
            float l = dot(mixed, float3(.2126, .7152, .0722));
            mixed = mix(mixed, float3(l) * float3(1.02, .94, 1.04), .45 * mid);
        } else if (OWNCOLOR) {
            float mid = 4. * heat * (1. - heat);
            float l = dot(mixed, float3(.2126, .7152, .0722));
            mixed = mix(mixed, float3(l) * float3(1.02, .94, 1.04), .45 * mid * U.own[2].w);
        }
        c = mixed;
        float3 rimHotCol = OWNCOLOR ? mix(float3(3.4, .55, .08), float3(3.9, 1.9, .45), U.own[1].w)
                         : uId == 3 ? float3(3.9, 1.9, .45) : float3(3.4, .55, .08);
        c += rimHotCol * (rimSoft * .22 + rimHot * .95) * heat * pulse;
    }
    // LAB (23.11.2026): beim "Aha!" wird die Figur NICHT mehr aufgehellt – nur Nicken und Funke bleiben.

    float ink = FACE ? faceMask(in, U) : 0.;
    // Alle vier Farben (auch Mint) haben immer dunkle Tinte: schwarze Augen, Brauen und Mund.
    float3 inkColor = float3(.00045, .00055, .0019);
    c = mix(c, inkColor, ink);

    BodyFragmentOut o;
    o.color = float4(c * uEncode, 1.);
    o.phase = float4(1., 0., 0., 0.);
    return o;
}

fragment BodyFragmentOut body_fs(BodyVaryings in [[stage_in]],
                                 constant BodyUniforms &U [[buffer(1)]],
                                 depth2d<float> shadowMap [[texture(0)]]) {
    if (U.light[3].w > 0.f) {
        return bodyShade<true>(in, U, shadowMap, U.light[0].xyz, U.light[1].xyz, U.light[4].xyz, U.light[2].xy, U.light[2].zw,
                         U.light[3].x, U.light[3].yz);
    }
    // Standardlicht exakt wie a3bdfb6 (feste Konstanten, zur Übersetzungszeit gefaltet).
    const float3 LD = float3(-0.3197922, 0.5796234, 0.7495130);
    const float3 L_COAT = float3(-0.2182179, 0.7201190, 0.6581805);
    return bodyShade<false>(in, U, shadowMap, LD, L_COAT, LD, float2(-.35, .94), float2(0., 1.), 0.f, LD.xy / LD.z);
}

// ---------------------------------------------------------------------------------------------
// LAB Götterspeise G3 „Liquid-Gel“
// ---------------------------------------------------------------------------------------------
// Der gebrochene Hintergrund, die farbige Streuung und die Fensterreflexe werden vor dem Tonemapping
// im HDR-Raum verrechnet. Ohne Hintergrund zeichnet der Renderer das deckende klassische Gel.

constexpr sampler bgSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

struct JellyOut { float3 hdr; float alpha; };

/// Volumenfarbe des klassischen Gels ohne Satin, Klarlack und Gesicht.
template <bool ADJUSTABLE, bool OWNCOLOR = false>
static float3 classicGelHDR(BodyVaryings in, constant BodyUniforms &U, depth2d<float> shadowMap) {
    BodyFragmentOut o;
    if (U.light[3].w > 0.f) {
        o = bodyShade<true, false, true, ADJUSTABLE, false, OWNCOLOR>(in, U, shadowMap, U.light[0].xyz, U.light[1].xyz, U.light[4].xyz, U.light[2].xy, U.light[2].zw,
                            U.light[3].x, U.light[3].yz);
    } else {
        const float3 LD = float3(-0.3197922, 0.5796234, 0.7495130);
        const float3 L_COAT = float3(-0.2182179, 0.7201190, 0.6581805);
        o = bodyShade<false, false, true, ADJUSTABLE, false, OWNCOLOR>(in, U, shadowMap, LD, L_COAT, LD, float2(-.35, .94), float2(0., 1.), 0.f, LD.xy / LD.z);
    }
    return o.color.rgb / max(U.misc.y, 1e-6);
}

// Das gespiegelte Studiofenster folgt der Krümmung der Flanke.
static float windowLobe(float3 reflected, float3 targetNormal, float2 flank, float2 extent, float softness) {
    const float3 eye(0., 0., 1.);
    float3 axis = reflect(-eye, targetNormal);
    float3 across = normalize(float3(-flank.y, flank.x, 0.));
    float3 along = normalize(cross(axis, across));
    float facing = dot(reflected, axis);
    float2 q = float2(dot(reflected, along), dot(reflected, across)) / max(.25, facing) / extent;
    q.y += .23 * q.x * q.x;
    float2 sq = q * q;
    float d = sqrt(sqrt(dot(sq, sq) + 1.10 * sq.x * sq.y));
    return smoothstep(0., .42, facing) * (1. - smoothstep(.40, 1.0 + softness, d)) * (.72 + .28 * exp(-dot(q, q)));
}

template <bool ADJUSTABLE, bool BELLY, bool OWNCOLOR = false>
static JellyOut jellyShade(JellyVaryings in, constant BodyUniforms &U, depth2d<float> shadowMap, texture2d<float> bgTex, float4 layer) {
    constexpr float3 Y(.2126, .7152, .0722);
    const float3 V(0., 0., 1.);
    float3 n = normalize(dot(in.skinNormal, in.skinNormal) > 1e-18 ? in.skinNormal : V);
    float nv = saturate(n.z), strength = saturate(U.jelly[0].x);
    float2 region = max(U.jelly[1].zw, float2(.0001));
    float2 uv = (in.position.xy / max(U.jelly[0].zw, float2(1.)) - U.jelly[1].xy) / region;
    float2 pt = 1. / (2. * U.dirHalf.zw * (520. / 6.) * region);

    // Brechung bis zur Hintergrundebene, mit leichter Farbaufspaltung am Rand.
    float3 ray = refract(-V, n, 1. / 1.38);
    float2 shift = float2(ray.x, -ray.y) / max(.45, -ray.z) * pt * 52.;
    float dispersion = (1. - nv) * .009;
    float lod = .22 + .50 * strength * (1. - nv);
    float3 bg = float3(bgTex.sample(bgSampler, uv + shift * (1. + dispersion), level(lod)).r,
                       bgTex.sample(bgSampler, uv + shift, level(lod)).g,
                       bgTex.sample(bgSampler, uv + shift * (1. - dispersion), level(lod)).b);
    BodyVaryings body = {in.position, in.world, n, in.paint, in.front, in.axial, in.wave, in.strain};
    BezelLight bezel = sceneBezel<ADJUSTABLE>(in.world, n, U, U.light[3].yz);
    float3 gel = max(classicGelHDR<ADJUSTABLE, OWNCOLOR>(body, U, shadowMap), 0.);
    int pigment = int(U.ids.x + .5);
    float3 absorption = OWNCOLOR ? U.own[11].xyz :
                        pigment == 0 ? float3(3.7, .60, .80) :
                        pigment == 1 ? float3(4.3, 2.4, .24) :
                        pigment == 2 ? float3(.18, .85, 4.0) :
                        pigment == 4 ? float3(1.70, .42, 4.2) :
                        pigment == 5 ? float3(.32, 3.40, 1.38) : float3(.30, 1.75, 6.4);
    float mass = (.36 + 2.35 * strength * strength + .70 * strength) * (.73 + .33 * nv) * 1.18;
    float3 transmission = exp(-mass * absorption);
    float inside = 1. - exp(-mass);

    // Lokales Streulicht und Fluoreszenz färben den durchscheinenden Hintergrund.
    float detail = .32 + .68 * exp(-.43 * mass * mass);
    float3 diffuseBG = bgTex.sample(bgSampler, uv + shift, level(.68 + 1.63 * strength)).rgb;
    float illumination = dot(mix(diffuseBG, bg, detail), Y);
    float3 dye = exp(-absorption * .82);
    // Die gleiche HDR-Pigmentpalette wie im klassischen Gel. Die Nebenkanäle
    // bleiben auch bei hoher Streuung schmalbandig (Orange statt Gold auf Weiß).
    float3 pigmentHDR = gel;
    if (pigment == 3) pigmentHDR.g += .021 * gel.r;
    if (pigment == 2) pigmentHDR.g *= 1.42;
    if (pigment == 0) pigmentHDR *= float3(.72, 1.46, 1.35);
    if (pigment == 4) pigmentHDR *= float3(.81, 1.62, .70);
    if (pigment == 5) pigmentHDR *= float3(1.32, .84, 1.12);

    // Auch schwache Schrift und schmale Linien erhellen das durchstrahlte
    // Volumen. Der scharfe Strahl trägt die Struktur, der breite die Grundhelligkeit.
    float light = sqrt(max(0., dot(bg, Y)));
    float field = sqrt(max(0., illumination));
    float densityGain = inside * (.68 + .32 * strength);
    float3 emission = pigmentHDR * densityGain * 1.17 * (.88 + .23 * nv);
    // Nur der beleuchtete Teil des Volumens fluoresziert besonders stark.
    // So übersteigt auch ein grün- oder pinkbasierter Farbstoff die HDR-Schwelle,
    // während die abgeschattete Bauchseite durchsichtig bleibt.
    float3 keyLight = U.light[3].w > 0. ? U.light[0].xyz : float3(-.3197922, .5796234, .7495130);
    float excitation = smoothstep(.46, .89, dot(n, keyLight));
    float peak = max(pigmentHDR.r, max(pigmentHDR.g, pigmentHDR.b));
    float3 spectrum = pigmentHDR / max(.01, peak);
    float fluorescentGain = OWNCOLOR ? U.own[11].w : (pigment == 0 || pigment == 4 || pigment == 5) ? 3.40 : (pigment == 1 ? 1.50 : 2.25);
    emission += spectrum * spectrum * excitation * inside * fluorescentGain * (.55 + .45 * 1.17);
    if (pigment == 3) {
        emission.g *= 1. - .43 * field;
        transmission.g *= 1. - .36 * field;
    }
    float3 volume = emission * (.77 + .23 * field);
    volume += bg * transmission * 1.12 * mix(.50, 1., bezel.ambient);
    float3 excitedDye = dye * (pigment == 3 ? float3(1.35, .42, .45) : float3(1.));
    volume += excitedDye * (light * .74 + field * .36) * exp(-.48 * mass);
    float absorbed = dot(mix(diffuseBG, bg, detail) * (1. - transmission), float3(.09, .28, .32));
    volume += excitedDye * absorbed * inside * exp(-.44 * mass) * mix(.45, 1., bezel.ambient);

    // Lokaler Helligkeitskontrast im gebrochenen Bild: schmale Schriftzüge
    // und dunkle Panelecken modulieren auch das Licht im Farbstoff.
    float3 surrounding = bgTex.sample(bgSampler, uv + shift, level(4.5)).rgb;
    float localLight = light - sqrt(max(0., dot(surrounding, Y)));
    volume *= exp2(localLight * (2.85 - 1.55 * strength));
    volume += max(localLight, 0.) * dye * float3(.82, .95, .85) * (1.8 - strength);
    // Kobalt besitzt den stärksten blauen Bloom-Koeffizienten im Abschluss-Pass.
    // Spitzen oberhalb der Bloom-Schwelle weich rollen, damit die Tinte tief bleibt.
    if (pigment == 1) {
        float excess = max(volume.b - 1.75, 0.);
        volume.b = min(volume.b, 1.75) + excess / (1. + 1.45 * excess);
    }
    // Eigene Farbe (auch Weiß und Pastell): jeden Kanal oberhalb der Bloom-Schwelle weich rollen, Farbton bleibt.
    if (OWNCOLOR) {
        float3 excess = max(volume - 1.75, 0.);
        volume = min(volume, 1.75) + excess / (1. + 1.45 * excess);
    }

    if (BELLY) volume = submerged(volume, layer * float4(.80 + .20 * transmission, 1.));
    // Zwei Fensterreflexe an der Schulter und ein farbiger Bogen auf der Gegenflanke.
    float2 tip = length(U.dirHalf.xy) > 1e-4 ? -normalize(U.dirHalf.xy) : float2(0., 1.);
    float2 side = float2(-tip.y, tip.x);
    float lateral = dot(side, U.light[0].xy);
    if (abs(lateral) < .055) lateral = dot(side, U.light[1].xy);
    side *= lateral < 0. ? -1. : 1.;
    float2 flank = normalize(.88 * side + .48 * tip);
    float2 other = normalize(-.97 * side + .24 * tip);
    float3 R = reflect(-V, n);
    float3 keyN = normalize(float3(flank * .91, .415));
    float key = smoothstep(.24, .66, dot(n.xy, side)) * windowLobe(R, keyN, flank, float2(.36, .91), .62);
    float secondary = windowLobe(R, normalize(float3(other * .91, .415)), other, float2(.29, .34), .65);
    float companionHeight = (in.axial - .73) / .32;
    secondary *= exp(-companionHeight * companionHeight);
    float2 pFace = (in.paint - (U.faceTB.xy + float2(0., -.035))) / float2(.46, .38);
    float faceSafe = smoothstep(.70, 1.40, length(pFace));
    float3 room = bgTex.sample(bgSampler, uv + R.xy * float2(1., -1.) * pt * 18., level(4.5)).rgb;
    float silk = .05 + .30 * pow(1. - nv, 1.45);
    float3 rim = silk * (room * (.15 + .32 * dye) + .22 * dye) * 1.12;
    float band = (nv - .45) / .20;
    float arc = exp(-band * band) * smoothstep(.48, .98, dot(n.xy, other));
    rim += dye * arc * .41;
    float3 coating = key * mix(float3(1., .96, .90), dye, .21) * .44 + secondary * float3(.95, .96, 1.) * .29;
    float shoulder = 1. - smoothstep(.58, 1.50, in.axial);
    coating *= .07 + .93 * shoulder;
    float3 radiance = volume + faceSafe * (rim * bezel.ambient + coating * bezel.direct);
    return {mix(max(radiance, 0.), float3(.00012, .00015, .00030), faceMask(body, U)), 1.};
}
template <bool ADJUSTABLE, bool BELLY = false, bool OWNCOLOR = false>
static BodyFragmentOut jellyFragment(JellyVaryings in, constant BodyUniforms &U, depth2d<float> shadowMap, texture2d<float> bgTex, float4 layer = 0.) {
    JellyOut j = jellyShade<ADJUSTABLE, BELLY, OWNCOLOR>(in, U, shadowMap, bgTex, layer);
    BodyFragmentOut o;
    o.color = float4(max(j.hdr, float3(0.)) * U.misc.y * j.alpha, j.alpha);
    o.phase = float4(1., 0., 0., 0.);
    return o;
}

fragment BodyFragmentOut body_jelly_fs(JellyVaryings in [[stage_in]],
                                       constant BodyUniforms &U [[buffer(1)]],
                                       depth2d<float> shadowMap [[texture(0)]],
                                       texture2d<float> bgTex [[texture(1)]]) {
    return jellyFragment<true>(in, U, shadowMap, bgTex);
}

// F3-Standard separat kompilieren: identische Rundung im gesamten Volumenpfad.
fragment BodyFragmentOut body_jelly_standard_fs(JellyVaryings in [[stage_in]],
                                       constant BodyUniforms &U [[buffer(1)]],
                                       depth2d<float> shadowMap [[texture(0)]],
                                       texture2d<float> bgTex [[texture(1)]]) {
    return jellyFragment<false>(in, U, shadowMap, bgTex);
}

// ---------------------------------------------------------------------------------------------
// Keep the empty pipelines in an independent Metal compilation unit. Compiling both
// sets of entry points together also changes F3 rounding in some empty frames.
#ifndef SUPERBUBBLE_EMPTY_PASS
fragment BodyFragmentOut body_belly_fs(BodyVaryings in [[stage_in]],
                                 constant BodyUniforms &U [[buffer(1)]],
                                 depth2d<float> shadowMap [[texture(0)]],
                                 constant BellyUniforms &B [[buffer(2)]], texture2d<float> bellyTex [[texture(2)]]) {
    float4 layer = bellyLayer(in.world, in.normal, B, bellyTex);
    if (U.light[3].w > 0.f) {
        return bodyShade<true, true, false, true, true>(in, U, shadowMap, U.light[0].xyz, U.light[1].xyz, U.light[4].xyz, U.light[2].xy, U.light[2].zw,
                         U.light[3].x, U.light[3].yz, layer);
    }
    // Standardlicht exakt wie a3bdfb6 (feste Konstanten, zur Übersetzungszeit gefaltet).
    const float3 LD = float3(-0.3197922, 0.5796234, 0.7495130);
    const float3 L_COAT = float3(-0.2182179, 0.7201190, 0.6581805);
    return bodyShade<false, true, false, true, true>(in, U, shadowMap, LD, L_COAT, LD, float2(-.35, .94), float2(0., 1.), 0.f, LD.xy / LD.z, layer);
}

fragment BodyFragmentOut body_jelly_belly_fs(JellyVaryings in [[stage_in]],
                                       constant BodyUniforms &U [[buffer(1)]],
                                       depth2d<float> shadowMap [[texture(0)]],
                                       texture2d<float> bgTex [[texture(1)]],
                                       constant BellyUniforms &B [[buffer(2)]], texture2d<float> bellyTex [[texture(2)]]) {
    return jellyFragment<true, true>(in, U, shadowMap, bgTex, bellyLayer(in.world, in.skinNormal, B, bellyTex));
}

// F3-Standard separat kompilieren: identische Rundung im gesamten Volumenpfad.
fragment BodyFragmentOut body_jelly_standard_belly_fs(JellyVaryings in [[stage_in]],
                                       constant BodyUniforms &U [[buffer(1)]],
                                       depth2d<float> shadowMap [[texture(0)]],
                                       texture2d<float> bgTex [[texture(1)]],
                                       constant BellyUniforms &B [[buffer(2)]], texture2d<float> bellyTex [[texture(2)]]) {
    return jellyFragment<false, true>(in, U, shadowMap, bgTex, bellyLayer(in.world, in.skinNormal, B, bellyTex));
}

#endif

// LAB: Symbole über dem Kopf (Grübelkringel, Wut-Dampf + Wut-Ader, Aha-Funke, Fragezeichen).
// Eigener kleiner Pass im Körper-Renderpass (gleiche MSAA-Ziele, Alpha-to-Coverage für weiche Kanten),
// ein Rechteck um die Kopfposition, nur gezeichnet wenn ein Symbol aktiv ist. Licht wie am Körper (LD, L_COAT, GGX).
// ---------------------------------------------------------------------------------------------
struct SymbolVaryings {
    float4 position [[position]];
    float2 world;
};

vertex SymbolVaryings symbol_vs(uint vid [[vertex_id]], constant BodyUniforms &U [[buffer(1)]]) {
    float R = max(U.sym.z, .05);
    float2 a = U.sym.xy;
    // Hüllrechteck aller Symbole in Kopfradien (siehe symbol_fs), LAB: zur freien Seite der Position gespiegelt.
    float2 m = U.pose.xy;
    float2 e0 = float2(-2.25, .20) * m, e1 = float2(1.45, 2.60) * m;
    float2 lo = a + min(e0, e1) * R, hi = a + max(e0, e1) * R;
    float2 corner = float2((vid & 1u) ? hi.x : lo.x, (vid & 2u) ? hi.y : lo.y);
    SymbolVaryings o;
    o.position = float4(corner / U.dirHalf.zw, 0., 1.);
    o.world = corner;
    return o;
}

struct GelPalette { float3 deep, mid, glow, spec, coat, rim; float3 lLD, lCoat, lSat; float2 lRim, lUp; float lDome; };
/// LAB Licht: Lichtrichtungen der Symbole aus U.light (Standardwerte = bisherige Konstanten).
static void paletteLight(thread GelPalette &P, constant BodyUniforms &U) {
    P.lLD = U.light[0].xyz; P.lCoat = U.light[1].xyz; P.lSat = U.light[4].xyz; P.lRim = U.light[2].xy; P.lUp = U.light[2].zw;
    P.lDome = U.light[3].x;
}

static void heatPalette(thread GelPalette &P, float hot);

static GelPalette gelPalette(int uId, float hot) {
    GelPalette P;
    if (uId == 0) {
        P.deep = float3(.0004, .13, .27); P.mid = float3(.0020, .50, .40); P.glow = float3(.075, 2.10, .90);
        P.spec = float3(1.10, 1.80, 1.60); P.coat = float3(1.60, 2.20, 2.00); P.rim = float3(.65, 3.20, 2.10);
    } else if (uId == 1) {
        P.deep = float3(.00048, .036, 2.10); P.mid = float3(.0020, .122, 2.94); P.glow = float3(.012, .285, 3.16);
        P.spec = float3(.30, .95, 2.10); P.coat = float3(.62, 1.50, 2.60); P.rim = float3(.58, 2.38, 3.68);
    } else if (uId == 4) {
        P.deep = float3(.010, .10, .004); P.mid = float3(.065, .62, .010); P.glow = float3(.80, 2.30, .050);
        P.spec = float3(1.40, 1.80, 1.00); P.coat = float3(1.80, 2.20, 1.50); P.rim = float3(2.10, 3.40, .30);
    } else if (uId == 5) {
        P.deep = float3(.15, .0015, .028); P.mid = float3(1.05, .016, .26); P.glow = float3(2.70, .26, .62);
        P.spec = float3(2.00, 1.20, 1.40); P.coat = float3(2.40, 1.70, 1.90); P.rim = float3(3.60, .95, 2.10);
    } else if (uId == 2) {
        P.deep = float3(2.20, .210, .0020); P.mid = float3(3.26, .765, .0060); P.glow = float3(3.42, .980, .038);
        P.spec = float3(2.00, 1.70, .60); P.coat = float3(2.40, 2.10, 1.10); P.rim = float3(3.05, 2.60, 1.30);
    } else {
        P.deep = float3(2.20, .040, .0035); P.mid = float3(3.38, .156, .0090); P.glow = float3(3.58, .295, .024);
        P.spec = float3(2.00, .70, .25); P.coat = float3(2.40, 1.20, .55); P.rim = float3(3.45, 1.52, .32);
    }
    heatPalette(P, hot);
    return P;
}

/// Wut-Glut der Symbole: mischt die Palette mit `hot` (0..1) ins glühende Rot.
static void heatPalette(thread GelPalette &P, float hot) {
    if (hot > 0.) {
        GelPalette H;
        H.deep = float3(.70, .004, .002); H.mid = float3(1.60, .022, .006); H.glow = float3(2.60, .200, .030);
        H.spec = float3(2.20, 1.10, .70); H.coat = float3(2.60, 1.60, 1.10); H.rim = float3(3.80, 1.10, .25);
        P.deep = mix(P.deep, H.deep, hot); P.mid = mix(P.mid, H.mid, hot); P.glow = mix(P.glow, H.glow, hot);
        P.spec = mix(P.spec, H.spec, hot); P.coat = mix(P.coat, H.coat, hot); P.rim = mix(P.rim, H.rim, hot);
    }
}

/// Eigene Farbe (nur SUPERBUBBLE_CUSTOM_PASS): Symbol-Palette aus U.own.
static GelPalette ownPalette(constant BodyUniforms &U, float hot) {
    GelPalette P;
    P.deep = U.own[0].xyz; P.mid = U.own[1].xyz; P.glow = U.own[2].xyz;
    P.spec = U.own[9].xyz; P.coat = U.own[10].xyz; P.rim = U.own[8].xyz;
    heatPalette(P, hot);
    return P;
}

/// Gel-Schattierung für eine Kugel-/Röhren-Normale (Sicht entlang +z), im Licht des Körpers.
static float3 gelShade(float3 n, GelPalette P) {
    float3 V = float3(0., 0., 1.);
    float nv = clamp(n.z, .001, 1.), thin = 1. - nv;
    float wrap = clamp((dot(n, P.lLD) + .64) / 1.64, 0., 1.);
    float dome = clamp(.5 + .5 * domeUp(n, P.lUp, P.lDome), 0., 1.);
    float fres = pow(thin, 2.35);
    float3 c = mix(P.deep * (.55 + .25 * dome), P.mid, clamp(.70 * wrap + .20 * dome, 0., 1.));
    c = mix(c, P.glow, clamp(.38 * fres + .30 * wrap * wrap, 0., 1.));
    float sat = specGGX(n, V, P.lSat, .36);
    float coat = specGGX(n, V, P.lCoat, .22);
    c += P.spec * sat * .55 + P.coat * coat / (1. + .48 * coat) * .75;
    float rimUp = .64 + .36 * clamp(dot(normalize(n.xy + float2(1e-4)), P.lRim), -1., 1.);
    c += P.rim * (fres * .15 + pow(thin, 5.) * .58) * rimUp;
    return c;
}

/// Vormultiplizierte Über-Mischung von hinten nach vorn.
static void layerOver(thread float3 &colP, thread float &alpha, float3 c, float cov) {
    cov = clamp(cov, 0., 1.);
    colP = colP * (1. - cov) + c * cov;
    alpha = alpha * (1. - cov) + cov;
}

/// Kugel (Gel-Blase) mit Radius rad an c.
static void gelBubble(float2 p, float2 c, float rad, float px, GelPalette P, thread float3 &colP, thread float &alpha) {
    if (rad <= px * .35) return;
    float2 d = (p - c) / rad;
    float dist = (length(d) - 1.) * rad;
    float cov = clamp(.5 - dist / px, 0., 1.);
    if (cov <= 0.) return;
    float2 dv = d / max(1., length(d));
    float3 n = normalize(float3(dv, sqrt(max(0., 1. - dot(dv, dv))) + .02));
    layerOver(colP, alpha, gelShade(n, P), cov);
}

/// Bogen-Röhre: Kreis (Mittelpunkt c, Radius rho), Winkelbereich a0 ± span, halbe Dicke w. Liefert Abstand und Röhren-Normale.
static float tubeArc(float2 p, float2 c, float rho, float a0, float span, float w, thread float3 &n) {
    float2 d = p - c;
    float ang = atan2(d.y, d.x);
    float da = ang - a0;
    da = da - 6.2831853 * floor((da + 3.14159265) / 6.2831853);
    if (abs(da) <= span) {
        float l = length(d);
        float t = clamp((l - rho) / w, -1., 1.);
        float2 dir = d / max(l, 1e-5);
        n = normalize(float3(dir * t, sqrt(max(0., 1. - t * t)) + .02));
        return abs(l - rho) - w;
    }
    float ae = a0 + sign(da) * span;
    float2 e = c + rho * float2(cos(ae), sin(ae));
    float2 q = (p - e) / w;
    float2 qv = q / max(1., length(q));
    n = normalize(float3(qv, sqrt(max(0., 1. - dot(qv, qv))) + .02));
    return length(p - e) - w;
}

/// Gerade Röhre von a nach b, halbe Dicke w.
static float tubeSeg(float2 p, float2 a, float2 b, float w, thread float3 &n) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0., 1.);
    float2 q = (pa - ba * h) / w;
    float2 qv = q / max(1., length(q));
    n = normalize(float3(qv, sqrt(max(0., 1. - dot(qv, qv))) + .02));
    return length(pa - ba * h) - w;
}

/// LAB: archimedische Spiral-Röhre r(θ) = r0 + b θ, θ in [0, θmax], halbe Dicke w, runde Enden.
/// Abstand radial je Windung (für flache Spiralen eine gute Näherung) und Röhren-Normale.
static float tubeSpiral(float2 p, float r0, float b, float thetaMax, float w, thread float3 &n) {
    thetaMax = max(thetaMax, .05);
    float L = length(p);
    float ang = atan2(p.y, p.x);
    float a0 = ang < 0. ? ang + 6.2831853 : ang;
    float best = 1e9, bestR = r0;
    for (int k = 0; k < 4; k++) {
        float th = a0 + 6.2831853 * float(k);
        if (th > thetaMax) break;
        float rk = r0 + b * th;
        float dk = abs(L - rk);
        if (dk < best) { best = dk; bestR = rk; }
    }
    float2 dir = p / max(L, 1e-5);
    float t = clamp((L - bestR) / w, -1., 1.);
    n = normalize(float3(dir * t, sqrt(max(0., 1. - t * t)) + .02));
    float d = best - w;
    // Runde Enden (Anfang innen, Ende außen).
    float2 e0 = float2(r0, 0.), e1 = (r0 + b * thetaMax) * float2(cos(thetaMax), sin(thetaMax));
    float d0 = length(p - e0) - w, d1 = length(p - e1) - w;
    if (d0 < d) { float2 qv = (p - e0) / w; qv /= max(1., length(qv)); n = normalize(float3(qv, sqrt(max(0., 1. - dot(qv, qv))) + .02)); d = d0; }
    if (d1 < d) { float2 qv = (p - e1) / w; qv /= max(1., length(qv)); n = normalize(float3(qv, sqrt(max(0., 1. - dot(qv, qv))) + .02)); d = d1; }
    return d;
}

static void tubeLayer(float d, float3 n, float px, GelPalette P, thread float3 &colP, thread float &alpha) {
    float cov = clamp(.5 - d / px, 0., 1.);
    if (cov > 0.) layerOver(colP, alpha, gelShade(n, P), cov);
}

struct SymbolFragmentOut {
    float4 color [[color(0)]];
    float4 phase [[color(1)]];
};

template <bool OWNCOLOR>
static SymbolFragmentOut symbolShade(SymbolVaryings in, constant BodyUniforms &U) {
    float2 p = in.world;
    float R = max(U.sym.z, .05);
    float2 a = U.sym.xy;
    float t = U.misc.x;
    float uEncode = U.misc.y;
    int uId = int(U.ids.x + .5);
    float anger = clamp(U.ids.z, 0., 1.);
    float aha = clamp(U.reac.x, 0., 1.), conf = clamp(U.reac.y, 0., 1.), prog = clamp(U.reac.z, 0., 1.);
    float thinkSym = clamp(U.reac.w, 0., 1.);
    float px = max(fwidth(p.x), 1e-4);
    float3 colP = float3(0.);
    float alpha = 0.;
    GelPalette P = OWNCOLOR ? ownPalette(U, 0.) : gelPalette(uId, 0.);
    paletteLight(P, U);
    // LAB Positionen: Lage der Symbole zur freien, zur Bildmitte gerichteten Seite gespiegelt (m = ±1 je Achse);
    // die Formen selbst bleiben aufrecht und lesbar (Fragezeichen nie gespiegelt).
    float2 m = U.pose.xy;

    // LAB (23.11.2026): Grübelkringel statt der drei Denkblasen – eine zarte Comic-Spirale aus Gel-Röhre,
    // gleiches Strichgewicht und ähnliche Größe wie Fragezeichen und Wut-Ader, nah am Kopf auf der freien Seite.
    // Ruhig animiert: langsames Drehen und sanftes Atmen; wächst beim Einsetzen aus der Mitte heraus.
    if (thinkSym > .001) {
        float grow = smoothstep(0., .85, thinkSym);
        float sz = R * 1.05 * (1. + .045 * sin(t * 1.9));
        float2 kc = a + R * (float2(-.60, 1.36) * m);
        float2 q = rot2(p - kc, -t * .85) / max(sz, 1e-4);
        float pxq = px / max(sz, 1e-4);
        float3 n;
        // 1,4 Windungen von innen (r 0,04) nach außen (r 0,30); beim Einsetzen wächst nur die Länge, die Steigung bleibt.
        float turnsFull = 1.4 * 6.2831853;
        float d = tubeSpiral(q, .04, (.30 - .04) / turnsFull, turnsFull * grow, .055, n);
        tubeLayer(d, n, pxq, P, colP, alpha);
    }

    // Wut: heiße Dampf-Bläschen steigen vom Kopf auf, dazu eine pulsierende Comic-Ader schräg rechts über dem Kopf.
    float angerSym = smoothstep(.30, .55, anger);
    if (angerSym > .001) {
        GelPalette H = OWNCOLOR ? ownPalette(U, 1.) : gelPalette(uId, 1.);
        paletteLight(H, U);
        // LAB Positionen: eigene waagrechte Seite (an den Seitenmitten zur Bildmitte), Dampf dort zusätzlich zur Mitte versetzt.
        float2 mA = float2(U.pose.z, m.y);
        float steamShift = U.pose.w;
        for (int k = 0; k < 6; k++) {
            float fk = float(k);
            float f = fract(t * .95 + fk * .1667 + .13 * sin(fk * 4.1));
            float2 base = a + R * (float2(-.78 + .26 * fk + steamShift, .78 + .10 * sin(fk * 2.3)) * mA);
            float2 cpos = base + R * (float2(.10 * sin(f * 7. + fk * 1.9), 1.05 * f) * mA);
            float rad = R * (.068 + .022 * sin(fk * 3.7)) * sqrt(max(0., 1. - f)) * smoothstep(0., .12, f) * angerSym;
            gelBubble(p, cpos, rad, px, H, colP, alpha);
        }
        float pulse = pow(.5 + .5 * sin(t * 7.6), 2.);
        float sz = R * .27 * angerSym * (1. + .16 * pulse);
        float2 q = rot2(p - (a + R * (float2(.62, .98) * mA)), .25 * mA.x * mA.y) / max(sz, 1e-4);
        float pxq = px / max(sz, 1e-4);
        for (int k = 0; k < 4; k++) {
            float2 sg = float2((k & 1) ? 1. : -1., (k & 2) ? 1. : -1.);
            float3 n;
            float d = tubeArc(q, sg * .78, .56, atan2(-sg.y, -sg.x), .66, .17, n);
            tubeLayer(d, n, pxq, H, colP, alpha);
        }
    }

    // Aha: heller Lichtfunke (vierzackiger Stern) mit kleinem Nebenfunken, kurz aufleuchtend.
    if (aha > .001) {
        float pop = aha * (.75 + .45 * sin(3.14159265 * min(1., prog * 1.3)));
        float2 sc = a + R * (float2(-.42, 1.22) * m);
        float sz = R * .30 * pop;
        float3 hot = float3(5.2, 4.6, 3.0);
        float3 tint = mix(P.rim * .55, hot * .45, .35);
        for (int k = 0; k < 2; k++) {
            float2 cc = k == 0 ? sc : sc + R * (float2(.36, .26) * m);
            float s = k == 0 ? sz : sz * .45;
            if (s <= px * .4) continue;
            float2 q = rot2(p - cc, .35 * prog + float(k) * .6) / s;
            float f = pow(abs(q.x), .55) + pow(abs(q.y), .55);
            float aaf = max(fwidth(f), 1e-4);
            float cov = clamp((1. - f) / aaf + .5, 0., 1.);
            if (cov > 0.) {
                float core = 1. - smoothstep(0., .9, length(q));
                float3 col = mix(tint, hot * 1.7, core);
                layerOver(colP, alpha, col, cov);
            }
        }
    }

    // Hä?: schwebendes Fragezeichen aus Gel-Röhren (Haken, Hals, Punkt), wackelt leicht.
    if (conf > .001) {
        float sz = R * .82 * conf * (1. + .08 * sin(t * 9.));
        float2 qc = a + R * (float2(-.58, 1.45) * m);
        float2 q = rot2(p - qc, .20 * sin(t * 5.5) - .12 * m.x) / max(sz, 1e-4);
        float pxq = px / max(sz, 1e-4);
        float w = .072;
        float3 n;
        float d = tubeArc(q, float2(0., .30), .20, 1.25, 2.20, w, n);
        tubeLayer(d, n, pxq, P, colP, alpha);
        float2 hookEnd = float2(0., .30) + .20 * float2(cos(1.25 - 2.20), sin(1.25 - 2.20));
        d = tubeSeg(q, hookEnd, float2(.0, .04), w, n);
        tubeLayer(d, n, pxq, P, colP, alpha);
        d = tubeSeg(q, float2(.0, .04), float2(.0, -.07), w, n);
        tubeLayer(d, n, pxq, P, colP, alpha);
        float2 dq = (q - float2(.0, -.25)) / .082;
        float2 dv = dq / max(1., length(dq));
        n = normalize(float3(dv, sqrt(max(0., 1. - dot(dv, dv))) + .02));
        tubeLayer((length(dq) - 1.) * .082, n, pxq, P, colP, alpha);
    }

    if (alpha < .004) discard_fragment();
    SymbolFragmentOut o;
    o.color = float4(colP / alpha * uEncode, alpha);
    o.phase = float4(1., 0., 0., 0.);
    return o;
}

fragment SymbolFragmentOut symbol_fs(SymbolVaryings in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    return symbolShade<false>(in, U);
}

// ---------------------------------------------------------------------------------------------
// Abschluss-Pass (Bloom, ACES, Gamma, Alpha-Maske)
// ---------------------------------------------------------------------------------------------
struct QuadOut {
    float4 position [[position]];
};

vertex QuadOut quad_vs(uint vid [[vertex_id]]) {
    QuadOut o;
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    o.position = float4(p * 2. - 1., 0., 1.);
    return o;
}

constexpr sampler mipSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

static float3 tapL(texture2d<float> src, float2 uv, float l) { return src.sample(mipSampler, uv, level(l)).rgb; }

static float3 blurL(texture2d<float> src, float2 uv, float l, float2 srcSize) {
    float2 o = exp2(l) * 0.75 / srcSize;
    return 0.25 * (tapL(src, uv + float2(o.x, o.y), l) + tapL(src, uv + float2(-o.x, o.y), l) +
                   tapL(src, uv + float2(o.x, -o.y), l) + tapL(src, uv - o, l));
}

static float3 aces(float3 x) {
    return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

static float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

fragment float4 final_fs(QuadOut in [[stage_in]],
                         constant FinalUniforms &F [[buffer(0)]],
                         texture2d<float> src [[texture(0)]],
                         texture2d<float> phaseTex [[texture(1)]]) {
    float2 uRes = F.resSrc.xy, uSrcSize = F.resSrc.zw;
    float uDec = F.params.x, uExposure = F.params.z;
    // Ziel und Quelle haben in Metal dieselbe Orientierung (Ursprung oben links) -> kein Flip nötig.
    float2 uv = in.position.xy / uRes;
    float4 ph = phaseTex.sample(linearSampler, uv);
    float blobMask = smoothstep(0.02, 0.65, ph.x);
    if (blobMask <= 0.001) {
        return float4(0.0);
    }
    float3 c = max(src.sample(mipSampler, uv, level(0.0)).rgb, 0.0) * uDec;
    float3 bl = (blurL(src, uv, F.bloomL.x, uSrcSize) * 0.32 + blurL(src, uv, F.bloomL.y, uSrcSize) * 0.38 + blurL(src, uv, F.bloomL.z, uSrcSize) * 0.30) * uDec;
    float3 bloom = bl * float3(0.007, 0.010, 0.018) + max(bl - 1.50, 0.0) * float3(0.026, 0.030, 0.046);
    float inkKeep = mix(0.05, 1.0, smoothstep(0.004, 0.035, luma(c)));
    bloom *= inkKeep;

    float3 col = pow(aces((c + bloom) * uExposure), float3(1.0 / 2.2));
    col = clamp(mix(float3(luma(col)), col, 1.05), 0.0, 1.0);
    return float4(col * blobMask, blobMask);
}

/// LAB Götterspeise & Hover-Durchblick: wie final_fs (ACES, Gamma, Sättigung, HDR-Bloom auf dem Neon-HDR der Götterspeise),
/// zusätzlich Deckung aus dem Alpha des Farbpuffers und `params.w` = Hover-Durchblick (0..1, Figur leicht durchlässiger).
/// Streng vormultipliziert.
fragment float4 final_optik_fs(QuadOut in [[stage_in]],
                               constant FinalUniforms &F [[buffer(0)]],
                               texture2d<float> src [[texture(0)]],
                               texture2d<float> phaseTex [[texture(1)]]) {
    float2 uRes = F.resSrc.xy, uSrcSize = F.resSrc.zw;
    float uDec = F.params.x, uExposure = F.params.z;
    float peek = clamp(F.params.w, 0., 1.);
    float2 uv = in.position.xy / uRes;
    float4 ph = phaseTex.sample(linearSampler, uv);
    float blobMask = smoothstep(0.02, 0.65, ph.x);
    if (blobMask <= 0.001) return float4(0.0);   // 0 Außenschatten: außerhalb der Silhouette nichts
    float4 s0 = src.sample(mipSampler, uv, level(0.0));
    float opacity = clamp(s0.a / max(ph.x, 1e-3), 0.0, 1.0);
    float3 c = max(s0.rgb / max(opacity, 1e-3), 0.0) * uDec;
    float3 bl = (blurL(src, uv, F.bloomL.x, uSrcSize) * 0.32 + blurL(src, uv, F.bloomL.y, uSrcSize) * 0.38 + blurL(src, uv, F.bloomL.z, uSrcSize) * 0.30) * uDec;
    float3 bloom = bl * float3(0.007, 0.010, 0.018) + max(bl - 1.50, 0.0) * float3(0.026, 0.030, 0.046);
    float inkKeep = mix(0.05, 1.0, smoothstep(0.004, 0.035, luma(c)));
    bloom *= inkKeep;

    float3 col = pow(aces((c + bloom) * uExposure), float3(1.0 / 2.2));
    col = clamp(mix(float3(luma(col)), col, 1.05), 0.0, 1.0);
    float a = blobMask * opacity * (1.0 - 0.40 * peek);
    return float4(col * a, a);
}

// ---------------------------------------------------------------------------------------------
// Eigene Farbe (Farb-ID 6): eigene Metal-Kompilationseinheit (der Renderer übersetzt sie nur bei Bedarf mit
// SUPERBUBBLE_CUSTOM_PASS). So teilen die Pipelines der 6 festen Farben keine Arithmetik mit diesen Einstiegen und
// bleiben bitgleich. Rahmenschatten: ADJUSTABLE = true deckt Standard und Variante B zur Laufzeit ab (U.bezel.w).
// ---------------------------------------------------------------------------------------------
#ifdef SUPERBUBBLE_CUSTOM_PASS
fragment BodyFragmentOut body_custom_fs(BodyVaryings in [[stage_in]],
                                        constant BodyUniforms &U [[buffer(1)]],
                                        depth2d<float> shadowMap [[texture(0)]]) {
    if (U.light[3].w > 0.f) {
        return bodyShade<true, true, false, true, false, true>(in, U, shadowMap, U.light[0].xyz, U.light[1].xyz, U.light[4].xyz,
                                                               U.light[2].xy, U.light[2].zw, U.light[3].x, U.light[3].yz);
    }
    const float3 LD = float3(-0.3197922, 0.5796234, 0.7495130);
    const float3 L_COAT = float3(-0.2182179, 0.7201190, 0.6581805);
    return bodyShade<false, true, false, true, false, true>(in, U, shadowMap, LD, L_COAT, LD, float2(-.35, .94), float2(0., 1.), 0.f, LD.xy / LD.z);
}

fragment BodyFragmentOut body_custom_belly_fs(BodyVaryings in [[stage_in]],
                                              constant BodyUniforms &U [[buffer(1)]],
                                              depth2d<float> shadowMap [[texture(0)]],
                                              constant BellyUniforms &B [[buffer(2)]], texture2d<float> bellyTex [[texture(2)]]) {
    float4 layer = bellyLayer(in.world, in.normal, B, bellyTex);
    if (U.light[3].w > 0.f) {
        return bodyShade<true, true, false, true, true, true>(in, U, shadowMap, U.light[0].xyz, U.light[1].xyz, U.light[4].xyz,
                                                              U.light[2].xy, U.light[2].zw, U.light[3].x, U.light[3].yz, layer);
    }
    const float3 LD = float3(-0.3197922, 0.5796234, 0.7495130);
    const float3 L_COAT = float3(-0.2182179, 0.7201190, 0.6581805);
    return bodyShade<false, true, false, true, true, true>(in, U, shadowMap, LD, L_COAT, LD, float2(-.35, .94), float2(0., 1.), 0.f, LD.xy / LD.z, layer);
}

fragment BodyFragmentOut body_jelly_custom_fs(JellyVaryings in [[stage_in]],
                                              constant BodyUniforms &U [[buffer(1)]],
                                              depth2d<float> shadowMap [[texture(0)]],
                                              texture2d<float> bgTex [[texture(1)]]) {
    return jellyFragment<true, false, true>(in, U, shadowMap, bgTex);
}

fragment BodyFragmentOut body_jelly_custom_belly_fs(JellyVaryings in [[stage_in]],
                                                    constant BodyUniforms &U [[buffer(1)]],
                                                    depth2d<float> shadowMap [[texture(0)]],
                                                    texture2d<float> bgTex [[texture(1)]],
                                                    constant BellyUniforms &B [[buffer(2)]], texture2d<float> bellyTex [[texture(2)]]) {
    return jellyFragment<true, true, true>(in, U, shadowMap, bgTex, bellyLayer(in.world, in.skinNormal, B, bellyTex));
}

fragment SymbolFragmentOut symbol_custom_fs(SymbolVaryings in [[stage_in]], constant BodyUniforms &U [[buffer(1)]]) {
    return symbolShade<true>(in, U);
}
#endif

// ---------------------------------------------------------------------------------------------
// Freie 3D-Stile (Etappe 1): eigene Metal-Kompilationseinheit (der Renderer übersetzt sie nur bei Bedarf mit
// SUPERBUBBLE_EMPTY_PASS + SUPERBUBBLE_FREE_PASS). Kein Einstieg oberhalb dieses Blocks wird verändert oder mitbenutzt;
// alle Namen tragen das Präfix fb/Free/free_. Port der WebGL2-Prototypen (nur gelesen):
//   Prototyp 1 (metaball-vorschlag.html): 0 Neon-Gel, 1 Lichtbrechung (Raymarching, OKLCh-Mischung, HDR-Bloom, ACES)
//   Prototyp 2 (metaball-referenzen.html): 2 Samt-Stern, 3 Beeren-Cluster, 4 Samt-Blume mit Gesicht (Anzeigewerte)
// Pässe: free_scene_fs (RGBA16F, vormultipliziert) -> free_bloom_down_fs/free_bloom_up_fs (nur 0/1) -> free_final_fs.
// Außerhalb der Silhouette ist RGBA streng 0.
// ---------------------------------------------------------------------------------------------
#ifdef SUPERBUBBLE_FREE_PASS
#define FB_MAX_BALLS 20

struct FreeBubbleUniforms {
    float4 balls[FB_MAX_BALLS];    // xyz Kugelmitte (Welt), w größte Halbachse (0 = aus)
    float4 radii[FB_MAX_BALLS];    // xyz Halbachsen, w stabiler Material-Index
    float4 colors[FB_MAX_BALLS];   // xyz OKLab, w Leuchtkraft
    float4 palette[5];             // lineares sRGB (Rolle je Stil)
    float4 view;                   // xy Figurmitte (Zielpixel, Ursprung oben links), z Pixel je Welteinheit, w Zeit
    float4 shape;                  // x smin-k, y Farbschärfe, z Kräusel-Amplitude, w Grenzradius
    float4 mood;                   // x Hitze, y Pegel, z Höhen, w Präsenz
    float4 mode;                   // x Variante, y Kugelanzahl, z Gesichts-Kugel (-1), w Vorderlippe (-1)
    float4 face;                   // x Mund, y Lidschlag, z Flüstern, w Nachdenken
    float4 gaze;                   // xy Blick, z Stille, w Flüster-Schimmer (kühler, gedämpfter Glanz)
    float4 backdrop;               // xy UV-Ursprung, zw UV-Größe
    float4 target;                 // xy Zielgröße (Pixel), z Hintergrund vorhanden, w frei
    // 0.4.2: Klangfarbe (identisch zu FreeBubbleUniforms in FreeBubbleSim.swift)
    float4 timbre;                 // x Zischen, y Schwerpunkt −1 dunkel … +1 hell, z Plosiv-Blitz, w Flachheit
    float4 vowel;                  // x Offenheit (A), y Helligkeit (I/E), z Stimmhöhe −1..+1, w Dunkel (U/O)
    float4 ripple;                 // x Zisch-Phase, y Stoßwellen-Radius (Welt), z Stoßwellen-Amplitude, w Raymarch-Schrittfaktor
    float4 axes[FB_MAX_BALLS];     // xyz Streckachse, w Streckfaktor ≥ 1 (1 = Ellipsoid)
};

struct FreeBloomUniforms {
    float4 sizes;                  // xy Quell-Texel (1/Größe), zw Zielgröße
    float4 params;                 // x Schwelle, y 1 = erster Schritt (mit Schwelle), zw frei
};

struct FreeFinalUniforms {
    float4 size;                   // xy Zielgröße, zw frei
    float4 params;                 // x Bloom-Stärke, y Belichtung, z 1 = HDR (ACES + Gamma), 0 = Anzeigewerte
};

struct FreeQuadOut {
    float4 position [[position]];
};

constant float FB_CAM_Z = 7.0;
constant float FB_RIP_F = 10.0;      // Grund-Kräuseln (ruhig); Zischen steigert auf 12
constant float FB_SHOCK_W = 0.16;    // Breite der Stoßwellen-Front (Welt)
constexpr sampler fbSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

vertex FreeQuadOut free_quad_vs(uint vid [[vertex_id]]) {
    FreeQuadOut o;
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    o.position = float4(p * 2. - 1., 0., 1.);
    return o;
}

static float fbSat(float v) { return clamp(v, 0.0, 1.0); }
static float fbLuma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
static float3 fbHueOf(float3 c) { return c / max(max(c.r, max(c.g, c.b)), 1e-4); }
static float3 fbToDisplay(float3 lin) {
    float3 c = clamp(lin, 0.0, 1.0);
    return select(1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c * 12.92, c <= 0.0031308);
}

// ---- Signed Distance: Ellipsoide (0.4.2: optional entlang einer Achse gestreckt), polynomiales smin, Kräuseln ----
/// Streckung um den Faktor s entlang der Einheitsachse a: Koordinate entlang a wird um 1/s gestaucht (Form wird länger).
/// Rückgabe: Anteil (1 − 1/s), 0 = keine Streckung (dann exakt das bisherige Ellipsoid).
static float fbStretch(float4 ax) { return ax.w > 1.0001 ? 1.0 - 1.0 / ax.w : 0.0; }

static float fbBall(float3 p, float4 b, float4 r, float4 ax) {
    float3 v = p - b.xyz;
    float sa = fbStretch(ax);
    v -= ax.xyz * (dot(v, ax.xyz) * sa);
    float3 q = v / r.xyz;
    return (length(q) - 1.0) * min(r.x, min(r.y, r.z));
}

/// Oberflächen-Auslenkung: Kräuseln mit Ortsfrequenz 10 bis 12 und fortlaufender Zisch-Phase,
/// dazu eine von innen nach außen laufende radiale Druckwelle (Plosive).
/// Negativ = Haut wölbt sich nach außen. Beim Zischen wird das Kräuseln einseitig (nur Buckel nach außen, a·(½s − ½) statt a·s):
/// es kann Flächen dann nur erweitern, nie Lücken oder Löcher aufreißen. fbRippleG ist der exakte Gradient von fbRippleV.
static float fbRippleV(float3 p, constant FreeBubbleUniforms &U) {
    float v = 0.0;
    float a = U.shape.z;
    if (a > 0.0) {
        float t = U.view.w, F = mix(FB_RIP_F, 12.0, clamp(U.timbre.x, 0.0, 1.0)), hp = U.ripple.x;
        float3 ph = p * F + float3(t * 3.1 + hp, -t * 2.3 - hp * 0.75, t * 1.7 + hp * 0.5);
        float hs = clamp(U.timbre.x, 0.0, 1.0);
        float sv = sin(ph.x) * sin(ph.y) * sin(ph.z);
        v += a * (mix(1.0, 0.5, hs) * sv - 0.5 * hs);
    }
    float A = U.ripple.z;
    if (A > 0.0) {
        float x = (length(p) - U.ripple.y) / FB_SHOCK_W;
        v -= A * exp(-x * x);
    }
    return v;
}

static float3 fbRippleG(float3 p, constant FreeBubbleUniforms &U) {
    float3 g = float3(0.0);
    float a = U.shape.z;
    if (a > 0.0) {
        float t = U.view.w, F = mix(FB_RIP_F, 12.0, clamp(U.timbre.x, 0.0, 1.0)), hp = U.ripple.x;
        float3 ph = p * F + float3(t * 3.1 + hp, -t * 2.3 - hp * 0.75, t * 1.7 + hp * 0.5);
        float3 s = sin(ph), c = cos(ph);
        g += a * mix(1.0, 0.5, clamp(U.timbre.x, 0.0, 1.0)) * F * float3(c.x * s.y * s.z, s.x * c.y * s.z, s.x * s.y * c.z);
    }
    float A = U.ripple.z;
    if (A > 0.0) {
        float r = max(length(p), 1e-5);
        float x = (r - U.ripple.y) / FB_SHOCK_W;
        g += A * exp(-x * x) * (2.0 * x / FB_SHOCK_W) * (p / r);
    }
    return g;
}

static float fbField(float3 p, constant FreeBubbleUniforms &U) {
    float k = max(U.shape.x, 1e-4);
    float d = 1e5;
    int n = int(U.mode.y);
    for (int i = 0; i < FB_MAX_BALLS; i++) {
        if (i >= n) break;
        float4 b = U.balls[i];
        if (b.w <= 0.0) continue;
        float di = fbBall(p, b, U.radii[i], U.axes[i]);
        float h = clamp(0.5 + 0.5 * (di - d) / k, 0.0, 1.0);
        d = mix(di, d, h) - k * h * (1.0 - h);
    }
    return d;
}

/// Feld samt Auslenkung (überall exakt; die Steilheit des Kräuselns fängt der Schrittfaktor U.ripple.w ab).
static float fbMap(float3 p, constant FreeBubbleUniforms &U) {
    return fbField(p, U) + fbRippleV(p, U);
}

struct FbSurface { float3 n; int id; float gap; };

/// Normale (analytischer smin-Gradient), nächste Kugel und Abstand zur zweitnächsten (Kontakt-Kehlen).
static FbSurface fbSurface(float3 p, constant FreeBubbleUniforms &U) {
    float k = max(U.shape.x, 1e-4);
    float d = 1e5, first = 1e5, second = 1e5;
    float3 g = float3(0.0, 1.0, 0.0);
    int id = 0;
    int n = int(U.mode.y);
    for (int i = 0; i < FB_MAX_BALLS; i++) {
        if (i >= n) break;
        float4 b = U.balls[i];
        if (b.w <= 0.0) continue;
        float4 r = U.radii[i], ax = U.axes[i];
        float sa = fbStretch(ax);
        float3 w0 = p - b.xyz;
        float3 v = (w0 - ax.xyz * (dot(w0, ax.xyz) * sa)) / r.xyz;
        float lv = max(length(v), 1e-5);
        float mr = min(r.x, min(r.y, r.z));
        float di = (lv - 1.0) * mr;
        if (di < first) { second = first; first = di; id = i; } else { second = min(second, di); }
        float h = clamp(0.5 + 0.5 * (di - d) / k, 0.0, 1.0);
        d = mix(di, d, h) - k * h * (1.0 - h);
        float3 gw = v / lv / r.xyz * mr;
        gw -= ax.xyz * (dot(ax.xyz, gw) * sa);   // Gradient der gestreckten Form (symmetrische Streck-Matrix)
        g = mix(gw, g, h);
    }
    g += fbRippleG(p, U);
    FbSurface s;
    s.n = g / max(length(g), 1e-6);
    s.id = id;
    s.gap = min(second - first, 8.0);
    return s;
}

// ---- Farbe (Prototyp 1): Gewichte unabhängig von der Reihenfolge, Mischung in OKLCh -------------------
static float3 fbOklabToLinear(float3 c) {
    float l_ = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
    float m_ = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
    float s_ = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
    float l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_;
    return max(float3( 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                      -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), 0.0);
}

static float4 fbColorAt(float3 p, constant FreeBubbleUniforms &U) {
    float sharp = U.shape.y;
    float L = 0.0, C = 0.0, glow = 0.0, ws = 0.0;
    float2 ab = float2(0.0);
    int n = int(U.mode.y);
    for (int i = 0; i < FB_MAX_BALLS; i++) {
        if (i >= n) break;
        float4 b = U.balls[i];
        if (b.w <= 0.0) continue;
        float4 r = U.radii[i];
        float di = fbBall(p, b, r, U.axes[i]) / max(min(r.x, min(r.y, r.z)), 0.08);
        float w = exp2(-clamp(di * sharp, -24.0, 40.0));
        float4 c = U.colors[i];
        L += w * c.x;
        ab += w * c.yz;
        C += w * length(c.yz);
        glow += w * c.w;
        ws += w;
    }
    ws = max(ws, 1e-6);
    L /= ws; C *= 1.12 / ws; glow /= ws;
    float la = length(ab);
    ab = la > 1e-6 ? ab / la * C : float2(0.0);
    return float4(fbOklabToLinear(float3(L, ab)), glow);
}

// ---- Studio-Umgebung: Softbox oben links, Streiflicht rechts, warmer Boden ----------------------------
static float3 fbEnvStudio(float3 r) {
    float3 c = mix(float3(0.012, 0.013, 0.018), float3(0.15, 0.16, 0.19), smoothstep(-0.5, 0.85, r.y));
    float3 L1 = normalize(float3(-0.55, 0.62, 0.56));
    float3 T1 = normalize(cross(L1, float3(0.0, 0.0, 1.0)));
    float3 B1 = cross(T1, L1);
    float f1 = dot(r, L1);
    if (f1 > 0.0) {
        float2 q = float2(dot(r, T1), dot(r, B1)) / f1;
        c += float3(1.0, 0.97, 0.93) * 6.5 * smoothstep(0.46, 0.38, abs(q.x)) * smoothstep(0.30, 0.22, abs(q.y));
    }
    float3 L2 = normalize(float3(0.92, 0.10, 0.30));
    float3 T2 = normalize(cross(L2, float3(0.0, 1.0, 0.0)));
    float f2 = dot(r, L2);
    if (f2 > 0.0) {
        float2 q = float2(dot(r, T2), dot(r, cross(T2, L2))) / f2;
        c += float3(0.80, 0.88, 1.0) * 2.4 * smoothstep(0.10, 0.06, abs(q.x)) * smoothstep(0.70, 0.55, abs(q.y));
    }
    c += float3(0.09, 0.06, 0.04) * smoothstep(-0.15, -0.9, r.y);
    return c;
}

static float3 fbInvAces(float3 y) {
    float3 a = 2.43 * y - 2.51;
    float3 b = 0.59 * y - 0.03;
    float3 c = 0.14 * y;
    return (-b - sqrt(max(b * b - 4.0 * a * c, 0.0))) / (2.0 * a);
}
static float3 fbToHDR(float3 lin) { return fbInvAces(clamp(lin, 0.0, 0.90)); }

/// Hintergrund hinter dem Pixel (linear). Ohne Live-Pixel: ruhiges dunkles Studio-Motiv, damit das Glas als dunkler
/// Kristall deckend bleibt (nie eine blasse Transparenzscheibe über unverzerrtem Grund).
static float3 fbBackdrop(float2 px, constant FreeBubbleUniforms &U, texture2d<float> bg) {
    float2 tsz = max(U.target.xy, float2(1.0));
    if (U.target.z > 0.5) {
        float2 uv = (px / tsz - U.backdrop.xy) / max(U.backdrop.zw, float2(1e-4));
        // Der gebrochene Strahl kann mehrere Hintergrundtexel je Bildpixel überstreichen.
        return bg.sample(fbSampler, clamp(uv, float2(0.0005), float2(0.9995)), min_lod_clamp(1.0)).rgb;
    }
    float2 uv = px / tsz;
    float3 c = mix(float3(0.16, 0.17, 0.20), float3(0.025, 0.028, 0.038), smoothstep(-0.1, 1.1, uv.y));
    float2 s = (uv - float2(0.30, 0.24)) / float2(0.22, 0.12);
    c += float3(0.55, 0.52, 0.48) * exp(-dot(s, s));
    c += float3(0.05, 0.06, 0.08) * smoothstep(0.42, 0.5, fract(uv.x * 7.0 + uv.y * 3.0));
    return c;
}

// ---- 0 · Neon-Gel: Pigment-Kern -> Gel-Mitte -> Glüh-Rand, Klarlack, Schlick-Fresnel ------------------
static float3 fbShadeNeonGel(float3 p, float3 n, float3 rd, float4 col, constant FreeBubbleUniforms &U) {
    float3 v = -rd;
    float ndv = clamp(dot(n, v), 0.0, 1.0);
    float3 L = normalize(float3(-0.45, 0.70, 0.55));
    float wrap = clamp(dot(n, L) * 0.5 + 0.5, 0.0, 1.0);
    float inner = clamp(-fbMap(p - n * 0.34, U) / 0.34, 0.0, 1.0);
    float ao = clamp(0.35 + 0.65 * fbMap(p + n * 0.14, U) / 0.14, 0.0, 1.0);
    float heat = U.mood.x;
    float3 hue = fbHueOf(col.rgb);
    hue = mix(hue, fbHueOf(hue * float3(1.0, 0.50, 0.30) + float3(0.35, 0.02, 0.0)), heat * 0.70);
    float3 deep = pow(hue, float3(2.6)) * 0.12;
    float3 mid  = pow(hue, float3(1.6)) * 1.0;
    float3 glow = pow(hue, float3(1.0)) * 2.6;
    float lit = clamp(0.62 * wrap + 0.30 * inner, 0.0, 1.0);
    float3 body = mix(deep, mid, lit);
    float fr = pow(1.0 - ndv, 3.0);
    body = mix(body, glow, clamp(0.30 * fr + 0.20 * inner * inner * (0.5 + col.a) + 0.35 * heat * inner, 0.0, 1.0));
    body += mid * pow(clamp(dot(-n, L) * 0.5 + 0.5, 0.0, 1.0), 3.0) * 0.45 * inner;
    float bright = clamp((fbLuma(mid) - 0.15) / 0.6, 0.0, 1.0);
    body *= mix(mix(1.0, 0.55, bright), 1.0, smoothstep(0.15, 0.75, wrap));
    body *= mix(0.40, 1.0, ao);
    body += glow * fr * fr * 0.9;
    // 0.4.2 Klangfarbe: dunkel -> tiefer, satter Glut-Kern bei dunklerer Haut; hell -> Fresnel-Saum leuchtet;
    // Zischen -> kühler Fresnel-Rand; Plosiv -> Lichtblitz aus dem Inneren
    float dk = clamp(U.vowel.w, 0.0, 1.0), br = clamp(U.vowel.y, 0.0, 1.0), hs = clamp(U.timbre.x, 0.0, 1.0), fx = clamp(U.timbre.z, 0.0, 1.0);
    body = mix(body, body * 0.70 + pow(hue, float3(2.0)) * 1.6 * inner * inner, 0.65 * dk);
    body += glow * fr * 0.85 * br;
    body += float3(0.55, 0.82, 1.15) * fr * 0.9 * hs;
    body += glow * fx * (0.25 + 0.75 * inner) * 0.85;
    float3 R = reflect(rd, n);
    float F = 0.04 + 0.96 * pow(1.0 - ndv, 5.0);
    float3 coat = fbEnvStudio(R) * (0.10 + 0.90 * F) * (1.0 + 0.6 * br);
    float3 H = normalize(L + v);
    coat += float3(1.0, 0.98, 0.95) * pow(max(dot(n, H), 0.0), mix(260.0, 520.0, br)) * 10.0 * (1.0 + 0.8 * br);
    return body + coat * mix(0.8, 1.0, ao);
}

// ---- 1 · Lichtbrechung: Eintritt/Austritt brechen, Beer-Lambert über die echte Dicke, Dispersion je Kanal ----
static float3 fbShadeGlass(float3 p, float3 n, float3 rd, float2 fc, constant FreeBubbleUniforms &U, texture2d<float> bg) {
    float3 v = -rd;
    float ndv = clamp(dot(n, v), 0.0, 1.0);
    float F = 0.03 + 0.97 * pow(1.0 - ndv, 5.0);
    float3 rdi = refract(rd, n, 1.0 / 1.335);
    float ti = 0.03, lastT = 0.0, lastD = 0.0;
    for (int i = 0; i < 28; i++) {
        float dd = -fbMap(p + rdi * ti, U);
        if (dd < 0.003) {
            // Zwischen den letzten beiden Proben bis zur Nullstelle interpolieren.
            if (lastD > dd) ti = clamp(ti + dd * (ti - lastT) / (lastD - dd), lastT, ti + 0.02);
            break;
        }
        lastT = ti;
        lastD = dd;
        ti += max(dd * min(0.9, U.ripple.w), 0.02);
    }
    float3 pe = p + rdi * ti;
    float3 ne = fbSurface(pe, U).n;
    float3 midP = p + rdi * (ti * 0.5);
    float4 cm = fbColorAt(midP, U);
    float depthMid = clamp(-fbMap(midP, U), 0.0, 1.0);
    float ppu = U.view.z;
    float bgLight = U.target.z > 0.5 ? smoothstep(0.12, 0.30, fbLuma(bg.sample(fbSampler, float2(0.5), level(14.0)).rgb)) : 0.0;
    float3 bd;
    float opticalDepth = 1.0 - exp(-ti);
    float dk = clamp(U.vowel.w, 0.0, 1.0), br = clamp(U.vowel.y, 0.0, 1.0), fx = clamp(U.timbre.z, 0.0, 1.0);
    float3 etas = float3(1.335) + float3(-0.035, 0.0, 0.045) * (1.0 + 1.6 * clamp(br + fx, 0.0, 1.0));   // hell/Plosiv: stärkere Dispersion
    for (int c = 0; c < 3; c++) {
        float3 ro2 = refract(rdi, -ne, etas[c]);
        // Am Grenzwinkel geht die Transmission stetig in Totalreflexion über.
        float cosExit = max(0.0, dot(ro2, ne));
        ro2 = mix(reflect(rdi, -ne), ro2, smoothstep(0.0, 0.12, cosExit * cosExit));
        // Der Bildschirm liegt direkt hinter dem Gel: Der Versatz entsteht vor allem
        // auf dem Weg im Material. Der Austrittsstrahl legt nur einen kurzen Luftweg zurück.
        float3 entry = refract(rd, n, 1.0 / etas[c]);
        float2 off = ppu * ((entry.xy - rd.xy) * opticalDepth + 0.018 * (ro2.xy - rd.xy));
        bd[c] = fbBackdrop(fc + float2(off.x, -off.y), U, bg)[c];   // Welt-y nach oben, Pixel-y nach unten
    }
    float3 hue = fbHueOf(cm.rgb);
    float3 absorb = (-log(clamp(hue, float3(0.06), float3(1.0))) * 0.07 + 0.005) * mix(1.0, 2.6, bgLight) * (1.0 + 1.6 * dk);   // dunkel: tiefere Absorption
    float3 T = exp(-absorb * ti);
    float3 col = fbToHDR((bd * 1.04 + 0.006) * T * (1.0 - 0.6 * F));
    col += pow(hue, float3(1.4)) * smoothstep(0.25, 0.75, depthMid) * (0.015 + 0.03 * cm.a + 0.07 * U.mood.y + 0.30 * U.mood.x);
    float caus = pow(clamp(dot(n, normalize(float3(0.45, -0.70, 0.55))), 0.0, 1.0), 5.0);
    col += mix(hue, float3(1.0), 0.75) * caus * (0.20 + 0.22 * U.mood.y + 0.55 * br + 1.1 * fx);
    col += pow(hue, float3(1.2)) * fx * 0.35 * smoothstep(0.1, 0.6, depthMid);   // Plosiv: Lichtblitz im Glas
    float3 R = reflect(rd, n);
    col += fbEnvStudio(R) * (0.05 + F * 1.6);
    float3 L = normalize(float3(-0.45, 0.70, 0.55));
    col += float3(1.0) * pow(max(dot(n, normalize(L + v)), 0.0), 380.0) * 12.0;
    float edge = pow(1.0 - ndv, 4.0);
    float edgeL = pow(1.0 - ndv, 2.2);
    col = mix(col, col * mix(float3(0.42), pow(hue, float3(1.5)) * 0.55, 0.5), edgeL * bgLight * 0.75);
    col += mix(pow(hue, float3(0.9)), float3(0.9), 0.35) * edge * mix(0.55, 0.22, bgLight);
    return col;
}

// ---- Prototyp 2: Verlauf, Gesicht, Samt-Körnung -------------------------------------------------------
static float3 fbTint(float x, float3 a, float3 b, float3 c) {
    return mix(mix(a, b, smoothstep(0.0, 0.56, x)), c, smoothstep(0.48, 1.0, x));
}
static float fbDotMask(float2 p, float2 r, float aa) { return 1.0 - smoothstep(1.0 - aa, 1.0 + aa, length(p / r)); }
static float fbHash3(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.yzx + 33.33);
    return fract((p.x + p.y) * p.z);
}

/// Süßes 3D-Oberflächen-Gesicht der Samt-Blume (Prototyp 2), Ausdrücke als stetige Gewichte.
static float3 fbFace(float3 base, float2 q, float texel, constant FreeBubbleUniforms &U) {
    float heat = U.mood.x, voice = U.face.x, blink = U.face.y, whisper = U.face.z;
    float side = q.x < 0.0 ? -1.0 : 1.0;
    float2 a = float2(abs(q.x), q.y);
    float2 bq = (a - float2(0.55, -0.075)) / float2(0.26, 0.22);
    float blush = exp(-dot(bq, bq) * 1.45);
    base = mix(base, float3(0.98, 0.255, 0.20), blush * (0.72 + 0.24 * heat));
    float2 eye = q - float2(side * 0.365, 0.195) - U.gaze.xy;
    float vo = clamp(U.vowel.x, 0.0, 1.0), vb = clamp(U.vowel.y, 0.0, 1.0), vd = clamp(U.vowel.w, 0.0, 1.0), vs = clamp(U.timbre.x, 0.0, 1.0);
    float pitchUp = clamp(U.vowel.z, -1.0, 1.0);
    float2 er = float2(0.081, 0.109 * mix(1.0, 0.50, whisper) * (1.0 - 0.91 * blink) * (1.0 + 0.22 * max(pitchUp, 0.0) - 0.12 * max(-pitchUp, 0.0)));   // Flüstern: halb geschlossen; Stimme hoch: Augen weiter
    float aa = clamp(texel / er.x, 0.035, 0.42);
    float disk = fbDotMask(eye, er, aa);
    float3 iris = mix(float3(0.085, 0.056, 0.105), float3(0.24, 0.15, 0.25), fbSat(-eye.y / er.y));
    base = mix(base, iris, disk);
    base = mix(base, float3(1.0, 0.99, 0.92), disk * fbDotMask(eye - float2(-0.022, 0.032) * (1.0 - blink),
                                                               float2(0.021, 0.025) * (1.0 - 0.80 * blink), aa * 1.7));
    float2 m = q - float2(0.0, -0.17);
    float mw = mix(0.114, 0.058, whisper) + 0.017 * heat;                  // Flüstern: kleiner, runder O-Mund
    float mh = 0.014 + voice * 0.115 * (1.0 - 0.6 * whisper) + whisper * 0.042 + heat * 0.042;
    // 0.4.2 Mundform je Laut: O/U rund und schmal, A breit und hoch offen, I/E breit gespannt (flach), S schmal gespannt
    mw *= 1.0 + 0.30 * vo + 0.50 * vb - 0.42 * vd - 0.30 * vs;
    mh = mh * (1.0 - 0.55 * vb - 0.55 * vs) + 0.070 * vo + 0.040 * vd;
    mh = max(mh, mix(0.010, 0.62 * mw, vd));                              // O: annähernd kreisrund
    m.y -= (0.03 + 0.035 * vb) * pow(min(abs(m.x) / mw, 1.0), 2.0);
    float mouth = fbDotMask(m, float2(mw, mh), clamp(texel / mh, 0.035, 0.5));
    base = mix(base, mix(float3(0.235, 0.085, 0.12), float3(0.86, 0.34, 0.36), smoothstep(0.2, 0.82, -m.y / mh) * smoothstep(0.035, 0.085, mh)), mouth);
    float2 brow = a - float2(0.365, 0.41);
    float line = abs(brow.y - 0.32 * brow.x);
    base = mix(base, float3(0.45, 0.23, 0.17), heat * (1.0 - smoothstep(0.013, 0.029 + texel, line)) * (1.0 - smoothstep(0.065, 0.10, abs(brow.x))));
    return base;
}

static float3 fbShadeReference(int variant, float3 p, float3 n, float3 rd, float px, constant FreeBubbleUniforms &U) {
    FbSurface s = fbSurface(p, U);
    float nz = fbSat(dot(n, -rd)), rim = 1.0 - nz;
    float4 ball = U.balls[s.id], rad = U.radii[s.id];
    float3 q = (p - ball.xyz) / rad.xyz;
    float idx = rad.w;
    float heat = U.mood.x;
    float3 P0 = fbToDisplay(U.palette[0].rgb), P1 = fbToDisplay(U.palette[1].rgb), P2 = fbToDisplay(U.palette[2].rgb);
    float3 P3 = fbToDisplay(U.palette[3].rgb), P4 = fbToDisplay(U.palette[4].rgb);
    float3 light = normalize(float3(-0.43, 0.76, 0.58));
    float diffuse = dot(n, light);
    float contact = exp(-s.gap * (variant == 3 ? 7.0 : 10.0));
    float spec = pow(max(0.0, dot(n, normalize(light - rd))), 12.0);
    float3 col;
    if (variant == 2) {   // Samt-Stern
        float tone = fbSat(0.41 + 0.35 * p.x + 0.25 * p.y + 0.27 * nz + 0.095 * sin(p.x * 3.0 - p.y * 4.0));
        col = fbTint(tone, P0, P1, P2);
        col *= 0.88 + 0.135 * diffuse + 0.035 * nz;
        float softbox = pow(max(0.0, dot(n, normalize(float3(0.48, 0.38, 0.80)))), 24.0);
        col = mix(col, P3, 0.57 * softbox + 0.16 * spec);
        float frontLip = 0.0;
        int fi = int(U.mode.w);
        if (fi >= 0 && fi < int(U.mode.y)) {
            float3 fq = (p - U.balls[fi].xyz) / U.radii[fi].xyz;
            frontLip = exp(-abs(length(fq.xy) - 0.975) * 26.0) * smoothstep(-0.04, 0.22, fq.z);
        }
        col = mix(col, P4, fbSat(0.60 * pow(rim, 2.0) + 0.54 * frontLip + 0.06 * heat));
        col += P4 * heat * 0.16 * pow(rim, 1.5);   // Schreien: wärmeres Glühen am Rand
    } else if (variant == 3) {   // Beeren-Cluster
        float tone = fbSat(0.51 + 0.075 * sin(idx * 2.1) + 0.105 * p.x - 0.27 * p.y);
        col = fbTint(tone, P0, P1, P2);
        col *= 0.82 + 0.24 * diffuse + 0.105 * n.y;
        col = mix(col, P3, 0.22 * spec + 0.055 * rim);
        float cushion = fbSat(1.0 - fbMap(p + light * 0.23, U) / 0.23);
        col *= mix(float3(1.0), P4, fbSat(0.42 * contact + 0.39 * cushion));
        col += P3 * heat * 0.10 * pow(rim, 1.5);
    } else {   // Samt-Blume
        int faceId = int(U.mode.z);
        bool isFace = faceId >= 0 && s.id == faceId;
        float tone = fbSat(0.39 + 0.13 * sin(idx * 1.5) + 0.19 * p.x - 0.12 * p.y - 0.18 * n.y);
        col = fbTint(tone, P0, P1, P2);
        if (isFace) col = P3;
        col *= 0.87 + 0.16 * diffuse + 0.035 * nz;
        float plushAO = fbSat(1.0 - fbMap(p + light * 0.23, U) / 0.23);
        float3 mc = mix(P1, P2, 0.5);
        float3 contactTint = mix(float3(fbLuma(mc)), mc, 0.8) * 0.82;
        col *= mix(float3(1.0), contactTint, 0.43 * contact + 0.18 * plushAO);
        float fuzz = pow(rim, 1.9);
        col = mix(col, P4, 0.30 * fuzz);
        float grit = fbHash3(floor((p - ball.xyz) * 160.0));
        col += (grit - 0.5) * (0.060 + 0.065 * rim) * (isFace ? 0.28 : 1.0);
        col += P4 * heat * 0.08 * fuzz;
        if (isFace) col = fbFace(col, q.xy, px / max(rad.x, 1e-3), U);
    }
    // 0.4.2 Klangfarbe: dunkel -> sattere, tiefere Samtfarbe; hell/Zischen -> betonter Samt-Rand; Plosiv -> heller Akzent am Rand
    float dk = clamp(U.vowel.w, 0.0, 1.0), br = clamp(U.vowel.y, 0.0, 1.0), hs = clamp(U.timbre.x, 0.0, 1.0), fx = clamp(U.timbre.z, 0.0, 1.0);
    bool faceHit = variant == 4 && int(U.mode.z) >= 0 && s.id == int(U.mode.z);
    if (!faceHit) {
        float l0 = fbLuma(col);
        col = mix(float3(l0), col, 1.0 + 0.45 * dk) * (1.0 - 0.14 * dk);
        col = mix(col, P4, fbSat((0.35 * br + 0.25 * hs) * pow(rim, 1.4)));
        col += mix(P3, float3(1.0), 0.4) * fx * 0.30 * (0.25 + pow(rim, 1.2));
    }
    return clamp(col, 0.0, 1.0);
}

// ---- Szene: Raymarching des Metaball-Feldes ------------------------------------------------------------
fragment float4 free_scene_fs(FreeQuadOut in [[stage_in]],
                              constant FreeBubbleUniforms &U [[buffer(0)]],
                              texture2d<float> bgTex [[texture(0)]]) {
    float2 fc = in.position.xy;
    float ppu = max(U.view.z, 1e-3);
    float2 q = float2(fc.x - U.view.x, U.view.y - fc.y) / ppu;
    float3 ro = float3(0.0, 0.0, FB_CAM_Z);
    float3 rd = normalize(float3(q, -FB_CAM_Z));
    float R = U.shape.w;
    if (R <= 0.0 || U.mode.y < 0.5) return float4(0.0);
    float bq = dot(ro, rd);
    float disc = bq * bq - (dot(ro, ro) - R * R);
    if (disc <= 0.0) return float4(0.0);       // Grenzkugel: alles außerhalb sofort RGBA = 0
    float sq = sqrt(disc);
    float t = max(-bq - sq, 0.0);
    float tEnd = -bq + sq;
    float pxW = 1.0 / ppu;
    float dMin = 1e5, tMin = t;
    bool hit = false;
    // 0.4.2: Schrittfaktor aus der Steilheit von Kräuseln/Stoßwelle (≥ 0,55, ruhig 0,82); mehr Schritte beim Zischen
    float stepK = U.ripple.w > 0.0 ? clamp(U.ripple.w, 0.55, 0.82) : 0.82;
    int steps = stepK < 0.819 ? 96 + int(72.0 * (0.82 - stepK) / 0.27) : 96;
    for (int i = 0; i < 168; i++) {
        if (i >= steps) break;
        float d = fbMap(ro + rd * t, U);
        float pw = pxW * t / FB_CAM_Z;           // Weltgröße eines Pixels in dieser Tiefe
        if (d < pw * 0.3) { hit = true; break; }
        float ratio = d / pw;
        if (ratio < dMin) { dMin = ratio; tMin = t; }
        t += d * stepK;
        if (t > tEnd) break;
    }
    float cov = hit ? 1.0 : 1.0 - smoothstep(0.3, 1.5, dMin);   // weicher Silhouetten-Auslauf (Kantenglättung)
    if (cov <= 0.0) return float4(0.0);
    float3 p = ro + rd * (hit ? t : tMin);
    float3 n = fbSurface(p, U).n;
    int variant = int(U.mode.x + 0.5);
    float3 c;
    if (variant == 0)      c = fbShadeNeonGel(p, n, rd, fbColorAt(p, U), U);
    else if (variant == 1) c = fbShadeGlass(p, n, rd, fc, U, bgTex);
    else                   c = fbShadeReference(variant, p, n, rd, pxW * (FB_CAM_Z - p.z) / FB_CAM_Z, U);
    c = max(c, 0.0);
    float wsp = clamp(U.gaze.w, 0.0, 1.0);                       // Flüstern: kühler, gedämpfter Schimmer
    if (wsp > 0.001) {
        float l = fbLuma(c);
        c = mix(c, mix(float3(l), c, 0.70) * float3(0.88, 0.96, 1.08), 0.55 * wsp);
    }
    if (any(isnan(c)) || any(isinf(c))) c = float3(0.0);
    return float4(c * cov, cov);   // vormultipliziert (HDR bzw. Anzeigewerte)
}

// ---- Bloom-Kette (nur Neon-Gel und Lichtbrechung) ------------------------------------------------------
fragment float4 free_bloom_down_fs(FreeQuadOut in [[stage_in]],
                                   constant FreeBloomUniforms &B [[buffer(0)]],
                                   texture2d<float> src [[texture(0)]]) {
    float2 uv = in.position.xy / max(B.sizes.zw, float2(1.0));
    float2 t = B.sizes.xy;
    #define FB_TAP(o) src.sample(fbSampler, uv + t * (o), level(0.0)).rgb
    float3 a = FB_TAP(float2(-2.0, 2.0)), b = FB_TAP(float2(0.0, 2.0)), c = FB_TAP(float2(2.0, 2.0));
    float3 d = FB_TAP(float2(-2.0, 0.0)), e = FB_TAP(float2(0.0)), f = FB_TAP(float2(2.0, 0.0));
    float3 g = FB_TAP(float2(-2.0, -2.0)), h = FB_TAP(float2(0.0, -2.0)), i = FB_TAP(float2(2.0, -2.0));
    float3 j = FB_TAP(float2(-1.0, 1.0)), k = FB_TAP(float2(1.0, 1.0)), l = FB_TAP(float2(-1.0, -1.0)), m = FB_TAP(float2(1.0, -1.0));
    #undef FB_TAP
    float3 r = e * 0.125 + (a + c + g + i) * 0.03125 + (b + d + f + h) * 0.0625 + (j + k + l + m) * 0.125;
    if (B.params.y > 0.5) {
        float br = max(r.r, max(r.g, r.b));
        float knee = B.params.x * 0.5;
        float s = clamp(br - B.params.x + knee, 0.0, 2.0 * knee);
        s = s * s / (4.0 * knee + 1e-4);
        r *= max(s, br - B.params.x) / max(br, 1e-4);
    }
    return float4(max(r, 0.0), 1.0);
}

fragment float4 free_bloom_up_fs(FreeQuadOut in [[stage_in]],
                                 constant FreeBloomUniforms &B [[buffer(0)]],
                                 texture2d<float> low [[texture(0)]],
                                 texture2d<float> cur [[texture(1)]]) {
    float2 uv = in.position.xy / max(B.sizes.zw, float2(1.0));
    float2 t = B.sizes.xy;
    float3 s = low.sample(fbSampler, uv, level(0.0)).rgb * 4.0;
    s += (low.sample(fbSampler, uv + float2(t.x, 0.0), level(0.0)).rgb + low.sample(fbSampler, uv - float2(t.x, 0.0), level(0.0)).rgb +
          low.sample(fbSampler, uv + float2(0.0, t.y), level(0.0)).rgb + low.sample(fbSampler, uv - float2(0.0, t.y), level(0.0)).rgb) * 2.0;
    s += low.sample(fbSampler, uv + t, level(0.0)).rgb + low.sample(fbSampler, uv - t, level(0.0)).rgb +
         low.sample(fbSampler, uv + float2(t.x, -t.y), level(0.0)).rgb + low.sample(fbSampler, uv + float2(-t.x, t.y), level(0.0)).rgb;
    return float4(cur.sample(fbSampler, uv, level(0.0)).rgb + s / 16.0, 1.0);
}

// ---- Abschluss: ACES + Gamma (HDR-Stile) bzw. Anzeigewerte, streng vormultipliziert, 0 Außenpixel -------
static float3 fbAces(float3 x) { return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0); }

fragment float4 free_final_fs(FreeQuadOut in [[stage_in]],
                              constant FreeFinalUniforms &F [[buffer(0)]],
                              texture2d<float> scene [[texture(0)]],
                              texture2d<float> bloom [[texture(1)]]) {
    float2 uv = in.position.xy / max(F.size.xy, float2(1.0));
    float4 s = scene.sample(fbSampler, uv, level(0.0));
    float a = clamp(s.a, 0.0, 1.0);
    if (!(a > 0.002)) return float4(0.0);      // außerhalb der Silhouette nichts (auch NaN)
    float3 c = max(s.rgb / a, 0.0);
    float3 col;
    if (F.params.z > 0.5) {
        float3 bl = max(bloom.sample(fbSampler, uv, level(0.0)).rgb, 0.0);
        col = pow(fbAces((c + bl * F.params.x) * F.params.y), float3(1.0 / 2.2));
    } else {
        col = c;
    }
    col = clamp(col, 0.0, 1.0);
    if (any(isnan(col)) || any(isinf(col))) return float4(0.0);
    return float4(col * a, a);
}
#endif

// ---------------------------------------------------------------------------------------------
// Flache 2D-Stile: Nachlicht und Nachhall. Eigene Kompilationseinheit (nur mit
// SUPERBUBBLE_EMPTY_PASS + SUPERBUBBLE_FLAT_PASS); alle Namen tragen das Präfix fl/Flat/flat_.
// Ein einziger Pass direkt ins Ziel: Anzeigewerte (sRGB), vormultipliziert, außerhalb des Motivs streng RGBA 0.
//
// Freistellen: Jeder Entwurf hat eine Farbe C vor einem festen Grund B. Ausgegeben wird rgb = C − (1 − a)·B; über B
// gelegt ergibt das für jede Deckkraft a wieder genau C. Am Saum gilt das für die Farbe nötige
// Mindestmaß (reiner Farbschein ohne Hof), im Körper steigt a auf 1, damit das Motiv auch auf Weiß satt bleibt.
// ---------------------------------------------------------------------------------------------
#ifdef SUPERBUBBLE_FLAT_PASS
struct FlatUniforms {
    float4 view;      // xy Motivmitte (Zielpixel, Ursprung oben links), z Pixel je Punkt bei Größe Mittel, w Deckkraft des Warnkreuzes
    float4 state;     // x Deckkraft (Auf-/Abtauchen), y Maßstab, z gehaltener Pegel, w schneller Pegel
    float4 extra;     // xy Nachziehen beim Verschieben (Punkte, y nach unten), z Mikrofon-Warnung, w Lichtblitz
    float4 echo;      // Nachhall: Kern (xy, r, glow). Nachlicht: xy Mitte, z Verschwinden, w Halbbreite
    float4 past[4];   // Nachlicht: Hülle und Farbfronten; Nachhall: 4 Farbringe (xy, r, glow)
};

struct FlatQuadOut {
    float4 position [[position]];
};

vertex FlatQuadOut flat_quad_vs(uint vid [[vertex_id]]) {
    FlatQuadOut o;
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    o.position = float4(p * 2. - 1., 0., 1.);
    return o;
}

/// Punkt im Motiv (Punkte bei Größe Mittel, y nach unten); beim Verschieben hängen die äußeren Teile stärker nach.
static float2 flPoint(constant FlatUniforms &U, float2 pos) {
    float2 q = (pos - U.view.xy) / U.view.z;
    q -= U.extra.xy * (.35 + .65 * smoothstep(0., 150., length(q)));
    return q / max(U.state.y, .01);
}

/// Weiches rundes Fenster: ab 230 pt (Panelrand bei 235) ist alles exakt 0.
static float flWindow(constant FlatUniforms &U, float2 pos) {
    return 1. - smoothstep(204., 230., length(pos - U.view.xy) / U.view.z);
}

static float flMax(float3 c) { return max(c.r, max(c.g, c.b)); }

static float4 flCompose(float3 C, float3 B, float a, float fade) {
    float3 rgb = clamp(C - (1. - a) * B, 0., a);
    return float4(rgb, a) * fade;
}

static float flGrain(float2 p) {
    float3 n = fract(p.xyx * float3(.1031, .1030, .0973));
    n += dot(n, n.yzx + 33.33);
    return fract((n.x + n.y) * n.z) - .5;
}

// ---- Nachlicht -------------------------------------------------------------------------------------------------

// Der Kern folgt beim Ein- und Ausblenden dem Kreuz. Seine längste Diagonale bis zum
// Strichende beträgt rund 60 pt. Nach außen geht die Deckung weich in die Aura über.
static float flWarningCore(constant FlatUniforms &U, float2 pos) {
    float radius = length(pos - U.view.xy) / U.view.z;
    return U.view.w * (1. - smoothstep(64., 82., radius));
}

static float flSoft(float d, float blur) { return 1. / (1. + exp(clamp(d / blur, -24., 24.))); }
/// Eine durchgehende Hülle wie in der Vorlage. Ihr unterer Rand ist elliptisch,
/// nach oben verliert sich das Licht ohne Abschlusskante. Zwei gegenläufige
/// Farbbögen treffen sich darin, ihre Lage ist unabhängig vom Rand.
fragment float4 flat_nachlicht_fs(FlatQuadOut in [[stage_in]], constant FlatUniforms &U [[buffer(0)]]) {
    float win = flWindow(U, in.position.xy);
    if (win <= 0.) return float4(0.);
    float2 p = flPoint(U, in.position.xy) - U.echo.xy;
    float4 shell = U.past[0], wave = U.past[1];
    float u = (p.x + shell.z * p.y) / U.echo.w;
    float v = max(0., p.y) / shell.x;
    float t = max(0., -p.y / shell.y);
    float edge = (length(float2(u, v)) - 1.) * U.echo.w;
    float mask = flSoft(edge, 5. + 6. * t) * exp(-t * t * (1. + .55 * u * u + .40 * t * t));

    // An der hellsten Stelle überlappen sich die Lichtfronten immer.
    // Der seitliche Versatz zieht die Linse quer durch die Aura.
    float x = u - wave.z;
    float y = p.y - wave.x - wave.y * u;
    float bow = wave.w * (1. - exp(-1.65 * x * x));
    float dw = (bow - wave.w - y) / 64.;
    float dc = (bow - wave.w + y) / 64.;
    float gone = U.echo.z;
    float red = flSoft(dw, .117);
    float cool = flSoft(dc, .105);
    float lens = red * cool;
    float green = flSoft(dw - .34, .15) * flSoft(dc - .34, .18);
    float body = flSoft(dc - .06, .135);
    float blue = body * mix(1., smoothstep(-.70, .40, -y / 64.), red);
    float deep = smoothstep(.08, .95, t);
    float3 glow = float3(.84 * red - .10 * lens * (1. - blue) + .16 * lens * blue + .05 * body * (1. - red),
                         .64 * green + .33 * lens + .24 * body * (1. - .75 * deep) * (1. - red),
                         (1. - .16 * deep) * blue + .12 * lens + .02 * red);
    glow /= max(max(red, body), .003);
    glow *= 1. + .35 * U.extra.w;
    glow = 1. - log(1. + exp(14. * (1. - glow))) / 14.;
    // Über Weiß die Linsenenden in Grün auslaufen lassen, damit am Rand kein heller Spalt entsteht.
    float rim = smoothstep(.34, .88, abs(u));
    float seam = rim * smoothstep(.02, .72, min(glow.r, glow.b));
    glow += float3(.04 * rim * red, .20 * seam, -seam);
    // Den jeweils schwächeren Kanal an beiden Rändern weich zurücknehmen.
    glow.rb -= min(glow.r, glow.b) * rim * float2(1. - red, red);
    glow = mix(glow, float3(.08, .36 + .42 * lens, 1.), gone);
    glow *= max(1., .90 / max(.01, flMax(glow)));
    float noise = flGrain(in.position.xy) + .56 * flGrain(floor(in.position.xy * .41));
    glow = clamp(glow + .022 * noise, 0., 1.);
    if (U.view.w > .001) mask = max(mask, flWarningCore(U, in.position.xy));
    return flCompose(glow * mask, float3(0.), mask, win * U.state.x);
}

// ---- Nachhall --------------------------------------------------------------------------------------------------

constant float FL_ECHO_SCALE = 440.;    // Punkte je Entwurfseinheit

static float flGauss(float x) { return exp(-x * x); }

/// Nachhall: weich von innen leuchtender warmer Kern mit hellem Saum + 4 gekoppelte, gefederte Farbringe (in `U.echo`
/// und `U.past[0..3]` als xy=Mitte, z=Radius, w=Anregung gepackt) plus zarter 5. Außenhauch. Jeder Ring trägt neben
/// seinem leuchtenden Rand eine durchleuchtete Linsen-Füllung, damit zwischen Kern und erstem Ring kein Loch oder dunkler
/// Fleck entsteht; Überlagerungen addieren sich stets zu hellerem, farbigerem Licht.
fragment float4 flat_nachhall_fs(FlatQuadOut in [[stage_in]], constant FlatUniforms &U [[buffer(0)]]) {
    float win = flWindow(U, in.position.xy);
    if (win <= 0.) return float4(0.);
    float2 p = flPoint(U, in.position.xy) * float2(1., -1.) / FL_ECHO_SCALE;
    float2 drag = float2(U.extra.x, -U.extra.y) / FL_ECHO_SCALE;

    float4 bodies[5] = { U.echo, U.past[0], U.past[1], U.past[2], U.past[3] };
    float2 c0 = bodies[0].xy;
    float r0 = max(bodies[0].z, .01);
    float g0 = bodies[0].w;
    float d0 = length(p - c0);

    // Warmer Kern wie im Entwurf: leuchtet weich von innen nach außen mit hellem Pfirsich-Saum und warmer Korallen-Aura
    float coreRim = flGauss((d0 - r0 * .96) / (.017 + .005 * g0));
    float coreAura = flGauss((d0 - r0) / .075);
    float3 light = float3(2.15, .44, .045) * flGauss(d0 / (r0 * 1.02))
                 + float3(1.05, .46, .075) * flGauss(d0 / (r0 * .62)) * (.85 + .45 * g0)
                 + float3(1.25, .46, .30) * coreRim * (.76 + .38 * g0)
                 + float3(.78, .12, .055) * coreAura * (.78 + .26 * g0);

    // 4 satte Farbringe: Koralle-Pink -> elektrisches Magenta -> tiefes Violett -> Kobaltblau
    const float3 hues[4] = {
        float3(1.04, .11, .40),
        float3(.92, .045, .82),
        float3(.42, .055, 1.06),
        float3(.045, .28, 1.08)
    };
    const float fillW[4] = { .36, .21, .14, .10 };

    float sumRim = coreRim * .58;
    float sumRimSq = sumRim * sumRim;
    float3 sumHueRim = float3(1.0, .54, .34) * sumRim;

    for (int i = 1; i < 5; i++) {
        float n = float(i);
        float2 ci = bodies[i].xy - drag * (.08 * n);
        float ri = max(bodies[i].z, .01);
        float gi = bodies[i].w;
        float s = length(p - ci) - ri;
        float w = .0095 + .0024 * n + .0010 * n * n;
        w *= .72 + 1.40 * (1. - smoothstep(-.044, .026, s));
        float rim = flGauss(s / w);
        float halo = flGauss(s / (w * 2.5));
        // Durchleuchtete Linsen-Füllung im Inneren des Rings (am Rand kräftiger, nach innen weich):
        // verhindert dunkle/transparente Halbmonde zwischen Kern und Ring 1 und macht Überschneidungen reicher.
        float insideDisc = 1. - smoothstep(-.018, .018, s);
        float innerGrad = exp(max(s, -.24) * 4.8);
        float bodyFill = insideDisc * fillW[i - 1] * (.32 + .68 * innerGrad);
        float e = (.92 - .10 * n) * (.68 + .70 * gi);
        float3 hue = hues[i - 1];
        light += hue * e * (1.12 * rim + .15 * halo + bodyFill);

        float band = rim * (.48 + .46 * gi);
        sumRim += band;
        sumRimSq += band * band;
        sumHueRim += hue * band;
    }

    // Zarter 5. Außenhauch (Cyan-Kobalt) jenseits des blauen Rings, nur bei bewegter Stimme
    float2 c3 = bodies[3].xy - drag * .24, c4 = bodies[4].xy - drag * .32;
    float2 c5 = c4 + (c4 - c3) * .68;
    float r5 = bodies[4].z + max(.010, (bodies[4].z - bodies[3].z) * .68);
    float s5 = length(p - c5) - r5;
    float e5 = .22 * smoothstep(.12, .68, bodies[4].w);
    light += float3(.03, .38, 1.04) * e5 * (flGauss(s5 / .026) * .72 + flGauss(s5 / .072) * .28);

    // Optische Überschneidungs-Kaustik: wo Ringe sich kreuzen oder stapeln, leuchtet es heller und farbiger auf
    float cross = max(0., sumRim * sumRim - sumRimSq);
    float3 crossHue = sumHueRim / max(sumRim, 1e-3);
    light += mix(crossHue, float3(1.0, .78, .64), .30) * cross * (.28 + .24 * U.state.w);

    light *= 1. + .48 * U.extra.w;

    // Weiches filmisches Tonemapping: Kern glüht warm-golden von innen mit hellem Saum, Ringe bleiben satt ohne Weißausbruch
    float peakL = flMax(light);
    float mapped = 1. - exp(-peakL * 1.35);
    float3 pure = peakL > 1e-4 ? light * (mapped / peakL) : float3(0.);
    float3 expCol = 1. - exp(-light * 1.35);
    float3 color = mix(expCol, pure, .22);

    // Wo sich links alle Ränder stapeln, bleibt die Farbe satt statt ins Weiße zu kippen (über Weiß sonst eine blasse Sichel)
    float lit = flMax(color), pale = min(color.r, min(color.g, color.b));
    float keep = pale - .55 * max(0., pale - .56) * smoothstep(r0 * .85, r0 * 1.2, d0);
    color = lit - (lit - color) * ((lit - keep) / max(lit - pale, 1e-3));
    color = max(color, 0.);

    float m = flMax(color);
    float g = flGrain(in.position.xy) + flGrain(floor(in.position.xy / 3.));
    color = clamp(color + g * (.011 + .012 * color.r) * smoothstep(.02, .35, m), 0., 1.);

    // Freistellung ohne Rußrand über Weiß und mit vollem Leuchten über Schwarz:
    // Im Saum gilt a = max(rgb) (null Abdunklung über Weiß), im Kern trägt deckende Farbe (und die Mikrofon-Warnung).
    float coreFill = 1. - smoothstep(r0 * .72, r0 * 1.05, d0);
    float peak = flMax(color);
    float a = max(peak, coreFill * max(smoothstep(.10, .38, peak), U.extra.z));
    if (U.view.w > .001) {
        float support = flWarningCore(U, in.position.xy);
        a = max(a, support);
        // Die übereinanderliegenden Ringe auch in Silbergrau vom hellen Kern absetzen.
        color *= 1. - .40 * support * smoothstep(.50 * r0, .90 * r0, d0) * (1. - .70 * coreRim);
    }
    return flCompose(color, float3(0.), a, win * U.state.x);
}
#endif

// ---------------------------------------------------------------------------------------------
// Mikrofon-Warnung: Figur ausgrauen und großes rotes Kreuz auf dem Gesicht (Klassisch, Samt-Blume) bzw. mittig auf der Figur
// (übrige freie Stile).
// Eigene, winzige Kompilationseinheit: der Renderer übersetzt NUR den Text zwischen den beiden Markierungszeilen unten
// (Anfang/Ende, mit SUPERBUBBLE_WARN_PASS), erst bei der ersten Warnung. Kein anderer Pass und keine andere
// Bibliothek sieht diese Einstiege; ohne Warnung wird nichts davon übersetzt oder gezeichnet (bitgleiche Bilder).
// Zeichnet als zwei zusätzliche Draws im Abschluss-Encoder in Anzeigewerten: Ausgrauen (ersetzt das Zielpixel), dann Kreuz
// (vormultipliziert, Quelle über Ziel).
// ---------------------------------------------------------------------------------------------
// SUPERBUBBLE_WARN_BEGIN
#ifdef SUPERBUBBLE_WARN_PASS
struct WarnCrossUniforms {
    float4 geo;     // xy Kreuzmitte (Zielpixel, Ursprung oben links), z halbe Kreuzbreite (Pixel), w Drehung (rad)
    float4 look;    // x Deckkraft 0..1, y halbe Strichstärke (Anteil von geo.z), z Pixel je Punkt, w frei
};

struct WarnQuadOut {
    float4 position [[position]];
};

vertex WarnQuadOut warn_quad_vs(uint vid [[vertex_id]]) {
    WarnQuadOut o;
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    o.position = float4(p * 2. - 1., 0., 1.);
    return o;
}

static float warnSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / dot(ba, ba), 0., 1.);
    return length(pa - ba * h);
}

/// Abstand (Pixel) zur Mittellinie des X (zwei Diagonalen mit runden Enden).
static float warnCrossLine(float2 p, float h) {
    return min(warnSegment(p, float2(-h, -h), float2(h, h)), warnSegment(p, float2(-h, h), float2(h, -h)));
}

fragment float4 warn_cross_fs(WarnQuadOut in [[stage_in]], constant WarnCrossUniforms &W [[buffer(0)]]) {
    float alpha = clamp(W.look.x, 0., 1.);
    float h = max(W.geo.z, 1.);
    float px = max(W.look.z, 1.);
    float th = h * clamp(W.look.y, 0.05, 0.6);
    float2 d0 = in.position.xy - W.geo.xy;
    float c = cos(W.geo.w), s = sin(W.geo.w);
    float2 p = float2(d0.x * c + d0.y * s, -d0.x * s + d0.y * c);
    if (alpha <= 0.001 || any(abs(p) > float2(h + th + 2. * px))) return float4(0.);
    // komplett flaches X: eine einzige plane Signalrot-Fläche, runde Enden, 1-px-Antialiasing, sonst nichts
    float a = clamp(0.5 - (warnCrossLine(p, h) - th), 0., 1.) * alpha;   // Abstand in Gerätepixeln: exakt 1 px Kante
    return float4(float3(0.96, 0.14, 0.14) * a, a);
}

// Ausgrauen der Figur während der Warnung („stumm / aus“): liest das fertige Abschluss-Pixel direkt aus dem Ziel
// (Framebuffer-Fetch, Apple-GPU) und ersetzt es, ohne Mischen. Läuft im Abschluss-Encoder VOR dem Kreuz, nur bei Warnung;
// die Pipelines von Klassisch und freien Stilen bleiben unangetastet. Rechnet in Anzeigewerten, streng vormultipliziert:
// Deckung (Alpha) und damit Silhouette, Glas-Transparenz und Kantenglättung bleiben exakt erhalten.
struct WarnGrayUniforms {
    float4 look;    // x Anteil 0..1 (an die Warn-Deckkraft gekoppelt), yzw frei
};

fragment float4 warn_gray_fs(WarnQuadOut in [[stage_in]], float4 dst [[color(0)]], constant WarnGrayUniforms &G [[buffer(0)]]) {
    float a = dst.a;
    float k = clamp(G.look.x, 0., 1.);
    if (!(a > 0.002) || k <= 0.) return dst;                // außerhalb der Silhouette unverändert (0)
    float3 c = clamp(dst.rgb / a, 0., 1.);
    // Perzeptive Luminanz trägt die volle Schattierung (Form, Glanz, Lichtbrechung). Die flache Potenzkurve hebt dunkle
    // Töne (Kobalt, Himbeere, Signalrot) stärker an als helle (Sonnengelb) und behält dabei gut die Hälfte des Kontrasts:
    // tiefe Schatten ≈ 0,35, Körper ≈ 0,55 bis 0,8, Glanzlicht höchstens 0,9: nie schwarz, nie kreideweiß.
    float L = dot(c, float3(0.2126, 0.7152, 0.0722));
    float g = 0.28 + 0.62 * pow(L, 0.75);
    // kühles Silber: winziger Blauhauch, kein Rest der Bubble-Farbe (das Rot des Kreuzes bleibt die einzige Farbe)
    float3 gray = clamp(g * float3(0.975, 0.99, 1.02), 0., 1.);
    return float4(mix(c, gray, k) * a, a);
}
#endif
// SUPERBUBBLE_WARN_END
