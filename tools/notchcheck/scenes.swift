import Foundation

// Deterministische Figur-Szenen (60 Hz) für notchcheck und den Vorher-Dump (tools/notchcheck/dump_main.swift).
// Nutzt nur BubbleSim-Schnittstellen, die es schon im Stand 7103c07 gab, damit „vorher“ und „nachher“ dieselben Eingaben bekommen.

struct Scene { let name: String; let label: String; let u: [Float] }

private let sceneDt = 1.0 / 60

/// Szenen an `position` (oben-mitte oder unten-mitte). Ziehen „gerade“ = senkrecht Richtung Bildmitte.
func scenes(notchWidth: Double = 186, position: OverlayPosition = .obenMitte) -> [Scene] {
    var out: [Scene] = []
    let inward = position.edgeY == -1 ? -1.0 : 1.0     // Fenster-y nach unten: oben-mitte zieht nach unten (+), unten-mitte nach oben
    func run(_ name: String, _ label: String, frames: Int, _ body: (BubbleSim, Int) -> (drive: BubbleSim.Drive, level: Double, syl: Double, anger: Double, mouse: (Double, Double), down: Bool)) {
        let sim = BubbleSim()
        sim.position = position
        sim.layout(width: position.panelSize.width, height: position.panelSize.height)
        sim.notchWidthPoints = position == .obenMitte ? notchWidth : 0
        var u = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
        for k in 0..<frames {
            let i = body(sim, k)
            sim.setDrive(i.drive)
            sim.applyInput(level: i.level, syllable: i.syl, pitchTilt: 0, anger: i.anger, whisper: 0, mouse: i.mouse, mouseDown: i.down,
                           nowMs: Double(k + 1) * 1000 / 60)
            sim.advanceClock(by: sceneDt)
            _ = sim.physics(sceneDt)
        }
        sim.fillUniforms(&u, colorId: 3)
        out.append(Scene(name: name, label: label, u: u))
    }
    let far = (-500.0, -500.0)
    func talk(_ k: Int) -> (Double, Double) { let t = Double(k) * sceneDt; return (0.6 * (0.55 + 0.45 * sin(t * 7.3)), 0.5 + 0.5 * sin(t * 13.1)) }
    run("auftauchen", "Auftauchen", frames: 9) { _, k in let t = talk(k); return (.speaking, t.0, t.1, 0, far, false) }
    run("plappern", "Plappern", frames: 130) { _, k in let t = talk(k); return (.speaking, t.0, t.1, 0, far, false) }
    run("gruebeln", "Grübeln", frames: 260) { _, k in let t = talk(k); return (k < 70 ? .speaking : .thinking, k < 70 ? t.0 : 0, k < 70 ? t.1 : 0, 0, far, false) }
    run("schreien", "Schreien", frames: 200) { _, k in
        let t = Double(k) * sceneDt
        return (.speaking, k < 90 ? talk(k).0 : 0.95, k < 90 ? talk(k).1 : 0.4 + 0.6 * max(0, sin(t * 9)), k < 90 ? 0 : min(1, Double(k - 90) / 30), far, false)
    }
    // Ziehen: Kopf greifen und wie im Grafiktest gerade Richtung Bildmitte ziehen (unter der Dehngrenze), bzw. kräftig seitlich.
    for (name, label, v) in [("ziehen", "Ziehen", (0.0, 195.0 * inward)), ("ziehen-seitlich", "Ziehen seitlich", (200.0, 90.0 * inward)),
                             ("ziehen-links", "Ziehen links", (-210.0, 60.0 * inward))] {
        var head = (0.0, 0.0)
        run(name, label, frames: 130) { sim, k in
            let t = talk(k)
            if k == 70 { let h = sim.restHeadWorld; let c = sim.toClient(h.x, h.y); head = (c.x, c.y) }
            if k < 72 { return (.speaking, t.0, t.1, 0, k < 70 ? far : head, k >= 71) }
            let a = min(1, Double(k - 72) / 12)
            return (.speaking, t.0, t.1, 0, (head.0 + v.0 * a, head.1 + v.1 * a), true)
        }
    }
    // Ruhe: ganz oben, wach, ohne Pegel, vollständig ausgeschwungen (5 s).
    run("ruhe", "Ruhe", frames: 300) { _, _ in (.speaking, 0, 0, 0, far, false) }
    return out
}
