import Cocoa
import ImageIO

// Umzieh-Belegbild. Aufruf: umziehen-beleg <ausgabe.png> <lauf-ordner>...
let args = CommandLine.arguments
let outURL = URL(fileURLWithPath: args[1])
let runs = args.dropFirst(2).map { URL(fileURLWithPath: $0, isDirectory: true) }
func load(_ url: URL) -> CGImage? {
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(s, 0, nil)
}
func rect(_ a: Any?) -> NSRect { let v = (a as? [Double]) ?? [0, 0, 0, 0]; return NSRect(x: v[0], y: v[1], width: v[2], height: v[3]) }
let labels = ["1 · Ziehen: elastisch gedehnt", "2 · Weitergezogen: gelöst, Ziel-Marke", "3 · Losgelassen: eingerastet"]
let k: CGFloat = 0.25, pad: CGFloat = 18, labelH: CGFloat = 30, headerH: CGFloat = 86
var rows: [(von: String, nach: String, screen: NSRect, info: [String: Any], dir: URL)] = []
for d in runs {
    guard let data = try? Data(contentsOf: d.appendingPathComponent("grafiktest-bericht.json")),
          let r = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let u = r["umziehen"] as? [String: Any] else {
        print("FEHLER: kein Umzieh-Bericht in \(d.path)"); exit(1)
    }
    rows.append((u["von"] as? String ?? "?", u["nach"] as? String ?? "?", rect(u["bildschirm"]), u, d))
}
let sw = rows.map { $0.screen.width * k }.max() ?? 640, sh = rows.map { $0.screen.height * k }.max() ?? 360
let W = Int(pad + 3 * (sw + pad)), H = Int(headerH + CGFloat(rows.count) * (sh + labelH + pad) + pad)
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
func text(_ s: String, _ x: CGFloat, _ yTop: CGFloat, _ size: CGFloat, bold: Bool = false, color: NSColor = .white) {
    NSAttributedString(string: s, attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size), .foregroundColor: color])
        .draw(at: NSPoint(x: x, y: CGFloat(H) - yTop - size * 1.25))
}
text("Umziehen per Weiterziehen – echter Grafiktest-Lauf der Lab-App (geskripteter Zeiger)", pad, 12, 21, bold: true)
text("Bildschirm verkleinert (1:4). Figur = echte Renderer-Frames; Ziel-Marke = ihre eigenen Layer gerendert (keine Bildschirmaufnahme); Pfeil = Zeigerposition.", pad, 42, 13, color: NSColor(white: 0.75, alpha: 1))
text("Zug bis ≈ 243 pt vom Greifpunkt bleibt elastisch; darüber löst sich die Figur, taucht ab, die Marke zeigt das Ziel; Loslassen rastet dort ein.", pad, 60, 13, color: NSColor(white: 0.75, alpha: 1))
func arrow(at p: CGPoint) {
    let path = CGMutablePath()
    let pts: [CGPoint] = [(0, 0), (0, -22), (5.5, -17), (9.5, -26), (13, -24.5), (9, -15.5), (16, -15.5)].map { CGPoint(x: p.x + $0.0, y: p.y + $0.1) }
    path.addLines(between: pts); path.closeSubpath()
    ctx.addPath(path); ctx.setFillColor(.white); ctx.setStrokeColor(.black); ctx.setLineWidth(1.6); ctx.drawPath(using: .fillStroke)
}
for (ri, row) in rows.enumerated() {
    let top = CGFloat(H) - headerH - CGFloat(ri) * (sh + labelH + pad)
    let scr = row.screen
    func map(_ r: NSRect, _ ox: CGFloat, _ oy: CGFloat) -> CGRect {
        CGRect(x: ox + (r.minX - scr.minX) * k, y: oy + (r.minY - scr.minY) * k, width: r.width * k, height: r.height * k)
    }
    for col in 0..<3 {
        let ox = pad + CGFloat(col) * (sw + pad), oy = top - labelH - sh
        text(col == 0 ? "\(labels[col])   (Start \(row.von) → Ziel \(row.nach))" : labels[col], ox, CGFloat(H) - top + 6, 14, bold: col == 0,
             color: col == 0 ? .white : NSColor(white: 0.85, alpha: 1))
        let screenRect = CGRect(x: ox, y: oy, width: scr.width * k, height: scr.height * k)
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(srgbRed: 0.20, green: 0.27, blue: 0.38, alpha: 1), CGColor(srgbRed: 0.33, green: 0.30, blue: 0.42, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.saveGState(); ctx.clip(to: screenRect)
        ctx.drawLinearGradient(g, start: CGPoint(x: screenRect.minX, y: screenRect.maxY), end: CGPoint(x: screenRect.maxX, y: screenRect.minY), options: [])
        ctx.interpolationQuality = .high
        switch col {
        case 0:
            if let img = load(row.dir.appendingPathComponent("01-umziehen-1-gedehnt.png")) { ctx.draw(img, in: map(rect(row.info["panelVorher"]), ox, oy)) }
        case 1:
            if let m = load(row.dir.appendingPathComponent("umziehen-marke.png")) { ctx.draw(m, in: map(rect(row.info["marke"]), ox, oy)) }
            if let img = load(row.dir.appendingPathComponent("02-umziehen-2-geloest.png")) { ctx.draw(img, in: map(rect(row.info["panelVorher"]), ox, oy)) }
            let z = (row.info["zeiger"] as? [Double]) ?? [0, 0]
            arrow(at: CGPoint(x: ox + (z[0] - scr.minX) * k, y: oy + (z[1] - scr.minY) * k))
            // Lupe: dieselbe Marke 1:2 (statt 1:4), damit Schein und Ringe erkennbar sind.
            if let m = load(row.dir.appendingPathComponent("umziehen-marke.png")) {
                let mr = rect(row.info["marke"]), lw = mr.width * 0.5, lh = mr.height * 0.5
                let cx = ox + screenRect.width / 2 - lw / 2, cy = oy + screenRect.height / 2 - lh / 2
                let box = CGRect(x: cx - 8, y: cy - 8, width: lw + 16, height: lh + 30)
                ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.27, blue: 0.38, alpha: 1)); ctx.fill(box)
                ctx.draw(m, in: CGRect(x: cx, y: cy, width: lw, height: lh))
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.5)); ctx.setLineWidth(1); ctx.stroke(box)
                NSAttributedString(string: "Lupe 1:2", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 0.85, alpha: 1)])
                    .draw(at: NSPoint(x: box.minX + 4, y: box.maxY - 17))
            }
        default:
            if let img = load(row.dir.appendingPathComponent("04-umziehen-4-angekommen.png")) { ctx.draw(img, in: map(rect(row.info["panelNachher"]), ox, oy)) }
        }
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35)); ctx.setLineWidth(1); ctx.stroke(screenRect.insetBy(dx: 0.5, dy: 0.5))
    }
}
NSGraphicsContext.current = nil
let dest = CGImageDestinationCreateWithURL(outURL as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("Beleg: \(outURL.path)")
