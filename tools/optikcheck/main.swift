import Cocoa
import Metal
import MetalKit
import CoreVideo

// optikcheck: Götterspeise-Shader, verstellbare Lichtquelle (L3), Durchklick-Modus, Mac-Einschätzung, Zero-Idle & Datenschutz.
// Rendert offscreen mit dem echten BubbleRenderer und Shaders.metal (keine Bildschirmaufnahme, kein Systemdialog).
// Teil „Durchklick live“ zeigt das eigene Testpanel kurz (wie notchcheck Teil 3), sonst wird nichts angezeigt.
// Aufruf: optikcheck check <Shaders.metal> <Shaders-referenz.metal> <arbeitsordner> <Quellordner> <F3-Referenz>
//         optikcheck belege <Shaders.metal> <ausgabeordner>
//         optikcheck eigenefarbe <Shaders.metal> <ausgabeordner>   (Vergleichsbogen eigene Farbe)
//         check …: optional 7. Argument = Shader vor der eigenen Farbe (4e4b286) für Teil 8

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)

let args = CommandLine.arguments
guard args.count >= 4, let theDevice = MTLCreateSystemDefaultDevice() else { print("Aufruf: optikcheck check|belege …"); exit(2) }
let device: MTLDevice = theDevice
let newSource = try! String(contentsOfFile: args[2], encoding: .utf8)
let rNew = try! BubbleRenderer(device: device, shaderSource: newSource)

var failures = 0, passes = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if ok { passes += 1 } else { failures += 1 }
    print("\(ok ? "OK  " : "FEHLER") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
}
func f2(_ v: Double) -> String { String(format: "%.2f", v) }
func f3(_ v: Double) -> String { String(format: "%.3f", v) }

// MARK: Szenen (deterministisch, 60 Hz)

func makeSim(_ p: OverlayPosition, _ kind: String = "plappern", notch: Double = 0, size: FigureSize = .medium) -> BubbleSim {
    let sim = BubbleSim()
    sim.position = p
    sim.figureScale = size.scale
    let panel = p.panelSize(for: size)
    sim.layout(width: panel.width, height: panel.height)
    sim.notchWidthPoints = p == .obenMitte ? notch : 0
    let frames = kind == "schreien" ? 200 : (kind == "gruebeln" ? 260 : (kind == "ruhe" ? 300 : 130))
    let dt = 1.0 / 60
    for k in 0..<frames {
        let t = Double(k) * dt
        var drive = BubbleSim.Drive.speaking
        var lvl = 0.6 * (0.55 + 0.45 * sin(t * 7.3)), syl = 0.5 + 0.5 * sin(t * 13.1), anger = 0.0
        if kind == "schreien" && k >= 90 { lvl = 0.95; syl = 0.4 + 0.6 * max(0, sin(t * 9)); anger = min(1, Double(k - 90) / 30) }
        if kind == "gruebeln" && k >= 70 { drive = .thinking; lvl = 0; syl = 0 }
        if kind == "ruhe" { lvl = 0; syl = 0 }
        sim.setDrive(drive)
        sim.applyInput(level: lvl, syllable: syl, pitchTilt: 0, anger: anger, whisper: 0, mouse: (-500, -500), mouseDown: false, nowMs: Double(k + 1) * 1000 / 60)
        sim.advanceClock(by: dt)
        _ = sim.physics(dt)
    }
    if kind == "fragezeichen" {
        sim.startReaction(.confused)
        for _ in 0..<18 { sim.advanceClock(by: dt); _ = sim.physics(dt) }
    }
    return sim
}

struct Frame { let image: CGImage; let raw: [UInt8]; let hdrBad: Int; let w: Int; let h: Int }

/// Ein Offscreen-Frame (2×). `light`: beliebige Lichtrichtung (360°-Sweep), überschreibt das Licht-Rig der Uniforms.
func render(_ r: BubbleRenderer, _ sim: BubbleSim, color: Int, optics: RenderOptics = .standard, backdrop: RenderBackdrop? = nil,
            light: (Double, Double)? = nil, scale: Double = 2, custom: CustomBubbleColor = .standard) -> Frame {
    r.optics = optics
    r.backdrop = backdrop
    var bad = 0
    r.debugHDRReadback = { v, _, _ in for x in v where !x.isFinite { bad += 1 } }
    if let d = light {
        let rig = LightRig.uniforms(direction: d)
        let base = BubbleSim.uniformVec4Count * 4
        r.debugUniformPatch = { u in if u.count >= base + rig.count { for i in 0..<rig.count { u[base + i] = rig[i] } } }
    } else { r.debugUniformPatch = nil }
    let p = sim.position.panelSize
    let w = Int((p.width * sim.figureScale * scale).rounded()), h = Int((p.height * sim.figureScale * scale).rounded())
    let img = r.renderOffscreen(sim: sim, colorId: color, customColor: custom, width: w, height: h)!
    r.debugUniformPatch = nil
    r.debugHDRReadback = nil
    return Frame(image: img, raw: rawBytes(img), hdrBad: bad, w: w, h: h)
}

// MARK: Bitvergleiche (GPU-Nichtdeterminismus unter Fremdlast)
//
// Gemessen am 04.12.2026 (Etappe 3b, Apple M5 Max, macOS 27.2): Laufen gleichzeitig andere GPU-Prozesse, liefert der klassische
// Körper-Pass (4×MSAA mit Resolve) vereinzelt an 1–8 Innenpixeln um 1–2 fp16-ULP andere HDR-Werte; nach dem Tonemapping
// ändert das selten einen BGRA-Kanal um 1–2/255. Das tritt genauso mit dem unveränderten Stand 95e0a26, dem F3-Referenzshader und
// beim klassischen Gel ohne Götterspeise auf (jeder Renderer gegen sich selbst), nie ohne Fremdlast, und unabhängig davon, ob die
// MSAA-Ziele memoryless oder private sind. Ein Bitvergleich rendert ein ungleiches Paar deshalb bis zu 4× neu (beide Seiten):
// eine echte Shader-Abweichung ist deterministisch und bleibt in jedem Versuch ungleich (-> FEHLER wie bisher). Jede erst in
// einer Wiederholung erreichte Gleichheit wird ausgegeben und am Ende gezählt.
var gpuRetriedPairs: [String] = []
func bitEqualPair(_ label: String, _ a: () -> Frame, _ b: () -> Frame, attempts: Int = 5) -> (a: Frame, b: Frame, equal: Bool, renders: Int) {
    var fa = a(), fb = b(), n = 1
    while fa.raw != fb.raw && n < attempts { fa = a(); fb = b(); n += 1 }
    let equal = fa.raw == fb.raw
    if equal && n > 1 {
        gpuRetriedPairs.append(label)
        print("  Hinweis: \(label) erst im \(n). Versuch bitgleich (vorübergehende GPU-Abweichung unter Fremdlast)")
    }
    return (fa, fb, equal, n)
}

/// Außenpixel (Referenz-Alpha 0) ≠ 0, Pixel mit Farbe > Alpha, Alpha-Abweichungen gegen die Referenz.
func edgeStats(_ f: Frame, ref: Frame) -> (outside: Int, overA: Int, alphaDiff: Int) {
    var outside = 0, overA = 0, ad = 0
    for i in stride(from: 0, to: f.raw.count, by: 4) {
        let a = f.raw[i + 3]
        if max(f.raw[i], f.raw[i + 1], f.raw[i + 2]) > a { overA += 1 }
        if ref.raw[i + 3] == 0 && (f.raw[i] | f.raw[i + 1] | f.raw[i + 2] | a) != 0 { outside += 1 }
        if ref.raw[i + 3] != a { ad += 1 }
    }
    return (outside, overA, ad)
}

/// Mittlere Helligkeit (0…255) und Anteil heller Glanzpixel in einer Kreisscheibe (Client-Punkte) eines Frames.
func discStats(_ f: Frame, center: (x: Double, y: Double), radius: Double, scale: Double = 2) -> (luma: Double, bright: Int, n: Int) {
    var sum = 0.0, n = 0, bright = 0
    let cx = center.x * scale, cy = center.y * scale, rr = radius * scale
    for y in max(0, Int(cy - rr))..<min(f.h, Int(cy + rr)) {
        for x in max(0, Int(cx - rr))..<min(f.w, Int(cx + rr)) {
            let dx = Double(x) - cx, dy = Double(y) - cy
            guard dx * dx + dy * dy <= rr * rr else { continue }
            let i = (y * f.w + x) * 4
            guard f.raw[i + 3] == 255 else { continue }
            let l = 0.0722 * Double(f.raw[i]) + 0.7152 * Double(f.raw[i + 1]) + 0.2126 * Double(f.raw[i + 2])   // BGRA
            sum += l; n += 1
            if l > 225 { bright += 1 }
        }
    }
    return (n > 0 ? sum / Double(n) : 0, bright, n)
}

/// Mittlere Helligkeit der Figurpixel im Streifen [0, band] Punkte an der Panelkante (edgeX/edgeY der Position).
func bandLuma(_ f: Frame, position p: OverlayPosition, band: Double, scale: Double = 2) -> Double {
    var sum = 0.0, n = 0
    let b = Int(band * scale)
    for y in 0..<f.h { for x in 0..<f.w {
        var inBand = false
        if p.edgeY == -1 && y >= f.h - b { inBand = true }
        if p.edgeY == 1 && y < b { inBand = true }
        if p.edgeX == 1 && x >= f.w - b { inBand = true }
        if p.edgeX == -1 && x < b { inBand = true }
        guard inBand else { continue }
        let i = (y * f.w + x) * 4
        guard f.raw[i + 3] == 255 else { continue }
        sum += 0.0722 * Double(f.raw[i]) + 0.7152 * Double(f.raw[i + 1]) + 0.2126 * Double(f.raw[i + 2]); n += 1
    } }
    return n > 0 ? sum / Double(n) : 0
}

let colorNames = [0: "Mint", 1: "Kobalt", 2: "Sonnengelb", 3: "Lava", 4: "SlimeGrün", 5: "Himbeere"]

func head(_ sim: BubbleSim) -> (c: (x: Double, y: Double), r: Double) {
    let c = sim.toClient(sim.head.x, sim.head.y)
    return (c, sim.r / (2 * sim.halfHeight / sim.position.panelSize.height))
}

// MARK: Teil 1: Mac-Leistungseinschätzung

func partMac() {
    print("— Teil 1: Mac-Leistungseinschätzung (rein rechnerisch)")
    let G: UInt64 = 1 << 30
    let cases: [(String, String, Int?, UInt64, Bool, Bool, MacCapability.Tier, Int)] = [
        ("M5 Max 40 Kerne 64 GB", "Apple M5 Max", 40, 64 * G, true, false, .recommended, 60),
        ("M3 Pro 14 Kerne 18 GB", "Apple M3 Pro", 14, 18 * G, true, false, .recommended, 60),
        ("M4 Pro ohne Kernzahl 24 GB (Name entscheidet)", "Apple M4 Pro", nil, 24 * G, true, false, .recommended, 60),
        ("M2 8 Kerne 16 GB", "Apple M2", 8, 16 * G, true, false, .capable, 30),
        ("M1 8 Kerne 8 GB", "Apple M1", 8, 8 * G, true, false, .limited, 20),
        ("M2 8 Kerne 8 GB", "Apple M2", 8, 8 * G, true, false, .limited, 20),
        ("M2 8 Kerne 12 GB", "Apple M2", 8, 12 * G, true, false, .limited, 20),
        ("Intel ohne Unified Memory 32 GB", "Intel(R) Iris(TM) Plus Graphics", nil, 32 * G, false, false, .limited, 20),
        ("M5 Max im Stromsparmodus", "Apple M5 Max", 40, 64 * G, true, true, .recommended, 20),
        ("M2 16 GB im Stromsparmodus", "Apple M2", 8, 16 * G, true, true, .capable, 20),
        ("M1 Pro 14 Kerne 16 GB", "Apple M1 Pro", 14, 16 * G, true, false, .recommended, 60),
        ("Basis-Chip 24 GB 10 Kerne", "Apple M4", 10, 24 * G, true, false, .capable, 30),
        ("\"Promax\" ist kein Pro-Chip", "Apple Promax", 8, 16 * G, true, false, .capable, 30)
    ]
    for c in cases {
        let a = MacCapability.evaluate(chipName: c.1, gpuCores: c.2, memoryBytes: c.3, hasUnifiedMemory: c.4, lowPowerMode: c.5)
        check("Einstufung \(c.0)", a.tier == c.6 && a.recommendedCaptureFPS == c.7, "\(a.tier.rawValue), \(a.recommendedCaptureFPS) Hz")
        check("Götterspeise: \(c.0) -> \(c.6 != .limited ? "verfügbar" : "gesperrt")", a.supportsJellyGlass == (c.6 != .limited))
    }
    // Retina-Aufnahme: scale 2 -> doppelte Pixelbreite/-höhe, scale 1 -> 1 Pixel je Punkt
    let rr = CGRect(x: 872, y: 462, width: 640, height: 520)
    let c2 = BackdropCapture.configuration(BackdropCapture.Request(displayID: 1, sourceRect: rr, uvOrigin: .zero, uvSize: CGSize(width: 1, height: 1),
                                                                   fps: 60, excluded: [], scale: 2))
    let c1 = BackdropCapture.configuration(BackdropCapture.Request(displayID: 1, sourceRect: rr, uvOrigin: .zero, uvSize: CGSize(width: 1, height: 1),
                                                                   fps: 60, excluded: [], scale: 1))
    check("Retina-Aufnahme: scale 2 -> \(c2.width) × \(c2.height) Pixel (= 2 × 640 × 520), scale 1 -> 640 × 520",
          c2.width == 1280 && c2.height == 1040 && c1.width == 640 && c1.height == 520 && c2.sourceRect == rr)
    let odd = BackdropCapture.configuration(BackdropCapture.Request(displayID: 1, sourceRect: CGRect(x: 0, y: 0, width: 333, height: 211), uvOrigin: .zero,
                                                                    uvSize: CGSize(width: 1, height: 1), fps: 60, excluded: [], scale: 2))
    check("Retina-Aufnahme: ungerade Punktgrößen exakt verdoppelt (333 × 211 -> 666 × 422)", odd.width == 666 && odd.height == 422)
    let cur = MacCapability.current(device: device)
    check("Dieser Mac wird gelesen (Chip, Kerne, Speicher)", !cur.chipName.isEmpty && cur.memoryBytes > 0,
          "\(cur.hardwareLine) → \(cur.tier.rawValue), \(cur.recommendedCaptureFPS) Hz, Stromsparmodus \(cur.lowPowerMode)")
    var texts: [String: [String]] = [:]
    for lang in [AppLanguage.de, .en] {
        L10n.select(lang)
        for c in cases {
            let a = MacCapability.evaluate(chipName: c.1, gpuCores: c.2, memoryBytes: c.3, hasUnifiedMemory: c.4, lowPowerMode: c.5)
            let titlePrefix: String
            switch c.6 {
            case .recommended: titlePrefix = lang == .de ? "Starker Mac:" : "Powerful Mac:"
            case .capable: titlePrefix = lang == .de ? "Standard-Mac:" : "Standard Mac:"
            case .limited: titlePrefix = lang == .de ? "Knapper Mac:" : "Limited Mac:"
            }
            let advice = lang == .de ? "(empfohlen:" : "(recommended:"
            let fpsAdvice = lang == .de ? "(für 60 Bilder pro Sekunde empfohlen:" : "(recommended for 60 fps:"
            let power = lang == .de ? "Stromsparmodus ist aktiv" : "Low Power Mode is on"
            check("Hinweis \(lang.rawValue) für \(c.0)", a.title.hasPrefix(titlePrefix)
                  && (c.6 != .capable || (a.title.contains(advice) && a.detail.contains(fpsAdvice)))
                  && (c.6 != .limited || a.detail.contains(advice))
                  && a.detail.contains(power) == (c.5 && c.6 != .limited))
            texts[lang.rawValue, default: []] += [a.title, a.detail, a.hardwareLine]
        }
        for m in LightMode.allCases { texts[lang.rawValue, default: []].append(m.label) }
    }
    L10n.select(.de)
    let de = texts["de"] ?? [], en = texts["en"] ?? []
    check("Hinweis- und Lichttexte DE/EN vollständig (kein offenes %, Englisch übersetzt)",
          de.count == en.count && (de + en).allSatisfy { !$0.isEmpty && !$0.contains("%") } && zip(de, en).filter { $0 == $1 && !$0.hasPrefix("Apple") }.count <= 1,
          "EN: \(en[0]) · \(en[1])")
}

// MARK: Teil 2: Licht – Standard bitgleich, L3, 360°

func partLight(ref rRef: BubbleRenderer) {
    print("— Teil 2: Lichtquelle (Standard bitgleich zu a3bdfb6, L3 Auto-Kante, 360°)")
    // Rig-Rechnung
    check("Licht-Rig: Standard = bisherige Konstanten", LightRig.uniforms(direction: nil) == LightRig.standard
          && LightRig.standard[0] == Float(-0.3197922) && LightRig.standard[2] == Float(0.7495130) && LightRig.standard[15] == 0)
    let br = LightRig.uniforms(direction: (0.320, -0.580))
    let len = sqrt(Double(br[0] * br[0] + br[1] * br[1] + br[2] * br[2]))
    check("Licht-Rig unten rechts: LD normiert, gleiche Erhebung, Richtung (+,−)", abs(len - 1) < 1e-5 && br[0] > 0 && br[1] < 0 && br[15] == 1,
          "LD = (\(f3(Double(br[0]))), \(f3(Double(br[1]))), \(f3(Double(br[2]))))")
    check("L3: Klarlack, Satin und Rim bleiben oben (y > 0) bei Licht von unten", br[5] > 0.5 && br[17] > 0.4 && br[9] > 0.5,
          "Klarlack y \(f3(Double(br[5]))), Satin y \(f3(Double(br[17]))), Rim y \(f3(Double(br[9])))")
    check("L3: Himmelslicht folgt nur zu 30 %", abs(br[12] - 0.30) < 1e-6)
    check("Auto-Kante: oben links/oben Mitte = Standard (Literalpfad)", LightMode.autoEdge.direction(for: .obenLinks) == nil
          && LightMode.autoEdge.direction(for: .obenMitte) == nil && LightMode.standard.direction(for: .untenRechts) == nil)
    let expect: [(OverlayPosition, (Double, Double))] = [(.untenRechts, (0.320, -0.580)), (.untenMitte, (0, -0.662)), (.untenLinks, (-0.320, -0.580)),
        (.rechtsMitte, (0.580, 0.320)), (.linksMitte, (-0.580, 0.320)), (.obenRechts, (0.320, 0.580))]
    check("Auto-Kante: Richtungen je Position laut Vorgabe", expect.allSatisfy { e in
        let d = LightMode.autoEdge.direction(for: e.0)!; return d.x == e.1.0 && d.y == e.1.1 })

    // Bitgleichheit gegen a3bdfb6 (gleicher Renderer, alter Shader)
    var scenes: [(String, BubbleSim, Int)] = OverlayPosition.allCases.map { ($0.rawValue, makeSim($0), 3) }
    scenes.append(("oben-mitte Notch", makeSim(.obenMitte, notch: 186), 2))
    scenes.append(("oben-mitte Notch Schreien", makeSim(.obenMitte, "schreien", notch: 186), 1))
    scenes.append(("oben-links Fragezeichen", makeSim(.obenLinks, "fragezeichen"), 0))
    scenes.append(("unten-rechts Grübeln", makeSim(.untenRechts, "gruebeln"), 4))
    scenes.append(("unten-rechts Schreien", makeSim(.untenRechts, "schreien"), 5))
    // Ohne Rahmenschatten (edgeContactShadow aus, wie Vorschau und ältere Prüfstände) an allen 8 Positionen
    for p in OverlayPosition.allCases {
        let sim = makeSim(p); sim.edgeContactShadow = false
        scenes.append(("\(p.rawValue) ohne Rahmenschatten", sim, 3))
    }
    let historical = RenderOptics(bezelShadow: .legacyVariantB)
    var equal = 0, diffs: [String] = []
    for (name, sim, color) in scenes {
        let pair = bitEqualPair("Standardlicht \(name)", { render(rNew, sim, color: color, optics: historical) }, { render(rRef, sim, color: color, optics: historical) })
        if pair.equal { equal += 1 } else { diffs.append("\(name): \(zip(pair.a.raw, pair.b.raw).filter { $0 != $1 }.count) Bytes") }
    }
    check("Standardlicht + Götterspeise aus: bitgleich zu a3bdfb6", equal == scenes.count, "\(equal)/\(scenes.count) Szenen" + (diffs.isEmpty ? "" : ", " + diffs.joined(separator: "; ")))
    // Auto-Kante oben links / oben Mitte (Notch) muss ebenfalls bitgleich bleiben (Literalpfad)
    var autoEq = 0
    for (sim, c) in [(makeSim(.obenLinks), 3), (makeSim(.obenMitte, notch: 186), 2)] {
        if bitEqualPair("Auto-Kante Farbe \(c)", { render(rNew, sim, color: c, optics: RenderOptics(lightMode: .autoEdge, bezelShadow: .legacyVariantB)) },
                        { render(rRef, sim, color: c, optics: historical) }).equal { autoEq += 1 }
    }
    check("Auto-Kante oben links / oben Mitte (Notch): bitgleich zu a3bdfb6", autoEq == 2, "\(autoEq)/2")
    // Hover-Durchblick 0 und Klick-Durchlass ohne Zeiger: unverändert
    let peekSim = makeSim(.untenRechts)
    check("Hover-Durchblick 0: bitgleich", bitEqualPair("Hover-Durchblick 0", { render(rNew, peekSim, color: 3, optics: RenderOptics(bezelShadow: .legacyVariantB, hoverPeek: 0)) },
                                                         { render(rRef, peekSim, color: 3, optics: historical) }).equal)

    // L3 Auto-Kante: Rahmenschatten an der Kante da, Kopf bleibt hell und glänzend
    print("  L3-Messungen (Helligkeit 0–255, Mittel der Figurpixel):")
    for (p, color) in [(OverlayPosition.untenRechts, 3), (.untenMitte, 2), (.rechtsMitte, 1), (.untenRechts, 0), (.untenRechts, 5), (.untenLinks, 4)] {
        let sim = makeSim(p, "ruhe")
        let std = render(rNew, sim, color: color)
        let l3 = render(rNew, sim, color: color, optics: RenderOptics(lightMode: .autoEdge))
        // Vergleich: L2 (alles mitgedreht, wie die Licht-Probe) – zeigt den Gewinn durch L3.
        let d = LightMode.autoEdge.direction(for: p)!
        var l2rig = LightRig.uniforms(direction: d)
        do {   // L2 nachbauen: Glanz-Rig voll mitgedreht (wie die Licht-Probe)
            let base = atan2(LightRig.ld.y, LightRig.ld.x), a = atan2(d.1, d.0) - base
            func rot(_ x: Double, _ y: Double) -> (Float, Float) { (Float(x * cos(a) - y * sin(a)), Float(x * sin(a) + y * cos(a))) }
            let c = rot(LightRig.coat.x, LightRig.coat.y), rr = rot(LightRig.rim.x, LightRig.rim.y)
            l2rig[4] = c.0; l2rig[5] = c.1; l2rig[8] = rr.0; l2rig[9] = rr.1; l2rig[16] = l2rig[0]; l2rig[17] = l2rig[1]
        }
        let base = BubbleSim.uniformVec4Count * 4
        rNew.debugUniformPatch = { u in for i in 0..<l2rig.count { u[base + i] = l2rig[i] } }
        rNew.optics = .standard
        let l2img = rNew.renderOffscreen(sim: sim, colorId: color, width: std.w, height: std.h)!
        rNew.debugUniformPatch = nil
        let l2 = Frame(image: l2img, raw: rawBytes(l2img), hdrBad: 0, w: std.w, h: std.h)
        let hd = head(sim)
        let hs = discStats(std, center: hd.c, radius: hd.r * 0.85), h3 = discStats(l3, center: hd.c, radius: hd.r * 0.85), h2 = discStats(l2, center: hd.c, radius: hd.r * 0.85)
        let bs = bandLuma(std, position: p, band: 6), b3 = bandLuma(l3, position: p, band: 6)
        let e = edgeStats(l3, ref: std)
        let name = "\(p.rawValue) \(colorNames[color]!)"
        print("    \(name): Kopf heute \(f2(hs.luma)) · L2 \(f2(h2.luma)) · L3 \(f2(h3.luma)); Glanzpixel heute \(hs.bright) · L2 \(h2.bright) · L3 \(h3.bright); Kante 0–6 pt heute \(f2(bs)) → L3 \(f2(b3))")
        check("L3 \(name): 3D-Rahmenschatten an der Kante (≥ 20 % dunkler)", b3 < bs * 0.80, "\(f2(bs)) → \(f2(b3))")
        check("L3 \(name): Kopf bleibt hell (≥ 93 % von heute) und heller als L2", h3.luma >= hs.luma * 0.93 && h3.luma >= h2.luma - 0.5,
              "\(f2(h3.luma)) / \(f2(hs.luma)), L2 \(f2(h2.luma))")
        check("L3 \(name): nasser Glanz auf dem Kopf bleibt (≥ 50 % der heutigen Glanzpixel)", Double(h3.bright) >= Double(hs.bright) * 0.5,
              "\(h3.bright) / \(hs.bright) (L2: \(h2.bright))")
        check("L3 \(name): 0 Außenpixel, Silhouette unverändert, RGB ≤ A, 0 NaN/Inf", e.outside == 0 && e.alphaDiff == 0 && e.overA == 0 && l3.hdrBad == 0,
              "außen \(e.outside), Alpha-Abw. \(e.alphaDiff), RGB>A \(e.overA), NaN/Inf \(l3.hdrBad)")
    }

    // 360°-Sweep (16 Richtungen + exakt senkrecht/waagrecht + Notch-Sonderfälle sx ≈ 0)
    var dirs: [(Double, Double)] = (0..<16).map { i in let a = Double(i) * .pi / 8; return (0.6624 * cos(a), 0.6624 * sin(a)) }
    dirs += [(0, -0.662), (0, 0.662), (0.662, 0), (-0.662, 0)]
    // Notch: sx = slope.x + spread·node = 0 für jede Gauss-Stützstelle
    for node in [-0.861136312, -0.339981044, 0.339981044, 0.861136312] { dirs.append((-0.21 * node * 0.7495130, 0.55)) }
    let sweepScenes: [(String, BubbleSim)] = [("unten-rechts", makeSim(.untenRechts)), ("unten-mitte", makeSim(.untenMitte)), ("rechts-mitte", makeSim(.rechtsMitte)),
        ("oben-rechts", makeSim(.obenRechts)), ("oben-links", makeSim(.obenLinks)), ("links-mitte", makeSim(.linksMitte)), ("Notch", makeSim(.obenMitte, notch: 186)),
        ("Notch Schreien", makeSim(.obenMitte, "schreien", notch: 186)), ("unten-links Fragezeichen", makeSim(.untenLinks, "fragezeichen"))]
    // Eine schwarze Textur prüft den F3-Pfad ohne einfallendes Hintergrundlicht.
    let black = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    black.setFillColor(CGColor(gray: 0, alpha: 1))
    black.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    let blackBackdrop = backdrop(black.makeImage()!, device: device)
    var distinctJellyFrames = 0
    var frames = 0, nan = 0, outside = 0, alphaD = 0, over = 0
    for (_, sim) in sweepScenes {
        let ref = render(rNew, sim, color: 3, scale: 1)
        for d in dirs {
            var classicPixels: [UInt8] = []
            for jelly in [false, true] {
                let f = render(rNew, sim, color: 3, optics: RenderOptics(jellyEnabled: jelly), backdrop: jelly ? blackBackdrop : nil, light: d, scale: 1)
                let e = edgeStats(f, ref: ref)
                frames += 1; nan += f.hdrBad; outside += e.outside; over += e.overA
                if jelly {
                    if f.raw != classicPixels { distinctJellyFrames += 1 }
                } else {
                    classicPixels = f.raw
                    alphaD += e.alphaDiff
                }
            }
        }
    }
    check("360°: jeder F3-Frame mit schwarzem sRGB-Hintergrund gerendert", distinctJellyFrames == frames / 2, "\(distinctJellyFrames)/\(frames / 2) pixelverschieden vom jeweiligen klassischen Frame")
    check("360°: \(frames) Frames (Gel und Götterspeise) ohne NaN/Inf", nan == 0, "NaN/Inf \(nan)")
    check("360°: 0 Außenpixel ≠ 0, Silhouette (Gel) unverändert, RGB ≤ A", outside == 0 && alphaD == 0 && over == 0, "außen \(outside), Alpha \(alphaD), RGB>A \(over)")
}

// MARK: Teil 3: Götterspeise

/// Figur-Innenpixel (volle Deckung im Gel-Referenzbild, keine Tinte) eines über den Untergrund gelegten Frames: Sättigung, Helligkeit.
func jellyLook(_ comp: Pixels, ref: Frame) -> (sat: Double, val: Double, luma: Double, n: Int) {
    var s = 0.0, v = 0.0, l = 0.0, n = 0
    for y in 0..<comp.h { for x in 0..<comp.w {
        let i = (y * ref.w + x) * 4
        guard ref.raw[i + 3] == 255 else { continue }
        let refL = 0.0722 * Double(ref.raw[i]) + 0.7152 * Double(ref.raw[i + 1]) + 0.2126 * Double(ref.raw[i + 2])
        guard refL > 20 else { continue }   // Gesicht (Tinte) auslassen
        let p = comp.at(x, y)
        let mx = Double(max(p.r, p.g, p.b)), mn = Double(min(p.r, p.g, p.b))
        s += mx > 0 ? (mx - mn) / mx : 0; v += mx / 255; l += (0.2126 * Double(p.r) + 0.7152 * Double(p.g) + 0.0722 * Double(p.b)) / 255; n += 1
    } }
    return n > 0 ? (s / Double(n), v / Double(n), l / Double(n), n) : (0, 0, 0, 0)
}

/// Mittlere Gradientenenergie der Helligkeit (Schärfe von Schrift/Linien) in einer Kreisscheibe (Client-Punkte, 2×),
/// nur Figur-Innenpixel ohne Gesicht (laut Gel-Referenzbild). `img`: beliebiges 2×-Bild in Panelgröße.
func edgeEnergy(_ img: Pixels, ref: Frame, center: (x: Double, y: Double), radius: Double) -> Double {
    var sum = 0.0, n = 0
    let cx = center.x * 2, cy = center.y * 2, rr = radius * 2
    func L(_ x: Int, _ y: Int) -> Double { let q = img.at(x, y); return 0.2126 * Double(q.r) + 0.7152 * Double(q.g) + 0.0722 * Double(q.b) }
    for y in max(1, Int(cy - rr))..<min(img.h - 1, Int(cy + rr)) { for x in max(1, Int(cx - rr))..<min(img.w - 1, Int(cx + rr)) {
        let dx = Double(x) - cx, dy = Double(y) - cy
        guard dx * dx + dy * dy <= rr * rr else { continue }
        let i = (y * ref.w + x) * 4
        guard ref.raw[i + 3] == 255, 0.7152 * Double(ref.raw[i + 1]) + 0.2126 * Double(ref.raw[i + 2]) > 30 else { continue }
        sum += abs(L(x + 1, y) - L(x - 1, y)) + abs(L(x, y + 1) - L(x, y - 1)); n += 1
    } }
    return n > 0 ? sum / Double(n) : 0
}

func partJelly(reference: BubbleRenderer) {
    print("— Teil 3: F3 · Knall-Neon (3D-Brechung über Retina-Hintergrund, kein Alpha-Fallback, Hover-Durchblick)")
    check("Renderer hat Götterspeise-Pipelines", rNew.supportsJelly)
    let p = OverlayPosition.untenRechts
    let size = p.panelSize
    let sim = makeSim(p)
    let hd = head(sim)
    let focus = CGPoint(x: hd.c.x, y: Double(size.height) - hd.c.y)
    var bgTex: [Surface: RenderBackdrop] = [:], bgImg: [Surface: CGImage] = [:]
    for s in Surface.allCases {
        // Wie die Retina-Bildschirmaufnahme auf dem starken Mac: 2 Pixel je Punkt.
        let img = surfaceImage(s, width: CGFloat(size.width), height: CGFloat(size.height), scale: 2, focus: focus)
        bgImg[s] = img
        bgTex[s] = backdrop(img, device: device)
    }
    check("F3-Standarddichte in Einstellung und Renderer", JellyStrengthSetting.standard == 0.79 && RenderOptics.standard.jellyStrength == 0.79)
    // Beide Shader unabhängig kompilieren und die vollständigen BGRA-Frames vor der Komposition vergleichen.
    var identical = 0, compared = 0, byteCount = 0
    for color in 0..<6 {
        let classic = render(rNew, sim, color: color, optics: RenderOptics(bezelShadow: .legacyVariantB))
        for surface in Surface.allCases {
            for density in [0.0, 0.15, 0.20, 0.55, 0.68, 0.85, 0.88, 1.0] {
                let options = RenderOptics(jellyEnabled: true, jellyStrength: density, bezelShadow: .legacyVariantB)
                let pair = bitEqualPair("F3 \(colorNames[color]!), \(surface.title), Dichte \(density)",
                                        { render(rNew, sim, color: color, optics: options, backdrop: bgTex[surface]) },
                                        { render(reference, sim, color: color, optics: options, backdrop: bgTex[surface]) })
                let frame = pair.a, golden = pair.b
                compared += 1
                byteCount += frame.raw.count
                if frame.raw == golden.raw && frame.raw != classic.raw && frame.hdrBad == 0 { identical += 1 }
                else { print("Abweichung F3: \(colorNames[color]!), \(surface.title), Dichte \(density)") }
            }
        }
    }
    check("F3 bitgleich zur Originalprobe, jeder Vergleich mit aktivem Gel", identical == compared && compared == 96,
          "\(identical)/\(compared) Frames, \(byteCount) BGRA-Bytes")
    print("  Look (Figur-Innenpixel über dem Untergrund, Sättigung/Helligkeit 0…1):")
    for color in [0, 1, 2, 3, 4, 5] {
        let ref = render(rNew, sim, color: color)
        for s in Surface.allCases {
            let today = jellyLook(Pixels(composite(ref.image, over: bgImg[s]!)), ref: ref)
            let f = render(rNew, sim, color: color, optics: RenderOptics(jellyEnabled: true, jellyStrength: JellyStrengthSetting.standard), backdrop: bgTex[s])
            let e = edgeStats(f, ref: ref)
            let look = jellyLook(Pixels(composite(f.image, over: bgImg[s]!)), ref: ref)
            let name = "\(colorNames[color]!) über \(s.title)"
            print("    \(name): heute S \(f2(today.sat)) V \(f2(today.val)) · Götterspeise S \(f2(look.sat)) V \(f2(look.val)) L \(f2(look.luma))")
            var maxAD = 0, coreBad = 0
            for i in stride(from: 3, to: f.raw.count, by: 4) {
                maxAD = max(maxAD, abs(Int(f.raw[i]) - Int(ref.raw[i])))
                if ref.raw[i] == 255 && f.raw[i] != 255 { coreBad += 1 }
            }
            check("Götterspeise \(name): 0 NaN/Inf, 0 Außenpixel, RGB ≤ A, deckend (Kern-Alpha 255, Kante höchstens ±1/255 Rundung)",
                  f.hdrBad == 0 && e.outside == 0 && e.overA == 0 && coreBad == 0 && maxAD <= 1,
                  "NaN/Inf \(f.hdrBad), außen \(e.outside), RGB>A \(e.overA), Kern-Alpha < 255: \(coreBad), Kanten-Alpha max ±\(maxAD)")
            if s == .light {
                check("Götterspeise \(name): satt gefärbt statt ausgeblasst (Sättigung ≥ 0,40)", look.sat >= 0.40, "S \(f2(look.sat))")
            } else {
                check("Götterspeise \(name): leuchtet farbig über Dunkel (Sättigung ≥ 0,45, Helligkeit V ≥ 0,28)", look.sat >= 0.45 && look.val >= 0.28,
                      "S \(f2(look.sat)), V \(f2(look.val))")
            }
        }
    }
    // Linsen-Brechung: senkrechte schwarze Linie durch den Körper. Je Zeile die Stelle, an der die Linie das Bild am stärksten
    // abdunkelt (Differenz zum gleichen Frame ohne Linie: misst nur die Linie, nie die eigene Rand-Schattierung des Gels).
    let ref = render(rNew, sim, color: 2)
    let referenceF3 = RenderOptics(jellyEnabled: true, jellyStrength: 0.85, bezelShadow: .legacyVariantB)
    let plain = Pixels(render(rNew, sim, color: 2, optics: referenceF3,
                              backdrop: backdrop(surfaceImage(.light, width: CGFloat(size.width), height: CGFloat(size.height), scale: 2), device: device)).image)
    func lineShifts(_ k: Double) -> [Double] {
        let lineX = CGFloat(hd.c.x + hd.r * k)
        let lineTex = backdrop(surfaceImage(.light, width: CGFloat(size.width), height: CGFloat(size.height), scale: 2, line: lineX), device: device)
        let px = Pixels(render(rNew, sim, color: 2, optics: referenceF3, backdrop: lineTex).image)
        var out: [Double] = []
        for y in stride(from: Int((hd.c.y - hd.r * 0.9) * 2), to: Int((hd.c.y + hd.r * 1.6) * 2), by: 4) where y >= 0 && y < px.h {
            var best = 0.0, bx = -1
            for x in 0..<px.w {
                guard ref.raw[(y * px.w + x) * 4 + 3] == 255 else { continue }
                let a = plain.at(x, y), b = px.at(x, y)
                let d = Double(a.r + a.g + a.b - b.r - b.g - b.b)
                if d > best { best = d; bx = x }
            }
            if bx >= 0 && best > 45 { out.append(abs(Double(bx) / 2 - Double(lineX))) }
        }
        return out
    }
    let mid = lineShifts(0.35), side = lineShifts(0.80)
    func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
    // Flanke und Bauch gegen die gewählte F3-Probe, Toleranz eine Retina-Pixelbreite.
    check("F3-Linsenbrechung: Flanke max 25,09 pt, Bauch im Mittel 4,16 pt (± 0,50 pt)",
          abs((side.max() ?? 0) - 25.09) <= 0.50 && abs(mean(mid) - 4.16) <= 0.50 && mid.count == 84 && side.count == 61,
          "Linie bei 0,35 r: \(mid.count) Zeilen, Mittel \(f2(mean(mid))) pt, max \(f2(mid.max() ?? 0)) pt · bei 0,80 r: \(side.count) Zeilen, Mittel \(f2(mean(side))) pt, max \(f2(side.max() ?? 0)) pt")
    // Schärfe im Kern: Kantenenergie je Kontrastspanne gegen den Untergrund. Unabhängig davon, wie dunkel die knallige Farbe ist
    // und wie hell das Gel selbst leuchtet: misst nur, ob Schrift und Linien scharf bleiben statt zu verschwimmen.
    let core = (x: hd.c.x + hd.r * 0.05, y: hd.c.y + hd.r * 1.05), coreR = hd.r * 0.45
    /// Kontrastspanne (Standardabweichung der Helligkeit) im Kern: unabhängig von Färbung (Skalierung) und Eigenleuchten (Versatz).
    func meanLuma(_ img: Pixels) -> Double {
        var sum = 0.0, sq = 0.0, n = 0
        let cx = core.x * 2, cy = core.y * 2, rr = coreR * 2
        for y in Int(cy - rr)..<Int(cy + rr) { for x in Int(cx - rr)..<Int(cx + rr) where (Double(x) - cx) * (Double(x) - cx) + (Double(y) - cy) * (Double(y) - cy) <= rr * rr {
            let i = (y * ref.w + x) * 4
            guard ref.raw[i + 3] == 255, 0.7152 * Double(ref.raw[i + 1]) + 0.2126 * Double(ref.raw[i + 2]) > 30 else { continue }
            let q = img.at(x, y); let l = 0.2126 * Double(q.r) + 0.7152 * Double(q.g) + 0.0722 * Double(q.b); sum += l; sq += l * l; n += 1
        } }
        guard n > 1 else { return 1 }
        let m = sum / Double(n)
        return max(1, (sq / Double(n) - m * m).squareRoot())
    }
    for s in Surface.allCases {
        let bgP = Pixels(bgImg[s]!)
        let bgRel = edgeEnergy(bgP, ref: ref, center: core, radius: coreR) / max(meanLuma(bgP), 1)
        var ratios: [Double] = []
        for st in [0.0, 0.85, 1.0] {
            let g = Pixels(composite(render(rNew, sim, color: 1, optics: RenderOptics(jellyEnabled: true, jellyStrength: st), backdrop: bgTex[s]).image, over: bgImg[s]!))
            ratios.append(edgeEnergy(g, ref: ref, center: core, radius: coreR) / max(meanLuma(g), 1) / max(bgRel, 1e-6))
        }
        let expected = s == .light ? [1.07, 1.28, 1.28] : [1.03, 1.06, 1.04]
        check("F3-Kernschärfe über \(s.title): relative Kantenenergie je Dichte (± 0,03)",
              zip(ratios, expected).allSatisfy { abs($0 - $1) <= 0.03 },
              "Klar \(f2(ratios[0])), Standard \(f2(ratios[1])), Satt \(f2(ratios[2]))")
    }
    // Durchsicht: mittlere Abweichung gegenüber derselben Figur über der einfarbigen Grundfläche.
    let plainHex: [Surface: Int] = [.light: 0xfafafc, .dark: 0x1e2230]
    func plainSurface(_ hex: Int) -> (img: CGImage, tex: RenderBackdrop) {
        let w = Int(size.width * 2), h = Int(size.height * 2)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(rgb(hex).cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let img = ctx.makeImage()!
        return (img, backdrop(img, device: device))
    }
    /// Farbton (Grad), Sättigung, Helligkeit des mittleren Gel-Tons (Figur-Innenpixel ohne Gesicht) eines Komposits.
    func gelTone(_ comp: Pixels, ref: Frame) -> (h: Double, s: Double, v: Double) {
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in 0..<comp.h { for x in 0..<comp.w {
            let i = (y * ref.w + x) * 4
            guard ref.raw[i + 3] == 255, 0.0722 * Double(ref.raw[i]) + 0.7152 * Double(ref.raw[i + 1]) + 0.2126 * Double(ref.raw[i + 2]) > 20 else { continue }
            let q = comp.at(x, y); r += Double(q.r); g += Double(q.g); b += Double(q.b); n += 1
        } }
        guard n > 0 else { return (0, 0, 0) }
        r /= n; g /= n; b /= n
        let mx = max(r, g, b), mn = min(r, g, b)
        var hDeg = 0.0
        if mx > mn {
            hDeg = mx == r ? (g - b) / (mx - mn) : (mx == g ? 2 + (b - r) / (mx - mn) : 4 + (r - g) / (mx - mn))
            hDeg = (hDeg * 60 + 360).truncatingRemainder(dividingBy: 360)
        }
        return (hDeg, mx > 0 ? (mx - mn) / mx : 0, mx / 255)
    }
    func seeThrough(_ a: Pixels, _ b: Pixels, ref: Frame) -> Double {
        var d = 0.0, n = 0.0
        for y in 0..<a.h { for x in 0..<a.w {
            let i = (y * ref.w + x) * 4
            guard ref.raw[i + 3] == 255, 0.0722 * Double(ref.raw[i]) + 0.7152 * Double(ref.raw[i + 1]) + 0.2126 * Double(ref.raw[i + 2]) > 20 else { continue }
            let p = a.at(x, y), q = b.at(x, y)
            d += Double(abs(p.r - q.r) + abs(p.g - q.g) + abs(p.b - q.b)) / 765; n += 1
        } }
        return n > 0 ? d / n : 0
    }
    // HSV-Mittelwerte der unveränderten F3-Probe (Farbwinkel in Grad, S und V in 0…1).
    typealias Tone = (h: Double, s: Double, v: Double)
    func matches(_ actual: Tone, _ expected: Tone) -> Bool {
        let dh = abs(actual.h - expected.h)
        return min(dh, 360 - dh) <= 2 && abs(actual.s - expected.s) <= 0.02 && abs(actual.v - expected.v) <= 0.02
    }
    let lavaRef = render(rNew, sim, color: 3)
    for s in Surface.allCases {
        let pl = plainSurface(plainHex[s]!)
        var through: [Double] = [], tones: [String] = [], bad: [String] = []
        let expected: [Tone] = s == .light ? [(41, 0.67, 0.99), (27, 0.87, 1.00), (26, 0.87, 1.00)]
                                           : [(16, 0.93, 0.92), (27, 0.93, 0.99), (28, 0.92, 0.99)]
        for (st, reference) in zip([0.0, 0.85, 1.0], expected) {
            let real = Pixels(composite(render(rNew, sim, color: 3, optics: RenderOptics(jellyEnabled: true, jellyStrength: st), backdrop: bgTex[s]).image, over: bgImg[s]!))
            let flat = Pixels(composite(render(rNew, sim, color: 3, optics: RenderOptics(jellyEnabled: true, jellyStrength: st), backdrop: pl.tex).image, over: pl.img))
            through.append(seeThrough(real, flat, ref: lavaRef))
            let t = gelTone(flat, ref: lavaRef)
            tones.append("\(f2(st)): H \(Int(t.h.rounded()))° S \(f2(t.s)) V \(f2(t.v))")
            if !matches(t, reference) { bad.append(f2(st)) }
        }
        check("Gel-Dichte-Regler über \(s.title): Klar zeigt mehr Durchsicht als Standard, Standard mehr als Satt (Satt ≤ 85 % von Klar)",
              through[0] >= through[1] * 0.98 && through[1] > through[2] && through[2] <= through[0] * 0.85,
              "Durchsicht Klar \(f3(through[0])), Standard \(f3(through[1])), Satt \(f3(through[2]))")
        check("Gel-Dichte-Regler über \(s.title): F3-Lavaton in jeder Stufe (H ±2°, S/V ±0,02)",
              bad.isEmpty, tones.joined(separator: " · "))
    }
    // Pro Farbe der F3-Farbton auf Weiß, Sidebar-Grau und Editor-Dunkel.
    let referenceTones: [[Tone]] = [
        [(177, 0.78, 0.98), (177, 0.79, 0.98), (176, 0.89, 0.95)],
        [(209, 0.83, 0.99), (209, 0.84, 0.99), (215, 0.91, 0.98)],
        [(54, 0.81, 0.99), (54, 0.82, 0.99), (51, 0.91, 0.98)],
        [(27, 0.87, 1.00), (27, 0.88, 1.00), (27, 0.93, 0.99)],
        [(81, 0.82, 0.98), (82, 0.83, 0.98), (89, 0.91, 0.96)],
        [(317, 0.62, 0.99), (318, 0.63, 0.99), (323, 0.74, 0.97)]
    ]
    let backgrounds = [("Weiß", 0xfafafc), ("Sidebar-Grau", 0xe9eaf0), ("Editor-Dunkel", 0x1e2230)]
    var drift: [String] = []
    for (color, expected) in referenceTones.enumerated() {
        let ref = render(rNew, sim, color: color)
        for ((name, hex), reference) in zip(backgrounds, expected) {
            let pl = plainSurface(hex)
            let frame = render(rNew, sim, color: color, optics: referenceF3, backdrop: pl.tex)
            let tone = gelTone(Pixels(composite(frame.image, over: pl.img)), ref: ref)
            if !matches(tone, reference) { drift.append("\(colorNames[color]!) über \(name): \(tone)") }
        }
    }
    check("F3-Farbtreue: 6 Farben auf Weiß, Grau und Dunkel (H ±2°, S/V ±0,02)",
          drift.isEmpty, drift.isEmpty ? "18/18" : drift.joined(separator: "; "))

    let white = plainSurface(0xffffff)
    let referenceSaturation = [[0.47, 0.77, 0.78],
                               [0.57, 0.83, 0.83],
                               [0.52, 0.80, 0.81],
                               [0.81, 0.87, 0.87],
                               [0.56, 0.81, 0.82],
                               [0.39, 0.62, 0.62]]
    var deviations: [String] = []
    for (color, expected) in referenceSaturation.enumerated() {
        let ref = render(rNew, sim, color: color)
        for (st, reference) in zip([0.15, 0.85, 0.88], expected) {
            let frame = render(rNew, sim, color: color, optics: RenderOptics(jellyEnabled: true, jellyStrength: st), backdrop: white.tex)
            let saturation = jellyLook(Pixels(frame.image), ref: ref).sat
            if abs(saturation - reference) > 0.02 { deviations.append("\(colorNames[color]!) \(f2(st)): S \(f2(saturation))") }
        }
    }
    check("F3-Sättigung auf reinem Weiß je Farbe und Dichte (±0,02)", deviations.isEmpty,
          deviations.isEmpty ? "18/18" : deviations.joined(separator: "; "))

    // Kein Alpha-Fallback: ohne Hintergrund deckendes klassisches 3D-Gel (bitgleich), nie eine blasse Transparenzscheibe
    var same = 0, total = 0, details: [String] = []
    let jf0 = rNew.stats.jellyFrames
    for color in [0, 1, 2, 3, 4, 5] {
        for st in [0.0, 0.85, 1.0] {
            let pair = bitEqualPair("Ohne Hintergrund \(colorNames[color]!) \(f2(st))", { render(rNew, sim, color: color) },
                                    { render(rNew, sim, color: color, optics: RenderOptics(lightMode: .standard, jellyEnabled: true, jellyStrength: st), backdrop: nil) })
            let rf = pair.a, fb = pair.b
            let e = edgeStats(fb, ref: rf)
            var minA = 255
            for i in stride(from: 0, to: fb.raw.count, by: 4) where rf.raw[i + 3] == 255 { minA = min(minA, Int(fb.raw[i + 3])) }
            total += 1
            if fb.raw == rf.raw && minA == 255 && e.outside == 0 && e.overA == 0 && fb.hdrBad == 0 { same += 1 } else {
                let rf2 = render(rNew, sim, color: color)
                details.append("\(colorNames[color]!) \(f2(st)): \(zip(fb.raw, rf.raw).filter { $0 != $1 }.count) Bytes ≠ Gel, Gel gegen sich selbst \(zip(rf2.raw, rf.raw).filter { $0 != $1 }.count) Bytes, Kern-Alpha min \(minA)")
            }
        }
    }
    check("Ohne Hintergrund: deckendes 3D-Gel (Kern-Alpha 255, RGB ≤ A, 0 Außenpixel, bitgleich zum klassischen Gel), 0 Götterspeise-Frames",
          same == total && rNew.stats.jellyFrames == jf0, "\(same)/\(total)" + (details.isEmpty ? "" : " Abweichung: \(details)"))
    // Hover-Durchblick
    let base = render(rNew, sim, color: 3)
    let peek = render(rNew, sim, color: 3, optics: RenderOptics(hoverPeek: 1))
    var ratio = 0.0, n = 0
    for i in stride(from: 0, to: base.raw.count, by: 4) where base.raw[i + 3] == 255 { ratio += Double(peek.raw[i + 3]) / 255; n += 1 }
    let e = edgeStats(peek, ref: base)
    check("Hover-Durchblick: Figur ~60 % deckend, 0 Außenpixel, RGB ≤ A", abs(ratio / Double(max(n, 1)) - 0.60) < 0.02 && e.outside == 0 && e.overA == 0,
          "Deckung \(f2(ratio / Double(max(n, 1))))")
}

/// Misst jeweils dieselben deckenden Figurpixel über Browser und Weiß bei identischer Pose und Beleuchtung.
func partBrowserJelly() {
    let sim = makeSim(.obenRechts, "ruhe")
    let size = sim.position.panelSize
    let ref = render(rNew, sim, color: 3, optics: RenderOptics(lightMode: .autoEdge))
    let image = browserImage(sim)
    let pixels = Pixels(image)
    let browser = backdrop(image, device: device)
    let white = backdrop(surfaceImage(.light, width: size.width, height: size.height, scale: 2, blank: true), device: device)
    let headCenter = head(sim).c
    var ink: [Int] = [], sky: [Int] = [], panel: [Int] = []
    func backgroundColor(_ x: Int, _ y: Int) -> Int {
        let p = pixels.at(x, y)
        return p.r << 16 | p.g << 8 | p.b
    }
    for y in 12..<(ref.h - 12) { for x in 12..<(ref.w - 12) {
        let i = (y * ref.w + x) * 4
        guard ref.raw[i + 3] == 255 else { continue }
        if abs(Double(x) / 2 - headCenter.x) < 50 && abs(Double(y) / 2 - headCenter.y) < 50
            && max(ref.raw[i], ref.raw[i + 1], ref.raw[i + 2]) <= 16 {
            ink.append(i)
            continue
        }
        let color = backgroundColor(x, y)
        guard color == 0x007aff || color == 0x153344 else { continue }
        // Sechs Punkte Abstand zu den Farbgrenzen halten die Messfelder im jeweiligen Untergrund.
        guard [-12, 0, 12].allSatisfy({ dy in [-12, 0, 12].allSatisfy { dx in backgroundColor(x + dx, y + dy) == color } }) else { continue }
        if color == 0x007aff { sky.append(i) } else { panel.append(i) }
    } }
    check("F3-Browser: Messflächen im Himmel, Panel und Gesicht vorhanden", sky.count > 100 && panel.count > 100 && ink.count >= 12,
          "Himmel \(sky.count), Panel \(panel.count), Tintenkern \(ink.count) Pixel")
    guard !sky.isEmpty && !panel.isEmpty && !ink.isEmpty else { return }

    func panelLuma(_ f: Frame) -> Double {
        var sum = 0.0
        for i in panel {
            sum += 0.2126 * Double(f.raw[i + 2]) + 0.7152 * Double(f.raw[i + 1]) + 0.0722 * Double(f.raw[i])
        }
        return sum / Double(panel.count)
    }
    var contrasts: [Double] = []
    var maxInk: UInt8 = 0
    for strength in [0.20, 0.55, 0.68, 0.85] {
        let optics = RenderOptics(lightMode: .autoEdge, jellyEnabled: true, jellyStrength: strength)
        let f = render(rNew, sim, color: 3, optics: optics, backdrop: browser)
        let paper = render(rNew, sim, color: 3, optics: optics, backdrop: white)
        let darkLuma = panelLuma(f), whiteLuma = panelLuma(paper)
        for frame in [f, paper] {
            for i in ink { maxInk = max(maxInk, frame.raw[i], frame.raw[i + 1], frame.raw[i + 2]) }
        }
        if strength == 0.68 {
            let red = Double(sky.reduce(0) { $0 + Int(f.raw[$1 + 2]) }) / Double(sky.count)
            let blue = Double(sky.reduce(0) { $0 + Int(f.raw[$1]) }) / Double(sky.count)
            check("F3-Browser: Lava oben rechts bei 0,68 über Himmel rotbetont", red > blue + 30, "R \(f2(red)), B \(f2(blue))")
            check("F3-Transmission: über dem Panel um 20,39 ± 0,50 Helligkeitsstufen dunkler als über Weiß",
                  abs(whiteLuma - darkLuma - 20.39) <= 0.50, "Panel \(f2(darkLuma)), Weiß \(f2(whiteLuma))")
        } else {
            contrasts.append(whiteLuma - darkLuma)
        }
    }
    check("F3-Dichte: Untergrund-Kontrast fällt bei 0,20 → 0,55 → 0,85", contrasts[0] > contrasts[1] && contrasts[1] > contrasts[2] && contrasts[2] > 0,
          contrasts.map(f2).joined(separator: " → "))
    check("F3-faceSafe: Augen- und Mundkerne über Browser und Weiß ≤ 20/255", maxInk <= 20, "Maximum \(maxInk)/255")
}

// MARK: Teil 4: Durchklick (Logik + echtes Panel)

func partClickThrough() {
    print("— Teil 4: Durchklick-Modus")
    // Aus: unverändert
    var allSame = true
    for down in [false, true] { for was in [false, true] { for opt in [false, true] { for over in [false, true] {
        let i = OverlayController.clickThroughInput(enabled: false, mouseDown: down, wasMouseDown: was, optionDown: opt, overBody: over, gripActive: false, moving: false, armed: true)
        if i.simMouseDown != down || i.armed { allSame = false }
        for inter in [false, true] {
            let w = OverlayController.clickThroughWindow(enabled: false, hoverPeekEnabled: true, interactive: inter, optionDown: opt, overBody: over, pointerDown: false, moving: false)
            if w.ignoresMouse != !inter || w.peekTarget != 0 { allSame = false }
        }
    } } } }
    check("Aus: Tastenzustand und ignoresMouseEvents exakt wie bisher, kein Durchblick", allSame)
    let standard = OverlayController.clickThroughWindow(enabled: true, interactive: true, optionDown: false, overBody: true, pointerDown: false, moving: false)
    check("Standard: durchlässig ohne Durchblick", standard.ignoresMouse && standard.peekTarget == 0)
    let n1 = OverlayController.clickThroughWindow(enabled: true, hoverPeekEnabled: true, interactive: true, optionDown: false, overBody: true, pointerDown: false, moving: false)
    check("An, Zeiger über der Figur ohne ⌥: Klicks gehen durch (ignoresMouseEvents true), Durchblick 1", n1.ignoresMouse && n1.peekTarget == 1)
    let n2 = OverlayController.clickThroughWindow(enabled: true, hoverPeekEnabled: true, interactive: true, optionDown: true, overBody: true, pointerDown: false, moving: false)
    check("An, mit ⌥ über der Figur: Panel nimmt die Maus (ignoresMouseEvents false), kein Durchblick", !n2.ignoresMouse && n2.peekTarget == 0)
    let n3 = OverlayController.clickThroughWindow(enabled: true, hoverPeekEnabled: true, interactive: false, optionDown: false, overBody: false, pointerDown: false, moving: false)
    check("An, Zeiger neben der Figur: durchlässig, kein Durchblick", n3.ignoresMouse && n3.peekTarget == 0)
    let n4 = OverlayController.clickThroughWindow(enabled: true, hoverPeekEnabled: true, interactive: true, optionDown: false, overBody: false, pointerDown: true, moving: true)
    check("An, ⌥-Umziehen läuft (⌥ schon losgelassen): Panel behält die Maus", !n4.ignoresMouse)
    let k1 = OverlayController.clickThroughInput(enabled: true, mouseDown: true, wasMouseDown: false, optionDown: false, overBody: true, gripActive: false, moving: false, armed: false)
    check("An, Klick ohne ⌥ auf die Figur: kein Griff", !k1.simMouseDown && !k1.armed)
    let k2 = OverlayController.clickThroughInput(enabled: true, mouseDown: true, wasMouseDown: false, optionDown: true, overBody: true, gripActive: false, moving: false, armed: false)
    check("An, ⌥-Klick auf die Figur: Griff", k2.simMouseDown && k2.armed)
    let k3 = OverlayController.clickThroughInput(enabled: true, mouseDown: true, wasMouseDown: true, optionDown: true, overBody: true, gripActive: false, moving: false, armed: false)
    check("An, ⌥ erst während eines durchgereichten Klicks: kein Griff mitten im Klick", !k3.simMouseDown)
    let k4 = OverlayController.clickThroughInput(enabled: true, mouseDown: true, wasMouseDown: true, optionDown: false, overBody: false, gripActive: true, moving: false, armed: true)
    check("An, ⌥-Griff läuft weiter, auch wenn ⌥ losgelassen wird", k4.simMouseDown)

    // Echtes Panel mit geskriptetem Zeiger (Testpanel erscheint kurz, keine Klicks ins System)
    let r = try! BubbleRenderer(device: device, shaderSource: newSource)
    let c = OverlayController(renderer: r, colorId: 3)
    c.position = .untenRechts
    var ptr = OverlayController.ScriptedPointer(x: -500, y: -500, down: false)
    c.scriptedPointer = { ptr }
    func spin(_ s: Double) { let end = Date().addingTimeInterval(s); while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
    func diag(_ k: String) -> Any? { c.diagnostics[k] }
    var presences: [OverlayController.Presence] = []
    c.onPresenceChanged = { presences.append($0) }
    // Datenschutz am echten Panel: Aufnahme im Testlauf bzw. ohne Effekt/Recht startet nie
    let capTest = BackdropCapture(renderer: r, testRun: true, permission: { true }, dryRun: true)
    let capOff = BackdropCapture(renderer: r, testRun: false, permission: { true }, dryRun: true)
    let capNoPerm = BackdropCapture(renderer: r, testRun: false, permission: { false }, dryRun: true)
    let capOn = BackdropCapture(renderer: r, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
    capOn.update(enabled: true, overlay: c)
    check("Aufnahme: verborgene Figur -> kein Start", capOn.stats.startAttempts == 0)
    c.position = .obenMitte
    c.notchProvider = { NotchGeometry.simulated(in: $0.frame, width: 186, height: 38.5) }
    let hiddenFrame = c.windowFrame
    c.figureSize = .small
    check("D2 verborgen: neuer Wert ohne Fensterarbeit oder Renderziele", c.windowFrame == hiddenFrame && !r.hasTargets && c.presence == .hidden)
    var geometryChanges = 0
    c.onPanelGeometryChanged = { geometryChanges += 1 }
    c.setDrive(.speaking)
    for size in [FigureSize.small, .large] {
        c.figureSize = size
        spin(0.12)
        let frame = c.contentFrame, pointSize = c.position.panelSize(for: size)
        let n = c.currentNotch!
        check("D2 echtes Panel \(size): Skala, bündiger Inhalt und Notch-Schutz",
              abs(frame.width - pointSize.width) < 1e-8 && abs(frame.midX - n.midX) < 1e-8
              && abs(frame.height + c.contentInset - pointSize.height) < 1e-8
              && frame.maxY <= n.bottomY + 1e-6 && n.bottomY - frame.maxY < 1 && c.sim.figureScale == size.scale,
              "Inhalt \(frame), Notch-Unterkante \(n.bottomY)")
    }
    check("D2 sichtbares Panel meldet Ausschnittwechsel", geometryChanges > 0)
    c.figureSize = .medium
    c.position = .untenRechts
    spin(1.4)
    let hd = c.sim.restHeadWorld
    let cl = c.sim.toClient(hd.x, hd.y)
    // Aus: Zeiger über der Figur -> Panel nimmt die Maus (bisheriges Verhalten)
    ptr = .init(x: cl.x, y: cl.y, down: false)
    spin(0.3)
    check("Echt, Durchklick aus, Zeiger über der Figur: Panel nimmt die Maus", (diag("windowIgnoresMouse") as? Bool) == false && c.hoverPeek == 0)
    c.clickThrough = true
    spin(0.4)
    check("Echt, Standard: Klicks gehen durch, voller Farbwert", (diag("windowIgnoresMouse") as? Bool) == true && c.hoverPeek == 0)
    c.clickThroughHoverPeek = true
    spin(0.4)
    check("Echt, Durchklick an, Zeiger über der Figur: Klicks gehen durch, Durchblick aktiv", (diag("windowIgnoresMouse") as? Bool) == true && c.hoverPeek > 0.95,
          "Durchblick \(f2(c.hoverPeek)), Abschluss-Frames Optik \(r.stats.optikFinalFrames)")
    c.clickThroughHoverPeek = false
    spin(0.9)
    check("Echt, unter ruhendem Zeiger ausgeschaltet: Durchblick wieder 0", c.hoverPeek == 0)
    c.clickThroughHoverPeek = true
    spin(0.4)
    check("Echt, vor dem ⌥-Griff wieder durchscheinend", c.hoverPeek > 0.95)
    ptr = .init(x: cl.x, y: cl.y, down: false, optionDown: true)
    spin(0.4)
    check("Echt, ⌥ über der Figur: Panel nimmt die Maus, Durchblick weg", (diag("windowIgnoresMouse") as? Bool) == false && c.hoverPeek < 0.05)
    ptr = .init(x: cl.x, y: cl.y, down: true, optionDown: false)
    spin(0.1)
    ptr = .init(x: cl.x, y: cl.y, down: false, optionDown: false)
    spin(0.1)
    ptr = .init(x: cl.x, y: cl.y, down: true, optionDown: false)
    spin(0.25)
    check("Echt, Klick ohne ⌥: die Figur wird nicht gegriffen", !c.sim.pointerDown)
    ptr = .init(x: cl.x, y: cl.y, down: false, optionDown: true)
    spin(0.1)
    ptr = .init(x: cl.x, y: cl.y, down: true, optionDown: true)
    spin(0.25)
    check("Echt, ⌥-Klick: Figur gegriffen, Panel nimmt die Maus", c.sim.pointerDown && (diag("windowIgnoresMouse") as? Bool) == false)
    ptr = .init(x: -500, y: -500, down: false)
    spin(0.4)
    check("Echt, Zeiger weg: durchlässig, Durchblick 0", (diag("windowIgnoresMouse") as? Bool) == true && c.hoverPeek < 0.02)

    // Aufnahme-Entscheidungen am sichtbaren Panel (Probelauf: zählt Starts, ruft ScreenCaptureKit nie auf)
    capTest.update(enabled: true, overlay: c)
    capOff.update(enabled: false, overlay: c)
    capNoPerm.update(enabled: true, overlay: c)
    capOn.update(enabled: true, overlay: c)
    check("Aufnahme: Testlauf startet nie", capTest.stats.startAttempts == 0)
    check("Aufnahme: Götterspeise aus -> kein Start", capOff.stats.startAttempts == 0)
    check("Aufnahme: ohne Recht -> kein Start", capNoPerm.stats.startAttempts == 0)
    check("Aufnahme: an + Recht + sichtbar -> genau ein Start (Probelauf)", capOn.stats.startAttempts == 1 && capOn.isRunning)
    capOn.update(enabled: true, overlay: c)
    check("Aufnahme: gleicher Zustand -> kein zweiter Start", capOn.stats.startAttempts == 1)
    // Götterspeise live am echten Panel: ohne Hintergrund Fallback, mit Hintergrund Brechung
    c.applyOptics(lightMode: .autoEdge, jellyEnabled: true, jellyStrength: JellyStrengthSetting.standard)
    let j0 = r.stats.jellyFrames, b0 = r.stats.backdropFrames, f0 = r.stats.renderedFrames
    spin(0.3)
    check("Echt, Götterspeise an ohne Aufnahme: KEIN Transparenz-Fallback, deckendes klassisches Gel (0 Götterspeise-Frames)",
          r.stats.jellyFrames == j0 && r.stats.backdropFrames == b0 && r.stats.renderedFrames > f0)
    let size = OverlayPosition.untenRechts.panelSize
    r.backdrop = backdrop(surfaceImage(.dark, width: CGFloat(size.width), height: CGFloat(size.height), scale: 2), device: device)
    spin(0.3)
    check("Echt, mit Retina-Hintergrund-Textur: Brechungs-Frames im Götterspeise-Shader", r.stats.backdropFrames > b0 && r.stats.jellyFrames > j0)
    c.setDrive(.none)
    var waited = 0.0
    while c.presence != .hidden && waited < 4 { spin(0.05); waited += 0.05 }
    let d0 = diag("drawCallbacks") as? Int ?? -1
    spin(1.0)
    capOn.update(enabled: true, overlay: c)
    check("Echt, abgetaucht: Hintergrund freigegeben, keine Render-Ziele, keine draw()-Aufrufe (Zero-Idle)",
          c.presence == .hidden && r.backdrop == nil && !r.hasTargets && (diag("drawCallbacks") as? Int) == d0 && (diag("drawCallbacksWhileHidden") as? Int) == 0,
          "Präsenz \(c.presence.rawValue) nach \(String(format: "%.2f", waited)) s, Hintergrund \(r.backdrop == nil ? "frei" : "GEHALTEN"), Ziele \(r.hasTargets), draw \(d0) -> \(diag("drawCallbacks") as? Int ?? -1), verborgen \(diag("drawCallbacksWhileHidden") as? Int ?? -1)")
    check("Sichtbarkeit wird gemeldet (sichtbar → verborgen)", presences.first == .visible && presences.last == .hidden, "\(presences.map(\.rawValue))")
    check("Aufnahme: nach dem Abtauchen gestoppt", !capOn.isRunning && capOn.stats.startAttempts == 1)
    // Quellrechteck: Panel unten rechts, Bildschirm-lokal mit Ursprung oben links, geklemmt
    let scr = NSRect(x: 0, y: 0, width: 1512, height: 982)
    let src = BackdropCapture.sourceRect(contentFrame: NSRect(x: 872, y: 0, width: 640, height: 520), screenFrame: scr)!
    check("Aufnahme-Ausschnitt unten rechts: (872, 462, 640×520), volle Deckung", src.rect == CGRect(x: 872, y: 462, width: 640, height: 520)
          && src.uvOrigin == .zero && src.uvSize == CGSize(width: 1, height: 1))
    let src2 = BackdropCapture.sourceRect(contentFrame: NSRect(x: 1000, y: -20, width: 640, height: 520), screenFrame: scr)!
    check("Aufnahme-Ausschnitt geklemmt an die Bildschirmgrenzen", src2.rect == CGRect(x: 1000, y: 482, width: 512, height: 500)
          && abs(src2.uvSize.width - 0.8) < 1e-9 && abs(src2.uvOrigin.y) < 1e-9, "\(src2.rect), uv \(src2.uvOrigin) \(src2.uvSize)")
    check("Aufnahme-Ausschnitt: zweiter Bildschirm links (negative Koordinaten)", BackdropCapture.sourceRect(contentFrame: NSRect(x: -640, y: 100, width: 640, height: 520),
          screenFrame: NSRect(x: -1920, y: 0, width: 1920, height: 1080))?.rect == CGRect(x: 1280, y: 460, width: 640, height: 520))
}

// MARK: Teil 5: Datenschutz-Quellprüfung

func partSources(_ srcDir: String) {
    print("— Teil 5: Datenschutz & Zero-Idle in den Quellen")
    let fm = FileManager.default
    let files = (try? fm.contentsOfDirectory(atPath: srcDir))?.filter { $0.hasSuffix(".swift") } ?? []
    var scUse: [String] = [], reqUse: [String] = []
    for f in files {
        let t = (try? String(contentsOfFile: srcDir + "/" + f, encoding: .utf8)) ?? ""
        if t.contains("SCShareableContent.") || t.contains("SCStream(") { scUse.append(f) }
        if t.contains("CGRequestScreenCaptureAccess()") { reqUse.append(f) }
    }
    check("ScreenCaptureKit wird nur in BackdropCapture.swift aufgerufen", scUse == ["BackdropCapture.swift"], "\(scUse)")
    check("Keine parallele CoreGraphics-Rechteanfrage", reqUse.isEmpty, "\(reqUse)")
    let app = (try? String(contentsOfFile: srcDir + "/AppDelegate.swift", encoding: .utf8)) ?? ""
    check("AppDelegate legt die Aufnahme nur außerhalb von Testläufen an", app.contains("if !launchOptions.isTestRun {\n                // Testläufe bekommen gar keine Aufnahme-Instanz"))
    let bc = (try? String(contentsOfFile: srcDir + "/BackdropCapture.swift", encoding: .utf8)) ?? ""
    let request = app.components(separatedBy: "private func requestScreenCapture() {").last?.components(separatedBy: "\n    }").first ?? ""
    let query = bc.components(separatedBy: "static func requestAccess(").dropFirst().first?.components(separatedBy: "}, completion:").first ?? ""
    check("Freigabeknopf fragt ScreenCaptureKit an und öffnet keine Systemeinstellungen",
          query.contains("SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false)")
          && query.contains("done(content != nil && error == nil)")
          && request.contains("BackdropCapture.requestAccess(") && !request.contains("openScreenCaptureSettings("))
    var queries = 0
    var results: [Bool] = []
    BackdropCapture.requestAccess(testRun: true, query: { _ in queries += 1 }) { results.append($0) }
    check("Testlauf liefert sofort false und erreicht die Systemabfrage nie",
          queries == 0 && results == [false] && !BackdropCapture.permissionGranted(testRun: true))
    for granted in [true, false] {
        var deliveredOnMain = false
        BackdropCapture.requestAccess(testRun: false, query: { done in
            queries += 1
            DispatchQueue.global().async { done(granted) }
        }) { result in
            deliveredOnMain = Thread.isMainThread
            results.append(result)
        }
        let timeout = Date().addingTimeInterval(2)
        while !deliveredOnMain && Date() < timeout { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check("Anfrage liefert \(granted) auf dem Hauptthread", deliveredOnMain && results.last == granted)
    }
    check("Genau eine Systemabfrage pro Anforderung", queries == 2 && results == [false, true, false])
    check("Bildschirmaufnahme-Einstellungen: bekannte Adresse plus zwei Fallbacks", BackdropCapture.screenCaptureSettingsURLs == [
        BackdropCapture.screenCaptureSettingsURL, "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
        "x-apple.systempreferences:com.apple.preference.security"
    ] && BackdropCapture.screenCaptureSettingsURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    check("Diagnose enthält rein lesende Freigabe und Anfragestatus",
          app.contains("\"screenCaptureGranted\": BackdropCapture.permissionGranted(testRun: launchOptions.isTestRun)")
          && app.contains("\"screenCaptureRequested\": screenCaptureRequested"))
    check("Aufnahme ohne Mauszeiger, eigene Fenster ausgeschlossen", bc.contains("c.showsCursor = false") && bc.contains("excludingWindows: own"))
    // Götterspeise v2: harte Sperre auf knappen Macs, Dauer-Vorschau endet bei Diktat/Fenster zu/Ruhezustand/Beenden
    check("Sperre: Shader und Aufnahme nur mit effectiveJellyEnabled (gespeicherter Schalter UND unterstützter Mac)",
          app.contains("var effectiveJellyEnabled: Bool { jellyGlassSetting.isEnabled && jellySupported }")
          && app.contains("backdropCapture?.update(enabled: effectiveJellyEnabled, overlay: overlay)")
          && app.contains("overlay?.applyOptics(lightMode: lightModeSetting.stored, jellyEnabled: effectiveJellyEnabled,")
          && app.contains("if on && !jellySupported { return L10n.t(\"Götterspeise braucht mindestens Apple Silicon mit 16 GB Arbeitsspeicher\") }")
          && !app.contains("jellyEnabled: jellyGlassSetting.isEnabled") && !app.contains("update(enabled: jellyGlassSetting.isEnabled"))
    let sw = (try? String(contentsOfFile: srcDir + "/SettingsWindowController.swift", encoding: .utf8)) ?? ""
    let sleepBody = app.components(separatedBy: "private func systemWillSleep() {").dropFirst().first?
        .components(separatedBy: "\n    }").first ?? ""
    check("Dauer-Vorschau endet bei echtem Diktat, Ruhezustand, Beenden und Fensterschluss",
          app.contains("cancelDemo(apply: false)   // echtes Diktat hat Vorrang vor der Demo\n            endEdgePreview()")
          && sleepBody.contains("cancelDemo(apply: false)\n        endEdgePreview()")
          && app.contains("cancelDemo(apply: false)\n        endEdgePreview()\n        transcribingTimer?.invalidate()")
          && app.contains("w.onClose = { [weak self] in self?.settingsWindowDidClose() }")
          && sw.contains("stopPreview()   // Zero-Idle: sofort anhalten und Render-Ziele freigeben\n        onClose?()"))
    check("Dauer-Vorschau wird nur durch ein echtes Diktat gesperrt (nie durch sich selbst)",
          sw.contains("realEdge.isEnabled = s.overlayAvailable && (!s.dictationRunning || s.edgePreviewActive)")
          && app.contains("s.dictationRunning = dictation.state != .idle"))
}

// MARK: Teil 6: Nachbesserung (6 Review-Blocker)

func spinLoop(_ s: Double) { let end = Date().addingTimeInterval(s); while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }

func partFix() {
    print("— Teil 6: Review-Blocker (Aufnahme-Ordnung, Slot-Leases, Ziel-Marke, Halbpunkte, ⌥-Griff, Stromsparmodus)")
    let size = OverlayPosition.untenRechts.panelSize
    let tex = backdrop(surfaceImage(.dark, width: CGFloat(size.width), height: CGFloat(size.height), scale: 2), device: device).texture
    let tex2 = backdrop(surfaceImage(.light, width: CGFloat(size.width), height: CGFloat(size.height), scale: 2), device: device).texture

    // Blocker 1: Tor (Identität, Generation, atomare Veröffentlichung, Stopp)
    let r = try! BubbleRenderer(device: device, shaderSource: newSource)
    let gate = BackdropGate { b in r.backdrop = b }
    final class Token {}
    let a = Token(), b = Token()
    let g1 = gate.prepare()
    check("B1 Tor: Stream A der Sitzung aktiviert", gate.activate(stream: ObjectIdentifier(a), expectedGen: g1, uvOrigin: .zero, uvSize: CGSize(width: 1, height: 1)))
    check("B1 Tor: Frame eines fremden/alten Streams B abgewiesen (Identität)", gate.ticket(stream: ObjectIdentifier(b), displayTime: nil) == nil
          && gate.ticket(stream: ObjectIdentifier(a), displayTime: nil)?.gen == g1)
    check("B1 Tor: Veröffentlichen mit gültiger Generation", gate.publish(expectedGen: g1, expectedGeoGen: gate.geometryEpoch) { RenderBackdrop(texture: tex) } && r.backdrop != nil)
    gate.end()
    let late = gate.publish(expectedGen: g1, expectedGeoGen: gate.geometryEpoch) { RenderBackdrop(texture: tex) }
    check("B1 Tor: nach stop() kein alter Frame mehr (verspäteter Abschluss abgewiesen, Hintergrund leer)", !late && r.backdrop == nil)
    let g2 = gate.prepare()
    _ = gate.activate(stream: ObjectIdentifier(b), expectedGen: g2, uvOrigin: .zero, uvSize: CGSize(width: 1, height: 1))
    check("B1 Tor: nach Stream-Wechsel gilt nur der neue Stream, alte Generation abgewiesen",
          gate.ticket(stream: ObjectIdentifier(a), displayTime: nil) == nil && !gate.publish(expectedGen: g1, expectedGeoGen: gate.geometryEpoch) { RenderBackdrop(texture: tex) }
          && !gate.isCurrent(g1) && gate.isCurrent(g2))
    gate.end()
    // Wettlauf: Abschluss-Handler auf fremden Threads gegen stop(); danach darf nie ein Bild stehen bleiben.
    var stale = 0
    for i in 0..<400 {
        let g = gate.prepare()
        _ = gate.activate(stream: ObjectIdentifier(a), expectedGen: g, uvOrigin: .zero, uvSize: CGSize(width: 1, height: 1))
        let grp = DispatchGroup()
        for k in 0..<4 {
            DispatchQueue.global().async(group: grp) {
                if (i + k) % 3 == 0 { usleep(UInt32((i * 7 + k * 13) % 50)) }
                gate.publish(expectedGen: g, expectedGeoGen: gate.geometryEpoch) { RenderBackdrop(texture: k % 2 == 0 ? tex : tex2) }
            }
        }
        usleep(UInt32(i % 40))
        gate.end()
        grp.wait()
        if r.backdrop != nil { stale += 1 }
    }
    check("B1 Wettlauf: 400 × stop() gegen 4 parallele Abschluss-Handler, danach nie ein alter Hintergrund", stale == 0, "stehen geblieben: \(stale)")
    // deinit räumt ab
    do {
        let cap = BackdropCapture(renderer: r, testRun: false, permission: { true }, fps: { 30 }, dryRun: true)
        cap.apply(BackdropCapture.Request(displayID: 1, sourceRect: CGRect(x: 0, y: 0, width: 640, height: 520), uvOrigin: .zero,
                                          uvSize: CGSize(width: 1, height: 1), fps: 30, excluded: [1, 2]))
        let t = cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: nil)
        _ = cap.gate.publish(expectedGen: t?.gen ?? -1, expectedGeoGen: t?.geoGen ?? -1) { RenderBackdrop(texture: tex) }
        check("B1 Probe-Sitzung veröffentlicht ein Bild", r.backdrop != nil)
    }
    spinLoop(0.1)
    check("B1 deinit: freigegebene Aufnahme hinterlässt keinen Hintergrund", r.backdrop == nil)
    let src = (try? String(contentsOfFile: args[5] + "/BackdropCapture.swift", encoding: .utf8)) ?? ""
    check("B1 Quelle: verspätete Start-Fehler stoppen nur die eigene Sitzung, didStopWithError prüft die Identität und räumt vollständig ab",
          src.contains("guard let self = self, self.gate.isCurrent(gen) else { return }   // verspätet: nie eine neuere Sitzung stoppen")
          && src.contains("guard let self = self, self.stream === stream else { return }   // nur der eigene, aktive Stream\n            self.fail(\"\\(error)\")")
          && src.contains("private func fail(_ message: String) {\n        stats.lastError = message\n        stop()")
          && src.contains("guard let ticket = gate.ticket(stream: ObjectIdentifier(stream)") && src.contains("deinit {"))

    // Blocker 2: Slot-Lease (Lesen vor erneutem Schreiben)
    let l0 = BackdropLease(slot: 0), l1 = BackdropLease(slot: 1)
    r.backdrop = RenderBackdrop(texture: tex, lease: l0)
    check("B2 veröffentlichter Slot ist nicht beschreibbar", !r.claimBackdropSlot(l0))
    let reading = r.acquireBackdropForFrame()   // ein Render-Command-Buffer liest Slot 0
    r.backdrop = RenderBackdrop(texture: tex2, lease: l1)   // Aufnahme veröffentlicht inzwischen Slot 1
    check("B2 Slot 0 wird noch gelesen (Render-Buffer offen): Aufnahme darf ihn NICHT überschreiben", reading?.lease === l0
          && r.backdropReads(l0) == 1 && !r.claimBackdropSlot(l0))
    r.releaseBackdropRead(l0)                    // GPU fertig (addCompletedHandler)
    check("B2 nach Freigabe im Abschluss-Handler: Slot 0 wieder beschreibbar, nur einmal gleichzeitig", r.claimBackdropSlot(l0) && !r.claimBackdropSlot(l0))
    r.finishBackdropWrite(l0)
    // Echter Renderer: jeder Frame hält den Slot bis zum GPU-Ende und gibt ihn danach frei
    let sim = makeSim(.untenRechts)
    r.optics = RenderOptics(jellyEnabled: true)
    r.backdrop = RenderBackdrop(texture: tex, lease: l0)
    var heldDuring: [Int] = [], claimDuring: [Bool] = []
    r.debugUniformPatch = { _ in
        // mitten im Frame (nach dem Übernehmen des Hintergrunds): Slot gelesen, Aufnahme darf ihn nicht beschreiben
        heldDuring.append(r.backdropReads(l0)); claimDuring.append(r.claimBackdropSlot(l0))
    }
    for _ in 0..<5 { _ = r.renderOffscreen(sim: sim, colorId: 3, width: 640, height: 520) }
    r.debugUniformPatch = nil
    spinLoop(0.2)
    r.backdrop = RenderBackdrop(texture: tex2, lease: l1)
    check("B2 echter Render-Frame: Lese-Lease ab Übernahme gehalten (Slot gesperrt), nach Command-Buffer-Ende 0 und wieder frei",
          heldDuring == [1, 1, 1, 1, 1] && !claimDuring.contains(true) && r.backdropReads(l0) == 0 && r.claimBackdropSlot(l0),
          "während \(heldDuring), danach \(r.backdropReads(l0))")
    r.finishBackdropWrite(l0)
    r.backdrop = nil

    // Blocker 3 + 5 + 4 + 6 am echten Panel
    let c = OverlayController(renderer: r, colorId: 3)
    c.position = .untenRechts
    c.clickThrough = true
    var ptr = OverlayController.ScriptedPointer(x: -500, y: -500, down: false)
    c.scriptedPointer = { ptr }
    var fpsVal = 60
    let cap = BackdropCapture(renderer: r, testRun: false, permission: { true }, fps: { fpsVal }, dryRun: true)
    var idsAtVisible: [CGWindowID] = [], markerVisibleAtReport = true, ownReports = 0
    c.onPresenceChanged = { p in
        if p == .visible { idsAtVisible = c.ownWindowIDs; markerVisibleAtReport = c.moveMarkerVisible }
        cap.update(enabled: true, overlay: c)
    }
    c.onOwnWindowsChanged = { ownReports += 1; cap.update(enabled: true, overlay: c) }
    c.onPanelGeometryChanged = { cap.update(enabled: true, overlay: c) }
    c.setDrive(.speaking)
    spinLoop(1.4)
    check("B3 schon beim Auftauchen: beide eigenen Fenster (Panel + Ziel-Marke) bekannt, Marke unsichtbar",
          idsAtVisible.count == 2 && Set(idsAtVisible).count == 2 && !markerVisibleAtReport && ownReports == 1, "IDs \(idsAtVisible)")
    check("B3 erster Aufnahme-Filter schließt beide Fenster aus", Set(cap.current?.excluded ?? []) == Set(idsAtVisible) && cap.stats.startAttempts == 1)
    let panelScale = min(2, max(1, c.panelScreen?.backingScaleFactor ?? 1))
    check("Retina: Aufnahme-Anfrage am echten Panel nutzt die Bildschirm-Skalierung (\(panelScale)×)", cap.current?.scale == panelScale,
          "Anfrage \(cap.current?.scale ?? 0)×")

    // Blocker 5: Zeiger von außen, im selben Takt über dem Kopf mit ⌥ und Maustaste -> Griff beim ersten Versuch
    let hd = c.sim.restHeadWorld
    let cl = c.sim.toClient(hd.x, hd.y)
    ptr = .init(x: -500, y: -500, down: false)
    spinLoop(0.2)
    ptr = .init(x: cl.x, y: cl.y, down: true, optionDown: true)
    spinLoop(0.2)
    check("B5 schneller erster ⌥-Klick (Eintritt + Druck im selben Takt): Figur gegriffen", c.sim.pointerDown, "über Körper \(c.sim.pointerOverBody)")

    // Blocker 3: erstes Umziehen – Marke erscheint, Ausschlussliste war schon vorher vollständig, keine neue Fenstermenge
    let reportsBefore = ownReports
    for k in 1...24 { ptr = .init(x: cl.x - Double(k) * 18, y: cl.y - Double(k) * 9, down: true, optionDown: true); spinLoop(0.03) }
    spinLoop(0.3)
    let markerShown = c.moveMarkerVisible
    let idsNow = c.ownWindowIDs
    check("B3 erstes ⌥-Umziehen: Marke sichtbar, ihre Fenster-ID war schon vor dem Einblenden im Aufnahme-Filter",
          markerShown && Set(idsNow) == Set(idsAtVisible) && Set(cap.current?.excluded ?? []).isSuperset(of: Set(idsNow)) && ownReports == reportsBefore,
          "Marke \(markerShown), IDs \(idsNow), Filter \(cap.current?.excluded ?? [])")
    ptr = .init(x: cl.x, y: cl.y, down: false)   // über der Ausgangsstelle loslassen: bleibt
    spinLoop(1.2)

    // Blocker 6: Stromsparmodus live (Bildrate 60 -> 20 -> 60 Hz am laufenden Stream, ohne Hintergrund zu verwerfen)
    let t6 = cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: nil)
    _ = cap.gate.publish(expectedGen: t6?.gen ?? -1, expectedGeoGen: t6?.geoGen ?? -1) { RenderBackdrop(texture: tex) }
    let startsBefore = cap.stats.startAttempts
    fpsVal = MacCapability.evaluate(chipName: "Apple M5 Max", gpuCores: 40, memoryBytes: 64 << 30, hasUnifiedMemory: true, lowPowerMode: true).recommendedCaptureFPS
    cap.update(enabled: true, overlay: c)
    spinLoop(0.1)
    let fpsLow = cap.current?.fps
    fpsVal = MacCapability.evaluate(chipName: "Apple M5 Max", gpuCores: 40, memoryBytes: 64 << 30, hasUnifiedMemory: true, lowPowerMode: false).recommendedCaptureFPS
    cap.update(enabled: true, overlay: c)
    spinLoop(0.1)
    check("B6 Stromsparmodus an/aus: laufende Aufnahme stellt live auf 20 bzw. 60 Hz um (Umstellung, kein Neustart, Bild bleibt)",
          fpsLow == 20 && cap.current?.fps == 60 && cap.stats.startAttempts == startsBefore && r.backdrop != nil,
          "20-Hz-Stufe \(fpsLow ?? -1), zurück \(cap.current?.fps ?? -1), Starts \(cap.stats.startAttempts - startsBefore)")
    let liveOn = MacCapability.current(device: device, lowPowerMode: { true }), liveOff = MacCapability.current(device: device, lowPowerMode: { false })
    check("B6 Einschätzung liest den Stromsparmodus bei jedem Abruf (Text + Bildrate)", liveOn.lowPowerMode && liveOn.recommendedCaptureFPS == 20
          && liveOn.detail.contains("Stromsparmodus") == liveOn.supportsJellyGlass && !liveOff.lowPowerMode && !liveOff.detail.contains("Stromsparmodus") && liveOn.chipName == liveOff.chipName)
    let app = (try? String(contentsOfFile: args[5] + "/AppDelegate.swift", encoding: .utf8)) ?? ""
    check("B6 AppDelegate beobachtet NSProcessInfoPowerStateDidChange und zieht Aufnahme + Einstellungsfenster nach",
          app.contains("forName: .NSProcessInfoPowerStateDidChange") && app.contains("private func powerStateChanged() {\n        updateBackdropCapture()\n        settingsWindow.refresh()")
          && app.contains("private var macAssessment: MacCapability.Assessment { MacCapability.current() }"))
    let res = URL(fileURLWithPath: args[5]).deletingLastPathComponent().appendingPathComponent("Resources")
    let strings = ["de", "en"].map { (try? String(contentsOf: res.appendingPathComponent("\($0).lproj/Localizable.strings"), encoding: .utf8)) ?? "" }.joined()
    let macSrc = (try? String(contentsOfFile: args[5] + "/MacCapability.swift", encoding: .utf8)) ?? ""
    check("B6 keine unbelegte Verbrauchsbehauptung mehr (kaum messbar / barely measurable)",
          !(strings + macSrc).contains("kaum messbar") && !(strings + macSrc).lowercased().contains("barely measurable")
          && strings.contains("Der Mac hat dafür ausreichend Leistungsreserven.") && strings.contains("This Mac has plenty of headroom for it."))

    // Blocker 4: Umstellung der Lage – kein alter Frame unter neuer Lage, Fehler bleibt wiederholbar
    let base = cap.current!
    var moved = base
    moved.sourceRect = base.sourceRect.offsetBy(dx: -300, dy: 0)
    moved.uvOrigin = CGPoint(x: 0.1, y: 0)
    let t0 = cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: nil)
    _ = cap.gate.publish(expectedGen: t0?.gen ?? -1, expectedGeoGen: t0?.geoGen ?? -1) { RenderBackdrop(texture: tex) }
    cap.dryRunConfigError = nil
    cap.apply(moved)
    let duringPending = (cap.pendingRequest == moved, cap.current == base, r.backdrop == nil,
                         cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: nil) == nil)
    check("B4 Umstellung läuft: noch nicht bestätigt, alter Hintergrund sofort zurückgezogen, Frames gesperrt",
          duringPending.0 && duringPending.1 && duringPending.2 && duringPending.3)
    let before = mach_absolute_time()
    spinLoop(0.1)
    let after = mach_absolute_time()
    let oldFrame = cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: before)
    let newFrame = cap.gate.ticket(stream: ObjectIdentifier(cap), displayTime: after)
    check("B4 nach erfolgreicher Umstellung: bestätigt, Frames von vor der Umstellung abgewiesen, neue mit neuer UV-Lage",
          cap.current == moved && cap.pendingRequest == nil && oldFrame == nil && newFrame?.uvOrigin == moved.uvOrigin)
    var moved2 = moved
    moved2.sourceRect = moved.sourceRect.offsetBy(dx: 0, dy: -100)
    let starts0 = cap.stats.startAttempts
    cap.dryRunConfigError = NSError(domain: "Test", code: 7)
    cap.apply(moved2)
    spinLoop(0.1)
    cap.dryRunConfigError = nil
    check("B4 Umstellung schlägt fehl: nichts Ungeprüftes bestätigt, sauberer Neuaufbau mit demselben Ausschnitt",
          cap.stats.failedUpdates == 1 && cap.stats.startAttempts == starts0 + 1 && cap.current == moved2,
          "Fehlschläge \(cap.stats.failedUpdates), Neustarts \(cap.stats.startAttempts - starts0)")
    // Halbpunkt-Kante: Notch 38,5 pt, Panelhöhe 519,5 pt
    let scr = NSRect(x: 0, y: 0, width: 1512, height: 982)
    let content = NSRect(x: 376, y: 982 - 38.5 - 519.5, width: 760, height: 519.5)
    let sr = BackdropCapture.sourceRect(contentFrame: content, screenFrame: scr)!
    var maxErr = 0.0
    for v in stride(from: 0.0, through: 1.0, by: 0.05) {
        for u in stride(from: 0.0, through: 1.0, by: 0.25) {
            // Shader: Textur-UV = (Panel-UV − Ursprung) / Größe; Soll: Lage desselben Bildschirmpunkts im erfassten Rechteck.
            let shaderT = ((u - Double(sr.uvOrigin.x)) / Double(sr.uvSize.width), (v - Double(sr.uvOrigin.y)) / Double(sr.uvSize.height))
            let gx = Double(content.minX) + u * Double(content.width), gy = Double(content.maxY) - v * Double(content.height)
            let want = ((gx - Double(scr.minX) - Double(sr.rect.minX)) / Double(sr.rect.width), (Double(scr.maxY) - gy - Double(sr.rect.minY)) / Double(sr.rect.height))
            maxErr = max(maxErr, abs(shaderT.0 - want.0), abs(shaderT.1 - want.1))
        }
    }
    check("B4 Halbpunkt-Kante (y 38,5 pt, Höhe 519,5 pt): Quellrechteck ganzzahlig, UV aus genau diesem Rechteck (Abweichung < 1e-9)",
          sr.rect == CGRect(x: 376, y: 38, width: 760, height: 520) && maxErr < 1e-9,
          "Quelle \(sr.rect), UV-Ursprung y \(f3(Double(sr.uvOrigin.y) * 1000))‰, Höhe \(f3(Double(sr.uvSize.height))), Fehler \(maxErr)")

    c.setDrive(.none)
    var waited = 0.0
    while c.presence != .hidden && waited < 4 { spinLoop(0.05); waited += 0.05 }
    check("Aufräumen: abgetaucht, Aufnahme gestoppt, kein Hintergrund", c.presence == .hidden && !cap.isRunning && r.backdrop == nil)
}

// MARK: Teil 7: Götterspeise v2 – B2, B4, Live-Status

/// IOSurface-gestützter BGRA-Pixelpuffer (wie ScreenCaptureKit ihn liefert), mit Streifenmuster gefüllt.
func makePixelBuffer(width w: Int, height h: Int) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    let b = pb!
    CVPixelBufferLockBaseAddress(b, [])
    let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b)
    for y in 0..<h { for x in 0..<w { let o = y * row + x * 4; let v: UInt8 = ((x / 8 + y / 8) % 2 == 0) ? 230 : 30
        base[o] = v; base[o + 1] = UInt8(truncatingIfNeeded: x); base[o + 2] = UInt8(truncatingIfNeeded: y); base[o + 3] = 255 } }
    CVPixelBufferUnlockBaseAddress(b, [])
    return b
}

func partCaptureV2() {
    print("— Teil 7: Götterspeise v2 – B2 (Schreiben → Veröffentlichen atomar), B4 (Geometrie-Epoche), Live-Status")
    let size = OverlayPosition.untenRechts.panelSize
    let tex = backdrop(surfaceImage(.dark, width: CGFloat(size.width), height: CGFloat(size.height), scale: 2), device: device).texture
    let full = CGSize(width: 1, height: 1)

    // B2 deterministisch: der Slot bleibt „wird beschrieben“, bis das Tor entschieden hat
    let r = try! BubbleRenderer(device: device, shaderSource: newSource)
    let gate = BackdropGate(publish: { b in r.backdrop = b }, commit: { b, l in r.commitBackdropWrite(l, backdrop: b) })
    final class Tok {}
    let tok = Tok()
    let g = gate.prepare()
    _ = gate.activate(stream: ObjectIdentifier(tok), expectedGen: g, uvOrigin: .zero, uvSize: full)
    let l0 = BackdropLease(slot: 0), l1 = BackdropLease(slot: 1)
    check("B2 Schreiber A reserviert Slot 0", r.claimBackdropSlot(l0))
    let t0 = gate.ticket(stream: ObjectIdentifier(tok), displayTime: nil)!
    check("B2 GPU-Kopie fertig, Tor noch nicht entschieden: Schreiber B bekommt Slot 0 NICHT", !r.claimBackdropSlot(l0) && r.backdropSlotState(l0).writing)
    let ok0 = gate.publish(ticket: t0) { RenderBackdrop(texture: tex, lease: l0) }
    let st0 = r.backdropSlotState(l0)
    check("B2 Veröffentlichung übernimmt den Slot in EINEM Abschnitt (nicht mehr beschrieben UND veröffentlicht), danach nicht reservierbar",
          ok0 && !st0.writing && st0.published && !r.claimBackdropSlot(l0))
    check("B2 zweiter Slot reservierbar", r.claimBackdropSlot(l1))
    let t1 = gate.ticket(stream: ObjectIdentifier(tok), displayTime: nil)!
    gate.suspend()   // Umstellung beginnt: Epoche +1
    let ok1 = gate.publish(ticket: t1) { RenderBackdrop(texture: tex, lease: l1) }
    let st1 = r.backdropSlotState(l1)
    check("B2 abgewiesene Veröffentlichung: Slot bleibt bis zur Entscheidung belegt, wird nie veröffentlicht", !ok1 && st1.writing && !st1.published)
    r.finishBackdropWrite(l1)
    check("B2 nach dem Verwerfen: Slot frei", r.claimBackdropSlot(l1))
    r.finishBackdropWrite(l1)

    // B2 unter Last: echter Lieferweg (CVMetalTextureCache, Blit + Mipmaps auf eigener Queue) gegen echte Render-Command-Buffer
    let rs = try! BubbleRenderer(device: device, shaderSource: newSource)
    rs.optics = RenderOptics(jellyEnabled: true, jellyStrength: JellyStrengthSetting.standard)
    let capS = BackdropCapture(renderer: rs, testRun: false, permission: { true }, fps: { 60 }, dryRun: true)
    var reqS = BackdropCapture.Request(displayID: 1, sourceRect: CGRect(x: 872, y: 462, width: 640, height: 520), uvOrigin: .zero, uvSize: full,
                                       fps: 60, excluded: [1, 2], scale: 2)
    capS.apply(reqS)
    let pb = makePixelBuffer(width: 1280, height: 1040)
    let vLock = NSLock()
    var violations: [String] = [], samples = 0
    func audit(_ tag: String) {
        for l in capS.ringLeasesForTest {
            let st = rs.backdropSlotState(l)
            vLock.lock()
            samples += 1
            if st.writing && st.reads > 0 { violations.append("\(tag): Slot \(l.slot) gelesen UND beschrieben") }
            if st.writing && st.published { violations.append("\(tag): Slot \(l.slot) veröffentlicht UND beschrieben") }
            vLock.unlock()
        }
    }
    final class StopFlag { private let l = NSLock(); private var v = false
        var isSet: Bool { l.lock(); defer { l.unlock() }; return v }
        func set() { l.lock(); v = true; l.unlock() } }
    let stopSampler = StopFlag()
    let samplerDone = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
        while !stopSampler.isSet { audit("Sampler"); usleep(40) }
        samplerDone.signal()
    }
    rs.debugUniformPatch = { _ in audit("Render-Frame") }   // mitten im Frame (Lesezugriff gehalten)
    let sim = makeSim(.untenRechts)
    var iterations = 0, moves = 0
    let published0 = capS.gate.published
    while capS.gate.published - published0 < 220 && iterations < 3000 {
        iterations += 1
        if iterations % 37 == 0 {
            // Übergang: Lage wechselt (Tor zu, Epoche +1) und wird bestätigt (Tor auf, Epoche +1)
            reqS.uvOrigin = CGPoint(x: iterations % 74 == 0 ? 0 : 0.01, y: 0)
            capS.apply(reqS); moves += 1
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        if let t = capS.gate.ticket(stream: ObjectIdentifier(capS), displayTime: mach_absolute_time()) { capS.deliverForTest(pixelBuffer: pb, ticket: t) }
        _ = rs.renderOffscreen(sim: sim, colorId: 1, width: 320, height: 260)
    }
    rs.debugUniformPatch = nil
    spinLoop(0.3)
    stopSampler.set()
    samplerDone.wait()
    let published = capS.gate.published - published0
    vLock.lock(); let v = violations; let n = samples; vLock.unlock()
    check("B2 Last: ≥ 200 Übergänge Schreiben → Veröffentlichen mit echten Metal-Command-Buffern, 0 × gleichzeitig gelesen/veröffentlicht und beschrieben",
          published >= 200 && v.isEmpty && n > 1000,
          "\(published) veröffentlicht, \(capS.gate.rejected) verworfen, \(capS.stats.framesSkippedBusy) ausgelassen (Slot belegt), \(moves) Lagewechsel, \(n) Prüfstichproben, Verstöße \(v.count)\(v.first.map { ": " + $0 } ?? "")")
    capS.stop()
    spinLoop(0.1)
    let freed = capS.ringLeasesForTest.allSatisfy { let st = rs.backdropSlotState($0); return !st.writing && !st.published && st.reads == 0 }
    check("B2 nach dem Stopp: kein Slot mehr beschrieben, gelesen oder veröffentlicht", freed && rs.backdrop == nil)

    // B4: zurückgehaltener GPU-Abschluss über suspend → resume (echtes MTLSharedEvent)
    let r2 = try! BubbleRenderer(device: device, shaderSource: newSource)
    let capB = BackdropCapture(renderer: r2, testRun: false, permission: { true }, fps: { 60 }, dryRun: true)
    let reqA = BackdropCapture.Request(displayID: 1, sourceRect: CGRect(x: 100, y: 100, width: 640, height: 520), uvOrigin: CGPoint(x: 0.1, y: 0.2),
                                       uvSize: CGSize(width: 0.8, height: 0.8), fps: 60, excluded: [1], scale: 2)
    capB.apply(reqA)
    let tOld = capB.gate.ticket(stream: ObjectIdentifier(capB), displayTime: nil)!
    let ev = device.makeSharedEvent()!, q = device.makeCommandQueue()!, cb = q.makeCommandBuffer()!
    cb.encodeWaitForEvent(ev, value: 1)
    var heldResult: Bool?
    let held = DispatchSemaphore(value: 0)
    cb.addCompletedHandler { _ in
        heldResult = capB.gate.publish(ticket: tOld) { RenderBackdrop(texture: tex, uvOrigin: (0.1, 0.2), uvSize: (0.8, 0.8)) }
        held.signal()
    }
    cb.commit()
    var moved = reqA
    moved.sourceRect = reqA.sourceRect.offsetBy(dx: 200, dy: 0)
    moved.uvOrigin = CGPoint(x: 0.4, y: 0.5)
    capB.apply(moved)          // Tor zu
    spinLoop(0.1)              // Umstellung bestätigt: Tor mit neuer Lage auf
    let resumed = capB.current == moved && !capB.geometrySuspended
    ev.signaledValue = 1       // erst jetzt darf der alte GPU-Abschluss laufen
    let finished = held.wait(timeout: .now() + 3) == .success
    check("B4 alter GPU-Abschluss (per MTLSharedEvent bis nach suspend → resume zurückgehalten) wird abgewiesen, alte UVs nie veröffentlicht",
          resumed && finished && heldResult == false && r2.backdrop == nil, "Abschluss \(heldResult.map { $0 ? "angenommen" : "abgewiesen" } ?? "offen")")
    let tNil = capB.gate.ticket(stream: ObjectIdentifier(capB), displayTime: nil)
    let tNow = capB.gate.ticket(stream: ObjectIdentifier(capB), displayTime: mach_absolute_time())
    check("B4 nach einer Umstellung: Frame ohne Anzeigezeit abgewiesen, frischer Frame mit neuer UV-Lage angenommen",
          tNil == nil && tNow?.uvOrigin == moved.uvOrigin)
    let okNew = tNow.map { t in capB.gate.publish(ticket: t) { RenderBackdrop(texture: tex, uvOrigin: (0.4, 0.5), uvSize: (0.8, 0.8)) } } ?? false
    check("B4 frischer Frame veröffentlicht mit der gültigen Lage", okNew && r2.backdrop?.uvOrigin.x == 0.4)
    // Überlappend: Lagewechsel ausstehend, dann reine Bildratenänderung -> die letzte Bestätigung öffnet das Tor mit gültiger Geometrie
    var pos2 = moved
    pos2.sourceRect = moved.sourceRect.offsetBy(dx: 0, dy: -60)
    pos2.uvOrigin = CGPoint(x: 0.4, y: 0.3)
    var fps2 = pos2
    fps2.fps = 20
    capB.apply(pos2)
    capB.apply(fps2)
    let midClosed = capB.geometrySuspended && r2.backdrop == nil && capB.gate.ticket(stream: ObjectIdentifier(capB), displayTime: mach_absolute_time()) == nil
    spinLoop(0.1)
    let tAfter = capB.gate.ticket(stream: ObjectIdentifier(capB), displayTime: mach_absolute_time())
    let okAfter = tAfter.map { t in capB.gate.publish(ticket: t) { RenderBackdrop(texture: tex, uvOrigin: (0.4, 0.3), uvSize: (0.8, 0.8)) } } ?? false
    check("B4 überlappend Lagewechsel + Bildrate: Tor bis zur Bestätigung zu, danach mit gültiger Lage offen, frischer Frame angenommen",
          midClosed && capB.current == fps2 && capB.pendingRequest == nil && !capB.geometrySuspended && tAfter?.uvOrigin == pos2.uvOrigin && okAfter,
          "zu während Umstellung \(midClosed), bestätigt \(capB.current == fps2), Ticket \(tAfter.map { "\($0.uvOrigin)" } ?? "nil")")
    capB.stop()

    // Live-Status: starting -> live(60, Retina) -> live(20) -> idle, nur bei echtem Wechsel gemeldet
    let r3 = try! BubbleRenderer(device: device, shaderSource: newSource)
    let capL = BackdropCapture(renderer: r3, testRun: false, permission: { true }, fps: { 60 }, dryRun: true)
    var states: [BackdropCapture.LiveState] = []
    capL.onLiveStateChanged = { states.append($0) }
    capL.apply(reqA)
    let tl = capL.gate.ticket(stream: ObjectIdentifier(capL), displayTime: nil)!
    capL.frameDelivered(gen: tl.gen)
    capL.frameDelivered(gen: tl.gen)
    var slow = reqA
    slow.fps = 20
    capL.apply(slow)
    spinLoop(0.1)
    capL.stop()
    capL.stop()
    check("Live-Status: Start → live (60 Bilder/s, Retina) → live (20) → bereit; je Wechsel genau eine Meldung",
          states == [.starting, .live(fps: 60, retina: true), .live(fps: 20, retina: true), .idle], states.map(\.diagnosticName).joined(separator: " → "))
}

/// Der Shared Event sperrt den echten Blit vor dem ersten GPU-Befehl. stop/deinit
/// treffen damit auch auf einem sehr schnellen Gerät garantiert auf offene Kopien.
func partCaptureTeardown() {
    let renderer = try! BubbleRenderer(device: device, shaderSource: newSource)
    let pb = makePixelBuffer(width: 640, height: 520)
    let request = BackdropCapture.Request(displayID: 1, sourceRect: CGRect(x: 0, y: 0, width: 320, height: 260),
                                          uvOrigin: .zero, uvSize: CGSize(width: 1, height: 1), fps: 60, excluded: [], scale: 2)
    func submit(_ capture: BackdropCapture, waitFor event: MTLSharedEvent? = nil) {
        capture.apply(request)
        let ticket = capture.gate.ticket(stream: ObjectIdentifier(capture), displayTime: nil)!
        capture.deliverForTest(pixelBuffer: pb, ticket: ticket, waitFor: event)
    }
    func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = DispatchTime.now() + 3
        while !condition() && DispatchTime.now() < deadline { usleep(250) }
        return condition()
    }
    let capture = BackdropCapture(renderer: renderer, testRun: true, dryRun: true)
    var stopped = 0
    for _ in 0..<120 {
        let event = device.makeSharedEvent()!
        submit(capture, waitFor: event)
        submit(capture, waitFor: event)
        let overlapping = capture.framesInFlightForTest == 2
        capture.stop()
        let deferred = renderer.backdrop == nil && capture.hasTextureCacheForTest && !capture.ringLeasesForTest.isEmpty
        event.signaledValue = 1
        if waitUntil({ capture.framesInFlightForTest == 0 }), overlapping && deferred,
           capture.ringLeasesForTest.isEmpty && !capture.hasTextureCacheForTest && renderer.backdrop == nil { stopped += 1 }
    }
    check("Stopp mit zwei offenen GPU-Blits, danach Ring und Cache leer", stopped == 120, "\(stopped)/120")
    let event = device.makeSharedEvent()!
    submit(capture, waitFor: event)
    let open = capture.framesInFlightForTest == 1
    capture.stop()
    submit(capture)
    let restarted = capture.framesInFlightForTest == 2
    event.signaledValue = 1
    check("Neustart vor Drain übernimmt den Cache und veröffentlicht den neuen Mipmap-Frame",
          waitUntil({ capture.framesInFlightForTest == 0 }) && open && restarted && capture.hasTextureCacheForTest
          && (renderer.backdrop?.texture.mipmapLevelCount ?? 0) > 1)
    capture.stop()
    _ = capture.framesInFlightForTest

    var destroyed = 0
    for _ in 0..<20 {
        let event = device.makeSharedEvent()!
        var instance: BackdropCapture? = BackdropCapture(renderer: renderer, testRun: true, dryRun: true)
        let isGone = { [weak instance] in instance == nil }
        let drained = instance!.drainProbeForTest()
        submit(instance!, waitFor: event)
        let inFlight = instance!.framesInFlightForTest == 1
        instance = nil
        let deinitialized = isGone() && !drained()
        event.signaledValue = 1
        if waitUntil(drained), deinitialized && inFlight && renderer.backdrop == nil { destroyed += 1 }
    }
    check("deinit bei laufendem GPU-Blit, danach 0 Kopien, leerer Ring und freier Cache", destroyed == 20, "\(destroyed)/20")
    submit(capture)
    check("Frischer Lieferlauf nach Stress veröffentlicht echte Mipmaps",
          waitUntil({ capture.framesInFlightForTest == 0 }) && (renderer.backdrop?.texture.mipmapLevelCount ?? 0) > 1)
    capture.stop()
    check("Nach letztem Drain alle Ressourcen frei", capture.framesInFlightForTest == 0 && capture.ringLeasesForTest.isEmpty
          && !capture.hasTextureCacheForTest && renderer.backdrop == nil)
}

// MARK: Ablauf

switch args[1] {
case "check":
    guard args.count >= 7 else { print("Aufruf: optikcheck check <neu> <referenz> <arbeitsordner> <Quellordner> <F3-Referenz>"); exit(2) }
    let rRef = try! BubbleRenderer(device: device, shaderSource: try! String(contentsOfFile: args[3], encoding: .utf8))
    L10n.resourcesRootOverride = URL(fileURLWithPath: args[5]).deletingLastPathComponent().appendingPathComponent("Resources")
    checkD2(referenceURL: URL(fileURLWithPath: args[4]).appendingPathComponent("Shaders-D1.metal"))
    writeD2Comparison(to: URL(fileURLWithPath: args[4]).appendingPathComponent("d2-vergleich.png"))
    partMac()
    partLight(ref: rRef)
    partJelly(reference: try! BubbleRenderer(device: device, shaderSource: String(contentsOfFile: args[6], encoding: .utf8)))
    partBrowserJelly()
    partClickThrough()
    partSources(args[5])
    partFix()
    partCaptureV2()
    partCaptureTeardown()
    if args.count >= 8 { partCustomColor(preRef: try! BubbleRenderer(device: device, shaderSource: String(contentsOfFile: args[7], encoding: .utf8))) }
    print("Bitvergleiche erst in einer Wiederholung gleich (GPU-Fremdlast, siehe bitEqualPair): \(gpuRetriedPairs.count)"
          + (gpuRetriedPairs.isEmpty ? "" : " \(gpuRetriedPairs.prefix(8))"))
    print("optikcheck: \(failures == 0 ? "BESTANDEN" : "FEHLGESCHLAGEN") (\(passes)/\(passes + failures))")
    exit(failures == 0 ? 0 : 1)
case "standardvergleich":
    writeDefaultsComparison(to: URL(fileURLWithPath: args[3]))
    exit(failures == 0 ? 0 : 1)
case "belege":
    writeBelege(to: URL(fileURLWithPath: args[3]))
case "eigenefarbe":
    writeCustomColorSheet(to: URL(fileURLWithPath: args[3]))
case "eigenefarbe-check":
    // Nur Teil 8 (schnell): optikcheck eigenefarbe-check <Shaders.metal> <Shader vor der eigenen Farbe>
    partCustomColor(preRef: try! BubbleRenderer(device: device, shaderSource: String(contentsOfFile: args[3], encoding: .utf8)))
    print("optikcheck eigene Farbe: \(failures == 0 ? "BESTANDEN" : "FEHLGESCHLAGEN") (\(passes)/\(passes + failures))")
    exit(failures == 0 ? 0 : 1)
case "determinismus":
    // Nur Entwicklung: dieselbe Standardszene wiederholt rendern und gegen den ersten Frame vergleichen.
    var bad = 0, maxBytes = 0, examples: [String] = []
    for (name, sim, color) in [("unten-rechts", makeSim(.untenRechts), 0), ("oben-mitte Notch", makeSim(.obenMitte, notch: 186), 2), ("oben-links", makeSim(.obenLinks), 3)] {
        let first = render(rNew, sim, color: color)
        for k in 0..<60 {
            let f = render(rNew, sim, color: color)
            let d = zip(f.raw, first.raw).filter { $0 != $1 }.count
            if d > 0 {
                bad += 1; maxBytes = max(maxBytes, d)
                var maxDelta = 0
                for (a, b) in zip(f.raw, first.raw) { maxDelta = max(maxDelta, abs(Int(a) - Int(b))) }
                if examples.count < 6 { examples.append("\(name) #\(k): \(d) Bytes, max Δ \(maxDelta)") }
            }
        }
    }
    print("Determinismus: \(bad)/180 Frames abweichend, max \(maxBytes) Bytes; \(examples)")
case "probe":
    // Nur Entwicklung: Einzelbilder zum Nachsehen (Messlinie, Licht-Varianten).
    let p = OverlayPosition.untenRechts, z = p.panelSize, sim = makeSim(p)
    do {
        let hd = head(sim)
        let lineX = CGFloat(hd.c.x + hd.r * 0.35)
        let limg = surfaceImage(.light, width: CGFloat(z.width), height: CGFloat(z.height), scale: 2, line: lineX)
        let f = render(rNew, sim, color: 2, optics: RenderOptics(jellyEnabled: true, jellyStrength: JellyStrengthSetting.standard), backdrop: backdrop(limg, device: device))
        savePNG(f.image, URL(fileURLWithPath: args[3] + "/probe-linie.png"))
    }
    for s in Surface.allCases {
        let img = surfaceImage(s, width: CGFloat(z.width), height: CGFloat(z.height), scale: 2)
        for lm in [LightMode.standard, .autoEdge] {
            for c in [3, 1] {
                let f = render(rNew, sim, color: c, optics: RenderOptics(lightMode: lm, jellyEnabled: true, jellyStrength: JellyStrengthSetting.standard), backdrop: backdrop(img, device: device))
                savePNG(composite(f.image, over: img), URL(fileURLWithPath: args[3] + "/probe-\(s.rawValue)-\(lm.rawValue)-\(c).png"))
            }
        }
    }
default:
    print("unbekannter Befehl \(args[1])"); exit(2)
}
