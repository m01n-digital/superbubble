import Cocoa
import Metal
import MetalKit
import ImageIO

// Mundwellen-Sichtbeleg. Aufruf: mundwellen-beleg <Shaders.metal> <arbeitsordner> <ausgabe.png>
let args = CommandLine.arguments
let work = URL(fileURLWithPath: args[2], isDirectory: true)
let outURL = URL(fileURLWithPath: args[3])
let device = MTLCreateSystemDefaultDevice()!
let renderer = try! BubbleRenderer(device: device, shaderSource: try! String(contentsOfFile: args[1], encoding: .utf8))
let scale = 2.0, dt = 1.0 / 60

final class Drawer: NSObject, MTKViewDelegate {
    var sim: BubbleSim!
    var url: URL?
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) { renderer.render(in: view, sim: sim, colorId: 3, captureURL: url) }
}
let drawer = Drawer()

func load(_ url: URL) -> CGImage {
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else {
        print("FEHLER: Frame nicht geschrieben: \(url.lastPathComponent) (Renderer-Statistik: \(renderer.stats))"); exit(1)
    }
    return i
}
func rgba(_ img: CGImage) -> [UInt8] {
    var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
    let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    return px
}

struct Tile { let base: [UInt8]; let diff: [Float]?; let w: Int; let h: Int }
let positions: [OverlayPosition] = [.untenRechts, .obenMitte, .linksMitte, .rechtsMitte]
let ages = [6, 13, 22]                     // Frames nach dem Auslösen: 0,10 s, 0,22 s, 0,37 s
let crop = 250.0                           // Punkte, Quadrat um den Kopf
var rows: [(OverlayPosition, [Tile])] = []
var globalMax: Float = 0

for p in positions {
    let size = p.panelSize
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
    _ = holder

    let A = BubbleSim(), B = BubbleSim()
    B.speechRipplesAtMouth = false
    for s in [A, B] { s.position = p; s.layout(width: size.width, height: size.height) }
    var frame = 0, spawnFrame = -1
    var wanted: [Int: Int] = [:]          // Frame -> Alter-Index
    var shots: [Int: (a: CGImage, b: CGImage, z: CGImage, head: (Double, Double))] = [:]
    while frame < 600 && shots.count < ages.count {
        let t = Double(frame) * dt
        let calm = spawnFrame >= 0
        // Plappern, dann Schreien; nach der gewählten Schrei-Silbe ruhig weiter schreien (keine neuen Ripples).
        let level = frame < 150 ? 0.6 * (0.55 + 0.45 * sin(t * 7.3)) : 0.95
        let syl = calm ? 0.45 : (frame < 150 ? 0.5 + 0.5 * sin(t * 13.1) : 0.4 + 0.6 * max(0, sin(t * 9)))
        let anger = frame < 150 ? 0 : min(1, Double(frame - 150) / 30)
        for s in [A, B] {
            s.setDrive(.speaking)
            s.applyInput(level: level, syllable: syl, pitchTilt: 0, anger: anger, whisper: 0, mouse: (-500, -500), mouseDown: false, nowMs: Double(frame + 1) * 1000 / 60)
            s.advanceClock(by: dt)
            _ = s.physics(dt)
        }
        if spawnFrame < 0 && frame > 200 {
            for i in 0..<BubbleSim.rippleSlots {
                if let o = A.rippleOrigin(i), o.mouth, o.age <= dt + 1e-9, o.amp > 0.1 { spawnFrame = frame }
            }
            if spawnFrame >= 0 { for (k, a) in ages.enumerated() { wanted[spawnFrame + a] = k } }
        }
        if let k = wanted[frame] {
            func shot(_ s: BubbleSim, _ name: String, zero: Bool) -> CGImage {
                let url = work.appendingPathComponent("\(p.rawValue)-\(k)-\(name).png")
                drawer.sim = s; drawer.url = url
                renderer.debugUniformPatch = zero ? { u in for j in 56..<68 { u[j] = 0 } } : nil
                let before = renderer.stats.capturesWritten
                view.draw()
                // Die PNG-Ausgabe läuft nach Abschluss des Command-Buffers: darauf warten (höchstens 3 s).
                let t0 = Date()
                while renderer.stats.capturesWritten == before && Date().timeIntervalSince(t0) < 3 { usleep(2000) }
                renderer.flushCaptures()
                return load(url)
            }
            let a = shot(A, "mund", zero: false), b = shot(B, "vorher", zero: false), z = shot(A, "ohne", zero: true)
            renderer.debugUniformPatch = nil
            let h = A.symbolAnchor, c = A.toClient(h.x, h.y)
            shots[k] = (a, b, z, (c.x, c.y))
        }
        frame += 1
    }
    guard shots.count == ages.count else { print("FEHLER: \(p.rawValue) keine Schrei-Silbe gefunden"); exit(1) }
    func cropRect(_ head: (Double, Double), _ w: Int, _ h: Int) -> CGRect {
        let side = crop * scale
        var x = head.0 * scale - side / 2, y = head.1 * scale - side / 2
        x = max(0, min(Double(w) - side, x)); y = max(0, min(Double(h) - side, y))
        return CGRect(x: x, y: y, width: side, height: side)
    }
    var tiles: [Tile] = []
    func tile(_ img: CGImage, _ sub: CGImage?, _ r: CGRect) -> Tile {
        let ci = img.cropping(to: r)!
        let base = rgba(ci)
        var diff: [Float]? = nil
        if let sub = sub {
            let o = rgba(sub.cropping(to: r)!)
            var d = [Float](repeating: 0, count: ci.width * ci.height)
            for i in 0..<d.count { d[i] = (abs(Float(base[i * 4]) - Float(o[i * 4])) + abs(Float(base[i * 4 + 1]) - Float(o[i * 4 + 1])) + abs(Float(base[i * 4 + 2]) - Float(o[i * 4 + 2]))) / 3 }
            globalMax = max(globalMax, d.max() ?? 0)
            diff = d
        }
        return Tile(base: base, diff: diff, w: ci.width, h: ci.height)
    }
    let s1 = shots[1]!
    let r = cropRect(s1.head, s1.a.width, s1.a.height)
    tiles.append(tile(s1.a, nil, r))
    for k in 0..<ages.count { let s = shots[k]!; tiles.append(tile(s.a, s.z, r)) }
    tiles.append(tile(s1.b, s1.z, r))
    rows.append((p, tiles))
    print("\(p.rawValue): Schrei-Silbe bei Frame \(spawnFrame), Kopf bei \(Int(s1.head.0)),\(Int(s1.head.1)) pt")
}

// Zusammensetzen: je Position eine Zeile [Bild | Welle 0,10 s | 0,22 s | 0,37 s | vorher 0,22 s].
let T = 250, pad = 14, labelW = 150, headerH = 96
let W = labelW + 5 * T + 6 * pad, H = headerH + rows.count * (T + pad) + pad + 30
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(srgbRed: 0.13, green: 0.14, blue: 0.16, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = ns
func text(_ s: String, _ x: Int, _ yTop: Int, _ size: CGFloat, _ bold: Bool = false, _ color: NSColor = .white) {
    let a: [NSAttributedString.Key: Any] = [.font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size), .foregroundColor: color]
    NSAttributedString(string: s, attributes: a).draw(at: NSPoint(x: x, y: H - yTop - Int(size * 1.25)))
}
text("Sprach-Ripples entstehen auf dem Mund – echter Renderer/Shader, Schrei-Silbe", pad, 10, 20, true)
text("Türkis = Welle (Frame mit Ripples − derselbe Frame ohne Ripple-Uniforms), gleiche Skala in allen Kacheln.", pad, 38, 13, false, NSColor(white: 0.75, alpha: 1))
text("„Vorher“ = Original-Ursprung seitlich am Kopf, bei identischer Physik (nur die Lage des Wellenzentrums unterscheidet sich).", pad, 56, 13, false, NSColor(white: 0.75, alpha: 1))
let cols = ["Figur", "Welle 0,10 s", "Welle 0,22 s", "Welle 0,37 s", "vorher 0,22 s"]
for (ri, row) in rows.enumerated() {
    let y0 = H - headerH - (ri + 1) * (T + pad)
    text(row.0.label, pad, H - y0 - T / 2 - 12, 17, true)
    for (ci, tl) in row.1.enumerated() {
        let x0 = labelW + pad + ci * (T + pad)
        if ri == 0 { text(cols[ci], x0, headerH - 22, 14, true, ci == 4 ? NSColor(srgbRed: 1, green: 0.55, blue: 0.42, alpha: 1) : NSColor(white: 0.85, alpha: 1)) }
        // Kachel: Figur auf Grau; Welle: Figur gedimmt + Wärmebild der Differenz.
        var px = [UInt8](repeating: 0, count: tl.w * tl.h * 4)
        for i in 0..<(tl.w * tl.h) {
            let a = Float(tl.base[i * 4 + 3]) / 255
            var r = Float(tl.base[i * 4]) + (1 - a) * 92, g = Float(tl.base[i * 4 + 1]) + (1 - a) * 96, b = Float(tl.base[i * 4 + 2]) + (1 - a) * 104
            if let d = tl.diff {
                let lum = (0.3 * r + 0.59 * g + 0.11 * b) * 0.42
                let v = min(1, d[i] / max(1, globalMax * 0.32))
                r = lum * (1 - v) + 40 * v; g = lum * (1 - v) + 235 * v; b = lum * (1 - v) + 255 * v
            }
            px[i * 4] = UInt8(min(255, r)); px[i * 4 + 1] = UInt8(min(255, g)); px[i * 4 + 2] = UInt8(min(255, b)); px[i * 4 + 3] = 255
        }
        let tctx = CGContext(data: &px, width: tl.w, height: tl.h, bitsPerComponent: 8, bytesPerRow: tl.w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(tctx.makeImage()!, in: CGRect(x: x0, y: y0, width: T, height: T))
        if ci == 4 { ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.45, blue: 0.3, alpha: 0.9)); ctx.setLineWidth(2); ctx.stroke(CGRect(x: x0, y: y0, width: T, height: T).insetBy(dx: 1, dy: 1)) }
    }
}
text("Ausschnitt je 250 × 250 pt um den Kopf; Positionen mit gleicher Schrei-Silbe; Farbe Lava.", pad, H - 26, 12, false, NSColor(white: 0.6, alpha: 1))
NSGraphicsContext.current = nil
let dest = CGImageDestinationCreateWithURL(outURL as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("Beleg: \(outURL.path)")
