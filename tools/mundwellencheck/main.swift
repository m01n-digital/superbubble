import Foundation

// Mundwellen-Gegenprobe: je Position dasselbe Szenario (Plappern, Schreien, Flüstern, Anstupsen, Ziehen) zweimal durch
// BubbleSim – mit Mund-Ripples (Standard) und mit Original-Ursprung. Geprüft wird an den Uniforms, die der Shader bekommt:
//  1. Jeder neue Sprach-Ripple liegt exakt auf der Mundmitte, die faceMask (Shaders.metal) mit den Uniforms des Frames
//     zeichnet, in dem er ausgelöst wurde (hier unabhängig aus dem Uniform-Array nachgerechnet, nicht über BubbleSim.mouthPaint).
//  2. Er klebt während seiner ganzen Laufzeit an derselben Stelle relativ zu Kopf und Kopfgröße (folgt Wut-Drängen/Auftauchen).
//  3. Alles andere (Körper, Knoten, Mimik, Maus-Ripples, Zeit, Amplitude) ist bitgleich zum Original-Ursprung.
var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func f(_ x: Double, _ d: Int = 4) -> String { String(format: "%.\(d)f", x) }
let dt = 1.0 / 60
let n4 = BubbleSim.uniformVec4Count * 4

/// Mundmitte im Mal-Raum, wie faceMask sie zeichnet – nur aus dem Uniform-Array (Float, wie auf der GPU).
func shaderMouthPaint(_ u: [Float]) -> (x: Double, y: Double) {
    func sm(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
    let faceOff = (u[80], u[81]), tilt = u[82], uTalk = u[86]
    let wShock = u[68], wSmile = u[69], wSleepy = u[70]
    let wSleep = max(0, 1 - wShock - wSmile - wSleepy)
    let awake = min(1, max(0, 1 - wSleep))
    let gaze = (min(0.048, max(-0.048, u[72])) * awake, min(0.048, max(-0.048, u[73])) * awake)
    let think = min(1, max(0, u[89])) * awake
    let anger = min(1, max(0, u[90])) * awake
    let awakeMouth = sm(0.04, 0.20, awake)
    let talk = min(1, max(0, uTalk)) * awakeMouth
    var mY = -0.172 * wShock - 0.155 * wSmile - 0.158 * wSleepy - 0.158 * wSleep - 0.012 * talk
    let scream = sm(0.10, 0.55, anger)
    if scream > 0.001 { mY -= 0.040 * scream }
    // pM = R(-tilt)(paint - faceOff) - gaze*0.38 - (0.030 think, 0.004 think); Mund bei pM = (0, mY)
    let q = (gaze.0 * 0.38 + 0.030 * think, gaze.1 * 0.38 + 0.004 * think + mY)
    let c = cos(tilt), s = sin(tilt)
    return (Double(faceOff.0 + q.0 * c - q.1 * s), Double(faceOff.1 + q.0 * s + q.1 * c))
}

struct Frame { var u: [Float]; var mouth: [Bool]; var age: [Double] }

/// Rückgabe: Uniforms des Startzustands (vor dem ersten Schritt) und je Frame Uniforms + Ripple-Art.
func runScenario(_ p: OverlayPosition, atMouth: Bool) -> (start: [Float], frames: [Frame]) {
    let sim = BubbleSim()
    sim.speechRipplesAtMouth = atMouth
    sim.position = p
    sim.layout(width: p.panelSize.width, height: p.panelSize.height)
    var u = [Float](repeating: 0, count: n4)
    sim.fillUniforms(&u, colorId: 3)
    let start = u
    var out: [Frame] = []
    var frame = 0
    func step(_ drive: BubbleSim.Drive, level: Double = 0, syl: Double = 0, tilt: Double = 0, anger: Double = 0, whisper: Double = 0,
              mouse: (Double, Double) = (-500, -500), down: Bool = false) {
        sim.setDrive(drive)
        sim.applyInput(level: level, syllable: syl, pitchTilt: tilt, anger: anger, whisper: whisper,
                       mouse: mouse, mouseDown: down, nowMs: Double(frame + 1) * 1000 / 60)
        sim.advanceClock(by: dt)
        _ = sim.physics(dt)
        sim.fillUniforms(&u, colorId: 3)
        var mouth = [Bool](), age = [Double]()
        for i in 0..<BubbleSim.rippleSlots {
            let o = sim.rippleOrigin(i)
            mouth.append(o?.mouth ?? false)
            age.append(o?.age ?? -1)
        }
        out.append(Frame(u: u, mouth: mouth, age: age))
        frame += 1
    }
    func voice(_ i: Int, _ base: Double) -> (Double, Double, Double) {
        let t = Double(i) * dt
        return (base * (0.55 + 0.45 * sin(t * 7.3)), 0.5 + 0.5 * sin(t * 13.1), 0.3 * sin(t * 2.2))
    }
    for i in 0..<120 { let v = voice(i, 0.6); step(.speaking, level: v.0, syl: v.1, tilt: v.2) }                                  // Plappern
    for i in 0..<140 { let v = voice(i, 0.95); step(.speaking, level: v.0, syl: v.1, tilt: v.2, anger: min(1, Double(i) / 30)) }  // Schreien
    for i in 0..<90 { let v = voice(i, 0.25); step(.speaking, level: v.0, syl: v.1, tilt: v.2, whisper: min(1, Double(i) / 25)) }  // Flüstern
    for i in 0..<30 { step(.speaking, level: i < 15 ? 0 : 0.6, syl: i < 15 ? 0 : 0.9) }                                        // Pause, Neueinsatz
    // Maus: Anstupsen am Kopf und elastisches Ziehen (Maus-Ripples dürfen sich nicht ändern).
    let h = sim.restHeadWorld, c = sim.toClient(h.x, h.y)
    for _ in 0..<6 { step(.speaking, mouse: (c.x, c.y)) }
    for _ in 0..<4 { step(.speaking, mouse: (c.x, c.y), down: true) }
    for _ in 0..<20 { step(.speaking, mouse: (c.x, c.y)) }
    let inward = (x: -Double(p.edgeX), y: Double(p.edgeY))   // Fenster-y nach unten
    for k in 0..<20 { let a = min(1, Double(k) / 12); step(.speaking, mouse: (c.x + inward.x * 120 * a, c.y + inward.y * 120 * a), down: true) }
    for _ in 0..<60 { step(.speaking, mouse: (c.x + inward.x * 120, c.y + inward.y * 120)) }
    for _ in 0..<200 { step(.none) }
    return (start, out)
}

var allMaxErr = 0.0, allMaxDrift = 0.0
for p in OverlayPosition.allCases {
    let runA = runScenario(p, atMouth: true), A = runA.frames, B = runScenario(p, atMouth: false).frames
    var spawns = 0, maxErr = 0.0, maxDrift = 0.0, oldDist: [Double] = [], mouseRipples = 0, mouseEqual = true
    var otherEqual = true, firstDiff = ""
    var stick: [Int: (x: Double, y: Double)] = [:]   // Slot -> Mal-Raum-Lage beim Entstehen
    for (fi, a) in A.enumerated() {
        let b = B[fi]
        // 3. Alles außer der x/y-Lage von Mund-Ripples bitgleich.
        for k in 0..<n4 {
            let slot = (k - 56) / 4, comp = (k - 56) % 4
            let isMouthXY = k >= 56 && k < 68 && comp < 2 && a.mouth[slot]
            if !isMouthXY && a.u[k].bitPattern != b.u[k].bitPattern {
                if otherEqual { firstDiff = "Frame \(fi), Index \(k): \(a.u[k]) / \(b.u[k])" }
                otherEqual = false
            }
        }
        for i in 0..<BubbleSim.rippleSlots {
            let rx = Double(a.u[56 + 4 * i]), ry = Double(a.u[57 + 4 * i])
            let head = (x: Double(a.u[0]), y: Double(a.u[1])), r = Double(a.u[2])
            if a.age[i] < 0 { stick[i] = nil; continue }
            let fresh = a.age[i] <= dt + 1e-9
            if a.mouth[i] {
                let paint = ((rx - head.x) / r, (ry - head.y) / r)
                if fresh {
                    // 1. Mundmitte aus den Uniforms des Frames davor (mit diesen Werten wurde der Mund gezeichnet, als der
                    //    Ripple ausgelöst wurde), in Welt mit Kopf/Kopfgröße des aktuellen Frames.
                    let prev = fi > 0 ? A[fi - 1].u : runA.start
                    let mp = shaderMouthPaint(prev)
                    let want = (x: head.x + r * mp.x, y: head.y + r * mp.y)
                    let err = hypot(rx - want.x, ry - want.y) / r
                    maxErr = max(maxErr, err)
                    spawns += 1
                    stick[i] = paint
                    // Zum Vergleich: wo derselbe Ripple im Original-Ursprung entstanden wäre.
                    oldDist.append(hypot(Double(b.u[56 + 4 * i]) - want.x, Double(b.u[57 + 4 * i]) - want.y) / r)
                } else if let s0 = stick[i] {
                    // 2. Klebt am Mund: gleiche Lage relativ zu Kopf und Kopfgröße.
                    maxDrift = max(maxDrift, hypot(paint.0 - s0.x, paint.1 - s0.y))
                }
            } else {
                stick[i] = nil
                if fresh && a.u[59 + 4 * i] > 0 {
                    mouseRipples += 1
                    if a.u[56 + 4 * i].bitPattern != b.u[56 + 4 * i].bitPattern || a.u[57 + 4 * i].bitPattern != b.u[57 + 4 * i].bitPattern { mouseEqual = false }
                }
            }
        }
    }
    allMaxErr = max(allMaxErr, maxErr); allMaxDrift = max(allMaxDrift, maxDrift)
    let meanOld = oldDist.isEmpty ? 0 : oldDist.reduce(0, +) / Double(oldDist.count)
    check("\(p.rawValue): Sprach-Ripples entstehen exakt auf der gezeichneten Mundmitte", spawns >= 8 && maxErr < 2e-4,
          "\(spawns) Sprach-Ripples, max. Abstand \(f(maxErr, 6)) Kopfradien (vorher im Mittel \(f(meanOld, 2)) Kopfradien daneben)")
    check("\(p.rawValue): Sprach-Ripples kleben während der Laufzeit am Mund (folgen Kopf und Kopfgröße)", maxDrift < 1e-5,
          "max. Wanderung \(f(maxDrift, 7)) Kopfradien")
    check("\(p.rawValue): Maus-Ripples (Anstupsen, Ziehen) unverändert an der Berührungsstelle", mouseRipples >= 1 && mouseEqual,
          "\(mouseRipples) Maus-/Auftauch-Ripples bitgleich")
    check("\(p.rawValue): alle übrigen Uniforms bitgleich zum Original-Ursprung", otherEqual, firstDiff)
}
print(String(format: "Gesamt: max. Abstand Ripple-Ursprung zu Mundmitte %.2e Kopfradien, max. Wanderung %.2e", allMaxErr, allMaxDrift))
print(fails == 0 ? "OK: mundwellencheck \(total)/\(total)" : "FEHLER: \(fails) von \(total) Prüfungen fehlgeschlagen")
exit(fails == 0 ? 0 : 1)
