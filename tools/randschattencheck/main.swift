import Cocoa
import Metal
import MetalKit
import ImageIO

// 3D-Rahmen- & Notch-Schatten auf der Figur (Aufruf über run.sh / beleg.sh):
//   randschattencheck check <Shaders.metal> <Referenz.metal> <arbeitsordner>
//   randschattencheck beleg <Shaders.metal> <Referenz.metal> <arbeitsordner> <ausgabe> <Shaders-23e486a.metal> <Referenzname>
// Produktionsrenderer, deterministische Posen, echte MSAA-Kanten. Zusätzlich übersetzt das Werkzeug vier Prüfvarianten des
// aktuellen Shaders (nur im Speicher, per eindeutigem Textersatz): ohne Rahmenlicht, nur Schlagschatten, nur Umgebungs-
// verdeckung, Notch ohne offene Menüleiste. Eine fünfte Variante gibt statt der Farbe Messwerte aus (NaN/Inf, Wertebereich,
// betroffene Rechenpfade, verdeckter Anteil und Normalenrichtung).
let args = CommandLine.arguments
guard (args.count == 5 && args[1] == "check") || (args.count == 8 && args[1] == "beleg") else {
    print("Aufruf: randschattencheck check|beleg <Shaders.metal> <Referenz.metal> <arbeitsordner> [Ausgabe Shaders-23e486a Referenzname]"); exit(64)
}
let mode = args[1]
let work = URL(fileURLWithPath: args[4], isDirectory: true)
try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)

var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func p0(_ x: Double) -> String { String(format: "%.0f %%", 100 * x) }
func f1(_ x: Double) -> String { String(format: "%.1f", x) }
func f3(_ x: Double) -> String { String(format: "%.3f", x) }

let device = MTLCreateSystemDefaultDevice()!
let shaderSource = try! String(contentsOfFile: args[2], encoding: .utf8)
let newRenderer = try! BubbleRenderer(device: device, shaderSource: shaderSource)
let refRenderer = try! BubbleRenderer(device: device, shaderSource: try! String(contentsOfFile: args[3], encoding: .utf8))
let scale = 2.0, dt = 1.0 / 60
let n4 = BubbleSim.uniformVec4Count * 4
let edgeIndex = BubbleSim.edgeAOOffset     // letzter float4 = edgeAO

// MARK: Prüfvarianten des aktuellen Shaders

/// Ersetzt jeden Ausschnitt genau einmal, sonst Abbruch (die Variante passt dann nicht mehr zum Shader).
func variant(_ name: String, _ patches: [(String, String)]) -> BubbleRenderer {
    var s = shaderSource
    for (old, new) in patches {
        let n = s.components(separatedBy: old).count - 1
        guard n == 1 else { print("FEHLER: Prüfvariante \(name): Ausschnitt \(n)× statt 1× gefunden: \(old.prefix(70))"); exit(1) }
        s = s.replacingOccurrences(of: old, with: new)
    }
    return try! BubbleRenderer(device: device, shaderSource: s)
}
let bezelReturn = "    return {visibility, 1.f - BEZEL_AO_GAIN * saturate(blocked)};"
let customReturn = "return {direct, 1.f - saturate(BEZEL_AO_GAIN * strength * saturate(blocked))};"
let noBezel = variant("ohne Rahmenlicht", [(bezelReturn, "return {1.f, 1.f};"), (customReturn, "return {1.f, 1.f};")])
let directOnly = variant("nur Schlagschatten", [(bezelReturn, "return {visibility, 1.f};")])
let aoOnly = variant("nur Umgebungsverdeckung", [(bezelReturn, "return {1.f, 1.f - BEZEL_AO_GAIN * saturate(blocked)};")])
let closedNotch = variant("Notch ohne Menüleiste", [("constant float BEZEL_MENU        = 0.438461538f;", "constant float BEZEL_MENU        = 0.f;")])
// Messvariante: body_fs schreibt Messwerte statt der Farbe, final_fs reicht sie ohne Bloom/Tonemapping durch (BGRA8 linear).
let bodyOut = "    o.color = float4(c * uEncode, 1.);"
let finalOut = "    if (blobMask <= 0.001) {\n        return float4(0.0);\n    }\n"
func probe(_ name: String, _ value: String) -> BubbleRenderer {
    variant(name, [(bodyOut, "    o.color = \(value);"),
                   (finalOut, finalOut + "    return float4(src.sample(mipSampler, uv, level(0.0)).rgb, 1.0) * blobMask;\n")])
}
// R = NaN/Inf in Farbe oder Rahmenlicht bzw. Wert außerhalb 0..1 (bitweise geprüft, unabhängig von Fast-Math),
// G = Empfänger vor der Rahmenvorderfläche (p.z > Vorderfläche), B = hinter der Rückfläche (p.z < BEZEL_BACK).
// Vor der Rahmenschattierung einfügen, unabhängig von der Spezialisierung des Körper-Shaders.
let probeAnchor = "struct BezelLight {"
let flagProbe = variant("Messwerte NaN", [
    (probeAnchor, "static bool probeBad(float x) { return (as_type<uint>(x) & 0x7f800000u) == 0x7f800000u; }\n" + probeAnchor),
    (bodyOut, """
        bool invalid = probeBad(c.x) || probeBad(c.y) || probeBad(c.z) || probeBad(bezel.direct) || probeBad(bezel.ambient)
            || probeBad(ambient) || probeBad(diffuseFill)
            || bezel.direct < 0.f || bezel.direct > 1.f || bezel.ambient < 0.f || bezel.ambient > 1.f;
        float frontZ = (U.bezel.w > 0.f ? U.bezel.z : BEZEL_TOP) + (U.sym.w > 0.f ? BEZEL_NOTCH_EXTRA : 0.f);
        bool beyond = in.world.z < BEZEL_BACK;
        o.color = float4(invalid ? 1.f : 0.f, in.world.z > frontZ ? 1.f : 0.f, beyond ? 1.f : 0.f, 1.f);
    """),
    (finalOut, finalOut + "    return float4(src.sample(mipSampler, uv, level(0.0)).rgb, 1.0) * blobMask;\n")])
// R = verdeckter Anteil 1 − ambient (nach Gewicht), G/B = Normale x/y (Welt, y nach oben) als 0,5 + 0,5 · n.
let aoProbe = probe("Messwerte AO", "float4(1.f - bezel.ambient, .5f + .5f * n.x, .5f + .5f * n.y, 1.f)")
// Die Grenzwerte für Flankenprofil und Resthelligkeit wurden mit Variante B gemessen.
for renderer in [directOnly, aoOnly, aoProbe] { renderer.optics.bezelShadow = .legacyVariantB }

final class Drawer: NSObject, MTKViewDelegate {
    var renderer: BubbleRenderer!
    var sim = BubbleSim()
    var url: URL?
    var colorId = 3
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) { renderer.render(in: view, sim: sim, colorId: colorId, captureURL: url) }
}
let drawer = Drawer()
var holders: [NSWindow] = []
var views: [String: MTKView] = [:]
func view(_ size: (width: Double, height: Double)) -> MTKView {
    let k = "\(size.width)x\(size.height)"
    if let v = views[k] { return v }
    let v = MTKView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height), device: device)
    v.colorPixelFormat = BubbleRenderer.drawableFormat
    v.depthStencilPixelFormat = .invalid
    v.framebufferOnly = true
    v.autoResizeDrawable = false
    v.drawableSize = CGSize(width: size.width * scale, height: size.height * scale)
    v.isPaused = true
    v.enableSetNeedsDisplay = false
    v.delegate = drawer
    (v.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    let holder = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)   // nie gezeigt
    holder.isOpaque = false
    holder.contentView = v
    holders.append(holder)
    views[k] = v
    return v
}

struct Img { let px: [UInt8]; let w: Int; let h: Int; let cg: CGImage }
func load(_ url: URL) -> Img {
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else {
        print("FEHLER: Frame nicht geschrieben: \(url.lastPathComponent)"); exit(1)
    }
    var px = [UInt8](repeating: 0, count: i.width * i.height * 4)
    let ctx = CGContext(data: &px, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
    return Img(px: px, w: i.width, h: i.height, cg: i)
}
var shotNo = 0
func render(_ u: [Float], _ r: BubbleRenderer, _ p: OverlayPosition, _ name: String) -> Img {
    shotNo += 1
    let url = work.appendingPathComponent(String(format: "%03d-%@.png", shotNo, name))
    drawer.renderer = r; drawer.url = url
    r.debugUniformPatch = { x in x = u }
    let before = r.stats.capturesWritten
    view(p.panelSize).draw()
    let t0 = Date()
    while r.stats.capturesWritten == before && Date().timeIntervalSince(t0) < 3 { usleep(2000) }
    r.flushCaptures()
    r.debugUniformPatch = nil
    guard r.stats.capturesWritten > before else { fatalError("Kein neuer Frame: \(name)") }
    return load(url)
}

/// Ruhe-Szene: ganz oben, wach, ohne Pegel, ausgeschwungen (5 s). notch > 0: oben-mitte unter einer Notch dieser Breite.
func restScene(_ p: OverlayPosition, colorId: Int, notch: Double = 0, edge: Bool = true) -> (u: [Float], sim: BubbleSim) {
    let sim = BubbleSim()
    sim.position = p
    sim.layout(width: p.panelSize.width, height: p.panelSize.height)
    sim.notchWidthPoints = notch
    sim.edgeContactShadow = edge
    for k in 0..<300 {
        sim.setDrive(.speaking)
        sim.applyInput(level: 0, syllable: 0, pitchTilt: 0, mouse: (-500, -500), mouseDown: false, nowMs: Double(k + 1) * 1000 / 60)
        sim.advanceClock(by: dt)
        _ = sim.physics(dt)
    }
    var u = [Float](repeating: 0, count: n4)
    sim.fillUniforms(&u, colorId: colorId)
    return (u, sim)
}
func withoutEdge(_ u: [Float]) -> [Float] { var v = u; for i in edgeIndex..<(edgeIndex + 4) { v[i] = 0 }; return v }

// MARK: Bildmessung

func alpha(_ im: Img, _ x: Int, _ y: Int) -> Int { Int(im.px[4 * (y * im.w + x) + 3]) }
func lumaAt(_ im: Img, _ x: Int, _ y: Int) -> Double {
    let i = 4 * (y * im.w + x)
    return 0.2126 * Double(im.px[i]) + 0.7152 * Double(im.px[i + 1]) + 0.0722 * Double(im.px[i + 2])
}
/// Mittlere Helligkeit (0…255) deckender Pixel in einem Rechteck (Punkte, Ursprung oben links).
func luma(_ im: Img, _ r: CGRect) -> (l: Double, n: Int) {
    var sum = 0.0, n = 0
    let x0 = max(0, Int(r.minX * scale)), x1 = min(im.w, Int(r.maxX * scale)), y0 = max(0, Int(r.minY * scale)), y1 = min(im.h, Int(r.maxY * scale))
    guard x0 < x1, y0 < y1 else { return (-1, 0) }
    for y in y0..<y1 { for x in x0..<x1 where alpha(im, x, y) == 255 { sum += lumaAt(im, x, y); n += 1 } }
    return (n > 0 ? sum / Double(n) : -1, n)
}
/// Streifen der Breite `w` Punkte an einer Kante (edgeX/edgeY = ±1) des Panels, `from` Punkte von der Kante entfernt.
func strip(_ p: OverlayPosition, x: Int, y: Int, _ w: Double, from: Double = 0) -> CGRect {
    let s = p.panelSize
    if x == 1 { return CGRect(x: s.width - from - w, y: 0, width: w, height: s.height) }
    if x == -1 { return CGRect(x: from, y: 0, width: w, height: s.height) }
    if y == 1 { return CGRect(x: 0, y: from, width: s.width, height: w) }
    return CGRect(x: 0, y: s.height - from - w, width: s.width, height: w)
}
func edges(_ p: OverlayPosition) -> [(x: Int, y: Int)] {
    var e: [(Int, Int)] = []
    if p.edgeX != 0 { e.append((p.edgeX, 0)) }
    if p.edgeY != 0 { e.append((0, p.edgeY)) }
    return e.map { (x: $0.0, y: $0.1) }
}
func edgeName(_ e: (x: Int, y: Int)) -> String { e.x == 1 ? "rechts" : e.x == -1 ? "links" : e.y == 1 ? "oben" : "unten" }
/// Abstand (Pixel) eines Pixels von den anliegenden Kanten (Minimum), Int.max ohne anliegende Kante.
func edgeDistance(_ p: OverlayPosition, _ im: Img, _ x: Int, _ y: Int) -> Int {
    var d = Int.max
    if p.edgeX < 0 { d = min(d, x) }
    if p.edgeX > 0 { d = min(d, im.w - 1 - x) }
    if p.edgeY > 0 { d = min(d, y) }
    if p.edgeY < 0 { d = min(d, im.h - 1 - y) }
    return d
}
let colorNames = [0: "Mint", 1: "Kobalt", 2: "Sonnengelb", 3: "Lava", 4: "SlimeGrün", 5: "Himbeere"]

struct Comparison {
    let title: String
    let position: OverlayPosition
    let notch: Bool
    let reference: Img
    let current: Img
    let released: Img
}
var comparisons: [Comparison] = [], colorComparisons: [Comparison] = []
let colors: [OverlayPosition: Int] = [.untenRechts: 3, .obenLinks: 1, .obenMitte: 2, .linksMitte: 0,
                                     .untenMitte: 4, .untenLinks: 5, .rechtsMitte: 2, .obenRechts: 0]
let releaseRenderer = mode == "beleg" ? try BubbleRenderer(device: device, shaderSource: String(contentsOfFile: args[6], encoding: .utf8)) : nil
/// Uniforms für den alten 2D-Verlauf aus 23e486a (Stärke 2,0, Auslauf 0,48; unter der Notch wirkte dort allein NOTCH_AO).
func releasedUniforms(_ u: [Float], notch: Bool) -> [Float] {
    if notch { return withoutEdge(u) }
    var v = u; v[edgeIndex + 2] = 2; v[edgeIndex + 3] = 0.48; return v
}

// MARK: 1. Kein äußerer Schatten, unveränderte Silhouette

/// Alpha inkl. MSAA-Kante identisch zur Referenz, außerhalb der Silhouette RGBA = 0.
func silhouetteCheck(_ name: String, _ ref: Img, _ cur: Img) {
    var alphaDiff = 0, outside = 0, outsideDirty = 0, partial = 0
    for y in 0..<cur.h { for x in 0..<cur.w {
        let i = 4 * (y * cur.w + x), a = Int(cur.px[i + 3])
        if a != alpha(ref, x, y) { alphaDiff += 1 }
        if a > 0 && a < 255 { partial += 1 }
        if alpha(ref, x, y) == 0 {
            outside += 1
            if cur.px[i] != 0 || cur.px[i + 1] != 0 || cur.px[i + 2] != 0 || cur.px[i + 3] != 0 { outsideDirty += 1 }
        }
    } }
    check("\(name): kein äußerer Schatten, Silhouette inkl. MSAA-Kante identisch zur Referenz",
          alphaDiff == 0 && outsideDirty == 0 && outside > 10_000 && partial > 100,
          "\(alphaDiff) Alpha-Abweichungen, \(outsideDirty) von \(outside) Außenpixeln mit RGBA ≠ 0, \(partial) Kantenpixel")
}

// MARK: 2. Lichtseite: gekrümmte 3D-Schattengrenze

/// Schattentiefe (pt) je Scanlinie senkrecht zur anliegenden Kante: erste Stelle von der Kante her, an der das direkte
/// Rahmenlicht weniger als 8 % abdunkelt, dazu die integrierte Abdunklung. Nur Scanlinien mit deckendem Kantenpixel.
func castProfile(_ e: (x: Int, y: Int), _ base: Img, _ lit: Img) -> [(pos: Int, depth: Double, edge: Double)] {
    let alongCount = e.x != 0 ? base.h : base.w, inwardCount = e.x != 0 ? base.w : base.h
    func xy(_ along: Int, _ inward: Int) -> (Int, Int) {
        if e.x == -1 { return (inward, along) }
        if e.x == 1 { return (base.w - 1 - inward, along) }
        if e.y == 1 { return (along, inward) }
        return (along, base.h - 1 - inward)
    }
    var out: [(Int, Double, Double)] = []
    for a in 0..<alongCount {
        let (ex, ey) = xy(a, 0)
        guard alpha(base, ex, ey) == 255 else { continue }
        var depth = inwardCount
        for k in 0..<inwardCount {
            let (x, y) = xy(a, k)
            guard alpha(base, x, y) == 255 else { depth = k; break }
            let b = lumaAt(base, x, y)
            if b <= 0 || lumaAt(lit, x, y) / b > 0.92 { depth = k; break }
        }
        // Integrierte Abdunklung Σ (1 − Verhältnis) über die ersten 60 pt (in pt): Schattenmenge der Scanlinie.
        var dark = 0.0
        for k in 0..<min(inwardCount, Int(60 * scale)) {
            let (x, y) = xy(a, k)
            guard alpha(base, x, y) == 255, lumaAt(base, x, y) > 0 else { break }
            dark += max(0, 1 - lumaAt(lit, x, y) / lumaAt(base, x, y)) / scale
        }
        out.append((a, Double(depth) / scale, dark))
    }
    return out
}

func changedPixels(_ a: Img, _ b: Img, levels: Double = 3) -> (darker: Int, brighter: Int) {
    var d = 0, br = 0
    for y in 0..<a.h { for x in 0..<a.w where alpha(a, x, y) == 255 {
        let delta = lumaAt(a, x, y) - lumaAt(b, x, y)
        if delta < -levels { d += 1 } else if delta > levels { br += 1 }
    } }
    return (d, br)
}

func litSide(_ p: OverlayPosition, _ tag: String, _ u: [Float], _ base: Img) {
    let lit = render(u, directOnly, p, tag + "-nur-schlagschatten")
    let changed = changedPixels(lit, base).darker
    check("\(tag): direkter 3D-Schlagschatten des Rahmens auf der Lichtseite", changed > 5_000, "\(changed) deckende Pixel > 3 Stufen dunkler")
    for e in edges(p) where e.x == -1 || e.y == 1 {
        let prof = castProfile(e, base, lit)
        guard prof.count >= 30 else { check("\(tag): Kontaktlinie \(edgeName(e)) auffindbar", false, "\(prof.count) Scanlinien"); continue }
        // Kontaktlinie in Drittel teilen: Mitte = vorgewölbter Scheitel, außen = zurückweichende Flanken.
        let third = prof.count / 3
        let flanks = Array(prof[..<third]) + Array(prof[(prof.count - third)...]), middle = Array(prof[third..<(prof.count - third)])
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }
        let dF = mean(flanks.map { $0.depth }), dM = mean(middle.map { $0.depth })
        let rF = mean(flanks.map { $0.edge }), rM = mean(middle.map { $0.edge })
        let minMid = middle.map { $0.depth }.min()!, maxAll = prof.map { $0.depth }.max()!
        check("\(tag): gekrümmte Schattengrenze \(edgeName(e)) (Flanken länger und dunkler als die vorgewölbte Mitte)",
              dM > 0 && dF > 1.1 * dM && rF > 1.05 * rM && maxAll > minMid + 2,
              "Schattentiefe Flanken \(f1(dF)) pt / Mitte \(f1(dM)) pt (min. Mitte \(f1(minMid)), max. \(f1(maxAll))), "
              + "Schattenmenge 0–60 pt Flanken \(f1(rF)) / Mitte \(f1(rM)) pt, \(prof.count) Scanlinien")
    }
}

// MARK: 3. Schattenseite: richtungsabhängige 3D-Umgebungsverdeckung

func shadowSide(_ p: OverlayPosition, _ tag: String, _ u: [Float], _ base: Img) {
    let lit = render(u, directOnly, p, tag + "-nur-schlagschatten")
    let direct = changedPixels(lit, base)
    check("\(tag): lichtabgewandt, kein direkter Rahmenschatten", direct.darker == 0 && direct.brighter == 0,
          "\(direct.darker) dunkler, \(direct.brighter) heller")
    let ao = render(u, aoOnly, p, tag + "-nur-ao")
    let m = render(u, aoProbe, p, tag + "-ao-messwerte")
    let es = edges(p)
    /// Abstand (Pixel) zu Kante e.
    func dist(_ e: (x: Int, y: Int), _ x: Int, _ y: Int) -> Int {
        e.x == -1 ? x : e.x == 1 ? base.w - 1 - x : e.y == 1 ? y : base.h - 1 - y
    }
    for e in es {
        // Nur Pixel, die dieser Kante näher liegen als der anderen anliegenden Kante (Ecke sauber getrennt).
        let limits = [0.0, 6, 24, 60, 120].map { Int($0 * scale) }
        var sum = [Double](repeating: 0, count: 4), sumBase = sum
        var toward = (0.0, 0), away = (0.0, 0), contact: [Int: [Double]] = [:]
        for y in 0..<base.h { for x in 0..<base.w where alpha(base, x, y) == 255 {
            let d = dist(e, x, y)
            guard es.allSatisfy({ dist($0, x, y) >= d }) else { continue }
            if let band = (0..<4).first(where: { d >= limits[$0] && d < limits[$0 + 1] }) {
                sum[band] += lumaAt(ao, x, y); sumBase[band] += lumaAt(base, x, y)
            }
            if d < Int(12 * scale) {
                let i = 4 * (y * m.w + x)
                let occ = Double(m.px[i]) / 255
                let facing = (2 * Double(m.px[i + 1]) / 255 - 1) * Double(e.x) + (2 * Double(m.px[i + 2]) / 255 - 1) * Double(e.y)
                if facing > 0.2 { toward.0 += occ; toward.1 += 1 } else if facing < -0.2 { away.0 += occ; away.1 += 1 }
                if d < Int(3 * scale) { contact[d, default: []].append(occ) }
            }
        } }
        let bands = (0..<4).map { sum[$0] / sumBase[$0] }
        check("\(tag): 3D-Umgebungsverdeckung \(edgeName(e)) an der Kante, mit Abstand abklingend",
              bands[0] < 0.93 && bands[0] < bands[1] && bands[1] < bands[2] && bands[2] < bands[3] && bands[3] > 0.9,
              "Resthelligkeit bei 0–6/6–24/24–60/60–120 pt: " + bands.map(p0).joined(separator: "/"))
        // Ein 2D-Verlauf hängt nur vom Abstand ab. Die 3D-Verdeckung streut bei exakt gleichem Pixelabstand mit Normale und
        // Tiefe: Spanne P10…P90 je Pixelreihe 0–3 pt, gemittelt (8-Bit-Auflösung 0,004).
        let rows = contact.values.filter { $0.count > 30 }.map { $0.sorted() }
        let spread = rows.map { $0[$0.count * 9 / 10] - $0[$0.count / 10] }.reduce(0, +) / Double(max(1, rows.count))
        let lo = rows.map { $0[$0.count / 10] }.min() ?? 0, hi = rows.map { $0[$0.count * 9 / 10] }.max() ?? 0
        check("\(tag): Verdeckung \(edgeName(e)) hängt bei gleichem Abstand von der Normalen ab (0–3 pt)",
              rows.count >= 4 && spread > 0.03,
              "\(rows.count) Pixelreihen, mittlere Spanne P10…P90 je Reihe \(f3(spread)), gesamt \(f3(lo)) … \(f3(hi))")
        let ot = toward.0 / Double(max(1, toward.1)), oa = away.0 / Double(max(1, away.1))
        if toward.1 > 200 && away.1 > 200 {
            check("\(tag): Verdeckung \(edgeName(e)) richtungsabhängig (Normale zur Wand stärker verdeckt als von ihr weg)", ot > 1.2 * oa,
                  "0–12 pt: zur Wand \(f3(ot)) (\(toward.1) px), von der Wand weg \(f3(oa)) (\(away.1) px)")
        } else {
            print("[INFO] \(tag) \(edgeName(e)): Normalenvergleich zur Wand/von der Wand weg nicht auswertbar (\(toward.1)/\(away.1) px in 0–12 pt)")
        }
    }
    // Kein Grauschleier: jenseits von 120 pt von jeder anliegenden Kante bleibt die Figur (fast) unverändert.
    var far = 0.0, farBase = 0.0, n = 0, maxD = 0
    for y in 0..<base.h { for x in 0..<base.w where alpha(base, x, y) == 255 {
        let d = edgeDistance(p, base, x, y)
        maxD = max(maxD, d)
        if d > Int(120 * scale) { far += lumaAt(ao, x, y); farBase += lumaAt(base, x, y); n += 1 }
    } }
    check("\(tag): kein Grauschleier fern der Kante", n > 500 && far / farBase > 0.97,
          "\(n) Pixel jenseits 120 pt (Figur reicht bis \(f1(Double(maxD) / scale)) pt), Resthelligkeit \(String(format: "%.1f %%", 100 * far / max(1, farBase)))")
}

// MARK: Durchlauf je Position

func measure(_ p: OverlayPosition, notch: Double = 0) {
    let color = colors[p]!, scene = restScene(p, colorId: color, notch: notch)
    let u = scene.u
    drawer.sim = scene.sim
    let off = restScene(p, colorId: color, notch: notch, edge: false).u
    check("\(p.rawValue)\(notch > 0 ? " Notch" : ""): Anliegekanten im Uniform, Abschaltung setzt edgeAO = 0",
          u[edgeIndex] == Float(p.edgeX) && u[edgeIndex + 1] == Float(p.edgeY) && u[edgeIndex + 2] == 1 && u[edgeIndex + 3] == 0 && off == withoutEdge(u))
    let tag = p.rawValue + (notch > 0 ? "-notch" : "")
    let before = render(off, refRenderer, p, tag + "-referenz")
    let current = render(u, newRenderer, p, tag + "-neu")
    if notch == 0 {
        let disabled = render(off, newRenderer, p, tag + "-aus")
        let same = before.px == disabled.px
        check("\(tag): abgeschaltet pixelgleich zur Git-Referenz", same, same ? "\(before.w)×\(before.h) px" : "abweichend")
    }
    silhouetteCheck(tag, before, current)
    let base = render(u, noBezel, p, tag + "-ohne-rahmenlicht")
    if [.obenLinks, .linksMitte, .obenMitte].contains(p) { litSide(p, tag, u, base) }
    if [.untenRechts, .rechtsMitte, .untenMitte].contains(p) { shadowSide(p, tag, u, base) }
    if notch > 0 {
        // Offene Menüleiste: derselbe Notch-Block mit durchgehendem Rahmen auf Höhe der Notch-Unterkante verdeckt mehr Licht.
        let closed = render(u, closedNotch, p, tag + "-ohne-menueleiste")
        let c = changedPixels(current, closed)
        check("\(tag): offene Menüleiste seitlich der Notch hellt messbar auf", c.brighter > 5_000 && c.darker == 0,
              "\(c.brighter) deckende Pixel > 3 Stufen heller als mit geschlossenem Rahmen, \(c.darker) dunkler")
        let top = luma(current, CGRect(x: 0, y: 0, width: p.panelSize.width, height: 12)).l,
            topBase = luma(base, CGRect(x: 0, y: 0, width: p.panelSize.width, height: 12)).l
        check("\(tag): 3D-Notch-Schatten direkt unter der Notch", top > 0 && top < 0.8 * topBase,
              "Helligkeit oberste 12 pt \(f1(top)) / ohne Rahmenlicht \(f1(topBase)) (\(p0(top / topBase)))")
    }
    if releaseRenderer != nil {
        let released = render(releasedUniforms(u, notch: notch > 0), releaseRenderer!, p, tag + "-23e486a")
        comparisons.append(Comparison(title: "\(p.label) · \(colorNames[color]!)" + (notch > 0 ? " · mit Notch" : ""),
                                      position: p, notch: notch > 0, reference: before, current: current, released: released))
    }
}
for p in OverlayPosition.allCases { measure(p) }
measure(.obenMitte, notch: 186)

// MARK: Ausdruckssymbol: Fragezeichen ohne äußeren Schatten

for (p, notch) in [(OverlayPosition.obenLinks, 0.0), (.obenMitte, 186.0)] {
    let scene = restScene(p, colorId: 1, notch: notch)
    scene.sim.startReaction(.confused)
    for _ in 0..<22 { scene.sim.advanceClock(by: dt); _ = scene.sim.physics(dt) }
    var u = scene.u
    scene.sim.fillUniforms(&u, colorId: 1)
    drawer.sim = scene.sim
    let tag = p.rawValue + (notch > 0 ? "-notch" : "") + "-fragezeichen"
    let ref = render(withoutEdge(u), refRenderer, p, tag + "-referenz")
    let cur = render(u, newRenderer, p, tag + "-neu")
    check("\(tag): Symbol aktiv", scene.sim.symbolsActive)
    silhouetteCheck(tag, ref, cur)
}
drawer.sim = BubbleSim()

// MARK: Extremposen: NaN/Inf und Wertebereich

do {
    func count(_ im: Img, _ c: Int) -> Int {
        var n = 0
        for i in stride(from: 0, to: im.px.count, by: 4) where im.px[i + 3] > 0 && im.px[i + c] > 0 { n += 1 }
        return n
    }
    var poses: [(String, OverlayPosition, [Float])] = []
    for sc in scenes() where ["schreien", "ziehen", "ziehen-seitlich", "ziehen-links"].contains(sc.name) {
        poses.append(("Notch \(sc.label)", .obenMitte, sc.u))
    }
    let notchRest = restScene(.obenMitte, colorId: 3, notch: 186).u, corner = restScene(.obenLinks, colorId: 1).u,
        side = restScene(.linksMitte, colorId: 0).u
    func shifted(_ u: [Float], z: Float = 0, y: Float = 0) -> [Float] { var v = u; v[3] += z; v[1] += y; return v }
    poses += [("Notch nach vorn (p.z > Vorderfläche)", .obenMitte, shifted(notchRest, z: 1.4)),
              ("Notch nach hinten (p.z < Rückfläche)", .obenMitte, shifted(notchRest, z: -1.9)),
              ("Oben links nach vorn", .obenLinks, shifted(corner, z: 1.4)),
              ("Oben links nach hinten", .obenLinks, shifted(corner, z: -1.9)),
              ("Links Mitte nach vorn", .linksMitte, shifted(side, z: 1.4))]
    var frontHit = 0, beyondHit = 0
    for (i, (label, p, u)) in poses.enumerated() {
        let flags = render(u, flagProbe, p, String(format: "extrem-%02d-messwerte", i))
        let image = render(u, newRenderer, p, String(format: "extrem-%02d-bild", i))
        let bad = count(flags, 0), front = count(flags, 1), beyond = count(flags, 2)
        frontHit += front; beyondHit += beyond
        var opaque = 0
        for k in stride(from: 3, to: image.px.count, by: 4) where image.px[k] == 255 { opaque += 1 }
        check("Extrempose \(label): keine NaN/Inf, Rahmenlicht in 0…1", bad == 0 && opaque > 1_000,
              "\(bad) ungültige Pixel, \(front) vor der Vorderfläche, \(beyond) hinter der Rückfläche, \(opaque) deckend")
    }
    check("Extremposen erreichen die Sonderpfade (vor der Vorderfläche, hinter der Rückfläche)",
          frontHit > 1_000 && beyondHit > 1_000, "\(frontHit) / \(beyondHit) Pixel")
}

// MARK: GPU-Zeit

// Median und P95 für den echten Drawable-Pfad ohne PNG-Zweitpass. Die kleine synchrone
// Offscreen-Anforderung wartet auf derselben Queue auf den davor eingereichten Frame.
func timings(_ renderer: BubbleRenderer, _ p: OverlayPosition, notch: Double = 0, enabled: Bool) -> [Double] {
    drawer.renderer = renderer; drawer.url = nil; drawer.sim = restScene(p, colorId: 3, notch: notch, edge: enabled).sim
    var samples: [Double] = []
    for i in 0..<32 {
        let before = renderer.stats.renderedFrames
        view(p.panelSize).draw()
        guard renderer.renderOffscreen(sim: drawer.sim, colorId: 3, width: 8, height: 8) != nil,
              renderer.stats.renderedFrames == before + 1 else { fatalError("GPU-Zeitmessung ohne Frame") }
        if i >= 4 { samples.append(renderer.stats.lastGPUms) }
    }
    return samples.sorted()
}
for (p, notch) in [(OverlayPosition.untenRechts, 0.0), (.obenLinks, 0.0), (.obenMitte, 186.0)] {
    let baseline = timings(newRenderer, p, notch: notch, enabled: false)
    let times = timings(newRenderer, p, notch: notch, enabled: true)
    let s = p.panelSize
    check("GPU-Laufzeit \(p.rawValue)\(notch > 0 ? " Notch" : "") \(Int(s.width * scale))×\(Int(s.height * scale)) bei 2×, 28 Frames",
          times.first! > 0 && times[14] < 4 && times[26] < 8.33,
          String(format: "%@, Median %.3f ms, P95 %.3f ms (60 Hz: 16,67 ms); Rahmenlicht aus %.3f / %.3f ms",
                 device.name, times[14], times[26], baseline[14], baseline[26]))
}
newRenderer.releaseTransientResources()
let buffers = newRenderer.stats.commandBuffersCommitted
RunLoop.main.run(until: Date().addingTimeInterval(0.25))
check("Ressourcen freigegeben, keine weiteren Command-Buffer", !newRenderer.hasTargets && buffers == newRenderer.stats.commandBuffersCommitted)

// MARK: Belege

if mode == "beleg", let releaseRenderer {
    // Sechs Farben: Lichtseite (oben links) und Schattenseite (unten rechts).
    for c in 0..<6 {
        for p in [OverlayPosition.obenLinks, .untenRechts] {
            let s = restScene(p, colorId: c)
            drawer.sim = s.sim
            let tag = "farbe-\(c)-\(p.rawValue)"
            let ref = render(withoutEdge(s.u), refRenderer, p, tag + "-referenz")
            let cur = render(s.u, newRenderer, p, tag + "-neu")
            let rel = render(releasedUniforms(s.u, notch: false), releaseRenderer, p, tag + "-23e486a")
            colorComparisons.append(Comparison(title: "\(colorNames[c]!) · \(p.label)", position: p, notch: false,
                                               reference: ref, current: cur, released: rel))
        }
    }
    let out = URL(fileURLWithPath: args[5], isDirectory: true)
    try writeComparisons(comparisons, to: out, reference: args[7])
    try writeColorBoard(colorComparisons, to: out, reference: args[7])
    try writeCloseups(comparisons.filter { [.obenLinks, .untenRechts].contains($0.position) || $0.notch }, to: out, reference: args[7])
}
print("randschattencheck: \(fails == 0 ? "BESTANDEN" : "NICHT BESTANDEN") (\(total - fails)/\(total))")
exit(fails == 0 ? 0 : 1)
