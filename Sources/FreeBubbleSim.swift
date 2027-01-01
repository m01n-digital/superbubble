import Foundation
import simd

// Freie 3D-Stile: Physik und Audio-Reaktion der frei schwebenden Metaball-Figur (0.4.1: Wachstum durch Bewegung).
// Formen aus WebGL2-Prototyp 1 (Neon-Gel, Lichtbrechung) und Prototyp 2 (Samt-Stern, Beeren-Cluster, Samt-Blume), je bis
// 20 Kugeln. Deterministisch (eigener Zufallsgenerator mit festem Startwert), alle Eingaben NaN/Inf-sicher. Ein Schritt
// rechnet nur Double; `uniforms(...)` packt in `FreeBubbleUniforms` (Float).

// MARK: - Uniform-Struct (identisch zu `FreeBubbleUniforms` in Shaders.metal, Block SUPERBUBBLE_FREE_PASS)

typealias FreeVec4 = SIMD4<Float>
typealias FreeBallArray = (FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4,
                           FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4)
typealias FreePaletteArray = (FreeVec4, FreeVec4, FreeVec4, FreeVec4, FreeVec4)

/// 96 × float4 = 1536 Byte, 16-Byte-ausgerichtet. Reihenfolge und Bedeutung wie im Shader.
struct FreeBubbleUniforms {
    static let maxBalls = 20
    static let vec4Count = 4 * maxBalls + FreeBubblePalette.slotCount + 11
    static let byteSize = vec4Count * 16

    var balls: FreeBallArray       // xyz Kugelmitte (Welt, Figurmitte = 0), w größte Halbachse (0 = aus)
    var radii: FreeBallArray       // xyz Halbachsen (Ellipsoid), w stabiler Material-Index
    var colors: FreeBallArray      // xyz OKLab, w Leuchtkraft (Neon-Gel, Lichtbrechung)
    var palette: FreePaletteArray  // 5 Farb-Slots, lineares sRGB (Rolle je Stil, siehe FreeBubblePalette)
    var view = FreeVec4()          // xy Figurmitte in Zielpixeln (Ursprung oben links), z Pixel je Welteinheit, w Zeit (s)
    var shape = FreeVec4()         // x smin-k, y Farbschärfe, z Kräusel-Amplitude, w Grenzradius (Welt)
    var mood = FreeVec4()          // x Hitze 0..1, y Pegel 0..1, z Höhen 0..1, w Präsenz 0..1
    var mode = FreeVec4()          // x Variante 0..4, y Kugelanzahl, z Gesichts-Kugel (-1 = keine), w Vorderlippe (Stern, -1)
    var face = FreeVec4()          // x Mund-Öffnung, y Lidschlag 0..1, z Flüstern 0..1, w Nachdenken 0..1
    var gaze = FreeVec4()          // xy Blick, z Stille 0..1, w Flüster-Schimmer 0..1
    var backdrop = FreeVec4()      // xy UV-Ursprung, zw UV-Größe des Hintergrunds relativ zum Ziel
    var target = FreeVec4()        // xy Zielgröße in Pixeln, z Hintergrund vorhanden (1/0), w frei
    // 0.4.2: Klangfarbe
    var timbre = FreeVec4()        // x Zischen 0..1, y Schwerpunkt −1 (dunkel) … +1 (hell), z Plosiv-Blitz 0..1, w Flachheit 0..1
    var vowel = FreeVec4()         // x Offenheit (A), y Helligkeit (I/E), z Stimmhöhe −1..+1, w Dunkel (U/O) — je 0..1
    var ripple = FreeVec4()        // x Zisch-Phase (rad), y Stoßwellen-Radius (Welt), z Stoßwellen-Amplitude, w Raymarch-Schrittfaktor
    var axes: FreeBallArray        // xyz Streckachse (Einheitsvektor), w Streckfaktor ≥ 1 (1 = Ellipsoid wie bisher)

    init() {
        let z = FreeVec4()
        balls = (z, z, z, z, z, z, z, z, z, z, z, z, z, z, z, z, z, z, z, z)
        radii = balls
        colors = balls
        palette = (z, z, z, z, z)
        let a = FreeVec4(1, 0, 0, 1)
        axes = (a, a, a, a, a, a, a, a, a, a, a, a, a, a, a, a, a, a, a, a)
    }

    static func set(_ array: inout FreeBallArray, _ i: Int, _ v: FreeVec4) {
        precondition(i >= 0 && i < maxBalls)
        withUnsafeMutableBytes(of: &array) { $0.bindMemory(to: FreeVec4.self)[i] = v }
    }
    static func get(_ array: FreeBallArray, _ i: Int) -> FreeVec4 {
        withUnsafeBytes(of: array) { $0.bindMemory(to: FreeVec4.self)[i] }
    }
    /// Alle Floats endlich (Prüfungen).
    var allFinite: Bool {
        withUnsafeBytes(of: self) { $0.bindMemory(to: Float.self).allSatisfy { $0.isFinite } }
    }
}

/// Abschluss-Pass (`free_final_fs`): Bloom-Stärke, Belichtung, Ausgabe-Modus.
struct FreeFinalUniforms {
    var size = FreeVec4()     // xy Zielgröße, zw Bloom-Ebene-0-Größe
    var params = FreeVec4()   // x Bloom-Stärke, y Belichtung, z 1 = HDR (ACES + Gamma), 0 = Anzeigewerte, w frei
}

// MARK: - Stimm-Eingang der freien Stile

/// Eingang der freien Simulation (Spiegel von `FreeVoiceSignals` aus `AudioCapture`, eigener Typ, damit Simulation und
/// Audio-Aufnahme auch einzeln übersetzbar bleiben; `AppDelegate` überträgt 1:1). Alle Werte 0…1 außer `pitch` (−1…+1).
struct FreeVoiceInput: Equatable {
    var loudness = 0.0
    var bass = 0.0, mid = 0.0, high = 0.0
    var whisper = 0.0
    var syllable = 0.0, phrase = 0.0
    var rms = 0.0
    var anger = 0.0
    // 0.4.2: Klangfarbe (Bedeutung wie `FreeVoiceSignals`). `hasTimbre` = echte Klangfarbe vorhanden (Aufnahme, Vorschau,
    // Sprach-Simulation); ohne sie bleibt die Figur artikulatorisch neutral und Silben-Stöße kommen aus dem Pegel-Anstieg.
    var chest = 0.0, lowMid = 0.0, openMid = 0.0, upperMid = 0.0, presence = 0.0, sibilance = 0.0
    var centroid = 0.0, flatness = 0.0, flux = 0.0, fluxHigh = 0.0
    var pitch = 0.0, voiced = 0.0
    var vowelOpen = 0.0, vowelBright = 0.0
    var hasTimbre = false

    static let silent = FreeVoiceInput()

    /// Typisches Klangfarben-Profil eines Lauts (gemessen am echten `AudioCapture`-Pfad bei gleichem Pegel, siehe Freistiltest).
    enum Phone { case u, o, a, e, i, s, sch, plosiveLow, plosiveHigh, pause }
    mutating func applyPhone(_ p: Phone, weight w: Double = 1) {
        // chest, lowMid, openMid, upperMid, presence, sibilance, centroid, flatness, voiced, open, bright
        let v: [Double]
        switch p {
        case .u: v = [0.62, 0.50, 0.45, 0.02, 0.01, 0.00, 0.08, 0.00, 1.0, 0.00, 0.00]
        case .o: v = [0.50, 0.62, 0.50, 0.03, 0.01, 0.00, 0.18, 0.00, 1.0, 0.45, 0.05]
        case .a: v = [0.05, 0.45, 1.00, 0.08, 0.01, 0.00, 0.34, 0.00, 1.0, 1.00, 0.05]
        case .e: v = [0.25, 0.65, 0.10, 0.55, 0.05, 0.00, 0.50, 0.00, 1.0, 0.30, 0.80]
        case .i: v = [0.35, 0.62, 0.02, 0.65, 0.03, 0.00, 0.58, 0.00, 1.0, 0.00, 1.00]
        case .s: v = [0.00, 0.00, 0.00, 0.00, 0.05, 1.00, 1.00, 1.00, 0.0, 0.00, 0.00]
        case .sch: v = [0.00, 0.00, 0.00, 0.22, 1.00, 0.05, 0.95, 1.00, 0.0, 0.00, 0.00]
        case .plosiveLow: v = [0.40, 0.55, 0.35, 0.05, 0.02, 0.00, 0.25, 0.70, 0.2, 0.00, 0.00]
        case .plosiveHigh: v = [0.05, 0.10, 0.10, 0.35, 0.70, 0.45, 0.90, 0.90, 0.0, 0.00, 0.00]
        case .pause: v = [0.00, 0.00, 0.00, 0.00, 0.00, 0.00, 0.00, 0.00, 0.0, 0.00, 0.00]
        }
        let k = min(1, max(0, w.isFinite ? w : 0)), q = 1 - k
        chest = chest * q + v[0] * k; lowMid = lowMid * q + v[1] * k; openMid = openMid * q + v[2] * k
        upperMid = upperMid * q + v[3] * k; presence = presence * q + v[4] * k; sibilance = sibilance * q + v[5] * k
        centroid = centroid * q + v[6] * k; flatness = flatness * q + v[7] * k; voiced = voiced * q + v[8] * k
        vowelOpen = vowelOpen * q + v[9] * k; vowelBright = vowelBright * q + v[10] * k
        hasTimbre = true
    }

    /// Gleiche dB-Kennlinie wie `FreeVoiceSignals.loudness(rms:)` (der Freistiltest prüft die Gleichheit).
    static func loudness(rms raw: Double) -> Double {
        guard raw.isFinite, raw > 0.003 else { return 0 }
        let db = 20 * log10(raw)
        func seg(_ r0: Double, _ v0: Double, _ r1: Double, _ v1: Double) -> Double {
            let d0 = 20 * log10(r0), d1 = 20 * log10(r1)
            return v0 + (v1 - v0) * min(1, max(0, (db - d0) / (d1 - d0)))
        }
        if raw < 0.005 { return seg(0.003, 0.00, 0.005, 0.08) }
        if raw < 0.018 { return seg(0.005, 0.08, 0.018, 0.25) }
        if raw < 0.025 { return seg(0.018, 0.25, 0.025, 0.35) }
        if raw < 0.070 { return seg(0.025, 0.35, 0.070, 0.62) }
        if raw < 0.080 { return seg(0.070, 0.62, 0.080, 0.66) }
        if raw < 0.160 { return seg(0.080, 0.66, 0.160, 0.86) }
        if raw < 0.180 { return seg(0.160, 0.86, 0.180, 0.88) }
        return seg(0.180, 0.88, 0.300, 1.00)
    }

    /// Synthetische, deterministische Stimme für Vorschau und Demos (stumm, keine Aufnahme). `t` = Sekunden seit Start.
    enum Demo { case talk, whisper, shout, silent }

    static func demo(_ kind: Demo, t rawT: Double) -> FreeVoiceInput {
        let t = rawT.isFinite ? max(0, rawT) : 0
        guard kind != .silent else { return .silent }
        // Silben ~4,4 Hz mit leicht schwankendem Takt, kurze Wortfugen (~110 ms) alle ~0,73 s.
        let s = sin(2 * .pi * 4.4 * t + 0.8 * sin(2 * .pi * 0.7 * t))
        let syl = max(0, s)
        let gap = (t / 0.73).truncatingRemainder(dividingBy: 1) > 0.85
        var base: Double, inPhrase = true
        switch kind {
        case .talk:
            // Wechsel normal (2,3 s) -> Pause -> lauter (2,0 s) -> Pause, Zyklus 5,2 s.
            let c = t.truncatingRemainder(dividingBy: 5.2)
            if c < 2.3 { base = 0.055 } else if c < 2.7 { base = 0; inPhrase = false } else if c < 4.7 { base = 0.115 } else { base = 0; inPhrase = false }
        case .whisper: base = 0.012
        case .shout: base = 0.26
        case .silent: base = 0
        }
        let envl = gap || !inPhrase ? 0 : 0.40 + 0.60 * pow(syl, 0.7)
        let rms = base * envl
        let l = loudness(rms: rms)
        var v = FreeVoiceInput()
        v.loudness = l; v.rms = rms; v.syllable = gap ? 0 : syl; v.phrase = inPhrase ? 1 : 0
        let fric = max(0, sin(2 * .pi * 1.9 * t + 1.3)) > 0.93 ? 0.5 : 0
        switch kind {
        case .whisper:
            v.bass = l * 0.3; v.mid = l * 0.8; v.high = min(1, l * 1.2 + fric * 0.4); v.whisper = min(1, t / 0.3)
        case .shout:
            v.bass = l * 0.95; v.mid = l; v.high = min(1, l * 0.45 + fric * 0.3); v.anger = min(1, t / 0.25) * (0.93 + 0.07 * sin(t * 5))
        default:
            v.bass = l * 0.92; v.mid = l; v.high = min(1, l * 0.35 + fric * 0.3)
        }
        // 0.4.2: echte Laut-Folge je Silbe (dunkles U/O -> offenes A -> helles I/E -> Zischlaut S/Sch -> Plosiv P/T/K -> Pause),
        // Profile wie vom echten Analysator gemessen. Silbe = eine Periode der Silben-Welle oben.
        let ph = (2 * .pi * 4.4 * t + 0.8 * sin(2 * .pi * 0.7 * t)) / (2 * .pi)
        let k = Int(floor(ph)), u = ph - floor(ph), uSec = u / 4.4
        if envl > 0 {
            let plan = demoPlan[((k % demoPlan.count) + demoPlan.count) % demoPlan.count]
            v.applyPhone(kind == .shout ? (plan.vowel == .i || plan.vowel == .u ? .a : plan.vowel) : plan.vowel)
            if let c = plan.fricative {   // Reibelaut am Silbenanfang, dann weicher Übergang in den Vokal
                v.applyPhone(c, weight: 1 - smooth(0.24, 0.36, u))
            }
            // Anschlag: jede Silbe (Vokal-Einsatz ~0,55), Plosive scharf (~0,95); T/K hell, P/B dumpf
            let strength = plan.plosive == nil ? 0.55 : 0.95
            v.flux = strength * exp(-uSec / 0.035)
            v.fluxHigh = plan.plosive == .plosiveHigh ? 0.82 : plan.plosive == .plosiveLow ? 0.10 : 0.30
            if let pl = plan.plosive { v.applyPhone(pl, weight: exp(-uSec / 0.018)) }
            v.pitch = max(-1, min(1, 0.55 * sin(2 * .pi * 0.38 * t) + 0.25 * sin(2 * .pi * 1.3 * t)))
            if kind == .whisper { v.flatness = max(v.flatness, 0.85); v.voiced *= 0.1; v.vowelOpen *= 0.4; v.vowelBright *= 0.4; v.pitch = 0 }
            let gate = smooth(0.0032, 0.007, rms)
            v.scaleTimbre(gate)
        }
        v.hasTimbre = true
        return v
    }

    /// Silben-Plan der Vorschau (12 Silben, ~2,7 s): Vokal, optionaler Reibelaut-Anlaut, optionaler Plosiv-Anlaut.
    private static let demoPlan: [(vowel: Phone, fricative: Phone?, plosive: Phone?)] = [
        (.u, nil, nil), (.a, nil, nil), (.i, nil, .plosiveHigh), (.a, .s, nil), (.o, nil, .plosiveLow), (.e, nil, nil),
        (.u, .sch, nil), (.a, nil, .plosiveHigh), (.i, nil, nil), (.u, nil, .plosiveLow), (.e, .s, nil), (.a, nil, nil)]

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Klangfarbe mit dem Stimm-Tor gewichten (wie `FreeVoiceChannel`: Stille = 0).
    mutating func scaleTimbre(_ g: Double) {
        let k = min(1, max(0, g.isFinite ? g : 0))
        chest *= k; lowMid *= k; openMid *= k; upperMid *= k; presence *= k; sibilance *= k
        centroid *= k; flatness *= k; flux *= k; pitch *= k; voiced *= k; vowelOpen *= k; vowelBright *= k
    }
}

// MARK: - Simulation

/// Echtes Metaball-Wachstum durch Bewegung (0.4.1): Stille ist ein kleines, dicht zusammengezogenes Gebilde. Mit der Lautheit
/// (ungeklemmt, dB) wächst ein Wachstums-Wert `growth` (Feder ζ 0,72, Wortfugen ~170 ms getragen). Daraus entsteht die Größe
/// NICHT durch Skalieren, sondern durch Bewegung: Kugelmitten fächern weit und phasenversetzt auseinander (laufende Welle),
/// einzelne Kugeln stülpen sich bei Silben aus (Federn je Kugel, ζ 0,70) und Wachstums-Kugeln quellen nach und nach heraus
/// (bis 20 Kugeln je Stil). Die Kugeln selbst wachsen deutlich weniger als ihre Abstände.
final class FreeBubbleSim {
    /// Zustand des Diktats (wie BubbleSim.Drive plus Aufnahme ohne Stimme).
    enum State: String { case idle, listening, speaking, thinking, processing }
    enum Mood: String, CaseIterable { case silent, speak, whisper, shout, think }

    static let coreRadius = 0.88            // Prototyp 1: Bezug der Punkte je Welteinheit (80 pt bei Mittel)
    /// Größte Ausdehnung der Figur (Grenzkugel samt Tropfen, Glanz und Kräuseln) in Punkten bei Größe Mittel.
    static let boundPoints = 210.0
    static let camZ = 7.0                   // Kamera-Abstand (Welt), wie im Prototyp
    static let panelPadding = 10.0          // Luft zwischen projizierter Grenzkugel und Panel-Rand (Punkte, Mittel)
    static let maxBalls = FreeBubbleUniforms.maxBalls

    let style: FigureStyle
    var size: FigureSize = .medium
    /// Flache 2D-Stile: Pegelverlauf, Nachdenken, Reaktionen und Uniforms. nil bei den 3D-Stilen, die davon nichts berühren.
    private(set) var flat: FlatMotif?

    // Eingang
    private(set) var state: State = .idle
    private var levelIn = 0.0, sylIn = 0.0, angerIn = 0.0, whisperIn = 0.0, loudIn = 0.0
    private var bandsIn: (bass: Double, mid: Double, high: Double)?
    private var dragVel = (x: 0.0, y: 0.0)
    /// Klangfarbe des letzten Eingangs (nur mit `FreeVoiceInput.hasTimbre`, sonst neutral).
    private var tIn = FreeVoiceInput.silent, hasTimbre = false

    // Abgeleitete Signale
    private(set) var time = 0.0
    private(set) var presence = 0.0
    private(set) var mood: Mood = .silent
    private(set) var env = 0.0, bass = 0.0, mid = 0.0, high = 0.0
    private(set) var voice = 0.0, heat = 0.0, motion = 0.0
    private(set) var whisperW = 0.0, thinkW = 0.0, silenceW = 1.0
    /// Lautheit mit Phrasen-Halten (0…1) und Wachstum (Feder, 0 = Stille, ~0,4 Sprechen, ~0,5–0,6 laut, ~1 Schreien).
    private(set) var loudness = 0.0, growth = 0.0
    private var loudHeld = 0.0, holdLeft = 0.0, growthV = 0.0
    private var angerS = 0.0, whisperS = 0.0, prevMid = 0.0, avgMid = 0.2, cool = 0.0, hiCool = 0.0
    private var lastVoiceTime = -10.0
    private var wave = 0.0, flow = 0.0, breath = 0.0, ripple = 0.0, coreS = 1.0

    // 0.4.2 Artikulation: gedämpfte Federn (~6 Hz, ζ 0,55: 63 % in ~35 ms, kleiner Überschwinger) je Laut-Archetyp
    /// Dunkel (U/O/M/N), offen (A/Ä), hell (I/E/Ü), Zischen (S/Sch/F), Intonation (−1…+1), Druck-Stoß (tiefe Plosive).
    private(set) var artDark = 0.0, artOpen = 0.0, artBright = 0.0, artHiss = 0.0, artPitch = 0.0, shock = 0.0
    private var artDarkV = 0.0, artOpenV = 0.0, artBrightV = 0.0, artHissV = 0.0, artPitchV = 0.0, shockV = 0.0
    /// Klang-Anatomie: Abweichung der Sektor-Energie (Kern/Basis, Mitte, Außen) vom laufenden eigenen Mittel.
    private(set) var sector = SIMD3<Double>(), sectorAvg = SIMD3<Double>(repeating: 1.0 / 3)
    /// Plosiv: Shader-Blitz (klingt in ~90 ms ab), Stoßwellen-Alter/-Stärke, Entprellung (40 ms), Flux-Hüllkurve.
    private(set) var fluxPulse = 0.0, plosiveCount = 0
    private var lastPlosive = -10.0, plosiveStrength = 0.0, fluxPrevIn = 0.0, fluxEnv = 0.0
    private var hissPhase = 0.0, artSpeed = 0.0
    /// Gewicht der eigenlaufenden Wellen (1 = wie 0.4.1). Mit echter Klangfarbe im Sprechen 0,5 (Schreien 0,8): die Form folgt dann der
    /// Artikulation statt einer Sinus-Uhr; der Median der Größe bleibt dabei gleich (Lautstärke = Größe).
    private var selfAmp = 1.0
    /// Gedämpfte Welle um ihren typischen Hub (0,55) statt um 0: die größte Ausdehnung (Zacken, Arme) bleibt im Mittel erhalten.
    @inline(__always) private func wsin(_ x: Double) -> Double { selfAmp * sin(x) + (1 - selfAmp) * 0.55 }
    @inline(__always) private func fsin(_ x: Double) -> Double { (0.4 + 0.6 * selfAmp) * sin(x) }
    @inline(__always) private func fcos(_ x: Double) -> Double { (0.4 + 0.6 * selfAmp) * cos(x) }

    // Je Kugel: Ausstülpen (Silben-Stöße) und Auftauchen (Wachstums-Kugeln), beides gedämpfte Federn.
    private var bulge: [Double], bulgeV: [Double], emerge: [Double], emergeV: [Double]
    private var threshold: [Double]          // < 0: immer da (Grund-Kugel), sonst Wachstum, ab dem die Kugel herausquillt
    private var jit: [SIMD4<Double>]         // feste Zufallswerte je Kugel (Asymmetrie)
    private var kickOrder: [Int]
    private var kickCursor = 0
    // Neon-Gel / Lichtbrechung: Kern-Lappen auf 3D-Bahnen, Tropfen an den Arm-Spitzen
    private var lobePh = [Double](repeating: 0, count: 4)
    private var lobePos = [SIMD3<Double>](repeating: .zero, count: 4)
    private var drop = [Double](repeating: 0, count: 4), dropV = [Double](repeating: 0, count: 4)
    private var dropUntil = [Double](repeating: -1, count: 4)
    private var jelly = SIMD2<Double>(), jellyV = SIMD2<Double>()
    private var rng: UInt32

    /// Grenzradius (Welt) des letzten Schritts, inkl. Glättung und Kräuseln.
    private(set) var bound = 0.0
    /// Kugeln des letzten Schritts (Mitte, Halbachsen, Farb-Slot).
    private(set) var ballCount = 0
    private var ballC = [SIMD3<Double>](repeating: .zero, count: FreeBubbleUniforms.maxBalls)
    private var ballR = [SIMD3<Double>](repeating: .zero, count: FreeBubbleUniforms.maxBalls)
    private var ballSlot = [Int](repeating: 0, count: FreeBubbleUniforms.maxBalls)
    private var blend = 0.3
    private var ballAx = [SIMD3<Double>](repeating: SIMD3(1, 0, 0), count: FreeBubbleUniforms.maxBalls)
    private var ballS = [Double](repeating: 1, count: FreeBubbleUniforms.maxBalls)
    /// Stoßwellen-Amplitude (Welt) des letzten Schritts (geht wie das Kräuseln in den Grenzradius ein).
    private(set) var shockAmp = 0.0
    /// Rand-Weichstopp: wie oft eine Kugel im letzten Schritt weich nach innen geführt wurde, und ob die Not-Stauchung griff.
    private(set) var kneeBalls = 0, squeezed = false

    private struct Params { let k, sharp, kick: Double }
    private let P: Params
    /// Stützstellen der Wachstumskurve dieses Stils (siehe `growthKnots(for:)`).
    let knots: GrowthKnots

    init(style: FigureStyle, seed: UInt32 = 7) {
        self.style = style == .classic ? .neonGel : style
        rng = seed &+ 0x9E37_79B9 &* UInt32(truncatingIfNeeded: self.style.shaderVariantIndex + 3)
        flat = self.style.isFlat ? FlatMotif(style: self.style) : nil
        switch self.style {
        case .refraction: P = Params(k: 0.30, sharp: 2.6, kick: 3.6)
        case .velvetStar: P = Params(k: 0.27, sharp: 3.0, kick: 3.4)
        case .berryCluster: P = Params(k: 0.11, sharp: 6.0, kick: 3.8)
        case .velvetFlower: P = Params(k: 0.18, sharp: 4.0, kick: 3.2)
        default: P = Params(k: 0.30, sharp: 3.2, kick: 3.8)
        }
        knots = FreeBubbleSim.growthKnots(for: self.style)
        let n = FreeBubbleUniforms.maxBalls
        bulge = [Double](repeating: 0, count: n); bulgeV = bulge; emerge = bulge; emergeV = bulge
        threshold = [Double](repeating: -1, count: n)
        jit = [SIMD4<Double>](repeating: .zero, count: n)
        kickOrder = []
        for i in 0..<n { jit[i] = SIMD4(rand(), rand(), rand(), rand()) }
        for i in 0..<4 { lobePh[i] = Double(i) * .pi * 0.5 + 0.3 }
        switch self.style {
        case .berryCluster:
            // 14 Grund-Beeren, 6 Wachstums-Beeren quellen nacheinander aus den Zwischenräumen
            for (j, th) in [0.10, 0.18, 0.27, 0.37, 0.48, 0.60].enumerated() { threshold[14 + j] = th }
            kickOrder = [0, 3, 6, 1, 4, 7, 2, 5, 9, 12, 8, 11, 10, 14, 17, 15, 18, 16, 19]
        case .velvetStar:
            // 7 Stern-Lappen + 2 hintere Lappen, 8 Arm-Glieder (je Arm 2) + 3 samtige Zwischen-Lappen
            for i in 0..<4 { for j in 0..<2 { threshold[9 + i * 2 + j] = 0.04 + 0.05 * Double(i) + 0.10 * Double(j) } }
            for (j, th) in [0.14, 0.26, 0.40].enumerated() { threshold[17 + j] = th }
            kickOrder = [0, 2, 1, 3, 9, 13, 11, 15, 5, 17, 10, 14, 12, 16, 18, 19, 6]
        case .velvetFlower:
            // 5 Blütenblätter + Gesicht, 2. Kranz (5 Zwischen- + 5 Spitzen-Blüten), Blütenboden (16), 3 tiefere Blätter
            for i in 0..<5 { threshold[6 + i] = 0.05 + 0.05 * Double(i) }
            for i in 0..<5 { threshold[11 + i] = 0.16 + 0.07 * Double(i) }
            for m in 0..<3 { threshold[17 + m] = 0.14 + 0.08 * Double(m) }
            kickOrder = [0, 2, 4, 1, 3, 6, 8, 10, 7, 9, 11, 13, 15, 12, 14]
        default:
            // 4 Kern-Lappen, 4 Arme × 3 Glieder, 4 Tropfen
            for i in 0..<4 { for j in 0..<3 { threshold[4 + i * 3 + j] = 0.03 + 0.05 * Double(i) + 0.06 * Double(j) } }
            for i in 0..<4 { threshold[16 + i] = 0.42 + 0.06 * Double(i) }
            kickOrder = [0, 2, 1, 3, 6, 12, 9, 15, 5, 11, 8, 14]
        }
        for i in 0..<n where threshold[i] < 0 { emerge[i] = 1 }
        blend = P.k
        rebuildBalls()
    }

    // MARK: Größen

    /// Punkte je Welteinheit bei Größe Mittel: Prototyp 1 (Kern 0,88 = 80 pt), Prototyp 2 (302 px für 3,65 Einheiten).
    var basePointsPerUnit: Double {
        switch style {
        case .velvetStar, .berryCluster, .velvetFlower: return 302 / 3.65
        default: return 80 / FreeBubbleSim.coreRadius
        }
    }
    var pointsPerUnit: Double { basePointsPerUnit * size.scale }
    /// Grenze des Grenzradius (Welt): so passt die Figur samt Tropfen bei vollem Schreien immer ins Panel.
    var boundLimit: Double { FreeBubbleSim.boundPoints / basePointsPerUnit }

    /// Kantenlänge des quadratischen Panels in Punkten (für alle freien Stile gleich): projizierte Grenzkugel + Luft.
    static func panelSide(for size: FigureSize) -> Double {
        let minPPU = 302 / 3.65
        let rw = boundPoints / minPPU
        let projected = rw * camZ / (camZ * camZ - rw * rw).squareRoot() * minPPU
        return (2 * (projected + panelPadding) * size.scale).rounded(.up)
    }

    /// Zero-Idle: ausgeblendet und kein Diktat. Dann zeichnet der Renderer nichts mehr (der Aufrufer stoppt seinen Takt).
    var isIdle: Bool { state == .idle && presence <= 0 && !micWarningActive && flat?.reacting != true }

    // MARK: Mikrofon-Warnung (großes rotes Kreuz)

    /// Restdauer und Gesamtdauer der laufenden Warnung (s). Hält die Figur ohne Diktat sichtbar (ruhig, ohne Stimme).
    private var warnLeft = 0.0, warnTotal = 0.0
    var micWarningActive: Bool { warnLeft > 0 }
    /// Halbe Breite des X: Samt-Blume in Radien der Gesichts-Kugel, sonst in Figur-Radien (Ausdehnung der sichtbaren Kugeln).
    static let warnCrossHalfFace = 0.80
    /// Je Stil so gewählt, dass das X ≈ 55–65 % der Figurbreite einnimmt (gemessen im `--mikrotest` an der Silhouette).
    static func warnCrossHalfFigure(_ style: FigureStyle) -> Double {
        switch style {
        case .velvetStar: return 0.50
        case .berryCluster: return 0.50
        default: return 0.56
        }
    }
    static let warnCrossStroke = 0.195

    /// Startet die Warnung (bei verborgener Figur sanftes Einblenden aus der Mitte), nach `duration` Ausblenden in den Zero-Idle.
    func startMicWarning(duration: Double) {
        let d = duration.isFinite ? min(10, max(1.0, duration)) : 3.1
        warnLeft = d
        warnTotal = d
    }

    /// Sofort beenden (neues Diktat, sofortiges Verbergen).
    func cancelMicWarning() { warnLeft = 0; warnTotal = 0 }

    /// Deckkraft des Kreuzes 0..1: weich ein (0,22 s) und aus (letzte 0,4 s), nur bei eingeblendeter Figur.
    var micWarningCrossAlpha: Double {
        guard warnLeft > 0, warnTotal > 0 else { return 0 }
        let t = warnTotal - warnLeft
        return Self.smoothstep(0, 0.22, t) * Self.smoothstep(0, 0.4, warnLeft) * Self.smoothstep(0.35, 0.85, presence)
    }

    /// Sichtbare Ausdehnung (Radius in Punkten um die Figurmitte) bei voll eingeblendeter Figur, für die Lage des Labels.
    var visibleExtentPoints: Double {
        if let f = flat { return f.extentPoints * size.scale }
        let z = Self.camZ
        var ext = 0.0
        for i in 0..<ballCount where ballR[i].max() > 0 {
            let k = z / max(0.5, z - ballC[i].z)
            ext = max(ext, (simd_length(SIMD2(ballC[i].x, ballC[i].y)) + ballR[i].max() * ballS[i]) * k)
        }
        let pop = presence * presence * (3 - 2 * presence)
        return ext / max(pop, 0.25) * pointsPerUnit
    }

    /// Kreuz in Zielpixeln für ein Ziel mit Figurmitte `center` (Pixel, Ursprung oben links) und `pixelScale` Pixel je Punkt.
    /// Samt-Blume: auf der projizierten Gesichts-Kugel; übrige Stile: auf der Figurmitte, Größe aus der sichtbaren Ausdehnung.
    func warnCrossGeometry(center: (x: Double, y: Double), pixelScale: Double) -> (x: Double, y: Double, half: Double) {
        let ppu = pointsPerUnit * (pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1)
        if let f = flat { return (center.x, center.y, f.warnCrossHalfPoints * size.scale * (pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1)) }
        let z = Self.camZ
        if style == .velvetFlower, Self.flowerFaceIndex < ballCount {
            let c = ballC[Self.flowerFaceIndex], r = ballR[Self.flowerFaceIndex]
            let k = z / max(0.5, z - c.z)
            return (center.x + c.x * k * ppu, center.y - c.y * k * ppu, Self.warnCrossHalfFace * min(r.x, r.y) * k * ppu)
        }
        var ext = 0.0
        for i in 0..<ballCount where ballR[i].max() > 0 {
            let k = z / max(0.5, z - ballC[i].z)
            ext = max(ext, (simd_length(SIMD2(ballC[i].x, ballC[i].y)) + min(ballR[i].x, ballR[i].y)) * k)
        }
        return (center.x, center.y, Self.warnCrossHalfFigure(style) * ext * ppu)
    }

    /// Space-Duck (Etappe 2): kurz ausblenden, ohne den Diktat-Zustand zu verlieren (danach wieder einblenden).
    var ducking = false
    /// Space-Duck unten angekommen (ganz ausgeblendet, Diktat läuft weiter).
    var duckAtBottom: Bool { ducking && presence <= 0 }

    /// Sofort ausgeblendet ohne Animation (Ruhezustand, Beenden, Stilwechsel). Danach `isIdle`.
    func forceHidden() {
        setState(.idle)
        cancelMicWarning()
        ducking = false
        presence = 0
        dragVel = (0, 0)
        if flat != nil { flat?.reset(); thinkW = 0 }
        rebuildBalls()
    }

    // MARK: Eingang

    func setState(_ s: State) {
        let recording = s == .listening || s == .speaking
        if flat != nil, recording, state != .listening, state != .speaking {   // neue Aufnahme: ohne Pegel und Verlauf der vorigen
            flat?.restart(presence: presence)
            thinkW = 0
        }
        state = s
        if s == .idle || s == .thinking || s == .processing {
            levelIn = 0; sylIn = 0; angerIn = 0; whisperIn = 0; loudIn = 0; bandsIn = nil; tIn = .silent; hasTimbre = false
        }
    }

    /// Bestehender Signalfluss (BubbleSim.Drive): none -> ausblenden, speaking -> Aufnahme, thinking -> Nachdenken,
    /// holding (Bauch-Ablage, nur klassisch) -> ruhiges Zuhören.
    func setDrive(_ d: BubbleSim.Drive) {
        if d == .speaking { cancelMicWarning() }   // neues Diktat bricht die Mikrofon-Warnung sofort ab
        if d == .speaking || d == .thinking { cancelReaction() }
        switch d {
        case .none: setState(.idle)
        case .speaking: setState(.speaking)
        case .thinking: setState(.thinking)
        case .holding: setState(.listening)
        }
    }

    private static func clean(_ v: Double, _ hi: Double = 1) -> Double { v.isFinite ? min(hi, max(0, v)) : 0 }

    /// Klassische Pegel (`AudioCapture.levels()` bzw. Demo-Pegel). Ohne eigenen Lautheits-Kanal wird die Lautheit aus Pegel
    /// (deckelt schon bei normalem Sprechen) und Wut geschätzt.
    func applyInput(level: Double, syllable: Double, pitchTilt: Double = 0, anger: Double = 0, whisper: Double = 0) {
        setInput(level: level, syllable: syllable, anger: anger, whisper: whisper)
    }

    /// Echtzeit-Eingang. `bass`/`mid`/`high` optional (0...1.5); fehlen sie, werden sie aus Pegel, Silbe und Energie-Anstieg
    /// synthetisiert. `loudness` optional (ungeklemmt 0…1); fehlt sie, wird sie aus Pegel und Wut geschätzt.
    func setInput(level: Double, syllable: Double = 0, bass: Double? = nil, mid: Double? = nil, high: Double? = nil,
                  anger: Double = 0, whisper: Double = 0, loudness: Double? = nil) {
        levelIn = Self.clean(level)
        sylIn = Self.clean(syllable)
        angerIn = Self.clean(anger)
        whisperIn = Self.clean(whisper)
        loudIn = loudness.map { Self.clean($0) } ?? min(1, 0.60 * levelIn + 0.42 * angerIn)
        if let b = bass, let m = mid, let h = high { bandsIn = (Self.clean(b, 1.5), Self.clean(m, 1.5), Self.clean(h, 1.5)) } else { bandsIn = nil }
        tIn = .silent; hasTimbre = false
    }

    /// Eigener Stimm-Kanal der freien Stile (ungeklemmte Lautheit, echte Bänder, flinkes Flüstern).
    func setVoice(_ v: FreeVoiceInput) {
        let l = Self.clean(v.loudness)
        setInput(level: min(1, 1.55 * l), syllable: v.syllable, bass: v.bass, mid: v.mid, high: v.high,
                 anger: v.anger, whisper: v.whisper, loudness: l)
        guard v.hasTimbre else { return }
        var t = FreeVoiceInput()
        t.chest = Self.clean(v.chest); t.lowMid = Self.clean(v.lowMid); t.openMid = Self.clean(v.openMid)
        t.upperMid = Self.clean(v.upperMid); t.presence = Self.clean(v.presence); t.sibilance = Self.clean(v.sibilance)
        t.centroid = Self.clean(v.centroid); t.flatness = Self.clean(v.flatness); t.flux = Self.clean(v.flux)
        t.fluxHigh = Self.clean(v.fluxHigh); t.voiced = Self.clean(v.voiced); t.vowelOpen = Self.clean(v.vowelOpen)
        t.vowelBright = Self.clean(v.vowelBright)
        t.pitch = v.pitch.isFinite ? min(1, max(-1, v.pitch)) : 0
        t.hasTimbre = true
        tIn = t; hasTimbre = true
    }

    /// Zug-Geschwindigkeit der Figur in Punkten/s (Bildschirm, y nach oben). Erzeugt Wabbeln/Nachziehen.
    func setDragVelocity(x: Double, y: Double) {
        dragVel = (x.isFinite ? x : 0, y.isFinite ? y : 0)
    }

    /// Antippen: alle Kugeln stülpen sich kräftig aus, das Gebilde schwillt kurz an.
    func poke() {
        if flat != nil { flat?.tap(); return }
        for i in 0..<FreeBubbleUniforms.maxBalls { bulgeV[i] += P.kick * (0.9 + 0.5 * jit[i].x) }
        growthV += 2.2
        for d in 0..<4 { dropUntil[d] = time + 0.30 + 0.1 * Double(d) }
    }

    /// „Aha!“ / „Hä?“ der flachen Stile: hält das Motiv ohne Diktat kurz sichtbar, danach normales Abtauchen.
    /// Die 3D-Stile kennen hier nur das Ausbubbeln beim „Aha!“ (`poke`).
    func startReaction(_ r: BubbleSim.Reaction) {
        if flat != nil { flat?.react(r) } else if r == .aha { poke() }
    }
    func cancelReaction() { flat?.cancelReaction() }

    // MARK: Schritt

    func step(_ dtRaw: Double) {
        let dtTotal = dtRaw.isFinite ? min(0.25, max(0, dtRaw)) : 0
        var left = dtTotal
        while left > 1e-9 {
            let dt = min(left, 1.0 / 30)
            substep(dt)
            left -= dt
        }
        rebuildBalls()
    }

    private func kf(_ dt: Double, _ rate: Double) -> Double { 1 - exp(-dt * rate) }
    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Stützstellen der Wachstumskurve je Stil: Wachstum bei normalem Sprechen (Lautheit 0,504 = RMS 0,045), lautem Sprechen
    /// (0,777 = RMS 0,12) und sehr lautem Sprechen (0,87, P90 lauter Sprachproben). Kalibriert am echten Pfad `AudioCapture` -> Simulation ->
    /// Metal (Ziel-Ausdehnung ~51 % / ~68 % / ~77 % der Feldseite); Schreien (0,957) erreicht für alle Stile 1,04 wie bisher.
    struct GrowthKnots: Equatable { let normal, loud, veryLoud: Double }
    static let defaultKnots = GrowthKnots(normal: 0.41, loud: 0.56, veryLoud: 0.68)
    static func growthKnots(for style: FigureStyle) -> GrowthKnots {
        switch style {
        case .refraction: return GrowthKnots(normal: 0.407, loud: 0.552, veryLoud: 0.670)
        case .velvetStar: return GrowthKnots(normal: 0.423, loud: 0.615, veryLoud: 0.755)
        case .berryCluster: return GrowthKnots(normal: 0.419, loud: 0.606, veryLoud: 0.735)
        case .velvetFlower: return GrowthKnots(normal: 0.396, loud: 0.650, veryLoud: 0.810)
        default: return GrowthKnots(normal: 0.402, loud: 0.545, veryLoud: 0.660)
        }
    }

    /// Wachstums-Ziel aus der (gehaltenen) Lautheit: Stille/Flüstern ~0, normal ~0,4, laut ~0,5–0,6, Schreien 1,04 (Deckel 1,05).
    /// Glatt (C¹) und streng monoton: monotone kubische Hermite-Interpolation (Fritsch–Butland) durch die Stützstellen
    /// 0,08 -> 0 | 0,504 -> normal | 0,777 -> laut | 0,87 -> sehr laut | 0,957 -> 1,04 | 1,0 -> 1,05. Ohne Speicheranforderung.
    static func growthTarget(loudness raw: Double, knots k: GrowthKnots = defaultKnots) -> Double {
        let l = raw.isFinite ? raw : 0
        let x0 = 0.08, x1 = 0.504, x2 = 0.777, x3 = 0.87, x4 = 0.957, x5 = 1.0
        let y0 = 0.0, y1 = k.normal, y2 = k.loud, y3 = k.veryLoud, y4 = 1.04, y5 = 1.05
        if l <= x0 { return 0 }
        if l >= x5 { return y5 }
        let d0 = (y1 - y0) / (x1 - x0), d1 = (y2 - y1) / (x2 - x1), d2 = (y3 - y2) / (x3 - x2)
        let d3 = (y4 - y3) / (x4 - x3), d4 = (y5 - y4) / (x5 - x4)
        // Harmonisches Mittel der Nachbarsteigungen (≤ 2 × kleinere Steigung) -> keine Überschwinger, monoton
        func hm(_ a: Double, _ b: Double) -> Double { a > 0 && b > 0 ? 2 * a * b / (a + b) : 0 }
        func seg(_ xa: Double, _ xb: Double, _ ya: Double, _ yb: Double, _ ma: Double, _ mb: Double) -> Double {
            let h = xb - xa, t = (l - xa) / h, t2 = t * t, t3 = t2 * t
            return (2 * t3 - 3 * t2 + 1) * ya + (t3 - 2 * t2 + t) * h * ma + (-2 * t3 + 3 * t2) * yb + (t3 - t2) * h * mb
        }
        let v: Double
        if l < x1 { v = seg(x0, x1, y0, y1, d0, hm(d0, d1)) }
        else if l < x2 { v = seg(x1, x2, y1, y2, hm(d0, d1), hm(d1, d2)) }
        else if l < x3 { v = seg(x2, x3, y2, y3, hm(d1, d2), hm(d2, d3)) }
        else if l < x4 { v = seg(x3, x4, y3, y4, hm(d2, d3), hm(d3, d4)) }
        else { v = seg(x4, x5, y4, y5, hm(d3, d4), d4) }
        return min(1.05, max(0, v))
    }

    private func substep(_ dt: Double) {
        time += dt
        if warnLeft > 0 { warnLeft = max(0, warnLeft - dt) }
        // Präsenz (sanftes Ein-/Ausblenden, Zero-Idle bei 0); die Mikrofon-Warnung hält die Figur ohne Diktat sichtbar
        let presT = (state == .idle && warnLeft <= 0 && flat?.reacting != true) || ducking ? 0.0 : 1.0
        presence += (presT - presence) * kf(dt, presT > presence ? 7 : 9)
        if presT == 0 && presence < 0.002 { presence = 0 }
        if presT == 1 && presence > 0.998 { presence = 1 }

        // Signale
        let recording = state == .listening || state == .speaking
        let lvl = recording ? levelIn : 0
        env += (lvl - env) * kf(dt, lvl > env ? 60 : 18)
        let rise = max(0, lvl - prevMidLevel) / max(dt, 1e-4)
        prevMidLevel = lvl
        angerS += ((recording ? angerIn : 0) - angerS) * kf(dt, 8)
        whisperS += ((recording ? whisperIn : 0) - whisperS) * kf(dt, 10)
        if let b = bandsIn, recording {
            bass += (b.bass - bass) * kf(dt, 10); mid += (b.mid - mid) * kf(dt, 30); high += (b.high - high) * kf(dt, 30)
        } else {
            let wsp = whisperS
            bass += (env * 0.9 * (1 - 0.75 * wsp) - bass) * kf(dt, 6)
            mid += (max(env, (recording ? sylIn : 0) * 0.9) - mid) * kf(dt, 25)
            let hiT = min(1.5, rise * 0.035 + env * 0.18 + wsp * env * 1.6)
            high += (hiT - high) * kf(dt, 35)
        }
        let L = recording ? loudIn : 0
        if env > 0.05 || mid > 0.12 || L > 0.10 { lastVoiceTime = time }

        // Stimmung
        let newMood: Mood
        switch state {
        case .idle: newMood = .silent
        case .thinking, .processing: newMood = .think
        case .listening, .speaking:
            if angerS > 0.45 { newMood = .shout }
            else if whisperS > 0.45 { newMood = .whisper }
            else if time - lastVoiceTime < 0.45 { newMood = .speak }
            else { newMood = .silent }
        }
        mood = newMood

        // Lautheit mit kurzem Halten (0.4.2: 60 ms statt 170 ms): Anstieg sofort, kurze Fugen tragen, danach zügiges Abklingen –
        // die Grund-Ausdehnung folgt dem Sprechen spürbar direkter, ohne in jeder Silbenlücke zusammenzufallen.
        // (Ohne Klangfarbe – klassische Pegel-Eingänge – unverändert wie 0.4.1: 170 ms.)
        let direct = hasTimbre && recording
        if L >= loudHeld { loudHeld += (L - loudHeld) * kf(dt, direct ? 30 : 26); holdLeft = direct ? 0.06 : 0.17 }
        else if holdLeft > 0 { holdLeft -= dt; loudHeld += (L - loudHeld) * kf(dt, direct ? 1.2 : 0.5) }
        else { loudHeld += (L - loudHeld) * kf(dt, direct ? 3.0 : 1.7) }
        loudness = loudHeld

        // Ausdruck (Hüllkurve + Hitze)
        let vT = mood == .think ? 0.045 + 0.025 * sin(time * 1.4) : mood == .silent ? 0.012 : min(1, env * (mood == .whisper ? 1.0 : 1.1))
        voice += (vT - voice) * kf(dt, vT > voice ? 17 : 8)
        let hotT = mood == .shout ? 1.0 : 0.0
        heat += (hotT - heat) * kf(dt, hotT > heat ? 5.5 : 1.6)
        motion += dt * (0.40 + voice * 1.45 + heat * 2.1)
        whisperW += ((mood == .whisper ? 1 : 0) - whisperW) * kf(dt, 7)
        thinkW += ((mood == .think ? 1 : 0) - thinkW) * kf(dt, 4)
        silenceW += ((mood == .silent ? 1 : 0) - silenceW) * kf(dt, 4)

        if flat != nil {
            flat?.step(dt, loudness: L, syllable: recording ? sylIn : 0, think: thinkW, warning: micWarningActive)
            growth = flat?.level ?? 0
            stepJelly(dt)
            return
        }

        // Wachstum: Feder auf das Lautheits-Ziel (ζ 0,72, ~1,4 Hz) – Silben bewegen, Wortfugen reißen nicht ab.
        var gT = recording ? FreeBubbleSim.growthTarget(loudness: loudHeld, knots: knots) : 0
        gT = max(gT, heat)
        gT *= 1 - 0.92 * whisperW
        if mood == .think { gT = 0.10 + 0.04 * sin(time * 1.1) }
        let wg = direct ? 11.0 : 9.0, zg = 0.72
        growthV += (wg * wg * (gT - growth) - 2 * zg * wg * growthV) * dt
        growth += growthV * dt
        if !growth.isFinite || !growthV.isFinite { growth = 0; growthV = 0 }
        growth = min(1.15, max(-0.08, growth))

        let g = max(0, growth)
        let silent = mood == .silent, think = mood == .think
        let timbre = hasTimbre && recording
        if timbre {
            articulate(dt, L: L, g: g)
        } else {
            // Ohne Klangfarbe (klassische Pegel, Stil-Miniaturen): Silben-Einsätze aus dem Mitten-Anstieg (wie 0.4.1)
            relaxArticulation(dt)
            avgMid += (mid - avgMid) * kf(dt, 0.8)
            cool -= dt; hiCool -= dt
            let midRise = mid - prevMid
            prevMid = mid
            let onset = mood == .whisper ? 0.10 : 0.22
            if recording && mid > onset && midRise > 0.02 * dt * 60 && cool <= 0 {
                let s = min(1.3, max(0.35, mid * 1.2))
                kick(strength: s * (mood == .shout ? 1.15 : 1), stress: mid > max(0.55, avgMid * 1.7))
                cool = 0.13
            }
            if recording && high > 0.45 && hiCool <= 0 && mood != .whisper {
                let i = kickOrder[(kickCursor + 5) % kickOrder.count]
                bulgeV[i] += P.kick * 0.45 * min(1, high)
                hiCool = 0.18
            }
        }

        // Eigenlaufende Welle/Fluss (0.4.2): mit Klangfarbe nur noch ein langsamer organischer Rest – im Sprechen treiben
        // Anschläge (Flux) und Lautwechsel (Geschwindigkeit der Artikulations-Federn) die Bewegung; ohne Klangfarbe wie 0.4.1.
        let wsp = mood == .whisper ? 0.45 : 1.0
        let ampT = timbre ? 0.50 + 0.30 * heat : 1.0
        // Sprechgewicht: 1 bei normalem Sprechen, 0 bei lautem Sprechen/Schreien (dort bleibt alles wie bisher).
        let speechW = timbre ? (1 - heat) * (1 - Self.smoothstep(0.55, 0.85, g)) : 0
        selfAmp += (ampT - selfAmp) * kf(dt, 3)
        // Takt wie 0.4.1 (die Größe mittelt so über alle Phasen), mit Klangfarbe zusätzlich von Anschlägen und Lautwechseln
        // beschleunigt; die Amplitude der Eigenläufer sinkt dafür auf ~30 % (`selfAmp`).
        // Beim Sprechen läuft die Welle stärker mit der Lautwechsel-Geschwindigkeit (Klang führt die Bewegung).
        wave += dt * (0.35 + 2.3 * voice + 1.6 * heat + 0.8 * g + (timbre ? 3.0 * fluxEnv + (1 + speechW) * artSpeed : 0)) * wsp
        flow += dt * (0.20 + 0.85 * voice + 1.1 * heat + 0.5 * g + (timbre ? 1.5 * fluxEnv + (0.6 + 0.9 * speechW) * artSpeed : 0)) * (mood == .whisper ? 0.5 : 1)
        breath += dt * (silent ? 1.3 : think ? 0.9 : 1.6)
        let coreT = 1 + (silent ? 0.022 : 0.010) * sin(breath)
        coreS += (coreT - coreS) * kf(dt, 14)
        // Glas reagiert auf kleine Normalenänderungen stärker als die deckenden Materialien.
        let ripMax = style == .refraction ? 0.016 : 0.026
        let rip = timbre ? 0.002 + ripMax * min(1, max(0, artHiss)) * (0.12 + 0.88 * Self.smoothstep(0.05, 0.45, g)) + (mood == .whisper ? 0.003 : 0)
            : mood == .whisper ? 0.006 + 0.010 * min(1, high) : 0.002 + 0.008 * min(1, high)
        ripple += (rip - ripple) * kf(dt, timbre ? 45 : 12)
        hissPhase += dt * 34 * min(1, max(0, artHiss))
        if hissPhase > Self.hissWrap { hissPhase -= Self.hissWrap }   // 800π: alle Phasen-Faktoren (¼-Schritte) bleiben stetig
        let spin = think ? 0.55 : 0.16 + 0.55 * g + 0.5 * heat + (timbre ? 1.2 * fluxEnv : 0)
        for i in 0..<4 { lobePh[i] += dt * spin * (1 + 0.17 * Double(i)) }
        // Stoßwelle (Shader): läuft in ~130 ms von innen nach außen
        let age = time - lastPlosive
        shockAmp = age < 0.35 ? 0.026 * plosiveStrength * exp(-age / 0.10) * presence : 0
        fluxPulse *= exp(-dt / 0.09)

        // Federn je Kugel (2 Teilschritte): Ausstülpen ζ 0,70 (~2,4 Hz), Auftauchen ζ 0,74 (~1,75 Hz)
        let wb = 15.0, zb = 0.70, we = 11.0, ze = 0.74
        let h = dt / 2
        for i in 0..<FreeBubbleUniforms.maxBalls {
            let et = threshold[i] < 0 ? 1.0 : FreeBubbleSim.smoothstep(threshold[i], threshold[i] + 0.22, g)
            for _ in 0..<2 {
                bulgeV[i] += (-wb * wb * bulge[i] - 2 * zb * wb * bulgeV[i]) * h
                bulge[i] += bulgeV[i] * h
                emergeV[i] += (we * we * (et - emerge[i]) - 2 * ze * we * emergeV[i]) * h
                emerge[i] += emergeV[i] * h
            }
            if !(bulge[i].isFinite && bulgeV[i].isFinite) { bulge[i] = 0; bulgeV[i] = 0 }
            if !(emerge[i].isFinite && emergeV[i].isFinite) { emerge[i] = et; emergeV[i] = 0 }
            bulge[i] = min(0.9, max(-0.35, bulge[i]))
            emerge[i] = min(1.25, max(-0.1, emerge[i]))
        }
        // Tropfen (Neon-Gel, Lichtbrechung): schweben kurz aus und fließen weich zurück
        for d in 0..<4 {
            let tgt = time < dropUntil[d] ? 1.0 : 0.0
            let w = 8.0, z = 0.68
            dropV[d] += (w * w * (tgt - drop[d]) - 2 * z * w * dropV[d]) * dt
            drop[d] += dropV[d] * dt
            if !(drop[d].isFinite && dropV[d].isFinite) { drop[d] = 0; dropV[d] = 0 }
            drop[d] = min(1.3, max(-0.2, drop[d]))
        }

        stepJelly(dt)
    }

    /// Zug-Trägheit: gedämpfte Feder (Wabbeln und Nachziehen).
    private func stepJelly(_ dt: Double) {
        let jt = SIMD2(min(0.25, max(-0.25, -dragVel.x * 0.0009)), min(0.25, max(-0.25, -dragVel.y * 0.0009)))
        jellyV += ((jt - jelly) * 70 - jellyV * 9) * dt
        jelly += jellyV * dt
        if !(jelly.x.isFinite && jelly.y.isFinite && jellyV.x.isFinite && jellyV.y.isFinite) { jelly = .zero; jellyV = .zero }
    }
    private var prevMidLevel = 0.0
    static let hissWrap = 800 * Double.pi
    // Klangfarben-Formung (Sprachfluss): Merkmalsvektor (Schwerpunkt, offen, hell, Zischen, Rauschen, tief, Mitte, hoch)
    // relativ zum eigenen Klangmittel; formt die Figur über glatte Winkel-Moden 1–3 und gibt Lautwechseln einen Impuls.
    private var prevFeat = SIMD8<Double>()
    private var featDev = SIMD8<Double>(), featDevAvg = SIMD8<Double>(), featAvg = SIMD8<Double>(), featAvgSet = false
    // Moden-Gewichte: Zeilen cos1 sin1 cos2 sin2 cos3 sin3 Tiefe; Spalten wie der Merkmalsvektor.
    private static let modeW: [SIMD8<Double>] = [
        SIMD8(0.0, 0.0, 0.0, 0.8, 0.6, -0.6, 0.0, 0.6),
        SIMD8(0.8, 0.0, 0.7, 0.0, 0.0, -0.7, 0.0, 0.4),
        SIMD8(0.0, 1.0, -0.8, 0.0, 0.0, 0.3, 0.7, -0.4),
        SIMD8(0.7, 0.0, 0.0, -0.7, 0.6, 0.0, 0.5, 0.0),
        SIMD8(0.0, 0.0, 0.6, 0.8, 0.0, 0.0, -0.6, 0.5),
        SIMD8(-0.6, 0.6, 0.0, 0.0, 0.7, 0.5, 0.0, 0.0),
        SIMD8(0.5, -0.5, 0.6, 0.4, 0.0, -0.6, 0.4, 0.0)]

    // MARK: Artikulation (0.4.2)

    /// Feder-Schritt (halbimplizit, stabil bis dt = 1/30 bei ω ≤ 60).
    private static func spring(_ x: inout Double, _ v: inout Double, _ target: Double, _ w: Double, _ z: Double, _ dt: Double) {
        let h = dt / 2
        for _ in 0..<2 {
            v += (w * w * (target - x) - 2 * z * w * v) * h
            x += v * h
        }
        if !(x.isFinite && v.isFinite) { x = 0; v = 0 }
    }

    /// Klangfarbe -> Laut-Archetypen (Federn), Klang-Sektoren, Plosiv-Stöße. Gewichtet mit der Sprech-Aktivität: in Stille und
    /// Pausen kehrt alles in ~60 ms zur Ruhe zurück (die Figur atmet nur noch).
    private func articulate(_ dt: Double, L: Double, g: Double) {
        let ti = tIn
        let act = Self.smoothstep(0.06, 0.28, L) * (1 - 0.5 * whisperW)
        let actH = Self.smoothstep(0.02, 0.12, L)
        let darkT = act * ti.voiced * (1 - Self.smoothstep(0.12, 0.42, ti.centroid)) * (1 - 0.7 * ti.vowelOpen)
        let openT = act * ti.vowelOpen
        let brightT = act * max(ti.vowelBright * ti.voiced, Self.smoothstep(0.45, 0.75, ti.centroid) * (1 - ti.flatness))
        let hissT = actH * ti.flatness * Self.smoothstep(0.25, 0.70, ti.sibilance + 0.8 * ti.presence)
        let pitchT = act * ti.pitch
        let v0 = abs(artDarkV) + abs(artOpenV) + abs(artBrightV) + abs(artHissV)
        Self.spring(&artDark, &artDarkV, darkT, 36, 0.55, dt)
        Self.spring(&artOpen, &artOpenV, openT, 36, 0.55, dt)
        Self.spring(&artBright, &artBrightV, brightT, 38, 0.55, dt)
        Self.spring(&artHiss, &artHissV, hissT, 55, 0.75, dt)
        Self.spring(&artPitch, &artPitchV, pitchT, 22, 0.70, dt)
        artDark = min(1.3, max(-0.3, artDark)); artOpen = min(1.3, max(-0.3, artOpen))
        artBright = min(1.3, max(-0.3, artBright)); artHiss = min(1.3, max(-0.2, artHiss)); artPitch = min(1.2, max(-1.2, artPitch))
        // Geschwindigkeit der Lautwechsel (treibt den organischen Fluss): ~1 bei einem vollen Wechsel in 60 ms
        let sp = min(2, (v0 + abs(artDarkV) + abs(artOpenV) + abs(artBrightV) + abs(artHissV)) * 0.5 / 18)
        artSpeed += (sp - artSpeed) * kf(dt, 12)

        // Klang-Anatomie: Kern/Basis (Brust + F1 dunkel), Mitte (offener Vokal-Kern), Außen (F2 hell + Präsenz/Zischen)
        let raw = SIMD3(ti.chest + ti.lowMid, ti.openMid, ti.upperMid + ti.presence + 0.6 * ti.sibilance)
        let sum = raw.x + raw.y + raw.z
        var secT = SIMD3<Double>()
        if act > 0.25 && sum > 0.05 {
            let sn = raw / sum
            sectorAvg += (sn - sectorAvg) * kf(dt, 0.8)
            secT = (sn - sectorAvg) * act
        }
        sector += (secT - sector) * kf(dt, 30)
        sector = SIMD3(min(0.5, max(-0.5, sector.x)), min(0.5, max(-0.5, sector.y)), min(0.5, max(-0.5, sector.z)))
        if !(sector.x.isFinite && sector.y.isFinite && sector.z.isFinite && sectorAvg.x.isFinite) { sector = .zero; sectorAvg = SIMD3(repeating: 1.0 / 3) }

        // Klangfarben-Abweichung vom eigenen Klangmittel (nur bei Stimme nachgeführt), schnell geglättet.
        let feat = SIMD8<Double>(ti.centroid, ti.vowelOpen, ti.vowelBright, ti.sibilance, ti.flatness, ti.chest + ti.lowMid, ti.openMid, ti.upperMid + ti.presence)
        if act > 0.3 {
            if !featAvgSet { featAvg = feat; featAvgSet = true }
            featAvg += (feat - featAvg) * kf(dt, 1.4)
        }
        featDev += ((feat - featAvg) * act - featDev) * kf(dt, 60)
        featDevAvg += (featDev - featDevAvg) * kf(dt, 1.4)
        // Lautwechsel-Impuls: jeder Klangfarben-Sprung stößt die Sektor-Wölbungen an (nur normales Sprechen, Beeren zart).
        let dT = feat - prevFeat
        prevFeat = feat
        let tw = 3 * (1 - heat) * (1 - Self.smoothstep(0.50, 0.62, g)) * (style == .berryCluster ? 0.25 : 1)
        if tw > 0 {
            let mag = abs(dT[0]) + abs(dT[1]) + abs(dT[2]) + abs(dT[3]) + abs(dT[4])   // Merkmale je 0…1
            let secD = SIMD3(dT[5], dT[6], dT[7] + 0.6 * dT[3])
            for i in 0..<FreeBubbleUniforms.maxBalls {
                let sc = sectorOf(i)
                guard sc >= 0 else { continue }
                let sgn = secD[sc] >= 0 ? 1.0 : -0.5
                bulgeV[i] += tw * act * mag * sgn * (0.8 + 0.4 * jit[i].w)
            }
        }
        // Plosive / Silben-Anschläge: jeder echte Flux-Anstieg feuert sofort (Entprellung 40 ms nur gegen Doppeltreffer)
        let fx = ti.flux * actH
        fluxEnv += (fx - fluxEnv) * kf(dt, fx > fluxEnv ? 200 : 16)
        // (Flüstern: rauschender Dauerton hat selbst etwas Flux -> höhere Schwelle, nur echte Anschläge)
        if fx > 0.40 + 0.25 * whisperW && fx - fluxPrevIn > 0.08 && time - lastPlosive > 0.04 {
            plosive(strength: min(1, fx), high: ti.fluxHigh, g: g)
        }
        fluxPrevIn = fx
        Self.spring(&shock, &shockV, 0, 20, 0.42, dt)
        shock = min(0.9, max(-0.35, shock))
    }

    /// Ohne Klangfarbe: Artikulation klingt neutral aus.
    private func relaxArticulation(_ dt: Double) {
        Self.spring(&artDark, &artDarkV, 0, 30, 0.8, dt); Self.spring(&artOpen, &artOpenV, 0, 30, 0.8, dt)
        Self.spring(&artBright, &artBrightV, 0, 30, 0.8, dt); Self.spring(&artHiss, &artHissV, 0, 30, 0.8, dt)
        Self.spring(&artPitch, &artPitchV, 0, 20, 0.8, dt); Self.spring(&shock, &shockV, 0, 20, 0.6, dt)
        sector *= 1 - kf(dt, 12)
        fluxEnv *= 1 - kf(dt, 16)
        artSpeed *= 1 - kf(dt, 12)
    }

    /// Ein Plosiv/Anschlag: tiefer Anteil (B/D/P) -> Druck-Stoß vom Kern nach außen, hoher Anteil (T/K) -> Peitschen-Ausstoß
    /// der äußeren Spitzen/Arme; dazu Shader-Blitz und radiale Stoßwelle.
    private func plosive(strength s: Double, high hiRaw: Double, g: Double) {
        lastPlosive = time
        plosiveCount += 1
        let hi = min(1, max(0, hiRaw)), lowPart = s * (1 - hi), hiPart = s * hi
        plosiveStrength = s
        fluxPulse = max(fluxPulse, s)
        shockV += 9.0 * lowPart * (0.6 + 0.6 * g)
        let gain = P.kick * (0.55 + 1.1 * g) * (mood == .whisper ? 0.3 : 1)
        for i in 0..<FreeBubbleUniforms.maxBalls {
            let sec = sectorOf(i)
            if sec == 2 { bulgeV[i] += gain * (0.30 + 0.95 * hiPart) * (0.8 + 0.4 * jit[i].y) }
            else if sec == 0 { bulgeV[i] += gain * 0.55 * lowPart * (0.8 + 0.4 * jit[i].x) }
            else if sec == 1 { bulgeV[i] += gain * 0.30 * s * (0.8 + 0.4 * jit[i].z) }
        }
        if s > 0.85 && g > 0.40 && (style == .neonGel || style == .refraction) {
            let d = Int(rand() * 4) % 4
            if time >= dropUntil[d] { dropUntil[d] = time + 0.22 + 0.15 * rand() }
        }
    }

    /// Klang-Sektor einer Kugel: 0 Kern/Basis/untere Polster (Brust, F1 dunkel), 1 Mitte (mittlere Lappen/Beeren/innerer Kranz),
    /// 2 Außen (Spitzen, Arm-Enden, äußerer Kranz, Zacken), −1 neutral (Gesicht der Samt-Blume, Samt-Perle des Sterns).
    func sectorOf(_ i: Int) -> Int {
        switch style {
        case .berryCluster:
            return i >= 8 && i <= 13 ? 0 : i < 8 ? 1 : 2
        case .velvetStar:
            if i == Self.starFrontIndex { return -1 }
            if i < 4 { return 2 }
            if i == 5 || i == 6 { return 0 }
            if i >= 9 && i <= 16 { return (i - 9) % 2 == 0 ? 1 : 2 }
            return 1
        case .velvetFlower:
            if i == Self.flowerFaceIndex { return -1 }
            if i < 5 { return 1 }
            if i >= 6 && i <= 10 { return 1 }
            if i >= 11 && i <= 15 { return 2 }
            return 0
        default:   // Neon-Gel, Lichtbrechung: 4 Kern-Lappen, Arme (1. Glied Mitte, 2./3. Glied außen), Tropfen außen
            if i < 4 { return 0 }
            if i < 16 { return (i - 4) % 3 == 0 ? 1 : 2 }
            return 2
        }
    }

    // MARK: Silben-Stöße

    private func rand() -> Double {   // mulberry32 (wie im Prototyp)
        rng = rng &+ 0x6D2B_79F5
        var t = rng
        t = (t ^ (t >> 15)) &* (1 | t)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }

    /// Eine Silbe: 2–3 Kugeln entlang der Welle stülpen sich aus (Stärke wächst mit dem Gebilde), betonte Silben lösen bei
    /// lautem Sprechen einen Tropfen (Neon-Gel, Lichtbrechung).
    private func kick(strength s: Double, stress: Bool) {
        guard !kickOrder.isEmpty else { return }
        let g = max(0, growth)
        let count = stress ? 3 : 2
        let gain = P.kick * s * (0.55 + 1.3 * g) * (stress ? 1.45 : 1) * (mood == .whisper ? 0.3 : 1)
        for n in 0..<count {
            let i = kickOrder[kickCursor % kickOrder.count]
            kickCursor += 1 + Int(rand() * 2.2)
            bulgeV[i] += gain * (n == 0 ? 1 : 0.7) * (0.8 + 0.4 * jit[i].y)
        }
        if stress && g > 0.40 && (style == .neonGel || style == .refraction) {
            let d = Int(rand() * 4) % 4
            if time >= dropUntil[d] { dropUntil[d] = time + 0.32 + 0.30 * rand() }
        }
    }

    // MARK: Kugeln

    static let flowerFaceIndex = 5
    static let starFrontIndex = 4

    private func add(_ n: inout Int, _ c: SIMD3<Double>, _ r: SIMD3<Double>, _ slot: Int) {
        guard n < FreeBubbleUniforms.maxBalls else { return }
        let ok = c.x.isFinite && c.y.isFinite && c.z.isFinite && r.x.isFinite && r.y.isFinite && r.z.isFinite
        ballC[n] = ok ? c : .zero
        ballR[n] = ok ? SIMD3(max(0, r.x), max(0, r.y), max(0, r.z)) : .zero
        ballSlot[n] = slot; ballAx[n] = SIMD3(1, 0, 0); ballS[n] = 1; n += 1
    }

    /// Beeren-Cluster: 8 Ring-Beeren, 5 innere, 1 vordere (14) + 6 Wachstums-Beeren aus den Zwischenräumen.
    private func buildBerries(_ n: inout Int, ge: Double) {
        let wA = 0.012 + 0.27 * ge
        func ringWave(_ a0: Double, _ j: SIMD4<Double>) -> Double {
            0.62 * wsin(wave - a0 + j.y * 1.2) + 0.38 * wsin(wave * 0.61 + 2 * a0 + j.z * 6.28)
        }
        for i in 0..<8 {
            let a0 = Double(i) * .pi / 4 + 0.06, j = jit[i]
            let a = a0 + 0.10 * ge * fsin(flow * 0.9 + j.x * 6.28)
            let w = ringWave(a0, j)
            let d = 0.30 + 1.30 * ge * (0.84 + 0.32 * j.x) + wA * w + bulge[i]
            let z = -0.15 - 0.30 * ge + 0.08 * w * ge
            let r = 0.212 * (1 + 1.38 * ge) * (0.93 + 0.14 * j.w) * (1 + 0.07 * w * ge + 0.22 * max(0, bulge[i]))
            add(&n, SIMD3(d * sin(a), d * cos(a) * 0.98, z), SIMD3(r, r * 1.12, r * 1.08), i % 3)
        }
        for i in 0..<5 {
            let k = 8 + i, a0 = Double(i) * 2 * .pi / 5 + 0.54, j = jit[k]
            let w = ringWave(a0 + 0.4, j)
            let d = 0.15 + 0.64 * ge * (0.80 + 0.40 * j.x) + 0.5 * wA * w + bulge[k]
            let z = 0.20 + 0.26 * ge + 0.05 * fsin(flow + Double(i))
            let r = 0.21 * (1 + 1.25 * ge) * (0.94 + 0.12 * j.w) * (1 + 0.20 * max(0, bulge[k]))
            add(&n, SIMD3(d * sin(a0), d * cos(a0), z), SIMD3(r, r * 1.12, r * 1.07), k % 3)
        }
        let fr = 0.19 * (1 + 1.2 * ge) * (1 + 0.2 * max(0, bulge[13]))
        add(&n, SIMD3(0.01 + 0.16 * ge * fsin(flow * 0.8), 0.02 + 0.12 * ge * fcos(flow * 0.7), 0.32 + 0.36 * ge + 0.3 * bulge[13]),
            SIMD3(fr, fr * 1.25, fr * 1.12), 1)
        for (m, gap) in Self.berryGaps.enumerated() {
            let k = 14 + m, j = jit[k]
            let e = max(0, emerge[k])
            let a0 = (Double(gap) + 0.5) * .pi / 4 + 0.06 + 0.18 * (j.x - 0.5)
            let a = a0 + 0.12 * ge * fsin(flow * 1.1 + j.y * 6.28)
            let w = ringWave(a0, j)
            let ring = 0.30 + 1.30 * ge * 0.95
            let d = ring * (0.50 + 0.62 * e) + 0.38 * e * ge + wA * w + bulge[k]
            let z = (m % 2 == 0 ? -0.30 : 0.14) * (0.5 + ge) + 0.06 * w
            let r = 0.225 * (1 + 1.35 * ge) * (0.9 + 0.2 * j.w) * e * (1 + 0.2 * max(0, bulge[k]))
            add(&n, SIMD3(d * sin(a), d * cos(a), z), SIMD3(r, r * 1.1, r * 1.06), (m + 1) % 3)
        }
        // Im Ruhezustand liegen die prallen Beeren dicht beisammen. Beim Wachsen
        // öffnen sich die beiden Kränze und geben den neuen Beeren Platz.
        let rest = 1 - Self.smoothstep(0, 0.42, ge)
        for i in 0..<n {
            ballC[i].z *= 0.45  // Ring und Kern überlappen sich auch in der Tiefe.
            ballC[i].y *= 1 - 0.25 * rest  // Der ruhende Cluster ist etwas flacher.
            ballR[i] *= 1 + 0.16 * rest
        }
    }

    /// Neon-Gel / Lichtbrechung: 4 Kern-Lappen auf 3D-Bahnen, 4 fließende Arme (je 3 Glieder), 4 Tropfen. 2 der 4 Lappen
    /// (1 und 3) taumeln ab lautem Sprechen auf engen Bahnen (0,36 bzw. 0,42 des Bahnradius) um die Mitte: ein pulsierender, satt gefüllter
    /// flüssiger Kern, der auch beim Schreien nie aufreißt. Die beiden äußeren Lappen (0,8) bleiben mit ihm verschmolzen,
    /// Silben-Stöße lassen sie anschwellen statt wegzuschießen; die Arme greifen dafür entsprechend weiter aus.
    private func buildGel(_ n: inout Int, ge: Double) {
        let lr = 0.362 * (1 + 0.66 * ge) * coreS
        let oR = 0.07 + 0.95 * ge + 0.12 * thinkW
        let lobeSlots = [0, 1, 0, 2]
        for i in 0..<4 {
            let di = Double(i), ph = lobePh[i], tilt = 0.35 + di * 0.55, f = gelOrbit(i, ge), inner = i % 2 == 1
            let base = SIMD3(cos(ph), sin(ph) * cos(tilt), sin(ph) * sin(tilt))
            let wob = SIMD3(fsin(flow * 1.3 + 1.7 * di), fcos(flow * 1.1 + 2.3 * di), 0.6 * fsin(flow * 0.9 + di)) * ((inner ? 0.10 : 0.18) * ge)
            let think = thinkW * 0.06 * sin(time * 0.7 + tilt * 3)
            let p = base * oR * f * (1 + 0.25 * ge * wsin(wave + di * 1.57) + 0.30 * bulge[i]) + wob + SIMD3(think, 0, 0)
            lobePos[i] = p
            let r = lr * (inner ? 1 + (style == .neonGel ? 0.31 : 0.14) * ge : 1) * (1 + 0.26 * max(0, bulge[i]))
            add(&n, p, SIMD3(repeating: r), lobeSlots[i])
        }
        for i in 0..<4 {
            let di = Double(i), L = lobePos[i], j = jit[4 + i * 3]
            let dA = atan2(L.y, L.x) + 0.7 * fsin(flow * 0.7 + 1.7 * di)
            let el = 0.22 * fsin(flow * 0.55 + 2.1 * di)
            let dir = SIMD3(cos(dA) * cos(el), sin(dA) * cos(el), sin(el))
            let perp = SIMD3(-sin(dA), cos(dA), 0)
            let len = (0.36 + 1.32 * ge) * (0.74 + 0.26 * wsin(wave * 0.8 + 1.9 * di + j.x * 6.28)) + (1 - gelOrbit(i, ge)) * oR * 0.85
            var tip = L
            for s in 0..<3 {
                let k = 4 + i * 3 + s
                let e = max(0, emerge[k])
                let f = Double(s + 1) / 3
                let curl = perp * (sin(.pi * f) * 0.28 * ge * fsin(flow * 1.2 + di * 2.0))
                let p = L + dir * ((len + bulge[k]) * f * e) + curl
                let r = lr * (0.88 - 0.16 * Double(s)) * e * (1 + 0.2 * max(0, bulge[k]))
                add(&n, p, SIMD3(repeating: r), (i + s + 2) % 5)
                if e > 0.02 { tip = p }
            }
            lobeTip[i] = (tip, dir)
        }
        for d in 0..<4 {
            let k = 16 + d
            let e = max(0, emerge[k]), (tip, dir) = lobeTip[d]
            let out = max(0, drop[d])
            // Abstand zur Armspitze wächst mit dem Auftauchen (bei e = 1 wie bisher): ein Tropfen quillt aus der Spitze,
            // statt als winziger abgelöster Punkt vor ihr zu erscheinen (1 Teil auch beim Verweilen um lautes Sprechen).
            let p = tip + (dir * ((0.10 + 0.60 * out) * (0.5 + 0.5 * ge)) + SIMD3(0, 0.05 * out, 0)) * min(1, e)
            let r = lr * (0.50 - 0.10 * out) * e
            add(&n, p, SIMD3(repeating: r), (d + 3) % 5)
        }
    }
    /// Bahnradius-Faktor der 4 Kern-Lappen (Neon-Gel, Lichtbrechung): 1 und 3 bilden den flüssigen Kern (0,36 / 0,42),
    /// 0 und 2 die Flügel (0,80). Beim Sprechen kreisen noch alle weit, ab lautem Sprechen sammelt sich der Kern.
    private func gelOrbit(_ i: Int, _ ge: Double) -> Double {
        let t = FreeBubbleSim.smoothstep(0.30, 0.80, ge)
        return 1 - (1 - [0.80, 0.36, 0.80, 0.42][i]) * t
    }
    private var lobeTip = [(SIMD3<Double>, SIMD3<Double>)](repeating: (.zero, SIMD3(1, 0, 0)), count: 4)
    private var scratchP = [SIMD3<Double>](repeating: .zero, count: 5)
    private var scratchD = [Double](repeating: 0, count: 5), scratchA = [Double](repeating: 0, count: 5)
    private static let berryGaps = [0, 1, 3, 4, 5, 7]
    /// Samt-Stern: Zacken aus Prototyp 2 (x, y, z, Halbachse).
    private static let starCorners: [(Double, Double, Double, Double)] = [(-0.49, 0.48, -0.01, 0.47), (0.48, 0.46, -0.08, 0.46),
                                                                         (-0.50, -0.45, 0.02, 0.48), (0.45, -0.48, 0.00, 0.47)]

    /// Samt-Stern: 7 Stern-Lappen + 2 hintere Lappen, je Zacke 2 Arm-Glieder, 3 samtige Zwischen-Lappen.
    private func buildStar(_ n: inout Int, ge: Double) {
        for i in 0..<4 {
            let c = Self.starCorners[i], j = jit[i], di = Double(i)
            let len = (c.0 * c.0 + c.1 * c.1).squareRoot()
            let u = SIMD2(c.0 / len, c.1 / len)
            let stretch = 0.30 * ge * wsin(wave + di * .pi / 2 + j.x * 2)
            let d = 0.28 + 1.12 * ge * (0.85 + 0.30 * j.y) + stretch + bulge[i]
            let z = c.2 + 0.25 * ge * fsin(flow * 0.8 + di * 1.6)
            let r = 0.285 * (1 + 0.95 * ge) * c.3 / 0.47 * (1 + 0.2 * max(0, bulge[i]))
            scratchP[i] = SIMD3(u.x * d, u.y * d, z); scratchD[i] = r
            add(&n, scratchP[i], SIMD3(r, r * 1.02, r), i % 3)
        }
        let fr = 0.24 * (1 + 1.05 * ge) * (1 + 0.15 * max(0, bulge[4]))
        add(&n, SIMD3(0, 0.02, 0.28 + 0.36 * ge), SIMD3(fr, fr * 1.01, fr), 1)
        // Kern-Polster: zentriert hinter der Samt-Perle (leicht atmend), überlappen sich und die 4 Zacken -> Mitte bleibt zu
        let br = 0.33 * (1 + 1.25 * ge) * (1 + 0.15 * max(0, bulge[5]))
        add(&n, SIMD3(0.03 * ge * fsin(flow * 0.6), 0.02 * ge * fcos(flow * 0.5), -0.16 - 0.30 * ge), SIMD3(br, br * 1.03, br * 0.84), 2)
        let tr = 0.24 * (1 + 1.3 * ge) * (1 + 0.2 * max(0, bulge[6]))
        add(&n, SIMD3(-0.02, -0.04 - 0.10 * ge, -0.12 - 0.22 * ge), SIMD3(tr, tr * 0.98, tr * 1.05), 0)
        for m in 0..<2 {   // hintere Lappen oben/unten: wachsen mit dem Gebilde, bleiben mit dem Kern verbunden
            let a = (m == 0 ? 0.12 : 3.26) + 0.08 * sin(motion + Double(m)) + 0.25 * ge * fsin(flow * 0.6 + Double(m) * 2)
            let d = 0.12 + 0.95 * ge + 0.35 * bulge[7 + m]
            let r = 0.21 * (1 + 1.5 * ge)
            add(&n, SIMD3(sin(a) * d, cos(a) * d, -0.18 - 0.15 * ge), SIMD3(r, r * 0.97, r), 1)
        }
        for i in 0..<4 {   // Arm-Glieder: volle Brücke zur Mitte + weich verlaufende, kräftige Spitze dicht am Zacken
            let di = Double(i), c = scratchP[i]
            let u = simd_normalize(SIMD3(c.x, c.y, 0.25 * fsin(flow + di)) + SIMD3(1e-6, 0, 0))
            let armLen = (0.30 + 1.10 * ge) * (0.70 + 0.30 * wsin(wave * 0.9 + di * 1.7 + 0.8))
            let kb = 9 + i * 2, eb = max(0, emerge[kb])
            let rb = scratchD[i] * 0.95 * eb
            let bridge = c * (0.52 + 0.06 * fsin(flow * 1.3 + di)) + SIMD3(0, 0, 0.10 * ge) + u * (0.5 * bulge[kb])
            add(&n, bridge, SIMD3(rb, rb, rb * 0.95), i % 3)
            let kt = kb + 1, et = max(0, emerge[kt])
            let tip = c + u * ((scratchD[i] * 0.30 + (armLen + 0.6 * bulge[kt]) * 0.50) * et)
            let rt = scratchD[i] * (0.80 + 0.06 * wsin(wave * 1.1 + di * 2.3)) * et
            add(&n, tip, SIMD3(rt, rt, rt * 0.95), (i + 1) % 3)
        }
        for m in 0..<3 {   // samtige Lappen zwischen und hinter den Zacken: quellen aus dem Kern heraus
            let k = 17 + m, e = max(0, emerge[k]), dm = Double(m)
            let a = dm * 2 * .pi / 3 + 0.25 + 0.35 * fsin(flow * 0.5 + dm)
            let d = (0.14 + 1.25 * ge) * min(1, e) + 0.6 * bulge[k]
            let r = 0.29 * (1 + 1.15 * ge) * e
            add(&n, SIMD3(cos(a) * d, sin(a) * d, -0.28 - 0.10 * ge), SIMD3(r, r, r * 0.9), (m + 1) % 3)
        }
    }

    /// Samt-Blume (0.4.1): innerer Kranz aus 5 prallen Blättern dicht ums Gesicht (wiegt und wird voller, reißt nie auf),
    /// Gesicht immer vorn, 2. Kranz aus 10 Blüten (5 zwischen, 5 hinter den inneren Blättern), Blütenboden-Polster hinter dem
    /// Gesicht und 3 tiefere Blätter. Neue Blüten tauchen immer im verdeckten Inneren auf und wandern mit wachsendem Radius
    /// nach außen: so entstehen weder Löcher um das Gesicht noch abgelöste Tropfen.
    private func buildFlower(_ n: inout Int, ge: Double) {
        for i in 0..<5 {   // innerer Kranz: Abstand wächst wenig, Radius kräftig -> bleibt überlappend
            let di = Double(i), j = jit[i]
            let a = di * 2 * .pi / 5 - 0.085 + 0.06 * ge * fsin(flow * 1.1 + di * 1.3)
            let d = 0.235 + 0.62 * ge * (0.93 + 0.14 * j.x) + 0.06 * ge * wsin(wave + di * 1.257 + j.y * 2) + 0.22 * bulge[i]
            let z = -0.06 - 0.10 * ge + 0.04 * cos(a * 2)
            let r = 0.30 * (1 + 1.90 * ge) * (1 + 0.22 * max(0, bulge[i]))
            scratchD[i] = d; scratchA[i] = a
            // flach in z (Samt-Polster): voller Umriss, aber das Gesicht bleibt vorn rund und unverdeckt
            add(&n, SIMD3(d * sin(a), d * cos(a), z), SIMD3(r * 0.985, r * 1.02, r * (0.95 - 0.33 * min(1, ge * 1.5))), i % 3)
        }
        // Gesicht: immer vorn und frei (alle anderen Kugeln liegen dahinter)
        let fr = 0.27 * (1 + 0.58 * ge)
        add(&n, SIMD3(0, 0.034 * (1 + ge), 0.25 + 0.24 * ge), SIMD3(fr, fr * 1.034, fr * 1.015), 0)
        // 2. Kranz: 10 Blütenblätter im 36°-Takt (6..<11 zwischen den inneren Blättern, 11..<16 hinter deren Spitzen),
        // phasenversetzt und asymmetrisch atmend; zwischen ihnen bleiben am Rand weiche Kerben (Dahlien-Kontur)
        for m in 0..<10 {
            let k = 6 + m, i = m % 5, tipRow = m >= 5, j = jit[k], di = Double(i)
            let e = max(0, emerge[k]), es = min(1, e)
            let a = scratchA[i] + (tipRow ? 0.10 * wsin(wave * 0.7 + di * 2.1 + j.x * 3) : .pi / 5 + 0.09 * fsin(flow + di * 1.7))
            let dT = (0.28 + 1.62 * ge) * (0.94 + 0.12 * j.x) + 0.20 * ge * wsin(wave * 0.85 + Double(m) * 1.3 + j.y * 3)
            let dS = 0.45 * scratchD[i]   // Start im verdeckten Inneren
            let d = dS + (dT - dS) * es + 0.12 * (e - es) + 0.35 * bulge[k]
            let r = (0.24 + 0.27 * ge) * es * (1 + 0.20 * max(0, bulge[k]))
            let z = tipRow ? -0.08 - 0.02 * ge : -0.10 - 0.04 * ge
            add(&n, SIMD3(d * sin(a), d * cos(a), z), SIMD3(r, r * 1.04, r * 0.92), (i + (tipRow ? 2 : 1)) % 3)
        }
        // Blütenboden: solides Polster hinter dem Gesicht (hält die Mitte immer geschlossen)
        let br = 0.32 + 0.75 * ge
        add(&n, SIMD3(0.02 * fsin(flow * 0.7), 0.03, -0.42 - 0.10 * ge), SIMD3(br, br * 1.02, br * 0.80), 1)
        for m in 0..<3 {   // tiefere Blätter: wandern langsam hinter dem Kranz herum und füllen den Ring von hinten
            let k = 17 + m, e = min(1, max(0, emerge[k])), dm = Double(m), j = jit[k]
            let a = dm * 2 * .pi / 3 + 0.6 + flow * 0.22
            let d = (0.45 + 0.95 * ge) * (0.5 + 0.5 * e) + 0.12 * ge * wsin(wave * 0.8 + dm * 2.2 + j.x * 3) + 0.3 * bulge[k]
            let r = (0.22 + 0.45 * ge) * e
            add(&n, SIMD3(d * sin(a), d * cos(a), -0.40 - 0.10 * ge), SIMD3(r, r, r * 0.90), m % 3)
        }
    }

    /// Laut-Signatur der Form (0.4.2), für alle Stile über die Klang-Sektoren und die Lage jeder Kugel (Außenanteil):
    /// - dunkel (U/O/M/N): kompakter, runder, bauchiger, Schwerpunkt sinkt, Kern/Basis schwellen satt an, weichere Verschmelzung
    /// - offen (A/Ä): breit nach außen aufgespannt, mittlere Lappen/Beeren/innerer Kranz entfalten sich (quer gestreckt)
    /// - hell (I/E/Ü): schlank, gespannt, spitz nach oben/außen: äußere Kugeln entlang ihrer Strahlrichtung gestreckt,
    ///   schärfere Verschmelzung (klare Spitzen statt runder Masse), Schwerpunkt hebt sich
    /// - Zischen (S/Sch/F): äußere Kugeln vibrieren fein-nervös, Verschmelzung zieht knackig an (Kräuseln im Shader)
    /// - Druck-Stoß (tiefe Plosive): radialer Puls vom Kern nach außen; Intonation: steigend hebt und streckt oben
    /// - Klang-Anatomie: je Sektor schwillt, was gerade klingt (Abweichung vom eigenen Mittel), der Rest gibt nach
    /// Liefert den Faktor für die Verschmelzung (smin-k).
    private func shapeArticulation(_ n: Int, ge: Double) -> Double {
        let d = artDark, o = artOpen, b = artBright, h = max(0, artHiss), p = artPitch, sh = shock
        let berries = style == .berryCluster
        guard berries || abs(d) + abs(o) + abs(b) + h + abs(p) + abs(sh) + abs(sector.x) + abs(sector.y) + abs(sector.z) > 1e-4 else { return 1 }
        var rm = 1e-6
        for i in 0..<n where ballR[i].max() > 0 { rm = max(rm, simd_length(SIMD2(ballC[i].x, ballC[i].y))) }
        // Verschmelzung: dunkel weicher/voller, hell und Zischen schärfer/definierter (Untergrenze hält die Figur verbunden)
        // (Samt-Stern/-Blume müssen lochfrei bleiben -> engere Untergrenze.)
        let kFloor = berries ? 1.0 : (style == .velvetStar || style == .velvetFlower ? 0.92 : 0.72)
        let kArt = min(1.40, max(kFloor, (1 + 0.32 * d) * (1 - 0.24 * max(0, b)) * (1 - 0.18 * h)))
        let blend0 = P.k * (0.62 + 0.38 * min(1, ge * 1.6))
        let extA = feretProxy(n)
        let lift = 0.20 + 0.45 * min(1, ge)          // Hub-Maß (Welt) für Schwerpunkt-Verschiebungen
        let hg = h * (0.25 + 0.75 * Self.smoothstep(0.05, 0.45, ge))   // Zischen wirkt bei kleiner Figur (Flüstern) zart
        let gel = style == .neonGel || style == .refraction
        var outer = [Double](repeating: 0, count: n)
        // 1) Form (Proportionen, Sektoren, Schwerpunkt, Streckung) – Größe bleibt Sache der Lautstärke
        for i in 0..<n {
            let sec = sectorOf(i)
            var c = ballC[i], r = ballR[i]
            if sec < 0 {   // Gesicht / Samt-Perle: bleibt rund und vorn, folgt nur dem Schwerpunkt
                c.y += lift * (-0.10 * d + 0.08 * b + 0.10 * p)
                ballC[i] = c
                continue
            }
            let rad = simd_length(SIMD2(c.x, c.y))
            let oi = Self.smoothstep(0.12, 0.95, rad / rm)
            outer[i] = oi
            // Klang-Anatomie: der klingende Sektor schwillt und drängt nach außen, die anderen geben nach
            let drv = sector[sec] * (0.35 + 0.65 * Self.smoothstep(0.05, 0.45, ge))   // kleine Figur (Flüstern): zarter
            r *= 1 + (drv > 0 ? 0.38 : 0.16) * drv          // Nachgeben schwächer als Anschwellen: Verband bleibt geschlossen
            c.x *= 1 + 0.22 * drv * oi; c.y *= 1 + 0.22 * drv * oi
            // Dunkel: kompakt, rund, bauchig, Schwerpunkt sinkt, Kern/Basis satt
            let dk = 1 - 0.16 * d * oi
            c.x *= dk; c.y *= dk
            c.y -= lift * 0.12 * d
            r *= 1 + d * (sec == 0 ? 0.24 : 0.12)
            r.x *= 1 + 0.07 * d; r.z *= 1 + 0.07 * d
            // Offen: breit aufgespannt, flacher
            let ow = style == .velvetFlower ? 0.38 : (berries ? 0.22 : 0.30)   // Samt-Blume: Blütenkranz geht beim A weit auf
            c.x *= 1 + ow * o * oi
            c.y *= 1 - 0.14 * o * oi
            if sec == 1 { r *= 1 + 0.14 * o }
            r.x *= 1 + 0.10 * o
            // Hell: schlank, nach oben/außen, Spitzen
            let br = 1 + 0.14 * b * oi
            c.x *= 1 + 0.04 * b * oi; c.y *= br
            c.y += lift * 0.09 * b
            r.x *= 1 - (berries ? 0.04 : 0.08) * b
            // Intonation: steigend hebt und streckt oben, fallend setzt sich
            c.y += lift * 0.10 * p
            if c.y > 0 { c.y *= 1 + 0.10 * p }
            // Streckachse: außen hell -> entlang des Strahls (spitz), Mitte offen -> quer (breit)
            var ax = SIMD3<Double>(1, 0, 0), st = 1.0
            if sec == 2 {
                let len = simd_length(c)
                ax = len > 1e-6 ? c / len : SIMD3(0, 1, 0)
                st = 1 + (gel ? 0.55 : 0.70) * max(0, b) * (0.35 + 0.65 * oi) + 0.18 * hg
                r *= 1 - 0.08 * max(0, b) * oi
            } else if sec == 1 && o > 0.02 {
                ax = SIMD3(1, 0, 0)
                st = 1 + 0.30 * max(0, o)
            }
            // Klangfarben-Moden: glatte Winkel-Verformung (Moden 1–3) + Tiefe aus der Klangabweichung; nur bis normal laut,
            // innen gedämpft und begrenzt, damit Topologie und Größenbänder unverändert bleiben (Beeren zart).
            let ma = 0.4 * (style == .berryCluster ? 0.2 : 1) * (1 - heat) * (1 - Self.smoothstep(0.50, 0.62, max(0, growth)))
            if ma > 0 {
                let dv = featDev - featDevAvg, th = atan2(c.y, c.x)
                var f = 0.0
                for m in 0..<3 {
                    let a = (Self.modeW[2 * m] * dv).sum(), b = (Self.modeW[2 * m + 1] * dv).sum()
                    f += (a * cos(Double(m + 1) * th) + b * sin(Double(m + 1) * th)) / Double(m + 1).squareRoot()
                }
                let wo = 0.35 + 0.65 * oi
                let fr = 1 + min(0.16, max(-0.16, ma * f)) * wo
                c.x *= fr; c.y *= fr
                c.z += 0.5 * ma * (Self.modeW[6] * dv).sum() * simd_length(SIMD2(c.x, c.y))
            }
            if berries && (8...13).contains(i) { r = simd_max(r, ballR[i]) }
            ballAx[i] = ax; ballS[i] = min(2.2, max(1, st))
            let ok = c.x.isFinite && c.y.isFinite && c.z.isFinite && r.x.isFinite && r.y.isFinite && r.z.isFinite
            ballC[i] = ok ? c : ballC[i]
            ballR[i] = ok ? SIMD3(max(0, r.x), max(0, r.y), max(0, r.z)) : ballR[i]
        }
        if berries { keepBerriesAttached(n) }
        if style == .velvetFlower { keepPetalsAttached(n) }   // vor der Größen-Angleichung: Lautstärke = Größe bleibt exakt
        // 2) Größe zurück auf die Lautstärke-Stufe (Feret-Ersatz in der Bildebene inkl. Verschmelzungs-Saum):
        //    Lautstärke = Größe, Klang = Form
        let extB = feretProxy(n) + 0.5 * blend0 * (kArt - 1)
        if extA > 1e-6 && extB > 1e-6 {
            let f = pow(extA / extB, 1.0)
            if f.isFinite { for i in 0..<n { ballC[i] *= f; ballR[i] *= f } }
        }
        // 3) Ereignisse obendrauf: Druck-Stoß vom Kern nach außen, Zisch-Vibrieren der äußeren Kugeln
        for i in 0..<n where sectorOf(i) >= 0 {
            let oi = outer[i]
            var c = ballC[i]
            let sk = 1 + 0.13 * sh * (0.35 + 0.65 * oi)
            c.x *= sk; c.y *= sk; c.z *= 1 + 0.08 * sh
            if sectorOf(i) == 0 { ballR[i] *= 1 + 0.10 * max(0, sh) }
            if hg > 0.01 && oi > 0.45 {
                let ph = hissPhase + jit[i].x * 6.283
                let amp: Double = 0.020 * hg * (0.55 + ge) * oi
                let vib = SIMD3<Double>(sin(ph + 1.3), sin(ph * 1.25 + 0.4), 0.6 * sin(ph * 0.75 + 2.1))
                c += vib * amp
            }
            if c.x.isFinite && c.y.isFinite && c.z.isFinite { ballC[i] = c }
        }
        if berries { keepBerriesAttached(n) }
        if style == .velvetFlower { keepPetalsAttached(n) }   // nach Druck-Stoß/Zischen noch einmal (idempotent)
        return kArt
    }

    /// Die Ring- und Kernbeeren rücken gemeinsam nur so weit ein, bis benachbarte
    /// Querschnitte überlappen. Neue Beeren wachsen aus der Mitte ihres festen Ringpaares.
    private func keepBerriesAttached(_ n: Int) {
        let maxSpacing = 0.80
        func radius(_ i: Int) -> Double { min(ballR[i].x, ballR[i].y) }
        func xy(_ i: Int) -> SIMD2<Double> { SIMD2(ballC[i].x, ballC[i].y) }
        var scale = 1.0
        func bind(_ i: Int, _ j: Int) {
            let d = simd_distance(xy(i), xy(j))
            if d > 0 { scale = min(scale, maxSpacing * (radius(i) + radius(j)) / d) }
        }
        for i in 0..<5 {
            bind(8 + i, 13)
            bind(8 + i, 8 + (i + 1) % 5)
        }
        // Feste Nachbarschaft des Achterrings zum um 0,48 rad gedrehten inneren Fünferring.
        let coreForRing = [8, 8, 9, 9, 10, 11, 11, 12]
        for (i, core) in coreForRing.enumerated() {
            bind(i, (i + 1) % 8)
            bind(i, core)
        }
        let center = xy(13)
        for i in 0..<n {
            let p = center + (xy(i) - center) * scale
            ballC[i].x = p.x; ballC[i].y = p.y
        }
        for (m, left) in Self.berryGaps.enumerated() {
            let i = 14 + m, right = (left + 1) % 8
            let mid = (xy(left) + xy(right)) * 0.5
            let delta = xy(i) - mid
            let room = maxSpacing * (radius(i) + min(radius(left), radius(right))) - simd_distance(mid, xy(left))
            let p = mid + delta * min(1, max(0, room) / max(1e-9, simd_length(delta)))
            ballC[i].x = p.x; ballC[i].y = p.y
        }
    }

    /// Samt-Blume: Sektor-Wölbung (Offen bis +38 %), Klangfarben-Moden (±16 %) und Druck-Stoß (+13 %) können ein äußeres
    /// Blütenblatt so weit nach außen tragen, dass zwischen ihm und dem Blütenkörper (innerer Kranz 0–4, Blütenboden 16) eine
    /// Lücke entsteht und es als eigene Fläche abreißt. Jedes sichtbare äußere Blatt wird daher glatt (tanh, stetig, ab 0,89 der
    /// Radiensumme weich einsetzend, Obergrenze 0,95) an den nächsten Körperball herangeführt: Der Abstand der Mittelpunkte
    /// bleibt höchstens 0,95 × (Blattradius + Körperradius), die Verschmelzung (smin) hält es dann sicher in einer Fläche.
    /// Liegt das Blatt ohnehin nahe genug (Normalfall, Median 0,86), bleibt die Form unverändert.
    private func keepPetalsAttached(_ n: Int) {
        guard n > 6 else { return }
        let body = [0, 1, 2, 3, 4, 16]
        let limit = 0.95, knee = 0.94 * limit, span = limit - knee
        for i in 6..<n where i != 16 && min(ballR[i].x, ballR[i].y) > 1e-3 {
            let rp = min(ballR[i].x, ballR[i].y)
            var best = Double.infinity, bj = -1
            for b in body where b < n && min(ballR[b].x, ballR[b].y) > 1e-3 {
                let q = simd_length(ballC[i] - ballC[b]) / (rp + min(ballR[b].x, ballR[b].y))
                if q < best { best = q; bj = b }
            }
            guard bj >= 0, best.isFinite, best > knee else { continue }
            let q2 = knee + span * tanh((best - knee) / span)
            let c = ballC[bj] + (ballC[i] - ballC[bj]) * (q2 / best)
            if c.x.isFinite && c.y.isFinite && c.z.isFinite { ballC[i] = c }
        }
    }

    /// Größte Ausdehnung der Kugeln in der Bildebene (Paar-Abstand + beide Radien inkl. Streckung) – Ersatz für den Feret-Durchmesser.
    private func feretProxy(_ n: Int) -> Double {
        var best = 0.0
        func rxy(_ i: Int) -> Double { max(ballR[i].x, ballR[i].y) * ballS[i] }
        for i in 0..<n where ballR[i].max() > 0 {
            let ri = rxy(i)
            best = max(best, 2 * ri)
            for j in (i + 1)..<max(i + 1, n) where ballR[j].max() > 0 {
                let dx = ballC[i].x - ballC[j].x, dy = ballC[i].y - ballC[j].y
                best = max(best, (dx * dx + dy * dy).squareRoot() + ri + rxy(j))
            }
        }
        return best
    }

    private func rebuildBalls() {
        if let f = flat {   // flache Stile haben keine Kugeln; `bound` nur für Diagnose
            ballCount = 0
            bound = presence > 0 ? f.extentPoints / basePointsPerUnit * presence : 0
            return
        }
        var n = 0
        let g = max(0, growth)
        // Wachstumskurve je Stil (gleiche Stufen-Größen trotz unterschiedlicher Formen): Beeren 0,85, Blume 0,74, Gel 0,85, Stern 1,0
        let curve = style == .berryCluster ? 0.85 : style == .velvetStar ? 1.0 : style == .velvetFlower ? 0.74 : 0.85
        let ge = pow(min(1.15, g), curve)
        let pop = presence * presence * (3 - 2 * presence)
        switch style {
        case .berryCluster: buildBerries(&n, ge: ge)
        case .velvetStar: buildStar(&n, ge: ge)
        case .velvetFlower: buildFlower(&n, ge: ge)
        default: buildGel(&n, ge: ge)
        }
        let kArt = shapeArticulation(n, ge: ge)
        if style == .velvetStar || style == .berryCluster || style == .velvetFlower {
            // Ganze Figur: leichtes Wiegen/Nicken (Rotation ändert keine Ausdehnung), Wippen mit der Stimme.
            let kd = style == .velvetStar ? 0.0 : style == .berryCluster ? 1.0 : 3.0
            let t = time
            let yaw = (kd == 3 ? 0.025 : 0.075) * sin(motion * 0.81 + kd) + (kd == 0 ? -0.11 : 0) + 0.22 * thinkW * sin(t * 0.9)
            let roll = 0.035 * sin(motion * 0.93 + kd) + thinkW * 0.045 * sin(t * 1.3) + heat * 0.038 * sin(t * 9)
            let nod = 0.037 * cos(motion * 0.78 + kd) - 0.12 * artPitch   // steigende Stimme richtet nach oben/vorn auf
            let bob = 0.025 * sin(t * 1.37 + kd) + 0.021 * voice * cos(motion * 3.1)
            let cr = cos(roll), sr = sin(roll), cy = cos(yaw), sy = sin(yaw), cn = cos(nod), sn = sin(nod)
            func rot(_ c: SIMD3<Double>) -> SIMD3<Double> {
                let xx = c.x * cy + c.z * sy
                var zz = c.z * cy - c.x * sy
                let yy = c.y * cn - zz * sn
                zz = zz * cn + c.y * sn
                return SIMD3(xx * cr - yy * sr, xx * sr + yy * cr, zz)
            }
            for i in 0..<n {
                ballC[i] = rot(ballC[i]) + SIMD3(0, bob, 0)
                if ballS[i] > 1 { ballAx[i] = rot(ballAx[i]) }   // Streckachse dreht mit
            }
        }
        let jv = SIMD3(jelly.x, jelly.y, 0)
        for i in 0..<n {
            let lag = 0.35 + 0.65 * min(1, simd_length(SIMD2(ballC[i].x, ballC[i].y)) / 1.2)
            ballC[i] += jv * lag
        }
        blend = P.k * (0.62 + 0.38 * min(1, ge * 1.6)) * (style == .velvetStar || style == .berryCluster || style == .velvetFlower ? 1 + 0.25 * heat : 1) * kArt
        // Rand-Weichstopp je Kugel: was über ~80 % der Grenze hinausgreift, wird weich (tanh) nach innen geführt – die
        // Form bleibt erhalten, nichts wird zur Kugel gequetscht. Die Grenzkugel sichert 0 abgeschnittene Randpixel.
        // Puffer: polynomiales smin wölbt höchstens k/4 je Verschmelzung (0,3 k, Gel-Stile mit vielen Armen 0,4 k), Kräuseln,
        // Kantenglättung. Der Freistiltest
        // prüft je Frame, dass die Silhouette die Grenzkugel nie anschneidet.
        // (0.4.2: weichere Verschmelzung dunkler Laute stapelt sich am Rand stärker -> Reserve wächst mit kArt.)
        let pad = blend * (style == .neonGel || style == .refraction ? 0.40 : 0.30) * max(1, kArt) + ripple + shockAmp + 0.025
        let limit = boundLimit - pad - 0.004
        let knee = limit * 0.84, span = limit - knee
        kneeBalls = 0
        for i in 0..<n where ballR[i].max() > 0 {
            let rr = ballR[i].max() * ballS[i], dl = simd_length(ballC[i]), ext = dl + rr
            guard ext > knee else { continue }
            kneeBalls += 1
            let e2 = knee + span * tanh((ext - knee) / span)
            if rr >= e2 { ballR[i] *= e2 / rr; ballC[i] = .zero; continue }
            if dl > 1e-9 { ballC[i] *= (e2 - rr) / dl }
        }
        func measure() -> Double {
            var b = 0.0
            for i in 0..<n where ballR[i].max() > 0 { b = max(b, simd_length(ballC[i]) + ballR[i].max() * ballS[i]) }
            return b + pad
        }
        var b = measure()
        squeezed = false
        if b > boundLimit {   // Not-Sicherung (sollte nach dem Weichstopp nie greifen)
            squeezed = true
            let f = boundLimit / b * 0.995
            for i in 0..<n { ballC[i] *= f; ballR[i] *= f }
            b = measure()
        }
        // Ein-/Ausblenden: Figur wächst aus der Mitte (Präsenz 0 = nichts zu zeichnen)
        if pop < 1 { for i in 0..<n { ballC[i] *= pop; ballR[i] *= pop } }
        ballCount = n
        bound = min(boundLimit, presence > 0 ? b * max(pop, 0.001) + (1 - pop) * pad : 0)
    }

    // MARK: Packen

    /// Lidschlag 0..1 (periodisch, deterministisch); beim Schreien weit offen.
    var blink: Double {
        let b = abs((time + 0.28).truncatingRemainder(dividingBy: 4.85) - 0.14)
        return min(1, max(0, 1 - b / 0.118)) * (1 - heat)
    }

    /// Uniforms der flachen Stile (Bedeutung von `pixelScale` und `center` wie unten).
    func flatUniforms(pixelScale: Double, center: (x: Double, y: Double)) -> FlatUniforms {
        let ppp = size.scale * (pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1)
        let lag = SIMD2(jelly.x, -jelly.y) * 75   // Welt (y nach oben) -> Punkte (y nach unten)
        return (flat ?? FlatMotif(style: style)).uniforms(center: center, pixelsPerPoint: ppp, presence: presence, lag: lag, crossAlpha: micWarningCrossAlpha)
    }

    /// Flache Stile: liegt der Punkt (Panel-Punkte ab Figurmitte, y nach unten) auf der sichtbaren Gestalt?
    func flatHits(x: Double, y: Double) -> Bool {
        flat != nil && flatUniforms(pixelScale: 1, center: (0, 0)).covers(style, x: x, y: y)
    }

    /// Uniforms für den Shader. `pixelScale` = Pixel je Punkt (Retina 2). `center` = Figurmitte in Zielpixeln (Ursprung oben links).
    func uniforms(colorIndex: Int, customColor: CustomBubbleColor?, pixelScale: Double, center: (x: Double, y: Double),
                  targetSize: (w: Double, h: Double), backdrop: RenderBackdrop?) -> FreeBubbleUniforms {
        var u = FreeBubbleUniforms()
        let pal = FreeBubblePalette.colors(colorIndex: colorIndex, customColor: customColor, style: style)
        withUnsafeMutableBytes(of: &u.palette) { raw in for i in 0..<pal.count { raw.bindMemory(to: FreeVec4.self)[i] = pal[i] } }
        let labs = pal.map { c -> FreeVec4 in
            let l = FreeBubblePalette.oklab(fromLinear: SIMD3(Double(c.x), Double(c.y), Double(c.z)))
            return FreeVec4(Float(l.x), Float(l.y), Float(l.z), c.w)
        }
        for i in 0..<ballCount {
            let c = ballC[i], r = ballR[i]
            FreeBubbleUniforms.set(&u.balls, i, FreeVec4(Float(c.x), Float(c.y), Float(c.z), Float(r.max())))
            FreeBubbleUniforms.set(&u.radii, i, FreeVec4(Float(max(r.x, 1e-4)), Float(max(r.y, 1e-4)), Float(max(r.z, 1e-4)), Float(i)))
            FreeBubbleUniforms.set(&u.colors, i, labs[ballSlot[i] % labs.count])
            let ax = ballAx[i], st = ballS[i]
            FreeBubbleUniforms.set(&u.axes, i, st > 1.0005 ? FreeVec4(Float(ax.x), Float(ax.y), Float(ax.z), Float(st)) : FreeVec4(1, 0, 0, 1))
        }
        let ppu = pointsPerUnit * (pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1)
        u.view = FreeVec4(Float(center.x), Float(center.y), Float(ppu), Float(time))
        u.shape = FreeVec4(Float(blend), Float(P.sharp), Float(ripple), Float(bound))
        u.mood = FreeVec4(Float(heat), Float(min(1, env)), Float(min(1, high)), Float(presence))
        let hasFace = style == .velvetFlower
        u.mode = FreeVec4(Float(style.shaderVariantIndex), Float(ballCount), hasFace ? Float(Self.flowerFaceIndex) : -1,
                          style == .velvetStar ? Float(Self.starFrontIndex) : -1)
        u.face = FreeVec4(Float(voice), Float(blink), Float(whisperW), Float(thinkW))
        let gz = (x: 0.012 * sin(time * 0.7), y: 0.012 * cos(time * 0.9) + 0.030 * artPitch)   // Blick folgt der Sprachmelodie
        // gaze.w: Flüster-Schimmer (kühler, gedämpfter Glanz im freien Pass)
        u.gaze = FreeVec4(Float(gz.x + (0.079 - gz.x) * thinkW), Float(gz.y + (0.082 - gz.y) * thinkW), Float(silenceW), Float(min(1, max(0, whisperW))))
        if let bd = backdrop {
            u.backdrop = FreeVec4(Float(bd.uvOrigin.x), Float(bd.uvOrigin.y), Float(max(bd.uvSize.w, 1e-4)), Float(max(bd.uvSize.h, 1e-4)))
        } else {
            u.backdrop = FreeVec4(0, 0, 1, 1)
        }
        u.target = FreeVec4(Float(targetSize.w), Float(targetSize.h), backdrop != nil ? 1 : 0, 0)
        // Klangfarbe für Licht, Glanz, Oberfläche und Gesicht
        let c01 = { (v: Double) -> Float in Float(min(1, max(0, v.isFinite ? v : 0))) }
        let hiss = c01(artHiss), bri = c01(artBright), drk = c01(artDark)
        u.timbre = FreeVec4(hiss, Float(min(1, max(-1, artBright - artDark))), c01(fluxPulse), c01(tIn.flatness * (hasTimbre ? 1 : 0)))
        u.vowel = FreeVec4(c01(artOpen), bri, Float(min(1, max(-1, artPitch))), drk)
        let age = time - lastPlosive
        // Raymarch-Schrittfaktor: 1/(Lipschitz-Schranke der Auslenkung); in Ruhe exakt 0,82 wie bisher
        let lip = Double(ripple) * mix(10, 12, Double(hiss)) * (1.2 - 0.6 * Double(hiss)) + shockAmp * 5.4
        u.ripple = FreeVec4(Float(hissPhase), Float(0.15 + 7.0 * max(0, age)), Float(shockAmp),
                            Float(min(0.82, 0.95 / (1 + lip))))
        return u
    }
    private func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    /// Abschluss-Werte: Bloom/Belichtung nur für die HDR-Stile aus Prototyp 1 (Neon-Gel, Lichtbrechung).
    var finalParams: FreeVec4 {
        switch style {
        case .neonGel, .refraction: return FreeVec4(Float((0.16 + 0.30 * heat) * (1 - 0.35 * whisperW)), Float(1.0 + 0.12 * heat - 0.06 * whisperW), 1, 0)
        default: return FreeVec4(0, 1, 0, 0)
        }
    }
    var usesBloom: Bool { style == .neonGel || style == .refraction }

    /// Kugel-Geometrie des letzten Schritts (Prüfungen): Mitten und größte Halbachse sichtbarer Kugeln.
    var geometry: (centers: [SIMD3<Double>], radii: [Double]) {
        var c: [SIMD3<Double>] = [], r: [Double] = []
        for i in 0..<ballCount where ballR[i].max() > 0.01 { c.append(ballC[i]); r.append(ballR[i].max()) }
        return (c, r)
    }

    /// Diagnose (Prüfläufe).
    var debugSummary: [String: Any] {
        let geo = geometry
        let spread = geo.centers.isEmpty ? 0 : geo.centers.map { simd_length($0) }.reduce(0, +) / Double(geo.centers.count)
        let meanR = geo.radii.isEmpty ? 0 : geo.radii.reduce(0, +) / Double(geo.radii.count)
        return ["style": style.rawValue, "state": state.rawValue, "mood": mood.rawValue, "presence": presence, "heat": heat, "voice": voice,
                "env": env, "bass": bass, "mid": mid, "high": high, "balls": ballCount, "bound": bound, "boundLimit": boundLimit,
                "loudness": loudness, "growth": growth, "visibleBalls": geo.centers.count, "spread": spread, "meanRadius": meanR,
                "kneeBalls": kneeBalls, "squeezed": squeezed, "whisper": whisperW,
                "dark": artDark, "open": artOpen, "bright": artBright, "hiss": artHiss, "pitch": artPitch, "shock": shock,
                "fluxPulse": fluxPulse, "plosives": plosiveCount, "ripple": ripple, "shockAmp": shockAmp,
                "sector": [sector.x, sector.y, sector.z], "blend": blend]
    }
}

// MARK: - Deterministische Sprach-Simulation (Prototyp 1, VoiceSim) für Vorschau, Belege und Prüfläufe

/// Silben 3–6 Hz, Wortpausen, Vokal-Haltephasen, Betonungen. Liefert Pegel und 3 Bänder wie ein echtes Mikrofon und
/// (`signals`) den freien Stimm-Kanal mit derselben dB-Kennlinie wie die Aufnahme.
struct FreeVoiceScript {
    enum Kind { case speak, loudSpeak, whisper, shout, think, silent }
    private var rngState: UInt32
    /// Eigener Zufallsstrom für die Laut-Wahl (0.4.2): die Pegel-Folge (`rngState`) bleibt exakt wie abgenommen.
    private var phoneRng: UInt32
    private var sylVowel = FreeVoiceInput.Phone.a, sylFric: FreeVoiceInput.Phone = .s, sylPlosive: FreeVoiceInput.Phone? = nil
    private var t = 0.0, next = 0.25, sylLeft = 0, wordsLeft = 6, stressAt = 0, hasStress = false
    private var syl: (start: Double, dur: Double, strength: Double, fric: Bool)?
    private(set) var env = 0.0, bass = 0.0, mid = 0.0, high = 0.0
    private var fric = 0.0
    private var loud = 0.0, fast = 0.0, slow = 0.0
    let kind: Kind
    /// Gehaltenes Sprechen (Stufenprüfung): kein langes Zögern mitten im Satz, sonst identischer Ablauf. Vorschau-Miniaturen
    /// und Fenstertest nutzen weiter den Standard (`false`).
    let held: Bool

    init(kind: Kind, seed: UInt32 = 11, held: Bool = false) {
        self.kind = kind; self.held = held; rngState = seed; phoneRng = seed &* 2_654_435_761 &+ 0x5BD1_E995
    }

    private mutating func pr() -> Double {
        phoneRng = phoneRng &+ 0x6D2B_79F5
        var x = phoneRng
        x = (x ^ (x >> 15)) &* (1 | x)
        x = (x &+ ((x ^ (x >> 7)) &* (61 | x))) ^ x
        return Double(x ^ (x >> 14)) / 4_294_967_296
    }

    private mutating func r() -> Double {
        rngState = rngState &+ 0x6D2B_79F5
        var x = rngState
        x = (x ^ (x >> 15)) &* (1 | x)
        x = (x &+ ((x ^ (x >> 7)) &* (61 | x))) ^ x
        return Double(x ^ (x >> 14)) / 4_294_967_296
    }

    private var gain: Double { kind == .whisper ? 0.42 : kind == .shout ? 1.45 : kind == .loudSpeak ? 1.2 : 1.0 }
    /// Typischer Rohpegel (RMS) einer betonten Silbe je Sprechweise (eingebautes Mikrofon, Zimmer-Abstand). Gehaltene Lautheit
    /// im Stufen-Messfenster (`held`): Sprechen ~0,48, lautes Sprechen ~0,73, Schreien ~0,93 (`AudioCapture`: RMS 0,045/0,12/0,25).
    private var baseRMS: Double { kind == .whisper ? 0.012 : kind == .shout ? 0.25 : kind == .loudSpeak ? 0.15 : kind == .speak ? 0.06 : 0 }

    /// Ein Schritt; gibt (Pegel, Silbe, Bass, Mitte, Höhe, Wut, Flüstern) zurück.
    mutating func update(_ dt: Double) -> (level: Double, syllable: Double, bass: Double, mid: Double, high: Double, anger: Double, whisper: Double) {
        let talk = kind == .speak || kind == .loudSpeak || kind == .whisper || kind == .shout
        let rate: (Double, Double) = kind == .whisper ? (3.6, 5.2) : kind == .shout ? (4.4, 6.4) : (3.2, 5.6)
        let gain = self.gain
        let gB = kind == .whisper ? 0.25 : kind == .shout ? 1.3 : kind == .loudSpeak ? 1.15 : 1.0
        let gM = kind == .whisper ? 0.45 : kind == .shout ? 1.3 : kind == .loudSpeak ? 1.15 : 1.0
        let gH = kind == .whisper ? 1.0 : kind == .shout ? 1.1 : 0.8
        t += dt
        var target = 0.0
        if talk {
            if syl == nil && t >= next {
                if sylLeft <= 0 {
                    let w = r()
                    sylLeft = w < 0.3 ? 1 : w < 0.65 ? 2 : w < 0.88 ? 3 : 4
                    stressAt = Int(r() * Double(sylLeft)); hasStress = r() < 0.55
                }
                var dur = 1 / (rate.0 + (rate.1 - rate.0) * r())
                if r() < 0.2 { dur *= 1.8 + 0.8 * r() }
                let stress = hasStress && sylLeft - 1 == stressAt
                let strength = stress ? 1.0 + 0.3 * r() : 0.45 + 0.37 * r()
                syl = (t, dur, strength, r() < 0.45)
                // Laut der Silbe (eigener Zufallsstrom): Vokal-Mischung wie im Deutschen, Plosiv-Anlaut bei ~40 % der Silben
                let vw = pr()
                sylVowel = kind == .shout ? (vw < 0.55 ? .a : vw < 0.8 ? .o : .e)
                    : vw < 0.22 ? .a : vw < 0.40 ? .e : vw < 0.56 ? .i : vw < 0.74 ? .u : vw < 0.88 ? .o : .a
                sylFric = pr() < 0.55 ? .s : .sch
                let pw = pr()
                sylPlosive = pw < 0.22 ? .plosiveHigh : pw < 0.40 ? .plosiveLow : nil
            }
            if let s = syl {
                let u = t - s.start
                let att = min(1, max(0, u / 0.025)), rel = min(1, max(0, (s.dur - u) / 0.07))
                target = s.strength * att * rel * (0.88 + 0.12 * sin(u * 31)) * gain
                fric = s.fric && u < 0.06 ? 1 : fric * exp(-dt * 30)
                if u >= s.dur {
                    syl = nil; sylLeft -= 1
                    if sylLeft > 0 { next = t + 0.01 + 0.035 * r() } else {
                        wordsLeft -= 1
                        if wordsLeft <= 0 { wordsLeft = 5 + Int(r() * 8); next = t + 0.7 + 0.6 * r() }
                        // Wortfugen 50–180 ms, gelegentlich (15 %) ein Zögern von 350–700 ms; `held` (gehaltenes Sprechen der
                        // Stufenprüfung): Zögern nur 180–280 ms, lange Pausen nur am Satzende. Gleiche Zufallsfolge in beiden Fällen.
                        else { next = t + (r() < 0.15 ? (held ? 0.18 + 0.10 * r() : 0.35 + 0.35 * r()) : 0.05 + 0.13 * r()) }
                    }
                }
            }
        } else { fric *= exp(-dt * 30) }
        func k(_ rate: Double) -> Double { 1 - exp(-dt * rate) }
        env += (target - env) * k(target > env ? 60 : 18)
        bass += (env * gB * 0.9 - bass) * k(6)
        mid += (env * gM - mid) * k(25)
        let hiT = (fric * 0.85 + env * 0.18 * (0.6 + 0.4 * r())) * gH
        high += (hiT - high) * k(35)
        let level = min(1, env)
        return (level, min(1, mid), min(1.5, bass), min(1.5, mid), min(1.5, high), kind == .shout ? 1 : 0, kind == .whisper ? 1 : 0)
    }

    /// Ein Schritt im freien Stimm-Kanal: Rohpegel = typischer Pegel der Sprechweise × Silben-Hüllkurve, Lautheit über dieselbe
    /// dB-Kennlinie und Glättung (25/110 ms) wie `AudioCapture`, Bänder auf derselben Skala.
    mutating func signals(_ dt: Double) -> FreeVoiceInput {
        let x = update(dt)
        let rms = baseRMS * min(1.4, env / max(gain, 1e-6))
        let li = FreeVoiceInput.loudness(rms: rms)
        func ease(_ v: inout Double, _ target: Double, _ atk: Double, _ rel: Double) { v += (target - v) * (1 - exp(-dt / (target > v ? atk : rel))) }
        ease(&loud, li, 0.025, 0.11)
        ease(&fast, li, 0.012, 0.06)
        ease(&slow, li, 0.30, 0.30)
        var v = FreeVoiceInput()
        v.loudness = loud
        v.rms = rms
        v.syllable = min(1, max(0, (fast - slow) * 2.6 + fast * 0.35))
        v.phrase = env > 0.02 ? 1 : 0
        let share = loud / max(1e-6, x.mid)
        v.bass = min(1, x.bass * share); v.mid = min(1, x.mid * share); v.high = min(1, x.high * share * 1.3)
        v.whisper = x.whisper
        v.anger = x.anger
        // 0.4.2: Klangfarbe der laufenden Silbe (Reibelaut-Anlaut bei `fric`, Plosiv-Anlaut, Vokal), Stimm-Tor wie der Analysator
        if let s = syl {
            let u = t - s.start
            v.applyPhone(sylVowel)
            if s.fric { v.applyPhone(sylFric, weight: 1 - min(1, max(0, (u - 0.035) / 0.04))) }
            if let pl = sylPlosive { v.applyPhone(pl, weight: exp(-u / 0.018)) }
            v.flux = (sylPlosive == nil ? 0.5 : 0.92) * exp(-u / 0.035)
            v.fluxHigh = sylPlosive == .plosiveHigh ? 0.82 : sylPlosive == .plosiveLow ? 0.10 : 0.30
            v.pitch = max(-1, min(1, 0.5 * sin(t * 2.3) + 0.3 * sin(t * 7.1)))
            if kind == .whisper { v.flatness = max(v.flatness, 0.85); v.voiced *= 0.1; v.vowelOpen *= 0.4; v.vowelBright *= 0.4; v.pitch = 0 }
            v.scaleTimbre(min(1, max(0, (rms - 0.0032) / (0.007 - 0.0032))))
        }
        v.hasTimbre = true
        return v
    }
}
