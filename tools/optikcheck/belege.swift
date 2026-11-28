import AppKit
import Metal

// Retina-2×-Vergleichsbögen für Götterspeise und L3-Licht (echter Metal-Renderer, Figur über realistischem Untergrund).

private struct Tile { let image: CGImage; let caption: String }

/// Begrenzungsrechteck der Figur (Client-Punkte, y nach unten) aus dem Alpha eines 2×-Frames.
private func figureBox(_ f: Frame) -> CGRect {
    var box = CGRect.null
    for y in stride(from: 0, to: f.h, by: 2) { for x in stride(from: 0, to: f.w, by: 2) where f.raw[(y * f.w + x) * 4 + 3] > 40 {
        box = box.union(CGRect(x: Double(x) / 2, y: Double(y) / 2, width: 1, height: 1))
    } }
    return box
}

/// Ausschnitt (Client-Punkte) um die Figur mit Seitenverhältnis, an die Kante der Position geschoben, im Panel geklemmt.
private func cropRect(_ box: CGRect, position p: OverlayPosition, size: CGSize, margin: CGFloat) -> CGRect {
    let panel = p.panelSize
    var w = max(box.width + 2 * margin, (box.height + 2 * margin) * size.width / size.height)
    var h = w * size.height / size.width
    w = min(w, CGFloat(panel.width)); h = min(h, CGFloat(panel.height))
    var x = box.midX - w / 2, y = box.midY - h / 2
    if p.edgeX == 1 { x = CGFloat(panel.width) - w } else if p.edgeX == -1 { x = 0 }
    if p.edgeY == -1 { y = CGFloat(panel.height) - h } else if p.edgeY == 1 { y = 0 }
    x = min(max(0, x), CGFloat(panel.width) - w); y = min(max(0, y), CGFloat(panel.height) - h)
    return CGRect(x: x, y: y, width: w, height: h)
}

private func cut(_ image: CGImage, _ r: CGRect) -> CGImage {
    image.cropping(to: CGRect(x: r.minX * 2, y: r.minY * 2, width: r.width * 2, height: r.height * 2).integral)!
}

private func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .regular) {
    (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
}

/// Bogen: Kopfzeile, Spaltentitel, je Zeile Beschriftung links und Kacheln (1 gerenderter Pixel = 1 Bogenpixel).
private func sheet(_ rows: [(String, [Tile])], columns: [String], title: String, subtitle: String, tilePt: CGSize, dark: Bool, to url: URL) {
    let gap: CGFloat = 14, labelW: CGFloat = 178, head: CGFloat = 92, colHead: CGFloat = 26, capH: CGFloat = 22
    let W = labelW + CGFloat(columns.count) * (tilePt.width + gap) + gap
    let H = head + colHead + CGFloat(rows.count) * (tilePt.height + capH + gap) + gap
    let ctx = CGContext(data: nil, width: Int(W * 2), height: Int(H * 2), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: 2, y: 2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let bg = dark ? rgb(0x15171c) : rgb(0xf1f2f5), ink = dark ? rgb(0xeef1f6) : rgb(0x1d222b), sub = dark ? rgb(0x9aa3b2) : rgb(0x5b6472)
    bg.setFill(); CGRect(x: 0, y: 0, width: W, height: H).fill()
    text(title, gap, H - 40, 22, ink, .bold)
    text(subtitle, gap, H - 66, 12.5, sub)
    for (i, c) in columns.enumerated() {
        text(c, labelW + gap + CGFloat(i) * (tilePt.width + gap), H - head - 18, 13, ink, .semibold)
    }
    for (r, row) in rows.enumerated() {
        let top = H - head - colHead - CGFloat(r) * (tilePt.height + capH + gap)
        text(row.0, gap, top - tilePt.height / 2 - 8, 13, ink, .semibold)
        for (i, t) in row.1.enumerated() {
            let x = labelW + gap + CGFloat(i) * (tilePt.width + gap)
            let rect = CGRect(x: x, y: top - tilePt.height, width: tilePt.width, height: tilePt.height)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)); ctx.clip()
            ctx.interpolationQuality = .none
            ctx.draw(t.image, in: rect)
            ctx.restoreGState()
            (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.12)).setStroke()
            let p = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8); p.lineWidth = 0.5; p.stroke()
            text(t.caption, x + 2, top - tilePt.height - capH + 4, 11, sub)
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    let img = ctx.makeImage()!
    savePNG(img, url)
    print("Beleg: \(url.path) (\(img.width) × \(img.height) px)")
}

func writeBelege(to dir: URL) {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for s in Surface.allCases {
        let dark = s == .dark
        // Hintergrund wie die Bildschirmaufnahme auf dem starken Mac: volle Retina-Auflösung (2 Pixel je Punkt).
        func surfaces(_ p: OverlayPosition) -> (tex: RenderBackdrop, img: CGImage) {
            let z = p.panelSize
            let hd = head(makeSim(p))
            let img = surfaceImage(s, width: CGFloat(z.width), height: CGFloat(z.height), scale: 2,
                                   focus: CGPoint(x: hd.c.x, y: Double(z.height) - hd.c.y))
            return (backdrop(img, device: device), img)
        }
        // 1. Vergleich 1:1-Retina-Nahaufnahme: Heute | Klar 0,15 | Standard 0,79 | Satt 0,88
        let close = CGSize(width: 260, height: 230)
        var rows: [(String, [Tile])] = []
        for (p, c, name) in [(OverlayPosition.untenRechts, 1, "Kobalt · unten rechts"), (.obenLinks, 3, "Lava · oben links"),
                             (.untenRechts, 4, "SlimeGrün · unten rechts"), (.untenRechts, 5, "Himbeere · unten rechts")] {
            let sim = makeSim(p)
            let su = surfaces(p)
            let ref = render(rNew, sim, color: c)
            let hd = head(sim)
            let pz = p.panelSize
            var x = hd.c.x - Double(close.width) * 0.45, y = hd.c.y - hd.r * 1.25
            x = min(max(0, x), Double(pz.width) - Double(close.width)); y = min(max(0, y), Double(pz.height) - Double(close.height))
            let crop = CGRect(x: x, y: y, width: Double(close.width), height: Double(close.height))
            var tiles = [Tile(image: cut(composite(ref.image, over: su.img), crop), caption: "Heute (klassisches Gel)")]
            for (st, label) in [(0.15, "Klar 0,15"), (JellyStrengthSetting.standard, "Standard 0,79"), (0.88, "Satt 0,88")] {
                let f = render(rNew, sim, color: c, optics: RenderOptics(jellyEnabled: true, jellyStrength: st), backdrop: su.tex)
                tiles.append(Tile(image: cut(composite(f.image, over: su.img), crop), caption: "Götterspeise \(label)"))
            }
            rows.append((name, tiles))
        }
        sheet(rows, columns: ["Heute", "Götterspeise Klar 0,15", "Götterspeise Standard 0,79", "Götterspeise Satt 0,88"],
              title: "F3 · Knall-Neon · 3D-Brechung · \(s.title)",
              subtitle: "1 gerenderter Pixel = 1 Bogenpixel (Retina 2×). Echter Metal-Renderer, Hintergrund als 2×-Textur wie die Bildschirmaufnahme auf dem starken Mac.",
              tilePt: close, dark: dark, to: dir.appendingPathComponent("goetterspeise-f3-vergleich-\(s.rawValue).png"))

        // 2. Alle 6 Farben bei Standard-Dichte 0,79 gegen Heute (unten rechts, Plappern)
        let p = OverlayPosition.untenRechts
        let sim = makeSim(p)
        let su = surfaces(p)
        let tile = CGSize(width: 230, height: 250)
        let order = [3, 1, 2, 0, 4, 5]
        var today: [Tile] = [], jelly: [Tile] = []
        for c in order {
            let ref = render(rNew, sim, color: c)
            let crop = cropRect(figureBox(ref), position: p, size: tile, margin: 12)
            today.append(Tile(image: cut(composite(ref.image, over: su.img), crop), caption: "Heute"))
            let f = render(rNew, sim, color: c, optics: RenderOptics(jellyEnabled: true, jellyStrength: JellyStrengthSetting.standard), backdrop: su.tex)
            jelly.append(Tile(image: cut(composite(f.image, over: su.img), crop), caption: "Götterspeise 0,79"))
        }
        sheet([("Heute", today), ("Götterspeise 0,79", jelly)], columns: order.map { colorNames[$0]! },
              title: "F3 · Knall-Neon · alle 6 Farben · \(s.title)",
              subtitle: "Standard-Dichte 0,79 gegen das klassische Gel. Retina 2×, unten rechts, echter Metal-Renderer mit 2×-Hintergrundtextur.",
              tilePt: tile, dark: dark, to: dir.appendingPathComponent("goetterspeise-f3-alle-farben-\(s.rawValue).png"))
    }
    let tile = CGSize(width: 300, height: 245)
    var rows: [(String, [Tile])] = []
    for p in [OverlayPosition.obenRechts, .untenMitte] {
        let sim = makeSim(p, "ruhe")
        let bg = browserImage(sim)
        let tex = backdrop(bg, device: device)
        let size = p.panelSize
        let x = p == .obenRechts ? size.width - tile.width : head(sim).c.x - 0.70 * tile.width
        let y = p == .obenRechts ? 0 : size.height - tile.height
        let crop = CGRect(x: x.rounded(), y: y, width: tile.width, height: tile.height)
        let tiles = [0.20, 0.55, 0.68, JellyStrengthSetting.standard].map { strength in
            let optics = RenderOptics(lightMode: .autoEdge, jellyEnabled: true, jellyStrength: strength)
            let frame = render(rNew, sim, color: 3, optics: optics, backdrop: tex)
            return Tile(image: cut(composite(frame.image, over: bg), crop), caption: "Lava")
        }
        rows.append((p.rawValue, tiles))
    }
    sheet(rows, columns: ["Dichte 0,20", "Dichte 0,55", "Dichte 0,68", "Standard 0,79"],
          title: "F3 · Knall-Neon · Browser-Härtetest", subtitle: "Lava über blauem Himmel und dunkelblauem Panel. Auto-Kante, Retina 2×.",
          tilePt: tile, dark: true, to: dir.appendingPathComponent("goetterspeise-f3-browser.png"))
}

/// Gleiche Skalierung und gleicher Animationszeitpunkt innerhalb jeder Reihe.
func writeD2Comparison(to url: URL) {
    let w: CGFloat = 1364, h: CGFloat = 602, gap: CGFloat = 12
    let image = surfaceBitmap(width: w, height: h, scale: 2) {
        let ink = rgb(0x222934)
        rgb(0xf7f8fa).setFill()
        CGRect(x: 0, y: 0, width: w, height: h).fill()
        text("Figurengröße", gap, h - 37, 20, ink, .semibold)
        text("Rahmen- & Notch-Schatten", gap, 260, 20, ink, .semibold)
        func tile(_ rect: CGRect, position: OverlayPosition, size: FigureSize, config: BezelShadowConfig, zoom: CGFloat, caption: String) {
            let sim = makeSim(position, notch: 186, size: size)
            let frame = render(rNew, sim, color: 2, optics: RenderOptics(bezelShadow: config))
            let panel = position.panelSize(for: size)
            let pw = panel.width * zoom, ph = panel.height * zoom
            let notch = position == .obenMitte
            let menu = notch ? CGFloat(38) * zoom : 0
            let top = rect.maxY - menu
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: rect).addClip()
            rgb(0xd2dce9).setFill(); rect.fill()
            if notch {
                rgb(0xe9eef4).setFill()
                CGRect(x: rect.minX, y: top, width: rect.width, height: menu).fill()
                NSColor.black.setFill()
                NSBezierPath(roundedRect: CGRect(x: rect.midX - 93 * zoom, y: top, width: 186 * zoom, height: menu + 6),
                             xRadius: 5, yRadius: 5).fill()
            }
            let x = notch ? rect.midX - pw / 2 : rect.minX
            let dest = CGRect(x: x, y: top - ph, width: pw, height: ph)
            NSGraphicsContext.current!.cgContext.draw(frame.image, in: dest)
            NSGraphicsContext.restoreGraphicsState()
            text(caption, rect.minX, rect.minY - 20, 12.5, ink, .medium)
        }
        let tileW = (w - 7 * gap) / 6
        for (index, p) in [OverlayPosition.obenLinks, .obenMitte].enumerated() {
            for (i, size) in FigureSize.allCases.enumerated() {
                let x = gap + CGFloat(3 * index + i) * (tileW + gap)
                tile(CGRect(x: x, y: 321, width: tileW, height: 232), position: p, size: size, config: .standard,
                     zoom: 0.56, caption: "\(p == .obenLinks ? "Ecke" : "Notch") · \(size.label)")
            }
        }
        let configs: [(String, BezelShadowConfig)] = [("Aus", .init(strength: 0)), ("Standard", .standard),
                ("Kräftig + tief", .init(strength: 1.5, depth: 1.8)), ("Weich", .init(softness: 0.50))]
        let wide = (w - 5 * gap) / 4
        for (i, item) in configs.enumerated() {
            tile(CGRect(x: gap + CGFloat(i) * (wide + gap), y: 30, width: wide, height: 218),
                 position: .obenMitte, size: .medium, config: item.1, zoom: 0.79, caption: item.0)
        }
    }
    savePNG(image, url)
}

/// Identische Pose, Kamera und Hintergrund innerhalb jedes Vorher/Nachher-Paars.
func writeDefaultsComparison(to url: URL) {
    let tile = CGSize(width: 250, height: 210)
    var rows: [(String, [Tile])] = []
    for p in [OverlayPosition.untenMitte, .untenRechts, .obenMitte] {
        let sim = makeSim(p, notch: 186)
        for color in [3, 1] {
            let mask = render(rNew, sim, color: color, optics: RenderOptics(bezelShadow: .init(strength: 0)))
            let crop = cropRect(figureBox(mask), position: p, size: tile, margin: 10)
            for jelly in [false, true] {
                var tiles: [Tile] = []
                for surface in [Surface.dark, .light] {
                    let panel = p.panelSize
                    let bg = surfaceImage(surface, width: panel.width, height: panel.height, scale: 2)
                    let texture = backdrop(bg, device: device)
                    let old = RenderOptics(jellyEnabled: jelly, jellyStrength: 0.85, bezelShadow: .legacyVariantB)
                    let current = RenderOptics(jellyEnabled: jelly)
                    for optics in [old, current] {
                        let frame = render(rNew, sim, color: color, optics: optics, backdrop: texture)
                        check("Beleg \(p.rawValue) \(colorNames[color]!) \(surface.title) \(jelly ? "F3" : "Gel") \(optics == old ? "alt" : "neu")",
                              frame.hdrBad == 0 && edgeStats(frame, ref: mask).outside == 0)
                        tiles.append(Tile(image: cut(composite(frame.image, over: bg), crop),
                                          caption: "\(colorNames[color]!) · \(jelly ? "Götterspeise F3" : "Klassisches Gel")"))
                    }
                }
                rows.append((p == .obenMitte ? "Oben Mitte · Notch" : p.label, tiles))
            }
        }
    }
    sheet(rows, columns: ["Dunkel · vorher", "Dunkel · nachher", "Hell · vorher", "Hell · nachher"],
          title: "Schatten und Gel-Dichte", subtitle: "Stärke / Weichheit / Tiefe / Gel-Dichte     Vorher   1,00 / 0,21 / 1,02 / 0,85     Nachher   0,75 / 0,46 / 1,25 / 0,79     ·     Metal, Retina 2×",
          tilePt: tile, dark: false, to: url)
}
