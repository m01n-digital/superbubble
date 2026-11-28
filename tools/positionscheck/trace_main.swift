import Foundation

// Positions-Gegenprobe, Teil 1: spielt ein festes Ausdrucks-Szenario (Plappern, Schreien, Flüstern, Grübeln, Aha, Hä?,
// Anstupsen, Greifen/Ziehen/Loslassen, Abtauchen) durch BubbleSim und schreibt je Frame die Bits aller Original-Uniforms
// (25 float4) als Hex. Wird einmal mit dem Referenzstand (vor den Positionen) und einmal mit dem aktuellen Stand gebaut;
// beide Ausgaben müssen byte-gleich sein (Position unten rechts = Standard). Nutzt nur die API des Referenzstands.
// Aufruf: positionscheck-trace <ausgabe.txt>
let refVec4 = 25
let sim = BubbleSim()
#if NEU_API
// Nur der aktuelle Stand kennt Mund-Ripples (gewollte Abweichung, geprüft in tools/mundwellencheck): für den Bit-Vergleich
// mit dem Referenzstand auf den Original-Ursprung der Sprach-Ripples zurückschalten. Alles andere muss bitgleich bleiben.
sim.speechRipplesAtMouth = false
#endif
sim.layout(width: 640, height: 520)
var u = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
var out = ""
let dt = 1.0 / 60
var frame = 0
func step(drive: BubbleSim.Drive, level: Double = 0, syl: Double = 0, tilt: Double = 0, anger: Double = 0, whisper: Double = 0,
          mouse: (Double, Double) = (-500, -500), down: Bool = false) {
    sim.setDrive(drive)
    let interactive = sim.applyInput(level: level, syllable: syl, pitchTilt: tilt, anger: anger, whisper: whisper,
                                     mouse: mouse, mouseDown: down, nowMs: Double(frame + 1) * 1000 / 60)
    sim.advanceClock(by: dt)
    let hidden = sim.physics(dt)
    sim.fillUniforms(&u, colorId: 3)
    out += "\(frame) \(hidden ? 1 : 0) \(interactive ? 1 : 0) "
    out += u.prefix(refVec4 * 4).map { String(format: "%08x", $0.bitPattern) }.joined(separator: " ")
    out += "\n"
    frame += 1
}
func voice(_ i: Int, _ base: Double) -> (Double, Double, Double) {
    let t = Double(i) * dt
    return (base * (0.55 + 0.45 * sin(t * 7.3)), 0.5 + 0.5 * sin(t * 13.1), 0.3 * sin(t * 2.2))
}
// Kopf ganz oben in Fensterpunkten (Original-Pose unten rechts).
let halfW = 3 * 640.0 / 520.0
let head = (((halfW - 0.92) / halfW + 1) / 2 * 640, (0.5 - (-1.56) / 6) * 520)

for i in 0..<90 { let v = voice(i, 0.6); step(drive: .speaking, level: v.0, syl: v.1, tilt: v.2) }                       // Plappern
for i in 0..<120 { let v = voice(i, 0.95); step(drive: .speaking, level: v.0, syl: v.1, tilt: v.2, anger: min(1, Double(i) / 30)) } // Schreien
for i in 0..<90 { let v = voice(i, 0.25); step(drive: .speaking, level: v.0, syl: v.1, tilt: v.2, whisper: min(1, Double(i) / 25)) } // Flüstern
for i in 0..<40 { let k = Double(i) / 40; step(drive: .speaking, level: 0.3, syl: 0.4, mouse: (head.0 - 60 + 60 * k, head.1 - 20 * k)) } // Hover
for _ in 0..<4 { step(drive: .speaking, mouse: (head.0, head.1), down: true) }                                           // Anstupsen
for _ in 0..<20 { step(drive: .speaking, mouse: (head.0, head.1)) }
for i in 0..<40 { let k = min(1, Double(i) / 20); step(drive: .speaking, mouse: (head.0 - 150 * k, head.1 - 130 * k), down: true) } // Ziehen
for _ in 0..<40 { step(drive: .speaking, mouse: (head.0 - 150, head.1 - 130)) }                                       // Loslassen
for _ in 0..<120 { step(drive: .thinking) }                                                                            // Grübeln
sim.startReaction(.aha)
for _ in 0..<40 { step(drive: .none) }                                                                                 // Aha + Abtauchen
for i in 0..<60 { let v = voice(i, 0.5); step(drive: .speaking, level: v.0, syl: v.1, tilt: v.2) }
for _ in 0..<30 { step(drive: .thinking) }
sim.startReaction(.confused)
for _ in 0..<20 { step(drive: .none) }
step(drive: .speaking, level: 0.5, syl: 0.5)                                                                           // neues Diktat bricht ab
for _ in 0..<200 { step(drive: .none) }                                                                                // Abtauchen bis verborgen
try! out.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print("Trace: \(frame) Frames")
