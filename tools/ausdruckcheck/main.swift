import Foundation
import AVFoundation

// Synthetische Stimmen (48 kHz, 1024er-Puffer wie der Mikrofon-Tap) durch AudioCapture.processForTest.
// Pegel = RMS im Rohsignal (0…1). Annahme für das eingebaute Mikrofon: normales Sprechen ~0,02–0,08,
// Schreien ~0,2–0,5, Flüstern knapp über dem Noise-Gate (0,003).
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String) {
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name) – \(detail)")
}

let rate = 48000.0, frames = 1024
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
var rng: UInt64 = 0x9E3779B97F4A7C15
func noise() -> Float { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: rng >> 11) - (1 << 52)) / Float(1 << 52) }

enum Voice { case speech(rms: Float, bright: Float), shout(rms: Float), noise(rms: Float), silence }

/// Spielt `seconds` Sekunden des Signals ein; liefert Maximum und Mittel von anger/whisper ab `measureFrom`.
func play(_ cap: AudioCapture, _ v: Voice, seconds: Double, measureFrom: Double = 0, t0: inout Double) -> (maxAnger: Double, maxWhisper: Double, endAnger: Double, endWhisper: Double) {
    var maxA = 0.0, maxW = 0.0
    var phase = 0.0
    let n = Int(seconds * rate / Double(frames))
    for b in 0..<n {
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        let p = buf.floatChannelData![0]
        for i in 0..<frames {
            let t = t0 + Double(i) / rate
            // Silbenhülle ~4 Hz (Sprechrhythmus), nie ganz 0.
            let env = Float(0.35 + 0.65 * pow(abs(sin(t * 2 * .pi * 2.1)), 1.5))
            switch v {
            case .speech(let rms, let bright):
                let f0 = 140.0 + 25.0 * sin(t * 3.0)
                phase += 2 * .pi * f0 / rate
                var s: Float = 0
                for h in 1...12 { s += Float(sin(phase * Double(h))) / Float(h) * (h > 4 ? bright : 1) }
                p[i] = s * env * rms * 1.55
            case .shout(let rms):
                // Gepresste Schrei-Stimme: Obertöne plus Rauschanteil (hoher Höhenanteil).
                let f0 = 230.0 + 30.0 * sin(t * 3.0)
                phase += 2 * .pi * f0 / rate
                var s: Float = 0
                for h in 1...16 { s += Float(sin(phase * Double(h))) / Float(h).squareRoot() }
                p[i] = (s * 0.42 + noise() * 0.9) * env * rms
            case .noise(let rms):
                p[i] = noise() * env * rms * 1.9
            case .silence:
                p[i] = noise() * 0.0006
            }
        }
        t0 += Double(frames) / rate
        cap.processForTest(buf)
        if Double(b) * Double(frames) / rate >= measureFrom {
            let l = cap.levels()
            maxA = max(maxA, l.anger); maxW = max(maxW, l.whisper)
        }
    }
    let l = cap.levels()
    return (maxA, maxW, l.anger, l.whisper)
}

func fresh() -> AudioCapture { AudioCapture() }
var t = 0.0

do {
    let c = fresh()
    let r = play(c, .silence, seconds: 3, t0: &t)
    check("Stille: kein Ausdruck", r.maxAnger == 0 && r.maxWhisper == 0, String(format: "anger max %.3f, whisper max %.3f", r.maxAnger, r.maxWhisper))
}
for rms: Float in [0.02, 0.04, 0.06] {
    let c = fresh()
    let r = play(c, .speech(rms: rms, bright: 0.6), seconds: 4, t0: &t)
    check(String(format: "Normales Sprechen (RMS %.2f): Wut bleibt 0", rms), r.maxAnger == 0, String(format: "anger max %.3f", r.maxAnger))
    check(String(format: "Normales Sprechen (RMS %.2f): kein Flüstern", rms), r.maxWhisper < 0.15, String(format: "whisper max %.3f", r.maxWhisper))
}
do {
    let c = fresh()
    let r = play(c, .speech(rms: 0.08, bright: 0.8), seconds: 4, t0: &t)
    check("Laut, aber nicht geschrien (RMS 0,08): Wut höchstens angedeutet", r.maxAnger < 0.15, String(format: "anger max %.3f", r.maxAnger))
}
for rms: Float in [0.25, 0.40] {
    let c = fresh()
    let r = play(c, .speech(rms: rms, bright: 1.0), seconds: 3, measureFrom: 1.0, t0: &t)
    check(String(format: "Schreien (RMS %.2f): Wut steigt spürbar bis ~1", rms), r.maxAnger > 0.85, String(format: "anger max %.3f, am Ende %.3f", r.maxAnger, r.endAnger))
    check(String(format: "Schreien (RMS %.2f): kein Flüstern", rms), r.maxWhisper == 0, String(format: "whisper max %.3f", r.maxWhisper))
    let d = play(c, .silence, seconds: 1.5, t0: &t)
    check(String(format: "Nach dem Schreien (RMS %.2f): klingt in 1,5 s ab", rms), d.endAnger < 0.1, String(format: "anger am Ende %.3f", d.endAnger))
}
do {
    let c = fresh()
    let r = play(c, .shout(rms: 0.30), seconds: 3, measureFrom: 1.0, t0: &t)
    check("Schreien mit scharfer, gepresster Stimme: Wut bis 1,0", r.maxAnger > 0.95, String(format: "anger max %.3f", r.maxAnger))
}
do {
    let c = fresh()
    let r = play(c, .speech(rms: 0.30, bright: 1.0), seconds: 0.12, t0: &t)
    check("Kurzer lauter Knall (0,12 s): keine volle Wut", r.maxAnger < 0.5, String(format: "anger max %.3f", r.maxAnger))
}
for rms: Float in [0.006, 0.010] {
    let c = fresh()
    let r = play(c, .noise(rms: rms), seconds: 3, measureFrom: 1.5, t0: &t)
    check(String(format: "Flüstern (RMS %.3f): Flüster-Wert steigt Richtung 1", rms), r.endWhisper > 0.75, String(format: "whisper am Ende %.3f", r.endWhisper))
    check(String(format: "Flüstern (RMS %.3f): keine Wut", rms), r.maxAnger == 0, String(format: "anger max %.3f", r.maxAnger))
    let s = play(c, .speech(rms: 0.06, bright: 0.6), seconds: 1.2, t0: &t)
    check(String(format: "Flüstern (RMS %.3f) -> normal sprechen: Flüstern endet", rms), s.endWhisper < 0.2, String(format: "whisper am Ende %.3f", s.endWhisper))
}
// Ungültige Samples (NaN/Inf) in einem Puffer dürfen die Erkennung nicht für den Rest der Aufnahme lahmlegen.
for (label, bad) in [("NaN", Float.nan), ("+Inf", Float.infinity), ("-Inf", -Float.infinity)] {
    let c = fresh()
    let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buf.frameLength = AVAudioFrameCount(frames)
    let p = buf.floatChannelData![0]
    for i in 0..<frames { p[i] = Float(sin(Double(i) * 0.05)) * 0.3 }
    p[17] = bad; p[512] = bad
    c.processForTest(buf)
    let l0 = c.levels()
    let finite0 = [l0.level, l0.syllable, l0.tilt, l0.anger, l0.whisper].allSatisfy { $0.isFinite }
    let r = play(c, .speech(rms: 0.30, bright: 1.0), seconds: 2.5, measureFrom: 1.0, t0: &t)
    let l = c.levels()
    let finite = [l.level, l.syllable, l.tilt, l.anger, l.whisper].allSatisfy { $0.isFinite }
    check("Puffer mit \(label)-Samples, danach Schreien: Werte endlich, Wut erholt sich", finite0 && finite && r.maxAnger > 0.85,
          String(format: "anger max %.3f, Pegel %.3f", r.maxAnger, l.level))
    let w = fresh()
    w.processForTest(buf)
    let rw = play(w, .noise(rms: 0.008), seconds: 3, measureFrom: 1.5, t0: &t)
    check("Puffer mit \(label)-Samples, danach Flüstern: Flüstern erholt sich", rw.endWhisper > 0.75, String(format: "whisper am Ende %.3f", rw.endWhisper))
}

// MARK: Leises, langsames Sprechen -> sichtbare Mundbewegung; Stille/Rauschen -> 0
// Kette wie in der App: Puffer -> AudioCapture.levels() (60-Hz-Takt) -> BubbleSim -> Uniforms -> Mundhöhe.
func smD(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
func mixD(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
/// Mundhöhe (Radius y) wie faceMask in Shaders.metal beim Sprechen (lächelnd, wach, ohne Wut/Grübeln) – Spiegel der Shader-Formel.
func mouthRy(talk: Double, whisper: Double, joy: Double) -> Double {
    let baseRy = mixD(0.022, 0.038, joy * 0.85)
    var mRy = max(baseRy, 0.024 + 0.086 * talk)
    if whisper > 0.001 {
        let tw = min(1, talk / max(0.5, 1 - 0.5 * whisper))
        mRy = mixD(mRy, 0.022 + 0.072 * tw, whisper * 0.9)
    }
    return mRy
}
enum Talk { case slowSyllables(Float), silence, noise(Float) }
struct MouthRun { var level: [Double] = [], syl: [Double] = [], talk: [Double] = [], ry: [Double] = [], whisper: [Double] = [], anger: [Double] = [], on: [Bool] = [], pauseAge: [Double] = [] }
/// Langsame Silben: 0,32 s Silbe (weiche Hülle), 0,28 s Pause, nach drei Silben 0,7 s Pause.
func slowEnv(_ t: Double) -> (Float, Bool, Double) {
    let n = Int(t / 2.5), tt = t - Double(n) * 2.5
    if tt > 1.8 { return (0.03, false, tt - 1.8 + 0.28) }
    let u = tt.truncatingRemainder(dividingBy: 0.6)
    if u < 0.32 { return (Float(pow(sin(u / 0.32 * .pi), 1.2)), true, 0) }
    return (0.03, false, u - 0.32)
}
func mouthRun(_ v: Talk, seconds: Double) -> MouthRun {
    let cap = AudioCapture(), sim = BubbleSim()
    sim.layout(width: 640, height: 520)
    var r = MouthRun(), ta = 0.0, phase = 0.0, frame = 0
    var u = [Float](repeating: 0, count: BubbleSim.uniformVec4Count * 4)
    while ta < seconds {
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        let p = buf.floatChannelData![0]
        for i in 0..<frames {
            let t = ta + Double(i) / rate
            switch v {
            case .slowSyllables(let rms):
                let f0 = 135.0 + 20.0 * sin(t * 2.0)
                phase += 2 * .pi * f0 / rate
                var s: Float = 0
                for h in 1...12 { s += Float(sin(phase * Double(h))) / Float(h) * (h > 4 ? 0.5 : 1) }
                p[i] = s * slowEnv(t).0 * rms * 1.55 + noise() * 0.0006
            case .silence: p[i] = noise() * 0.0006
            case .noise(let rms): p[i] = noise() * rms * 1.73   // gleichverteilt: RMS = rms
            }
        }
        ta += Double(frames) / rate
        cap.processForTest(buf)
        while Double(frame + 1) / 60 <= ta {
            let l = cap.levels()
            sim.setDrive(.speaking)
            sim.applyInput(level: l.level, syllable: l.syllable, pitchTilt: l.tilt, anger: l.anger, whisper: l.whisper,
                           mouse: (-500, -500), mouseDown: false, nowMs: Double(frame + 1) * 1000 / 60)
            sim.advanceClock(by: 1.0 / 60)
            _ = sim.physics(1.0 / 60)
            sim.fillUniforms(&u, colorId: 3)
            let e = slowEnv(Double(frame) / 60)
            r.level.append(l.level); r.syl.append(l.syllable); r.anger.append(l.anger)
            r.talk.append(Double(u[86])); r.whisper.append(Double(u[91]))
            r.ry.append(mouthRy(talk: Double(u[86]), whisper: Double(u[91]), joy: Double(u[74])))
            if case .slowSyllables = v { r.on.append(e.1); r.pauseAge.append(e.2) } else { r.on.append(false); r.pauseAge.append(99) }
            frame += 1
        }
    }
    return r
}
/// Je Silbe (ab 2 s): Spitzen von level/syllable/talk und Mund-Hub (höchste Mundhöhe bis 0,45 s nach Silbenbeginn minus Höhe am Beginn).
func perSyllable(_ r: MouthRun) -> (n: Int, minLevel: Double, minSyl: Double, minTalk: Double, minHub: Double, medHub: Double, maxRy: Double) {
    var lv: [Double] = [], sy: [Double] = [], tk: [Double] = [], hub: [Double] = []
    for i in 120..<r.on.count where r.on[i] && !r.on[i - 1] {
        let e = min(r.on.count, i + 27)
        lv.append(r.level[i..<e].max()!); sy.append(r.syl[i..<e].max()!); tk.append(r.talk[i..<e].max()!); hub.append(r.ry[i..<e].max()! - r.ry[i])
    }
    return (hub.count, lv.min() ?? 0, sy.min() ?? 0, tk.min() ?? 0, hub.min() ?? 0, hub.isEmpty ? 0 : hub.sorted()[hub.count / 2], r.ry[120...].max() ?? 0)
}
let normalRef = perSyllable(mouthRun(.slowSyllables(0.04), seconds: 10))
for rms: Float in [0.007, 0.010, 0.015] {
    let r = mouthRun(.slowSyllables(rms), seconds: 10), s = perSyllable(r)
    check(String(format: "Leise, langsam (RMS %.3f): jede Silbe gibt deutlichen Pegel, Silbenwert und Mundöffnung", rms),
          s.n >= 9 && s.minLevel > 0.3 && s.minSyl > 0.5 && s.minTalk > 0.2 && s.minHub > 0.025 && s.medHub > 0.04,
          String(format: "%d Silben, kleinste Spitze: level %.3f, syl %.3f, talk %.3f, Mund-Hub %.4f (Median %.4f; normal RMS 0,04: %.4f)",
                 s.n, s.minLevel, s.minSyl, s.minTalk, s.minHub, s.medHub, normalRef.medHub))
    check(String(format: "Leise, langsam (RMS %.3f): Mund kleiner als bei normalem Sprechen, keine Wut", rms),
          s.maxRy < normalRef.maxRy && r.anger.allSatisfy { $0 == 0 }, String(format: "Mundhöhe max %.4f (normal %.4f)", s.maxRy, normalRef.maxRy))
    // Lange Pause (0,7 s): Pegel fällt nach 0,15 s unter 0,01, am Pausenende ist der Mund zu (kein Zittern).
    var pauseLevel = 0.0, endTalk = 0.0
    for i in 120..<r.on.count where !r.on[i] {
        if r.pauseAge[i] > 0.43 { pauseLevel = max(pauseLevel, r.level[i]) }
        if r.pauseAge[i] > 0.9 { endTalk = max(endTalk, r.talk[i]) }
    }
    check(String(format: "Leise, langsam (RMS %.3f): Pausen ruhig (Pegel ≈ 0, Mund schließt)", rms), pauseLevel < 0.01 && endTalk < 0.02,
          String(format: "Pegel in Pausen max %.4f, talk am Ende langer Pausen max %.4f", pauseLevel, endTalk))
}
for (name, v) in [("Stille", Talk.silence), ("Rauschen RMS 0,0025", Talk.noise(0.0025))] {
    let r = mouthRun(v, seconds: 4)
    check("\(name): Pegel, Silbe, Mund, Flüstern und Wut exakt 0",
          r.level.allSatisfy { $0 == 0 } && r.syl.allSatisfy { $0 == 0 } && r.talk.allSatisfy { $0 == 0 } && r.whisper.allSatisfy { $0 == 0 } && r.anger.allSatisfy { $0 == 0 },
          String(format: "level max %.4f, talk max %.4f", r.level.max() ?? -1, r.talk.max() ?? -1))
}
do {
    // Knapp über dem Noise-Gate (RMS 0,0032): kein Zuschlag, Pegel bleibt unter der Sprech-Schwelle der Figur (0,045).
    let r = mouthRun(.noise(0.0032), seconds: 4)
    check("Rauschen knapp über dem Gate (RMS 0,0032): Figur spricht nicht", (r.level.max() ?? 1) < 0.045 && r.talk.allSatisfy { $0 == 0 },
          String(format: "level max %.4f, talk max %.4f", r.level.max() ?? -1, r.talk.max() ?? -1))
}
print(failures == 0 ? "Ausdrucks-Kennwerte: alle Prüfungen bestanden" : "Ausdrucks-Kennwerte: \(failures) Prüfung(en) NICHT bestanden")
exit(failures == 0 ? 0 : 1)
