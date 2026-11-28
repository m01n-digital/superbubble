import Cocoa
import MetalKit

// Prüft die Display-/Zeitschritt-Korrektur vom 18.11.2026 am unveränderten App-Code (OverlayController.swift,
// BubbleSim.swift, BubbleRenderer.swift werden mitkompiliert), ohne die Lab-App zu starten und ohne ein Fenster zu zeigen:
//   1. Simulationszeit = reale Zeit bei 15/24/30/60/120/240 Hz (produktive frameTiming/advance mit echter BubbleSim)
//   2. lange Pausen/Hänger: begrenzte Arbeit, nichts nachgeholt, Zustand endlich
//   3. unregelmäßige Abstände (fester Seed): Summen stimmen, höchstens maxStepsPerFrame Aufrufe
//   4. verborgener Lifecycle: echter OverlayController, Display-Ereignisse wecken nichts, Observer ohne Leak
// Kein Mikrofon, keine Tasten, keine Zwischenablage, keine Nutzerdaten. Aufruf: displaycheck <Shaders.metal>
let args = CommandLine.arguments
guard args.count == 2, let shaderSource = try? String(contentsOfFile: args[1], encoding: .utf8) else {
    print("Aufruf: displaycheck <Shaders.metal>"); exit(64)
}
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func clock(_ s: BubbleSim) -> Double { s.debugSummary["clock"] as? Double ?? .nan }
func show(_ s: BubbleSim) -> Double { s.debugSummary["showAmount"] as? Double ?? .nan }
func uniformsFinite(_ s: BubbleSim) -> Bool {
    var u = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
    s.fillUniforms(&u, colorId: 0)
    return u.allSatisfy { $0.isFinite }
}
func freshSim() -> BubbleSim {
    let s = BubbleSim()
    s.layout(width: Double(OverlayController.windowSize.width), height: Double(OverlayController.windowSize.height))
    return s
}
/// Wie draw(in:): ein Frame = frameTiming + advance; Eingabe hier synthetisch je Frame (Pegel/Silbe, keine Maus).
func runFrame(_ s: BubbleSim, gap: Double, t: Double) -> OverlayController.FrameTiming {
    let timing = OverlayController.frameTiming(rawGap: gap)
    let lvl = 0.35 + 0.25 * sin(t * 7.0), syl = max(0, sin(t * 11.0))
    s.applyInput(level: lvl, syllable: syl, pitchTilt: 0, mouse: nil, mouseDown: false, nowMs: t * 1000)
    _ = OverlayController.advance(s, by: timing)
    return timing
}

print("== 1. Simulationszeit je Bildtakt (3,0 s real, Figur spricht)")
var showAt1s: [Int: Double] = [:]
for hz in [15, 24, 30, 60, 120, 240] {
    let s = freshSim()
    s.setDrive(.speaking)
    let gap = 1.0 / Double(hz)
    let frames = hz * 3
    var maxSteps = 0, maxStep = 0.0, t = 0.0, finite = true
    var clamped = 0.0   // alte Formel min(0.04, min(0.1, gap)) nur als Vergleichswert
    for f in 0..<frames {
        let timing = runFrame(s, gap: gap, t: t)
        t += gap
        clamped += min(0.04, min(0.1, gap))
        maxSteps = max(maxSteps, timing.steps)
        maxStep = max(maxStep, timing.step)
        if f + 1 == hz { showAt1s[hz] = show(s) }
        if !uniformsFinite(s) { finite = false }
    }
    let ratio = clock(s) / (Double(frames) * gap)
    check(String(format: "%3d Hz: Sim-Zeit/Realzeit = %.6f (alt %.3f), Aufrufe/Frame %d, Teilschritt %.1f ms", hz, ratio, clamped / (Double(frames) * gap), maxSteps, maxStep * 1000),
          abs(ratio - 1) < 1e-9 && maxSteps <= OverlayController.maxStepsPerFrame && maxStep <= OverlayController.maxSimStep + 1e-12)
    check("\(hz) Hz: alle Uniforms endlich, showAmount im Bereich", finite && (-0.05...1.18).contains(show(s)), String(format: "showAmount %.4f", show(s)))
}
check("60/120/240 Hz: genau ein Aufruf je Frame mit vollem Abstand (Verhalten unverändert)",
      [60, 120, 240].allSatisfy { let t = OverlayController.frameTiming(rawGap: 1.0 / Double($0)); return t.steps == 1 && t.step == 1.0 / Double($0) })
let ref = showAt1s[240] ?? .nan
let spread = showAt1s.values.map { abs($0 - ref) }.max() ?? .nan
check(String(format: "Auftauchen nach 1 s real bei 15…240 Hz gleich weit (max. Abweichung zu 240 Hz %.4f)", spread), spread < 0.02,
      showAt1s.sorted { $0.key < $1.key }.map { String(format: "%d Hz %.4f", $0.key, $0.value) }.joined(separator: ", "))

print("== 2. Lange Pausen / Hänger")
for gap in [0.1, 0.2, 1.0, 30.0, 3600.0, Double.infinity, Double.nan, -1.0, 0.0] {
    let s = freshSim()
    s.setDrive(.speaking)
    let c0 = clock(s)
    let tStart = CACurrentMediaTime()
    let timing = runFrame(s, gap: gap, t: 0)
    let cpuMs = (CACurrentMediaTime() - tStart) * 1000
    let advanced = clock(s) - c0
    check(String(format: "Abstand %@: nachgeführt %.1f ms in %d Aufruf(en), %.2f ms Rechenzeit", "\(gap)", advanced * 1000, timing.steps, cpuMs),
          advanced <= OverlayController.maxFrameGap + 1e-12 && timing.steps <= OverlayController.maxStepsPerFrame && uniformsFinite(s))
}

print("== 3. Unregelmäßige Abstände 4…160 ms, 20 s, fester Seed")
do {
    var rng: UInt64 = 0x5DEECE66D
    func next() -> Double { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Double(rng >> 11) / Double(1 << 53) }
    let s = freshSim()
    s.setDrive(.speaking)
    var t = 0.0, expected = 0.0, frames = 0, maxSteps = 0, finite = true, calls = 0
    while t < 20 {
        let gap = 0.004 + next() * 0.156
        let timing = runFrame(s, gap: gap, t: t)
        t += gap; expected += min(gap, OverlayController.maxFrameGap); frames += 1
        maxSteps = max(maxSteps, timing.steps); calls += timing.steps
        if !uniformsFinite(s) { finite = false }
    }
    check(String(format: "%d Frames: Sim-Zeit %.6f s = Summe min(Abstand, 100 ms) %.6f s", frames, clock(s), expected), abs(clock(s) - expected) < 1e-9)
    check("höchstens \(OverlayController.maxStepsPerFrame) Aufrufe je Frame, Zustand endlich", maxSteps <= OverlayController.maxStepsPerFrame && finite,
          String(format: "max %d, Mittel %.2f", maxSteps, Double(calls) / Double(frames)))
    s.setDrive(.none)
    var settled = false, n = 0
    while !settled && n < 600 { let tm = OverlayController.frameTiming(rawGap: 1.0 / 15); settled = OverlayController.advance(s, by: tm).settledHidden; n += 1 }
    check("Abtauchen bei 15 Hz schließt ab", settled, String(format: "nach %.2f s", Double(n) / 15))
}

print("== 4. Verborgener Lifecycle (echter OverlayController, kein Fenster sichtbar)")
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
guard let device = MTLCreateSystemDefaultDevice() else { print("[FEHL] kein Metal-Gerät"); exit(1) }
let renderer = try! BubbleRenderer(device: device, shaderSource: shaderSource)
weak var weakController: OverlayController?
var controller: OverlayController? = OverlayController(renderer: renderer, colorId: 0)
weakController = controller
let panel = app.windows.first { $0 is OverlayPanel }
check("Overlay-Panel gefunden", panel != nil)
func ov(_ k: String) -> Any? { controller?.diagnostics[k] }
func ft(_ k: String) -> Any? { (controller?.diagnostics["frameTiming"] as? [String: Any])?[k] }
let fps0 = ov("preferredFPS") as? Int ?? -1
let nc = NotificationCenter.default
for _ in 0..<3 {
    nc.post(name: NSApplication.didChangeScreenParametersNotification, object: app)
    if let p = panel {
        nc.post(name: NSWindow.didChangeScreenNotification, object: p)
        nc.post(name: NSWindow.didChangeBackingPropertiesNotification, object: p)
    }
}
RunLoop.main.run(until: Date().addingTimeInterval(0.6))
check("Ereignisse empfangen (je 3)", (ft("screenParameterEvents") as? Int) == 3 && (ft("screenChangeEvents") as? Int) == 3 && (ft("backingChangeEvents") as? Int) == 3,
      "\(ft("screenParameterEvents") ?? "-")/\(ft("screenChangeEvents") ?? "-")/\(ft("backingChangeEvents") ?? "-")")
check("verborgen: nichts geweckt", (ov("presence") as? String) == "hidden" && (ov("viewPaused") as? Bool) == true && (ov("windowVisible") as? Bool) == false)
check("verborgen: keine draw()-Aufrufe, keine Physik", (ov("drawCallbacks") as? Int) == 0 && (ov("physicsSteps") as? Int) == 0 && (ft("physicsCalls") as? Int) == 0)
check("verborgen: Bildrate/Bildschirm nicht angefasst", (ov("preferredFPS") as? Int) == fps0 && (ft("frameRateUpdates") as? Int) == 0 && (ft("frameRateSource") as? String) == "none",
      "preferredFPS \(fps0)")
check("Panel-Rahmen unverändert (kein Verschieben)", panel?.frame.origin == .zero)
check("Diagnose: nur Zahlen/kurze Kennungen", (controller?.diagnostics["frameTiming"] as? [String: Any])?.values.allSatisfy { $0 is NSNumber || ($0 as? String).map { ["panel", "fallback", "none"].contains($0) } == true } == true)
controller = nil
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
check("Controller freigegeben (keine Observer-Zyklen)", weakController == nil)
nc.post(name: NSApplication.didChangeScreenParametersNotification, object: app)
check("Ereignis nach Freigabe ohne Absturz", true)

print(failures == 0 ? "ERGEBNIS: alle Prüfungen bestanden" : "ERGEBNIS: \(failures) Prüfung(en) fehlgeschlagen")
exit(failures == 0 ? 0 : 1)
