import AppKit
import Metal
import MetalKit

// Realistische Untergründe für Götterspeise- und Licht-Belege (helles macOS-Fenster, dunkler Code-Editor) und Bildhilfen.
// Gezeichnet in Panel-Punkten (y nach oben), wie in tools/randschattencheck/Comparisons.swift.

enum Surface: String, CaseIterable {
    case light = "hell", dark = "dunkel"
    var title: String { self == .light ? "Helles Fenster" : "Dunkler Code-Editor" }
}

private func label(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .regular, mono: Bool = false) {
    let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
}
func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
private func fill(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat = 0) {
    color.setFill()
    NSBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius).fill()
}

/// Untergrund über die ganze Panelfläche (w × h Punkte). `line`: senkrechte schwarze Messlinie bei x (Brechungsprüfung).
/// `focus`: Kopfmitte in Panel-Punkten (y nach oben); dort liegt der blaue Button (wie in glas-probe direkt hinter der Figur).
func drawSurface(_ surface: Surface, width w: CGFloat, height h: CGFloat, line: CGFloat? = nil, focus: CGPoint? = nil) {
    switch surface {
    case .light:
        fill(rgb(0xfafafc), 0, 0, w, h)
        fill(rgb(0xe9eaf0), 0, 0, 120, h)
        for (i, s) in ["Übersicht", "Heute", "Geplant", "Alle Listen", "Arbeit", "Privat", "Ideen", "Einkauf"].enumerated() {
            let y = h - 68 - CGFloat(i) * 26
            if i == 1 { fill(rgb(0xd1dfef), 6, y - 3, 106, 22, radius: 6) }
            fill([rgb(0x5881aa), rgb(0xe0614f), rgb(0x48a868), rgb(0xe2a33a)][i % 4], 13, y + 2, 9, 9, radius: 2)
            label(s, 28, y, 11, rgb(0x38455b))
        }
        label("Heute", 134, h - 77, 24, rgb(0x242c39), .bold)
        let items = ["Entwürfe besprechen", "Farben abstimmen", "Illustrationen sichten", "Notizen zusammenfassen", "Mappe vorbereiten",
                     "Termin bestätigen", "Rechnung schreiben", "Fotos sortieren", "Lieferung prüfen", "Präsentation üben", "Mails beantworten"]
        for (i, s) in items.enumerated() {
            let y = h - 113 - CGFloat(i) * 36
            guard y > 6 else { break }
            fill(rgb(0xe6e7ed), 131, y - 4, w - 141, 32, radius: 7)
            fill(.white, 132, y - 3, w - 143, 30, radius: 6)
            // Checkbox (abwechselnd angehakt, macOS-Blau) statt Farbpunkt
            if i % 2 == 0 {
                fill(rgb(0x2878da), 140, y + 2, 13, 13, radius: 3.5)
                label("✓", 142, y + 0.5, 11, .white, .bold)
            } else {
                fill(rgb(0xaab2c0), 140, y + 2, 13, 13, radius: 3.5)
                fill(.white, 141, y + 3, 11, 11, radius: 2.5)
            }
            label(s, 160, y + 1, 12, rgb(0x374151))
            if i % 3 == 0 { fill(rgb(0xe1e9ff), w - 118, y + 2, 42, 14, radius: 6); label(i == 0 ? "Team" : "Privat", w - 112, y + 2, 9.5, rgb(0x3d5689)) }
            label(["Heute", "Morgen", "Fr", "Mo"][i % 4], w - 70, y + 1, 11, rgb(0x8a93a3))
        }
        // Zweite Spalte (rechte Fensterhälfte): Details mit Checkboxen und Schrift, damit hinter jeder Figurlage Text liegt.
        let detail = ["Projektmappe Nordsee", "Entwurf sichern", "Farbe abstimmen", "Vorschau zeigen", "Freigabe erteilen", "Notiz anheften",
                      "Termin eintragen", "Dateien prüfen", "Mappe teilen", "Version ablegen", "Fotos auswählen", "Texte korrigieren",
                      "Druckdaten senden", "Archiv anlegen"]
        let dx = focus.map { min(max(300, $0.x - 120), w - 250) } ?? max(300, w * 0.56)
        fill(rgb(0xfbfbfd), dx - 10, 0, w - dx + 10, h - 33)
        fill(rgb(0xd8dce6), dx - 10, 0, 0.8, h - 33)
        for (i, s) in detail.enumerated() {
            let y = h - 70 - CGFloat(i) * 32
            guard y > 6 else { break }
            if i == 0 { label(s, dx + 4, y - 4, 17, rgb(0x202637), .semibold); continue }
            fill(rgb(0xd8dce6), dx + 4, y - 7, w - dx - 14, 0.7)
            if i % 2 == 1 {
                fill(rgb(0x2878da), dx + 5, y, 12, 12, radius: 3)
                label("✓", dx + 6.5, y - 1.5, 10, .white, .bold)
            } else {
                fill(rgb(0xaab2c0), dx + 5, y, 12, 12, radius: 3)
                fill(.white, dx + 6, y + 1, 10, 10, radius: 2)
            }
            label(s, dx + 24, y - 2, 12, rgb(0x202637))
            if i % 3 == 0 { fill(rgb(0xe1e9ff), dx + 150, y - 1, 40, 14, radius: 6); label(i % 2 == 0 ? "Team" : "Privat", dx + 156, y - 1, 9.5, rgb(0x3d5689)) }
            label(["Heute 09:30", "Morgen", "Fr 14:00", "Mo", "vor 2 Std."][i % 5], dx + 198, y - 1, 11, rgb(0x6b7385))
        }
        fill(rgb(0xf3f3f7), 0, h - 33, w, 33)
        label("Erinnerungen", 130, h - 25, 13, rgb(0x445064), .semibold)
    case .dark:
        fill(rgb(0x1e2230), 0, 0, w, h)
        fill(rgb(0x171c28), 0, 0, 92, h)
        label("EXPLORER", 8, h - 57, 9, rgb(0x99a8bb), .semibold)
        for (i, s) in ["▾ Sources", "  Palette", "  Preview", "  Scene", "  Jelly", "▸ Assets", "▸ Tests"].enumerated() {
            label(s, 6, h - 82 - CGFloat(i) * 21, 10, rgb(0xb3bdce), mono: true)
        }
        let code = ["struct Palette: Equatable, Hashable, Sendable {", "    let sky: Color = .init(red: 0.31, green: 0.52, blue: 0.94)",
                    "    let ocean: Color = .init(red: 0.08, green: 0.36, blue: 0.62)", "", "    func paint(into canvas: inout Canvas, time t: Double) {",
                    "        let wave = sin(t * 2.0) * 0.5 + 0.5 // weicher Übergang zwischen Himmel und Meer",
                    "        canvas.fill(mix(sky, ocean, wave), rect: canvas.bounds.insetBy(dx: 12, dy: 12))", "    }", "}", "",
                    "// Preview: Götterspeise bricht den Hintergrund, Zeilen dahinter wirken bauchig verzogen",
                    "let jelly = Jelly(density: 0.62, color: .lava, refractiveIndex: 1.35, bubbles: true)",
                    "for (index, row) in rows.enumerated() where row.isVisible && index % 2 == 0 {",
                    "    row.render(into: &canvas, highlight: index == selectedRow ? .accent : .none)", "}",
                    "canvas.draw(palette, at: CGPoint(x: 240, y: 180), scale: 1.25, opacity: 0.92)",
                    "print(\"rendered \\(rows.count) rows in \\(clock.elapsed) ms\")", "return canvas", "", "// Ende der Vorschau"]
        for (i, s) in code.enumerated() {
            let y = h - 58 - CGFloat(i) * 19
            guard y > 22 else { break }
            label("\(i + 1)", 98, y, 10, rgb(0x778297), mono: true)
            label(s, 122, y, 11, [rgb(0xc599e6), rgb(0x86c8ec), rgb(0xe4b879), rgb(0x92cab5)][i % 4], mono: true)
        }
        fill(rgb(0x2c3341), 0, h - 33, w, 33)
        label("Palette.swift", 105, h - 24, 12, rgb(0xc3d0e0), mono: true)
        // Zweiter Editor rechts (geteilte Ansicht): bunte Syntax direkt hinter jeder Figurlage.
        let dx = focus.map { min(max(300, $0.x - 120), w - 230) } ?? max(300, w * 0.54)
        fill(rgb(0x1b2030), dx - 8, 17, w - dx + 8, h - 50)
        fill(rgb(0x3a4256), dx - 8, 17, 0.8, h - 50)
        let words: [[(String, Int)]] = [[("struct ", 0xf2a0ce), ("Palette", 0x8dd5e8), (" {", 0xdde5f7)],
                                        [("  let ", 0xf2a0ce), ("tinte", 0xdde5f7), (" = .mint", 0x9cdeb7), (".opacity(0.8)", 0x92cbff)],
                                        [("  let ", 0xf2a0ce), ("radius", 0xdde5f7), (" = 24", 0xf4bb83)],
                                        [("  func ", 0xf2a0ce), ("mischen", 0x92cbff), ("(mit farbe: Color) {", 0xdde5f7)],
                                        [("    return ", 0xefabdc), ("glas", 0xa6daf0), (".klar", 0xdde5f7), ("(tinte)", 0xf4bb83)],
                                        [("  }", 0xdde5f7), ("  // fertig gemischt", 0x86a297)], [("}", 0xdde5f7), (" // Ende Palette", 0x86a297)],
                                        [("// Vorschau: Götterspeise", 0x86a297)]]
        for i in 0..<40 {
            let y = h - 58 - CGFloat(i) * 17
            guard y > 22 else { break }
            label("\(46 + i)", dx, y, 9, rgb(0x7e8ba5), mono: true)
            var x = dx + 22
            for (word, c) in words[i % 8] {
                label(word, x, y, 11, rgb(c), mono: true)
                x += (word as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)]).width
            }
        }
        fill(rgb(0x33495e), 0, 0, w, 17)
        label("main     Swift", 8, 2, 9, rgb(0xd5dfe9), mono: true)
    }
    for (i, c) in [0xfa645b, 0xf2be4f, 0x5abf6b].enumerated() { fill(rgb(c), 9 + CGFloat(i) * 15, h - 21, 10, 10, radius: 5) }
    if let f = focus {
        // Blauer Standard-Button direkt unter dem Gesicht (scharfe Kante + weiße Schrift: Brechung sofort sichtbar).
        let bx = min(max(8, f.x - 52), w - 104), by = min(max(8, f.y - 78), h - 60)
        fill(surface == .light ? rgb(0x1f6fe0) : rgb(0x2f6fdc), bx, by, 96, 26, radius: 7)
        label(surface == .light ? "Speichern" : "Ausführen", bx + 16, by + 5, 13, .white, .medium)
    }
    if let x = line { fill(.black, x - 1.5, 0, 3, h) }
}

/// Untergrund als Bild (Pixel = Punkte × scale, sRGB, Ursprung oben links).
/// `blank`: nur reines Weiß (Messgrund für Farbe und Meniskus).
func surfaceImage(_ surface: Surface, width w: CGFloat, height h: CGFloat, scale: CGFloat, line: CGFloat? = nil, focus: CGPoint? = nil, blank: Bool = false) -> CGImage {
    surfaceBitmap(width: w, height: h, scale: scale) {
        if blank { fill(.white, 0, 0, w, h) }
        else { drawSurface(surface, width: w, height: h, line: line, focus: focus) }
    }
}

/// Dunkle Browserleiste, blauer Himmel und dunkelblaues Panel wie in der G3-Auswahlprobe.
func browserImage(_ sim: BubbleSim) -> CGImage {
    let size = sim.position.panelSize
    let w = size.width, h = size.height
    let head = sim.toClient(sim.head.x, sim.head.y)
    let panelTop = h - head.y + (sim.position.isTop ? 24 : -2)
    let barBottom = panelTop + (sim.position.isTop ? 22 : 31)
    let left = head.x + 43 - 252
    return surfaceBitmap(width: w, height: h, scale: 2) {
        fill(rgb(0x007aff), 0, 0, w, h)
        fill(rgb(0x242628), 0, barBottom, w, h - barBottom)
        fill(rgb(0x45484b), left + 70, barBottom + 3, 168, 24, radius: 9)
        label("Projekte", left + 86, barBottom + 8, 12, .white)
        fill(rgb(0x153344), left, panelTop - 350, 252, 350, radius: 16)
        label("Regler", left + 15, panelTop - 35, 18, .white, .semibold)
    }
}

func surfaceBitmap(width w: CGFloat, height h: CGFloat, scale: CGFloat, draw: () -> Void) -> CGImage {
    let pw = Int(w * scale), ph = Int(h * scale)
    let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

/// Wie die Vorschau/Bildschirmaufnahme: mipmapped sRGB-Textur aus einem Bild.
func backdrop(_ image: CGImage, device: MTLDevice) -> RenderBackdrop {
    guard let queue = device.makeCommandQueue(), let backdrop = RenderBackdrop.fromImage(image, queue: queue) else {
        fatalError("sRGB-Hintergrund konnte nicht erzeugt werden")
    }
    return backdrop
}

/// RGBA8 (vormultipliziert, Zeilen von oben) eines Bilds.
struct Pixels {
    let w: Int, h: Int
    var px: [UInt8]
    init(_ image: CGImage) {
        w = image.width; h = image.height
        px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    @inline(__always) func at(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let i = (y * w + x) * 4
        return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]), Int(px[i + 3]))
    }
}

/// Rohbytes eines CGImage (für exakte Bitvergleiche).
func rawBytes(_ image: CGImage) -> [UInt8] { [UInt8](image.dataProvider!.data! as Data) }

/// Figur über Untergrund legen (vormultipliziert „über“), Ergebnis in Pixeln.
func composite(_ figure: CGImage, over bg: CGImage) -> CGImage {
    let ctx = CGContext(data: nil, width: figure.width, height: figure.height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let r = CGRect(x: 0, y: 0, width: figure.width, height: figure.height)
    ctx.interpolationQuality = .high
    ctx.draw(bg, in: r)
    ctx.draw(figure, in: r)
    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, _ url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image, nil)
    CGImageDestinationFinalize(d)
}
