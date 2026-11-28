import Foundation
import Cocoa
import Metal

// Positions-Gegenprobe, Teil 3: echter Bildschirmwechsel des SICHTBAREN Panels (echter OverlayController + Renderer).
// Zeigt das eigene Testpanel kurz (Figur taucht auf), versetzt es programmatisch mit falschem Versatz auf jeden anderen
// angeschlossenen Bildschirm und prüft, dass es dort exakt an der gewählten Kante/Ecke sitzt. Danach sofort verborgen.
// Nur ein Bildschirm: wird als übersprungen gemeldet (die Rechnung prüft Teil 2). Aufruf: positionscheck-wechsel <Shaders.metal>
var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1; if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
let screens = NSScreen.screens
guard screens.count >= 2 else { print("ÜBERSPRUNGEN: nur ein Bildschirm angeschlossen (Rechnung in Teil 2 geprüft)"); exit(0) }
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let source = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let renderer = try! BubbleRenderer(device: MTLCreateSystemDefaultDevice()!, shaderSource: source)
let c = OverlayController(renderer: renderer, colorId: 3)
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
func screenOf(_ r: NSRect) -> NSScreen? { screens.max { $0.frame.intersection(r).width * $0.frame.intersection(r).height < $1.frame.intersection(r).width * $1.frame.intersection(r).height } }
for p in [OverlayPosition.obenMitte, .untenRechts, .linksMitte, .obenLinks] {
    c.position = p
    c.setDrive(.speaking)
    spin(0.35)
    let start = c.windowFrame
    guard let from = screenOf(start), let to = screens.first(where: { $0 != from }) else { check("\(p.rawValue): Startbildschirm", false); continue }
    // Falscher Versatz auf dem Zielbildschirm (wie beim Herüberziehen mit erhaltenem Abstand).
    let wrong = NSRect(x: to.frame.minX + 40, y: to.frame.minY + 60, width: start.width, height: start.height)
    let before = (c.diagnostics["frameTiming"] as? [String: Any])?["screenRelocations"] as? Int ?? -1
    c.testOnlyMovePanel(to: wrong)
    spin(0.35)
    let now = c.windowFrame, want = c.frame(on: to, position: p)   // mit echter Notch (MacBook) unter der Notch
    let after = (c.diagnostics["frameTiming"] as? [String: Any])?["screenRelocations"] as? Int ?? -1
    check("\(p.rawValue): sichtbarer Wechsel auf Bildschirm \(Int(to.frame.minX)),\(Int(to.frame.minY)) – Panel an Kante/Ecke", now == want,
          "versetzt auf \(wrong.origin), jetzt \(now.origin), Ziel \(want.origin)")
    check("\(p.rawValue): genau ein Nachsetzen, keine Rückkopplung", after == before + 1, "screenRelocations \(before) -> \(after)")
    // Zurück auf den Startbildschirm, dann verbergen.
    c.testOnlyMovePanel(to: NSRect(x: from.frame.minX + 10, y: from.frame.minY + 10, width: start.width, height: start.height))
    spin(0.3)
    check("\(p.rawValue): zurück auf dem Startbildschirm wieder an Kante/Ecke", c.windowFrame == c.frame(on: from, position: p))
    c.forceHide()
    spin(0.1)
}
check("am Ende verborgen", (c.diagnostics["presence"] as? String) == "hidden" && (c.diagnostics["windowVisible"] as? Bool) == false)
print(fails == 0 ? "OK: positionscheck Bildschirmwechsel \(total)/\(total)" : "FEHLER: \(fails) von \(total) Prüfungen fehlgeschlagen")
exit(fails == 0 ? 0 : 1)
