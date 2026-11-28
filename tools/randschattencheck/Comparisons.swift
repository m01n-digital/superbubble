import AppKit
import ImageIO

private enum Surface: String, CaseIterable {
    case light = "fenster-hell", editor = "editor-dunkel", desktop = "schreibtisch"
    var title: String {
        switch self {
        case .light: return "Helles Fenster"
        case .editor: return "Dunkler Editor"
        case .desktop: return "Farbiger Schreibtisch"
        }
    }
}

private func label(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor,
                   _ weight: NSFont.Weight = .regular, mono: Bool = false) {
    let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
}
private func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: 1)
}
private func fill(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat = 0) {
    color.setFill()
    NSBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius).fill()
}

private func background(_ surface: Surface, width w: CGFloat, height h: CGFloat) {
    switch surface {
    case .light:
        fill(rgb(0xfafafc), 0, 0, w, h)
        fill(rgb(0xe9eaf0), 0, 0, 105, h)
        for (i, s) in ["Übersicht", "Heute", "Geplant", "Alle Listen", "Arbeit", "Privat"].enumerated() {
            let y = h-68-CGFloat(i)*26
            if i == 1 { fill(rgb(0xd1dfef), 6, y-3, 92, 22, radius: 6) }
            fill(rgb(0x5881aa), 13, y+2, 9, 9, radius: 2)
            label(s, 28, y, 11, rgb(0x38455b))
        }
        label("Heute", 119, h-77, 24, rgb(0x242c39), .bold)
        for (i, s) in ["Entwürfe besprechen", "Farben abstimmen", "Illustrationen sichten", "Notizen zusammenfassen", "Mappe vorbereiten"].enumerated() {
            let y = h-113-CGFloat(i)*36
            fill(rgb(0xe6e7ed), 116, y-4, w-126, 32, radius: 7)
            fill(.white, 117, y-3, w-128, 30, radius: 6)
            fill(rgb(0x8dabbf), 126, y+4, 10, 10, radius: 5)
            label(s, 145, y+1, 12, rgb(0x374151))
        }
        fill(rgb(0xf3f3f7), 0, h-33, w, 33)
        label("Erinnerungen", 115, h-25, 13, rgb(0x445064), .semibold)
        label("⌕  Suchen", w-82, h-24, 11, rgb(0x737d8c))
    case .editor:
        fill(rgb(0x202533), 0, 0, w, h)
        fill(rgb(0x171c28), 0, 0, 78, h)
        label("EXPLORER", 8, h-57, 9, rgb(0x99a8bb), .semibold)
        for (i,s) in ["▾ Sources", "  Palette", "  Preview", "  Scene", "▸ Assets"].enumerated() {
            label(s, 6, h-82-CGFloat(i)*21, 10, rgb(0xb3bdce), mono: true)
        }
        let code = ["struct Palette {", "    let sky: Color", "    let ocean: Color", "", "    func paint() {",
                    "        let t = time", "        mix(sky, ocean, t)", "    }", "}", "", "// Preview", "canvas.draw(palette)"]
        for (i,s) in code.enumerated() {
            let y = h-58-CGFloat(i)*19
            label("\(i+1)", 83, y, 10, rgb(0x778297), mono: true)
            label(s, 105, y, 11, [rgb(0xc599e6), rgb(0x86c8ec), rgb(0xe4b879), rgb(0x92cab5)][i%4], mono: true)
        }
        fill(rgb(0x2c3341), 0, h-33, w, 33)
        label("Palette.swift", 91, h-24, 12, rgb(0xc3d0e0), mono: true)
        fill(rgb(0x33495e), 0, 0, w, 17)
        label("main     Swift", 8, 2, 9, rgb(0xd5dfe9), mono: true)
    case .desktop:
        NSGradient(colors: [rgb(0x314684), rgb(0x6c91a2), rgb(0xf2c49c)])!.draw(in: CGRect(x: 0,y: 0,width: w,height: h), angle: 50)
        for (i,c) in [0x365778, 0x3d7882, 0x63989b].enumerated() {
            let k = CGFloat(i), path = NSBezierPath()
            path.move(to: .zero); path.line(to: CGPoint(x: 0,y: h*(0.2+0.13*k)))
            path.curve(to: CGPoint(x: w,y: h*(0.65-0.15*k)), controlPoint1: CGPoint(x: w*0.33,y: h*(0.8-0.15*k)), controlPoint2: CGPoint(x: w*0.62,y: h*(0.12-0.15*k)))
            path.line(to: CGPoint(x: w,y: 0)); path.close(); rgb(c).withAlphaComponent(0.70).setFill(); path.fill()
        }
        fill(rgb(0xd8e0e9), -7, 22, w*0.43, 105, radius: 9)
        fill(rgb(0xf6f6f8), -7, 23, w*0.43-1, 82, radius: 7)
        label("Dokumente", 13, 107, 11, rgb(0x303b48), .semibold)
        label("Projektmappe", 14, 74, 11, rgb(0x39465a))
        label("Farbproben", 14, 49, 11, rgb(0x39465a))
        for (i,name) in ["Entwürfe", "Archiv"].enumerated() {
            let y = h-55-CGFloat(i)*66
            fill(rgb(0x5cb8e6), w-58,y+12,19,11,radius: 3); fill(rgb(0x78ccf4),w-58,y,34,19,radius: 3)
            label(name, w-68,y-16,11,.white,.medium)
        }
    }
    if surface != .desktop {
        for (i,c) in [0xfa645b,0xf2be4f,0x5abf6b].enumerated() { fill(rgb(c), 9+CGFloat(i)*15,h-21,10,10,radius: 5) }
    }
}

private func crop(_ item: Comparison, aspect: CGFloat) -> CGRect {
    let im = item.reference
    var box = CGRect.null
    for y in stride(from: 0, to: im.h, by: 4) {
        for x in stride(from: 0, to: im.w, by: 4) where im.px[(y*im.w+x)*4+3] > 128 {
            box = box.union(CGRect(x: x, y: y, width: 4, height: 4))
        }
    }
    let height = min(CGFloat(im.h), max(box.height+120, (box.width+120)/aspect))
    let width = height*aspect
    let x = item.position.edgeX < 0 ? 0 : item.position.edgeX > 0 ? CGFloat(im.w)-width : box.midX-width/2
    let y = item.position.edgeY > 0 ? 0 : item.position.edgeY < 0 ? CGFloat(im.h)-height : box.midY-height/2
    return CGRect(x: x,y: y,width: width,height: height)
}

private let columnTitles = ["Alter 2D-Verlauf · 23e486a", "Neu · 3D-Rahmen- & Notch-Schatten"]

private func save(_ ctx: CGContext, _ out: URL) throws {
    guard let image = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    print("Beleg: \(out.path) (\(image.width) × \(image.height) px)")
}

/// Ein Bogen: je Zeile Referenz, alter 2D-Verlauf und neuer 3D-Schatten auf demselben Untergrund. `oneToOne`: Ausschnitt
/// an der Kontaktkante, ein gerenderter Pixel = ein Bogenpixel (keine Skalierung).
private func board(_ items: [Comparison], surface: Surface, heading: String, reference: String, oneToOne: Bool, to out: URL) throws {
    let tile = oneToOne ? CGSize(width: 330, height: 230) : CGSize(width: 400, height: 263), gap: CGFloat = 12
    let w = 3*tile.width + 4*gap, row = tile.height+39, h = 78+CGFloat(items.count)*row
    let ctx = CGContext(data: nil, width: Int(w*2), height: Int(h*2), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: 2, y: 2); ctx.interpolationQuality = oneToOne ? .none : .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    fill(rgb(0xf1f2f4), 0, 0, w, h)
    label(heading, gap, h-33, 22, rgb(0x283444), .bold)
    for (c,s) in (["Referenz · "+reference] + columnTitles).enumerated() {
        label(s,gap+CGFloat(c)*(tile.width+gap),h-60,14,rgb(0x344153),.semibold)
    }
    for (i,item) in items.enumerated() {
        let top = h-79-CGFloat(i)*row
        label(item.title,gap,top-2,12,rgb(0x344153),.medium)
        let bar: CGFloat = item.notch ? 20 : 0
        var src = crop(item, aspect: tile.width/(tile.height-bar))
        if oneToOne {
            // Ausschnitt in Renderpixeln (2× Bogenauflösung = 1:1), an die anliegende(n) Kante(n) geschoben.
            let im = item.reference
            let cw = 2*tile.width, ch = 2*(tile.height-bar)
            let x = item.position.edgeX < 0 ? 0 : item.position.edgeX > 0 ? CGFloat(im.w)-cw : (CGFloat(im.w)-cw)/2
            let y = item.position.edgeY > 0 ? 0 : item.position.edgeY < 0 ? CGFloat(im.h)-ch : src.midY-ch/2
            src = CGRect(x: x, y: max(0, min(CGFloat(im.h)-ch, y)), width: cw, height: ch)
        }
        let factor = tile.width/src.width
        for (c,im) in [item.reference, item.released, item.current].enumerated() {
            ctx.saveGState()
            ctx.translateBy(x: gap+CGFloat(c)*(tile.width+gap), y: top-tile.height-8)
            ctx.clip(to: CGRect(origin: .zero, size: tile))
            background(surface, width: tile.width, height: tile.height)
            ctx.saveGState(); ctx.clip(to: CGRect(x: 0,y: 0,width: tile.width,height: tile.height-bar))
            ctx.draw(im.cg, in: CGRect(x: -src.minX*factor, y: (src.maxY-CGFloat(im.h))*factor,
                                       width: CGFloat(im.w)*factor,height: CGFloat(im.h)*factor))
            ctx.restoreGState()
            if item.notch {
                // Orientierung: Menüleiste und schwarzes Notch-Rechteck (186 pt) über dem Panel.
                fill(rgb(0xd6dce3),0,tile.height-bar,tile.width,bar)
                let mid = (CGFloat(im.w)/2-src.minX)*factor, nw = 186*scale*factor
                fill(.black,mid-nw/2,tile.height-bar,nw,bar+8,radius: 7)
            }
            ctx.restoreGState()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    try save(ctx, out)
}

/// Positionen auf drei Untergründen (hell, dunkel, farbig): `positionen-<untergrund>.png`.
func writeComparisons(_ items: [Comparison], to dir: URL, reference: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for surface in Surface.allCases {
        try board(items, surface: surface, heading: "Positionen · " + surface.title, reference: reference, oneToOne: false,
                  to: dir.appendingPathComponent("positionen-" + surface.rawValue + ".png"))
    }
}

/// Alle sechs Gel-Farben, Lichtseite und Schattenseite, auf hellem und dunklem Untergrund: `farben-<untergrund>.png`.
func writeColorBoard(_ items: [Comparison], to dir: URL, reference: String) throws {
    for surface in [Surface.light, .editor] {
        try board(items, surface: surface, heading: "Sechs Farben · " + surface.title, reference: reference, oneToOne: false,
                  to: dir.appendingPathComponent("farben-" + surface.rawValue + ".png"))
    }
}

/// 1:1-Nahaufnahme der Kontaktkanten auf hellem und dunklem Untergrund: `nahaufnahme-<untergrund>.png`.
func writeCloseups(_ items: [Comparison], to dir: URL, reference: String) throws {
    for surface in [Surface.light, .editor] {
        try board(items, surface: surface, heading: "Nahaufnahme 1:1 · " + surface.title, reference: reference, oneToOne: true,
                  to: dir.appendingPathComponent("nahaufnahme-" + surface.rawValue + ".png"))
    }
}
