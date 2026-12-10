import Cocoa
import Metal

// Teil 8: Eigene Farbe (Farb-ID 6).
//  a) Die 6 festen Farben rendern mit dem neuen Shader bitgleich zum Shader vor der eigenen Farbe (4e4b286): klassisches Gel,
//     Licht „Passend zur Position“, Götterspeise (Standard-Rahmenschatten und Variante B), Notch, Symbole, Bauch-Ablage.
//  b) Wunschfarben (hell, dunkel, Pastell, Weiß, Schwarz …): eigene Pipelines aktiv, 0 NaN/Inf, 0 Außenpixel, Silhouette wie die
//     festen Farben, lesbares Gesicht (Tinte deutlich dunkler als der Kopf), kein weißer Klecks.
//  c) Hex-Speicherung, Validierung und Palette (endlich, geklemmt).
// Beleg: `optikcheck eigenefarbe <Shaders.metal> <ausgabeordner>` schreibt eigene-farben-bogen.png.

let customSamples: [(name: String, hex: String)] = [
    ("Violett", "#8B5CF6"), ("Pastellrosa", "#F472B6"), ("Eisblau/Türkis", "#38BDF8"), ("Beere dunkel", "#3B0764"),
    ("Nachtblau", "#1E1B4B"), ("Creme-Weiß", "#F8FAFC"), ("Weiß", "#FFFFFF"), ("Schwarz", "#000000"), ("Fast schwarz", "#111111"),
    ("Koralle", "#FB7185"), ("Gold", "#EAB308"), ("Grau", "#808080"), ("Grün", "#22C55E")
]

/// Gesicht: Tintenpixel aus einem Lava-Frame derselben Szene (Lava-Kopf hell, Tinte fast schwarz, gleiche Geometrie).
/// Liefert mittlere Helligkeit (0…255) der Tinte im geprüften Frame und den Median des übrigen Kopfes (0,85 Kopfradien).
func faceContrast(_ f: Frame, lava: Frame, _ sim: BubbleSim, scale: Double = 2) -> (ink: Double, head: Double, bright: Double) {
    let hd = head(sim)
    func luma(_ raw: [UInt8], _ i: Int) -> Double { 0.0722 * Double(raw[i]) + 0.7152 * Double(raw[i + 1]) + 0.2126 * Double(raw[i + 2]) }   // BGRA
    var ink: [Double] = [], body: [Double] = []
    let cx = hd.c.x * scale, cy = hd.c.y * scale, rr = 0.85 * hd.r * scale
    for y in max(1, Int(cy - rr))..<min(f.h - 1, Int(cy + rr)) {
        for x in max(1, Int(cx - rr))..<min(f.w - 1, Int(cx + rr)) {
            let dx = Double(x) - cx, dy = Double(y) - cy
            guard dx * dx + dy * dy <= rr * rr else { continue }
            let i = (y * f.w + x) * 4
            guard f.raw[i + 3] == 255, lava.raw[i + 3] == 255 else { continue }
            // Kern der Tinte: Pixel samt 4 Nachbarn im Lava-Frame dunkel (ohne Kantenpixel).
            let core = [i, i - 4, i + 4, i - f.w * 4, i + f.w * 4].allSatisfy { luma(lava.raw, $0) < 22 }
            if core { ink.append(luma(f.raw, i)) } else if luma(lava.raw, i) > 60 { body.append(luma(f.raw, i)) }
        }
    }
    body.sort()
    let bright = Double(body.filter { $0 > 250 }.count) / Double(max(1, body.count))
    return (ink.reduce(0, +) / Double(max(1, ink.count)), body.isEmpty ? 0 : body[body.count / 2], bright)
}

func partCustomColor(preRef: BubbleRenderer) {
    print("— Teil 8: Eigene Farbe (Farb-ID 6)")
    rNew.waitForOwnColor()   // Prüfung der fertigen Pipelines (die App wartet nie, siehe fixcheck menu M)
    let scenes: [(String, BubbleSim)] = [
        ("unten-rechts Plappern", makeSim(.untenRechts)), ("oben-links Schreien", makeSim(.obenLinks, "schreien")),
        ("oben-mitte Notch Grübeln", makeSim(.obenMitte, "gruebeln", notch: 186)), ("links-mitte Hä?", makeSim(.linksMitte, "fragezeichen")),
        ("unten-mitte Ruhe groß", makeSim(.untenMitte, "ruhe", size: .large))
    ]
    let strength = JellyStrengthSetting.standard
    func surface(_ s: Surface, _ sim: BubbleSim) -> RenderBackdrop {
        let z = sim.position.panelSize
        return backdrop(surfaceImage(s, width: CGFloat(z.width * sim.figureScale), height: CGFloat(z.height * sim.figureScale), scale: 2), device: device)
    }
    let opticsVariants: [(String, RenderOptics, Surface?)] = [
        ("Gel", .standard, nil),
        ("Gel Licht passend", RenderOptics(lightMode: .autoEdge), nil),
        ("Gel Variante B", RenderOptics(bezelShadow: .legacyVariantB), nil),
        ("F3 hell", RenderOptics(jellyEnabled: true, jellyStrength: strength), .light),
        ("F3 dunkel Variante B", RenderOptics(jellyEnabled: true, jellyStrength: strength, bezelShadow: .legacyVariantB), .dark),
        ("F3 dunkel Licht passend", RenderOptics(lightMode: .autoEdge, jellyEnabled: true, jellyStrength: strength), .dark)
    ]

    // a) Bitgleichheit der festen Farben
    var compared = 0, differing: [String] = [], badHDR = 0
    for (sn, sim) in scenes {
        for (on, optics, surf) in opticsVariants {
            let bd = surf.map { surface($0, sim) }
            for color in 0..<6 {
                let pair = bitEqualPair("\(sn) · \(on) · \(colorNames[color]!)", { render(rNew, sim, color: color, optics: optics, backdrop: bd) },
                                        { render(preRef, sim, color: color, optics: optics, backdrop: bd) })
                compared += 1
                badHDR += pair.a.hdrBad
                if !pair.equal { differing.append("\(sn) · \(on) · \(colorNames[color]!)") }
            }
        }
    }
    check("6 feste Farben bitgleich zum Shader vor der eigenen Farbe (4e4b286): \(compared) Frames (5 Szenen × 6 Optiken × 6 Farben)",
          differing.isEmpty && badHDR == 0, differing.isEmpty ? "0 abweichend, 0 NaN/Inf" : "abweichend: \(differing.prefix(6))")

    // Bauch-Ablage (eine Datei im Bauch): klassisch und Götterspeise.
    let tile: CGImage = {
        let ctx = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1)); ctx.fill(CGRect(x: 8, y: 8, width: 112, height: 112))
        ctx.setFillColor(CGColor(srgbRed: 0.15, green: 0.35, blue: 0.85, alpha: 1)); ctx.fill(CGRect(x: 20, y: 70, width: 88, height: 12))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.22, alpha: 1)); ctx.fill(CGRect(x: 20, y: 44, width: 70, height: 8))
        return ctx.makeImage()!
    }()
    func withBelly<T>(_ sim: BubbleSim, _ body: () -> T) -> T {
        let a = sim.bellyAnchor(index: 0, count: 1)
        var u = [SIMD4<Float>](repeating: .zero, count: 17)
        u[0].x = 1
        u[1] = SIMD4(Float(a.x), Float(a.y), 0.22, 0.22)
        u[2] = SIMD4(1, 0, 0, 0)
        for r in [rNew, preRef] { r.setBellyTiles([tile]); r.bellyUniforms = u }
        defer { for r in [rNew, preRef] { r.setBellyTiles([]); r.bellyUniforms = [] } }
        return body()
    }
    var bellyCompared = 0, bellyRenders = 0, bellyDiff: [String] = []
    let framesBefore = rNew.bellyFrames
    for (sn, sim) in [scenes[0], scenes[4]] {
        withBelly(sim) {
            for (on, optics, surf) in [opticsVariants[0], opticsVariants[3], opticsVariants[4]] {
                let bd = surf.map { surface($0, sim) }
                for color in 0..<6 {
                    let pair = bitEqualPair("Bauch \(sn) · \(on) · \(colorNames[color]!)", { render(rNew, sim, color: color, optics: optics, backdrop: bd) },
                                            { render(preRef, sim, color: color, optics: optics, backdrop: bd) })
                    bellyCompared += 1
                    bellyRenders += pair.renders   // Wiederholungen zeichnen den Bauch ebenfalls (Zähler unten)
                    if !pair.equal { bellyDiff.append("\(sn) · \(on) · \(colorNames[color]!)") }
                }
            }
        }
    }
    check("Bauch-Ablage: 6 feste Farben bitgleich zu 4e4b286 (\(bellyCompared) Frames, Gel + F3, Standard + Variante B)",
          bellyDiff.isEmpty && rNew.bellyFrames - framesBefore == bellyRenders, bellyDiff.isEmpty ? "" : "abweichend: \(bellyDiff.prefix(6))")

    // b) Wunschfarben
    let lava = { (sim: BubbleSim, o: RenderOptics, bd: RenderBackdrop?) in render(rNew, sim, color: 3, optics: o, backdrop: bd) }
    var nan = 0, outside = 0, alphaDiff = 0, sameAsLava: [String] = [], unreadable: [String] = [], blown: [String] = [], n = 0
    var faceReport: [String] = []
    for (sn, sim) in [scenes[0], scenes[1], scenes[2]] {
        for (on, optics, surf) in [opticsVariants[0], opticsVariants[3], opticsVariants[4]] {
            let bd = surf.map { surface($0, sim) }
            let ref = lava(sim, optics, bd)
            for s in customSamples {
                let c = CustomBubbleColor(hex: s.hex)!
                let f = render(rNew, sim, color: CustomBubbleColor.colorId, optics: optics, backdrop: bd, custom: c)
                n += 1
                nan += f.hdrBad
                let e = edgeStats(f, ref: ref)
                outside += e.outside; alphaDiff += e.alphaDiff
                if f.raw == ref.raw { sameAsLava.append("\(s.name) \(on)") }
                if sn == scenes[0].0 {
                    let fc = faceContrast(f, lava: ref, sim)
                    if fc.ink > 45 || fc.head - fc.ink < 30 { unreadable.append("\(s.name) \(on): Tinte \(f2(fc.ink)) Kopf \(f2(fc.head))") }
                    if fc.bright > 0.30 { blown.append("\(s.name) \(on): \(Int(fc.bright * 100)) % > 250") }
                    faceReport.append("\(s.name) \(on) \(Int(fc.ink))/\(Int(fc.head))")
                }
            }
        }
    }
    check("Eigene Pipelines (Kompilationseinheit SUPERBUBBLE_CUSTOM_PASS) aktiv, einmalig \(f2(rNew.stats.ownColorCompileMs)) ms",
          rNew.ownColorReady && sameAsLava.isEmpty, sameAsLava.isEmpty ? "" : "wie Lava gerendert: \(sameAsLava.prefix(4))")
    check("\(customSamples.count) Wunschfarben × Gel/F3 hell/F3 dunkel × 3 Szenen: 0 NaN/Inf, 0 Außenpixel, Silhouette = feste Farben (\(n) Frames)",
          nan == 0 && outside == 0 && alphaDiff == 0, "NaN/Inf \(nan), außen \(outside), Alpha-Abweichungen \(alphaDiff)")
    check("Gesicht lesbar (Tinte ≤ 45 und ≥ 30 dunkler als der Kopf), auch bei Weiß und Schwarz", unreadable.isEmpty,
          unreadable.isEmpty ? "" : unreadable.joined(separator: "; "))
    print("    Tinte/Kopf-Median (0–255): " + faceReport.joined(separator: ", "))
    check("Kein weißer Klecks: höchstens 30 % des Kopfes > 250", blown.isEmpty, blown.joined(separator: "; "))

    // Wut glüht auch bei eigener Farbe ins Rot (Schreien-Szene: Kopf röter als in Ruhe bei Türkis).
    do {
        let c = CustomBubbleColor(hex: "#38BDF8")!
        let calm = render(rNew, scenes[0].1, color: 6, custom: c), angry = render(rNew, scenes[1].1, color: 6, custom: c)
        func redShare(_ f: Frame, _ sim: BubbleSim) -> Double {
            let hd = head(sim); var r = 0.0, b = 0.0
            let cx = hd.c.x * 2, cy = hd.c.y * 2, rr = 0.7 * hd.r * 2
            for y in max(0, Int(cy - rr))..<min(f.h, Int(cy + rr)) { for x in max(0, Int(cx - rr))..<min(f.w, Int(cx + rr)) {
                let i = (y * f.w + x) * 4; guard f.raw[i + 3] == 255 else { continue }
                r += Double(f.raw[i + 2]); b += Double(f.raw[i])
            } }
            return r / max(1, r + b)
        }
        let a = redShare(calm, scenes[0].1), w = redShare(angry, scenes[1].1)
        check("Wut/Schreien: Türkis glüht ins Wut-Rot (Rotanteil Kopf \(f2(a)) → \(f2(w)))", w > a + 0.25)
    }

    // c) Speicherung, Validierung, Palette
    let d = MemoryDefaults()
    let fallback = CustomBubbleColor.stored(in: d) == .standard
    d.set("#0a0B0c", forKey: CustomBubbleColor.defaultsKey)
    let parsed = CustomBubbleColor.stored(in: d) == CustomBubbleColor(red: 10 / 255, green: 11 / 255, blue: 12 / 255)
    var invalidOK = true
    for bad: Any in ["", "#12345", "#1234567", "zzzzzz", "#GG0000", " # 00ff00", 123, 4.5, true] {
        d.set(bad, forKey: CustomBubbleColor.defaultsKey)
        if CustomBubbleColor.stored(in: d) != .standard { invalidOK = false }
    }
    let clamp = CustomBubbleColor(red: .nan, green: .infinity, blue: -3)
    let ids = [CustomBubbleColor.validColorId(6), CustomBubbleColor.validColorId(0), CustomBubbleColor.validColorId(7),
               CustomBubbleColor.validColorId(-1), CustomBubbleColor.validColorId("6"), CustomBubbleColor.validColorId(nil)]
    check("Hex-Speicherung: fehlend/ungültig → #8B5CF6, gültig → genau dieser Wert, NaN/±∞ geklemmt, Farb-IDs 0…6 (sonst Lava)",
          fallback && parsed && invalidOK && CustomBubbleColor.standard.hex == "#8B5CF6" && clamp.hex == "#00FF00"
          && CustomBubbleColor(hex: " 8b5cf6 ")?.hex == "#8B5CF6" && ids == [6, 0, 3, 3, 3, 3],
          "IDs \(ids), Klemmung \(clamp.hex)")
    var paletteOK = true, absorptionRange = (lo: 9.0, hi: 0.0)
    for hex in customSamples.map(\.hex) + ["#FF0000", "#00FF00", "#0000FF", "#010101", "#FEFEFE"] {
        let u = CustomBubbleColor(hex: hex)!.shaderUniforms()
        if u.count != CustomBubbleColor.shaderVec4Count * 4 || u.contains(where: { !$0.isFinite || $0 < 0 }) { paletteOK = false }
        for k in 44..<47 { absorptionRange = (min(absorptionRange.lo, Double(u[k])), max(absorptionRange.hi, Double(u[k]))) }
    }
    check("Palette: \(CustomBubbleColor.shaderVec4Count) float4, endlich, ≥ 0; Absorption in [0,05; 7] (gemessen \(f2(absorptionRange.lo))…\(f2(absorptionRange.hi)))",
          paletteOK && absorptionRange.lo >= 0.05 && absorptionRange.hi <= 7)
    check("Uniform-Layout: BodyUniforms.own beginnt nach bezel, Gesamtlänge \(BubbleRenderer.uniformFloatCount * 4) Byte",
          BubbleRenderer.ownColorOffset == (BubbleSim.uniformVec4Count + BubbleRenderer.opticsVec4Count) * 4
          && BubbleRenderer.uniformFloatCount == BubbleRenderer.ownColorOffset + CustomBubbleColor.shaderVec4Count * 4
          && newSource.contains("float4 own[13];"))
}

// MARK: Beleg: Vergleichsbogen

func writeCustomColorSheet(to dir: URL) {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    rNew.waitForOwnColor()
    let sim = makeSim(.untenRechts)
    let z = sim.position.panelSize
    let rows: [(String, Int, CustomBubbleColor?)] = [("Lava (Referenz)", 3, nil), ("Himbeere (Referenz)", 5, nil)]
        + [("Violett #8B5CF6", 6, CustomBubbleColor(hex: "#8B5CF6")), ("Pastellrosa #F472B6", 6, CustomBubbleColor(hex: "#F472B6")),
           ("Eisblau/Türkis #38BDF8", 6, CustomBubbleColor(hex: "#38BDF8")), ("Beere dunkel #3B0764", 6, CustomBubbleColor(hex: "#3B0764")),
           ("Nachtblau #1E1B4B", 6, CustomBubbleColor(hex: "#1E1B4B")), ("Creme-Weiß #F8FAFC", 6, CustomBubbleColor(hex: "#F8FAFC")),
           ("Schwarz #000000", 6, CustomBubbleColor(hex: "#000000")), ("Gold #EAB308", 6, CustomBubbleColor(hex: "#EAB308"))]
    let cols: [(String, Surface, Bool)] = [("Gel · helles Fenster", .light, false), ("Gel · dunkler Editor", .dark, false),
                                           ("Lichtbrechung · helles Fenster", .light, true), ("Lichtbrechung · dunkler Editor", .dark, true)]
    let bgs = Dictionary(uniqueKeysWithValues: Surface.allCases.map { ($0, surfaceImage($0, width: CGFloat(z.width), height: CGFloat(z.height), scale: 2)) })
    // Ausschnitt: Figur (Alpha eines Lava-Frames) mit 48 px Rand, damit die Farben groß genug zu beurteilen sind.
    let mask = render(rNew, sim, color: 3)
    var x0 = mask.w, y0 = mask.h, x1 = 0, y1 = 0
    for y in 0..<mask.h { for x in 0..<mask.w where mask.raw[(y * mask.w + x) * 4 + 3] > 0 {
        x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y)
    } }
    let crop = CGRect(x: max(0, x0 - 48), y: max(0, y0 - 48), width: min(mask.w, x1 + 49) - max(0, x0 - 48), height: min(mask.h, y1 + 49) - max(0, y0 - 48))
    let tw = Int(crop.width), th = Int(crop.height), labelW = 360, headH = 140, gap = 16
    let W = labelW + cols.count * (tw + gap) + gap, H = headH + rows.count * (th + gap) + gap
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    func text(_ s: String, _ x: Int, _ y: Int, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = .white) {
        (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }
    text("Superbubble · Eigene Farbe (Farb-ID 6) neben Lava und Himbeere · echte Metal-Frames, 2×", gap, H - 56, 30, .bold)
    for (ci, col) in cols.enumerated() { text(col.0, labelW + ci * (tw + gap), H - headH + 22, 24, .semibold, NSColor(white: 0.8, alpha: 1)) }
    for (ri, row) in rows.enumerated() {
        let y = H - headH - (ri + 1) * (th + gap)
        text(row.0, gap, y + th / 2 - 14, 26, .semibold)
        if let c = row.2 {
            ctx.setFillColor(CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1))
            ctx.fill(CGRect(x: gap, y: y + th / 2 - 64, width: 60, height: 36))
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.5)); ctx.stroke(CGRect(x: gap, y: y + th / 2 - 64, width: 60, height: 36))
        }
        for (ci, col) in cols.enumerated() {
            let bg = bgs[col.1]!
            let optics = col.2 ? RenderOptics(jellyEnabled: true, jellyStrength: JellyStrengthSetting.standard) : .standard
            let f = render(rNew, sim, color: row.1, optics: optics, backdrop: col.2 ? backdrop(bg, device: device) : nil, custom: row.2 ?? .standard)
            ctx.draw(composite(f.image, over: bg).cropping(to: crop)!, in: CGRect(x: labelW + ci * (tw + gap), y: y, width: tw, height: th))
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    savePNG(ctx.makeImage()!, dir.appendingPathComponent("eigene-farben-bogen.png"))
    print("Beleg: \(dir.appendingPathComponent("eigene-farben-bogen.png").path) (\(W)×\(H))")
}
