import Cocoa

// Mikrofon-Warnung: kleines, ruhiges, nicht klickbares Text-Label direkt an der Bubble (zusätzlich zum roten Kreuz auf dem
// Gesicht). Eigenes `OverlayPanel` (nicht aktivierend, nie Key, Klicks gehen durch, alle Spaces, Ebene wie die Figur).
// Kein eigener Timer: Ein-/Ausblenden und Verbergen folgen dem Zeichentakt der Figur (OverlayController), nach der Warnung
// liegt das Panel per `orderOut` beim WindowServer still (Zero-Idle). Gezeichnet wird mit genau einer Funktion
// (`MicrophoneWarningLabel.draw`), live im Panel und offscreen für die Vorschau (`--mikrotest`).

/// Aussehen und Maße des Labels: dunkle Glas-Kapsel mit feinem hellem Rahmen, rotes `mic.slash.fill` links, einzeiliger Text.
/// Bewusst unabhängig vom Erscheinungsbild des Systems: auf hellem und dunklem Schreibtisch gleich klar lesbar.
enum MicrophoneWarningLabel {
    static let pillHeight: CGFloat = 30
    static let paddingX: CGFloat = 12
    static let iconSide: CGFloat = 17
    static let iconGap: CGFloat = 7
    /// Rand um die Kapsel für den weichen Schatten (Panel transparent).
    static let shadowMargin: CGFloat = 8
    static let fontSize: CGFloat = 13
    static let maxTextWidth: CGFloat = 420

    static var font: NSFont { NSFont.systemFont(ofSize: fontSize, weight: .semibold) }
    static let warnRed = NSColor(srgbRed: 1.0, green: 0.37, blue: 0.33, alpha: 1)

    private static func attributed(_ text: String) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1),
            .paragraphStyle: para,
            .kern: 0.1
        ])
    }

    private static func textWidth(_ text: String) -> CGFloat {
        min(maxTextWidth, ceil(attributed(text).size().width))
    }

    /// Gesamtgröße des Panels in Punkten (Kapsel + Schattenrand).
    static func size(for text: String) -> NSSize {
        let pill = NSSize(width: paddingX + iconSide + iconGap + textWidth(text) + paddingX, height: pillHeight)
        return NSSize(width: ceil(pill.width + 2 * shadowMargin), height: ceil(pill.height + 2 * shadowMargin))
    }

    /// Zeichnet das Label in den aktuellen `NSGraphicsContext` (Ursprung unten links, Punkte), Kapsel mittig in `bounds`.
    static func draw(text: String, in bounds: NSRect) {
        guard NSGraphicsContext.current != nil else { return }
        let pill = bounds.insetBy(dx: shadowMargin, dy: shadowMargin)
        let radius = pill.height / 2
        let path = NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius)

        // 1. weicher Schatten + Grundfläche
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.38)
        shadow.shadowBlurRadius = 7
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        NSColor(srgbRed: 0.105, green: 0.105, blue: 0.125, alpha: 0.94).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 2. dezenter Glas-Verlauf (oben etwas heller)
        if let g = NSGradient(colors: [NSColor(white: 1, alpha: 0.09), NSColor(white: 1, alpha: 0.0)]) {
            g.draw(in: path, angle: -90)
        }
        // 3. feiner heller Innenrahmen und dunkle Außenkante (trennt auch auf weißem Grund sauber)
        let inner = NSBezierPath(roundedRect: pill.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        inner.lineWidth = 1
        NSColor(white: 1, alpha: 0.17).setStroke()
        inner.stroke()
        let outer = NSBezierPath(roundedRect: pill.insetBy(dx: -0.5, dy: -0.5), xRadius: radius + 0.5, yRadius: radius + 0.5)
        outer.lineWidth = 1
        NSColor(white: 0, alpha: 0.28).setStroke()
        outer.stroke()

        // 4. rotes Mikrofon-durchgestrichen-Symbol
        let iconRect = NSRect(x: pill.minX + paddingX, y: pill.midY - iconSide / 2, width: iconSide, height: iconSide)
        if let base = NSImage(systemSymbolName: "mic.slash.fill", accessibilityDescription: nil),
           let img = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14.5, weight: .bold)
                                                    .applying(NSImage.SymbolConfiguration(paletteColors: [warnRed]))) {
            let s = img.size
            let k = min(iconRect.width / max(s.width, 1), iconRect.height / max(s.height, 1), 1.25)
            let r = NSRect(x: iconRect.midX - s.width * k / 2, y: iconRect.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
            img.draw(in: r)
        } else {
            // Ersatz ohne SF Symbols: roter Punkt
            warnRed.setFill()
            NSBezierPath(ovalIn: iconRect.insetBy(dx: 3, dy: 3)).fill()
        }

        // 5. Text, einzeilig, optisch mittig
        let str = attributed(text)
        let x = iconRect.maxX + iconGap
        let w = min(maxTextWidth, pill.maxX - paddingX - x)
        let f = font
        let lineH = ceil(f.ascender - f.descender)
        let y = pill.midY - lineH / 2 + 0.5
        str.draw(with: NSRect(x: x, y: y - f.descender, width: w, height: lineH), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// Offscreen-Bild genau dieses Labels (sRGB, transparenter Grund) mit `scale` Pixeln je Punkt (Retina 2).
    static func render(text: String, scale: CGFloat = 2) -> CGImage? {
        let size = size(for: text)
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
                .retagging(with: .sRGB) else { return nil }
        rep.size = size
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.clear(CGRect(x: 0, y: 0, width: w, height: h))
        draw(text: text, in: NSRect(origin: .zero, size: size))
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}

/// Inhalt des Label-Panels: zeichnet nur, nimmt nie Maus oder Fokus an.
final class MicrophoneWarningLabelView: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        bounds.fill()
        MicrophoneWarningLabel.draw(text: text, in: bounds)
    }
}

/// Lage des Labels an der Bubble. Rein rechnerisch (prüfbar ohne Fenster), alle Rechtecke in globalen Bildschirm-Punkten.
enum MicrophoneWarningPlacement {
    enum Side: String { case left, right, above, below }

    /// Luft zwischen Figur und Label bzw. zwischen Label und Rand des sichtbaren Bereichs (Punkte).
    static let gap: CGFloat = 8
    static let screenMargin: CGFloat = 12

    /// Bevorzugte Seiten je Randposition (Klassisch): immer zur freien Bildschirmseite, nie in den Körper hinein.
    static func sides(for position: OverlayPosition) -> [Side] {
        switch position {
        case .untenRechts: return [.left, .above]
        case .untenLinks: return [.right, .above]
        case .untenMitte: return [.above, .left, .right]
        case .obenRechts: return [.left, .below]
        case .obenLinks: return [.right, .below]
        case .obenMitte: return [.below, .left, .right]
        case .linksMitte: return [.right, .below, .above]
        case .rechtsMitte: return [.left, .below, .above]
        }
    }

    /// Freie Stile: knapp unter der Figur, sonst darüber, notfalls seitlich.
    static let freeSides: [Side] = [.below, .above, .right, .left]

    /// Kandidat an einer Seite der Figur (`figure` = Hüllrechteck von Kopf bzw. Figur), Label-Rahmen inkl. Schattenrand.
    static func candidate(_ side: Side, labelSize s: NSSize, figure f: NSRect) -> NSRect {
        let m = MicrophoneWarningLabel.shadowMargin
        let g = max(0, gap - m)   // die Kapsel (nicht der Schattenrand) hält `gap` Abstand
        switch side {
        case .left: return NSRect(x: f.minX - g - s.width, y: f.midY - s.height / 2, width: s.width, height: s.height)
        case .right: return NSRect(x: f.maxX + g, y: f.midY - s.height / 2, width: s.width, height: s.height)
        case .above: return NSRect(x: f.midX - s.width / 2, y: f.maxY + g, width: s.width, height: s.height)
        case .below: return NSRect(x: f.midX - s.width / 2, y: f.minY - g - s.height, width: s.width, height: s.height)
        }
    }

    /// Ganz innerhalb von `visible` (mit Randabstand), je Achse verschoben; ist das Label breiter als der Bereich, mittig.
    static func clamp(_ r: NSRect, into visible: NSRect, margin: CGFloat = screenMargin) -> NSRect {
        let v = visible.insetBy(dx: min(margin, visible.width / 4), dy: min(margin, visible.height / 4))
        func axis(_ lo: CGFloat, _ len: CGFloat, _ vLo: CGFloat, _ vLen: CGFloat) -> CGFloat {
            len >= vLen ? vLo + (vLen - len) / 2 : min(max(lo, vLo), vLo + vLen - len)
        }
        return NSRect(x: axis(r.minX, r.width, v.minX, v.width), y: axis(r.minY, r.height, v.minY, v.height),
                      width: r.width, height: r.height).integral
    }

    /// Erste bevorzugte Seite, an der das Label vollständig im sichtbaren Bereich liegt; sonst die erste Seite, in den
    /// sichtbaren Bereich geschoben. Ergebnis auf ganze Punkte gerundet.
    static func frame(labelSize: NSSize, figure: NSRect, sides: [Side], visible: NSRect) -> (frame: NSRect, side: Side) {
        let inner = visible.insetBy(dx: screenMargin, dy: screenMargin)
        for side in sides {
            let c = candidate(side, labelSize: labelSize, figure: figure)
            if inner.contains(c) { return (c.integral, side) }
        }
        let first = sides.first ?? .below
        return (clamp(candidate(first, labelSize: labelSize, figure: figure), into: visible), first)
    }
}

/// Besitzt das Label-Panel. Nur Hauptthread. Kein Timer: Sichtbarkeit und Deckkraft setzt der Zeichentakt der Figur.
final class MicrophoneWarningOverlay {
    private(set) var panel: OverlayPanel?
    private let view = MicrophoneWarningLabelView(frame: .zero)
    private(set) var text = ""
    /// Fensternummer für den Aufnahme-Ausschluss (Lichtbrechung darf das Label nie in sich selbst brechen).
    var windowNumber: Int? { panel.map { $0.windowNumber > 0 ? $0.windowNumber : nil } ?? nil }
    var isVisible: Bool { panel?.isVisible == true }
    private(set) var placedSide: MicrophoneWarningPlacement.Side?
    private(set) var shows = 0

    /// Legt das Panel an (bzw. ersetzt eines, dem der WindowServer Spaces entzogen hat). true = neue Fensternummer.
    @discardableResult
    func prepare() -> Bool {
        if let p = panel, p.isOnActiveSpace || p.isVisible { return false }
        if let old = panel {
            old.orderOut(nil)
            old.contentView = NSView(frame: .zero)
            old.close()
        }
        let p = OverlayPanel.make(size: NSSize(width: 10, height: 10))
        p.ignoresMouseEvents = true
        p.contentView = view
        p.alphaValue = 0
        panel = p
        return true
    }

    func setText(_ t: String) {
        text = t
        view.text = t
    }

    var labelSize: NSSize { MicrophoneWarningLabel.size(for: text) }

    /// Setzt das Label an die Figur (`figure` = Hüllrechteck in Bildschirm-Punkten) innerhalb `visible` und zeigt es mit `alpha`.
    func place(figure: NSRect, sides: [MicrophoneWarningPlacement.Side], visible: NSRect, alpha: CGFloat) {
        guard let p = panel else { return }
        let r = MicrophoneWarningPlacement.frame(labelSize: labelSize, figure: figure, sides: sides, visible: visible)
        placedSide = r.side
        p.setFrame(r.frame, display: true)
        view.frame = NSRect(origin: .zero, size: r.frame.size)
        view.needsDisplay = true
        p.alphaValue = max(0, min(1, alpha))
        p.applySpaceConfiguration()
        p.orderFrontRegardless()
        shows += 1
    }

    func setAlpha(_ a: CGFloat) {
        guard let p = panel, p.isVisible else { return }
        let v = max(0, min(1, a))
        if abs(p.alphaValue - v) > 0.004 { p.alphaValue = v }
    }

    /// Ausblenden (orderOut): danach hält das Label nichts mehr am Laufen.
    func hide() {
        guard let p = panel else { return }
        placedSide = nil
        if p.isVisible || p.alphaValue > 0 {
            p.alphaValue = 0
            p.orderOut(nil)
        }
    }
}
