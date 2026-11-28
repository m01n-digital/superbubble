import Foundation
import Cocoa

// Positions-Gegenprobe, Teil 2: Geometrie aller 8 Positionen am echten Code (BubbleSim, OverlayController.targetFrame),
// ohne Fenster, ohne App-Start. Prüft je Position: Panel an Kante/Ecke (auch auf versetztem Zweitbildschirm),
// verborgen komplett außerhalb, oben komplett im Panel, Körper klebt an der Anlege-Kante, Gesicht aufrecht (Neigung),
// Gesicht und Symbole zur Bildmitte, Symbole vollständig im Panel (Schreien +29 %, Grübeln, Aha, Hä?), Greifen/Ziehen.
var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
let dt = 1.0 / 60
func f(_ x: Double) -> String { String(format: "%.2f", x) }

// Panelrahmen auf zwei Bildschirmen (Hauptbildschirm, versetzter Zweitbildschirm links oberhalb).
for scr in [NSRect(x: 0, y: 0, width: 2560, height: 1440), NSRect(x: -1920, y: 260, width: 1920, height: 1080)] {
    for p in OverlayPosition.allCases {
        let r = OverlayController.targetFrame(in: scr, position: p), s = OverlayController.windowSize(for: p)
        var ok = r.width == s.width && r.height == s.height && scr.contains(r)
        if p.edgeX == 1 { ok = ok && r.maxX == scr.maxX }
        if p.edgeX == -1 { ok = ok && r.minX == scr.minX }
        if p.edgeX == 0 { ok = ok && abs(r.midX - scr.midX) <= 0.5 }
        if p.edgeY == 1 { ok = ok && r.maxY == scr.maxY }
        if p.edgeY == -1 { ok = ok && r.minY == scr.minY }
        if p.edgeY == 0 { ok = ok && abs(r.midY - scr.midY) <= 0.5 }
        check("Panel \(p.rawValue) an Kante/Ecke (Bildschirm \(Int(scr.minX)),\(Int(scr.minY)))", ok, "\(r)")
    }
}
// Bildschirmwechsel des sichtbaren Panels: falscher Rahmen auf dem neuen Bildschirm wird an dieselbe Kante/Ecke gesetzt,
// ein schon korrekter Rahmen bleibt unangetastet (nil -> kein setFrame, keine Rückkopplung).
do {
    let a = NSRect(x: 0, y: 0, width: 2560, height: 1440), b = NSRect(x: -1496, y: 97, width: 1496, height: 967)
    for p in OverlayPosition.allCases {
        let onA = OverlayController.targetFrame(in: a, position: p)
        // Wie beim Verschieben: Panel landet mit altem Versatz irgendwo auf B (z. B. 214 pt unter der Oberkante).
        let moved = NSRect(x: b.minX + 120, y: b.minY + 310, width: onA.width, height: onA.height)
        let fixed = OverlayController.relocatedFrame(current: moved, screenFrame: b, position: p)
        let want = OverlayController.targetFrame(in: b, position: p)
        let again = fixed.flatMap { OverlayController.relocatedFrame(current: $0, screenFrame: b, position: p) }
        check("Bildschirmwechsel \(p.rawValue): Panel an Kante/Ecke des neuen Bildschirms, danach kein erneutes Setzen",
              fixed == want && again == nil && OverlayController.relocatedFrame(current: want, screenFrame: b, position: p) == nil,
              "\(moved.origin) -> \(fixed.map { "\($0.origin)" } ?? "nil")")
    }
}
check("unten-rechts: Rahmen wie bisher (maxX - 640, minY)",
      OverlayController.targetFrame(in: NSRect(x: 0, y: 0, width: 1440, height: 900), position: .untenRechts) == NSRect(x: 800, y: 0, width: 640, height: 520))
check("unten-rechts: Standard, Panelgröße wie bisher", OverlayPosition.standard == .untenRechts && OverlayController.windowSize(for: .untenRechts) == OverlayController.windowSize)
check("Positions-IDs eindeutig und parsebar", Set(OverlayPosition.allCases.map(\.rawValue)).count == 8
      && OverlayPosition.allCases.allSatisfy { OverlayPosition.parse($0.rawValue) == $0 } && OverlayPosition.parse("mitte") == nil)

for p in OverlayPosition.allCases {
    let sim = BubbleSim()
    sim.position = p
    let size = p.panelSize
    sim.layout(width: size.width, height: size.height)
    let hw = sim.halfWidth, hh = sim.halfHeight
    var u = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
    func headCircle() -> (x: Double, y: Double, r: Double) {
        sim.fillUniforms(&u, colorId: 3)
        return (Double(u[0]), Double(u[1]), Double(u[2]) * 1.06)   // sichtbarer Kopfradius ≈ 1,02 r, etwas Reserve
    }
    let pxPerUnit = size.height / (2 * hh)
    check("\(p.rawValue): Maßstab wie das Original (86,67 pt je Einheit)", abs(pxPerUnit - 520.0 / 6) < 1e-9, f(pxPerUnit))

    let hidden = headCircle()
    let outside = hidden.x - hidden.r > hw || hidden.x + hidden.r < -hw || hidden.y - hidden.r > hh || hidden.y + hidden.r < -hh
    check("\(p.rawValue): verborgen liegt der Kopf vollständig hinter der Kante", outside, "Kopf \(f(hidden.x)),\(f(hidden.y)) r \(f(hidden.r)), Panel ±\(f(hw))×±\(f(hh))")

    var maxTilt = 0.0, finite = true, frame = 0
    func run(_ n: Int, _ drive: BubbleSim.Drive, level: Double = 0, syl: Double = 0, anger: Double = 0, whisper: Double = 0,
             mouse: (Double, Double) = (-500, -500), down: Bool = false) -> Bool {
        var inter = false
        for i in 0..<n {
            sim.setDrive(drive)
            let t = Double(frame) * dt
            inter = sim.applyInput(level: level * (0.6 + 0.4 * sin(t * 7)), syllable: syl * (0.5 + 0.5 * sin(t * 13)), pitchTilt: 0,
                                   anger: anger, whisper: whisper, mouse: mouse, mouseDown: down, nowMs: Double(frame + 1) * 1000 / 60)
            sim.advanceClock(by: dt)
            _ = sim.physics(dt)
            sim.fillUniforms(&u, colorId: 3)
            if !u.allSatisfy({ $0.isFinite }) { finite = false }
            maxTilt = max(maxTilt, abs(sim.debugSummary["tilt"] as? Double ?? 9))
            frame += 1
            _ = i
        }
        return inter
    }
    _ = run(90, .speaking, level: 0.6, syl: 0.8)
    let up = headCircle()
    let inside = up.x - up.r > -hw && up.x + up.r < hw && up.y - up.r > -hh && up.y + up.r < hh
    check("\(p.rawValue): oben liegt der Kopf vollständig im Panel", inside, "Kopf \(f(up.x)),\(f(up.y)) r \(f(up.r))")
    // Körperachse vom Kopf in Körperrichtung trifft die Anlege-Kante (Basis klebt an der Kante/Ecke).
    let d = (x: Double(u[76]), y: Double(u[77]))
    var tEdge = Double.infinity, edgeHit = ""
    if d.x > 1e-6 { let t = (hw - up.x) / d.x; if t < tEdge { tEdge = t; edgeHit = "rechts" } }
    if d.x < -1e-6 { let t = (-hw - up.x) / d.x; if t < tEdge { tEdge = t; edgeHit = "links" } }
    if d.y > 1e-6 { let t = (hh - up.y) / d.y; if t < tEdge { tEdge = t; edgeHit = "oben" } }
    if d.y < -1e-6 { let t = (-hh - up.y) / d.y; if t < tEdge { tEdge = t; edgeHit = "unten" } }
    let want: [String] = (p.edgeX == 1 ? ["rechts"] : p.edgeX == -1 ? ["links"] : []) + (p.edgeY == 1 ? ["oben"] : p.edgeY == -1 ? ["unten"] : [])
    let hit = (x: up.x + d.x * tEdge, y: up.y + d.y * tEdge)
    let nearAnchor = p.edgeX == 0 ? abs(hit.x) < 0.6 * hw : (p.edgeY == 0 ? abs(hit.y) < 0.6 * hh : true)
    check("\(p.rawValue): Körper wächst aus der Anlege-Kante", want.contains(edgeHit) && nearAnchor,
          "Körperachse trifft \(edgeHit) bei \(f(hit.x)),\(f(hit.y)), erwartet \(want.joined(separator: "/"))")
    // Gesicht zur Bildmitte.
    let face = (x: Double(u[80]), y: Double(u[81]))
    let inward = (x: -Double(p.edgeX), y: -Double(p.edgeY))
    check("\(p.rawValue): Gesicht zeigt zur Bildmitte", face.x * inward.x + face.y * inward.y > 0.15, "faceOff \(f(face.x)),\(f(face.y))")

    func symbolsOK(_ name: String) {
        let b = sim.symbolBox, a = sim.symbolAnchor
        let inPanel = b.minX >= -hw && b.maxX <= hw && b.minY >= -hh && b.maxY <= hh
        let c = (x: (b.minX + b.maxX) / 2 - a.x, y: (b.minY + b.maxY) / 2 - a.y)
        var free = true
        if p.edgeY != 0 { free = free && c.y * inward.y > 0 }          // oben -> Symbole unter dem Kopf, unten -> darüber
        // Waagrecht höchstens leicht zur Anlege-Kante versetzt (die Wut-Ader sitzt schon im Original rechts über dem Kopf).
        if p.edgeX != 0 { free = free && c.x * inward.x > -0.3 * sim.symbolRadius }
        check("\(p.rawValue): \(name) – Symbole im Panel auf der freien Seite", inPanel && free && b.maxX > b.minX,
              "x \(f(b.minX))…\(f(b.maxX)), y \(f(b.minY))…\(f(b.maxY)), Mitte rel. Kopf \(f(c.x)),\(f(c.y))")
    }
    _ = run(110, .speaking, level: 1, syl: 1, anger: 1)
    check("\(p.rawValue): Schreien – Kopf +29 %", (sim.debugSummary["headRadius"] as? Double ?? 0) > 0.78 * 1.27)
    let angry = headCircle()
    check("\(p.rawValue): Schreien – Kopf bleibt im Panel", angry.x - angry.r > -hw && angry.x + angry.r < hw && angry.y - angry.r > -hh && angry.y + angry.r < hh,
          "Kopf \(f(angry.x)),\(f(angry.y)) r \(f(angry.r))")
    // Wut drängt Richtung Bildmitte.
    let push = (x: angry.x - up.x, y: angry.y - up.y)
    check("\(p.rawValue): Wut drängt zur Bildmitte", push.x * inward.x + push.y * inward.y > 0.2, "Verschiebung \(f(push.x)),\(f(push.y))")
    symbolsOK("Schreien")
    // Wut-Ader und Dampf einzeln: senkrecht immer zur Bildmitte; an den Seitenmitten auch waagrecht zur freien Seite.
    do {
        let c = sim.angerSymbolCenters, a = sim.symbolAnchor
        let vein = (x: c.vein.x - a.x, y: c.vein.y - a.y), steam = (x: c.steam.x - a.x, y: c.steam.y - a.y)
        var ok = true
        if p.edgeY != 0 { ok = ok && vein.y * inward.y > 0 && steam.y * inward.y > 0 }
        if p.edgeY == 0 { ok = ok && vein.x * inward.x > 0.3 * sim.symbolRadius && steam.x * inward.x > 0.1 * sim.symbolRadius && vein.y > 0 && steam.y > 0 }
        check("\(p.rawValue): Schreien – Wut-Ader und Dampf-Schwerpunkt auf der freien Seite", ok,
              "Ader rel. Kopf \(f(vein.x)),\(f(vein.y)), Dampf \(f(steam.x)),\(f(steam.y))")
    }
    _ = run(80, .speaking, level: 0.25, syl: 0.6, whisper: 1)
    _ = run(150, .thinking)
    symbolsOK("Grübeln")
    sim.startReaction(.aha)
    _ = run(8, .none)
    symbolsOK("Aha")
    _ = run(60, .speaking, level: 0.5, syl: 0.5)
    sim.startReaction(.confused)
    _ = run(12, .none)
    symbolsOK("Hä?")
    // Greifen und Ziehen Richtung Bildmitte im Fenster-Koordinatensystem der Position.
    _ = run(90, .speaking, level: 0.4, syl: 0.4)
    let hc = sim.restHeadWorld, cl = sim.toClient(hc.x, hc.y)
    _ = run(3, .speaking, mouse: (cl.x, cl.y))
    let beforeGrab = sim.symbolAnchor
    let grabbed = run(3, .speaking, mouse: (cl.x, cl.y), down: true)
    let pd = sim.debugSummary["pointerDown"] as? Bool ?? false
    let dragTo = (cl.x + inward.x * 120, cl.y - inward.y * 120)     // Fenster-y zeigt nach unten
    var held = true
    for k in 1...20 {
        let a = Double(k) / 20
        held = held && run(1, .speaking, mouse: (cl.x + (dragTo.0 - cl.x) * a, cl.y + (dragTo.1 - cl.y) * a), down: true)
    }
    let pulled = sim.symbolAnchor                                    // ausgelenkte Kopfmitte (inkl. Knoten)
    let moved = (pulled.x - beforeGrab.x) * inward.x + (pulled.y - beforeGrab.y) * inward.y
    _ = run(60, .speaking, mouse: dragTo)
    check("\(p.rawValue): Greifen am Kopf, Ziehen zur Bildmitte folgt elastisch", grabbed && pd && held && moved > 0.15,
          "gegriffen \(pd), Kopf \(f(moved)) zur Bildmitte gezogen")
    _ = run(240, .none)
    check("\(p.rawValue): Abtauchen endet verborgen", (sim.debugSummary["showAmount"] as? Double ?? 1) == 0)
    check("\(p.rawValue): Gesicht immer aufrecht (|Neigung| ≤ 0,29 rad), alle Werte endlich", maxTilt <= 0.29 + 1e-12 && finite,
          "max |Neigung| \(String(format: "%.3f", maxTilt)) rad")
}
print(fails == 0 ? "OK: positionscheck Geometrie \(total)/\(total)" : "FEHLER: \(fails) von \(total) Prüfungen fehlgeschlagen")
exit(fails == 0 ? 0 : 1)
