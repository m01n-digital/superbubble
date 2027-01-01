import Cocoa

// Bausteine des Einstellungsfensters im Stil der macOS-Systemeinstellungen.
// Alles wird in draw(_:) mit dynamischen Systemfarben gezeichnet (keine festen CGColor-Layerfarben): so stimmen Hell- und
// Dunkelmodus automatisch, und `cacheDisplay` (Fenstertest) zeigt exakt dasselbe wie der Bildschirm.

enum SettingsStyle {
    static let cardRadius: CGFloat = 10
    static let rowInsetX: CGFloat = 14
    static let rowInsetY: CGFloat = 10
    static let pageInsetX: CGFloat = 26
    static let sidebarWidth: CGFloat = 196

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// Kartenfläche: hell = controlBackgroundColor (weiß auf hellgrauem Fenster), dunkel = leicht aufgehellt über dem Fenster.
    static let cardFill = NSColor(name: "superbubbleCardFill") { ap in
        isDark(ap) ? NSColor.labelColor.withAlphaComponent(0.055) : NSColor.controlBackgroundColor
    }
    /// Seitenleisten-Ersatzfläche (nur für Fenster-PNGs, siehe `SettingsWindowController.snapshotMode`).
    static let sidebarSnapshotFill = NSColor(name: "superbubbleSidebarSnapshot") { ap in
        isDark(ap) ? NSColor.labelColor.withAlphaComponent(0.035) : NSColor.labelColor.withAlphaComponent(0.045)
    }

    static func symbol(_ name: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }
}

/// Mehrzeiliges Label, das seine Umbruchbreite selbst aus der Layoutbreite nimmt (Auto Layout auf macOS braucht das).
final class WrappingLabel: NSTextField {
    // An der Umbruchgrenze meldet AppKit bisweilen eine Zeile, obwohl die Textzelle zwei zeichnet.
    // Nur für Labels aktivieren, die ihre volle Höhe auch bei nachträglichem Einblenden brauchen.
    var measureCellHeight = false

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if measureCellHeight, preferredMaxLayoutWidth > 0, let cell {
            let space = NSRect(x: 0, y: 0, width: preferredMaxLayoutWidth, height: .greatestFiniteMagnitude)
            size.height = max(size.height, cell.cellSize(forBounds: space).height)
        }
        return size
    }

    convenience init(_ text: String, size: CGFloat = 11.5, color: NSColor = .secondaryLabelColor, weight: NSFont.Weight = .regular) {
        self.init(wrappingLabelWithString: text)
        font = .systemFont(ofSize: size, weight: weight)
        textColor = color
        isSelectable = false
        preferredMaxLayoutWidth = 220   // Startwert; layout() übernimmt danach die echte Breite (verhindert Überbreite)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    override func layout() {
        super.layout()
        if abs(preferredMaxLayoutWidth - bounds.width) > 0.5 {
            preferredMaxLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }
}

final class FlippedStackContainer: NSView {
    override var isFlipped: Bool { true }
}

/// Abgesetzte Karte mit gruppierten Zeilen, dazwischen Haarlinien (wie in den Systemeinstellungen).
final class SettingsCard: NSView {
    private let stack = NSStackView()
    var tint: NSColor?   // optionale Hinweis-Tönung (z. B. Einrichtungs-Banner)

    init(rows: [NSView] = [], tint: NSColor? = nil) {
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        setRows(rows)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRows(_ rows: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, row) in rows.enumerated() {
            if i > 0 {
                let line = Hairline()
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: SettingsStyle.cardRadius, yRadius: SettingsStyle.cardRadius)
        SettingsStyle.cardFill.setFill()
        path.fill()
        if let t = tint {
            t.withAlphaComponent(0.10).setFill()
            path.fill()
            t.withAlphaComponent(0.45).setStroke()
        } else {
            NSColor.separatorColor.setStroke()
        }
        path.lineWidth = 1
        path.stroke()
    }
}

/// 1-px-Trennlinie innerhalb einer Karte (links eingerückt).
final class Hairline: NSView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: SettingsStyle.rowInsetX, y: 0, width: bounds.width - SettingsStyle.rowInsetX, height: 1).fill()
    }
}

/// Farbiger Statuspunkt (Erteilt / Erforderlich / Aus).
final class StatusDot: NSView {
    var color: NSColor = .systemGreen { didSet { needsDisplay = true } }
    init(_ color: NSColor = .systemGreen) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 8, height: 8))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 8).isActive = true
        heightAnchor.constraint(equalToConstant: 8).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
    }
}

/// Farbiges Abzeichen (z. B. „Empfohlen für diesen Mac“). Hell: zarte Akzentfläche mit Akzentschrift. Dunkel: volle
/// Akzentfläche mit weißer Schrift (auf dunklem Grund sonst zu schwach). Beides dynamisch, auch im Fenstertest.
final class BadgeView: NSView {
    private let label: NSTextField
    var color: NSColor { didSet { applyColors(); needsDisplay = true } }
    init(_ text: String, color: NSColor = .controlAccentColor) {
        self.color = color
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func applyColors() {
        let base = color
        label.textColor = NSColor(name: nil) { ap in SettingsStyle.isDark(ap) ? .white : base }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        (SettingsStyle.isDark(effectiveAppearance) ? color : color.withAlphaComponent(0.15)).setFill()
        p.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        label.needsDisplay = true
    }
}

/// Zeile einer Karte: links Symbol (optional), Titel und Erklärung; rechts ein Bedienelement.
final class SettingsRow: NSView {
    let titleLabel: NSTextField
    let detailLabel: WrappingLabel?
    private(set) var accessory: NSView?
    private var accessoryConstraints: [NSLayoutConstraint] = []
    private let textStack: NSStackView

    init(title: String, detail: String? = nil, symbol: String? = nil, symbolColor: NSColor = .secondaryLabelColor,
         accessory: NSView? = nil, titleWeight: NSFont.Weight = .regular, leadingView: NSView? = nil, extra: NSView? = nil) {
        titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: titleWeight)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel = detail.map { WrappingLabel($0) }
        textStack = NSStackView(views: [titleLabel] + (detailLabel.map { [$0] } ?? []) + (extra.map { [$0] } ?? []))
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        var lead = leadingAnchor
        var leadConst = SettingsStyle.rowInsetX
        let left: NSView? = leadingView ?? symbol.flatMap { name -> NSView? in
            guard let img = SettingsStyle.symbol(name, size: 14, weight: .medium) else { return nil }
            let iv = NSImageView(image: img)
            iv.contentTintColor = symbolColor
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.widthAnchor.constraint(equalToConstant: 22).isActive = true
            return iv
        }
        addSubview(textStack)
        if let l = left {
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsStyle.rowInsetX),
                l.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor)
            ])
            lead = l.trailingAnchor
            leadConst = 8
        }
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: lead, constant: leadConst),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: SettingsStyle.rowInsetY),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -SettingsStyle.rowInsetY),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
        if let d = detailLabel { d.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true }
        if let e = extra { textStack.setCustomSpacing(6, after: detailLabel ?? titleLabel); e.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true }
        setAccessory(accessory)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setAccessory(_ view: NSView?) {
        NSLayoutConstraint.deactivate(accessoryConstraints)
        accessoryConstraints = []
        accessory?.removeFromSuperview()
        accessory = view
        if let a = view {
            a.translatesAutoresizingMaskIntoConstraints = false
            a.setContentHuggingPriority(.required, for: .horizontal)
            a.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(a)
            accessoryConstraints = [
                a.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsStyle.rowInsetX),
                a.centerYAnchor.constraint(equalTo: centerYAnchor),
                a.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
                a.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: a.leadingAnchor, constant: -14)
            ]
        } else {
            accessoryConstraints = [textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -SettingsStyle.rowInsetX)]
        }
        // Text nimmt den freien Platz (Umbruch), Bedienelement bleibt kompakt.
        let fill = textStack.trailingAnchor.constraint(equalTo: (view?.leadingAnchor ?? trailingAnchor), constant: view == nil ? -SettingsStyle.rowInsetX : -14)
        fill.priority = NSLayoutConstraint.Priority(740)   // stärker als das Kuscheln der Labels: Text nutzt die freie Breite
        accessoryConstraints.append(fill)
        NSLayoutConstraint.activate(accessoryConstraints)
    }
}

/// Freie Karteninhalte (z. B. Farbfelder, Display-Vorschau) mit Standard-Innenabstand.
final class PaddedView: NSView {
    init(_ content: NSView, insetX: CGFloat = SettingsStyle.rowInsetX, insetY: CGFloat = 12) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insetX),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insetX),
            content.topAnchor.constraint(equalTo: topAnchor, constant: insetY),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insetY)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: Gel-Farbfelder

/// Farbfeld mit echtem, von Metal gerendertem Superbubble-Porträt (siehe `FigurePreviewEngine.portrait`), Auswahlring und
/// lokalisiertem Farbnamen darunter. Ohne Metal (Headless-Prüfung): plastische Gel-Kugel als Ersatz.
final class ColorSwatchView: NSView {
    let colorId: Int
    /// Farb-ID 6: Wunschfarbe (Ersatz-Kugel ohne Metal) und Farbrad-Abzeichen „frei wählbar“.
    var customColor = CustomBubbleColor.standard { didSet { if customColor != oldValue { needsDisplay = true } } }
    var isCustom: Bool { colorId == CustomBubbleColor.colorId }
    var isSelected = false { didSet { needsDisplay = true; setAccessibilityValue(isSelected) } }
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            alphaValue = isEnabled ? 1 : 0.38
            setAccessibilityEnabled(isEnabled)
            if isCustom {
                toolTip = isEnabled ? L10n.t("Eigene Farbe frei wählen (öffnet den Farbwähler)") : nil
                setAccessibilityHelp(toolTip)
            }
        }
    }
    var onClick: ((Int) -> Void)?
    var name: String { didSet { setAccessibilityLabel(name); needsDisplay = true } }
    /// Metal-Porträt (2x, transparenter Grund) oder nil.
    var portrait: CGImage? { didSet { needsDisplay = true } }
    static let diameter: CGFloat = 54
    /// 7 Felder (6 feste Farben + eigene Farbe) passen so in DE und EN in eine Reihe der Karte.
    static let size = NSSize(width: 66, height: 88)

    init(colorId: Int, name: String, portrait: CGImage? = nil) {
        self.colorId = colorId
        self.name = name
        self.portrait = portrait
        super.init(frame: NSRect(origin: .zero, size: ColorSwatchView.size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: ColorSwatchView.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: ColorSwatchView.size.height).isActive = true
        setAccessibilityRole(.radioButton)
        setAccessibilityElement(true)
        setAccessibilityEnabled(true)
        focusRingType = .exterior
        setAccessibilityLabel(name)
        if isCustom {
            toolTip = L10n.t("Eigene Farbe frei wählen (öffnet den Farbwähler)")
            setAccessibilityHelp(toolTip)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if isEnabled { onClick?(colorId) } }

    override var acceptsFirstResponder: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && super.canBecomeKeyView }
    override func becomeFirstResponder() -> Bool { acceptsFirstResponder && super.becomeFirstResponder() }

    // Der Auswahlkreis markiert die gespeicherte Farbe. Der Tastaturfokus umfasst auch den Namen.
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 1, dy: 1) }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 9, yRadius: 9).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard acceptsFirstResponder else { return }
        if event.charactersIgnoringModifiers == " " { onClick?(colorId) }
        else { super.keyDown(with: event) }
    }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let onClick else { return false }
        onClick(colorId)
        return true
    }

    var circleRect: NSRect {
        let d = ColorSwatchView.diameter
        return NSRect(x: (bounds.width - d) / 2, y: 7, width: d, height: d)
    }

    override func draw(_ dirtyRect: NSRect) {
        let circle = circleRect
        // zarte Bühne hinter dem Kopf, damit helle und dunkle Gel-Farben gleich gut stehen
        let plate = NSBezierPath(ovalIn: circle)
        (SettingsStyle.isDark(effectiveAppearance) ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.04)).setFill()
        plate.fill()
        if isSelected {
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -4, dy: -4))
            ring.lineWidth = 2.5
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        } else {
            NSColor.separatorColor.setStroke()
            plate.lineWidth = 0.75
            plate.stroke()
        }
        if let img = portrait {
            // rund zugeschnitten wie ein Avatar: Kopf mit Gesicht, der Hals endet am Kreisrand
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5)).addClip()
            NSGraphicsContext.current?.cgContext.interpolationQuality = .high
            NSImage(cgImage: img, size: circle.size).draw(in: circle, from: .zero, operation: .sourceOver,
                                                         fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            drawFallbackSphere(in: circle.insetBy(dx: 8, dy: 8))
        }
        if isCustom { drawPickerBadge() }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: isSelected ? NSColor.labelColor : NSColor.secondaryLabelColor
        ]
        let s = NSAttributedString(string: name, attributes: attrs)
        let sz = s.size()
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: circle.maxY + 8))
    }

    /// Beschriftung 11 pt; ein langer Name („Eigene Farbe“, „Slime Green“) wird so weit verkleinert (höchstens bis 9 pt), dass er
    /// auch halbfett ins Feld passt und nie in das Nachbarfeld reicht.
    var labelFont: NSFont {
        let weight: NSFont.Weight = isSelected ? .semibold : .regular
        let full = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).size().width
        let size = full <= bounds.width - 2 ? 11 : max(9, (11 * (bounds.width - 2) / full * 10).rounded(.down) / 10)
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    /// Farbrad unten rechts am Kreis (ohne den 1,5-pt-Hof).
    var pickerBadgeRect: NSRect {
        let d: CGFloat = 19, circle = circleRect
        return NSRect(x: circle.maxX - d + 3, y: circle.maxY - d + 3, width: d, height: d)
    }
    /// Gezeichneter Bereich von Auswahlring (inkl. halber Strichstärke) und Farbrad-Abzeichen (inkl. Hof): liegt immer im Feld.
    var decorationBounds: NSRect {
        let ring = circleRect.insetBy(dx: -4 - 1.25, dy: -4 - 1.25)
        return isCustom ? ring.union(pickerBadgeRect.insetBy(dx: -1.5, dy: -1.5)) : ring
    }

    /// Farbrad unten rechts am Kreis: zeigt, dass sich diese Farbe frei einstellen lässt (Klick öffnet den Farbwähler).
    private func drawPickerBadge() {
        let r = pickerBadgeRect
        let center = NSPoint(x: r.midX, y: r.midY)
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: -1.5, dy: -1.5)).fill()
        let wheel = r.insetBy(dx: 1, dy: 1), steps = 24
        for k in 0..<steps {
            let a0 = CGFloat(k) / CGFloat(steps) * 360, a1 = CGFloat(k + 1) / CGFloat(steps) * 360 + 0.6
            let wedge = NSBezierPath()
            wedge.move(to: center)
            wedge.appendArc(withCenter: center, radius: wheel.width / 2, startAngle: -a0 - 90, endAngle: -a1 - 90, clockwise: true)
            wedge.close()
            NSColor(hue: CGFloat(k) / CGFloat(steps), saturation: 0.85, brightness: 1, alpha: 1).setFill()
            wedge.fill()
        }
        // Mitte: aktuelle Wunschfarbe als kleiner Punkt.
        let p = customColor.iconPalette.mid
        let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 3.6, y: center.y - 3.6, width: 7.2, height: 7.2))
        NSColor(srgbRed: p.0, green: p.1, blue: p.2, alpha: 1).setFill()
        dot.fill()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        dot.lineWidth = 1.2
        dot.stroke()
        NSColor.separatorColor.setStroke()
        let rim = NSBezierPath(ovalIn: wheel)
        rim.lineWidth = 0.75
        rim.stroke()
    }

    /// Ersatz ohne Metal: plastisch-glänzende Gel-Kugel.
    private func drawFallbackSphere(in circle: NSRect) {
        let pal = StatusIcon.palette(colorId: colorId, customColor: customColor)
        let d = circle.width
        let body = NSBezierPath(ovalIn: circle)
        NSGradient(colors: [pal.light, pal.mid, pal.shadow], atLocations: [0, 0.45, 1], colorSpace: .sRGB)?
            .draw(in: body, relativeCenterPosition: NSPoint(x: -0.35, y: 0.4))
        let gloss = NSRect(x: circle.minX + d * 0.2, y: circle.minY + d * 0.12, width: d * 0.42, height: d * 0.26)
        NSGradient(starting: NSColor.white.withAlphaComponent(0.85), ending: NSColor.white.withAlphaComponent(0.0))?
            .draw(in: NSBezierPath(ovalIn: gloss), angle: -90)
    }
}

/// Reihe der Farbfelder: eine Zeile, solange alle Felder mit Mindestabstand passen (Standardbreite 760 pt), sonst gleichmäßig
/// auf zwei Zeilen (4 + 3) im selben Spaltenraster. Keine Eigenbreite: die Karte bestimmt die Breite, nie umgekehrt (bei der
/// Mindestbreite 700 pt wird so nichts abgeschnitten).
final class SwatchGridView: NSView {
    let swatches: [ColorSwatchView]
    static let minGap: CGFloat = 2, rowGap: CGFloat = 6
    private(set) var rows = 1

    init(_ swatches: [ColorSwatchView]) {
        self.swatches = swatches
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for sw in swatches {
            sw.translatesAutoresizingMaskIntoConstraints = true   // Lage per Rahmen; Breite/Höhe bleiben die festen Werte
            addSubview(sw)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Spalten je Zeile für eine Breite (1 Zeile, wenn alles passt; sonst ausgeglichen, z. B. 4 + 3).
    static func columns(count: Int, width: CGFloat) -> Int {
        let w = ColorSwatchView.size.width
        let fit = max(1, Int((width + minGap) / (w + minGap)))
        if fit >= count { return count }
        let rows = Int(ceil(Double(count) / Double(fit)))
        return Int(ceil(Double(count) / Double(rows)))
    }

    override var intrinsicContentSize: NSSize {
        let h = ColorSwatchView.size.height
        return NSSize(width: NSView.noIntrinsicMetric, height: CGFloat(rows) * h + CGFloat(rows - 1) * SwatchGridView.rowGap)
    }

    override func layout() {
        super.layout()
        guard !swatches.isEmpty, bounds.width > 0 else { return }
        let size = ColorSwatchView.size
        let cols = SwatchGridView.columns(count: swatches.count, width: bounds.width)
        let newRows = Int(ceil(Double(swatches.count) / Double(cols)))
        // Spaltenraster über die ganze Breite (wie gleichmäßige Abstände), letzte kürzere Zeile mittig im Raster.
        let pitch = cols > 1 ? (bounds.width - size.width) / CGFloat(cols - 1) : 0
        for (i, sw) in swatches.enumerated() {
            let r = i / cols, c = i % cols
            let inRow = min(cols, swatches.count - r * cols)
            let x = cols > 1 ? CGFloat(c) * pitch + CGFloat(cols - inRow) * pitch / 2 : (bounds.width - size.width) / 2
            sw.frame = NSRect(x: x.rounded(), y: CGFloat(r) * (size.height + SwatchGridView.rowGap), width: size.width, height: size.height)
        }
        if newRows != rows {
            rows = newRows
            invalidateIntrinsicContentSize()
        }
    }
}

// MARK: Stil-Kacheln (Etappe 2)

/// Kachel eines Darstellungsstils: echte Metal-Miniatur (oder ruhiger Platzhalter, solange sie entsteht), Name und Lage.
/// Aktiv: Akzentrahmen und leicht getönte Fläche im Apple-Stil (hell und dunkel lesbar).
final class StyleTileView: NSView {
    let style: FigureStyle
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true; setAccessibilityValue(isSelected) } } }
    var isEnabled = true
    var onClick: ((FigureStyle) -> Void)?
    var thumbnail: CGImage? { didSet { needsDisplay = true } }
    /// Platzhalter-Farbe (Gel-Farbe), solange die Miniatur noch nicht gerendert ist.
    var placeholderColor: NSColor = .systemOrange { didSet { if thumbnail == nil { needsDisplay = true } } }
    static let height: CGFloat = 112
    static let thumbSide: CGFloat = 60

    init(style: FigureStyle) {
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: 140, height: StyleTileView.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        relabel()
    }
    required init?(coder: NSCoder) { fatalError() }

    func relabel() {
        setAccessibilityLabel(style.label + ", " + style.placementLabel)
        toolTip = style.label + " · " + style.placementLabel
        needsDisplay = true
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if isEnabled { onClick?(style) } }
    override func accessibilityPerformPress() -> Bool { if isEnabled { onClick?(style) }; return true }

    var thumbRect: NSRect {
        let d = StyleTileView.thumbSide
        return NSRect(x: (bounds.width - d) / 2, y: 9, width: d, height: d)
    }

    var placementText: String { style == .classic ? L10n.t("Am Rand") : style.placementLabel }

    /// Die Schrift um höchstens 2 pt verkleinern.
    func fittingFont(_ text: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let avail = max(10, bounds.width - 6)
        let w = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).size().width
        guard w > avail else { return NSFont.systemFont(ofSize: size, weight: weight) }
        return NSFont.systemFont(ofSize: max(size - 2, (size * avail / w * 10).rounded(.down) / 10), weight: weight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = SettingsStyle.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(dark ? 0.22 : 0.12).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
            path.stroke()
        } else {
            (dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.03)).setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 0.75
            path.stroke()
        }
        let t = thumbRect
        // dezente runde Bühne hinter der Figur (helle und dunkle Farben stehen gleich gut)
        (dark ? NSColor.black.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.06)).setFill()
        NSBezierPath(ovalIn: t.insetBy(dx: 1, dy: 1)).fill()
        if let img = thumbnail {
            NSGraphicsContext.current?.cgContext.interpolationQuality = .high
            NSImage(cgImage: img, size: t.size).draw(in: t, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            let c = placeholderColor
            NSGradient(colors: [c.blended(withFraction: 0.45, of: .white) ?? c, c, c.blended(withFraction: 0.35, of: .black) ?? c],
                       atLocations: [0, 0.5, 1], colorSpace: .sRGB)?
                .draw(in: NSBezierPath(ovalIn: t.insetBy(dx: 14, dy: 14)), relativeCenterPosition: NSPoint(x: -0.3, y: 0.35))
        }
        let titleFont = fittingFont(style.label, size: 12, weight: isSelected ? .semibold : .medium)
        let title = NSAttributedString(string: style.label, attributes: [.font: titleFont, .foregroundColor: NSColor.labelColor])
        let ts = title.size()
        title.draw(at: NSPoint(x: (bounds.width - ts.width) / 2, y: t.maxY + 8))
        let subFont = fittingFont(placementText, size: 10.5, weight: .regular)
        let sub = NSAttributedString(string: placementText, attributes: [.font: subFont, .foregroundColor: NSColor.secondaryLabelColor])
        let ss = sub.size()
        sub.draw(at: NSPoint(x: (bounds.width - ss.width) / 2, y: t.maxY + 8 + ts.height + 1))
    }
}

/// 4 × 2 Stil-Kacheln über die volle Kartenbreite (gleich breite Spalten, keine Eigenbreite: passt bei 700 pt in DE und EN).
final class StyleGridView: NSView {
    let tiles: [StyleTileView]
    static let columns = 4, gap: CGFloat = 6

    init(_ tiles: [StyleTileView]) {
        self.tiles = tiles
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for t in tiles { t.translatesAutoresizingMaskIntoConstraints = true; addSubview(t) }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    var rows: Int { Int(ceil(Double(tiles.count) / Double(StyleGridView.columns))) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: CGFloat(rows) * StyleTileView.height + CGFloat(rows - 1) * StyleGridView.gap)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let cols = StyleGridView.columns, g = StyleGridView.gap
        let w = ((bounds.width - CGFloat(cols - 1) * g) / CGFloat(cols)).rounded(.down)
        for (i, t) in tiles.enumerated() {
            let r = i / cols, c = i % cols
            t.frame = NSRect(x: CGFloat(c) * (w + g), y: CGFloat(r) * (StyleTileView.height + g), width: w, height: StyleTileView.height)
        }
    }
}

// MARK: Seitenleiste

/// Eintrag der Seitenleiste: farbige Symbolkachel + Titel, Auswahl als Akzentfläche.
final class SidebarItemView: NSView {
    let index: Int
    var isSelected = false { didSet { updateColors(); needsDisplay = true } }
    var onClick: ((Int) -> Void)?
    private let tile: SymbolTile
    private let label: NSTextField

    init(index: Int, title: String, symbol: String, tileColor: NSColor) {
        self.index = index
        tile = SymbolTile(symbol: symbol, color: tileColor)
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tile); addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?(index) }

    private func updateColors() {
        label.textColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
        label.font = .systemFont(ofSize: 13, weight: isSelected ? .medium : .regular)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

/// Weißes SF-Symbol auf farbiger, abgerundeter Kachel (20 × 20 pt).
final class SymbolTile: NSView {
    private let color: NSColor
    private let image: NSImage?
    init(symbol: String, color: NSColor, size: CGFloat = 20) {
        self.color = color
        image = SettingsStyle.symbol(symbol, size: size * 0.55, weight: .semibold)
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds, xRadius: bounds.width * 0.26, yRadius: bounds.width * 0.26)
        NSGradient(starting: color.blended(withFraction: 0.18, of: .white) ?? color, ending: color)?.draw(in: p, angle: -90)
        guard let img = image else { return }
        let tinted = NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r)
            NSColor.white.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let sz = img.size
        tinted.draw(in: NSRect(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2, width: sz.width, height: sz.height))
    }
}

// MARK: Eigene Farbe <-> NSColor (Farbwähler)

extension CustomBubbleColor {
    /// Beliebige Farbe aus dem Farbwähler (P3, Grau, Katalog …) in sRGB; Werte außerhalb des sRGB-Raums werden geklemmt.
    init?(color: NSColor) {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}
