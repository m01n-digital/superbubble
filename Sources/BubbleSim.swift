import Foundation

// Port der Figur-Logik aus visualizer.html (Original, nur gelesen): 12-Knoten-Spine-Federphysik `physics(dt)`,
// Eingabe `window.updateState(...)`, Greifen/Ziehen (`startGrip`/`endGrip`), Ripples, Mimik-Zustände.
// Rechnet wie das Original in Double. Abweichungen sind mit "LAB:" markiert.

@inline(__always) private func clampD(_ x: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, x)) }
@inline(__always) private func smoothD(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = clampD((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}
/// Math.sign
@inline(__always) private func signD(_ x: Double) -> Double { x > 0 ? 1 : (x < 0 ? -1 : 0) }

/// Eigene Wunschfarbe der Figur (Farb-ID 6) neben den 6 festen Farben (0...5). Gespeichert in der eigenen Defaults-Domain
/// als sRGB-Hex (`customColorHex`, z. B. "#8B5CF6"). Werte sind immer endlich, auf [0, 1] geklemmt und auf 8-Bit-Stufen
/// gerundet (gespeicherter und angezeigter Wert sind dadurch identisch).
struct CustomBubbleColor: Equatable {
    /// Farb-ID „Eigene Farbe“.
    static let colorId = 6
    /// Standard-Farb-ID (Lava), auch für ungültige gespeicherte Werte.
    static let defaultColorId = 3
    static let defaultsKey = "customColorHex"
    /// Vorschlag, solange nichts gespeichert ist: sattes Violett (keine der 6 festen Farben).
    static let standard = CustomBubbleColor(red: 0x8B / 255.0, green: 0x5C / 255.0, blue: 0xF6 / 255.0)

    let red: Double, green: Double, blue: Double

    init(red: Double, green: Double, blue: Double) {
        func q(_ v: Double) -> Double {
            let c = v.isFinite ? min(1, max(0, v)) : (v == .infinity ? 1 : 0)   // NaN und -∞ -> 0, +∞ -> 1
            return (c * 255).rounded() / 255
        }
        self.red = q(red); self.green = q(green); self.blue = q(blue)
    }

    /// "#RRGGBB" oder "RRGGBB" (Groß-/Kleinschreibung egal), sonst nil.
    init?(hex: String) {
        var t = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6, t.allSatisfy(\.isHexDigit), let v = UInt32(t, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hex: String { String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded())) }

    /// Gespeicherte Wunschfarbe; fehlend oder ungültig -> `standard`.
    static func stored(in defaults: UserDefaults) -> CustomBubbleColor {
        (defaults.object(forKey: defaultsKey) as? String).flatMap(CustomBubbleColor.init(hex:)) ?? .standard
    }

    /// Gültige Farb-ID 0...6 aus einem gespeicherten Wert; alles andere (auch Wahrheitswerte, die `as? Int` sonst als 0/1
    /// läse) -> Standard (Lava).
    static func validColorId(_ raw: Any?) -> Int {
        guard let raw, CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(),
              let id = raw as? Int, (0...colorId).contains(id) else { return defaultColorId }
        return id
    }

    /// Mittelton der 6 festen Farben (sRGB 0…255, wie Menüleisten-Icon) je Farb-ID 0...5.
    private static let presetMids: [(Double, Double, Double)] = [(15, 215, 180), (60, 125, 250), (255, 205, 30),
                                                                 (255, 125, 15), (115, 215, 40), (240, 55, 135)]

    /// Farblich nächste feste Farbe (Rückfall, solange die Shader der eigenen Farbe noch übersetzt werden).
    var nearestPresetId: Int {
        let c = (red * 255, green * 255, blue * 255)
        func d(_ p: (Double, Double, Double)) -> Double { pow(p.0 - c.0, 2) + pow(p.1 - c.1, 2) + pow(p.2 - c.2, 2) }
        return CustomBubbleColor.presetMids.indices.min { d(CustomBubbleColor.presetMids[$0]) < d(CustomBubbleColor.presetMids[$1]) }!
    }

    // MARK: Abgeleitete Paletten

    private typealias V3 = SIMD3<Double>
    private static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    private static func luma(_ v: V3) -> Double { 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z }
    private static func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * t }
    private static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func power(_ v: V3, _ e: Double) -> V3 { V3(pow(v.x, e), pow(v.y, e), pow(v.z, e)) }
    /// Skaliert `v` auf die Ziel-Helligkeit, ohne dass ein Kanal `cap` übersteigt.
    private static func scaled(_ v: V3, luma target: Double, cap: Double) -> V3 {
        v * min(cap / max(v.max(), 1e-6), target / max(luma(v), 1e-6))
    }

    /// Anzahl float4-Einträge von `BodyUniforms.own` in Shaders.metal.
    static let shaderVec4Count = 13

    /// HDR-Palette für die Einstiege im Shader-Block SUPERBUBBLE_CUSTOM_PASS (Reihenfolge wie `BodyUniforms.own`).
    /// Aufbau wie bei den festen Farben: Farbton in den Nebenkanälen geschärft (Kern stärker, Glüh-Rand weicher), Helligkeit
    /// der Gel-Mitte aus der Wunschfarbe (Schwarz bleibt ein dunkles, glänzendes Gel mit hellem Rand, Weiß ein milchiges Gel).
    func shaderUniforms() -> [Float] {
        typealias C = CustomBubbleColor
        let s = V3(red, green, blue)
        let lin = V3(C.linear(red), C.linear(green), C.linear(blue))
        let value = s.max()
        let sat = value > 0 ? (value - s.min()) / value : 0
        let peak = lin.max()
        let hue = peak > 1e-6 ? lin / peak : V3(1, 1, 1)
        // Satte Wünsche: Nebenkanäle deutlich absenken (wie bei den festen Farben), sonst bleicht ACES sie zu Pastell aus.
        let e = 1 + 1.25 * sat
        let pm = C.power(hue, e), pd = C.power(hue, e * 1.55), pg = C.power(hue, e * 0.62)
        let white = V3(1, 1, 1)
        // Helligkeit: Ziel-Luma UND Spitzenwert folgen der Helligkeit der Wunschfarbe (dunkle Beere bleibt dunkel, statt über
        // den kleinen Luma-Anteil von Blau/Violett hochskaliert zu werden).
        let target = 0.035 + 0.58 * pow(value, 1.6)
        let reach = max(0.04, value * value)
        let mid = C.scaled(pm, luma: target, cap: 3.4 * reach)
        let deep = C.scaled(pd, luma: C.luma(mid) * 0.45, cap: 3.0 * reach)
        let glow = C.scaled(pg, luma: C.luma(mid) * 2.0 + 0.10 * value, cap: 3.6 * max(0.08, pow(value, 1.5)))
        let shadow = deep * 0.5
        // Helle Töne (Grün, Gelb, Weiß) flacht ACES ab: abgewandte Seite tiefer und kühler ziehen.
        let tint = C.mix(white, V3(0.48, 0.48, 0.60), C.clamp01((C.luma(pm) - 0.15) / 0.6))
        // Glanz und Rand: bei dunklen Wünschen zurückgenommen (Schwarz = dunkles Gel mit feinem Nassglanz, kein Chrom).
        let sheen = 0.30 + 0.70 * value
        let satin = C.mix(pm, white, 0.35) * 1.1 * sheen
        let coat = C.mix(pm, white, 0.55) * 1.3 * sheen
        let fresnel = C.mix(pm, pg, 0.5) * 1.15 * sheen
        let rim = C.mix(pg, white, 0.18) * 3.5 * sheen
        let symSatin = C.mix(pm, white, 0.5) * 2.0, symCoat = C.mix(pm, white, 0.65) * 2.4
        let redness = C.clamp01((pm.x - max(pm.y, pm.z)) * 1.5) * sat
        let blueness = C.clamp01((pm.z - max(pm.x, pm.y)) * 1.5) * sat
        // Lichtbrechung: Beer-Lambert aus dem Pigment (geklemmt: Weiß klar-milchig, Schwarz rauchig, nie 0 oder ∞).
        let floorT = exp(-6.4)
        var absorption = V3(-log(max(pm.x, floorT)), -log(max(pm.y, floorT)), -log(max(pm.z, floorT)))
        absorption += V3(repeating: 0.24 + 0.36 * (1 - sat) + 3.0 * pow(1 - value, 1.5))
        absorption = V3(min(7, max(0.05, absorption.x)), min(7, max(0.05, absorption.y)), min(7, max(0.05, absorption.z)))
        let share = pm / max(pm.x + pm.y + pm.z, 1e-6)
        // Fluoreszenz (normiertes Spektrum!) nur so stark wie die Farbe hell ist: Schwarz leuchtet nicht weiß.
        let gain = (share.x * 2.25 + share.y * 3.4 + share.z * 1.5) * max(0.03, pow(value, 1.5))
        var u: [Float] = []
        u.reserveCapacity(C.shaderVec4Count * 4)
        func put(_ v: V3, _ w: Double = 0) { u += [Float(v.x), Float(v.y), Float(v.z), Float(w)] }
        put(deep, 1); put(mid, redness); put(glow, blueness); put(shadow); put(tint)
        put(satin); put(coat); put(fresnel); put(rim); put(symSatin); put(symCoat); put(absorption, gain)
        put(V3(0, 0, 0))   // frei
        return u.map { $0.isFinite ? $0 : 0 }
    }

    /// (Körperschatten, Mittelton, heller Rand/Glanz) in sRGB 0...1 für Menüleisten-Icon, Farbfeld-Ersatz und Umzieh-Marke.
    /// Dunkle Wünsche werden auf mindestens 45 % Helligkeit angehoben (wie die 3D-Figur sie zeigt), damit Icon und Gesicht auch
    /// auf einer dunklen Menüleiste lesbar bleiben.
    var iconPalette: (shadow: (Double, Double, Double), mid: (Double, Double, Double), light: (Double, Double, Double)) {
        let c = V3(red, green, blue)
        let value = c.max()
        let mid = value < 0.45 ? (value > 0 ? c * (0.45 / value) : V3(0.45, 0.45, 0.45)) : c
        let shadow = mid * 0.72
        let light = CustomBubbleColor.mix(mid, V3(1, 1, 1), 0.62)
        return ((shadow.x, shadow.y, shadow.z), (mid.x, mid.y, mid.z), (light.x, light.y, light.z))
    }
}

enum FigureSize: String, CaseIterable {
    case small = "klein", medium = "mittel", large = "gross"

    var scale: Double {
        switch self { case .small: return 0.78; case .medium: return 1; case .large: return 1.22 }
    }
    var label: String {
        switch self { case .small: return L10n.t("Klein"); case .medium: return L10n.t("Mittel"); case .large: return L10n.t("Groß") }
    }
}

struct FigureSizeSetting {
    static let key = "figureSize"
    let defaults: UserDefaults
    let restricted: Bool

    var stored: FigureSize {
        guard !restricted, let raw = defaults.string(forKey: Self.key) else { return .medium }
        return FigureSize(rawValue: raw) ?? .medium
    }
    @discardableResult func set(_ size: FigureSize) -> Bool {
        guard !restricted else { return false }
        defaults.set(size.rawValue, forKey: Self.key)
        return true
    }
}

enum BellyPhysics {
    static let pullOutThresholdInRadii = 2.15
}

/// LAB: Bildschirm-Position der Figur: vier Ecken und vier Kantenmitten (keine Bildschirmmitte).
/// `untenRechts` ist der Standard und läuft über exakt die Original-Formeln (bitgleich, siehe tools/portcheck, tools/positionscheck).
enum OverlayPosition: String, CaseIterable {
    case untenRechts = "unten-rechts", untenMitte = "unten-mitte", untenLinks = "unten-links"
    case linksMitte = "links-mitte", rechtsMitte = "rechts-mitte"
    case obenRechts = "oben-rechts", obenMitte = "oben-mitte", obenLinks = "oben-links"

    static let standard: OverlayPosition = .untenRechts

    /// Menütext (Reihenfolge im Menü = `allCases`).
    var label: String {
        switch self {
        case .untenRechts: return L10n.t("Unten rechts")
        case .untenMitte: return L10n.t("Unten Mitte")
        case .untenLinks: return L10n.t("Unten links")
        case .linksMitte: return L10n.t("Links Mitte")
        case .rechtsMitte: return L10n.t("Rechts Mitte")
        case .obenRechts: return L10n.t("Oben rechts")
        case .obenMitte: return L10n.t("Oben Mitte")
        case .obenLinks: return L10n.t("Oben links")
        }
    }

    /// Horizontale bzw. vertikale Kante, an der die Figur klebt: -1 = links/unten, 0 = Mitte, +1 = rechts/oben.
    var edgeX: Int {
        switch self {
        case .untenRechts, .rechtsMitte, .obenRechts: return 1
        case .untenLinks, .linksMitte, .obenLinks: return -1
        case .untenMitte, .obenMitte: return 0
        }
    }
    var edgeY: Int {
        switch self {
        case .untenRechts, .untenMitte, .untenLinks: return -1
        case .obenRechts, .obenMitte, .obenLinks: return 1
        case .linksMitte, .rechtsMitte: return 0
        }
    }
    var isTop: Bool { edgeY == 1 }

    /// Panelgröße in Punkten. Ecken wie das Original (640 × 520). Kantenmitten: genug Raum zur Bildmitte und seitlich
    /// für Wut-Drängen (+29 % Kopf), Grübelkringel, Dampf und Fragezeichen. Der Maßstab (Punkte je Welteinheit) ist überall gleich.
    var panelSize: (width: Double, height: Double) {
        switch self {
        case .untenRechts, .untenLinks, .obenRechts, .obenLinks: return (640, 520)
        case .untenMitte, .obenMitte: return (760, 540)
        case .linksMitte, .rechtsMitte: return (620, 760)
        }
    }

    func panelSize(for size: FigureSize) -> (width: Double, height: Double) {
        let base = panelSize
        return (base.width * size.scale, base.height * size.scale)
    }

    static func parse(_ raw: String?) -> OverlayPosition? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        return OverlayPosition(rawValue: raw.replacingOccurrences(of: "_", with: "-"))
    }
}

/// LAB: Gemerkte Bildschirm-Position (Menü „Position“ und Umziehen per Ziehen). Gesperrte Instanzen (Grafiktest) speichern nie.
struct PositionSetting {
    static let key = "position"
    let defaults: UserDefaults
    let restricted: Bool

    /// Unbekannte gespeicherte Werte fallen auf den Standard zurück.
    var stored: OverlayPosition { OverlayPosition.parse(defaults.string(forKey: PositionSetting.key)) ?? .standard }

    /// false = nicht gespeichert (gesperrte Grafiktest-Instanz).
    @discardableResult
    func set(_ p: OverlayPosition) -> Bool {
        guard !restricted else { return false }
        defaults.set(p.rawValue, forKey: PositionSetting.key)
        return true
    }
}

/// LAB: Geometrie einer Position im Bild-Welt-Raum (y nach oben, Ursprung Panelmitte). Die Figur wird NICHT gedreht oder
/// gespiegelt gezeichnet: Körperrichtung, Kopfwege und Impulse werden in die Position übertragen, Gesicht, Licht und
/// Symbole bleiben im aufrechten Bildraum (Gesicht nie kopfüber).
/// `m` bildet Vektoren des Original-Rahmens (Ecke unten rechts) auf den Bildraum ab (Drehung, optional gespiegelt).
struct BubblePose {
    let position: OverlayPosition
    /// true nur für `untenRechts`: dann werden ausschließlich die unveränderten Original-Formeln benutzt.
    let identity: Bool
    /// LAB: Kantenmitten oben/unten (`oben-mitte`, `unten-mitte`): Körper exakt senkrecht und mittig (x = 0), ohne Seiten-Beule.
    /// Geskriptete Impulse (Auftauchen, Plappern, Nicken, Schrei-Stöße, Sprach-Ripples) wirken nur entlang der Achse; ihr
    /// Seitenanteil stammt aus der schrägen Eck-Pose und würde den Körper sonst einseitig wegschieben. Zeiger-Impulse bleiben 2D.
    let axial: Bool
    let m00: Double, m01: Double, m10: Double, m11: Double
    /// Determinante von m: -1 = gespiegelt (Seitenlage des Körpers und Krümmung umdrehen).
    let det: Double
    let dir: (x: Double, y: Double)
    let faceOff: (x: Double, y: Double)
    /// Kopfwege relativ zum Ankerpunkt an Kante/Ecke (Bildraum): verborgen, ganz oben, Zusatz je Wut/Flüstern.
    let hiddenOff: (x: Double, y: Double)
    let activeOff: (x: Double, y: Double)
    let angerOff: (x: Double, y: Double)
    let whisperOff: (x: Double, y: Double)
    /// Seite der Symbole/Ausdrucks-Blicke: (+1, +1) = oben links vom Kopf wie im Original; -1 spiegelt die Lage
    /// (nie die Form: Fragezeichen bleibt lesbar).
    let symSx: Double, symSy: Double
    /// Waagrechte Seite der Wut-Gruppe (Ader + Dampf). Im Original sitzt die Ader rechts über dem Kopf; an den Seitenmitten
    /// wird die Gruppe zur Bildmitte gespiegelt und der Dampf um `steamShift` (Kopfradien, Original-Rahmen) zur Mitte versetzt.
    let angerSx: Double, steamShift: Double
    /// Achse, entlang der eine Kopfauslenkung den Kopf neigt (Original: x). det * m * (1, 0).
    let lean: (x: Double, y: Double)

    static let canonicalDir = (x: 0.46, y: -0.888)
    static let canonicalFaceOff = (x: -0.36, y: 0.24)
    /// Abstand der Gesichtsmitte von der Kopfmitte an den Kantenmitten oben/unten (Kopfradien, entlang der Achse).
    static let axialFaceY = 0.34

    init(_ p: OverlayPosition) {
        position = p
        identity = p == .untenRechts
        let ax = p == .untenMitte || p == .obenMitte
        axial = ax
        // Drehwinkel (Grad) des Original-Rahmens und Spiegelung je Achse (nach der Drehung).
        let deg: Double, sx: Double, sy: Double
        switch p {
        case .untenRechts: deg = 0; sx = 1; sy = 1
        case .untenLinks: deg = 0; sx = -1; sy = 1
        case .obenRechts: deg = 0; sx = 1; sy = -1
        case .obenLinks: deg = 0; sx = -1; sy = -1
        // Kantenmitten oben/unten: Drehung exakt so, dass die Eck-Körperachse senkrecht steht (≈ -27,385°, siehe axial).
        case .untenMitte: deg = 0; sx = 1; sy = 1        // steht senkrecht aus der unteren Kantenmitte
        case .obenMitte: deg = 0; sx = 1; sy = -1        // hängt senkrecht aus der oberen Kantenmitte bzw. der Notch
        case .rechtsMitte: deg = 47.6; sx = 1; sy = 1    // lehnt sich aus dem rechten Rand, Kopf leicht angehoben
        case .linksMitte: deg = 47.6; sx = -1; sy = 1
        }
        let a00: Double, a01: Double, a10: Double, a11: Double
        if identity {
            a00 = 1; a01 = 0; a10 = 0; a11 = 1
        } else if ax {
            // R * canonicalDir/|canonicalDir| = (0, -1): cos = -dy/L, sin = -dx/L (Winkel atan2(-0,46; 0,888) ≈ -27,385°).
            let L = hypot(BubblePose.canonicalDir.x, BubblePose.canonicalDir.y)
            let c = -BubblePose.canonicalDir.y / L, s = -BubblePose.canonicalDir.x / L
            a00 = sx * c; a01 = -sx * s; a10 = sy * s; a11 = sy * c
        } else {
            let a = deg * Double.pi / 180, c = cos(a), s = sin(a)
            // m = diag(sx, sy) * R(a)
            a00 = sx * c; a01 = -sx * s; a10 = sy * s; a11 = sy * c
        }
        m00 = a00; m01 = a01; m10 = a10; m11 = a11
        let d = sx * sy
        det = d
        let mv = { (v: (x: Double, y: Double)) -> (x: Double, y: Double) in (a00 * v.x + a01 * v.y, a10 * v.x + a11 * v.y) }
        // Kantenmitten oben/unten: exakt senkrecht (Körper vom Kopf zur Kante), alle Kopfwege mittig (x = 0); die Abstände
        // senkrecht zur Kante sind die der Eck-Pose entlang ihrer Körperachse.
        let onAxis = { (v: (x: Double, y: Double)) -> (x: Double, y: Double) in ax ? (0, v.y) : v }
        dir = identity ? BubblePose.canonicalDir : (ax ? (0, -sy) : mv(BubblePose.canonicalDir))
        hiddenOff = onAxis(mv((0.65, -1.25)))
        activeOff = onAxis(mv((-0.92, 1.44)))
        whisperOff = onAxis(mv((-0.22, -0.10)))
        switch p {
        // Kantenmitten: Wut drängt geradewegs von der Kante weg Richtung Bildmitte (oben/unten exakt mittig).
        case .untenMitte: angerOff = (0, 0.68)
        case .obenMitte: angerOff = (0, -0.68)
        case .rechtsMitte: angerOff = (-0.66, 0.14)
        case .linksMitte: angerOff = (0.66, 0.14)
        default: angerOff = mv((-0.62, 0.30))
        }
        switch p {
        // Seitenkanten: Gesicht schaut zur Bildmitte und leicht nach oben (gedreht läge es etwas unter der Kopfmitte).
        case .rechtsMitte: faceOff = (-0.42, 0.04)
        case .linksMitte: faceOff = (0.42, 0.04)
        // Kantenmitten oben/unten: Gesicht mittig am freien, runden Kopfende (hängend unten, stehend oben).
        case .obenMitte: faceOff = (0, -BubblePose.axialFaceY)
        case .untenMitte: faceOff = (0, BubblePose.axialFaceY)
        default: faceOff = identity ? BubblePose.canonicalFaceOff : mv(BubblePose.canonicalFaceOff)
        }
        switch p {
        case .untenLinks, .linksMitte: symSx = -1; symSy = 1
        case .obenRechts, .obenMitte: symSx = 1; symSy = -1
        case .obenLinks: symSx = -1; symSy = -1
        default: symSx = 1; symSy = 1
        }
        switch p {
        case .rechtsMitte: angerSx = -1; steamShift = 0.60     // freie Seite links: Ader links über dem Kopf
        case .linksMitte: angerSx = 1; steamShift = 0.60       // freie Seite rechts: Ader rechts über dem Kopf
        default: angerSx = symSx; steamShift = 0
        }
        // Kantenmitten oben/unten: Neigeachse exakt waagrecht (quer zur senkrechten Körperachse), hängend umgekehrt.
        lean = ax ? (d, 0) : (d * a00, d * a10)
    }
}

final class BubbleSim {
    // MARK: Konstanten (visualizer.html Z. 34–39)
    static let spineCount = 12
    static let spineStep = 1.1
    static let rippleSlots = 3
    private let RIPPLE_C = 2.7, RIPPLE_DECAY = 2.25, RIPPLE_LIFE = 2.25, RIPPLE_AMP = 0.092
    private let REACH = 3.0, REACH_PUSH = 1.0, GRIP_K = 300.0, GRIP_DAMP = 30.0, HARDEN = 1.5, HEAD_PAIR = 50.0, STRAIN_Q = 0.85, SAFE_R = 3.2
    private let SNAP_DAMP = 1.8, CALM_DAMP = 7.0, CALM_TIME = 1.6
    private let PERSP_D = 20.0, Z_SAFE = 5.2, Z_ANCHOR = 9.0, Z_DAMP = 2.4, Z_HARD = 1 / (4.6 * 4.6), Z_LEAN = 0.85, Z_FLING = 30.0, Z_CHAIN = 95.0

    @inline(__always) private func persp(_ z: Double) -> Double { PERSP_D / (PERSP_D - clampD(z, -6, 6)) }

    enum Mood { case schlafend, erschreckt, laechelnd, muede }

    /// Was die Figur gerade tun soll. `speaking` = Aufnahme (sprachreaktiv), `thinking` = Transkription (nachdenklich, ohne Lip-Sync).
    enum Drive: Equatable { case none, speaking, thinking, holding }

    /// LAB: kurze Abschluss-Reaktion vor dem Abtauchen. `aha` = Diktat erfolgreich, `confused` = leeres Ergebnis/Fehler.
    /// Hält die Figur nur für die Dauer der Reaktion oben; ein neuer Antrieb bricht sie sofort ab.
    enum Reaction: String { case aha, confused }
    static let ahaDuration = 0.35
    static let confusedDuration = 0.65

    struct Node { var x = 0.0, y = 0.0, q = 0.0, z = 0.0, vx = 0.0, vy = 0.0, vq = 0.0, vz = 0.0 }
    /// `mouth` (LAB): Sprach-Ripple, dessen Ursprung am Mund klebt. `px`/`py` = Mundmitte im Mal-Raum (Kopfradien relativ zur
    /// Kopfmitte, wie `in.paint` im Shader); an den Shader geht dann head + r * (px, py), also folgt er Kopf und Kopfgröße.
    struct Ripple {
        var x = 0.0, y = 0.0, t0 = -99.0, amp = 0.0, s = 0.0, kx = 0.0, ky = 0.0; var kicked: UInt32 = 0
        var mouth = false, px = 0.0, py = 0.0
    }

    private struct Voice {
        var level = 0.0, syllable = 0.0, speaking = false, silenceTime = 99.0, talkPhase = 0.0, lastImpulseTime = 0.0
    }
    private struct Pointer {
        var x = -99.0, y = -99.0, inside = false, down = false, downTime = 0.0
        var downClientX = 0.0, downClientY = 0.0, downWorldX = 0.0, downWorldY = 0.0, downSpineX = 0.0, downSpineY = 0.0
        var maxMovePx = 0.0, lastMoveTime = -99.0, overBody = false
    }

    // MARK: Figur (visualizer.html `fig`)
    static let baseRadius = 0.78
    /// Kopfradius. Original: konstant 0.78. LAB: wächst mit der Wut (bis +29 %), sonst exakt der Originalwert.
    private(set) var r = BubbleSim.baseRadius
    private(set) var head = (x: 2.25, y: -2.05)
    /// Körperrichtung vom Kopf in die Kante/Ecke. Original (unten rechts): (0.46, -0.888).
    private(set) var dir = BubblePose.canonicalDir
    let shape: [Double] = [0.10, 1.85, 0.92, -0.14]
    /// Krümmung der Wirbelsäule (shape[3]); gespiegelte Positionen krümmen spiegelbildlich.
    private var spineCurve = -0.14
    private(set) var faceOff = BubblePose.canonicalFaceOff
    private let side = -1.0
    /// LAB: aktuelle Bildschirm-Position und ihre Geometrie.
    private(set) var pose = BubblePose(.untenRechts)
    var position: OverlayPosition {
        get { pose.position }
        set {
            guard newValue != pose.position else { return }
            pose = BubblePose(newValue)
            dir = pose.dir
            faceOff = pose.faceOff
            spineCurve = pose.identity ? shape[3] : (pose.axial ? 0 : shape[3] * pose.det)   // oben/unten-mitte: gerade
            layout(width: W, height: H)
        }
    }
    /// Seitenlage im Bildraum (Original: side = -1).
    private var latSide: Double { pose.identity ? side : side * pose.det }
    private let z = 0.0
    private var face: [Double] = [0, 0, 0, 0]   // shock, smile, sleepy, blink
    private var expr: [Double] = [0, 0, 0, 0]   // gazeX, gazeY, joy, stretch
    private var gaze = (x: 0.0, y: 0.0)
    private var joy = 0.0, stretchAmt = 0.0, strokeAcc = 0.0
    private struct BellyGrip {
        let s: Double
        let origin: SIMD2<Double>
        var offset = SIMD2<Double>.zero
    }
    private var bellyGrip: BellyGrip?
    var incomingDragPoint: SIMD2<Double>?
    private var bellyPopTime = -Double.infinity
    private var contactS = 0.0, contactQ = 0.0
    private var snapT = -99.0, calmT = -99.0
    private var clickedWhileAwake = false
    private var wake = 0.0, activity = 0.0, tilt = 0.0, breath = 0.0, talk = 0.0, talkShape = 0.0
    /// 0 = komplett abgetaucht, 1 = ganz oben. LAB: startet bei 0 (Original: 0.55 "cozy idle") – Idle ist im Lab immer verborgen.
    private(set) var showAmount = 0.0
    private var fastBellyDive = false
    private var showVel = 0.0
    /// LAB Space-Duck: Figur taucht beim Schreibtischwechsel kurz ab und wartet unten (Zustand bleibt, nur showAmount sinkt).
    private(set) var spaceDucking = false
    /// LAB Space-Duck: zackiges Wiederauftauchen läuft (steifere Feder bis zur Ruhe oben).
    private(set) var spacePopping = false
    private(set) var mood: Mood = .schlafend
    private var phaseTime = 0.0
    private var nodes = [Node](repeating: Node(), count: BubbleSim.spineCount)
    private var ripples = [Ripple](repeating: Ripple(), count: BubbleSim.rippleSlots)
    private var restNodes: [(x: Double, y: Double)] = []
    private var lastRestPoseShow = -999.0
    /// LAB: Nachdenk-Gewicht 0..1 (geglättet), geht als uniform an den Shader.
    private(set) var think = 0.0
    /// Halb geschlossene Augen und Stumm-Mund bei ruhender Bauch-Ablage.
    private(set) var standby = 0.0

    // LAB (Ausdrucks-Ausbau): alle Gewichte 0..1, geglättet. Bei 0 ist alles exakt wie vorher.
    /// Wut/Schreien: größer, nach vorn/oben, Zittern, rotes Glühen, Schrei-Mund.
    private(set) var anger = 0.0
    /// Flüstern: Vorbeugen, kleiner Mund, aufmerksame kleinere Augen.
    private(set) var whisper = 0.0
    /// Abschluss-Reaktionen.
    private(set) var aha = 0.0
    private(set) var confused = 0.0
    private(set) var reaction: Reaction?
    private var reactionT0 = 0.0
    private var reactionStage = 0
    /// Langsamer als `think`: der Grübelkringel wächst sanft heraus.
    private var thinkSymbol = 0.0
    private var angerIn = 0.0, whisperIn = 0.0
    private var lastAngerPeak = -99.0
    /// Kopfmitte (Welt) und sichtbarer Kopfradius für die Symbole über dem Kopf.
    private(set) var symbolAnchor = (x: 0.0, y: 0.0)
    private(set) var symbolRadius = 0.0
    private var restPoseKey = (anger: 0.0, whisper: 0.0)

    private var voice = Voice()
    private var ptr = Pointer()
    private(set) var drive: Drive = .none
    private(set) var clockTime = 0.0

    // Ansicht in Punkten (entspricht innerWidth/innerHeight im Original)
    private var W = 640.0, H = 520.0, halfW = 3 * 640.0 / 520.0, halfH = 3.0
    var halfWidth: Double { halfW }
    var halfHeight: Double { halfH }
    /// Referenzhöhe des Original-Panels: alle Positionen zeichnen die Figur im selben Maßstab (Punkte je Welteinheit).
    var figureScale = 1.0
    static let referenceHeight = 520.0

    var pointerDown: Bool { ptr.down }
    var pointerOverBody: Bool { ptr.overBody }
    /// Entspricht `shouldPopUp` im Original, erweitert um den Nachdenk-Zustand und die kurze Abschluss-Reaktion.
    /// LAB: während des Umziehens taucht die Figur ab (hat sich gelöst); nach dem Einrasten bleibt sie kurz oben (Ankunft).
    var shouldPopUp: Bool { !moving && (drive != .none || ptr.down || reaction != nil || clockTime < arrivalUntil || clockTime < warnUntil) }

    // MARK: Mikrofon-Warnung (großes rotes Kreuz auf dem Gesicht)

    /// Standarddauer der Warnung (Kreuz sichtbar inkl. Ein-/Ausblenden), danach normales Abtauchen in den Ruhezustand.
    static let micWarningDuration = 3.1
    /// Halbe Breite des X in sichtbaren Kopfradien (Gesicht samt Augen und Mund deutlich durchgestrichen).
    static let warnCrossHalf = 0.32
    /// Halbe Strichstärke als Anteil der halben Kreuzbreite.
    static let warnCrossStroke = 0.195
    private var warnT0 = -99.0, warnUntil = -99.0
    /// Läuft gerade eine Mikrofon-Warnung (hält die Figur oben, auch ohne Antrieb)?
    var micWarningActive: Bool { clockTime < warnUntil }
    /// Gesichtsmitte (Welt), sichtbarer Kopfradius und Kopfneigung für das Kreuz (in physics() nachgeführt).
    private(set) var warnFace = (x: 0.0, y: 0.0, radius: BubbleSim.baseRadius, tilt: 0.0)
    /// Deckkraft des Kreuzes 0..1: weich ein (0,22 s) und aus (0,4 s vor Ende), nur bei aufgetauchter Figur.
    var micWarningCrossAlpha: Double {
        guard warnUntil > warnT0, clockTime < warnUntil else { return 0 }
        let fadeIn = smoothD(warnT0, warnT0 + 0.22, clockTime), fadeOut = 1 - smoothD(warnUntil - 0.4, warnUntil, clockTime)
        return fadeIn * fadeOut * smoothD(0.30, 0.75, showAmount)
    }
    /// Ansicht in Punkten (für Pixel je Punkt beim Kreuz).
    var viewPoints: (width: Double, height: Double) { (W, H) }

    /// Startet die Warnung: ruhige Warn-Präsenz (erschrecktes Gesicht, kein Sprech-Wackeln, keine Reaktion), sichtbar ein leichtes
    /// Zurückzucken. Verborgen taucht die Figur auf (`shouldPopUp`), nach `duration` taucht sie wie gewohnt ab.
    func startMicWarning(duration: Double = BubbleSim.micWarningDuration) {
        cancelReaction()
        let d = duration.isFinite ? min(10, max(1.0, duration)) : BubbleSim.micWarningDuration
        voice.level = 0; voice.syllable = 0; voice.speaking = false
        if showAmount > 0.05 {
            kick(0, 0.26, -0.55)
            kick(1, 0.12, -0.28)
        }
        warnT0 = clockTime
        warnUntil = clockTime + d
    }

    /// Warnung sofort beenden (neues Diktat, sofortiges Verbergen): das nächste Frame zeigt kein Kreuz mehr.
    func cancelMicWarning() {
        warnT0 = -99
        warnUntil = -99
    }

    // MARK: LAB: Space-Duck-and-Pop (Schreibtischwechsel)

    /// Abtauch-Rate der kritisch gedämpften Space-Duck-Feder: von ganz oben bis showAmount ≤ 0,005 in ≈ 117 ms
    /// (60 und 120 Hz; `fastBellyDive` = 23 braucht ≈ 330 ms).
    static let spaceDuckRate = 65.0
    /// Feder des Wiederauftauchens (Steifigkeit, Dämpfung): 90 % nach ≈ 225 ms, ≈ 3 % Überschwingen. Normales Auftauchen: 28 / 7,8.
    static let spacePopStiffness = 140.0
    static let spacePopDamping = 17.0

    /// Unten angekommen und gehalten (das Overlay zeichnet dann nur Transparenz).
    var spaceDuckAtBottom: Bool { spaceDucking && showAmount == 0 }

    /// Schnell in die Kante abtauchen, ohne Antrieb, Stimme, Ausdruck, Reaktion oder Bauch-Zustand anzufassen.
    /// Ein erneuter Aufruf (weiterer Wechsel) taucht aus jeder Lage (auch mitten im Auftauchen) wieder ab.
    func beginSpaceDuck() {
        guard drive != .none else { return }
        spaceDucking = true
        spacePopping = false
    }

    /// Space-Duck beenden. `pop`: zackig mit dem Hochschnell-Impuls des normalen Auftauchens wieder heraus; ohne `pop` übernimmt
    /// die normale Feder (z. B. Positionswechsel mit frischem Herauswachsen).
    func endSpaceDuck(pop: Bool) {
        guard spaceDucking else { return }
        spaceDucking = false
        guard pop, drive != .none else { return }
        spacePopping = true
        // Abbruch mitten im Rückzug: keine Einfahrgeschwindigkeit mitnehmen, sonst sänke die Figur unter die Trefferschwelle.
        if showVel < 0 { showVel = 0 }
        if showAmount < 0.5 {
            // Derselbe Impuls wie beim Auftauchen (setDrive, steigende Flanke).
            kick(0, -0.45, 0.75)
            kick(1, -0.30, 0.50)
            spawnRipple(0.65, s: 0, q: lq(-0.4), scripted: true)
        }
    }

    // MARK: LAB: Sprach-Ripples am Mund

    /// Sprach-/Silben-/Schrei-Ripples entstehen exakt auf der gerenderten Mundmitte (alle Positionen) und folgen Kopf und
    /// Kopfgröße. `false` = Original-Ursprung (feste Spine-Lage s/q, liegt seitlich am Kopf), nur für die Port-Gegenproben
    /// gegen das Original (tools/portcheck, tools/positionscheck Teil 1). Maus-, Auftauch- und Reaktions-Ripples sind davon unberührt.
    var speechRipplesAtMouth = true

    // MARK: LAB: Umziehen per Weiterziehen (Saugnapf)

    /// Umziehen gibt es NUR mit gehaltener ⌥-Taste (links oder rechts, `applyInput(optionDown:)`). Ohne ⌥ lässt sich die Figur
    /// beliebig weit anfassen, dehnen und flitschen und löst sich nie vom Rand.
    /// Zugweg vom Greifpunkt (Welt-Einheiten), ab dem sich die Figur mit ⌥ löst: 1 Grund-Kopfradius ≈ 68 pt – bewusst (gut über
    /// Zittern und Klick-Toleranz von 8 pt, knapp über der vollen Dehnung bei 0,8 r), aber ohne langes Zerren. Ein kurzes
    /// Antippen oder Anfassen mit ⌥ löst nichts. Wird ⌥ erst während des Ziehens gedrückt, zählt der schon zurückgelegte Weg.
    static let moveThreshold = 1.0 * baseRadius
    /// Wie lange die Figur nach dem Einrasten (bzw. Zurückkehren) mindestens oben bleibt, wenn sonst nichts sie hält.
    static let arrivalHold = 1.3
    enum MoveEvent: Equatable { case none, started, released }
    /// true zwischen Lösen (Zug über `moveThreshold`) und Loslassen bzw. Abbruch (Esc).
    private(set) var moving = false
    private var moveEvent: MoveEvent = .none
    /// Nach einem Abbruch bei noch gedrückter Taste: kein neuer Griff, bis losgelassen wurde.
    private var gripSuppressed = false
    private var arrivalUntil = -99.0

    /// Liefert und löscht das letzte Umzieh-Ereignis (vom Overlay je Eingabe-Tick abgeholt).
    func takeMoveEvent() -> MoveEvent {
        let e = moveEvent
        moveEvent = .none
        return e
    }

    /// Umziehen abbrechen (Esc): Figur kommt an der alten Stelle wieder heraus, Position bleibt. true = war aktiv.
    @discardableResult
    func cancelMove() -> Bool {
        guard moving else { return false }
        moving = false
        moveEvent = .none
        gripSuppressed = true
        arrive(relocated: false)
        return true
    }

    /// Ankunft nach dem Umziehen (neue Stelle: frisch herauswachsen) oder nach Abbruch/Rückzug (alte Stelle).
    /// Kurzer Hochschnell-Impuls wie beim Auftauchen; hält die Figur `arrivalHold` Sekunden oben.
    func arrive(relocated: Bool) {
        if relocated {
            for i in 0..<nodes.count { nodes[i] = Node() }
            for i in 0..<ripples.count { ripples[i] = Ripple() }
            restartEmergence()
        }
        arrivalUntil = clockTime + BubbleSim.arrivalHold
        kick(0, -0.45, 0.75)
        kick(1, -0.30, 0.50)
        spawnRipple(0.65, s: 0, q: lq(-0.4), scripted: true)
        wake = max(wake, 0.6)
    }

    /// Muss der Symbol-Pass (Grübelkringel, Wut-Symbol, Funke, Fragezeichen) gezeichnet werden?
    var symbolsActive: Bool { thinkSymbol > 0.01 || anger > 0.3 || aha > 0.01 || confused > 0.01 }

    init() { layout(width: 640, height: 520) }

    // MARK: Geometrie-Helfer

    func toWorld(_ x: Double, _ y: Double) -> (x: Double, y: Double) { ((x / W * 2 - 1) * halfW, (0.5 - y / H) * (2 * halfH)) }

    /// Welt -> Fenster-Koordinaten (Punkte, Ursprung oben links).
    func toClient(_ x: Double, _ y: Double) -> (x: Double, y: Double) { ((x / halfW + 1) / 2 * W, (0.5 - y / (2 * halfH)) * H) }

    /// LAB: Vektor des Original-Rahmens (unten rechts) in den Bildraum der Position. Für `untenRechts` unverändert.
    @inline(__always) private func toScreen(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        if pose.identity { return (x, y) }
        return (pose.m00 * x + pose.m01 * y, pose.m10 * x + pose.m11 * y)
    }
    /// Umkehrung von toScreen (m ist orthogonal).
    @inline(__always) private func toLocal(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        if pose.identity { return (x, y) }
        return (pose.m00 * x + pose.m10 * y, pose.m01 * x + pose.m11 * y)
    }
    /// Seitliche Lage q (Anteil des Radius quer zur Wirbelsäule) aus dem Original-Rahmen in den Bildraum.
    @inline(__always) private func lq(_ q: Double) -> Double { pose.identity ? q : q * pose.det }

    private func spineRestAt(_ u: Double) -> (x: Double, y: Double) {
        let s = (u - 1) * r, ub = max(0, u - 0.75)
        let bend = r * spineCurve * (ub * ub * ub) / (1 + ub + 0.24 * ub * ub)
        return (head.x + dir.x * s - dir.y * bend, head.y + dir.y * s + dir.x * bend)
    }

    private func radiusAt(_ u: Double) -> Double { radiusAt(u, radius: r) }

    /// Körperradius bei `u` für einen Kopfradius `radius` (der laufende Wert `r` wächst mit der Wut).
    private func radiusAt(_ u: Double, radius: Double) -> Double {
        let decay = 1.42 + shape[0] * 0.45
        let headSq = (2 * u + 2 * u * u + 0.482 * u * u * u) * exp(-decay * u)
        let bs = smoothD(shape[2], shape[2] + 5.2, u)
        return radius * sqrt(max(0, headSq + shape[1] * shape[1] * bs))
    }

    private func spineAt(_ s: Double) -> (x: Double, y: Double, q: Double, z: Double) {
        let last = BubbleSim.spineCount - 1
        let u = clampD((s + r) / BubbleSim.spineStep, 0, Double(last))
        let i = Int(u.rounded(.down)), t = u - Double(i)
        @inline(__always) func n(_ k: Int) -> Node { nodes[min(last, max(0, k))] }
        @inline(__always) func cr(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
            0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (-a + 3 * b - 3 * c + d) * t * t * t)
        }
        let a = n(i - 1), b = n(i), c = n(i + 1), d = n(i + 2)
        return (cr(a.x, b.x, c.x, d.x), cr(a.y, b.y, c.y, d.y), cr(a.q, b.q, c.q, d.q), cr(a.z, b.z, c.z, d.z))
    }

    private func restFrameAt(_ s: Double) -> (u: Double, c: (x: Double, y: Double), side: (x: Double, y: Double)) {
        let u = max(0, s / r + 1), c = spineRestAt(u)
        let a = spineRestAt(max(0, u - 0.0025)), b = spineRestAt(u + 0.0025)
        var length = hypot(b.x - a.x, b.y - a.y)
        if length == 0 { length = 1 }
        return (u, c, (-(b.y - a.y) / length, (b.x - a.x) / length))
    }

    private func breathWidth(_ u: Double) -> Double {
        let t = clampD((u - 0.6) / 2.6, 0, 1)
        return breath * (0.014 + 0.031 * t * t * (3 - 2 * t))
    }

    private func centerAt(_ s: Double) -> (x: Double, y: Double) {
        let fr = restFrameAt(s), c = fr.c, n = spineAt(s), t = clampD((fr.u - 1.2) / 3.3, 0, 1), k = persp(n.z)
        return ((c.x + n.x) * k, (c.y + n.y + 0.032 * r * breath * (1 - t * t * (3 - 2 * t))) * k)
    }

    private func bellySpineDistance(index: Int, count: Int) -> Double {
        r * (count == 1 ? 0.86 : 0.58 + Double(index / 3) * 0.38)
    }

    /// Compact rows along the animated spine, clear of the face at the tip.
    func bellyAnchor(index: Int, count: Int) -> SIMD2<Double> {
        let columns = min(3, max(1, count))
        let row = index / columns
        let rowCount = min(columns, count - row * columns)
        let side = Double(index % columns) - Double(rowCount - 1) / 2
        let s = bellySpineDistance(index: index, count: count)
        let c = centerAt(s), normal = restFrameAt(s).side
        return SIMD2(c.x, c.y) + SIMD2(normal.x, normal.y) * (side * r * 0.43)
    }

    func bellyImpulse(strength: Double) {
        kick(1, -0.16 * strength, 0.45 * strength)
        spawnRipple(0.33 * strength, s: r * 0.85, q: 0, scripted: true)
    }

    func beginBellyGrip(index: Int, count: Int) {
        let s = bellySpineDistance(index: index, count: count), spine = spineAt(s)
        bellyPopTime = -Double.infinity
        bellyGrip = BellyGrip(s: s, origin: SIMD2(spine.x, spine.y))
        bellyImpulse(strength: 0.38)
    }

    func setBellyPull(_ offset: SIMD2<Double>) { bellyGrip?.offset = offset }

    private func bellyWeight(_ index: Int, at s: Double) -> Double {
        let e = (Double(index) * Self.spineStep - r - s) / (1.65 * r)
        return exp(-e * e)
    }

    func releaseBellyGrip(at point: SIMD2<Double>, plopped: Bool) {
        guard let grip = bellyGrip else { return }
        bellyGrip = nil
        let distance = hypot(grip.offset.x, grip.offset.y)
        guard distance > 0.02 * r else { return }
        let direction = grip.offset / distance, load = min(distance / (BellyPhysics.pullOutThresholdInRadii * r), 1)
        if plopped { bellyPopTime = clockTime }
        for i in nodes.indices {
            let w = bellyWeight(i, at: grip.s)
            // Absorb the outward velocity first, even when the threshold is crossed mid-swing.
            let outward = max(0, nodes[i].vx * direction.x + nodes[i].vy * direction.y)
            let recoil = outward + (plopped ? 15.0 : 3.5) * r * load * w
            nodes[i].vx -= direction.x * recoil
            nodes[i].vy -= direction.y * recoil
            nodes[i].vq += (plopped ? 5.2 : 1.0) * load * w
            nodes[i].vz += (plopped ? 14 : 4) * r * load * w
        }
        snapT = clockTime
        let slot = spawnRipple((plopped ? 1.45 : 0.48) * load, s: grip.s, q: 0)
        ripples[slot].x = point.x
        ripples[slot].y = point.y
        ripples[slot].kx = -direction.x
        ripples[slot].ky = -direction.y
        mood = .laechelnd
        phaseTime = 0
        joy = max(joy, load)
    }

    // A successful last-item drop can hide the panel mid-recoil. No simulation runs while hidden.
    func discardHiddenBellyRecoil() {
        bellyPopTime = -Double.infinity
        for i in nodes.indices { nodes[i] = Node() }
        for i in ripples.indices { ripples[i] = Ripple() }
        joy = 0
        snapT = -99
    }

    /// Slot-Auswahl wie `f.ripples.reduce((a, b) => (b.amp === 0 || b.t0 < a.t0) && a.amp !== 0 ? b : a)`
    private func rippleSlot() -> Int {
        var slot = 0
        for b in 1..<ripples.count {
            if (ripples[b].amp == 0 || ripples[b].t0 < ripples[slot].t0) && ripples[slot].amp != 0 { slot = b }
        }
        return slot
    }

    /// Rückgabe (LAB): belegter Slot. `scripted` (LAB): Ripple aus Auftauchen/Sprechen/Reaktion, nicht vom Zeiger. An den
    /// Kantenmitten oben/unten liegt es dann mittig auf der Achse und stößt nicht seitlich (die Breiten-Welle vq bleibt).
    @discardableResult
    private func spawnRipple(_ amount: Double, s: Double? = nil, q: Double? = nil, scripted: Bool = false) -> Int {
        let s = s ?? contactS
        let centered = scripted && pose.axial
        let q = centered ? 0 : (q ?? contactQ)
        let frame = restFrameAt(s), rr = radiusAt(frame.u) * q
        let slot = rippleSlot()
        // Kantenmitten oben/unten: Zeiger-Ripple stößt stetig zur angetippten Seite (Mitte = kein Seitenstoß, ab |q| 0,14 voll).
        let sg = centered ? 0 : (pose.axial ? clampD(q / 0.14, -1, 1) : signD(q != 0 ? q : latSide))
        ripples[slot] = Ripple(
            x: frame.c.x + frame.side.x * rr,
            y: frame.c.y + frame.side.y * rr,
            t0: clockTime,
            amp: RIPPLE_AMP * amount,
            s: s,
            kx: -frame.side.x * sg,
            ky: -frame.side.y * sg,
            kicked: 0
        )
        return slot
    }

    /// LAB: Mundmitte im Mal-Raum (Kopfradien relativ zur Kopfmitte; Welt = head + r * Wert), mit denselben Formeln und
    /// Uniform-Werten wie `faceMask` in Shaders.metal: Mund-Höhe mY je Mimik, Plapper-Absenkung, Schrei-Absenkung, Blick-Versatz
    /// (gaze * 0,38), Grübel-Versatz, Gesichts-Versatz faceOff und Kopfneigung tilt. Gilt für alle Positionen (faceOff/tilt
    /// sind schon im Bildraum der Position). Die Sonderformen „Hmm“/„Hä?“ verschieben zusätzlich – sie kommen beim Sprechen
    /// nicht vor (Nachdenken/Reaktion schließen Sprach-Ripples aus).
    var mouthPaint: (x: Double, y: Double) {
        let wShock = face[0], wSmile = face[1], wSleepy = face[2]
        let wSleep = max(0, 1 - wShock - wSmile - wSleepy)
        let awake = clampD(1 - wSleep, 0, 1)
        let awakeMouth = smoothD(0.04, 0.20, awake)
        let talkV = clampD(talk, 0, 1) * awakeMouth
        let thinkV = clampD(think, 0, 1) * awake
        let scream = smoothD(0.10, 0.55, clampD(anger, 0, 1) * awake)
        var mY = -0.172 * wShock - 0.155 * wSmile - 0.158 * wSleepy - 0.158 * wSleep - 0.012 * talkV
        if scream > 0.001 { mY -= 0.040 * scream }
        let gx = clampD(expr[0], -0.048, 0.048) * awake, gy = clampD(expr[1], -0.048, 0.048) * awake
        let mx = gx * 0.38 + 0.030 * thinkV, my = gy * 0.38 + 0.004 * thinkV + mY
        // Shader: p' = R(-tilt) (paint - faceOff); Mund bei p' = (mx, my)  ->  paint = faceOff + R(tilt) (mx, my)
        let c = cos(tilt), sn = sin(tilt)
        return (faceOff.x + mx * c - my * sn, faceOff.y + mx * sn + my * c)
    }

    /// LAB: Sprach-Ripple. Mit `speechRipplesAtMouth` liegt der sichtbare Wellen-Ursprung exakt auf der Mundmitte und folgt
    /// Kopf und Kopfgröße. Die Physik-Anregung (Spine-Lage s, Stoßrichtung, Zeitpunkt, Slot) bleibt exakt wie im Original:
    /// so ändern sich Kopf-Wabern, Symbol-Lagen und alle übrigen Uniforms nicht (bitgleich, siehe tools/mundwellencheck).
    private func spawnSpeechRipple(_ amount: Double, s: Double, q: Double) {
        let i = spawnRipple(amount, s: s, q: q, scripted: true)
        guard speechRipplesAtMouth else { return }
        let mp = mouthPaint
        ripples[i].mouth = true
        ripples[i].px = mp.x
        ripples[i].py = mp.y
        ripples[i].x = head.x + mp.x * r
        ripples[i].y = head.y + mp.y * r
    }

    /// LAB: aktueller Ursprung (Welt) eines aktiven Ripple-Slots, wie er an den Shader geht (Prüfwerkzeuge).
    func rippleOrigin(_ i: Int) -> (x: Double, y: Double, age: Double, amp: Double, mouth: Bool)? {
        guard i >= 0, i < ripples.count, ripples[i].amp != 0 else { return nil }
        let R = ripples[i]
        let o = R.mouth ? (head.x + R.px * r, head.y + R.py * r) : (R.x, R.y)
        return (o.0, o.1, clockTime - R.t0, R.amp, R.mouth)
    }

    /// `dx`/`dy` im Original-Rahmen (siehe toLocal); der Stoß wird in den Bildraum der Position übertragen.
    /// LAB Kantenmitten oben/unten: der feste Grundstoß der Eck-Pose (side * 0,8; -0,65) wirkt nur entlang der Achse, die
    /// Zeiger-Bewegung bleibt 2D. `lateral` ersetzt den Seitenanteil ganz (Klick: weg von der angeklickten Seite).
    private func excite(_ dx: Double, _ dy: Double, _ amount: Double, lateral: Double? = nil) {
        var kick = toScreen(clampD(dx * 9, -3.5, 3.5) + side * 0.8, clampD(dy * 9, -3.5, 3.5) - 0.65)
        if pose.axial {
            if let l = lateral { kick.x = l } else { kick.x -= toScreen(side * 0.8, -0.65).x }
        }
        for i in 0..<nodes.count {
            let s = Double(i) * BubbleSim.spineStep - r
            let e = (s - contactS) / 0.85, w = exp(-(e * e))
            nodes[i].vx += kick.x * amount * w
            nodes[i].vy += kick.y * amount * w
            nodes[i].vq += 1.15 * amount * w
        }
        wake = max(wake, amount)
    }

    private func contactAt(_ x: Double, _ y: Double) {
        var best = Double.infinity
        var s = -r
        while s < 12 * r {
            let frame = restFrameAt(s), c = centerAt(s)
            let d = (c.x - x) * (c.x - x) + (c.y - y) * (c.y - y)
            if d < best {
                let sn = spineAt(s), width = 1 + sn.q + breathWidth(frame.u)
                let radius = radiusAt(frame.u) * width * persp(sn.z)
                best = d
                contactS = s
                contactQ = clampD(((x - c.x) * frame.side.x + (y - c.y) * frame.side.y) / max(0.01, radius), -1, 1)
            }
            s += 0.04
        }
    }

    private func checkBodyHit(_ x: Double, _ y: Double) -> Bool {
        if showAmount < 0.15 || !ptr.inside { return false }
        return bodyContains(x, y)
    }

    /// LAB Kontextmenü: Trifft ein Punkt in Client-Koordinaten (Pixel der MTKView, y nach unten) die sichtbare Figur?
    /// Gleiche Hitbox wie das Greifen, ändert aber keinerlei Zustand (kein Zeiger, kein Griff, kein Umziehen).
    func hitsBody(clientX: Double, clientY: Double) -> Bool {
        guard showAmount >= 0.15, clientX >= -60, clientX <= W + 60, clientY >= -60, clientY <= H + 60 else { return false }
        let p = toWorld(clientX, clientY)
        return bodyContains(p.x, p.y)
    }

    private func bodyContains(_ x: Double, _ y: Double) -> Bool {
        var s = -r
        while s < 10 * r {
            let frame = restFrameAt(s), c = centerAt(s)
            let sn = spineAt(s), width = 1 + sn.q + breathWidth(frame.u)
            let radius = radiusAt(frame.u) * width * persp(sn.z)
            if hypot(c.x - x, c.y - y) < radius * 1.05 { return true }
            s += 0.14
        }
        return false
    }

    /// Kopfposition entlang der Eck-Diagonale für jedes showAmount (0 = verborgen, 1 = ganz oben).
    private func updateRestPose(force: Bool = false) {
        let s = showAmount
        let key = (anger: anger, whisper: whisper)
        let exprChanged = key.anger != restPoseKey.anger || key.whisper != restPoseKey.whisper
        if !force && !exprChanged && abs(s - lastRestPoseShow) < 0.0004 && !restNodes.isEmpty { return }
        lastRestPoseShow = s
        restPoseKey = key
        head = restHead(show: s, anger: anger, whisper: whisper)
        restNodes = (0..<BubbleSim.spineCount).map { spineRestAt(Double($0) * BubbleSim.spineStep / r) }
    }

    /// Ruhelage der Kopfmitte (Welt) für ein `showAmount` (0 = verborgen, 1 = ganz oben) samt Ausdruck.
    private func restHead(show s: Double, anger: Double, whisper: Double) -> (x: Double, y: Double) {
        // LAB: Wut drängt die Figur aus der Ecke Richtung Bildmitte und nach oben, Flüstern beugt sie leicht vor.
        // Ohne Wut/Flüstern exakt die Original-Pose.
        if pose.identity {
            let hiddenX = halfW + 0.65, hiddenY = -4.25
            let activeX = halfW - 0.92 - 0.62 * anger - 0.22 * whisper, activeY = -1.56 + 0.30 * anger - 0.10 * whisper
            return (hiddenX + (activeX - hiddenX) * s, hiddenY + (activeY - hiddenY) * s)
        }
        // LAB: dieselbe Bahn relativ zum Ankerpunkt der gewählten Kante/Ecke: Basis klebt an der Kante, der Kopf wächst
        // bzw. hängt Richtung Bildmitte heraus; Wut drängt weiter zur Bildmitte.
        let p = pose, ax = Double(p.position.edgeX) * halfW, ay = Double(p.position.edgeY) * halfH
        let hiddenX = ax + p.hiddenOff.x, hiddenY = ay + p.hiddenOff.y
        let activeX = ax + p.activeOff.x + p.angerOff.x * anger + p.whisperOff.x * whisper
        let activeY = ay + p.activeOff.y + p.angerOff.y * anger + p.whisperOff.y * whisper
        return (hiddenX + (activeX - hiddenX) * s, hiddenY + (activeY - hiddenY) * s)
    }

    /// Kopf der voll aufgetauchten, ruhigen Figur (Zielpose: `showAmount` 1, ohne Wut, Flüstern, Atmung und Auslenkung) als
    /// Mitte und sichtbarer Radius in Fenster-Punkten (Ursprung oben links). Unabhängig davon, wie weit die Figur gerade
    /// aufgetaucht ist: daran richtet sich alles aus, was neben dem Kopf stehen bleibt, während die Figur noch auftaucht.
    var surfacedHeadClient: (x: Double, y: Double, radius: Double) {
        let h = restHead(show: 1, anger: 0, whisper: 0), r0 = BubbleSim.baseRadius
        // Kopfmitte auf der Ruhe-Wirbelsäule bei u = 1 (wie `spineRestAt`) und Kopfradius dort (wie `radiusAt`).
        let ub = 0.25, bend = r0 * spineCurve * (ub * ub * ub) / (1 + ub + 0.24 * ub * ub)
        let c = toClient(h.x - dir.y * bend, h.y + dir.x * bend)
        return (c.x, c.y, radiusAt(1, radius: r0) * H / max(2 * halfH, 1e-6))
    }

    func layout(width: Double, height: Double) {
        W = max(1, width)
        H = max(1, height)
        if pose.identity {
            halfW = 3 * W / H          // Original: Weltmaß an der Panelhöhe
            halfH = 3
        } else {
            // LAB: gleicher Maßstab wie das 520 pt hohe Original-Panel, auch in größeren Panels.
            let reference = BubbleSim.referenceHeight * figureScale
            halfW = 3 * W / reference
            halfH = 3 * H / reference
        }
        updateRestPose(force: true)
    }

    // MARK: Greifen (startGrip / endGrip)

    private func startGrip(_ clientX: Double, _ clientY: Double, nowMs: Double) {
        let p = toWorld(clientX, clientY)
        ptr.x = p.x; ptr.y = p.y
        ptr.down = true
        ptr.downTime = nowMs
        ptr.downClientX = clientX
        ptr.downClientY = clientY
        ptr.maxMovePx = 0
        ptr.downWorldX = ptr.x
        ptr.downWorldY = ptr.y
        contactAt(ptr.x, ptr.y)
        let sp0 = spineAt(contactS)
        ptr.downSpineX = sp0.x
        ptr.downSpineY = sp0.y
        wake = max(wake, 0.35)
    }

    /// Seitenvektor des Ruherahmens (Bildraum) im Original-Rahmen; bei gespiegelten Positionen kehrt die Seitenlage um.
    private func lateralLocal(_ v: (x: Double, y: Double)) -> (x: Double, y: Double) {
        if pose.identity { return v }
        let l = toLocal(v.x, v.y)
        return (l.x * pose.det, l.y * pose.det)
    }

    private func endGrip(nowMs: Double) {
        if !ptr.down { return }
        let wasShortClick = (nowMs - ptr.downTime < 220) && (ptr.maxMovePx < 8)
        if wasShortClick {
            contactAt(ptr.x, ptr.y)
            // LAB: im Original-Rahmen rechnen (Seitenvektor und Lage q zurückgedreht), excite überträgt in den Bildraum.
            let fr = restFrameAt(contactS), fs = lateralLocal(fr.side), cq = lq(contactQ)
            // LAB Kantenmitten oben/unten: ein Klick auf die Mitte schubst nicht einseitig; seitlich weg von der angeklickten Seite.
            let pushLat = abs(cq) > 0.14 ? -signD(cq) : (pose.axial ? 0 : side)
            let bellyTap = smoothD(0.6 * r, 2.6 * r, contactS)
            let ix = fs.x * pushLat * 0.065 + side * 0.025, iy = fs.y * pushLat * 0.045 + (-0.085 + 0.145 * bellyTap)
            let latScreen = abs(contactQ) > 0.14 ? -signD(contactQ) * fr.side.x * 0.065 * 9 : 0.0
            let alreadyAwake = clickedWhileAwake && (mood == .erschreckt || mood == .laechelnd)
            clickedWhileAwake = true
            if alreadyAwake {
                mood = .laechelnd; phaseTime = 0; joy = 1.0
                excite(ix * 1.15, abs(iy) * 0.9 + 0.05, 1.05, lateral: pose.axial ? latScreen * 1.15 : nil)
            } else {
                mood = .erschreckt; phaseTime = 0
                excite(ix, iy, 1.0, lateral: pose.axial ? latScreen : nil)
            }
            spawnRipple(1)
        } else {
            let pull = hypot(ptr.x - ptr.downWorldX, ptr.y - ptr.downWorldY)
            snapT = clockTime
            if pull > 0.06 * r {
                let ratio = min(1, pull / r)
                for i in 0..<nodes.count {
                    let e = (Double(i) * BubbleSim.spineStep - r - contactS) / 0.95, w = exp(-(e * e))
                    nodes[i].vq += 1.95 * ratio * w
                }
                if ratio > 0.28 {
                    spawnRipple(0.46 * ratio)
                    mood = .laechelnd
                    phaseTime = 0
                    joy = max(joy, min(1, 0.55 + 0.65 * ratio))
                }
                if ratio > 0.12 {
                    let amp = Z_FLING * pow(ratio, 1.15)
                    for i in 0..<nodes.count {
                        let s = Double(i) * BubbleSim.spineStep - r
                        let e1 = (s - contactS) / 1.3, e2 = s / 1.9
                        let w = max(exp(-(e1 * e1)), exp(-(e2 * e2))) * (i >= 6 ? 0.5 : 1)
                        nodes[i].vz += amp * w
                    }
                }
                wake = max(wake, 0.65)
            }
        }
        ptr.down = false
    }

    // MARK: Eingabe (window.updateState)

    /// LAB: Geschwindigkeitsstoß an Knoten i, angegeben im Original-Rahmen (x Richtung Bildmitte, y aus der Ecke heraus).
    /// Für `untenRechts` exakt `vx += x; vy += y` (a - b ist in IEEE identisch mit a + (-b)).
    /// LAB Kantenmitten oben/unten: nur der Anteil entlang der senkrechten Achse (`keepLateral` = gewollt seitlich, „Hä?“).
    @inline(__always) private func kick(_ i: Int, _ x: Double, _ y: Double, keepLateral: Bool = false) {
        var v = toScreen(x, y)
        if pose.axial && !keepLateral { v.x = 0 }
        if v.x != 0 { nodes[i].vx += v.x }   // wie im Original: eine 0-Komponente wird gar nicht addiert
        if v.y != 0 { nodes[i].vy += v.y }
    }

    /// Setzt den Antrieb sofort (ohne auf den nächsten Eingabe-Tick zu warten). Die steigende Flanke gibt wie im
    /// Original den "Hochschnellen"-Impuls (`newRec && !isRecordingActive`).
    func setDrive(_ newDrive: Drive) {
        // LAB: ein neuer Antrieb (z. B. neues Diktat) bricht eine laufende Abschluss-Reaktion sofort ab.
        if newDrive == .speaking || newDrive == .thinking { cancelReaction() }
        if newDrive == .speaking { cancelMicWarning() }   // neues Diktat bricht die Mikrofon-Warnung sofort ab
        if newDrive != .none && drive == .none {
            kick(0, -0.45, 0.75)
            kick(1, -0.30, 0.50)
            spawnRipple(0.65, s: 0, q: lq(-0.4), scripted: true)
        }
        if newDrive == .thinking || newDrive == .holding {
            // LAB: Beim Nachdenken sofort kein Sprech-Lip-Sync mehr (auch nicht die 0,48-s-Nachlaufzeit des Originals).
            // Beim direkten Abtauchen (.none) bleibt der Nachlauf wie im Original erhalten.
            voice.level = 0
            voice.syllable = 0
            voice.speaking = false
        }
        fastBellyDive = drive == .holding && newDrive == .none
        if newDrive == .none { spaceDucking = false; spacePopping = false }
        drive = newDrive
    }

    /// LAB: Startet die kurze Abschluss-Reaktion ("Aha!"-Nicken bzw. "Hä?"-Blick). Ändert nichts am Antrieb;
    /// die Figur bleibt nur für die Dauer der Reaktion oben und taucht danach ab.
    func startReaction(_ r: Reaction) {
        guard showAmount > 0.05 || drive != .none else { return }
        reaction = r
        reactionT0 = clockTime
        reactionStage = 0
        if r == .aha {
            // Nicken: erst nach unten Richtung Körper, der Rückstoß nach oben folgt in physics().
            kick(0, 0.22, -0.95)
            kick(1, 0.12, -0.55)
            joy = 1.0
            spawnRipple(0.55, s: 0, q: lq(-0.4), scripted: true)
        } else {
            // Stutzen: kurzer seitlicher Ruck, Kopf kippt (gewollt seitlich, auch an den Kantenmitten).
            kick(0, 0.55, 0.25, keepLateral: true)
            kick(1, 0.25, 0, keepLateral: true)
            spawnRipple(0.40, s: 0.1, q: lq(0.4))
        }
    }

    /// LAB: Reaktion erzwungen beenden (neues Diktat, Abtauchen ohne Animation): Gewichte sofort auf 0,
    /// damit schon der erste Frame danach weder Funke noch Fragezeichen noch "Hä?"-Mimik zeigt.
    func cancelReaction() {
        endReaction()
        aha = 0
        confused = 0
    }

    /// Reguläres Ende nach Ablauf der Dauer: Gewichte klingen in physics() kurz aus.
    private func endReaction() {
        reaction = nil
        reactionStage = 0
    }

    /// Fortschritt der laufenden Reaktion 0..1 (0 ohne Reaktion).
    private var reactionProgress: Double {
        guard let r = reaction else { return 0 }
        let d = r == .aha ? BubbleSim.ahaDuration : BubbleSim.confusedDuration
        return clampD((clockTime - reactionT0) / d, 0, 1)
    }

    /// Port von `window.updateState`. `mouse` in Fenster-Koordinaten (Ursprung oben links, Punkte).
    /// Rückgabe wie im Original: true, wenn das Fenster Mausereignisse annehmen soll (Zeiger über Körper oder Griff aktiv).
    /// LAB: `anger`/`whisper` (0..1, aus AudioCapture) sind neu und haben Default 0 – ohne sie verhält sich alles wie im Original.
    /// LAB Umziehen: `optionDown` = ⌥ gerade gehalten (links oder rechts). Nur dann löst ein Zug über `moveThreshold` die Figur;
    /// danach entscheidet allein die Maustaste über das Absetzen (⌥ darf vorher losgelassen werden).
    @discardableResult
    func applyInput(level rawLevel: Double, syllable rawSyllable: Double, pitchTilt: Double,
                    anger rawAnger: Double = 0, whisper rawWhisper: Double = 0,
                    mouse: (x: Double, y: Double)?, mouseDown: Bool, optionDown: Bool = false, calmHover: Bool = false, nowMs: Double) -> Bool {
        // 1. Stimme (nur während der Aufnahme)
        let rec = drive == .speaking
        let lvl = rec ? clampD(rawLevel.isFinite ? rawLevel : 0, 0, 1) : 0
        let syl = rec ? clampD(rawSyllable.isFinite ? rawSyllable : 0, 0, 1) : 0
        angerIn = rec ? clampD(rawAnger.isFinite ? rawAnger : 0, 0, 1) : 0
        whisperIn = rec ? clampD(rawWhisper.isFinite ? rawWhisper : 0, 0, 1) : 0
        // LAB: Schrei-Spitzen geben kräftigere Ripples und einen Kopfstoß nach vorn/oben.
        if angerIn > 0.55 && syl > 0.55 && !ptr.down && clockTime - lastAngerPeak > 0.30 {
            lastAngerPeak = clockTime
            let k = angerIn * syl
            kick(0, -(0.30 * k), 0.55 * k); nodes[0].vq += 0.35 * k
            kick(1, -(0.18 * k), 0.30 * k)
            spawnSpeechRipple(0.85 + 0.75 * k, s: 0.1, q: lq(-0.45))
        }
        let wasSpeaking = voice.speaking
        if lvl > 0.045 {
            voice.speaking = true
            voice.silenceTime = 0
            if !wasSpeaking && !ptr.down {
                kick(0, -0.40, 0.55)
                kick(1, -0.25, 0.40)
                spawnSpeechRipple(0.48, s: 0, q: lq(-0.4))
            }
            if !ptr.down && clockTime - voice.lastImpulseTime > 0.11 && syl > 0.18 {
                voice.lastImpulseTime = clockTime
                let dirSign = sin(clockTime * 9.5) > 0 ? 1.0 : -1.0
                kick(0, (-0.22 + 0.18 * dirSign + 0.20 * pitchTilt) * syl, 0.32 * syl)
                // LAB Kantenmitten oben/unten: das Hin-und-her-Wackeln bleibt, symmetrisch um die Mitte (ohne Seiten-Grundzug).
                if pose.axial { let w = pose.m00 * 0.18 * dirSign * syl; if w != 0 { nodes[0].vx += w } }
                nodes[0].vq += 0.28 * syl
                if syl > 0.62 { spawnSpeechRipple(0.28 * syl, s: 0.2, q: lq(-0.5)) }
            }
        }
        voice.level = lvl
        voice.syllable = syl

        // 2. Maus & elastisches Ziehen
        if let m = mouse {
            let clientX = m.x, clientY = m.y
            let p = toWorld(clientX, clientY)
            let dx = ptr.inside ? (p.x - ptr.x) : 0
            let dy = ptr.inside ? (p.y - ptr.y) : 0
            let speed = hypot(dx, dy)
            if speed > 0.001 { ptr.lastMoveTime = clockTime }
            if ptr.down {
                ptr.maxMovePx = max(ptr.maxMovePx, hypot(clientX - ptr.downClientX, clientY - ptr.downClientY))
            }
            ptr.x = p.x
            ptr.y = p.y
            ptr.inside = (clientX >= -60 && clientX <= W + 60 && clientY >= -60 && clientY <= H + 60)

            let wasOver = ptr.overBody
            let isOver = checkBodyHit(p.x, p.y)
            ptr.overBody = isOver

            if mouseDown && !ptr.down && isOver && !moving && !gripSuppressed {
                startGrip(clientX, clientY, nowMs: nowMs)
            } else if !mouseDown && ptr.down {
                endGrip(nowMs: nowMs)
            }
            // LAB: Umziehen. Loslassen beendet es (das Overlay rastet an der Zielstelle ein); mit gehaltener ⌥-Taste über die
            // Zuggrenze gezogen löst sich die Figur ("Plopp" wie ein kräftiges Loslassen) und taucht bis zum Einrasten ab.
            // Ohne ⌥ bleibt jedes Ziehen elastisch, egal wie weit.
            if !mouseDown {
                gripSuppressed = false
                if moving { moving = false; moveEvent = .released }
            } else if ptr.down && optionDown && hypot(ptr.x - ptr.downWorldX, ptr.y - ptr.downWorldY) > BubbleSim.moveThreshold {
                endGrip(nowMs: nowMs)
                moving = true
                moveEvent = .started
            }

            if !ptr.down && isOver && !moving && !calmHover {
                contactAt(p.x, p.y)
                let entry = !wasOver
                if entry || speed > 0.003 {
                    let ld = toLocal(dx, dy)
                    excite(ld.x, ld.y, min(0.55, (entry ? 0.30 : 0) + speed * 1.5))
                    if entry { spawnRipple(0.55, s: contactS, q: contactQ) }
                    if !entry && speed > 0.028 && (mood == .erschreckt || mood == .laechelnd) {
                        strokeAcc = min(1.4, strokeAcc + speed * 1.8)
                        if strokeAcc > 0.72 {
                            mood = .laechelnd
                            phaseTime = 0
                            joy = max(joy, 0.92)
                        }
                    }
                }
            }
        }
        return ptr.overBody || ptr.down || moving
    }

    // MARK: Uhr & Lebenszyklus

    func advanceClock(by dt: Double) { clockTime += max(0, dt) }

    /// LAB: Zeiger-Zustand verwerfen, wenn das Overlay verschwindet (im verborgenen Zustand gibt es kein Hit-Testing).
    func resetPointer() {
        ptr.inside = false
        ptr.overBody = false
        ptr.down = false
        moving = false
        moveEvent = .none
        gripSuppressed = false
    }

    /// LAB: Nach einem Positionswechsel im sichtbaren Zustand an der neuen Kante/Ecke neu herauswachsen lassen.
    func restartEmergence() {
        showAmount = 0
        showVel = 0
        spacePopping = false
        updateRestPose(force: true)
    }

    /// LAB: Sofort abtauchen ohne Animation (Ruhezustand des Rechners, Bildschirm entfernt, Renderer-Fehler).
    func forceHidden() {
        drive = .none
        voice.level = 0; voice.syllable = 0; voice.speaking = false
        resetPointer()
        arrivalUntil = -99
        cancelMicWarning()
        showAmount = 0
        showVel = 0
        spaceDucking = false
        spacePopping = false
        resetExpression()
    }

    /// LAB: Ausdrucks-Zustand zurücksetzen (nach dem Abtauchen; das nächste Auftauchen beginnt neutral).
    private func resetExpression() {
        if fastBellyDive { discardHiddenBellyRecoil() }
        fastBellyDive = false
        standby = 0
        cancelReaction()
        anger = 0; whisper = 0; aha = 0; confused = 0; thinkSymbol = 0
        angerIn = 0; whisperIn = 0
        if r != BubbleSim.baseRadius {
            r = BubbleSim.baseRadius
            updateRestPose(force: true)
        }
    }

    // MARK: Physik (physics(dt))

    /// Rückgabe true = vollständig abgetaucht und zur Ruhe gekommen (Original: früher `return` in physics()).
    func physics(_ dt: Double) -> Bool {
        if voice.level <= 0.045 {
            voice.silenceTime += dt
            if voice.silenceTime > 0.48 { voice.speaking = false }
        }
        voice.talkPhase += dt * (11.5 + 8.0 * voice.syllable)
        strokeAcc = max(0, strokeAcc - dt * 1.1)

        // Feder-Dämpfer für showAmount. LAB: Ruheziel ist IMMER 0.0 (kein 0.55-"cozy idle", kein Schalter).
        let popUp = shouldPopUp
        let targetShow = popUp ? 1.0 : 0.0
        if spaceDucking {
            // LAB Space-Duck: kritisch gedämpft (exakt integriert wie fastBellyDive), unten gehalten. Danach läuft die übrige
            // Physik normal weiter (Stimme, Ripples, Mimik), nur unsichtbar: kein resetExpression, kein Abtauch-Ende.
            let rate = BubbleSim.spaceDuckRate, decay = exp(-rate * dt)
            let slope = showVel + rate * showAmount
            showAmount = (showAmount + slope * dt) * decay
            showVel = (showVel - rate * slope * dt) * decay
            if showAmount <= 0.005 { showAmount = 0; showVel = 0 }
        } else if spacePopping && popUp {
            let showForce = BubbleSim.spacePopStiffness * (1 - showAmount) - BubbleSim.spacePopDamping * showVel
            showVel += showForce * dt
            showAmount = clampD(showAmount + showVel * dt, -0.05, 1.18)
            if abs(1 - showAmount) < 0.01 && abs(showVel) < 0.1 { spacePopping = false }
        } else if fastBellyDive && !popUp {
            // Critically damped spring, integrated exactly across variable display-link intervals.
            let rate = 23.0, decay = exp(-rate * dt)
            let slope = showVel + rate * showAmount
            showAmount = (showAmount + slope * dt) * decay
            showVel = (showVel - rate * slope * dt) * decay
        } else {
            let showForce = 28.0 * (targetShow - showAmount) - 7.8 * showVel
            showVel += showForce * dt
            showAmount = clampD(showAmount + showVel * dt, -0.05, 1.18)
        }
        if !popUp { spacePopping = false }
        if showAmount <= 0.005 && !popUp && !spaceDucking {
            showAmount = 0
            showVel = 0
            resetExpression()
            return true
        }

        // LAB: Ausdrucks-Gewichte (vor der Pose, weil Wut Größe und Position ändert).
        updateExpression(dt)
        updateRestPose()

        let count = BubbleSim.spineCount, step0 = BubbleSim.spineStep
        let sub = max(1, Int((dt / 0.0084).rounded(.up))), step = dt / Double(sub)
        for ri in 0..<ripples.count {
            if ripples[ri].amp == 0 { continue }
            let age = clockTime - ripples[ri].t0
            if age > RIPPLE_LIFE { ripples[ri].amp = 0; continue }
            let a = ripples[ri].amp / RIPPLE_AMP
            for i in 0..<count {
                let bit = UInt32(1) << UInt32(i), d = abs(Double(i) * step0 - r - ripples[ri].s)
                if (ripples[ri].kicked & bit) != 0 || d > age * RIPPLE_C { continue }
                ripples[ri].kicked |= bit
                let k = a * exp(-d * 0.28) * (i >= 5 ? 0.62 : 1)
                nodes[i].vx += ripples[ri].kx * 1.28 * k
                nodes[i].vy += ripples[ri].ky * 1.28 * k
                nodes[i].vq += 1.02 * k * cos(d * 1.40)
            }
        }

        let perk = voice.speaking && !ptr.down
        var perkX = perk ? -0.10 : 0.0
        var perkY = perk ? 0.14 : 0.0
        // LAB: Grübeln = langsames, suchendes Wiegen des Kopfes (ohne think exakt 0).
        if think > 0 {
            perkX += think * (0.075 * sin(clockTime * 0.78) - 0.03)
            perkY += think * (-0.05 + 0.025 * sin(clockTime * 0.55 + 1.1))
        }
        // LAB: Aufrichten/Wiegen gilt im Original-Rahmen (Richtung Bildmitte, aus der Kante heraus).
        if !pose.identity { (perkX, perkY) = toScreen(perkX, perkY) }
        // LAB Kantenmitten oben/unten: Aufrichten nur entlang der Achse, das Grübel-Wiegen pendelt symmetrisch um die Mitte.
        if pose.axial { perkX = think > 0 ? pose.m00 * think * 0.075 * sin(clockTime * 0.78) : 0 }
        // LAB: Vorbeugen (Flüstern) und Kopfhöhe (Wut) als zusätzliche z-Lage des Kopfes; Körperbreite bläht sich bei Wut.
        let zLift = 1.75 * anger + 1.10 * whisper
        let qBloat = 0.085 * anger
        let tremor = anger * (anger > 0.02 ? 1.0 : 0.0)

        var lam = [Double](repeating: 1, count: count)
        let isGrab = ptr.down || bellyGrip != nil
        let gripS = bellyGrip?.s ?? contactS
        let rawX = bellyGrip?.offset.x ?? (ptr.x - ptr.downWorldX)
        let rawY = bellyGrip?.offset.y ?? (ptr.y - ptr.downWorldY)
        let reach = (bellyGrip == nil ? REACH : 1.60) * r, push = REACH_PUSH * r
        let spring = bellyGrip == nil ? GRIP_K : 760
        let incoming = !isGrab && !moving ? incomingDragPoint : nil
        let invitation = incoming.map { point -> SIMD2<Double> in
            let delta = point - SIMD2(head.x, head.y)
            let d = hypot(delta.x, delta.y)
            return delta * (0.49 * r * tanh(d / r) / max(1e-9, d))
        }
        let rebound = 1 - smoothD(1.0, 1.65, clockTime - bellyPopTime)
        for si in 0..<sub {
            let spNow = isGrab ? spineAt(gripS) : (x: 0.0, y: 0.0, q: 0.0, z: 0.0)
            var tx = 0.0, ty = 0.0
            if isGrab {
                var px = rawX, py = rawY
                let ax = px * dir.x + py * dir.y
                if ax > 0 {
                    let lim = push * tanh(ax / push)
                    px += (lim - ax) * dir.x
                    py += (lim - ax) * dir.y
                }
                let pl = hypot(px, py), k = pl > 1e-6 ? reach * tanh(pl / reach) / pl : 1
                tx = px * k
                ty = py * k
            }
            let dragX = isGrab ? tx - (spNow.x - (bellyGrip?.origin.x ?? ptr.downSpineX)) : 0
            let dragY = isGrab ? ty - (spNow.y - (bellyGrip?.origin.y ?? ptr.downSpineY)) : 0
            let pullNow = isGrab ? hypot(rawX, rawY) : 0
            let pullRatio = bellyGrip != nil ? clampD(pullNow / (BellyPhysics.pullOutThresholdInRadii * r), 0, 1) :
                (isGrab ? clampD((pullNow - 0.02 * r) / (0.85 * r), 0, 1) : 0)
            // Small transverse vibration only in the last part of a file pull.
            let vibration: SIMD2<Double>
            if bellyGrip != nil && pullRatio > 0.72 {
                let t = clockTime - dt + Double(si + 1) * step
                let omega = 2 * Double.pi * 12
                let amplitude = 0.014 * r * ((pullRatio - 0.72) / 0.28)
                vibration = SIMD2(-rawY, rawX) / pullNow * (amplitude * omega * omega * sin(omega * t))
            } else { vibration = .zero }
            let zLean = isGrab ? -Z_LEAN * r * pullRatio : 0
            let zErr = isGrab ? zLean - spNow.z : 0

            let sinceSnap = clockTime - snapT
            let extraDamp = SNAP_DAMP * smoothD(0.5, 0.75, sinceSnap) * (1 - smoothD(2, 3.2, sinceSnap))
                          + CALM_DAMP * clampD((calmT - clockTime) / CALM_TIME, 0, 1)
            let hard = 1 / ((HARDEN * r) * (HARDEN * r))

            for i in 0..<count {
                if i == count - 1 { lam[i] = 1; continue }
                let R0 = restNodes[i], R1 = restNodes[i + 1], m = nodes[i + 1], n = nodes[i]
                let rx = R1.x - R0.x, ry = R1.y - R0.y
                var base = hypot(rx, ry)
                if base == 0 { base = 1 }
                lam[i] = hypot(rx + m.x - n.x, ry + m.y - n.y) / base
            }

            // Wie im Original (forEach in Reihenfolge, Nachbarn teils schon aktualisiert): Geschwindigkeiten in-place.
            for i in 0..<count {
                let n = nodes[i]
                let a = nodes[max(0, i - 1)], b = nodes[min(count - 1, i + 1)]
                let anchor = (12 + Double(max(0, i - 5)) * 9) * (1 + (n.x * n.x + n.y * n.y) * hard)
                let e = (Double(i) * step0 - r - contactS) / 0.95
                let w = bellyGrip == nil ? exp(-(e * e)) : bellyWeight(i, at: gripS)
                let eh = Double(i) / 2.2, wHead = exp(-(eh * eh))
                let restOffX = perkX * wHead, restOffY = perkY * wHead
                let strain = i == 0 ? lam[0] : (i == count - 1 ? lam[i - 1] : 0.5 * (lam[i - 1] + lam[i]))
                var qTarget = (bellyGrip == nil ? -0.155 : -0.24) * pullRatio * w + STRAIN_Q * clampD(1 / sqrt(max(0.2, strain)) - 1, -0.22, 0.18)
                if bellyGrip != nil && pullRatio > 0.72 {
                    nodes[i].vx += vibration.x * w * step
                    nodes[i].vy += vibration.y * w * step
                }
                if let target = invitation {
                    let weight = exp(-pow(Double(i) / 3.2, 2))
                    nodes[i].vx += ((target.x * weight - n.x) * 175 - n.vx * 22) * weight * step
                    nodes[i].vy += ((target.y * weight - n.y) * 175 - n.vy * 22) * weight * step
                    nodes[i].vz += ((0.11 * r - n.z) * 48 - n.vz * 9) * weight * step
                    qTarget += 0.046 * weight
                }
                if rebound > 0 && !isGrab {
                    nodes[i].vx -= (170 * n.x + 2.6 * n.vx) * rebound * step
                    nodes[i].vy -= (170 * n.y + 2.6 * n.vy) * rebound * step
                    nodes[i].vz -= (110 * n.z + 3 * n.vz) * rebound * step
                }
                if qBloat > 0 { qTarget += qBloat * (0.55 + 0.45 * wHead) }
                let grip = isGrab ? spring * w : 0
                let damp = 1.65 + (isGrab ? GRIP_DAMP * w : 0) + extraDamp
                let pair = (i == 0 || i == 1) ? HEAD_PAIR : 0
                let o = i == 0 ? b : a

                nodes[i].vx += (-anchor * (n.x - restOffX) - damp * n.vx + 30 * (a.x + b.x - 2 * n.x) + pair * (o.x - n.x) + dragX * grip) * step
                nodes[i].vy += (-anchor * (n.y - restOffY) - damp * n.vy + 30 * (a.y + b.y - 2 * n.y) + pair * (o.y - n.y) + dragY * grip) * step
                nodes[i].vq += (-32 * (n.q - qTarget) - 2.1 * n.vq + 24 * (a.q + b.q - 2 * n.q)) * step

                // LAB: Wut-Beben an den Kopf-Knoten (zwei unharmonische Frequenzen, ~11/17 Hz).
                if tremor > 0 && i < 3 && !isGrab {
                    let tt = clockTime - dt + Double(si + 1) * step, fi = Double(i)
                    let amp = 95.0 * tremor * (1 - 0.28 * fi)
                    nodes[i].vx += amp * (sin(tt * 69.1 + fi * 1.7) + 0.6 * sin(tt * 107.3 + fi * 0.9)) * step
                    nodes[i].vy += amp * (cos(tt * 73.7 + fi * 2.3) + 0.6 * sin(tt * 101.9 + fi * 1.3)) * step
                }

                let zAnchor = (Z_ANCHOR + Double(max(0, i - 5)) * 9) * (1 + n.z * n.z * Z_HARD)
                let zRest = zLift > 0 ? zLift * wHead : 0
                nodes[i].vz += (-zAnchor * (n.z - zRest) - (Z_DAMP + (isGrab ? GRIP_DAMP * w : 0) + extraDamp) * n.vz + Z_CHAIN * (a.z + b.z - 2 * n.z) + pair * (o.z - n.z) + zErr * grip * 0.6) * step
            }

            let safe = SAFE_R * r
            for i in 0..<count {
                nodes[i].x += nodes[i].vx * step
                if abs(nodes[i].x) > safe { nodes[i].x = signD(nodes[i].x) * safe; nodes[i].vx *= -0.15 }
                nodes[i].y += nodes[i].vy * step
                if abs(nodes[i].y) > safe { nodes[i].y = signD(nodes[i].y) * safe; nodes[i].vy *= -0.15 }
                nodes[i].q += nodes[i].vq * step
                if abs(nodes[i].q) > 0.3 { nodes[i].q = signD(nodes[i].q) * 0.3; nodes[i].vq *= -0.15 }
                nodes[i].z += nodes[i].vz * step
                if abs(nodes[i].z) > Z_SAFE { nodes[i].z = signD(nodes[i].z) * Z_SAFE; nodes[i].vz *= -0.15 }
            }
        }

        var sum = 0.0
        for n in nodes {
            sum += n.vx * n.vx + n.vy * n.vy + 2 * n.vq * n.vq + 8 * (n.x * n.x + n.y * n.y + n.q * n.q) + 0.5 * n.vz * n.vz + 2 * n.z * n.z
        }
        let motion = sqrt(sum / Double(count))
        activity += (motion - activity) * (1 - exp(-dt * 3))
        phaseTime += dt

        func setMood(_ m: Mood) {
            mood = m
            phaseTime = 0
            if m == .muede || m == .schlafend { clickedWhileAwake = false }
        }

        // Original: `voice.speaking || isRecordingActive` (isRecordingActive enthielt dort auch die Transkription).
        // LAB: während der kurzen Abschluss-Reaktion bleibt die Figur wach.
        if voice.speaking || drive != .none || reaction != nil {
            mood = .laechelnd
            phaseTime = 0
        } else if clockTime < warnUntil {
            // Mikrofon-Warnung: ruhig erschrocken, solange das Kreuz steht.
            mood = .erschreckt
            phaseTime = 0
        } else {
            if wake > 0.12 && (mood == .schlafend || mood == .muede) { setMood(.erschreckt) }
            else if mood == .erschreckt && phaseTime > 1.8 { setMood(.laechelnd) }
            else if mood == .laechelnd && phaseTime > (ptr.down ? 99 : 0.85) && !ptr.down { setMood(.muede) }
            else if mood == .muede && phaseTime > 0.9 && !ptr.down { setMood(.schlafend) }
        }
        wake = 0

        let shock = mood == .erschreckt ? 1.0 : 0.0
        let smile = mood == .laechelnd ? 1.0 : 0.0
        let sleepy = mood == .muede ? 1.0 : 0.0
        let blink = smile * 0.26 * pow(max(0, sin(clockTime * 2.6 + 0.7)), 14)
                  + sleepy * 0.82 * pow(max(0, sin(clockTime * 3.4 + 0.7)), 5)

        let faceRate = mood == .erschreckt ? 12.5 : (voice.speaking ? 14.0 : (mood == .laechelnd ? 3.8 : 2.8))
        face[0] += (shock - face[0]) * (1 - exp(-dt * faceRate))
        face[1] += (smile - face[1]) * (1 - exp(-dt * faceRate))
        face[2] += (sleepy - face[2]) * (1 - exp(-dt * faceRate))
        face[3] += (blink - face[3]) * (1 - exp(-dt * 13))
        let faceSum = max(1, face[0] + face[1] + face[2])
        for i in 0..<3 { face[i] /= faceSum }

        var chatter = voice.speaking
            ? clampD(voice.level * 1.35 * (0.45 + 0.55 * sin(voice.talkPhase)) + voice.syllable * 0.45, 0.08, 1.0)
            : 0.0
        // LAB: Flüstern = feine, kleine Mundbewegung.
        if whisper > 0 && voice.speaking { chatter = max(0.06, chatter * (1 - 0.5 * whisper)) }
        talk += (chatter - talk) * (1 - exp(-dt * (voice.speaking ? 28 : 14)))
        talkShape = sin(voice.talkPhase * 0.63)

        // LAB: Nachdenk-Gewicht (neu, Glättungsrate 7/s – keine Mindestdauer, folgt nur dem Zustand).
        let thinkTarget = (drive == .thinking && !ptr.down && reaction == nil) ? 1.0 : 0.0
        think += (thinkTarget - think) * (1 - exp(-dt * 7))
        if think < 0.002 && thinkTarget == 0 { think = 0 }
        // Grübelkringel: langsamer Aufbau, schnelles Verschwinden.
        thinkSymbol += (thinkTarget - thinkSymbol) * (1 - exp(-dt * (thinkTarget > thinkSymbol ? 2.4 : 14.0)))
        if thinkSymbol < 0.002 && thinkTarget == 0 { thinkSymbol = 0 }

        let wSleep = max(0, 1 - face[0] - face[1] - face[2])
        let ph = 2 * Double.pi * 0.26 * clockTime
        breath = (sin(ph) + 0.22 * sin(2 * ph - 0.6)) / 1.12 * (0.45 + 0.55 * wSleep)

        let headC = centerAt(0), n0 = spineAt(0)
        // LAB: Kopfneigung beim Grübeln bis ~0,15 rad mit langsamem Wiegen, beim "Hä?" schräg zur anderen Seite.
        // Ohne think/confused identisch zum Original.
        var exprTilt = 0.0
        if think > 0 { exprTilt += think * (0.135 + 0.035 * sin(clockTime * 0.82)) }
        if confused > 0 { exprTilt -= 0.24 * confused }
        if whisper > 0 { exprTilt -= 0.07 * whisper }   // konzentriert vorgebeugt
        // LAB: Positionen – Auslenkung quer zur Körperachse neigt den Kopf (hängend umgekehrt wie stehend), die
        // Ausdrucks-Neigung zeigt zur Bildmitte. Das Gesicht bleibt aufrecht: höchstens ±0,29 rad.
        let leanN = pose.identity ? n0.x : pose.lean.x * n0.x + pose.lean.y * n0.y
        if !pose.identity { exprTilt *= pose.symSx }
        tilt = clampD(-0.46 * leanN / r + (voice.speaking ? 0.05 * sin(clockTime * 4.2) : 0) + exprTilt, -0.29, 0.29)
        symbolAnchor = (headC.x, headC.y)
        symbolRadius = radiusAt(1) * (1 + n0.q) * persp(n0.z)

        let faceWorld = (x: headC.x + faceOff.x * r, y: headC.y + faceOff.y * r)
        if warnUntil > -99 {
            // Gesichtsmitte wie im Shader: faceOff plus die um die Kopfneigung gedrehte Augen-Mund-Mitte (0, -0,035).
            let pz = persp(n0.z), oy = -0.035
            let fx = faceOff.x - oy * sin(tilt), fy = faceOff.y + oy * cos(tilt)
            warnFace = ((headC.x + fx * r) * pz, (headC.y + fy * r) * pz, symbolRadius, tilt)
        }
        var tGx = 0.0, tGy = 0.0
        // LAB Kantenmitten oben/unten: Ausdrucks-Blicke ohne festen Seitenblick (die Bildmitte liegt geradeaus).
        let latGaze = pose.axial ? 0.0 : 1.0
        let nearHover = ptr.inside && !ptr.down && (clockTime - ptr.lastMoveTime < 1.8) && hypot(ptr.x - faceWorld.x, ptr.y - faceWorld.y) < 3.4 * r
        if ptr.down || nearHover || incoming != nil {
            let gx = (incoming?.x ?? ptr.x) - faceWorld.x, gy = (incoming?.y ?? ptr.y) - faceWorld.y
            let gDist = hypot(gx, gy)
            if gDist > 1e-3 {
                let tc = cos(tilt), ts = sin(tilt)
                let lx = (gx * tc + gy * ts) / gDist, ly = (-gx * ts + gy * tc) / gDist
                let mag = 0.042 * tanh(gDist / (1.25 * r))
                tGx = lx * mag
                tGy = ly * mag * 0.85
            }
        } else if reaction == .confused {
            // LAB: "Hä?" – Blick stutzt zur Seite nach oben.
            tGx = 0.034
            tGy = 0.024
        } else if reaction == .aha {
            tGx = -0.010 * latGaze
            tGy = 0.030
        } else if drive == .thinking {
            // LAB: Blick wandert beim Grübeln markant oben hin und her, suchend (zwei langsame Frequenzen).
            tGx = 0.040 * sin(clockTime * 0.92) + 0.008 * sin(clockTime * 2.6)
            tGy = 0.046 + 0.004 * cos(clockTime * 1.7)
        } else if voice.speaking && anger > 0.25 {
            // LAB: Wut – starrer, nach vorn gerichteter Blick mit leichtem Flackern.
            tGx = -0.022 * latGaze + 0.006 * sin(clockTime * 23)
            tGy = -0.006
        } else if voice.speaking && whisper > 0.35 {
            // LAB: Flüstern – aufmerksam, leicht nach vorn unten.
            tGx = -0.016 * latGaze
            tGy = -0.006 + 0.003 * sin(clockTime * 1.3)
        } else if voice.speaking {
            tGx = -0.020 * latGaze + 0.008 * sin(clockTime * 1.9)
            tGy = 0.016 + 0.006 * cos(clockTime * 2.3)
        }
        if !pose.identity && !(ptr.down || nearHover || incoming != nil) {
            // LAB: Ausdrucks-Blicke zur freien Seite (Bildmitte, Symbole); Zeiger-Blicke sind schon im Bildraum.
            tGx *= pose.symSx
            tGy *= pose.symSy
        }
        let gMix = 1 - exp(-dt * 9.5)
        gaze.x += (tGx - gaze.x) * gMix
        gaze.y += (tGy - gaze.y) * gMix

        joy *= exp(-dt * 1.25)
        if joy < 0.005 { joy = 0 }

        let targetStretch = ptr.down ? clampD((hypot(ptr.x - ptr.downWorldX, ptr.y - ptr.downWorldY) - 0.08 * r) / (0.72 * r), 0, 1) : 0
        stretchAmt += (targetStretch - stretchAmt) * (1 - exp(-dt * 11))

        expr[0] = gaze.x
        expr[1] = gaze.y
        expr[2] = max(joy, voice.speaking ? clampD(voice.level * 0.25, 0, 0.25) : 0)
        expr[3] = stretchAmt
        return false
    }

    // MARK: LAB: Ausdruck (Wut, Flüstern, Abschluss-Reaktionen)

    private func updateExpression(_ dt: Double) {
        // Wut: schneller Anstieg (~0,1 s), organisches Abklingen (~0,5 s). Nur während der Aufnahme.
        let aTarget = (drive == .speaking && !ptr.down) ? angerIn : 0
        anger += (aTarget - anger) * (1 - exp(-dt * (aTarget > anger ? 9.0 : 2.1)))
        if anger < 0.002 && aTarget == 0 { anger = 0 }
        // Flüstern: sanft (~0,25 s), Wut hat Vorrang.
        let wTarget = (drive == .speaking && !ptr.down) ? whisperIn * (1 - anger) : 0
        whisper += (wTarget - whisper) * (1 - exp(-dt * 4.0))
        if whisper < 0.002 && wTarget == 0 { whisper = 0 }

        let newR = BubbleSim.baseRadius * (1 + 0.29 * anger)
        if newR != r { r = newR }

        // Reaktionen: schnelle Hüllkurve, Ende nach fester Dauer.
        if let re = reaction {
            let age = clockTime - reactionT0
            if re == .aha && reactionStage == 0 && age > 0.13 {
                // Rückstoß des Nickens nach oben.
                reactionStage = 1
                kick(0, -0.25, 1.25)
                kick(1, 0, 0.70)
            }
            if age >= (re == .aha ? BubbleSim.ahaDuration : BubbleSim.confusedDuration) { endReaction() }
        }
        let standbyTarget = (drive == .holding || fastBellyDive) && reaction == nil ? 1.0 : 0.0
        if standby != standbyTarget {
            standby += (standbyTarget - standby) * (1 - exp(-dt * (standbyTarget == 1 ? 14 : 32)))
            if abs(standbyTarget - standby) < 0.001 { standby = standbyTarget }
        }
        let ahaT = reaction == .aha ? 1.0 : 0.0, confT = reaction == .confused ? 1.0 : 0.0
        aha += (ahaT - aha) * (1 - exp(-dt * (ahaT > aha ? 28 : 16)))
        confused += (confT - confused) * (1 - exp(-dt * (confT > confused ? 20 : 16)))
        if aha < 0.002 && ahaT == 0 { aha = 0 }
        if confused < 0.002 && confT == 0 { confused = 0 }
    }

    // MARK: Uniforms für den Renderer

    /// LAB Notch: Breite der MacBook-Notch in Punkten, wenn die Figur bei `oben-mitte` direkt unter einer Notch hängt
    /// (setzt der OverlayController), sonst 0. Wirkt nur im Shader: Körperansatz wird in die Notch-Öffnung eingezogen,
    /// weicher Kontaktschatten an der Notch-Kante. Physik, Mimik und alle übrigen Uniforms bleiben unverändert.
    var notchWidthPoints = 0.0
    /// Halbe Notch-Breite in Welt-Einheiten (an den Shader in `sym.w`); 0 = kein Notch-Modus (alle anderen Fälle exakt wie bisher).
    var notchHalfWidthWorld: Double {
        guard pose.position == .obenMitte, notchWidthPoints > 0, H > 0 else { return 0 }
        return 0.5 * notchWidthPoints * (2 * halfH / H)
    }

    // MARK: LAB: 3D-Rahmen- & Notch-Schatten

    /// Bildschirmrand (und unter einer MacBook-Notch die Notch) werfen einen 3D-Schlagschatten und eine 3D-Umgebungsverdeckung
    /// AUF die Figur (`bezelLight` in body_fs). Hinter oder unter der Figur wird nie etwas gezeichnet. `false` = `edgeAO.xyz = 0`:
    /// ohne Notch-Modus läuft der Shader dann bitgleich zum Stand davor (Gegenproben, FigurePreview). Im Notch-Modus
    /// (`notchHalfWidthWorld > 0`) wirkt der 3D-Notch-Schatten unabhängig von diesem Schalter.
    var edgeContactShadow = true
    static let edgeAOOffset = 26 * 4   // BodyUniforms.edgeAO im flachen Float-Puffer

    /// Kanten und Schalter für den Rahmenschatten in edgeAO.xyz.
    var edgeAOUniform: (x: Double, y: Double, k: Double) {
        guard edgeContactShadow else { return (0, 0, 0) }
        return (Double(pose.position.edgeX), Double(pose.position.edgeY), 1)
    }

    /// Anzahl float4-Einträge von `BodyUniforms` in Shaders.metal.
    static let uniformVec4Count = 2 + 12 + 3 + 6 + 2 + 1 + 1

    /// Füllt das flache Float-Array in der Reihenfolge von `BodyUniforms` (Shaders.metal).
    func fillUniforms(_ u: inout [Float], colorId: Int) {
        precondition(u.count >= BubbleSim.uniformVec4Count * 4)   // LAB Optik: der Renderer hängt Licht & Götterspeise an
        var o = 0
        @inline(__always) func put(_ a: Double, _ b: Double, _ c: Double, _ d: Double) {
            u[o] = Float(a); u[o + 1] = Float(b); u[o + 2] = Float(c); u[o + 3] = Float(d); o += 4
        }
        put(head.x, head.y, r, z)
        put(shape[0], shape[1], shape[2], spineCurve)
        for n in nodes { put(n.x, n.y, n.q, n.z) }
        for R in ripples {
            if R.amp == 0 { put(0, 0, 0, 0) }
            else if R.mouth { put(head.x + R.px * r, head.y + R.py * r, clockTime - R.t0, R.amp) }   // LAB: klebt am Mund
            else { put(R.x, R.y, clockTime - R.t0, R.amp) }
        }
        put(face[0], face[1], face[2], face[3])
        put(expr[0], expr[1], expr[2], expr[3])
        put(dir.x, dir.y, halfW, halfH)
        put(faceOff.x, faceOff.y, tilt, breath)
        put(clockTime, 1.0, talk, talkShape)   // uEncode = 1 (Float-Rendertarget)
        put(Double(colorId), think, anger, whisper)
        put(aha, confused, reactionProgress, thinkSymbol)
        put(symbolAnchor.x, symbolAnchor.y, symbolRadius, notchHalfWidthWorld)   // LAB Notch: 0 = aus (sonst wie bisher)
        put(pose.symSx, pose.symSy, pose.angerSx, pose.steamShift)   // LAB: Symbolseite, Seite der Wut-Gruppe, Dampf-Versatz
        let e = edgeAOUniform
        put(e.x, e.y, e.k, standby)
    }

    /// LAB: Bereich, den die gerade aktiven Symbole tatsächlich einnehmen (aus symbol_fs nachgerechnet, inkl. Puls und
    /// Wackeln; in Kopfradien relativ zur Kopfmitte, zur freien Seite gespiegelt), in Welt-Koordinaten, für Prüfungen.
    /// Ohne aktives Symbol ein leeres Rechteck an der Kopfmitte. Das Hüllrechteck in symbol_vs ist bewusst großzügiger.
    var symbolBox: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let R = max(symbolRadius, 0.05), a = symbolAnchor
        var parts: [(Double, Double, Double, Double)] = []
        if thinkSymbol > 0.01 { parts.append((-0.99, 0.97, -0.21, 1.75)) }          // Grübelkringel (Mitte -0,60/1,36, r ≤ 0,355·1,05·1,045)
        let angerParts: [(Double, Double, Double, Double)] = anger > 0.3
            ? [(-0.97 + pose.steamShift, 0.58, 0.71 + pose.steamShift, 2.02), (0.15, 0.51, 1.09, 1.45)] : []   // Dampf, Wut-Ader
        if aha > 0.01 { parts.append((-0.78, 0.86, 0.10, 1.64)) }                  // Funke
        if confused > 0.01 { parts.append((-0.89, 1.09, -0.27, 1.98)) }            // Fragezeichen
        guard !parts.isEmpty || !angerParts.isEmpty else { return (a.x, a.y, a.x, a.y) }
        var lo = (x: Double.infinity, y: Double.infinity), hi = (x: -Double.infinity, y: -Double.infinity)
        for (i, (x0, y0, x1, y1)) in (parts + angerParts).enumerated() {
            let sx = i < parts.count ? pose.symSx : pose.angerSx
            let xs = [x0 * sx, x1 * sx], ys = [y0 * pose.symSy, y1 * pose.symSy]
            lo = (min(lo.x, xs.min()!), min(lo.y, ys.min()!)); hi = (max(hi.x, xs.max()!), max(hi.y, ys.max()!))
        }
        return (a.x + lo.x * R, a.y + lo.y * R, a.x + hi.x * R, a.y + hi.y * R)
    }

    /// LAB: Mitte der Wut-Ader und Schwerpunkt der Dampf-Bläschen (Welt, aus symbol_fs), für Prüfungen.
    var angerSymbolCenters: (vein: (x: Double, y: Double), steam: (x: Double, y: Double)) {
        let R = max(symbolRadius, 0.05), a = symbolAnchor
        return ((a.x + 0.62 * pose.angerSx * R, a.y + 0.98 * pose.symSy * R),
                (a.x + (-0.13 + pose.steamShift) * pose.angerSx * R, a.y + 1.30 * pose.symSy * R))
    }

    /// LAB: Kopfmitte (Welt), wenn die Figur ganz oben ist, ohne Wut/Flüstern (für Zeiger-Skripte im Grafiktest).
    var restHeadWorld: (x: Double, y: Double) {
        if pose.identity { return (halfW - 0.92, -1.56) }
        let ax = Double(pose.position.edgeX) * halfW, ay = Double(pose.position.edgeY) * halfH
        return (ax + pose.activeOff.x, ay + pose.activeOff.y)
    }

    /// Kurzbeschreibung für die Laufzeitdiagnose.
    var debugSummary: [String: Any] {
        [
            "showAmount": showAmount,
            "drive": "\(drive)",
            "mood": "\(mood)",
            "think": think,
            "talk": talk,
            "anger": anger,
            "whisper": whisper,
            "aha": aha,
            "confused": confused,
            "reaction": reaction?.rawValue ?? "keine",
            "headRadius": r,
            "position": pose.position.rawValue,
            "tilt": tilt,
            "symbolsActive": symbolsActive,
            "pointerDown": ptr.down,
            "moving": moving,
            "spaceDucking": spaceDucking,
            "spacePopping": spacePopping,
            "clock": clockTime
        ]
    }
}
