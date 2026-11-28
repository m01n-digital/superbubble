import Cocoa
import Metal
import MetalKit
import ImageIO

// MacBook-Notch-Gegenprobe für `oben-mitte` (Aufruf über run.sh / beleg.sh):
//   notchcheck check <Shaders.metal> <Shaders-Referenz.metal> <arbeitsordner>
//   notchcheck beleg <Shaders.metal> <Shaders-Referenz.metal> <arbeitsordner> <ausgabe.png> [vorher-dump.txt]
// Teil 1 (rein rechnerisch): Notch-Erkennung (MacBook 14"/16", externer Monitor, versetzter Zweitbildschirm mit lokalen und
//   globalen Menüleisten-Bereichen), Panelrahmen, Bildschirmwechsel, Ziel-Marke, Umzieh-Ziel, Shader-Uniform.
// Teil 2 (echter Renderer/Shader, offscreen): Körperansatz an der Notch-Kante innerhalb der Notch (Auftauchen, Plappern,
//   Grübeln, Schreien, Ziehen nach unten und seitlich), Kontaktschatten messbar, ohne Notch bitgleich zur Referenz.
// Teil 3 (echter OverlayController, nachgestellte Notch): Panel unter der Notch, Notch verschwindet/erscheint
//   (externer Monitor <-> MacBook-Display), Positionswechsel, Zero-Idle. Zeigt das eigene Testpanel kurz.

let args = CommandLine.arguments
guard args.count >= 5 else { print("Aufruf: notchcheck check|beleg <Shaders.metal> <Referenz.metal> <arbeitsordner> [ausgabe.png]"); exit(64) }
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
func f1(_ x: CGFloat) -> String { String(format: "%.1f", Double(x)) }

// MARK: Bildschirme

/// MacBook Pro 14" (Standardauflösung 1512 × 982, Notch 186 × 38 pt), 16" (1728 × 1117, Notch 186 × 38 pt).
func macBook(_ frame: NSRect, notchW: CGFloat = 186, notchH: CGFloat = 38, local: Bool) -> (frame: NSRect, top: CGFloat, l: NSRect, r: NSRect) {
    let ox = local ? 0 : frame.minX, oy = local ? 0 : frame.minY
    let nMin = ((frame.width - notchW) / 2).rounded()
    let l = NSRect(x: ox, y: oy + frame.height - notchH, width: nMin, height: notchH)
    let r = NSRect(x: ox + nMin + notchW, y: oy + frame.height - notchH, width: frame.width - nMin - notchW, height: notchH)
    return (frame, notchH, l, r)
}

// MARK: Teil 1: Rechnung

func part1() {
    print("— Teil 1: Notch-Geometrie (rein rechnerisch)")
    let m14 = macBook(NSRect(x: 0, y: 0, width: 1512, height: 982), local: false)
    let m16 = macBook(NSRect(x: 0, y: 0, width: 1728, height: 1117), local: false)
    let side = NSRect(x: -1512, y: 214, width: 1512, height: 982)   // links versetzt, tiefer als der Hauptbildschirm
    let mSideLocal = macBook(side, local: true), mSideGlobal = macBook(side, local: false)
    let ext = NSRect(x: 1512, y: -300, width: 2560, height: 1440)
    var cases: [(String, NSRect, NotchGeometry?)] = []
    for (name, m) in [("MacBook 14\"", m14), ("MacBook 16\"", m16), ("versetzt, Bereiche lokal", mSideLocal), ("versetzt, Bereiche global", mSideGlobal)] {
        let n = NotchGeometry.detect(frame: m.frame, safeAreaTop: m.top, auxLeft: m.l, auxRight: m.r)
        let wantMid = m.frame.midX
        let ok = n != nil && abs(n!.width - 186) < 0.01 && abs(n!.midX - wantMid) < 0.51 && n!.bottomY == m.frame.maxY - 38 && n!.height == 38
        check("Erkennung \(name)", ok, n.map { "Notch \(f1($0.minX))…\(f1($0.maxX)), Unterkante \(f1($0.bottomY))" } ?? "keine")
        cases.append((name, m.frame, n))
    }
    check("Erkennung externer Monitor: keine Notch",
          NotchGeometry.detect(frame: ext, safeAreaTop: 0, auxLeft: nil, auxRight: nil) == nil
          && NotchGeometry.detect(frame: ext, safeAreaTop: 0, auxLeft: NSRect(x: 0, y: 0, width: 10, height: 10), auxRight: NSRect(x: 20, y: 0, width: 10, height: 10)) == nil)
    check("Erkennung unplausibel (Bereiche außerhalb des Bildschirms): keine Notch",
          NotchGeometry.detect(frame: side, safeAreaTop: 38, auxLeft: NSRect(x: 9000, y: 9000, width: 600, height: 38), auxRight: NSRect(x: 9800, y: 9000, width: 600, height: 38)) == nil)
    let sim = NotchGeometry.simulated(in: m14.frame)
    check("Nachgestellte Notch = erkannte MacBook-14\"-Notch", sim == cases[0].2!, "\(sim)")
    // Degenerierte Hilfsbereiche (Gegenprüfung): müssen nil liefern.
    let f14 = m14.frame
    check("Degeneriert: überlappende Bereiche (links endet 790, rechts beginnt 720) -> keine Notch",
          NotchGeometry.detect(frame: f14, safeAreaTop: 38, auxLeft: NSRect(x: 0, y: 944, width: 790, height: 38),
                               auxRight: NSRect(x: 720, y: 944, width: 792, height: 38)) == nil)
    check("Degeneriert: Bereich mit Höhe 0 -> keine Notch",
          NotchGeometry.detect(frame: f14, safeAreaTop: 38, auxLeft: NSRect(x: 0, y: 944, width: 663, height: 0), auxRight: m14.r) == nil
          && NotchGeometry.detect(frame: f14, safeAreaTop: 38, auxLeft: m14.l, auxRight: NSRect(x: 849, y: 944, width: 663, height: -2)) == nil)
    check("Degeneriert: zwei Streifen weit unter der Menüleiste (y = 100) -> keine Notch",
          NotchGeometry.detect(frame: f14, safeAreaTop: 38, auxLeft: NSRect(x: 0, y: 100, width: 663, height: 38),
                               auxRight: NSRect(x: 849, y: 100, width: 663, height: 38)) == nil)
    check("Degeneriert: lokale Streifen unter der Menüleiste auf versetztem Bildschirm -> keine Notch",
          NotchGeometry.detect(frame: side, safeAreaTop: 38, auxLeft: NSRect(x: 0, y: 100, width: 663, height: 38),
                               auxRight: NSRect(x: 849, y: 100, width: 663, height: 38)) == nil)
    // Nicht überstreng: Bildschirm bei (0, 100), lokale Bereiche liegen zufällig auch im globalen Rahmen -> lokal erkannt.
    let up = NSRect(x: 0, y: 100, width: 1512, height: 982), mUp = macBook(up, local: true)
    let nUp = NotchGeometry.detect(frame: up, safeAreaTop: 38, auxLeft: mUp.l, auxRight: mUp.r)
    check("Bildschirm bei (0,100) mit lokalen Bereichen (liegen auch im globalen Rahmen): richtig erkannt",
          nUp != nil && nUp!.bottomY == up.maxY - 38 && abs(nUp!.width - 186) < 0.01, nUp.map { "Notch \(f1($0.minX))…\(f1($0.maxX)) unten \(f1($0.bottomY))" } ?? "keine")

    // Gebrochene Notch-Kante (38,5 pt, Retina 2×): Fenster ganzzahlig (AppKit), Inhalt endet exakt an der Kante.
    let big = NSRect(x: 0, y: 0, width: 2560, height: 1440)
    let half = NotchGeometry.simulated(in: big, width: 186, height: 38.5)
    let hr = OverlayController.targetFrame(in: big, position: .obenMitte, notch: half)
    let inset = half.contentInset(scale: 2)
    check("Notch 38,5 pt: Fenster ganzzahlig (Oberkante 1402), Inhalt endet bei 1401,5 = Notch-Unterkante",
          hr == hr.integral && hr.maxY == 1402 && inset == 0.5 && hr.maxY - inset == half.bottomY && half.bottomY == 1401.5,
          "Fenster \(hr), Inhalts-Abstand \(inset)")
    check("Notch 38 pt: kein Inhalts-Abstand (wie bisher)", sim.contentInset(scale: 2) == 0 && sim.contentInset(scale: 1) == 0)
    let q = NotchGeometry(minX: 1187, maxX: 1373, bottomY: 1401.25, height: 38.75)
    check("Nicht pixelgenaue Kante (1401,25 pt bei 2×): Inhalt endet auf ganzem Pixel darunter, nie darüber",
          q.panelTop - q.contentInset(scale: 2) == 1401.0, "Inhalt bis \(q.panelTop - q.contentInset(scale: 2))")

    cases.append(("externer Monitor", ext, nil))
    for (name, scr, n) in cases {
        for p in OverlayPosition.allCases {
            let r = OverlayController.targetFrame(in: scr, position: p, notch: n)
            let plain = OverlayController.targetFrame(in: scr, position: p)
            if p == .obenMitte, let n = n {
                let flush = r.maxY == n.bottomY && abs(r.midX - n.midX) <= 0.5
                let free = r.intersection(n.leftArea(in: scr)).isEmpty && r.intersection(n.rightArea(in: scr)).isEmpty && r.maxY <= n.bottomY
                check("\(name): oben-mitte bündig unter der Notch, nichts links/rechts der Notch", flush && free && r.size == plain.size,
                      "Panel \(f1(r.minX)),\(f1(r.minY)) \(Int(r.width))×\(Int(r.height)), Oberkante \(f1(r.maxY)) = Notch-Unterkante \(f1(n.bottomY))")
            } else if p != .obenMitte {
                if r != plain { check("\(name): \(p.rawValue) unverändert", false, "\(r) statt \(plain)") }
            } else {
                check("\(name): oben-mitte wie bisher am oberen Rand", r == plain && r.maxY == scr.maxY)
            }
        }
        if n != nil { check("\(name): die anderen 7 Positionen unverändert", true) }
    }

    // Bildschirmwechsel: MacBook mit Notch <-> externer Monitor ohne Notch (relocatedFrame wie panelScreenChanged).
    let n14 = cases[0].2!
    let onMac = OverlayController.targetFrame(in: m14.frame, position: .obenMitte, notch: n14)
    let toExt = OverlayController.relocatedFrame(current: onMac, screenFrame: ext, position: .obenMitte, notch: nil)
    let back = toExt.flatMap { OverlayController.relocatedFrame(current: $0, screenFrame: m14.frame, position: .obenMitte, notch: n14) }
    check("Wechsel MacBook -> externer Monitor: oben-mitte am oberen Rand ohne Notch", toExt == OverlayController.targetFrame(in: ext, position: .obenMitte) && toExt?.maxY == ext.maxY)
    check("Wechsel externer Monitor -> MacBook: wieder unter der Notch", back == onMac)
    check("Wechsel: schon richtig -> kein erneutes Setzen",
          OverlayController.relocatedFrame(current: onMac, screenFrame: m14.frame, position: .obenMitte, notch: n14) == nil)
    let nSide = cases[2].2!
    let sideFrame = OverlayController.targetFrame(in: side, position: .obenMitte, notch: nSide)
    check("Versetzter Zweitbildschirm mit Notch: unter dessen Notch", sideFrame.maxY == nSide.bottomY && abs(sideFrame.midX - nSide.midX) <= 0.5
          && sideFrame.intersection(nSide.leftArea(in: side)).isEmpty && sideFrame.intersection(nSide.rightArea(in: side)).isEmpty,
          "Panel \(f1(sideFrame.minX)),\(f1(sideFrame.minY)), Notch \(f1(nSide.minX))…\(f1(nSide.maxX)) unten \(f1(nSide.bottomY))")

    // Ziel-Marke und Umzieh-Ziel
    let a = OverlayController.anchorPoint(of: .obenMitte, in: m14.frame, notch: n14)
    let R = MoveMarker.radius
    let markRect = NSRect(x: a.x - R, y: a.y - R, width: 2 * R, height: 2 * R).intersection(MoveMarker.clipFrame(position: .obenMitte, screenFrame: m14.frame, notch: n14)).integral
    check("Ziel-Marke oben-mitte: Mitte an der Notch-Unterkante, oben hart beschnitten",
          a == NSPoint(x: n14.midX, y: n14.bottomY) && markRect.maxY == n14.bottomY && abs(markRect.midX - n14.midX) <= 0.5
          && markRect.intersection(n14.leftArea(in: m14.frame)).isEmpty && markRect.intersection(n14.rightArea(in: m14.frame)).isEmpty,
          "Marke \(Int(markRect.minX)),\(Int(markRect.minY)) \(Int(markRect.width))×\(Int(markRect.height))")
    let extMark = OverlayController.anchorPoint(of: .obenMitte, in: ext, notch: nil)
    check("Ziel-Marke ohne Notch: wie bisher am oberen Rand", extMark == NSPoint(x: ext.midX, y: ext.maxY)
          && MoveMarker.clipFrame(position: .obenMitte, screenFrame: ext, notch: nil) == ext
          && MoveMarker.clipFrame(position: .obenLinks, screenFrame: m14.frame, notch: n14) == m14.frame)
    let screens = [m14.frame, ext], notches: [NotchGeometry?] = [n14, nil]
    let t1 = OverlayController.moveTarget(for: NSPoint(x: 760, y: 900), screens: screens, notches: notches)
    let t2 = OverlayController.moveTarget(for: NSPoint(x: 2800, y: 1100), screens: screens, notches: notches)
    check("Umzieh-Ziel auf dem MacBook: oben-mitte mit Notch, rastet unter der Notch ein",
          t1?.position == .obenMitte && t1?.notch == n14 && OverlayController.targetFrame(in: t1!.screenFrame, position: .obenMitte, notch: t1!.notch) == onMac)
    check("Umzieh-Ziel auf dem externen Monitor: oben-mitte ohne Notch", t2?.position == .obenMitte && t2?.notch == nil)
    check("Umzieh-Ziel ohne Notch-Liste: unverändert (alte Aufrufer)", OverlayController.moveTarget(for: NSPoint(x: 760, y: 900), screens: screens)?.notch == nil)

    // Shader-Uniform: nur oben-mitte mit Notch > 0; sonst exakt 0.
    let s = BubbleSim()
    var u = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
    var off = true
    for p in OverlayPosition.allCases {
        s.position = p
        s.layout(width: p.panelSize.width, height: p.panelSize.height)
        s.notchWidthPoints = p == .obenMitte ? 0 : 186   // auch gesetzt: andere Positionen bleiben aus
        s.fillUniforms(&u, colorId: 3)
        if u[99] != 0 { off = false }
    }
    check("Uniform sym.w = 0 ohne Notch und an allen anderen Positionen", off)
    s.position = .obenMitte
    s.layout(width: 760, height: 540)
    s.notchWidthPoints = 186
    s.fillUniforms(&u, colorId: 3)
    check("Uniform sym.w bei oben-mitte mit Notch = halbe Notch-Breite (Welt)", abs(Double(u[99]) - 93.0 * 6 / 520) < 1e-5, "sym.w = \(u[99])")
}

// MARK: Rendern (offscreen)

let device = MTLCreateSystemDefaultDevice()!
let newRenderer = try! BubbleRenderer(device: device, shaderSource: try! String(contentsOfFile: args[2], encoding: .utf8))
let refRenderer = try! BubbleRenderer(device: device, shaderSource: try! String(contentsOfFile: args[3], encoding: .utf8))
let scale = 2.0, dt = 1.0 / 60
let n4 = BubbleSim.uniformVec4Count * 4

final class Drawer: NSObject, MTKViewDelegate {
    var renderer: BubbleRenderer!
    var sim = BubbleSim()
    var url: URL?
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) { renderer.render(in: view, sim: sim, colorId: colorId, captureURL: url) }
    var colorId = 3
}
let drawer = Drawer()
var holders: [NSWindow] = []
func makeView(_ size: (width: Double, height: Double)) -> MTKView {
    let view = MTKView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height), device: device)
    view.colorPixelFormat = BubbleRenderer.drawableFormat
    view.depthStencilPixelFormat = .invalid
    view.framebufferOnly = true
    view.autoResizeDrawable = false
    view.drawableSize = CGSize(width: size.width * scale, height: size.height * scale)
    view.isPaused = true
    view.enableSetNeedsDisplay = false
    view.delegate = drawer
    (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    // Fenster nur als Träger der Metal-Ebene; es wird nie gezeigt.
    let holder = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    holder.isOpaque = false
    holder.contentView = view
    holders.append(holder)
    return view
}
let panelView = makeView(OverlayPosition.obenMitte.panelSize)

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
/// Rendert genau diese Uniforms (über den Prüf-Haken) mit dem gewählten Shader.
func render(_ u: [Float], _ r: BubbleRenderer, _ name: String, colorId: Int = 3) -> Img {
    shotNo += 1
    let url = work.appendingPathComponent(String(format: "%03d-%@.png", shotNo, name))
    drawer.renderer = r; drawer.url = url; drawer.colorId = colorId
    // Diese Auswertung vermisst Körperalpha und Notch-Geometrie. Auch ältere
    // Vorher-Dumps (26 float4) erhalten den vollständigen Puffer mit Schatten aus.
    r.debugUniformPatch = { x in x = Array(u.prefix(BubbleSim.edgeAOOffset)) + [0, 0, 0, 0] }
    let before = r.stats.capturesWritten
    panelView.draw()
    let t0 = Date()
    while r.stats.capturesWritten == before && Date().timeIntervalSince(t0) < 3 { usleep(2000) }
    r.flushCaptures()
    r.debugUniformPatch = nil
    return load(url)
}
func withNotch(_ u: [Float], _ halfWorld: Float) -> [Float] { var v = u; v[99] = halfWorld; return v }

// MARK: Szenarien (deterministisch, 60 Hz, oben-mitte)

// Szenen: tools/notchcheck/scenes.swift (gemeinsam mit dem Vorher-Dump des alten Standes für den Beleg).

/// Deckende Spalten der obersten Bildzeile in Panel-Punkten (min, max, Anzahl).
func topRow(_ im: Img) -> (lo: Double, hi: Double, n: Int) {
    var lo = Int.max, hi = Int.min, n = 0
    for x in 0..<im.w where im.px[x * 4 + 3] > 2 { lo = min(lo, x); hi = max(hi, x); n += 1 }
    return n == 0 ? (1, 0, 0) : (Double(lo) / scale, Double(hi + 1) / scale, n)
}
/// Mittlere Helligkeit (0…255, nur deckende Pixel) in einem waagrechten Streifen [y0, y1) Punkte unter der Oberkante.
func bandLuma(_ im: Img, _ y0: Double, _ y1: Double) -> (luma: Double, n: Int) {
    var sum = 0.0, n = 0
    for y in Int(y0 * scale)..<min(im.h, Int(y1 * scale)) {
        for x in 0..<im.w {
            let i = (y * im.w + x) * 4
            let a = Double(im.px[i + 3])
            guard a > 250 else { continue }
            sum += 0.2126 * Double(im.px[i]) + 0.7152 * Double(im.px[i + 1]) + 0.0722 * Double(im.px[i + 2]); n += 1
        }
    }
    return (n > 0 ? sum / Double(n) : -1, n)
}

/// Abweichende Pixel (irgendein Kanal) und größte Kanal-Abweichung.
func diff(_ a: Img, _ b: Img) -> (n: Int, max: Int) {
    var n = 0, m = 0
    for i in stride(from: 0, to: min(a.px.count, b.px.count), by: 4) {
        var d = 0
        for k in 0..<4 { d = max(d, abs(Int(a.px[i + k]) - Int(b.px[i + k]))) }
        if d > 0 { n += 1; m = max(m, d) }
    }
    return (n, m)
}

func part2() {
    print("— Teil 2: echter Renderer/Shader (offscreen, Lava, 2x)")
    let notch = NotchGeometry.simulated(in: NSRect(x: 0, y: 0, width: 1512, height: 982))
    let panelMinX = (notch.midX - 380).rounded()
    let half = Float(93.0 * 6 / 520)
    for sc in scenes() {
        let on = render(withNotch(sc.u, half), newRenderer, "\(sc.name)-notch")
        let t = topRow(on)
        let lo = panelMinX + CGFloat(t.lo), hi = panelMinX + CGFloat(t.hi)
        check("\(sc.label): Körperansatz an der Notch-Kante innerhalb der Notch", t.n == 0 || (lo >= notch.minX && hi <= notch.maxX),
              t.n == 0 ? "oberste Zeile frei" : "Ansatz \(f1(lo))…\(f1(hi)) (\(f1(hi - lo)) pt) in Notch \(f1(notch.minX))…\(f1(notch.maxX)), Luft links \(f1(lo - notch.minX)) / rechts \(f1(notch.maxX - hi)) pt")
        let off = render(withNotch(sc.u, 0), newRenderer, "\(sc.name)-ohne")
        let ref = render(withNotch(sc.u, 0), refRenderer, "\(sc.name)-referenz")
        let dd = diff(off, ref)
        if sc.name == "auftauchen" {
            let ref2 = render(withNotch(sc.u, 0), refRenderer, "\(sc.name)-referenz-2")
            let d2 = diff(ref, ref2)
            check("Kontrolle: Referenz zweimal gerendert ist bitgleich (Renderer deterministisch)", d2.n == 0, "\(d2.n) Pixel, max \(d2.max)")
        }
        check("\(sc.label): ohne Notch bitgleich zur Referenz-Shader-Version", dd.n == 0, "\(off.w)×\(off.h) px, abweichend \(dd.n) Pixel (max \(dd.max))")
        if sc.name == "plappern" || sc.name == "schreien" || sc.name == "gruebeln" {
            // Kontaktschatten: gleiche Uniforms nur mit dem Notch-Flag, Einzug herausgerechnet: Vergleich der obersten Streifen.
            let a = bandLuma(on, 0, 12), b = bandLuma(off, 0, 12), a2 = bandLuma(on, 70, 90), b2 = bandLuma(off, 70, 90)
            let detail = String(format: "Helligkeit oberste 12 pt: %.1f mit / %.1f ohne Notch (%.0f %%); 70–90 pt: %.1f / %.1f", a.luma, b.luma, 100 * a.luma / max(1, b.luma), a2.luma, b2.luma)
            let far = abs(a2.luma - b2.luma) < 0.1 * b2.luma
            if sc.name == "schreien" {
                // 3D-Notch-Schatten: Beim Schreien wölbt sich der Kopf vor die Vorderfläche von Notch und Rahmen
                // (BEZEL_TOP + BEZEL_NOTCH_EXTRA). Dort fällt physikalisch kaum Schatten; nie heller als ohne Notch.
                check("\(sc.label): Kopf vor der Notch-Vorderfläche, höchstens leichter 3D-Notch-Schatten, nie heller",
                      a.luma >= 0 && b.luma > 0 && a.luma <= b.luma && far, detail)
            } else {
                check("\(sc.label): Kontaktschatten direkt unter der Notch messbar dunkler", a.luma >= 0 && b.luma > 0 && a.luma < 0.55 * b.luma && far, detail)
            }
        }
    }
    // Ohne Notch an anderen Positionen: Sim-Uniform bleibt 0, Renderer bitgleich (unten rechts wie im Original-Rahmen).
    let s = BubbleSim()
    s.position = .untenRechts
    s.layout(width: 640, height: 520)
    s.notchWidthPoints = 186
    // Rand-Kontaktschatten (Paket A, gewollt neu) für den Bit-Vergleich mit dem Referenz-Shader aus: edgeAO = 0.
    s.edgeContactShadow = false
    for k in 0..<90 {
        s.setDrive(.speaking)
        s.applyInput(level: 0.5, syllable: 0.5 + 0.5 * sin(Double(k) * 0.2), pitchTilt: 0, anger: 0, whisper: 0, mouse: (-500, -500), mouseDown: false, nowMs: Double(k + 1) * 1000 / 60)
        s.advanceClock(by: dt)
        _ = s.physics(dt)
    }
    var u = [Float](repeating: 0, count: n4)
    s.fillUniforms(&u, colorId: 3)
    let v = makeView(OverlayPosition.untenRechts.panelSize)
    func renderIn(_ r: BubbleRenderer, _ name: String) -> Img {
        shotNo += 1
        let url = work.appendingPathComponent(String(format: "%03d-%@.png", shotNo, name))
        drawer.renderer = r; drawer.url = url
        r.debugUniformPatch = { x in x = u }
        let before = r.stats.capturesWritten
        v.draw()
        let t0 = Date()
        while r.stats.capturesWritten == before && Date().timeIntervalSince(t0) < 3 { usleep(2000) }
        r.flushCaptures(); r.debugUniformPatch = nil
        return load(url)
    }
    check("unten-rechts (Notch-Breite gesetzt, aber andere Position): sym.w = 0 und bitgleich zur Referenz",
          u[99] == 0 && renderIn(newRenderer, "unten-rechts").px == renderIn(refRenderer, "unten-rechts-referenz").px)
}

// MARK: Teil 2b: Symmetrie oben-mitte (mit/ohne Notch) und unten-mitte

/// Deckende Spalten einer Bildzeile (Pixel-Index y) in Panel-Punkten.
func rowSpan(_ im: Img, _ y: Int) -> (lo: Double, hi: Double, n: Int) {
    var lo = Int.max, hi = Int.min, n = 0
    for x in 0..<im.w where im.px[(y * im.w + x) * 4 + 3] > 2 { lo = min(lo, x); hi = max(hi, x); n += 1 }
    return n == 0 ? (1, 0, 0) : (Double(lo) / scale, Double(hi + 1) / scale, n)
}
/// Spiegel-Symmetrie der Deckung um die senkrechte Panel-Mitte: Anteil der Pixel, deren Alpha vom Spiegelpixel um mehr als
/// 24/255 abweicht (bezogen auf alle deckenden Pixel), und waagrechte Lage des Deckungs-Schwerpunkts relativ zur Mitte (pt).
func mirrorStats(_ im: Img) -> (mismatch: Double, centroidPt: Double) {
    var bad = 0, covered = 0, sx = 0.0, sa = 0.0
    for y in 0..<im.h {
        for x in 0..<im.w {
            let a = Int(im.px[(y * im.w + x) * 4 + 3]), b = Int(im.px[(y * im.w + (im.w - 1 - x)) * 4 + 3])
            if a > 2 { covered += 1; sx += Double(x) * Double(a); sa += Double(a) }
            if a > 2 && abs(a - b) > 24 { bad += 1 }
        }
    }
    let cx = sa > 0 ? sx / sa : Double(im.w - 1) / 2
    return (covered > 0 ? Double(bad) / Double(covered) : 1, (cx - Double(im.w - 1) / 2) / scale)
}

func part2b() {
    print("— Teil 2b: Symmetrie oben-mitte (mit/ohne Notch) und unten-mitte")
    // Pose: senkrechte Achse, alle Kopfwege mittig, gerade Wirbelsäule, Gesicht mittig.
    for p in [OverlayPosition.obenMitte, .untenMitte] {
        let ps = BubblePose(p), wantDir = p == .obenMitte ? 1.0 : -1.0
        let s = BubbleSim(); s.position = p; s.layout(width: p.panelSize.width, height: p.panelSize.height)
        var u = [Float](repeating: 0, count: n4); s.fillUniforms(&u, colorId: 3)
        let ok = ps.dir.x == 0 && ps.dir.y == wantDir && ps.hiddenOff.x == 0 && ps.activeOff.x == 0 && ps.angerOff.x == 0 && ps.whisperOff.x == 0
            && ps.faceOff.x == 0 && ps.lean.y == 0 && abs(ps.lean.x) == 1 && u[7] == 0 && s.restHeadWorld.x == 0
            && abs(ps.m00 * BubblePose.canonicalDir.x + ps.m01 * BubblePose.canonicalDir.y) < 1e-12
        check("\(p.rawValue): senkrechte Achse, Kopfwege/Gesicht mittig (x = 0), gerade Wirbelsäule (spineCurve 0)", ok,
              String(format: "dir (%.0f, %.0f), Kopf ganz oben x %.3f, faceOff (%.2f, %.2f), Wege oben/Wut/Flüstern x %.3f/%.3f/%.3f, Krümmung %.2f",
                     ps.dir.x, ps.dir.y, s.restHeadWorld.x, ps.faceOff.x, ps.faceOff.y, ps.activeOff.x, ps.angerOff.x, ps.whisperOff.x, Double(u[7])))
    }
    // Zeitreihe: Ruhe-Pose immer exakt x = 0; tatsächliche Kopfmitte (Physik) im Mittel |x| < 0,02 (Welt), in Ruhe ~0.
    for (p, nw) in [(OverlayPosition.obenMitte, 186.0), (.obenMitte, 0), (.untenMitte, 0)] {
        let s = BubbleSim(); s.position = p; s.layout(width: p.panelSize.width, height: p.panelSize.height); s.notchWidthPoints = nw
        var k = 0
        func phase(_ n: Int, _ drive: BubbleSim.Drive, level: Double = 0, syl: Double = 0, anger: Double = 0) -> (mean: Double, maxAbs: Double, restMax: Double, last: Double) {
            var sum = 0.0, mx = 0.0, rmx = 0.0
            for _ in 0..<n {
                let t = Double(k) * dt
                s.setDrive(drive)
                s.applyInput(level: level > 0 ? level * (0.55 + 0.45 * sin(t * 7.3)) : 0, syllable: syl > 0 ? syl * (0.5 + 0.5 * sin(t * 13.1)) : 0,
                             pitchTilt: level > 0 ? 0.6 * sin(t * 2.1) - 0.3 : 0, anger: anger, whisper: 0, mouse: (-500, -500), mouseDown: false, nowMs: Double(k + 1) * 1000 / 60)
                s.advanceClock(by: dt); _ = s.physics(dt); k += 1
                let x = s.symbolAnchor.x
                sum += x; mx = max(mx, abs(x)); rmx = max(rmx, abs(s.head.x))
            }
            return (sum / Double(n), mx, rmx, s.symbolAnchor.x)
        }
        let name = p == .obenMitte ? (nw > 0 ? "oben-mitte mit Notch" : "oben-mitte ohne Notch") : "unten-mitte"
        let up = phase(40, .speaking)
        let rest = phase(300, .speaking)
        let talk = phase(360, .speaking, level: 0.6, syl: 0.9)
        let think = phase(480, .thinking)
        let shout = phase(360, .speaking, level: 0.95, syl: 0.9, anger: 1)
        let calm = phase(360, .speaking)
        let fmt = { (r: (mean: Double, maxAbs: Double, restMax: Double, last: Double)) in String(format: "Ø %+.4f / max %.3f", r.mean, r.maxAbs) }
        check("\(name): Ruhe-Pose des Kopfes in jeder Phase exakt mittig (x = 0)",
              [up, rest, talk, think, shout, calm].allSatisfy { $0.restMax == 0 })
        check("\(name): Kopfmitte beim Auftauchen und in Ruhe exakt mittig", up.maxAbs < 1e-9 && rest.maxAbs < 1e-9, "Auftauchen \(fmt(up)), Ruhe \(fmt(rest))")
        check("\(name): Kopfmitte beim Plappern, Grübeln und Schreien symmetrisch um die Mitte (|Ø x| < 0,02)",
              abs(talk.mean) < 0.02 && abs(think.mean) < 0.02 && abs(shout.mean) < 0.02,
              "Plappern \(fmt(talk)), Grübeln \(fmt(think)) (Wiegen), Schreien \(fmt(shout)) (Beben); Welt-Einheiten, 0,02 = 1,7 pt")
        check("\(name): nach dem Ausschwingen wieder exakt mittig", abs(calm.last) < 0.02, String(format: "x = %+.5f", calm.last))
    }
    // Echte Bilder (Renderer/Shader, 2x). Je Szene eine Bildfolge (alle 10 Frames): Ansatz an der Anlege-Kante (mit Notch:
    // Luft links/rechts zur Notch, sonst Abstand zur Kantenmitte). Ruhe und gerades Ziehen ohne Plappern: jedes Bild
    // symmetrisch. Plappern/Grübeln/Schreien wackeln lebendig hin und her: im Mittel symmetrisch (kein einseitiger Hang).
    let notch = NotchGeometry.simulated(in: NSRect(x: 0, y: 0, width: 1512, height: 982))
    let panelMinX = Double((notch.midX - 380).rounded())
    let half = Float(93.0 * 6 / 520)
    for (p, nw, label) in [(OverlayPosition.obenMitte, 186.0, "oben-mitte mit Notch"), (.obenMitte, 0, "oben-mitte ohne Notch"), (.untenMitte, 0, "unten-mitte")] {
        for kind in ["ruhe", "plappern", "gruebeln", "schreien", "ziehen"] {
            var diffs: [Double] = [], spans: [String] = []
            var mirror: (mismatch: Double, centroidPt: Double)?
            for (i, u) in symSeries(p, notchWidth: nw, kind).enumerated() {
                let im = render(withNotch(u, nw > 0 ? half : 0), newRenderer, "sym-\(p.rawValue)\(nw > 0 ? "-notch" : "")-\(kind)-\(i)")
                let t = rowSpan(im, p == .obenMitte ? 0 : im.h - 1)
                guard t.n > 0 else { diffs.append(.infinity); continue }
                let l: Double, r: Double
                if nw > 0 { l = panelMinX + t.lo - Double(notch.minX); r = Double(notch.maxX) - (panelMinX + t.hi) }
                else { let mid = Double(im.w) / scale / 2; l = mid - t.lo; r = t.hi - mid }
                diffs.append(l - r)
                if i == 0 { spans.append(String(format: "%.1f/%.1f", l, r)) }
                if kind == "ruhe" && i == 0 { mirror = mirrorStats(im) }
            }
            let mean = diffs.reduce(0, +) / Double(max(1, diffs.count)), mx = diffs.map(abs).max() ?? .infinity
            let what = nw > 0 ? "Luft links/rechts an der Notch-Unterkante" : "Ansatz an der Kante links/rechts der Mitte"
            let name = ["ruhe": "Ruhe", "plappern": "Plappern", "gruebeln": "Grübeln", "schreien": "Schreien", "ziehen": "Ziehen gerade"][kind]!
            if kind == "ruhe" || kind == "ziehen" {
                check("\(label), \(name): \(what) in jedem Bild symmetrisch", mx <= 0.5,
                      String(format: "%d Bilder, größte Differenz %.1f pt (erstes Bild links/rechts %@ pt)", diffs.count, mx, spans.first ?? "-"))
            } else {
                check("\(label), \(name): \(what) im Mittel symmetrisch (Wackeln pendelt um die Mitte)", abs(mean) <= 0.75 && mx <= (kind == "gruebeln" ? 8 : 5),
                      String(format: "%d Bilder, Ø Differenz %+.2f pt, größtes Pendeln %.1f pt", diffs.count, mean, mx))
            }
            if let m = mirror {
                check("\(label), Ruhe: ganzer Körper spiegelsymmetrisch zur \(nw > 0 ? "Notch" : "Kanten")-Mitte", m.mismatch < 0.003 && abs(m.centroidPt) < 0.5,
                      String(format: "abweichend %.2f %% der deckenden Pixel, Schwerpunkt %+.2f pt", 100 * m.mismatch, m.centroidPt))
            }
        }
    }
}

/// Bildfolge (Uniforms alle 10 Frames) einer Szene an `p`. Ziehen gerade: erst ausschwingen, dann ohne Plappern am Kopf
/// greifen und senkrecht Richtung Bildmitte ziehen (unter der Dehngrenze).
func symSeries(_ p: OverlayPosition, notchWidth: Double, _ kind: String) -> [[Float]] {
    let s = BubbleSim(); s.position = p; s.layout(width: p.panelSize.width, height: p.panelSize.height); s.notchWidthPoints = notchWidth
    var out: [[Float]] = [], head = (0.0, 0.0)
    let inward = p == .obenMitte ? 1.0 : -1.0
    let total = kind == "ruhe" ? 330 : 600, start = kind == "ruhe" ? 300 : (kind == "ziehen" ? 320 : 120)
    for k in 0..<total {
        let t = Double(k) * dt
        let lv = 0.6 * (0.55 + 0.45 * sin(t * 7.3)), sy = 0.5 + 0.5 * sin(t * 13.1)
        var drive = BubbleSim.Drive.speaking, level = 0.0, syl = 0.0, anger = 0.0, mouse = (-500.0, -500.0), down = false
        switch kind {
        case "plappern": level = lv; syl = sy
        case "gruebeln": drive = k < 60 ? .speaking : .thinking; level = k < 60 ? lv : 0; syl = k < 60 ? sy : 0
        case "schreien": level = 0.95; syl = 0.4 + 0.6 * max(0, sin(t * 9)); anger = min(1, Double(k) / 30)
        case "ziehen":
            if k == 290 { let h = s.restHeadWorld; let c = s.toClient(h.x, h.y); head = (c.x, c.y) }
            if k >= 290 { mouse = head }
            if k >= 292 { down = true; let a = min(1, Double(k - 292) / 14); mouse = (head.0, head.1 + 195 * inward * a) }
        default: break
        }
        s.setDrive(drive)
        s.applyInput(level: level, syllable: syl, pitchTilt: 0, anger: anger, whisper: 0, mouse: mouse, mouseDown: down, nowMs: Double(k + 1) * 1000 / 60)
        s.advanceClock(by: dt); _ = s.physics(dt)
        if k >= start && (k - start) % 10 == 0 {
            var u = [Float](repeating: 0, count: n4); s.fillUniforms(&u, colorId: 3); out.append(u)
        }
    }
    return out
}

// MARK: Teil 3: echter OverlayController

func part3() {
    print("— Teil 3: echter OverlayController mit nachgestellter Notch (Testpanel erscheint kurz)")
    let c = OverlayController(renderer: newRenderer, colorId: 3)
    c.position = .obenMitte
    c.scriptedPointer = { OverlayController.ScriptedPointer(x: -500, y: -500, down: false) }
    var simulate = true
    c.notchProvider = { simulate ? NotchGeometry.simulated(in: $0.frame) : nil }
    func spin(_ s: Double) { let end = Date().addingTimeInterval(s); while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
    func diag(_ k: String) -> Any? { c.diagnostics[k] }
    c.setDrive(.speaking)
    spin(0.6)
    let screen = NSScreen.screens.first { $0.frame.intersects(c.windowFrame) } ?? NSScreen.main!
    let n = NotchGeometry.simulated(in: screen.frame)
    let f = c.windowFrame
    check("Controller: oben-mitte bündig unter der Notch", f.maxY == n.bottomY && abs(f.midX - n.midX) <= 0.5 && f == c.expectedFrame
          && f.intersection(n.leftArea(in: screen.frame)).isEmpty && f.intersection(n.rightArea(in: screen.frame)).isEmpty,
          "Panel \(f1(f.minX)),\(f1(f.minY)) Oberkante \(f1(f.maxY)), Notch-Unterkante \(f1(n.bottomY))")
    check("Controller: Notch-Modus aktiv (Uniform)", (diag("notchWidthPoints") as? Double) == 186 && c.sim.notchHalfWidthWorld > 0)
    // Notch verschwindet (z. B. externer Monitor/zugeklappt -> Bildschirmparameter ändern sich): Panel an den oberen Rand.
    simulate = false
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    spin(0.3)
    check("Controller: ohne Notch oben-mitte wieder am oberen Bildschirmrand", c.windowFrame == OverlayController.targetFrame(in: screen.frame, position: .obenMitte)
          && c.windowFrame.maxY == screen.frame.maxY && c.sim.notchHalfWidthWorld == 0, "Panel \(c.windowFrame)")
    simulate = true
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    spin(0.3)
    check("Controller: Notch wieder da -> wieder unter der Notch", c.windowFrame == f && c.sim.notchHalfWidthWorld > 0)
    c.position = .untenRechts
    spin(0.3)
    check("Controller: Wechsel auf unten-rechts: unverändert an der Ecke, Notch-Modus aus",
          c.windowFrame == OverlayController.targetFrame(in: screen.frame, position: .untenRechts) && c.sim.notchHalfWidthWorld == 0)
    c.position = .obenMitte
    spin(0.3)
    check("Controller: zurück auf oben-mitte -> unter der Notch", c.windowFrame == f && c.sim.notchHalfWidthWorld > 0)
    // Gebrochene Notch-Kante 38,5 pt am echten Fenster + echten Renderer (2×): Fenster ganzzahlig, MTKView bündig.
    var notchH: CGFloat = 38.5
    c.notchProvider = { NotchGeometry.simulated(in: $0.frame, width: 186, height: notchH) }
    spin(0.4)
    let nh = NotchGeometry.simulated(in: screen.frame, width: 186, height: 38.5)
    let wf = c.windowFrame, cf = c.contentFrame
    let shot = work.appendingPathComponent("live-notch-38.5.png")
    try? FileManager.default.removeItem(at: shot)
    c.pendingCaptures = [shot]
    var w2 = 0.0
    while !FileManager.default.fileExists(atPath: shot.path) && w2 < 3 { spin(0.05); w2 += 0.05 }
    newRenderer.flushCaptures(); spin(0.2)
    let live = load(shot)
    let t = topRow(live)
    let sc = screen.backingScaleFactor
    check("Echtes Fenster, Notch 38,5 pt: Fenster ganzzahlig, MTKView endet exakt an der Notch-Unterkante",
          wf == wf.integral && wf.maxY == ceil(nh.bottomY) && cf.maxY == nh.bottomY && c.contentInset == wf.maxY - nh.bottomY,
          "Fenster \(f1(wf.minY))…\(f1(wf.maxY)), Inhalt bis \(f1(cf.maxY)), Notch-Unterkante \(f1(nh.bottomY))")
    check("Echter Renderer, Notch 38,5 pt: Bild = MTKView (kein Pixel über der Kante), Körper in der obersten Zeile innerhalb der Notch (bündig)",
          Double(live.h) == Double(cf.height * sc) && t.n > 0 && cf.minX + CGFloat(t.lo) >= nh.minX && cf.minX + CGFloat(t.hi) <= nh.maxX,
          "Bild \(live.w)×\(live.h) px, MTKView \(f1(cf.width))×\(f1(cf.height)) pt, Ansatz \(f1(cf.minX + CGFloat(t.lo)))…\(f1(cf.minX + CGFloat(t.hi)))")
    notchH = 38
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    spin(0.3)
    check("Echtes Fenster: zurück auf 38 pt -> kein Inhalts-Abstand, MTKView = Fenster", c.contentInset == 0 && c.contentFrame == c.windowFrame && c.windowFrame == f)

    // Echte Ziel-Marke bei 2× an einer gebrochenen Kante (Testbildschirm weit außerhalb der echten Anzeige, nichts sichtbar).
    for hgt in [CGFloat(38.5), 38] {
        let far = NSRect(x: 40000, y: 40000, width: 2560, height: 1440)
        let fn = NotchGeometry.simulated(in: far, width: 186, height: hgt)
        let mm = MoveMarker()
        mm.show(position: .obenMitte, screenFrame: far, notch: fn, colorId: 3, isOrigin: false, below: 0)
        spin(0.5)
        let img = mm.snapshot(scale: 2)
        let mf = mm.frame, mc = mm.contentFrame
        var above = -1, topRowLit = 0
        if let img = img {
            var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
            let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            let rows = Int(((mf.maxY - fn.bottomY) * 2).rounded(.up))
            above = 0
            for r in 0..<rows { for x in 0..<img.width where px[(r * img.width + x) * 4 + 3] > 0 { above += 1 } }
            for x in 0..<img.width where px[(rows * img.width + x) * 4 + 3] > 0 { topRowLit += 1 }
        }
        mm.hide()
        check("Ziel-Marke, Notch \(hgt) pt, 2×: kein Pixel über der Notch-Unterkante, sichtbar bündig bis zur Kante",
              mf == mf.integral && mc.maxY == fn.bottomY && above == 0 && topRowLit > 0 && abs(mc.midX - fn.midX) < 0.5,
              "Panel bis \(f1(mf.maxY - far.minY)), Clip bis \(f1(mc.maxY - far.minY)), Kante \(f1(fn.bottomY - far.minY)); Pixel darüber \(above), Pixel in der ersten Zeile darunter \(topRowLit)")
    }

    c.setDrive(.none)
    var waited = 0.0
    while c.presence != .hidden && waited < 4 { spin(0.05); waited += 0.05 }
    let d0 = diag("drawCallbacks") as? Int ?? -1
    spin(1.5)
    check("Controller: danach verborgen, keine draw()-Aufrufe (Zero-Idle)", c.presence == .hidden && (diag("drawCallbacks") as? Int) == d0
          && (diag("drawCallbacksWhileHidden") as? Int) == 0 && (diag("windowVisible") as? Bool) == false)
}

// MARK: Beleg

func beleg(_ out: URL, before dumpPath: String?) {
    let notchW: CGFloat = 186, notchH: CGFloat = 38
    let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
    let notch = NotchGeometry.simulated(in: screen, width: notchW, height: notchH)
    let half = Float(93.0 * 6 / 520)
    let top = scenes(), bottom = scenes(notchWidth: 0, position: .untenMitte)
    func scene(_ n: String, _ list: [Scene]) -> Scene { list.first { $0.name == n }! }
    // Vorher: dieselben Szenen durch den alten Stand (7103c07), siehe dump_main.swift.
    var old: [String: [Float]] = [:]
    if let path = dumpPath, let txt = try? String(contentsOfFile: path, encoding: .utf8) {
        for line in txt.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count > 2 else { continue }
            old["\(f[0]) \(f[1])"] = f.dropFirst(2).compactMap { UInt32($0) }.map { Float(bitPattern: $0) }
        }
    }
    let tileW: CGFloat = 440, tileH: CGFloat = 290, S: CGFloat = 2
    let pad: CGFloat = 26, headerH: CGFloat = 128, rowGap: CGFloat = 74, sectionH: CGFloat = 34
    let cols = 5, rows = 4
    let W = pad + CGFloat(cols) * (tileW + pad), H = headerH + CGFloat(rows) * (tileH + rowGap + sectionH) + 40
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: Int(W * S), height: Int(H * S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: S, y: S)
    ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.105, blue: 0.12, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    func text(_ s: String, _ x: CGFloat, _ yTop: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = .white) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        NSAttributedString(string: s, attributes: a).draw(at: NSPoint(x: x, y: H - yTop - size * 1.25))
    }
    let grey = NSColor(white: 0.78, alpha: 1)
    text("Superbubble · oben-mitte unter der MacBook-Notch und unten-mitte: gerade und mittig", pad, 22, 26, .bold)
    text("Echter Renderer und Shader, nachgestellte MacBook-Pro-14\"-Anzeige (1512 × 982 pt, Notch 186 × 38 pt). Die feine gestrichelte Linie ist die Notch- bzw. Kantenmitte.",
         pad, 62, 14, .regular, grey)
    text("Neu: Körper exakt senkrecht, Kopf, Hals und Gesicht mittig, gerade Wirbelsäule. Vorher (7103c07) hing er ~32 pt links neben der Mitte und bog sich zur Seite.",
         pad, 82, 14, .regular, grey)

    /// Bildschirmausschnitt (Hintergrund, Menüleiste mit/ohne Notch bzw. untere Kante) mit Figur, Mittellinie und Messwert.
    func tile(col: Int, yTop: CGFloat, label: String, sub: String, figure: CGImage?, notched: Bool, atBottom: Bool = false, zoom: CGFloat = 1, accent: Bool = false) {
        let x = pad + CGFloat(col) * (tileW + pad)
        let y0 = H - yTop - tileH
        let rect = CGRect(x: x, y: y0, width: tileW, height: tileH)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.clip()
        let viewW = tileW / zoom
        let midX = notched ? notch.midX : screen.midX
        let vx0 = midX - viewW / 2
        // Oben: Ausschnitt hängt an der Bildschirmoberkante; unten: an der Unterkante.
        func map(_ r: NSRect) -> CGRect {
            atBottom ? CGRect(x: x + (r.minX - vx0) * zoom, y: y0 + (r.minY - screen.minY) * zoom, width: r.width * zoom, height: r.height * zoom)
                     : CGRect(x: x + (r.minX - vx0) * zoom, y: y0 + tileH - (screen.maxY - r.minY) * zoom, width: r.width * zoom, height: r.height * zoom)
        }
        let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.16, green: 0.23, blue: 0.42, alpha: 1), CGColor(srgbRed: 0.36, green: 0.24, blue: 0.46, alpha: 1),
                                                     CGColor(srgbRed: 0.62, green: 0.40, blue: 0.48, alpha: 1)] as CFArray, locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
        if !atBottom {
            let barH = notched ? notchH : 24
            let bar = map(NSRect(x: screen.minX, y: screen.maxY - barH, width: screen.width, height: barH))
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.16)); ctx.fill(bar)
            let fs = 13 * zoom
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fs, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.92)]
            let ls = NSAttributedString(string: "  Finder   Ablage   Bearbeiten   Darstellung   Gehe zu   Fenster   Hilfe", attributes: attrs)
            let rs = NSAttributedString(string: "100 %   WLAN   Di. 24. Nov.  9:41", attributes: attrs)
            let ty = bar.midY - fs * 0.62
            ls.draw(at: NSPoint(x: map(NSRect(x: notched ? notch.minX - 14 : screen.midX - 60, y: 0, width: 0, height: 0)).minX - ls.size().width, y: ty))
            rs.draw(at: NSPoint(x: map(NSRect(x: notched ? notch.maxX + 14 : screen.midX + 60, y: 0, width: 0, height: 0)).minX, y: ty))
        }
        // Mittellinie (Notch- bzw. Kantenmitte)
        let cx = map(NSRect(x: midX, y: 0, width: 0, height: 0)).minX
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.30)); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [5, 5])
        ctx.move(to: CGPoint(x: cx, y: rect.minY)); ctx.addLine(to: CGPoint(x: cx, y: rect.maxY)); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        if let fig = figure {
            let pf = atBottom ? OverlayController.targetFrame(in: screen, position: .untenMitte)
                     : (notched ? OverlayController.targetFrame(in: screen, position: .obenMitte, notch: notch) : OverlayController.targetFrame(in: screen, position: .obenMitte))
            ctx.interpolationQuality = .high
            ctx.draw(fig, in: map(pf))
        }
        if notched && !atBottom {
            let nr = map(NSRect(x: notch.minX, y: notch.bottomY, width: notch.width, height: notch.height + 2))
            let rr = 9 * zoom
            let p = CGMutablePath()
            p.move(to: CGPoint(x: nr.minX, y: nr.maxY)); p.addLine(to: CGPoint(x: nr.minX, y: nr.minY + rr))
            p.addArc(tangent1End: CGPoint(x: nr.minX, y: nr.minY), tangent2End: CGPoint(x: nr.minX + rr, y: nr.minY), radius: rr)
            p.addLine(to: CGPoint(x: nr.maxX - rr, y: nr.minY))
            p.addArc(tangent1End: CGPoint(x: nr.maxX, y: nr.minY), tangent2End: CGPoint(x: nr.maxX, y: nr.minY + rr), radius: rr)
            p.addLine(to: CGPoint(x: nr.maxX, y: nr.maxY)); p.closeSubpath()
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.addPath(p); ctx.fillPath()
            let cam = CGRect(x: nr.midX + 22 * zoom, y: nr.maxY - 21 * zoom, width: 7 * zoom, height: 7 * zoom)
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.14, alpha: 1)); ctx.fillEllipse(in: cam)
        }
        ctx.restoreGState()
        ctx.setStrokeColor(accent ? CGColor(srgbRed: 0.95, green: 0.45, blue: 0.35, alpha: 0.85) : CGColor(gray: 1, alpha: 0.10)); ctx.setLineWidth(accent ? 2 : 1)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.strokePath()
        text(label, x, yTop + tileH + 8, 16, .semibold, accent ? NSColor(srgbRed: 1, green: 0.62, blue: 0.52, alpha: 1) : .white)
        text(sub, x, yTop + tileH + 32, 12, .regular, NSColor(white: 0.66, alpha: 1))
    }
    /// Messwert an der Anlege-Kante: Luft links/rechts zur Notch bzw. Abstand links/rechts der Kantenmitte.
    func edgeText(_ im: Img, notched: Bool, atBottom: Bool) -> String {
        let t = rowSpan(im, atBottom ? im.h - 1 : 0)
        guard t.n > 0 else { return "Kante frei" }
        if notched {
            let pmin = Double((notch.midX - 380).rounded())
            return String(format: "Luft zur Notch links %.1f / rechts %.1f pt", pmin + t.lo - Double(notch.minX), Double(notch.maxX) - (pmin + t.hi))
        }
        let mid = Double(im.w) / scale / 2
        return String(format: "Ansatz links %.1f / rechts %.1f pt der Mitte", mid - t.lo, t.hi - mid)
    }
    func section(_ s: String, _ yTop: CGFloat) { text(s, pad, yTop, 15, .bold, NSColor(white: 0.9, alpha: 1)) }
    var yRow = headerH
    func nextRow() -> CGFloat { let y = yRow + sectionH; yRow += sectionH + tileH + rowGap; return y }

    // Zeile 1: oben-mitte unter der Notch, neu
    section("oben-mitte unter der Notch · neu", yRow)
    var y = nextRow()
    for (i, name) in ["ruhe", "plappern", "gruebeln", "schreien", "ziehen"].enumerated() {
        let sc = scene(name, top)
        let im = render(withNotch(sc.u, half), newRenderer, "beleg-\(name)")
        tile(col: i, yTop: y, label: name == "ziehen" ? "Ziehen (gerade nach unten)" : sc.label, sub: edgeText(im, notched: true, atBottom: false), figure: im.cg, notched: true)
    }
    // Zeile 2: Vergleich vorher, Ziehen seitlich, Lupe, externer Monitor
    section("Vergleich vorher (7103c07) · Ziehen seitlich · Lupe · externer Monitor ohne Notch", yRow)
    y = nextRow()
    for (i, name) in ["ruhe", "plappern"].enumerated() {
        if let u = old["oben-mitte \(name)"] {
            let im = render(withNotch(u, half), newRenderer, "beleg-vorher-\(name)")
            tile(col: i, yTop: y, label: "Vorher: \(scene(name, top).label)", sub: edgeText(im, notched: true, atBottom: false), figure: im.cg, notched: true, accent: true)
        } else {
            tile(col: i, yTop: y, label: "Vorher: \(name)", sub: "kein Vorher-Dump übergeben", figure: nil, notched: true, accent: true)
        }
    }
    let side = render(withNotch(scene("ziehen-seitlich", top).u, half), newRenderer, "beleg-ziehen-seitlich")
    tile(col: 2, yTop: y, label: "Ziehen seitlich (folgt dem Zeiger)", sub: edgeText(side, notched: true, atBottom: false), figure: side.cg, notched: true)
    let lupe = render(withNotch(scene("ruhe", top).u, half), newRenderer, "beleg-lupe")
    tile(col: 3, yTop: y, label: "Lupe 2×: Hals an der Notch-Kante", sub: edgeText(lupe, notched: true, atBottom: false) + ", Kontaktschatten", figure: lupe.cg, notched: true, zoom: 2)
    let ext = render(withNotch(scene("plappern", top).u, 0), newRenderer, "beleg-extern")
    tile(col: 4, yTop: y, label: "Externer Monitor: oben-mitte", sub: edgeText(ext, notched: false, atBottom: false), figure: ext.cg, notched: false)
    // Zeile 3: alle anderen Gel-Farben
    section("Plappern unter der Notch in allen weiteren Farben (Lava oben)", yRow)
    y = nextRow()
    for (i, (cid, name)) in [(0, "Mint"), (1, "Kobalt"), (2, "Sonnengelb"), (4, "SlimeGrün"), (5, "Himbeere")].enumerated() {
        var u = withNotch(scene("plappern", top).u, half); u[88] = Float(cid)
        let im = render(u, newRenderer, "beleg-farbe-\(cid)", colorId: cid)
        tile(col: i, yTop: y, label: "Plappern · \(name)", sub: edgeText(im, notched: true, atBottom: false), figure: im.cg, notched: true)
    }
    // Zeile 4: unten-mitte
    section("unten-mitte (untere Kantenmitte) · neu, rechts vorher", yRow)
    y = nextRow()
    for (i, name) in ["ruhe", "plappern", "gruebeln", "schreien"].enumerated() {
        let sc = scene(name, bottom)
        let im = render(withNotch(sc.u, 0), newRenderer, "beleg-unten-\(name)")
        tile(col: i, yTop: y, label: "unten-mitte · \(sc.label)", sub: edgeText(im, notched: false, atBottom: true), figure: im.cg, notched: false, atBottom: true)
    }
    if let u = old["unten-mitte ruhe"] {
        let im = render(withNotch(u, 0), newRenderer, "beleg-unten-vorher")
        tile(col: 4, yTop: y, label: "Vorher: unten-mitte · Ruhe", sub: edgeText(im, notched: false, atBottom: true), figure: im.cg, notched: false, atBottom: true, accent: true)
    }
    text("Ausschnitte je 440 × 290 pt um die Mitte (Lupe: 220 × 145 pt). Farbe Lava, sofern nicht anders genannt. Menüleiste und Notch sind gezeichnet, die Figur kommt aus dem echten Renderer.",
         pad, H - 34, 12, .regular, NSColor(white: 0.55, alpha: 1))
    NSGraphicsContext.current = nil
    let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    print("Beleg: \(out.path)")
}

switch mode {
case "check":
    part1()
    part2()
    part2b()
    part3()
    print(fails == 0 ? "notchcheck: BESTANDEN (\(total)/\(total))" : "notchcheck: NICHT BESTANDEN (\(total - fails)/\(total))")
    exit(fails == 0 ? 0 : 1)
case "beleg":
    guard args.count >= 6 else { print("Ausgabe-PNG fehlt"); exit(64) }
    beleg(URL(fileURLWithPath: args[5]), before: args.count > 6 ? args[6] : nil)
    exit(0)
default:
    print("unbekannter Modus \(mode)"); exit(64)
}
