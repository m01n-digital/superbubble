import Foundation
import CoreGraphics

// Freie 3D-Stile (Etappe 1): Datenmodell, Persistenz und Farb-Harmonien.
// `.classic` ist der bisherige Rand-Stil (Standard, unverändert). Die 5 freien Stile schweben frei auf dem Bildschirm und werden
// vom Free-Style-Pfad des Renderers (FreeBubbleRenderer.swift, Shader-Block SUPERBUBBLE_FREE_PASS) gezeichnet.
// Vorbilder (nur gelesen): WebGL2-Prototyp 1 (Neon-Gel, Lichtbrechung) und Prototyp 2 (Samt-Stern, Beeren-Cluster, Samt-Blume).

/// Darstellungsstil der Figur.
enum FigureStyle: String, CaseIterable {
    case classic = "klassisch"
    case neonGel = "neon-gel"
    case refraction = "lichtbrechung"
    case velvetStar = "samt-stern"
    case berryCluster = "beeren-cluster"
    case velvetFlower = "samt-blume"
    case afterglow = "nachlicht"
    case echo = "nachhall"

    static let standard: FigureStyle = .classic
    /// Die 5 frei schwebenden 3D-Stile (Reihenfolge = Shader-Varianten 0...4).
    static let sculptedStyles: [FigureStyle] = [.neonGel, .refraction, .velvetStar, .berryCluster, .velvetFlower]
    /// Die beiden frei schwebenden 2D-Stile (Block SUPERBUBBLE_FLAT_PASS).
    static let flatStyles: [FigureStyle] = [.afterglow, .echo]
    /// Alle frei schwebenden Stile.
    static let freeStyles: [FigureStyle] = sculptedStyles + flatStyles

    var isFreeFloating: Bool { self != .classic }
    /// Flaches Lichtbild statt Metaball-Figur (`FlatMotif`, ein Pass, kein Bloom).
    var isFlat: Bool { FigureStyle.flatStyles.contains(self) }
    /// Feste, eigene Farben: die Farbwahl der App gilt hier nicht.
    var hasOwnColors: Bool { isFlat }
    /// Braucht echte Hintergrund-Pixel (BackdropCapture) für die Lichtbrechung.
    var usesBackdropCapture: Bool { self == .refraction }
    var supportsBellyTray: Bool { self == .classic }
    var supportsBezelShadow: Bool { self == .classic }
    var hasFace: Bool { self == .classic || self == .velvetFlower }

    /// Variante im Shader `free_scene_fs` (0 Neon-Gel, 1 Lichtbrechung, 2 Samt-Stern, 3 Beeren-Cluster, 4 Samt-Blume);
    /// 6 und 8 für die flachen Stile (eigene Fragmentfunktionen `flat_…_fs`); `.classic` = -1 (läuft nie über den Free-Style-Pfad).
    var shaderVariantIndex: Int32 {
        switch self {
        case .classic: return -1
        case .neonGel: return 0
        case .refraction: return 1
        case .velvetStar: return 2
        case .berryCluster: return 3
        case .velvetFlower: return 4
        case .afterglow: return 6
        case .echo: return 8   // Fester Index für die Initialisierung der Simulation.
        }
    }

    /// Anzeigenamen (die Lokalisierung über Localizable.strings folgt in Etappe 2).
    var names: (de: String, en: String) {
        switch self {
        case .classic: return ("Klassisch", "Classic")
        case .neonGel: return ("Neon-Gel", "Neon Gel")
        case .refraction: return ("Lichtbrechung", "Refraction")
        case .velvetStar: return ("Samt-Stern", "Velvet Star")
        case .berryCluster: return ("Beeren-Cluster", "Berry Cluster")
        case .velvetFlower: return ("Samt-Blume", "Velvet Flower")
        case .afterglow: return ("Nachlicht", "Afterglow")
        case .echo: return ("Nachhall", "Echo")
        }
    }

    static func parse(_ raw: String?) -> FigureStyle? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        return FigureStyle(rawValue: raw.replacingOccurrences(of: "_", with: "-"))
    }
}

/// Gemerkter Stil (Defaults-Domain der App; Testläufe übergeben `MemoryDefaults`). Unbekannt/ungültig -> `.classic`.
struct FigureStyleSetting {
    static let key = "figureStyle"
    let defaults: UserDefaults
    let restricted: Bool

    var stored: FigureStyle {
        guard !restricted, let raw = defaults.object(forKey: Self.key) as? String else { return .standard }
        return FigureStyle.parse(raw) ?? .standard
    }
    /// false = nicht gespeichert (gesperrte Instanz).
    @discardableResult func set(_ style: FigureStyle) -> Bool {
        guard !restricted else { return false }
        defaults.set(style.rawValue, forKey: Self.key)
        return true
    }
}

/// Position einer frei schwebenden Figur: Mittelpunkt normiert auf [0, 1] im `visibleFrame` (x nach rechts, y nach OBEN wie
/// AppKit-Bildschirmkoordinaten). Werte sind immer endlich und geklemmt.
struct FreePosition: Equatable {
    /// Rechts unten mit Luft zu Rand und Dock.
    static let standard = FreePosition(x: 0.84, y: 0.22)

    let x: CGFloat, y: CGFloat

    init(x: CGFloat, y: CGFloat) {
        func clean(_ v: CGFloat, _ fallback: CGFloat) -> CGFloat { v.isFinite ? min(1, max(0, v)) : fallback }
        self.x = clean(x, 0.84)
        self.y = clean(y, 0.22)
    }

    /// Panel-Mittelpunkt im Bildschirm. `panelSize` hält das ganze Panel im `visibleFrame` (kleiner Bildschirm: Mitte).
    func center(in visible: CGRect, panelSize: CGSize = .zero) -> CGPoint {
        func axis(_ lo: CGFloat, _ len: CGFloat, _ half: CGFloat, _ t: CGFloat) -> CGFloat {
            let a = lo + half, b = lo + len - half
            return a <= b ? a + (b - a) * t : lo + len / 2
        }
        return CGPoint(x: axis(visible.minX, visible.width, panelSize.width / 2, x),
                       y: axis(visible.minY, visible.height, panelSize.height / 2, y))
    }

    /// Umkehrung von `center(in:panelSize:)` (z. B. nach dem Ziehen). Nicht endliche Eingaben -> Standard.
    static func from(center: CGPoint, in visible: CGRect, panelSize: CGSize = .zero) -> FreePosition {
        func axis(_ c: CGFloat, _ lo: CGFloat, _ len: CGFloat, _ half: CGFloat, _ fallback: CGFloat) -> CGFloat {
            let span = len - 2 * half
            guard c.isFinite, span > 0.5 else { return fallback }
            return (c - lo - half) / span
        }
        return FreePosition(x: axis(center.x, visible.minX, visible.width, panelSize.width / 2, standard.x),
                            y: axis(center.y, visible.minY, visible.height, panelSize.height / 2, standard.y))
    }
}

/// Gemerkte freie Position. Gespeichert als zwei Double-Werte; fehlend, nicht endlich oder kaputt -> Standard.
struct FreePositionSetting {
    static let keyX = "freePositionX"
    static let keyY = "freePositionY"
    let defaults: UserDefaults
    let restricted: Bool

    var stored: FreePosition {
        guard !restricted,
              let x = (defaults.object(forKey: Self.keyX) as? NSNumber)?.doubleValue,
              let y = (defaults.object(forKey: Self.keyY) as? NSNumber)?.doubleValue,
              x.isFinite, y.isFinite else { return .standard }
        return FreePosition(x: CGFloat(x), y: CGFloat(y))
    }
    @discardableResult func set(_ p: FreePosition) -> Bool {
        guard !restricted else { return false }
        defaults.set(Double(p.x), forKey: Self.keyX)
        defaults.set(Double(p.y), forKey: Self.keyY)
        return true
    }
    @discardableResult func reset() -> Bool {
        guard !restricted else { return false }
        defaults.removeObject(forKey: Self.keyX)
        defaults.removeObject(forKey: Self.keyY)
        return true
    }
}

// MARK: - Farb-Harmonien

/// 5 Farb-Slots je freiem Stil aus Superbubbles Farbwahl (6 feste Farben + freie Wunschfarbe).
///
/// Jeder Stil hat eine Vorlage aus seinem Prototyp (5 Farben + Bezugsfarbe). Die Vorlage wird in OKLCh relativ zur Bezugsfarbe
/// beschrieben (Helligkeits-Versatz, Buntheits-Faktor, Farbton-Versatz) und auf die gewählte Grundfarbe übertragen; danach
/// wird jede Farbe in den sRGB-Farbraum zurückgeholt (Buntheit sinkt, Farbton und Helligkeit bleiben). Ist die Grundfarbe die
/// Bezugsfarbe, kommen exakt die Prototyp-Farben heraus.
///
/// Rolle der Slots (Shader `free_scene_fs`):
///  - Neon-Gel / Lichtbrechung: Metaball-Farben (Grundfarbe, 2 Nachbarn, 2 Split-Komplemente), `w` = innere Leuchtkraft
///  - Samt-Stern: helles Ende, Mitte, tiefes Ende des Verlaufs, Softbox-Glanz, Glühkante
///  - Beeren-Cluster: helles Ende, Mitte, tiefes Ende, Glanzlicht, Kontakt-Tiefe
///  - Samt-Blume: helles Ende, Mitte, tiefes Ende, Gesichtshaut, Samtflaum
/// Werte: lineares sRGB (xyz, 0...1), `w` = Leuchtkraft 0...1.
enum FreeBubblePalette {
    static let slotCount = 5

    typealias V3 = SIMD3<Double>

    /// Grundfarbe (sRGB 0...1) je Farb-ID: 0 Mint, 1 Kobalt, 2 Sonnengelb, 3 Lava, 4 SlimeGrün, 5 Himbeere (wie das
    /// Menüleisten-Icon), 6 = Wunschfarbe. Ungültige IDs -> Lava.
    static func baseColor(colorIndex: Int, customColor: CustomBubbleColor?) -> V3 {
        if colorIndex == CustomBubbleColor.colorId {
            let c = customColor ?? .standard
            return V3(c.red, c.green, c.blue)
        }
        let mids: [V3] = [V3(15, 215, 180), V3(60, 125, 250), V3(255, 205, 30), V3(255, 125, 15), V3(115, 215, 40), V3(240, 55, 135)]
        let id = (0..<mids.count).contains(colorIndex) ? colorIndex : CustomBubbleColor.defaultColorId
        return mids[id] / 255
    }

    /// 5 Farben (lineares sRGB, w = Leuchtkraft) für Stil und Farbwahl. `.classic` bekommt die Neon-Gel-Harmonie (unbenutzt).
    static func colors(colorIndex: Int, customColor: CustomBubbleColor?, style: FigureStyle) -> [SIMD4<Float>] {
        let t = template(style)
        let base = oklch(fromSRGB: baseColor(colorIndex: colorIndex, customColor: customColor))
        let ref = oklch(fromSRGB: t.reference)
        // Fast unbunte Wünsche (Grau, Weiß, Schwarz) bleiben edel neutral; alles andere bekommt mindestens Neon-Buntheit.
        let achromatic = base.y < 0.035
        let baseC = achromatic ? base.y : max(base.y, 0.10)
        let baseH = achromatic ? 250.0 : base.z
        var out: [SIMD4<Float>] = []
        for (i, srgb) in t.slots.enumerated() {
            let p = oklch(fromSRGB: srgb)
            var L = p.x + (base.x - ref.x) * t.lightFollow
            // Helle Grundfarben dürfen die Vorlage nicht ausbleichen: Spitzlichter bleiben über der Mitte.
            L = min(0.97, max(0.18, L))
            let C = p.y / max(ref.y, 1e-4) * baseC
            let H = baseH + (p.z - ref.z)
            var lin = linear(fromOKLCh: V3(L, C, H))
            if style == .velvetFlower && i == 3 {
                // Gesichtshaut: bleibt warm-cremig, trägt die Grundfarbe nur als Hauch.
                lin = mixOKLab(linear(fromSRGB: srgb), lin, 0.30)
            }
            let w = t.glow[i]
            out.append(SIMD4<Float>(Float(clean(lin.x)), Float(clean(lin.y)), Float(clean(lin.z)), Float(w)))
        }
        return out
    }

    // MARK: Vorlagen aus den Prototypen

    private struct Template {
        let reference: V3          // Bezugsfarbe (sRGB): für sie liefert `colors` exakt `slots`
        let slots: [V3]            // 5 Prototyp-Farben (sRGB)
        let glow: [Double]
        let lightFollow: Double    // wie stark die Helligkeit der Grundfarbe übernommen wird
    }

    private static func hex(_ v: Int) -> V3 { V3(Double((v >> 16) & 255), Double((v >> 8) & 255), Double(v & 255)) / 255 }

    private static func template(_ style: FigureStyle) -> Template {
        switch style {
        case .classic, .neonGel, .refraction, .afterglow, .echo:   // flache Stile: unbenutzt
            // Prototyp 1 „Superbubble-Mix“: Grundfarbe, zwei Nachbarn (±45°), zwei Split-Komplemente (+135° / −138°).
            return Template(reference: hex(0xFF5A1F),
                            slots: [hex(0xFF5A1F), hex(0xF0377F), hex(0xFFCD1E), hex(0x0FD7B4), hex(0x3C7DFA)],
                            glow: [1.0, 0.9, 0.8, 0.75, 0.85], lightFollow: 0.55)
        case .velvetStar:
            return Template(reference: V3(1, 0.59, 0.055),
                            slots: [V3(1, 0.79, 0.035), V3(1, 0.59, 0.055), V3(0.99, 0.36, 0.065), V3(1, 0.88, 0.57), V3(1, 0.91, 0.43)],
                            glow: [0.9, 1.0, 0.8, 1.0, 1.0], lightFollow: 0.6)
        case .berryCluster:
            return Template(reference: V3(0.99, 0.34, 0.58),
                            slots: [V3(1, 0.67, 0.66), V3(0.99, 0.34, 0.58), V3(0.85, 0.055, 0.34), V3(1, 0.83, 0.88), V3(0.65, 0.39, 0.56)],
                            glow: [0.8, 1.0, 0.9, 1.0, 0.5], lightFollow: 0.6)
        case .velvetFlower:
            return Template(reference: V3(1, 0.72, 0.38),
                            slots: [V3(1, 0.91, 0.55), V3(1, 0.72, 0.38), V3(0.99, 0.51, 0.38), V3(1, 0.872, 0.69), V3(1, 0.93, 0.74)],
                            glow: [0.8, 1.0, 0.9, 0.6, 0.7], lightFollow: 0.6)
        }
    }

    // MARK: OKLab / OKLCh (Björn Ottosson), sRGB-Transfer

    private static func clean(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }
    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func linear(fromSRGB c: V3) -> V3 { V3(linear(c.x), linear(c.y), linear(c.z)) }

    static func oklab(fromLinear c: V3) -> V3 {
        let l = cbrt(0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z)
        let m = cbrt(0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969637 * c.z)
        let s = cbrt(0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z)
        return V3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                  1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                  0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }
    static func linear(fromOKLab c: V3) -> V3 {
        let l_ = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z
        let m_ = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z
        let s_ = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        return V3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                  -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                  -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }
    /// (L, C, h in Grad)
    static func oklch(fromSRGB c: V3) -> V3 {
        let lab = oklab(fromLinear: linear(fromSRGB: c))
        let C = (lab.y * lab.y + lab.z * lab.z).squareRoot()
        var h = atan2(lab.z, lab.y) * 180 / .pi
        if h < 0 { h += 360 }
        return V3(lab.x, C, h)
    }
    /// OKLCh -> lineares sRGB im Gamut (Buntheit per Bisektion verringert, Farbton und Helligkeit bleiben).
    static func linear(fromOKLCh c: V3) -> V3 {
        let L = min(1, max(0, c.x)), h = c.z * .pi / 180
        func rgb(_ C: Double) -> V3 { linear(fromOKLab: V3(L, C * cos(h), C * sin(h))) }
        func inGamut(_ v: V3) -> Bool { v.min() >= -1e-6 && v.max() <= 1 + 1e-6 }
        var C = max(0, c.y)
        if !inGamut(rgb(C)) {
            var lo = 0.0, hi = C
            for _ in 0..<24 { let mid = (lo + hi) / 2; if inGamut(rgb(mid)) { lo = mid } else { hi = mid } }
            C = lo
        }
        let v = rgb(C)
        return V3(min(1, max(0, v.x)), min(1, max(0, v.y)), min(1, max(0, v.z)))
    }
    private static func mixOKLab(_ a: V3, _ b: V3, _ t: Double) -> V3 {
        let la = oklab(fromLinear: a), lb = oklab(fromLinear: b)
        let v = linear(fromOKLab: la + (lb - la) * t)
        return V3(min(1, max(0, v.x)), min(1, max(0, v.y)), min(1, max(0, v.z)))
    }
}

// MARK: - Anzeige (Etappe 2)

extension FigureStyle {
    /// Lokalisierter Name (Einstellungen, Diagnose).
    var label: String {
        switch self {
        case .classic: return L10n.t("Klassisch")
        case .neonGel: return L10n.t("Neon-Gel")
        case .refraction: return L10n.t("Lichtbrechung")
        case .velvetStar: return L10n.t("Samt-Stern")
        case .berryCluster: return L10n.t("Beeren-Cluster")
        case .velvetFlower: return L10n.t("Samt-Blume")
        case .afterglow: return L10n.t("Nachlicht")
        case .echo: return L10n.t("Nachhall")
        }
    }
    /// Kurze Lage-Angabe unter dem Namen.
    var placementLabel: String { isFreeFloating ? L10n.t("Frei schwebend") : L10n.t("Am Bildschirmrand") }
}
