import Foundation
import Cocoa
import Metal

// Umzieh-Gegenprobe. Aufruf: umziehcheck <Shaders.metal> <arbeitsordner>
var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func f(_ x: Double) -> String { String(format: "%.1f", x) }
let dt = 1.0 / 60

// MARK: 1a. Zuggrenze an der reinen Simulation (alle 8 Positionen): Umziehen NUR mit ⌥
print("— Teil 1: Rechnung —")
let thresholdPt = BubbleSim.moveThreshold * 520 / 6
check("Zuggrenze mit ⌥: bewusst, aber direkt (0,9–1,5 Kopfradien, weit über der Klick-Toleranz von 8 pt)",
      BubbleSim.moveThreshold >= 0.9 * BubbleSim.baseRadius && BubbleSim.moveThreshold <= 1.5 * BubbleSim.baseRadius && thresholdPt > 40,
      "Lösen ab \(String(format: "%.3f", BubbleSim.moveThreshold)) Welt-Einheiten = \(f(thresholdPt)) pt vom Greifpunkt")
for p in OverlayPosition.allCases {
    let sim = BubbleSim()
    sim.position = p
    sim.layout(width: p.panelSize.width, height: p.panelSize.height)
    var frame = 0
    var events: [BubbleSim.MoveEvent] = []
    func step(_ mouse: (Double, Double), _ down: Bool, option: Bool = false, drive: BubbleSim.Drive = .speaking) {
        sim.setDrive(drive)
        sim.applyInput(level: 0, syllable: 0, pitchTilt: 0, mouse: mouse, mouseDown: down, optionDown: option, nowMs: Double(frame + 1) * 1000 / 60)
        let e = sim.takeMoveEvent()
        if e != .none { events.append(e) }
        sim.advanceClock(by: dt)
        _ = sim.physics(dt)
        frame += 1
    }
    func settle(_ k: Int = 40) { for _ in 0..<k { step((-500, -500), false) } }
    settle(60)
    let h = sim.restHeadWorld, c = sim.toClient(h.x, h.y)
    let inward = (x: -Double(p.edgeX), y: Double(p.edgeY))
    // Richtung zur Bildmitte (Fenster-y nach unten); Kantenmitten oben/unten: senkrecht.
    let dirv: (x: Double, y: Double) = {
        let v = (x: inward.x, y: p.edgeY == 0 ? 0 : inward.y)
        let l = hypot(v.x, v.y)
        return l > 0 ? (v.x / l, v.y / l) : (0, 1)
    }()
    func at(_ d: Double) -> (Double, Double) { (c.x + dirv.x * d, c.y + dirv.y * d) }
    func drag(from d0: Double = 0, to dist: Double, steps: Int = 20, option: Bool = false) {
        for k in 1...steps { step(at(d0 + (dist - d0) * Double(k) / Double(steps)), true, option: option) }
    }
    func grab(option: Bool = false) -> Bool { step((c.x, c.y), false, option: option); step((c.x, c.y), true, option: option); return sim.pointerDown }
    // (a) OHNE ⌥: kurz (150 pt), weit (320 pt) und sehr weit (700 pt) – bleibt immer elastisches Dehnen, nie Lösen.
    for _ in 0..<3 { step((c.x, c.y), false) }
    var gripped = grab()
    drag(to: 150)
    let shortOK = gripped && sim.pointerDown && !sim.moving && sim.shouldPopUp
    drag(from: 150, to: 320, steps: 12)
    let wideOK = sim.pointerDown && !sim.moving
    drag(from: 320, to: 700, steps: 20)
    let veryWideOK = sim.pointerDown && !sim.moving && sim.shouldPopUp
    for _ in 0..<3 { step(at(700), false) }
    check("\(p.rawValue): ohne ⌥ kurz, weit (320 pt) und sehr weit (700 pt) gezogen -> elastisch, löst sich nie, Flitschen beim Loslassen",
          shortOK && wideOK && veryWideOK && events.isEmpty && !sim.moving && !sim.pointerDown, "gegriffen \(gripped), Ereignisse \(events)")
    // (b) Mit ⌥: Antippen (Klick) und knapp unter der Grenze -> nichts; weit -> Lösen; ⌥ vor der Maustaste los -> bleibt; Absetzen.
    events.removeAll(); settle()
    _ = grab(option: true); step((c.x, c.y), false, option: true)
    let tapOK = events.isEmpty && !sim.moving
    settle(20)
    gripped = grab(option: true)
    drag(to: thresholdPt - 8, steps: 8, option: true)
    let nearOK = gripped && sim.pointerDown && !sim.moving && events.isEmpty
    for _ in 0..<3 { step(at(thresholdPt - 8), false, option: true) }
    check("\(p.rawValue): mit ⌥ Antippen und Ziehen knapp unter der Grenze (\(f(thresholdPt - 8)) pt) -> kein Lösen", tapOK && nearOK && events.isEmpty,
          "Ereignisse \(events)")
    events.removeAll(); settle(30)
    gripped = grab(option: true)
    drag(to: 320, option: true)
    let movingNow = sim.moving && !sim.pointerDown && !sim.shouldPopUp && events == [.started]
    for _ in 0..<20 { step(at(320), true, option: false) }      // ⌥ losgelassen, Maustaste noch gedrückt
    let stillMoving = sim.moving && events == [.started]
    step(at(320), false)
    check("\(p.rawValue): mit ⌥ weit gezogen -> Umzieh-Modus; ⌥ vor der Maustaste los -> bleibt; Loslassen beendet ihn",
          gripped && movingNow && stillMoving && events == [.started, .released] && !sim.moving, "Ereignisse \(events.map { "\($0)" }.joined(separator: ", "))")
    // (c) ⌥ erst während des Ziehens: ohne ⌥ schon 200 pt gezogen, dann ⌥ -> löst sofort aus.
    events.removeAll(); settle()
    _ = grab()
    drag(to: 200, steps: 12)
    let before = sim.moving
    step(at(200), true, option: true)
    let late = sim.moving && events == [.started]
    step(at(200), false)
    check("\(p.rawValue): ⌥ erst während des Ziehens gedrückt -> löst aus", !before && late && events == [.started, .released], "Ereignisse \(events)")
    // (d) Abbruch (Esc) mit noch gedrückter Taste: kein neuer Griff bis zum Loslassen, Figur kommt zurück.
    events.removeAll(); settle()
    _ = grab(option: true)
    drag(to: 320, option: true)
    let cancelled = sim.cancelMove()
    for _ in 0..<20 { step((c.x, c.y), true, option: true) }   // Zeiger wieder über dem Kopf, Taste und ⌥ noch gedrückt
    let noRegrip = !sim.pointerDown && !sim.moving && sim.shouldPopUp
    step((c.x, c.y), false)
    check("\(p.rawValue): Abbruch hält die Position, kein neuer Griff bis zum Loslassen", cancelled && noRegrip && events == [.started],
          "Ereignisse \(events.map { "\($0)" }.joined(separator: ", "))")
}

// MARK: 1b. Zielfeld (Drittel-Raster) auf mehreren Bildschirmen
let screensMath = [NSRect(x: 0, y: 0, width: 2560, height: 1440),          // Hauptbildschirm
                   NSRect(x: -1920, y: 260, width: 1920, height: 1080),      // links, versetzt (negative x)
                   NSRect(x: 2560, y: -900, width: 1440, height: 900)]       // rechts, unterhalb (negative y)
for (si, s) in screensMath.enumerated() {
    var okAll = true, wrong: [String] = []
    for p in OverlayPosition.allCases {
        // Punkt in der Mitte des zugehörigen Drittel-Felds und nahe an der Kante/Ecke.
        for (fx, fy) in [(0.5, 0.5), (0.9, 0.9), (0.1, 0.1)] {
            let cx = p.edgeX == 0 ? 0.5 : (p.edgeX == 1 ? 1 - fx / 3 : fx / 3)
            let cy = p.edgeY == 0 ? 0.5 + (fy - 0.5) / 3 : (p.edgeY == 1 ? 1 - fy / 3 : fy / 3)
            let ux = p.edgeX == 0 ? 0.5 + (fx - 0.5) / 3 : cx
            let pt = NSPoint(x: s.minX + ux * s.width, y: s.minY + cy * s.height)
            let t = OverlayController.moveTarget(for: pt, screens: screensMath)
            if t?.position != p || t?.screenIndex != si { okAll = false; wrong.append("\(p.rawValue)@\(Int(pt.x)),\(Int(pt.y)) -> \(t?.position.rawValue ?? "nil")@\(t?.screenIndex ?? -1)") }
        }
    }
    check("Bildschirm \(si) (\(Int(s.minX)),\(Int(s.minY)) \(Int(s.width))×\(Int(s.height))): alle 8 Felder treffen ihre Position", okAll, wrong.joined(separator: "; "))
    // Mittelfeld: nächste Kante, nie eine Bildschirmmitte.
    let mid = OverlayController.nearestPosition(to: NSPoint(x: s.midX, y: s.midY + s.height * 0.1), in: s)
    let midL = OverlayController.nearestPosition(to: NSPoint(x: s.midX - s.width * 0.15, y: s.midY), in: s)
    check("Bildschirm \(si): Mittelfeld -> nächste Kantenmitte", mid == .obenMitte && (midL == .obenMitte || midL == .untenMitte || midL == .linksMitte),
          "\(mid.rawValue), \(midL.rawValue)")
}
do {
    // Lücke zwischen Bildschirmen und außerhalb: nächster Bildschirm.
    let gap = OverlayController.moveTarget(for: NSPoint(x: -30, y: 100), screens: [NSRect(x: 0, y: 0, width: 1000, height: 800), NSRect(x: -1300, y: 0, width: 1200, height: 800)])
    let far = OverlayController.moveTarget(for: NSPoint(x: 5000, y: -3000), screens: screensMath)
    check("Punkt in der Lücke/außerhalb: nächstgelegener Bildschirm", gap?.screenIndex == 0 && gap?.position == .untenLinks && far?.screenIndex == 2 && far?.position == .untenRechts,
          "Lücke -> \(gap.map { "\($0.position.rawValue)@\($0.screenIndex)" } ?? "nil"), weit -> \(far.map { "\($0.position.rawValue)@\($0.screenIndex)" } ?? "nil")")
    var anchorsOK = true
    for p in OverlayPosition.allCases {
        let a = OverlayController.anchorPoint(of: p, in: screensMath[1]), r = OverlayController.targetFrame(in: screensMath[1], position: p)
        // Anker liegt an derselben Kante/Ecke wie der Panelrahmen.
        if (p.edgeX == 1 && a.x != r.maxX) || (p.edgeX == -1 && a.x != r.minX) || (p.edgeY == 1 && a.y != r.maxY) || (p.edgeY == -1 && a.y != r.minY) { anchorsOK = false }
    }
    check("Ziel-Marke sitzt an derselben Kante/Ecke wie das Panel (alle 8, versetzter Bildschirm)", anchorsOK)
}

// MARK: 1c. Speichern
let defaults = MemoryDefaults()   // rein im Speicher: keine Prüf-Plist
do {
    let open = PositionSetting(defaults: defaults, restricted: false), locked = PositionSetting(defaults: defaults, restricted: true)
    let s0 = open.stored
    let w1 = open.set(.obenMitte), v1 = open.stored
    let w2 = locked.set(.linksMitte), v2 = open.stored
    defaults.set("quatsch", forKey: PositionSetting.key)
    check("Speichern: ungesperrt gemerkt, gesperrt (Grafiktest) nie, Unbekanntes -> Standard",
          s0 == .standard && w1 && v1 == .obenMitte && !w2 && v2 == .obenMitte && open.stored == .standard)
    defaults.removeObject(forKey: PositionSetting.key)
}

// MARK: 1d. Gemerkter Bildschirm (DisplaySetting, Menütexte, Bildschirmwahl beim Aufwachen)
do {
    let open = DisplaySetting(defaults: defaults, restricted: false), locked = DisplaySetting(defaults: defaults, restricted: true)
    let s0 = open.stored
    let w1 = open.set("AAAA-1111"), v1 = open.stored
    let w2 = locked.set("BBBB-2222"), v2 = open.stored
    let w3 = locked.set(nil), v3 = open.stored
    let w4 = open.set(nil), v4 = open.stored, raw4 = defaults.object(forKey: DisplaySetting.key)
    defaults.set("   ", forKey: DisplaySetting.key)
    let v5 = open.stored
    defaults.removeObject(forKey: DisplaySetting.key)
    check("Bildschirm merken: Standard automatisch, schreiben, zurücksetzen (Schlüssel gelöscht), Leerwert = automatisch",
          s0 == nil && w1 && v1 == "AAAA-1111" && w4 && v4 == nil && raw4 == nil && v5 == nil,
          "gelesen \(String(describing: v1)) -> zurückgesetzt \(String(describing: v4))")
    check("Bildschirm merken: gesperrte Instanz (Grafiktest) schreibt und löscht nie", !w2 && v2 == "AAAA-1111" && !w3 && v3 == "AAAA-1111")
    // Lesesperre: gesperrte Instanz liefert nil und liest die Defaults gar nicht (zählende Defaults, vorbelegte UUID).
    final class CountingDefaults: MemoryDefaults {
        var reads = 0
        override func string(forKey k: String) -> String? { reads += 1; return super.string(forKey: k) }
        override func object(forKey k: String) -> Any? { reads += 1; return super.object(forKey: k) }
    }
    let cd = CountingDefaults()
    cd.set("CCCC-3333", forKey: DisplaySetting.key)
    cd.reads = 0
    let lockedRead = DisplaySetting(defaults: cd, restricted: true).stored
    let lockedReads = cd.reads
    let openRead = DisplaySetting(defaults: cd, restricted: false).stored
    check("Bildschirm merken: gesperrte Instanz liest nie (stored = nil, 0 Lesezugriffe), ungesperrt liest die vorbelegte UUID",
          lockedRead == nil && lockedReads == 0 && openRead == "CCCC-3333", "gesperrt \(lockedRead ?? "nil") nach \(lockedReads) Lesezugriffen, ungesperrt \(openRead ?? "nil")")

    let titles = DisplayMenu.titles([.init(name: "LG", width: 2560, height: 1440, notch: false),
                                     .init(name: "Built-in Retina Display", width: 1512, height: 982, notch: true),
                                     .init(name: "DELL", width: 1920, height: 1080, notch: false),
                                     .init(name: "DELL", width: 2560, height: 1440, notch: false)])
    check("Menü „Bildschirm“: Namen, Notch-Hinweis, doppelte Namen unterscheidbar",
          titles == ["LG", "Built-in Retina Display (Notch)", "DELL 1 · 1920 × 1080", "DELL 2 · 2560 × 1440"], titles.joined(separator: " | "))

    // Bildschirmwahl beim Aufwachen, rein rechnerisch (Bildschirme als Namen, UUID = Name).
    let screens = ["haupt", "macbook"]
    let id: (String) -> String? = { $0 }
    let pinnedWins = OverlayController.resolveScreen(pinned: "macbook", screens: screens, uuidOf: id, focus: "haupt")
    let missing = OverlayController.resolveScreen(pinned: "macbook", screens: ["haupt"], uuidOf: id, focus: "haupt")
    let back = OverlayController.resolveScreen(pinned: "macbook", screens: screens, uuidOf: id, focus: "haupt")
    let auto = OverlayController.resolveScreen(pinned: nil, screens: screens, uuidOf: id, focus: "haupt")
    let autoFocusMac = OverlayController.resolveScreen(pinned: nil, screens: screens, uuidOf: id, focus: "macbook")
    check("Aufwachen: gemerkter Bildschirm gewinnt vor dem Fokus, fehlt er -> Fokus, wieder da -> wieder dort, automatisch = Fokus",
          pinnedWins == "macbook" && missing == "haupt" && back == "macbook" && auto == "haupt" && autoFocusMac == "macbook")
}

// MARK: 2. Echter Controller
print("— Teil 2: echter OverlayController (Testpanel erscheint kurz) —")
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let args = CommandLine.arguments
let source = try! String(contentsOfFile: args[1], encoding: .utf8)
let workDir = URL(fileURLWithPath: args.count > 2 ? args[2] : NSTemporaryDirectory(), isDirectory: true)
let renderer = try! BubbleRenderer(device: MTLCreateSystemDefaultDevice()!, shaderSource: source)
let c = OverlayController(renderer: renderer, colorId: 3)
var ptr = OverlayController.ScriptedPointer(x: -500, y: -500, down: false)
c.scriptedPointer = { ptr }
var moved: [OverlayPosition] = []
var movedDisplays: [String?] = []
var setting = PositionSetting(defaults: defaults, restricted: false)
var displaySetting = DisplaySetting(defaults: defaults, restricted: false)
// Wie AppDelegate.userMovedOverlay: Position und Bildschirm merken (gesperrt: nie).
c.onUserMoved = { p, uuid in moved.append(p); movedDisplays.append(uuid); if setting.set(p), let u = uuid { displaySetting.set(u) } }
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func diag(_ k: String) -> Any? { c.diagnostics[k] }
func ft(_ k: String) -> Int { c.diagnostics[k] as? Int ?? -1 }
func panelScreen() -> NSScreen { NSScreen.screens.max { $0.frame.intersection(c.windowFrame).width * $0.frame.intersection(c.windowFrame).height < $1.frame.intersection(c.windowFrame).width * $1.frame.intersection(c.windowFrame).height }! }
/// Zeiger zu einem globalen Punkt (in Fenster-Koordinaten des aktuellen Panels umgerechnet).
func client(_ g: NSPoint) -> (Double, Double) { let w = c.windowFrame; return (Double(g.x - w.minX), Double(w.maxY - g.y)) }
func headGlobal() -> NSPoint { let h = c.sim.restHeadWorld, cl = c.sim.toClient(h.x, h.y), w = c.windowFrame; return NSPoint(x: w.minX + cl.x, y: w.maxY - cl.y) }
/// Greift den Kopf und zieht in `n` Schritten zum globalen Punkt `to` (Taste bleibt gedrückt). Standard: mit gehaltener ⌥-Taste.
func grabAndDrag(to: NSPoint, n: Int = 24, option: Bool = true) {
    let h = headGlobal()
    ptr = .init(x: client(h).0, y: client(h).1, down: false, optionDown: option); spin(0.08)
    ptr.down = true; spin(0.08)
    for k in 1...n {
        let a = Double(k) / Double(n)
        let g = NSPoint(x: h.x + (to.x - h.x) * a, y: h.y + (to.y - h.y) * a)
        ptr = .init(x: client(g).0, y: client(g).1, down: true, optionDown: option); spin(0.025)
    }
    spin(0.15)
}
func release() { ptr.down = false; spin(0.12); ptr = .init(x: -500, y: -500, down: false) }

c.position = .untenRechts
c.setDrive(.speaking)
spin(0.7)
let home = panelScreen()
check("Controller: sichtbar unten rechts", (diag("presence") as? String) == "visible" && c.windowFrame == OverlayController.targetFrame(in: home.frame, position: .untenRechts))

// Weites Ziehen OHNE ⌥ quer über den Bildschirm: bleibt elastisch, löst sich nie.
do {
    let s = home.frame
    grabAndDrag(to: NSPoint(x: s.minX + s.width * 0.12, y: s.maxY - s.height * 0.15), option: false)
    let elastic = c.sim.pointerDown && !c.isMoving && !c.moveMarkerVisible
    release(); spin(0.4)
    check("Controller: weites Ziehen OHNE ⌥ (quer über den Bildschirm) bleibt elastisch, kein Umziehen", elastic && c.position == .untenRechts && moved.isEmpty
          && ft("moveStarts") == 0 && ft("optionDragSignals") == 0, "moveStarts \(ft("moveStarts"))")
}
// Kurzes Ziehen mit ⌥ (unter der Zuggrenze): elastisch, keine Positionsänderung.
do {
    // Nach dem vorigen weiten Zug schwingt der Kopf noch um den Ruhepunkt.
    let head = c.sim.toClient(c.sim.symbolAnchor.x, c.sim.symbolAnchor.y)
    ptr = .init(x: head.x, y: head.y, down: true, optionDown: true)
    spin(0.08)
    ptr.x -= 30; ptr.y -= 25
    spin(0.15)
    let elastic = c.sim.pointerDown && !c.isMoving && !c.moveMarkerVisible
    release(); spin(0.3)
    check("Controller: kurzes Ziehen mit ⌥ (unter der Zuggrenze) bleibt elastisch, keine Positionsänderung", elastic && c.position == .untenRechts && moved.isEmpty && ft("moveStarts") == 0,
          "moveStarts \(ft("moveStarts")), optionDragSignals \(ft("optionDragSignals"))")
}
// Umziehen auf demselben Bildschirm nach oben links (Ziel-Marke + Einrasten + Speichern).
var markerShot: (image: CGImage, frame: NSRect, panel: NSRect, screen: NSRect, pointer: NSPoint)?
do {
    let s = home.frame
    let goal = NSPoint(x: s.minX + s.width * 0.12, y: s.maxY - s.height * 0.15)
    grabAndDrag(to: goal)
    spin(0.4)
    let mt = diag("moveTarget") as? String ?? "?"
    let markerOK = c.isMoving && c.moveMarkerVisible && mt.hasPrefix("oben-links@") && (diag("escMonitorsInstalled") as? Bool) == true
    let mf = c.moveMarkerFrame ?? .zero
    let anchor = OverlayController.anchorPoint(of: .obenLinks, in: s)
    check("Controller: Umzieh-Modus aktiv, Ziel-Marke an der Ziel-Ecke", markerOK && mf.minX == s.minX && mf.maxY == s.maxY && mf.width > 100,
          "Ziel \(mt), Marke \(mf), Anker \(anchor)")
    check("Controller: Figur hat sich gelöst (taucht ab), Overlay bleibt bis zum Loslassen wach", (c.sim.debugSummary["showAmount"] as? Double ?? 1) < 0.2 && (diag("viewPaused") as? Bool) == false)
    // Bildbeleg der Marke (aus den eigenen Layern gerendert, keine Bildschirmaufnahme).
    if let img = c.debugMarkerSnapshot() { markerShot = (img, mf, c.windowFrame, s, goal) }
    let changesBefore = ft("moveTargetChanges")
    spin(0.3)
    check("Controller: ruhiger Zeiger -> kein erneutes Setzen der Marke (kein Flackern)", ft("moveTargetChanges") == changesBefore, "moveTargetChanges \(changesBefore) -> \(ft("moveTargetChanges"))")
    release(); spin(0.45)
    let want = OverlayController.targetFrame(in: s, position: .obenLinks)
    check("Controller: Loslassen rastet oben links ein und speichert", c.position == .obenLinks && c.windowFrame == want && moved == [.obenLinks] && setting.stored == .obenLinks,
          "Panel \(c.windowFrame), gemeldet \(moved), gespeichert \(setting.stored.rawValue)")
    let homeUUID = OverlayController.displayUUID(of: home)
    check("Controller: Umziehen merkt auch den Bildschirm (UUID)", homeUUID != nil && movedDisplays == [homeUUID] && displaySetting.stored == homeUUID && c.pinnedDisplayUUID == homeUUID,
          "UUID \(homeUUID ?? "nil")")
    check("Controller: Ziel-Marke und Esc-Monitore nach dem Einrasten weg", !c.moveMarkerVisible && (diag("escMonitorsInstalled") as? Bool) == false)
    spin(0.5)
    check("Controller: Figur wächst an der neuen Stelle heraus", (c.sim.debugSummary["showAmount"] as? Double ?? 0) > 0.8 && (diag("presence") as? String) == "visible")
}
// Rückzug: weit wegziehen, zurück über die Ausgangsstelle, loslassen -> bleibt.
do {
    let s = home.frame, h = headGlobal()
    grabAndDrag(to: NSPoint(x: s.midX + 40, y: s.midY - s.height * 0.3))     // unten-mitte-Feld
    let t1 = diag("moveTarget") as? String ?? "?"
    // zurück ins Eckfeld oben links
    for k in 1...12 { let a = Double(k) / 12; let g = NSPoint(x: (s.midX + 40) + (h.x + 40 - (s.midX + 40)) * a, y: (s.midY - s.height * 0.3) + (h.y - 60 - (s.midY - s.height * 0.3)) * a); ptr = .init(x: client(g).0, y: client(g).1, down: true); spin(0.025) }
    spin(0.15)
    let t2 = diag("moveTarget") as? String ?? "?"
    release(); spin(0.4)
    check("Controller: Rückzug auf die Ausgangsstelle -> Position bleibt", t1.hasPrefix("unten-mitte@") && t2.hasPrefix("oben-links@") && c.position == .obenLinks && moved == [.obenLinks] && ft("moveReturns") == 1,
          "Ziel unterwegs \(t1) -> \(t2), moveReturns \(ft("moveReturns"))")
}
// Esc: weit ziehen, abbrechen (gleicher Weg wie die Esc-Taste), Taste noch gedrückt, dann loslassen.
do {
    let s = home.frame
    grabAndDrag(to: NSPoint(x: s.maxX - 60, y: s.minY + 60))
    let was = c.isMoving
    let consumed = c.consumeEscapeForMove()
    let again = c.consumeEscapeForMove()                     // zweiter Monitor kurz danach: gehört noch dem Umziehen
    spin(0.15)
    let noGrip = !c.sim.pointerDown && !c.isMoving && !c.moveMarkerVisible
    release(); spin(0.4)
    check("Controller: Esc bricht ab, Position bleibt, Esc bricht kein Diktat ab", was && consumed && again && noGrip && c.position == .obenLinks && moved == [.obenLinks] && ft("moveCancels") == 1,
          "moveCancels \(ft("moveCancels"))")
    spin(0.4)
    check("Controller: ohne Umziehen gehört Esc wieder dem Diktat", !c.consumeEscapeForMove())
}
// Bildschirmübergreifend (ab zwei Bildschirmen): auf den anderen Bildschirm, rechte Kantenmitte.
if let other = NSScreen.screens.first(where: { $0 != home }) {
    let o = other.frame
    grabAndDrag(to: NSPoint(x: o.maxX - o.width * 0.1, y: o.midY + o.height * 0.05), n: 30)
    let mt = diag("moveTarget") as? String ?? "?"
    let mf = c.moveMarkerFrame ?? .zero
    check("Controller: Ziel-Marke auf dem anderen Bildschirm (rechts Mitte)", mt.hasPrefix("rechts-mitte@") && o.contains(mf) && mf.maxX == o.maxX, "Ziel \(mt), Marke \(mf), Bildschirm \(o)")
    release(); spin(0.5)
    let want = OverlayController.targetFrame(in: o, position: .rechtsMitte)
    check("Controller: rastet auf dem anderen Bildschirm ein (\(Int(o.minX)),\(Int(o.minY)))", c.position == .rechtsMitte && c.windowFrame == want && moved == [.obenLinks, .rechtsMitte] && setting.stored == .rechtsMitte,
          "Panel \(c.windowFrame), Ziel \(want)")
    // und zurück auf den Hauptbildschirm unten rechts (Ausgangslage für den Rest)
    let s = home.frame
    grabAndDrag(to: NSPoint(x: s.maxX - 50, y: s.minY + 50), n: 30)
    release(); spin(0.5)
    check("Controller: zurück auf den ersten Bildschirm unten rechts", c.position == .untenRechts && c.windowFrame == OverlayController.targetFrame(in: s, position: .untenRechts))
    // Gleicher Positionsname, anderer Bildschirm (z. B. oben-mitte Hauptmonitor -> oben-mitte MacBook): muss gemeldet und gemerkt werden.
    let otherUUID = OverlayController.displayUUID(of: other)
    let before = moved.count
    grabAndDrag(to: NSPoint(x: o.maxX - 50, y: o.minY + 50), n: 30)
    release(); spin(0.5)
    check("Controller: gleiche Position (unten-rechts) auf anderem Bildschirm -> gemeldet, Bildschirm gemerkt",
          c.position == .untenRechts && c.windowFrame == OverlayController.targetFrame(in: o, position: .untenRechts)
          && moved.count == before + 1 && movedDisplays.last == otherUUID && displaySetting.stored == otherUUID && c.pinnedDisplayUUID == otherUUID,
          "gemeldet \(moved.count - before)×, gemerkt \(displaySetting.stored ?? "nil")")
    grabAndDrag(to: NSPoint(x: s.maxX - 50, y: s.minY + 50), n: 30)
    release(); spin(0.5)
    check("Controller: und zurück -> wieder der erste Bildschirm gemerkt", c.windowFrame == OverlayController.targetFrame(in: s, position: .untenRechts)
          && displaySetting.stored == OverlayController.displayUUID(of: home) && moved.count == before + 2)
} else {
    print("ÜBERSPRUNGEN: nur ein Bildschirm angeschlossen (bildschirmübergreifend in Teil 1 gerechnet)")
}
// Zusammenspiel mit der Diktier-Taste (echter HotkeyMonitor, verdrahtet wie im AppDelegate; Tasten werden direkt eingespeist,
// es wird kein Tasten-Monitor installiert). Diktat-Zähler stehen für DictationController.hotkeyPressed/-Released.
do {
    let ROPT: UInt = 0x40, OPT: UInt = 0x80000, RCMD: UInt = 0x10, CMD: UInt = 0x100000, LOPT: UInt = 0x20, FN: UInt = 0x800000
    for key in HotkeyMonitor.Key.allCases {
        let hk = HotkeyMonitor(key: key)
        var presses = 0, releases = 0, chords = 0
        hk.onPress = { presses += 1 }
        hk.onRelease = { _, _ in releases += 1 }
        hk.onChord = { chords += 1 }
        hk.optionBelongsToMove = { c.pointerEngagedWithFigure }
        // wie AppDelegate: gehaltenes ⌥ gehört bis zum Loslassen dem Umziehen; ⌥ Rechts als Diktier-Taste wird entzogen
        c.onOptionDrag = { hk.noteOptionUsedForMove(); if HotkeyMonitor.doublesAsMoveModifier(hk.key) && hk.isHeld { hk.absorbCurrentPress() } }
        var t = 0.0
        func flags(_ code: UInt16, _ raw: UInt) { t += 0.05; hk.handle(isFlagsChanged: true, keyCode: code, flagsRaw: raw, isRepeat: false, now: t) }
        let keyFlags: UInt
        switch key {
        case .rightOption: keyFlags = OPT | ROPT
        case .rightCommand: keyFlags = CMD | RCMD
        case .rightControl: keyFlags = 0x40000 | key.deviceMask
        case .fn: keyFlags = FN
        }
        let keyDown = (UInt16(key.rawValue), keyFlags)
        let s = home.frame
        let from = c.position
        // A: Zeiger auf der Figur, ⌥ (bei ⌥-Rechts-Diktiertaste: genau diese Taste) drücken, mit ⌥ umziehen, ⌥ und Maus loslassen.
        let h = headGlobal()
        ptr = .init(x: client(h).0, y: client(h).1, down: false); spin(0.15)
        let engaged = c.pointerEngagedWithFigure
        let optCode: UInt16 = key == .rightOption ? 61 : 58, optRaw: UInt = key == .rightOption ? OPT | ROPT : OPT | LOPT
        flags(optCode, optRaw)
        let goal = NSPoint(x: s.minX + s.width * 0.12, y: s.minY + s.height * 0.12)
        grabAndDrag(to: goal)
        let movingA = c.isMoving
        flags(optCode, 0)        // ⌥ los (vor der Maustaste)
        release(); spin(0.45)
        let movedA = c.position != from
        check("Diktier-Taste \(key.label): ⌥ über der Figur + Ziehen zieht um, kein Diktat-Start/-Stopp/-Kürzel",
              engaged && movingA && movedA && presses == 0 && releases == 0 && chords == 0,
              "auf Figur \(engaged), umgezogen \(movedA), Diktat: \(presses)× gedrückt, \(releases)× losgelassen, \(chords)× Kürzel, verschluckt \(hk.swallowedPresses)")
        // B: Diktier-Taste gedrückt, während der Zeiger NICHT auf der Figur liegt (= echtes Diktat), dann mit ⌥ greifen und umziehen.
        ptr = .init(x: -500, y: -500, down: false); spin(0.15)
        flags(keyDown.0, keyDown.1)
        let pressedB = presses == 1
        let h2 = headGlobal()
        ptr = .init(x: client(h2).0, y: client(h2).1, down: false); spin(0.15)   // jetzt auf die Figur
        if key != .rightOption { flags(58, keyDown.1 | OPT | LOPT) }     // zusätzlich ⌥ links fürs Umziehen
        let back = OverlayController.anchorPoint(of: from, in: s)
        grabAndDrag(to: NSPoint(x: back.x + (from.edgeX == 1 ? -50 : 50), y: back.y + (from.edgeY == 1 ? -50 : 50)))
        let movingB = c.isMoving
        if key != .rightOption { flags(58, keyDown.1) }
        release(); spin(0.45)
        flags(keyDown.0, 0)
        let expectRelease = key == .rightOption ? 0 : 1                   // ⌥ Rechts: Druck dem Diktat entzogen
        check("Diktier-Taste \(key.label): gehaltener Diktat-Druck + ⌥-Umziehen -> " + (key == .rightOption ? "Loslassen beendet kein Diktat (entzogen)" : "kein Kürzel, Loslassen normal"),
              pressedB && movingB && c.position == from && releases == expectRelease && chords == 0
              && hk.absorbedPresses == (key == .rightOption ? 1 : 0),
              "zurück \(c.position.rawValue), Diktat: \(presses)× gedrückt, \(releases)× losgelassen, \(chords)× Kürzel, entzogen \(hk.absorbedPresses), übergangen \(hk.ignoredMoveModifierEvents)")
        // C (Nachbesserung Mangel 3): Diktier-Taste gehalten, ⌥ über der Figur, umziehen, Maustaste los, Zeiger weit weg,
        // ERST DANN ⌥ los -> kein Kürzel; anschließend echtes Diktier-Taste + ⌥ außerhalb der Figur -> genau ein Kürzel.
        if key != .rightOption {
            presses = 0; releases = 0; chords = 0
            let fromC = c.position
            flags(keyDown.0, keyDown.1)
            let h3 = headGlobal()
            ptr = .init(x: client(h3).0, y: client(h3).1, down: false); spin(0.15)
            let engagedC = c.pointerEngagedWithFigure
            flags(58, keyDown.1 | OPT | LOPT)                                // ⌥ links über der Figur
            grabAndDrag(to: NSPoint(x: s.midX + 30, y: s.maxY - 40))        // oben-mitte-Feld
            let movingC = c.isMoving
            release(); spin(0.45)                                            // Maustaste los, Zeiger weit weg (-500, -500)
            let awayC = !c.pointerEngagedWithFigure && c.position != fromC
            flags(58, keyDown.1)                                             // ⌥ erst jetzt los
            let chordsAfterRelease = chords
            flags(58, keyDown.1 | OPT | LOPT); flags(58, keyDown.1)          // echtes Kürzel außerhalb der Figur
            let chordsReal = chords
            flags(keyDown.0, 0)
            check("Diktier-Taste \(key.label): ⌥ über der Figur, umgezogen, Zeiger weg, ⌥ erst danach los -> kein Kürzel; danach ⌥ außerhalb = 1 Kürzel",
                  engagedC && movingC && awayC && chordsAfterRelease == 0 && chordsReal == 1 && presses == 1 && releases == 1,
                  "auf Figur \(engagedC), umgezogen nach \(c.position.rawValue), Zeiger weg \(awayC), Kürzel nach ⌥-Loslassen \(chordsAfterRelease), nach echtem Kürzel \(chordsReal)")
            // zurück an die Ausgangsstelle (Ausgangslage für den Rest)
            let back2 = OverlayController.anchorPoint(of: fromC, in: s)
            grabAndDrag(to: NSPoint(x: back2.x + (fromC.edgeX == 1 ? -50 : 50), y: back2.y + (fromC.edgeY == 1 ? -50 : 50)))
            release(); spin(0.45)
        }
        c.onOptionDrag = nil
    }
    // Gemerkte Stelle der Hotkey-Probe zurücksetzen (Ausgangslage für den Rest: unten rechts).
    moved.removeAll(); movedDisplays.removeAll()
}

// Gesperrte Instanz (Grafiktest): gleiche Bewegung, nichts gespeichert.
do {
    setting = PositionSetting(defaults: defaults, restricted: true)
    displaySetting = DisplaySetting(defaults: defaults, restricted: true)
    let before = setting.stored, beforeDisplay = DisplaySetting(defaults: defaults, restricted: false).stored, s = home.frame
    grabAndDrag(to: NSPoint(x: s.midX, y: s.maxY - 40))
    release(); spin(0.4)
    check("Controller: gesperrte Instanz zieht um, speichert aber weder Position noch Bildschirm", c.position == .obenMitte && setting.stored == before
          && DisplaySetting(defaults: defaults, restricted: false).stored == beforeDisplay, "gespeichert bleibt \(before.rawValue) / \(beforeDisplay ?? "nil")")
    setting = PositionSetting(defaults: defaults, restricted: false)
    displaySetting = DisplaySetting(defaults: defaults, restricted: false)
}

// MARK: 2b. Gemerkter Bildschirm beim Aufwachen (echter Controller, echte Bildschirme)
func sleepNow() -> Bool {
    c.setDrive(.none)
    let t0 = Date()
    while (diag("presence") as? String) != "hidden" && Date().timeIntervalSince(t0) < 4 { spin(0.1) }
    return (diag("presence") as? String) == "hidden"
}
func wakeNow() { c.setDrive(.speaking); spin(0.5) }
func onScreen(_ scr: NSScreen) -> Bool { c.windowFrame == c.frame(on: scr, position: c.position) }
let focus = NSScreen.main ?? NSScreen.screens[0]
do {
    c.position = .untenRechts
    // Automatisch: wie bisher der Fokus-Bildschirm.
    _ = sleepNow(); c.pinnedDisplayUUID = nil; wakeNow()
    check("Aufwachen automatisch (nichts gemerkt): Fokus-Bildschirm wie bisher", onScreen(focus), "Panel \(c.windowFrame)")
    let target = NSScreen.screens.first { $0 != focus }
    let targetUUID = target.flatMap { OverlayController.displayUUID(of: $0) }
    if let t = target, let tu = targetUUID {
        _ = sleepNow(); c.pinnedDisplayUUID = tu; wakeNow()
        check("Aufwachen: gemerkter Bildschirm gewinnt vor dem Fokus-Bildschirm", onScreen(t) && (diag("pinnedDisplayAvailable") as? Bool) == true,
              "Panel \(c.windowFrame) auf \(t.localizedName)")
        // Sichtbar umschalten: sofort auf den anderen Bildschirm, Figur taucht dort neu auf.
        let reloc = ft("pinnedRelocations")
        c.pinnedDisplayUUID = OverlayController.displayUUID(of: focus); spin(0.4)
        check("Menü „Bildschirm“ sichtbar umgeschaltet: Panel sofort auf dem gewählten Bildschirm", onScreen(focus) && ft("pinnedRelocations") == reloc + 1)
        c.pinnedDisplayUUID = tu; spin(0.4)
        check("… und zurück", onScreen(t) && ft("pinnedRelocations") == reloc + 2)
        // Notch: gemerkter Bildschirm mit (echter) Notch -> oben-mitte direkt unter der Notch, obwohl der Fokus woanders ist.
        if let n = c.notch(for: t) {
            _ = sleepNow(); c.position = .obenMitte; wakeNow()
            check("Aufwachen oben-mitte auf gemerktem Notch-Bildschirm: unter der Notch", c.windowFrame.maxY == n.panelTop && abs(c.windowFrame.midX - n.midX) <= 0.5
                  && c.sim.notchHalfWidthWorld > 0, "Panel \(c.windowFrame), Notch \(n)")
            c.position = .untenRechts
        } else { print("ÜBERSPRUNGEN: gemerkter Zweitbildschirm hat keine Notch") }
    } else { print("ÜBERSPRUNGEN: nur ein Bildschirm (gemerkter Zweitbildschirm nur in Teil 1 gerechnet)") }
    // Gemerkter Bildschirm gerade nicht angeschlossen -> Fokus, Angabe bleibt; wieder angeschlossen -> sofort wieder dort.
    let ghost = "00000000-0000-4000-8000-0000BUBBLE01"
    let reconnected = target ?? focus
    _ = sleepNow(); c.pinnedDisplayUUID = ghost; wakeNow()
    check("Aufwachen: gemerkter Bildschirm fehlt -> Fokus-Bildschirm, Angabe bleibt gemerkt", onScreen(focus) && c.pinnedDisplayUUID == ghost
          && (diag("pinnedDisplayAvailable") as? Bool) == false, "Panel \(c.windowFrame)")
    _ = sleepNow()
    let realUUID = c.displayUUIDProvider
    c.displayUUIDProvider = { $0 == reconnected ? ghost : realUUID($0) }   // „wieder angeschlossen“ nachgestellt
    wakeNow()
    check("Aufwachen: gemerkter Bildschirm wieder da -> sofort wieder dort", onScreen(reconnected) && (diag("pinnedDisplayAvailable") as? Bool) == true,
          "Panel \(c.windowFrame) auf \(reconnected.localizedName)")
    c.displayUUIDProvider = realUUID
    _ = sleepNow(); c.pinnedDisplayUUID = nil
}
// Zero-Idle danach.
c.setDrive(.none)
spin(2.2)
let d1 = (diag("drawCallbacks") as? Int) ?? -1
spin(1.0)
let d2 = (diag("drawCallbacks") as? Int) ?? -2
check("Zero-Idle: verborgen, View pausiert, keine Marke, keine Monitore, keine draw()-Aufrufe",
      (diag("presence") as? String) == "hidden" && (diag("viewPaused") as? Bool) == true && (diag("windowVisible") as? Bool) == false
      && !c.moveMarkerVisible && (diag("escMonitorsInstalled") as? Bool) == false && d1 == d2 && (diag("drawCallbacksWhileHidden") as? Int) == 0,
      "drawCallbacks \(d1) -> \(d2)")

// Beleg-Rohdaten der Marke für das Umzieh-Belegbild.
if let m = markerShot {
    let url = workDir.appendingPathComponent("marke.png")
    if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(dest, m.image, nil); CGImageDestinationFinalize(dest)
    }
    let info: [String: Any] = ["marke": [m.frame.minX, m.frame.minY, m.frame.width, m.frame.height], "panel": [m.panel.minX, m.panel.minY, m.panel.width, m.panel.height],
                               "bildschirm": [m.screen.minX, m.screen.minY, m.screen.width, m.screen.height], "zeiger": [m.pointer.x, m.pointer.y]]
    try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]).write(to: workDir.appendingPathComponent("marke.json"))
}
// Eigene Farbe (Farb-ID 6): Ziel-Marke in der Wunschfarbe, feste Farben unverändert, ungültige IDs wie Lava.
do {
    func rgb(_ c: CGColor) -> [Int] { (c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? []).prefix(3).map { Int(($0 * 255).rounded()) } }
    let teal = CustomBubbleColor(hex: "#38BDF8")!, dark = CustomBubbleColor(hex: "#1E1B4B")!
    let own = MoveMarker.colors(colorId: 6, customColor: teal), ownDark = MoveMarker.colors(colorId: 6, customColor: dark)
    let p = teal.iconPalette
    check("Ziel-Marke eigene Farbe: Mittelton = Wunschfarbe, heller Rand aufgehellt; dunkle Wahl angehoben; Kobalt/Lava unverändert, ID 9 = Lava",
          rgb(own.0) == [0x38, 0xBD, 0xF8] && rgb(own.1) == [p.light.0, p.light.1, p.light.2].map { Int(($0 * 255).rounded()) }
          && (rgb(ownDark.0).max() ?? 0) >= 114
          && rgb(MoveMarker.colors(colorId: 1, customColor: teal).0) == [60, 125, 250] && rgb(MoveMarker.colors(colorId: 3, customColor: teal).0) == [255, 125, 15]
          && rgb(MoveMarker.colors(colorId: 9, customColor: teal).0) == [255, 125, 15],
          "Marke \(rgb(own.0)) / \(rgb(own.1)), dunkel \(rgb(ownDark.0))")
    c.customColor = teal
    check("Controller reicht Wunschfarbe an Ziel-Marke und Renderer weiter (Diagnose)", (c.diagnostics["customColorHex"] as? String) == "#38BDF8")
}
print(fails == 0 ? "OK: umziehcheck \(total)/\(total)" : "FEHLER: \(fails) von \(total) Prüfungen fehlgeschlagen")
exit(fails == 0 ? 0 : 1)
