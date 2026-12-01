import Cocoa

/// Farbiges 3D-Gel-Figur-Icon für die Menüleiste (18×18 pt, vektorgezeichnet, daher auf Retina knackscharf).
enum StatusIcon {
    enum Badge { case none, starting, recording, transcribing, demo, error }

    /// (Körperschatten, Mittelton, heller Rand/Glanz) je Farb-ID 0...5: Mint, Kobalt, Sonnengelb, Lava, SlimeGrün, Himbeere
    /// (Farb-ID 6: siehe `palette(colorId:customColor:)`).
    private static let palettes: [(NSColor, NSColor, NSColor)] = {
        func c(_ r: Int, _ g: Int, _ b: Int) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
        return [
            (c(0, 170, 140), c(15, 215, 180), c(170, 255, 235)),
            (c(30, 80, 225), c(60, 125, 250), c(170, 205, 255)),
            (c(255, 170, 0), c(255, 205, 30), c(255, 245, 160)),
            (c(255, 90, 0), c(255, 125, 15), c(255, 200, 90)),
            (c(70, 175, 15), c(115, 215, 40), c(215, 255, 130)),
            (c(205, 25, 105), c(240, 55, 135), c(255, 175, 215)),
        ]
    }()

    /// (Körperschatten, Mittelton, heller Rand/Glanz) einer Farb-ID – auch für die Farbfelder im Einstellungsfenster.
    /// Farb-ID 6 („Eigene Farbe“) leitet die Palette aus `customColor` ab; ungültige IDs zeigen Lava.
    static func palette(colorId: Int, customColor: CustomBubbleColor = .standard) -> (shadow: NSColor, mid: NSColor, light: NSColor) {
        if colorId == CustomBubbleColor.colorId {
            let p = customColor.iconPalette
            func c(_ v: (Double, Double, Double)) -> NSColor { NSColor(srgbRed: v.0, green: v.1, blue: v.2, alpha: 1) }
            return (c(p.shadow), c(p.mid), c(p.light))
        }
        let p = palettes[(0...5).contains(colorId) ? colorId : CustomBubbleColor.defaultColorId]
        return (p.0, p.1, p.2)
    }

    static func image(colorId: Int, badge: Badge = .none, customColor: CustomBubbleColor = .standard) -> NSImage {
        let p = palette(colorId: colorId, customColor: customColor)
        let pal = (p.shadow, p.mid, p.light)
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            drawHead(pal)
            drawBadge(badge)
            return true
        }
        img.isTemplate = false
        return img
    }

    private static let ink = NSColor(srgbRed: 0.04, green: 0.03, blue: 0.05, alpha: 1)

    /// Echte Bubblehead-Silhouette: runder Kopf links oben, weicher Hals, Körper läuft nach unten rechts aus dem Icon.
    private static func bodyPath() -> NSBezierPath {
        // Prall und aufrecht: voller runder Kopf (oben 1,6 pt Luft), nach unten breiter werdender Körper mit runder Unterkante.
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 8.6, y: 16.4))
        p.curve(to: NSPoint(x: 2.8, y: 10.8), controlPoint1: NSPoint(x: 5.3, y: 16.4), controlPoint2: NSPoint(x: 2.8, y: 14.0))
        p.curve(to: NSPoint(x: 1.9, y: 5.6), controlPoint1: NSPoint(x: 2.8, y: 8.8), controlPoint2: NSPoint(x: 1.9, y: 7.6))
        p.curve(to: NSPoint(x: 9.2, y: 0.8), controlPoint1: NSPoint(x: 1.9, y: 2.6), controlPoint2: NSPoint(x: 5.0, y: 0.8))
        p.curve(to: NSPoint(x: 16.1, y: 5.6), controlPoint1: NSPoint(x: 13.2, y: 0.8), controlPoint2: NSPoint(x: 16.1, y: 2.6))
        p.curve(to: NSPoint(x: 14.6, y: 10.8), controlPoint1: NSPoint(x: 16.1, y: 7.6), controlPoint2: NSPoint(x: 14.6, y: 8.8))
        p.curve(to: NSPoint(x: 8.6, y: 16.4), controlPoint1: NSPoint(x: 14.6, y: 14.0), controlPoint2: NSPoint(x: 12.0, y: 16.4))
        p.close()
        return p
    }

    private static func drawHead(_ pal: (NSColor, NSColor, NSColor)) {
        let body = bodyPath()
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        // Gel-Körper: heller Mittelton oben links, satter zum Körper unten rechts
        NSGradient(colors: [pal.1, pal.0])!.draw(from: NSPoint(x: 5, y: 15), to: NSPoint(x: 15, y: 1), options: [])
        // weiche, helle Rim-Kante ohne dunkle Linie: mehrere breite, schwache Innenstriche
        body.lineJoinStyle = .round
        for i in 0..<14 {
            let f = CGFloat(i) / 13            // 0 = innen, 1 = Kante
            pal.2.withAlphaComponent(0.03 + 0.05 * f * f).setStroke()
            body.lineWidth = 3.0 - 2.6 * f
            body.stroke()
        }
        // weicher Nassglanz oben rechts auf der Wölbung
        NSGradient(colors: [pal.2.withAlphaComponent(0.85), pal.2.withAlphaComponent(0.0)])!
            .draw(fromCenter: NSPoint(x: 11.4, y: 13.4), radius: 0, toCenter: NSPoint(x: 11.4, y: 13.4), radius: 2.6, options: [])
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: 10.9, y: 13.3, width: 1.5, height: 1.2)).fill()
        // kleines Gesicht, eng beieinander, links oben auf der Wölbung
        ink.setFill()
        NSBezierPath(ovalIn: NSRect(x: 5.9, y: 10.9, width: 1.2, height: 1.2)).fill()
        NSBezierPath(ovalIn: NSRect(x: 8.8, y: 10.9, width: 1.2, height: 1.2)).fill()
        let smile = NSBezierPath()
        smile.move(to: NSPoint(x: 6.6, y: 9.5))
        smile.curve(to: NSPoint(x: 8.8, y: 9.5), controlPoint1: NSPoint(x: 7.2, y: 8.5), controlPoint2: NSPoint(x: 8.2, y: 8.5))
        smile.lineWidth = 0.75
        smile.lineCapStyle = .round
        ink.setStroke()
        smile.stroke()
    }

    private static func drawBadge(_ badge: Badge) {
        guard badge != .none else { return }
        let r = NSRect(x: 10.6, y: 0.0, width: 7.4, height: 7.4)
        let dark = NSColor(white: 0.08, alpha: 0.95), light = NSColor(white: 1.0, alpha: 0.95)
        func disc(_ fill: NSColor) {
            dark.setFill(); NSBezierPath(ovalIn: r).fill()                          // dunkler Außenrand
            light.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 0.9, dy: 0.9)).fill() // heller Ring
            fill.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill()
        }
        switch badge {
        case .starting: disc(NSColor(srgbRed: 1.0, green: 0.85, blue: 0.0, alpha: 1))
        case .recording: disc(NSColor(srgbRed: 1.0, green: 0.1, blue: 0.1, alpha: 1))
        case .transcribing: disc(NSColor(srgbRed: 0.35, green: 0.7, blue: 1.0, alpha: 1))
        case .demo:
            disc(NSColor(srgbRed: 0.2, green: 0.8, blue: 0.35, alpha: 1))
            let tri = NSBezierPath()
            tri.move(to: NSPoint(x: r.midX - 0.9, y: r.midY + 1.5))
            tri.line(to: NSPoint(x: r.midX - 0.9, y: r.midY - 1.5))
            tri.line(to: NSPoint(x: r.midX + 1.6, y: r.midY))
            tri.close()
            NSColor.white.setFill(); tri.fill()
        case .error:
            let tri = NSBezierPath()
            tri.move(to: NSPoint(x: r.midX - 0.4, y: r.maxY))
            tri.line(to: NSPoint(x: r.maxX - 0.4, y: r.minY + 0.9))
            tri.line(to: NSPoint(x: r.minX - 0.4, y: r.minY + 0.9))
            tri.close()
            tri.lineJoinStyle = .round
            tri.lineWidth = 1.5
            dark.setStroke(); tri.stroke()
            NSColor(srgbRed: 1.0, green: 0.7, blue: 0.0, alpha: 1).setFill(); tri.fill()
            dark.setFill()
            NSBezierPath(rect: NSRect(x: r.midX - 0.8, y: r.minY + 2.4, width: 0.8, height: 2.4)).fill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - 0.85, y: r.minY + 1.2, width: 0.9, height: 0.9)).fill()
        case .none: break
        }
    }
}
