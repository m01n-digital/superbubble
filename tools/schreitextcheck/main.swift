import Foundation
import AVFoundation

// Prüfung der abschnittsweisen Großschreibung beim Schreien (unveränderter App-Code: AudioCapture, ShoutText, WhisperService).
//   1. Zeitachse: ruhig / gemischt / laut gesprochene WAVs durch dieselbe Verarbeitung wie das Mikrofon -> Schrei-Fenster
//   1b. Dynamisches Brüllen (synthetisch, Datei- und Live-Weg): Halten über Dellen/Atempausen, Ausstieg bei normaler Rede
//   1c. say-TTS ohne Begrenzer: gebrüllter Satz lückenlos, ruhiger Folgesatz (mit Pause / nahtlos) normal
//   1d. Negativ-Fälle (normal, betont, Flüstern, Stille, Knall, NaN/Inf): kein Schrei-Fenster
//   2. Zuordnung an festen verbose_json-Antworten (Wörter, Segmente, Rückfälle, ß)
//   2b. Wortgrenzen: Segmente, die die Engine mitten im Wort oder vor einem Satzzeichen umbricht, nahtlos zusammensetzen
//   3. Einstellung: Standard an, Ausschalten wird gemerkt, Grafiktest-Instanz speichert nie
//   4. Ende-zu-Ende mit echtem whisper-server auf eigenem Port: ruhig unverändert, laut komplett GROSS, gemischt nur der
//      gebrüllte Satz GROSS, Schalter aus -> unverändert; (e) Wortgrenzen am echten Umbruch der Engine;
//      (f) say-TTS ohne Begrenzer (1c): gebrüllter Satz komplett GROSS, ruhiger Folgesatz normal
// Aufruf: schreitextcheck <arbeitsordner mit ruhig.wav gemischt.wav laut.wav> [<engine> <modell> <vad-modell> <port>]
let a = CommandLine.arguments
var failures = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1; if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")"); fflush(stdout)
}
func fmt(_ iv: [ClosedRange<Double>]) -> String { iv.map { String(format: "%.2f–%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: ", ") }
let work = URL(fileURLWithPath: a[1], isDirectory: true)
let de = Locale(identifier: "de_DE")

// Gesprochene Abschnitte der Test-WAVs (Sekunden): Satz 1, Satz 2, Satz 3; die Test-WAVs liegen bei run.sh dabei.
let sentence = (try? String(contentsOf: work.appendingPathComponent("abschnitte.txt"), encoding: .utf8))?
    .split(separator: "\n").compactMap { l -> ClosedRange<Double>? in
        let p = l.split(separator: " ").compactMap { Double($0) }; return p.count == 2 ? p[0]...p[1] : nil } ?? []
check("Abschnitte der Test-WAVs gelesen", sentence.count == 3, sentence.map { String(format: "%.2f–%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: ", "))

print("== 1. Schrei-Zeitachse (gleiche Verarbeitung wie das Mikrofon)")
var iv: [String: [ClosedRange<Double>]] = [:]
for f in ["ruhig", "gemischt", "laut"] {
    let s = AudioCapture.readWAV16(work.appendingPathComponent("\(f).wav")) ?? []
    iv[f] = AudioCapture.shoutIntervals(samples16k: s)
}
func covers(_ ivs: [ClosedRange<Double>], _ r: ClosedRange<Double>) -> Double { ShoutText.overlapFraction(r.lowerBound, r.upperBound, ShoutText.padded(ivs)) }
check("ruhig: kein Schrei-Fenster", iv["ruhig"]?.isEmpty == true, fmt(iv["ruhig"] ?? []))
if sentence.count == 3 {
    let g = iv["gemischt"] ?? [], l = iv["laut"] ?? []
    check("gemischt: nur der gebrüllte Satz 2 liegt im Schrei-Fenster", covers(g, sentence[1]) > 0.9 && covers(g, sentence[0]) == 0 && covers(g, sentence[2]) == 0,
          "Fenster \(fmt(g)); Überdeckung Satz 1/2/3 \(String(format: "%.2f/%.2f/%.2f", covers(g, sentence[0]), covers(g, sentence[1]), covers(g, sentence[2])))")
    check("laut: alle drei Sätze im Schrei-Fenster", sentence.allSatisfy { covers(l, $0) > 0.9 }, "Fenster \(fmt(l))")
}

print("== 1b. Dynamisches Brüllen: Halten über Schwankungen und Atempausen, Ausstieg erst bei normaler Rede")
// Synthetische Stimme mit Silbenhülle (~4,5 Silben/s, Konsonanten-Dellen bis 20 %), je Abschnitt exakt auf den Ziel-RMS
// normiert. Jeder Fall läuft zweimal durch den App-Code: als 16-kHz-Datei (`shoutIntervals(samples16k:)`, Weg von
// `--transkribiere`) und als Live-Mikrofon (48 kHz, 1024er-Puffer über `processForTest`, Fenster aus `stop()`).
enum Kind { case shout, speech, silence }
struct Part { let sec: Double; let rms: Double; let kind: Kind }
func synth(_ parts: [Part], rate: Double, seed: UInt64) -> [Float] {
    var out: [Float] = [], phase = 0.0, t = 0.0, rng = seed
    func nz() -> Float { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: rng >> 11) - (1 << 52)) / Float(1 << 52) }
    for p in parts {
        let n = Int((p.sec * rate).rounded())
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let tt = t + Double(i) / rate
            switch p.kind {
            case .silence: x[i] = nz() * 0.0006
            case .shout, .speech:
                let f0 = (p.kind == .shout ? 230.0 : 140.0) + 25.0 * sin(tt * 3.0)
                phase += 2 * .pi * f0 / rate
                var s: Float = 0
                for h in 1...12 { s += Float(sin(phase * Double(h))) / Float(h).squareRoot() }
                let syl = Float(0.2 + 0.8 * pow(abs(sin(tt * .pi * 4.5)), 1.2))
                x[i] = (s * 0.5 + nz() * (p.kind == .shout ? 0.8 : 0.25)) * syl
            }
        }
        if p.kind != .silence {
            let r = (x.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(1, n))).squareRoot()
            let g = Float(p.rms / max(r, 1e-9))
            for i in 0..<n { x[i] *= g }
        }
        out += x; t += Double(n) / rate
    }
    return out
}
func toInt16(_ x: [Float]) -> [Int16] { x.map { Int16(max(-1, min(1, $0)) * 32767) } }
/// 16-kHz-Signal linear auf `rate` umrechnen (für den Live-Weg mit echten TTS-Aufnahmen).
func resample16k(_ x: [Float], to rate: Double) -> [Float] {
    let n = Int(Double(x.count) * rate / 16000)
    return (0..<n).map { i in
        let p = Double(i) * 16000 / rate, k = Int(p), f = Float(p - Double(k))
        return k + 1 < x.count ? x[k] * (1 - f) + x[k + 1] * f : x[min(k, x.count - 1)]
    }
}
/// Live-Weg: Puffer wie der Mikrofon-Tap (1024 Frames bei `rate`) mit dem produktiven `AVAudioConverter`-Resampler durch
/// `processForTest`, Fenster aus `stop()` (ohne Engine, ohne Gerät).
func liveIntervals(_ x: [Float], rate: Double = 48000, poison: Set<Int> = []) -> [ClosedRange<Double>] {
    let cap = AudioCapture()
    let fmtIn = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    guard cap.prepareResamplerForTest(inputSampleRate: rate) else { return [0...Double.infinity] }   // fällt in jeder Prüfung auf
    var i = 0, b = 0
    while i < x.count {
        let n = min(1024, x.count - i)
        let buf = AVAudioPCMBuffer(pcmFormat: fmtIn, frameCapacity: AVAudioFrameCount(n))!
        buf.frameLength = AVAudioFrameCount(n)
        let p = buf.floatChannelData![0]
        for k in 0..<n { p[k] = x[i + k] }
        if poison.contains(b) { p[0] = .nan; p[n / 2] = .infinity; p[n - 1] = -.infinity }
        cap.processForTest(buf)
        i += n; b += 1
    }
    return cap.stop().shoutIntervals
}
/// Abgedeckte Sekunden von r in den erweiterten Fenstern (wie ShoutText sie für die Wortentscheidung nutzt).
func coveredSec(_ ivs: [ClosedRange<Double>], _ r: ClosedRange<Double>) -> Double { covers(ivs, r) * (r.upperBound - r.lowerBound) }
func spans(_ parts: [Part]) -> [ClosedRange<Double>] {
    var t = 0.0; return parts.map { p in defer { t += p.sec }; return t...(t + p.sec) }
}
struct Case { let name: String; let parts: [Part]; let loud: ClosedRange<Double>?; let calm: ClosedRange<Double>?; let calmGap: Bool; var loud2: ClosedRange<Double>? = nil }
/// loud: muss lückenlos in genau einem Schrei-Fenster liegen (ab 0,10 s nach Einsatz; Einsatzverzögerung gleicht leadPad aus).
/// calm: normale Rede danach; calmGap = durch eine Pause getrennt (dann 0 s abgedeckt), sonst höchstens 0,15 s Auslauf
/// und ein kurzes erstes ruhiges Wort (0,18 s, „Ja,“/„und“/„So,“) unter der Wortschwelle (50 %). loud2: zweiter gebrüllter Teil in einem eigenen Fenster;
/// die letzten 0,35 s vor loud2 zählen dann nicht zu calm (dort wirkt der bestehende Vorlauf `ShoutText.leadPad` = 0,25 s plus
/// ein Puffer Einsatz-Raster, 64 ms bei 16-kHz-Mikrofonen).
let sil = { (s: Double) in Part(sec: s, rms: 0, kind: .silence) }
let sh = { (s: Double, r: Double) in Part(sec: s, rms: r, kind: .shout) }
let sp = { (s: Double, r: Double) in Part(sec: s, rms: r, kind: .speech) }
func caseLoud(_ parts: [Part], _ from: Int, _ to: Int) -> ClosedRange<Double> { let s = spans(parts); return s[from].lowerBound...s[to].upperBound }
let c1 = [sil(0.5), sh(0.6, 0.30), sh(0.40, 0.08), sil(0.30), sh(0.5, 0.25), sh(0.6, 0.05), sil(0.45), sh(0.5, 0.35), sh(0.30, 0.14), sil(0.20),
          sh(0.4, 0.28), sh(0.5, 0.10), sil(0.25), sh(0.6, 0.30), sil(1.2)]
let c2 = [sil(0.5), sh(1.0, 0.28), sh(0.5, 0.16), sh(0.5, 0.14), sh(0.5, 0.13), sil(1.2)]
let c3a = [sil(0.5), sh(1.2, 0.28), sil(0.8), sh(0.3, 0.13), sh(0.9, 0.28), sil(1.2)]
let c3b = [sil(0.5), sh(1.2, 0.28), sil(1.0), sh(0.3, 0.13), sh(0.9, 0.28), sil(1.2)]
let c4a = [sil(0.5), sh(1.5, 0.30), sh(0.35, 0.065)]
let c4b = [sil(0.5), sh(1.5, 0.30), sh(0.35, 0.065), sil(1.5)]
let c4c = [sil(0.5), sh(1.5, 0.30), sh(0.35, 0.065), sil(0.7), sp(2.5, 0.04), sil(0.5)]
let c5a = [sil(0.5), sh(0.6, 0.30), sh(0.4, 0.09), sil(0.3), sh(0.8, 0.28), sh(0.3, 0.12), sil(0.7), sp(2.5, 0.04), sil(0.7)]
let c5b = [sil(0.5), sh(2.0, 0.30), sp(2.5, 0.04), sil(0.7)]
let c5c = [sil(0.5), sh(2.0, 0.30), sp(2.5, 0.06)]
let c7 = [sil(0.5), sh(1.2, 0.30), sp(0.5, 0.04), sh(1.0, 0.30), sil(1.0)]
let c8 = [sil(0.5), sh(1.5, 0.30), sp(2.5, 0.04), sh(1.5, 0.30), sil(1.0)]
let c9 = [sil(0.5), sh(1.2, 0.30), sil(2.0), sh(1.2, 0.30), sil(1.0)]
let c6 = [sil(0.5), sh(1.5, 0.30), sil(0.7), sp(0.6, 0.04)]
let liveRates: [Double] = [48000, 44100, 16000]
/// Gebrüllter Abschnitt gehalten: lückenlos in einem erweiterten Fenster von 0,10 s nach dem Einsatz (Einsatzverzögerung,
/// gleicht leadPad aus) bis höchstens `loudEndTol` vor dem Ende (Puffer-Raster bzw. leiser Ausklang des letzten Lauts; vor
/// ruhiger Rede endet das Textfenster genau an der Grenze), und das letzte Wort (0,25 s) zu mindestens 80 % abgedeckt.
let loudEndTol = 0.05
func loudHeld(_ pad: [ClosedRange<Double>], _ l: ClosedRange<Double>) -> (Bool, Double) {
    let inOne = pad.contains { $0.lowerBound <= l.lowerBound + 0.10 && $0.upperBound >= l.upperBound - loudEndTol }
    return (inOne, ShoutText.overlapFraction(l.upperBound - 0.25, l.upperBound, pad))
}
func rateLabel(_ r: Double) -> String { r == 44100 ? "44,1 kHz" : "\(Int(r / 1000)) kHz" }
/// Länge eines kurzen ersten ruhigen Wortes („Ja,“, „und“, „So,“ ≈ 180 ms).
let shortWord = 0.18
let cases: [Case] = [
    Case(name: "1 schwankendes Brüllen (Silben 0,25–0,35, Dellen 0,05–0,14 je 0,3–0,6 s, Wortpausen 0,2–0,45 s)", parts: c1, loud: caseLoud(c1, 1, 13), calm: nil, calmGap: true),
    Case(name: "2 abflauendes Weiterbrüllen (0,28 -> 0,16/0,14/0,13 für 1,5 s)", parts: c2, loud: caseLoud(c2, 1, 4), calm: nil, calmGap: true),
    Case(name: "3a Atempause 0,8 s, Teil 2 setzt bei 0,13 -> 0,28 ein", parts: c3a, loud: caseLoud(c3a, 1, 4), calm: nil, calmGap: true),
    Case(name: "3b Atempause 1,0 s, Teil 2 setzt bei 0,13 -> 0,28 ein", parts: c3b, loud: caseLoud(c3b, 1, 4), calm: nil, calmGap: true),
    Case(name: "4a abflauendes letztes Wort (0,35 s bei 0,065) direkt vor Stopp", parts: c4a, loud: caseLoud(c4a, 1, 2), calm: nil, calmGap: true),
    Case(name: "4b abflauendes letztes Wort (0,35 s bei 0,065), dann 1,5 s Stille", parts: c4b, loud: caseLoud(c4b, 1, 2), calm: nil, calmGap: true),
    Case(name: "4c abflauendes letztes Wort (0,35 s bei 0,065), 0,7 s Pause, dann 2,5 s normal (0,04)", parts: c4c, loud: caseLoud(c4c, 1, 2), calm: spans(c4c)[4], calmGap: true),
    Case(name: "5a dynamisches Brüllen -> 0,7 s Pause -> 2,5 s normal (0,04)", parts: c5a, loud: caseLoud(c5a, 1, 5), calm: spans(c5a)[7], calmGap: true),
    Case(name: "5b nahtlos: Brüllen 0,30 -> sofort 2,5 s normal (0,04)", parts: c5b, loud: caseLoud(c5b, 1, 1), calm: spans(c5b)[2], calmGap: false),
    Case(name: "5c nahtlos: Brüllen 0,30 -> sofort 2,5 s normal (0,06), Aufnahme endet im Satz", parts: c5c, loud: caseLoud(c5c, 1, 1), calm: spans(c5c)[2], calmGap: false),
    Case(name: "7 kurzer normaler Einwurf (0,5 s bei 0,04) zwischen Brüllen: bleibt im Fenster", parts: c7, loud: caseLoud(c7, 1, 3), calm: nil, calmGap: true),
    Case(name: "8 Wiedereinstieg: Brüllen -> 2,5 s normal -> Brüllen (zwei Fenster, normal dazwischen)", parts: c8, loud: caseLoud(c8, 1, 1), calm: spans(c8)[2].lowerBound...(spans(c8)[2].upperBound - 0.35), calmGap: false, loud2: spans(c8)[3]),
    Case(name: "9 Stille 2,0 s (über der Haltezeit) zwischen zwei Schreien: Fenster endet vor der Stille", parts: c9, loud: caseLoud(c9, 1, 1), calm: (spans(c9)[2].lowerBound + 0.15)...(spans(c9)[2].upperBound - 0.35), calmGap: true, loud2: spans(c9)[3]),
    Case(name: "6 Brüllen -> 0,7 s Pause -> kurzer ruhiger Schlusssatz (0,6 s bei 0,04) -> Stopp", parts: c6, loud: caseLoud(c6, 1, 1), calm: spans(c6)[3], calmGap: true),
]
var dynSummary: [String] = []
for c in cases {
    let sp16 = spans(c.parts)
    let x16 = synth(c.parts, rate: 16000, seed: 0xC0FFEE)
    let paths: [(String, [ClosedRange<Double>])] = [("Datei 16 kHz", AudioCapture.shoutIntervals(samples16k: toInt16(x16)))]
        + liveRates.map { r in ("Live \(rateLabel(r))", liveIntervals(synth(c.parts, rate: r, seed: 0xC0FFEE), rate: r)) }
    print("   Fall \(c.name)")
    print("     Verlauf: " + zip(c.parts, sp16).map { p, s in String(format: "%.2f–%.2f %@", s.lowerBound, s.upperBound, p.kind == .silence ? "Stille" : String(format: "%@ %.3f", p.kind == .shout ? "laut" : "normal", p.rms)) }.joined(separator: " | "))
    for (label, ivs) in paths {
        let pad = ShoutText.padded(ivs)
        var ok = ivs.allSatisfy { $0.lowerBound.isFinite && $0.upperBound.isFinite }
        var detail = "Fenster \(fmt(ivs)) (erweitert \(fmt(pad)))"
        if let l = c.loud {
            let (inOne, last) = loudHeld(pad, l)
            ok = ok && inOne && last >= 0.8
            detail += String(format: "; gebrüllt %.2f–%.2f: %.1f %% abgedeckt, lückenlos in einem Fenster: %@, letzte 0,25 s %.0f %%", l.lowerBound, l.upperBound,
                             covers(ivs, l) * 100, inOne ? "ja" : "NEIN", last * 100)
        }
        if let l2 = c.loud2 {
            let core = (l2.lowerBound + 0.10)...l2.upperBound
            let own = pad.contains { $0.lowerBound <= core.lowerBound && $0.upperBound >= core.upperBound && $0.lowerBound > (c.calm?.lowerBound ?? 0) }
            ok = ok && own
            detail += String(format: "; zweiter Teil %.2f–%.2f: %.1f %% abgedeckt, eigenes Fenster: %@", l2.lowerBound, l2.upperBound, covers(ivs, l2) * 100, own ? "ja" : "NEIN")
        }
        if let k = c.calm {
            let sec = coveredSec(ivs, k), first = covers(ivs, k.lowerBound...(k.lowerBound + shortWord))
            let calmOK = c.calmGap ? sec == 0 : (sec <= 0.15 && first < ShoutText.minOverlap)
            ok = ok && calmOK
            detail += String(format: "; normal %.2f–%.2f: %.2f s groß (erstes 0,18-s-Wort %.0f %%)", k.lowerBound, k.upperBound, sec, first * 100)
        }
        check("1b Fall \(c.name.split(separator: " ").first!) [\(label)]", ok, detail)
        dynSummary.append("\(c.name.split(separator: " ").first!) \(label): \(ok ? "OK" : "FEHL")")
    }
}

print("== 1c. Realistische say-TTS-Dynamik ohne Begrenzer (natürliche Silben, Konsonanten, Wortpausen)")
// Gebrüllter Satz nur spitzennormiert (Spitze 0,98, kein tanh-Limiter, keine +12 dB), ruhiger Satz −12 dB.
func loadF(_ n: String) -> [Float]? { AudioCapture.readWAV16(work.appendingPathComponent(n)).map { $0.map { Float($0) / 32767 } } }
func peakNorm(_ x: [Float], _ peak: Float) -> [Float] { let m = x.map(abs).max() ?? 1; return x.map { $0 * peak / max(m, 1e-6) } }
func voicedSpan(_ x: [Float], offset: Double) -> ClosedRange<Double>? {
    // Erster bis letzter 10-ms-Block über RMS 0,01 (gesprochener Teil ohne die Stille, die `say` an den Rändern erzeugt).
    var first: Int?, last: Int?
    for b in 0..<(x.count / 160) {
        let s = x[(b * 160)..<(b * 160 + 160)]
        if (s.reduce(0) { $0 + $1 * $1 } / 160).squareRoot() > 0.01 { if first == nil { first = b }; last = b }
    }
    guard let f = first, let l = last else { return nil }
    return (offset + Double(f) * 0.01)...(offset + Double(l + 1) * 0.01)
}
func rmsOf(_ x: [Float]) -> Double { (x.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count))).squareRoot() }
let ttsPairs: [(String, String, String)] = [("Anna", "s2.wav", "s3.wav"), ("Eddy", "d1.wav", "d2.wav")]
for (voice, loudF, calmF) in ttsPairs {
    guard let l0 = loadF(loudF), let c0 = loadF(calmF) else { check("1c TTS \(voice): \(loudF)/\(calmF) vorhanden", false); continue }
    let loudX = peakNorm(l0, 0.98), calmX = c0.map { $0 * Float(pow(10.0, -12.0 / 20)) }
    for (layout, gapSec) in [("0,7 s Pause", 0.7), ("nahtlos", 0.0)] {
        let lead = [Float](repeating: 0, count: 8000), gap = [Float](repeating: 0, count: Int(gapSec * 16000)), tail = [Float](repeating: 0, count: 11200)
        let x = lead + loudX + gap + calmX + tail
        let loudVo = voicedSpan(loudX, offset: 0.5)!, calmVo = voicedSpan(calmX, offset: 0.5 + Double(loudX.count + gap.count) / 16000)!
        let ivs = AudioCapture.shoutIntervals(samples16k: toInt16(x))
        let name = "tts-\(voice.lowercased())-\(gapSec > 0 ? "pause" : "nahtlos")"
        _ = AudioCapture.writeWAV(samples: toInt16(x), sampleRate: 16000, to: work.appendingPathComponent("\(name).wav"))
        try? String(format: "%.3f %.3f\n%.3f %.3f", loudVo.lowerBound, loudVo.upperBound, calmVo.lowerBound, calmVo.upperBound)
            .write(to: work.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        let pad = ShoutText.padded(ivs)
        let (inOne, last) = loudHeld(pad, loudVo)
        let calmSec = coveredSec(ivs, calmVo), first = covers(ivs, calmVo.lowerBound...(calmVo.lowerBound + shortWord))
        let ok = inOne && last >= 0.8 && calmSec <= 0.15 && first < ShoutText.minOverlap
        check("1c TTS \(voice) \(layout): gebrüllter Satz lückenlos GROSS, ruhiger Satz normal", ok,
              String(format: "gebrüllt RMS %.3f (Spitze 0,98, ohne Begrenzer) %.2f–%.2f: %.1f %% abgedeckt, in einem Fenster: %@ (letzte 0,25 s %.0f %%); ruhig RMS %.3f %.2f–%.2f: %.2f s groß (erstes 0,18-s-Wort %.0f %%); Fenster %@",
                     rmsOf(loudX), loudVo.lowerBound, loudVo.upperBound, covers(ivs, loudVo) * 100, inOne ? "ja" : "NEIN", last * 100,
                     rmsOf(calmX), calmVo.lowerBound, calmVo.upperBound, calmSec, first * 100, fmt(ivs)))
    }
}

// Kurze ruhige Anfangswörter direkt hinter dem gebrüllten Satz (Gegenprüfung 30.11.2026: „JA,“, „UND“, „SO,“).
// Aufbau wie in der Gegenprüfung: erst auf die Spitze skalieren (gebrüllt 0,98, ruhig 0,23), dann die Randstille von `say`
// in 5-ms-Blöcken (RMS ≤ 0,010) abschneiden; dazwischen 0 bzw. 20 ms Pause. Die Dateien dienen auch dem Ende-zu-Ende-Teil (f).
func trimmed(_ x: [Float]) -> [Float] {
    let blocks = stride(from: 0, to: max(0, x.count - 80), by: 80).filter { b in (x[b..<(b + 80)].reduce(0) { $0 + $1 * $1 } / 80).squareRoot() > 0.010 }
    guard let f = blocks.first, let l = blocks.last else { return x }
    return Array(x[f..<(l + 80)])
}
let kurzWords: [(String, String)] = [("ja", "Ja, wir machen morgen in aller Ruhe weiter."), ("und", "und dann machen wir morgen in Ruhe weiter."),
                                     ("so", "So, ich mache morgen in aller Ruhe weiter.")]
if let l0 = loadF("s2.wav") {
    let loudX = trimmed(peakNorm(l0, 0.98))
    for (w, _) in kurzWords {
        guard let k0 = loadF("k-\(w).wav") else { check("1c kurz: k-\(w).wav vorhanden", false); continue }
        let calmX = trimmed(peakNorm(k0, 0.23))
        for gapMs in [0, 20] {
            let x = [Float](repeating: 0, count: 8000) + loudX + [Float](repeating: 0, count: gapMs * 16) + calmX + [Float](repeating: 0, count: 16000)
            let calmAt = 0.5 + Double(loudX.count + gapMs * 16) / 16000
            // Ende des Schreis = letzter 10-ms-Block über RMS 0,03 (über normaler Sprechlautstärke); dahinter liegt bei `say`
            // nur noch Beinahe-Stille (RMS ~0,008) bis zum ruhigen Satz.
            let loudEnd = (0..<(loudX.count / 160)).last { b in (loudX[(b * 160)..<(b * 160 + 160)].reduce(0) { $0 + $1 * $1 } / 160).squareRoot() > 0.03 }
                .map { Double($0 + 1) * 0.01 } ?? Double(loudX.count) / 16000
            let loudR = 0.5...(0.5 + loudEnd), firstR = calmAt...(calmAt + shortWord)
            let name = "kurz-\(w)-\(gapMs)"
            _ = AudioCapture.writeWAV(samples: toInt16(x), sampleRate: 16000, to: work.appendingPathComponent("\(name).wav"))
            var detail: [String] = [], ok = true
            for (label, ivs) in [("Datei", AudioCapture.shoutIntervals(samples16k: toInt16(x)))] + [48000.0, 44100].map({ r in
                ("Live \(rateLabel(r))", liveIntervals(resample16k(x, to: r), rate: r)) }) {
                let (inOne, last) = loudHeld(ShoutText.padded(ivs), loudR)
                let first = covers(ivs, firstR)
                ok = ok && inOne && last >= 0.8 && first < ShoutText.minOverlap
                detail.append(String(format: "%@: gebrüllt bis %.3f: %.1f %% in einem Fenster %@ (letzte 0,25 s %.0f %%), „%@“ (0,18 s ab %.3f) %.0f %%, Fenster %@", label, loudR.upperBound, covers(ivs, loudR) * 100,
                                     inOne ? "ja" : "NEIN", last * 100, w, calmAt, first * 100, fmt(ivs)))
            }
            check("1c kurzes ruhiges Anfangswort „\(w)“ nach \(gapMs) ms Pause: bleibt normal, gebrüllter Satz voll GROSS", ok, detail.joined(separator: " | "))
        }
    }
} else { check("1c kurz: s2.wav vorhanden", false) }

print("== 1d. Negativ-Fälle und Sicherheit: kein Schrei-Fenster, keine nicht endlichen Werte")
let negatives: [(String, [Part])] = [
    ("normales Sprechen RMS 0,02", [sil(0.3), sp(4, 0.02), sil(0.5)]),
    ("normales Sprechen RMS 0,04", [sil(0.3), sp(4, 0.04), sil(0.5)]),
    ("normales Sprechen RMS 0,06", [sil(0.3), sp(4, 0.06), sil(0.5)]),
    ("betontes normales Sprechen RMS 0,08", [sil(0.3), sp(4, 0.08), sil(0.5)]),
    ("wechselnd normal 0,03/0,08 mit Pausen", [sil(0.3), sp(0.8, 0.03), sp(0.6, 0.08), sil(0.4), sp(0.8, 0.06), sp(0.5, 0.08), sil(0.6), sp(1.0, 0.04)]),
    ("Flüstern RMS 0,006", [sil(0.3), sp(4, 0.006), sil(0.5)]),
    ("Stille", [sil(4)]),
    ("kurzer lauter Knall 0,12 s bei RMS 0,30", [sil(1), sh(0.12, 0.30), sil(1.5)]),
    ("Knall 0,12 s bei RMS 0,30 mitten in normaler Rede", [sil(0.3), sp(1.5, 0.04), sh(0.12, 0.30), sp(1.5, 0.04), sil(0.5)]),
    ("Knall 0,12 s bei RMS 0,30 nach 3 s betontem Sprechen (0,08)", [sil(0.3), sp(3, 0.08), sh(0.12, 0.30), sp(1.0, 0.08), sil(0.5)]),
]
for (label, parts) in negatives {
    let a16 = AudioCapture.shoutIntervals(samples16k: toInt16(synth(parts, rate: 16000, seed: 7)))
    let live = liveRates.map { r in liveIntervals(synth(parts, rate: r, seed: 7), rate: r) }
    check("1d \(label): 0 Schrei-Fenster (Datei und live 48/44,1/16 kHz)", a16.isEmpty && live.allSatisfy { $0.isEmpty },
          "Datei \(fmt(a16)) / live \(live.map(fmt).joined(separator: " / "))")
}
do {
    // NaN/Inf-Puffer mitten im Brüllen und mitten in normaler Rede (Live-Weg; die Datei-Achse kennt nur Int16).
    let loudX = synth(c1, rate: 48000, seed: 9), calmX = synth([sil(0.3), sp(3, 0.04), sil(0.5)], rate: 48000, seed: 9)
    let pl = liveIntervals(loudX, poison: [40, 41, 90]), pc = liveIntervals(calmX, poison: [20, 60])
    let finite = (pl + pc).allSatisfy { $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.upperBound >= $0.lowerBound }
    let l = caseLoud(c1, 1, 13), pad = ShoutText.padded(pl)
    check("1d NaN/Inf-Puffer im Brüllen: Fenster endlich, Halten unverändert lückenlos", finite && pad.contains { $0.lowerBound <= l.lowerBound + 0.10 && $0.upperBound >= l.upperBound }, fmt(pl))
    check("1d NaN/Inf-Puffer in normaler Rede: 0 Schrei-Fenster", pc.isEmpty, fmt(pc))
}

print("== 1e. Regressionen aus der Gegenprüfung (Knall nach langem Schrei, Rückblick-Grenze, Textgrenze)")
check("ShoutTracker.textTailPad entspricht ShoutText.tailPad (Textgrenze exakt am Übergang)", ShoutTracker.textTailPad == ShoutText.tailPad,
      "\(ShoutTracker.textTailPad) / \(ShoutText.tailPad)")
/// Schrei-Fenster einer Teilaufnahme (erste `n` Samples bei `rate`): Datei-Weg bei 16 kHz, sonst Live-Weg mit Konverter.
func windowsOf(_ x: [Float], rate: Double) -> [ClosedRange<Double>] {
    rate == 0 ? AudioCapture.shoutIntervals(samples16k: toInt16(x)) : liveIntervals(x, rate: rate)
}
let allPaths: [(String, Double)] = [("Datei 16 kHz", 0)] + liveRates.map { ("Live \(rateLabel($0))", $0) }
// Blocker 1: 10 s Brüllen, 3 s normal (bzw. 3 s Stille + 3 s normal), Knall 0,12 s bei 0,30, 1 s normal -> nur das erste Fenster.
let knallCases: [(String, [Part], Int)] = [
    ("Knall nach 10 s Brüllen + 3 s normal", [sil(0.5), sh(10, 0.30), sp(3, 0.04), sh(0.12, 0.30), sp(1, 0.04)], 1),
    ("Knall nach 10 s Brüllen + 3 s Stille + 3 s normal", [sil(0.5), sh(10, 0.30), sil(3), sp(3, 0.04), sh(0.12, 0.30), sp(1, 0.04)], 1),
    ("Kontrolle: zwei echte Schreie (10 s, 3 s normal, 1,2 s)", [sil(0.5), sh(10, 0.30), sp(3, 0.04), sh(1.2, 0.30), sp(1, 0.04)], 2),
]
for (label, parts, want) in knallCases {
    var got: [String] = [], ok = true
    for (pl, r) in allPaths {
        let ivs = windowsOf(synth(parts, rate: r == 0 ? 16000 : r, seed: 11), rate: r)
        ok = ok && ivs.count == want && ivs.allSatisfy { $0.lowerBound.isFinite && $0.upperBound.isFinite }
        got.append("\(pl): \(fmt(ivs))")
    }
    check("1e \(label): genau \(want) Fenster", ok, got.joined(separator: " | "))
}
// Blocker 2: 48 kurze Spitzen (je 45 ms bei 0,30, 150 ms bei 0,05), dann 1,2 s Brüllen. Bestätigung = kürzeste Teilaufnahme mit
// Fenster (Binärsuche über Puffergrenzen); der Fensteranfang darf höchstens `onsetLookback` davor liegen.
var peakParts = [sil(0.5)]
for _ in 0..<48 { peakParts += [sh(0.045, 0.30), sp(0.15, 0.05)] }
let peakOnly = peakParts + [sil(1.0)]
peakParts += [sh(1.2, 0.30), sil(1.0)]
for (pl, r) in allPaths {
    let rate = r == 0 ? 16000 : r, step = r == 0 ? AudioCapture.fileChunk16k : 1024
    let x = synth(peakParts, rate: rate, seed: 13)
    let full = windowsOf(x, rate: r), none = windowsOf(synth(peakOnly, rate: rate, seed: 13), rate: r)
    var lo = 1, hi = (x.count + step - 1) / step   // Puffer-Anzahl: hi hat ein Fenster, lo-1 keines
    if full.isEmpty { lo = hi + 1 }
    while lo < hi { let mid = (lo + hi) / 2; if windowsOf(Array(x[0..<min(x.count, mid * step)]), rate: r).isEmpty { lo = mid + 1 } else { hi = mid } }
    let confirm = Double(min(x.count, hi * step)) / rate
    let start = full.first?.lowerBound ?? .infinity
    check("1e Rückblick beim Einstieg höchstens onsetLookback (1,5 s) vor der Bestätigung [\(pl)]",
          full.count == 1 && start >= confirm - ShoutTracker.onsetLookback - 0.03,
          String(format: "Kontrolle nur Spitzen (nicht bewertet): %@; mit Schrei: %@, Bestätigung %.3f s, Rückblick %.3f s (Schrei ab %.3f s)",
                 none.isEmpty ? "0 Fenster" : fmt(none), fmt(full), confirm, confirm - start, spans(peakParts)[97].lowerBound))
}

print("== 2. Zuordnung an festen verbose_json-Antworten")
func seg(_ text: String, _ s: Double, _ e: Double, words: [(String, Double, Double)]?) -> [String: Any] {
    var d: [String: Any] = ["text": text, "start": s, "end": e]
    if let w = words { d["words"] = w.map { ["word": $0.0, "start": $0.1, "end": $0.2] } }
    return d
}
// Wie whisper-server mit --vad: Segmentzeiten in der Aufnahme, Token-Zeiten im verdichteten Audio.
let testTimeline: ShoutText.Timeline = .silero([
    .init(original: 0.5...2.0, processed: 0.0...1.5),
    .init(original: 3.0...5.0, processed: 1.7...3.7),
    .init(original: 6.0...7.5, processed: 4.2...5.7),
])
let segs: [[String: Any]] = [
    seg(" Ich bin ganz ruhig.", 0.5, 2.0, words: [(" Ich", 0.0, 0.3), (" bin", 0.3, 0.6), (" ganz", 0.6, 0.9), (" ruh", 0.9, 1.1), ("ig", 1.1, 1.3), (".", 1.3, 1.4)]),
    seg(" Jetzt reicht es, du Straße!", 3.0, 5.0, words: [(" Jetzt", 1.7, 2.0), (" reicht", 2.0, 2.4), (" es", 2.4, 2.6), (",", 2.6, 2.7), (" du", 2.7, 2.9), (" Stra", 2.9, 3.2), ("ße", 3.2, 3.4), ("!", 3.4, 3.6)]),
    seg(" Und wieder leise.", 6.0, 7.5, words: [(" Und", 4.2, 4.5), (" wieder", 4.5, 4.9), (" leise", 4.9, 5.4), (".", 5.4, 5.5)])
]
let plain = segs.map { ($0["text"] as! String) + "\n" }.joined()
let resp: [String: Any] = ["text": plain, "segments": segs]
let plainJoined = ShoutText.plainText(plain)
check("ohne Schrei-Fenster: Text unverändert", ShoutText.compose(json: resp, shout: [], timeline: testTimeline)?.text == plainJoined)
let mixed = ShoutText.compose(json: resp, shout: [3.1...5.0], timeline: testTimeline)
check("gemischt: nur der gebrüllte Abschnitt GROSS (ß -> SS), über Wortzeiten",
      mixed?.text == "Ich bin ganz ruhig. JETZT REICHT ES, DU STRASSE! Und wieder leise." && mixed?.mode == "woerter", mixed?.text ?? "nil")
let all = ShoutText.compose(json: resp, shout: [0.4...7.6], timeline: testTimeline)
check("komplett gebrüllt: alles GROSS", all?.text == plainJoined.uppercased(with: de), all?.text ?? "nil")
// Schrei setzt mitten im Satz ein: nur die Wörter ab dem Einsatz.
let inner = ShoutText.compose(json: resp, shout: [4.15...5.0], timeline: testTimeline)
check("Einsatz mitten im Segment: nur die Wörter ab dem Einsatz GROSS", inner?.text == "Ich bin ganz ruhig. Jetzt reicht es, DU STRASSE! Und wieder leise.", inner?.text ?? "nil")
// Token passen nicht zum Segment-Text -> Segment-Ebene.
var bad = segs; bad[1] = seg(" Jetzt reicht es, du Straße!", 3.0, 5.0, words: [(" Jetzt", 1.7, 2.0), (" reich", 2.0, 2.4)])
let segLevel = ShoutText.compose(json: ["text": plain, "segments": bad], shout: [3.1...5.0], timeline: testTimeline)
check("Token unvollständig: Rückfall auf Segment-Ebene", segLevel?.text == "Ich bin ganz ruhig. JETZT REICHT ES, DU STRASSE! Und wieder leise." && segLevel?.mode == "gemischt", segLevel?.text ?? "nil")
var noWords = segs.map { s -> [String: Any] in var d = s; d.removeValue(forKey: "words"); return d }
check("ohne words: Segment-Ebene", ShoutText.compose(json: ["text": plain, "segments": noWords], shout: [3.1...5.0])?.mode == "segmente")
noWords[0]["start"] = "kaputt"
check("unlesbare Zeitstempel: nil (Aufrufer nimmt unveränderten Text)", ShoutText.compose(json: ["text": plain, "segments": noWords], shout: [3.1...5.0]) == nil)
check("keine Segmente: nil", ShoutText.compose(json: ["text": plain], shout: [3.1...5.0]) == nil)
check("Segmente passen nicht zum Text: nil", ShoutText.compose(json: ["text": "ganz anderer Text\n", "segments": segs], shout: [3.1...5.0]) == nil)
// Grenzfall aus der Gegenprüfung: zwei Fenster überlappen erst nach der Erweiterung -> nur einmal zählen.
let twoWin: [ClosedRange<Double>] = [0.65...0.82, 0.90...1.07]
let merged = ShoutText.padded(twoWin)
check("überlappende Fenster werden vereinigt", merged.count == 1 && abs(merged[0].lowerBound - 0.40) < 1e-9 && abs(merged[0].upperBound - 1.17) < 1e-9,
      fmt(merged))
let calm: [String: Any] = ["text": " ruhig\n", "segments": [seg(" ruhig", 0.0, 2.0, words: nil)]]
check("überlappende Fenster zählen nicht doppelt (38,5 % < 50 % -> bleibt klein)",
      ShoutText.compose(json: calm, shout: twoWin)?.text == "ruhig" && abs(ShoutText.overlapFraction(0, 2, merged) - 0.385) < 1e-9,
      String(format: "Überdeckung %.3f, Text %@", ShoutText.overlapFraction(0, 2, merged), ShoutText.compose(json: calm, shout: twoWin)?.text ?? "nil"))
// Grenzfall: ein Wort hat ein unplausibles Ende außerhalb des Segments; die Originalzeiten werden geprüft.
let midBad: [String: Any] = ["text": " eins zwei drei\n", "segments": [seg(" eins zwei drei", 10.0, 12.0,
    words: [(" eins", 10.0, 10.5), (" zwei", 10.5, 20.0), (" drei", 11.0, 11.4)])]]
let midBadOut = ShoutText.compose(json: midBad, shout: [19.2...20.4])
check("fehlerhafter mittlerer Wortzeitstempel: ganzes Segment entscheidet (nichts GROSS)",
      midBadOut?.text == "eins zwei drei" && midBadOut?.mode == "segmente", "\(midBadOut?.text ?? "nil") (\(midBadOut?.mode ?? "-"))")
let backwards: [String: Any] = ["text": " eins zwei drei\n", "segments": [seg(" eins zwei drei", 10.0, 12.0,
    words: [(" eins", 10.0, 10.5), (" zwei", 10.6, 11.0), (" drei", 10.2, 10.4)])]]
check("rückläufige Token-Reihenfolge: Segment-Ebene", ShoutText.compose(json: backwards, shout: [10.6...11.0])?.mode == "segmente")
let endBeforeStart: [String: Any] = ["text": " eins zwei drei\n", "segments": [seg(" eins zwei drei", 10.0, 12.0,
    words: [(" eins", 10.0, 10.5), (" zwei", 10.9, 10.6), (" drei", 11.0, 11.4)])]]
check("Token-Ende vor Anfang: Segment-Ebene", ShoutText.compose(json: endBeforeStart, shout: [10.6...11.0])?.mode == "segmente")
check("unendliche Fenstergrenze: kein Absturz, Fenster verworfen", ShoutText.compose(json: resp, shout: [1...Double.infinity])?.text == plainJoined)

let twoBlocks: ShoutText.Timeline = .silero([
    .init(original: 0.31...1.31, processed: 0.0...1.0),
    .init(original: 3.5...4.5, processed: 1.25...2.25),
])
let spanning: [String: Any] = ["text": " Laut leise\n", "segments": [
    seg(" Laut leise", 0.31, 4.2, words: [(" Laut", 0.19, 0.43), (" leise", 1.44, 1.60)])
]]
let spanningOut = ShoutText.compose(json: spanning, shout: [0.5...1.8], timeline: twoBlocks)
check("Ein Whisper-Segment über zwei Silero-Blöcke: erste Stimme GROSS, ruhiges Wort nach der entfernten Pause bleibt normal",
      spanningOut?.text == "LAUT leise" && spanningOut?.mode == "woerter", spanningOut?.text ?? "nil")
let withoutVAD: [String: Any] = ["text": " Leise laut\n", "segments": [
    seg(" Leise laut", 3.0, 5.0, words: [(" Leise", 3.19, 3.36), (" laut", 3.65, 3.89)])
]]
let withoutVADOut = ShoutText.compose(json: withoutVAD, shout: [3.90...4.1])
check("Ohne VAD bleibt der Abstand zwischen Segmentstart und erstem Token auf der Originalzeit erhalten",
      withoutVADOut?.text == "Leise LAUT" && withoutVADOut?.mode == "woerter", withoutVADOut?.text ?? "nil")
let missingMap = ShoutText.compose(json: spanning, shout: [0.5...1.8], timeline: .unavailable)
check("Fehlende VAD-Zuordnung fällt auf Segmentzeiten zurück", missingMap?.text == "Laut leise" && missingMap?.mode == "segmente")

print("== 2b. Wortgrenzen an Segmentgrenzen (whisper-server bricht verbose_json-Segmente an Token-Grenzen um)")
// Gemessen am 27.11.2026 (whisper-server v1.9.5, ohne split_on_word): " …Autistin anger" + "annt kam.", " …zur H" + "altestelle".
let joinCases: [(String, String, String)] = [
    ("V + ormittag", " Ich war heute V\normittag beim Arzt.\n", "Ich war heute Vormittag beim Arzt."),
    ("Aut + istin", " Das ist die Aut\nistin von nebenan.\n", "Das ist die Autistin von nebenan."),
    ("anger + annt", " Sie kam anger\nannt.\n", "Sie kam angerannt."),
    ("gegoog + elt", " Ich habe das gegoog\nelt.\n", "Ich habe das gegoogelt."),
    ("du + , was", " Weißt du\n, was ich meine?\n", "Weißt du, was ich meine?"),
    ("Satzzeichen . ! ? am Segmentanfang", " Ende\n.\n Wirklich\n!\n Echt\n?\n", "Ende. Wirklich! Echt?"),
    ("normaler Segmentwechsel mit Leerzeichen", " Erster Satz.\n Zweiter Satz.\n", "Erster Satz. Zweiter Satz."),
    ("Umbruch an Wortgrenze (split_on_word)", " Die Autistin kam\n angerannt.\n", "Die Autistin kam angerannt."),
    ("Segment endet mit Leerzeichen", " eins \nzwei\n", "eins zwei"),
    ("reines Leerraum-Segment trennt", " eins\n \nzwei\n", "eins zwei"),
    ("Japanisch ohne Leerzeichen", "今日は\nいい天気です。\n", "今日はいい天気です。"),
    ("leer", "", ""),
]
for (label, raw, want) in joinCases {
    let got = ShoutText.plainText(raw)
    check("plainText: \(label)", got == want, got)
}
func vseg(_ text: String, _ s: Double, _ e: Double, _ w: [(String, Double, Double)]?) -> [String: Any] { seg(text, s, e, words: w) }
let brokenSegs: [[String: Any]] = [
    vseg(" Ich war heute V", 0.0, 1.1, [(" Ich", 0.0, 0.3), (" war", 0.3, 0.6), (" heute", 0.6, 1.0), (" V", 1.0, 1.1)]),
    vseg("ormittag beim Arzt.", 1.1, 3.0, [("orm", 1.1, 1.4), ("itt", 1.4, 1.7), ("ag", 1.7, 2.0), (" beim", 2.0, 2.4), (" Arzt", 2.4, 2.9), (".", 2.9, 3.0)]),
    vseg(" Weißt du", 3.0, 3.6, [(" We", 3.0, 3.2), ("ißt", 3.2, 3.4), (" du", 3.4, 3.6)]),
    vseg(", was ich meine?", 3.6, 5.0, [(",", 3.6, 3.65), (" was", 3.65, 4.0), (" ich", 4.0, 4.3), (" meine", 4.3, 4.9), ("?", 4.9, 5.0)]),
]
let brokenFull = brokenSegs.map { ($0["text"] as! String) + "\n" }.joined()
let brokenResp: [String: Any] = ["text": brokenFull, "segments": brokenSegs]
let brokenPlain = "Ich war heute Vormittag beim Arzt. Weißt du, was ich meine?"
check("compose ohne Schrei: getrenntes Wort und Komma nahtlos, identisch mit plainText",
      ShoutText.plainText(brokenFull) == brokenPlain && ShoutText.compose(json: brokenResp, shout: [])?.text == brokenPlain,
      ShoutText.compose(json: brokenResp, shout: [])?.text ?? "nil")
let wholeWord = ShoutText.compose(json: brokenResp, shout: [1.25...1.9])   // erweitert 1,0 bis 2,0 = genau „Vormittag“
check("Schrei über segmentgetrenntes Wort: „VORMITTAG“ ganz GROSS, keine Lücke, Nachbarn klein",
      wholeWord?.text == "Ich war heute VORMITTAG beim Arzt. Weißt du, was ich meine?" && wholeWord?.shoutedUnits == 1 && wholeWord?.mode == "woerter",
      wholeWord?.text ?? "nil")
let halfWord = ShoutText.compose(json: brokenResp, shout: [1.25...1.3])    // erweitert 1,0 bis 1,4 = 40 % des Wortes
check("Schrei deckt nur das Stück „V“ ab: Wort als Ganzes entschieden (keine halbe Großschreibung „V“ + „ormittag“)",
      halfWord?.text == brokenPlain && halfWord?.shoutedUnits == 0, halfWord?.text ?? "nil")
let commaShout = ShoutText.compose(json: brokenResp, shout: [3.6...4.2])   // erweitert 3,35 bis 4,3
check("Schrei über „du“ + „, was“: „DU, WAS ICH“ ohne Leerzeichen vor dem Komma",
      commaShout?.text == "Ich war heute Vormittag beim Arzt. Weißt DU, WAS ICH meine?", commaShout?.text ?? "nil")
check("Einheiten: getrenntes Wort zählt einmal (Ich war heute Vormittag beim Arzt. / Weißt du, was ich meine? = 11)",
      ShoutText.compose(json: brokenResp, shout: [])?.totalUnits == 11, "\(ShoutText.compose(json: brokenResp, shout: [])?.totalUnits ?? -1)")
let segOnly: [[String: Any]] = [vseg(" Das ist die Aut", 0.0, 1.0, nil), vseg("istin, sie kam anger", 1.0, 2.5, nil), vseg("annt.", 2.5, 3.0, nil)]
let segOnlyResp: [String: Any] = ["text": segOnly.map { ($0["text"] as! String) + "\n" }.joined(), "segments": segOnly]
check("Segment-Ebene (ohne words): Fortsetzungs-Segmente nahtlos („Autistin“, „angerannt“)",
      ShoutText.compose(json: segOnlyResp, shout: [])?.text == "Das ist die Autistin, sie kam angerannt." && ShoutText.compose(json: segOnlyResp, shout: [])?.mode == "segmente")
let utf: [String: Any] = ["text": " ge-gugelt und Mädchen\n", "segments": [vseg(" ge-gugelt und Mädchen", 0.0, 2.0,
    [(" ge", 0.0, 0.2), ("-", 0.2, 0.3), ("g", 0.3, 0.4), ("ug", 0.4, 0.6), ("elt", 0.6, 0.9), (" und", 0.9, 1.2), (" Mä", 1.2, 1.6), ("dchen", 1.6, 2.0)])]]
let utfOut = ShoutText.compose(json: utf, shout: [0.25...1.9])
check("Teil-Token mit Bindestrich und Umlaut bleiben je ein Wort: „GE-GUGELT UND MÄDCHEN“ (3 Einheiten)",
      utfOut?.text == "GE-GUGELT UND MÄDCHEN" && utfOut?.totalUnits == 3, "\(utfOut?.text ?? "nil") (\(utfOut?.totalUnits ?? -1))")
// Gemischte Zeitqualität: „ Aut“ (0 bis 1 s) + „istin“ (1 bis 2 s), Schrei 0 bis 0,9 s (erweitert bis 1,0 = genau 50 % des Wortes).
// Das Wort wird immer als Ganzes entschieden, auch wenn eine oder beide Hälften nur Segmentzeiten haben.
let autWords: [(String, Double, Double)] = [(" Aut", 0.0, 1.0)], istinWords: [(String, Double, Double)] = [("istin", 1.0, 2.0)]
let splitCases: [(String, [[String: Any]])] = [
    ("beide Segmente ohne Wortzeiten", [vseg(" Aut", 0.0, 1.0, nil), vseg("istin", 1.0, 2.0, nil)]),
    ("nur das 2. Segment ohne Wortzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin", 1.0, 2.0, nil)]),
    ("nur das 1. Segment ohne Wortzeiten", [vseg(" Aut", 0.0, 1.0, nil), vseg("istin", 1.0, 2.0, istinWords)]),
    ("leeres Zwischensegment zwischen gültig datierten Hälften", [vseg(" Aut", 0.0, 1.0, autWords), vseg("", 1.0, 1.0, nil), vseg("istin", 1.0, 2.0, istinWords)]),
    ("beide mit Wortzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin", 1.0, 2.0, istinWords)]),
]
for (label, segsX) in splitCases {
    let resp: [String: Any] = ["text": segsX.map { ($0["text"] as! String) + "\n" }.joined(), "segments": segsX]
    let loud = ShoutText.compose(json: resp, shout: [0.0...0.9]), calm = ShoutText.compose(json: resp, shout: [])
    check("Segmentgetrenntes Wort, \(label): „AUTISTIN“ einheitlich (1 Einheit), ohne Schrei „Autistin“",
          loud?.text == "AUTISTIN" && loud?.totalUnits == 1 && calm?.text == "Autistin", "\(loud?.text ?? "nil") / \(calm?.text ?? "nil") (\(loud?.totalUnits ?? -1))")
}
// Segment-Rückfall: nur die Wortfortsetzung gehört zum geschrienen Wort, das ruhige Folgewort bleibt klein.
// „ Aut“ 0 bis 1 s (Schrei 0 bis 0,9 s, erweitert bis 1,0 s) + „istin kommt.“ 1 bis 2 s ruhig.
let restCases: [(String, [[String: Any]])] = [
    ("Folgesegment nur mit Segmentzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin kommt.", 1.0, 2.0, nil)]),
    ("Folgesegment mit Wortzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin kommt.", 1.0, 2.0, [("istin", 1.0, 1.4), (" kommt", 1.4, 1.9), (".", 1.9, 2.0)])]),
    ("getrennte Segmente", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin", 1.0, 1.4, nil), vseg(" kommt.", 1.4, 2.0, nil)]),
]
for (label, segsX) in restCases {
    let resp: [String: Any] = ["text": segsX.map { ($0["text"] as! String) + "\n" }.joined(), "segments": segsX]
    let loud = ShoutText.compose(json: resp, shout: [0.0...0.9])
    check("Ruhiges Folgewort nach segmentgetrenntem Schreiwort, \(label): „AUTISTIN kommt.“ (2 Einheiten)",
          loud?.text == "AUTISTIN kommt." && loud?.totalUnits == 2 && ShoutText.compose(json: resp, shout: [])?.text == "Autistin kommt.",
          "\(loud?.text ?? "nil") (\(loud?.totalUnits ?? -1))")
}
let spaceSegs: [[String: Any]] = [vseg(" laut", 0.0, 1.0, nil), vseg(" ", 1.0, 1.2, nil), vseg("leise", 1.2, 2.5, nil)]
let spaceResp: [String: Any] = ["text": spaceSegs.map { ($0["text"] as! String) + "\n" }.joined(), "segments": spaceSegs]
let spaceOut = ShoutText.compose(json: spaceResp, shout: [0.0...0.9])
check("Leerraum-Segment ist eine Wortgrenze: „LAUT“ + „ “ + „leise“ -> „LAUT leise“", spaceOut?.text == "LAUT leise", spaceOut?.text ?? "nil")
// Satzende-Token am Segmentende (gemessen mit whisper-server v1.9.5 + ggml-small am 30.11.2026, tts-anna-pause):
// „ auf“ 4,37–4,42 s, „.“ 4,88 s. Das Schrei-Fenster endet mit der Stimme (erweitert 4,433 s): „AUF.“ bleibt GROSS,
// das Satzzeichen verlängert das Wort nicht in die Pause; das Folgesegment („ Danach“ ab 5,48 s) bleibt normal.
let lateDot: [[String: Any]] = [vseg(" Zimmer", 3.9, 4.37, [(" Zimmer", 3.9, 4.35)]), vseg(" auf.", 4.37, 5.48, [(" auf", 4.37, 4.42), (".", 4.88, 4.88)]),
                               vseg(" Danach haben", 5.48, 6.2, [(" Danach", 5.48, 5.84), (" haben", 5.85, 6.16)])]
let lateDotOut = ShoutText.compose(json: ["text": lateDot.map { ($0["text"] as! String) + "\n" }.joined(), "segments": lateDot], shout: [0.554...4.333])
check("Satzende-Token in der Pause verlängert das letzte gebrüllte Wort nicht: „ZIMMER AUF. Danach haben“",
      lateDotOut?.text == "ZIMMER AUF. Danach haben" && lateDotOut?.totalUnits == 4, "\(lateDotOut?.text ?? "nil") (\(lateDotOut?.totalUnits ?? -1))")
var tampered = brokenSegs; tampered[1]["text"] = "ormittag beim Arzt!"
check("Sicherung bleibt: Segmente passen nicht zum Text -> nil", ShoutText.compose(json: ["text": brokenFull, "segments": tampered], shout: []) == nil)

print("== 3. Einstellung (Standard an, gemerkt, Grafiktest speichert nie)")
let ud = MemoryDefaults()   // rein im Speicher: keine Prüf-Plist
check("Standard: an", ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled)
check("Ausschalten gespeichert", ShoutUppercaseSetting(defaults: ud, restricted: false).set(false))
check("neue Instanz liest aus (gemerkt)", ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled == false)
let locked = ShoutUppercaseSetting(defaults: ud, restricted: true)
check("Grafiktest-Instanz: Umschalten wird nicht gespeichert", locked.set(true) == false && ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled == false)
ShoutUppercaseSetting(defaults: ud, restricted: false).set(true)
check("wieder einschalten gespeichert", ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled)

func finish() -> Never {
    print(failures == 0 ? "OK: schreitextcheck \(total)/\(total)" : "FEHLER: \(failures) von \(total) Prüfungen fehlgeschlagen")
    exit(failures == 0 ? 0 : 1)
}
guard a.count == 6, let port = Int(a[5]) else { print("== 4. Ende-zu-Ende übersprungen (keine Engine angegeben)"); finish() }

print("== 4. Ende-zu-Ende mit echtem whisper-server (Port \(port))")
guard port != WhisperService.port, port != WhisperService.originalPort, !WhisperService.isLoopbackPortInUse(port) else {
    check("eigener freier Test-Port", false, "Port \(port) belegt oder reserviert"); finish()
}
let svc = WhisperService(modelPathProvider: { a[3] }, engineOverride: a[2], port: port, vadModelOverride: a[4])
func run(_ f: String, _ shout: [ClosedRange<Double>]) -> String? {
    var out: String?
    var done = false
    svc.transcribe(wavURL: work.appendingPathComponent("\(f).wav"), audioSeconds: 15, shoutIntervals: shout) { r in
        if case .success(let t) = r { out = t } else if case .failure(let e) = r { print("   Fehler: \(e)") }
        done = true
    }
    let deadline = Date().addingTimeInterval(400)
    while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    return out
}
func words(_ s: String) -> [String] { s.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 2 } }
func isUpper(_ w: String) -> Bool { w == w.uppercased(with: de) }
func middleSentenceShouted(_ composed: String, _ plain: String) -> (Bool, String) {
    let gw = words(composed), pw = words(plain)
    let sentences = plain.split(whereSeparator: { ".!?".contains($0) }).map { words(String($0)) }.filter { !$0.isEmpty }
    let n1 = sentences.first?.count ?? 0, n2 = sentences.count > 1 ? sentences[1].count : 0
    let ok = gw.count == pw.count && sentences.count >= 3
        && gw[..<n1].allSatisfy { !isUpper($0) }
        && gw[n1..<(n1 + n2)].allSatisfy(isUpper)
        && gw[(n1 + n2)...].allSatisfy { !isUpper($0) }
        && composed.uppercased(with: de) == plain.uppercased(with: de)
    return (ok, "Sätze \(sentences.count), Wörter Satz 1/2: \(n1)/\(n2)")
}
let ruhigPlain = run("ruhig", [])
let ruhig = run("ruhig", iv["ruhig"] ?? [])
let gemischtPlain = run("gemischt", [])
let gemischt = run("gemischt", iv["gemischt"] ?? [])
let laut = run("laut", iv["laut"] ?? [])
print("   ruhig:    \(ruhig ?? "nil")\n   gemischt: \(gemischt ?? "nil")\n   laut:     \(laut ?? "nil")\n   aus:      \(gemischtPlain ?? "nil")")
check("(a) komplett normal gesprochen: unverändert", ruhig != nil && ruhig == ruhigPlain && !words(ruhig!).contains { isUpper($0) })
check("(b) komplett gebrüllt: komplett GROSS", laut.map { !words($0).isEmpty && words($0).allSatisfy(isUpper) } == true)
if let g = gemischt, let p = gemischtPlain {
    let (ok, detail) = middleSentenceShouted(g, p)
    check("(c) gemischt: nur der gebrüllte Satz GROSS, Text sonst identisch", ok, detail)
} else { check("(c) gemischt: Transkription", false) }
check("(d) Schalter aus (keine Schrei-Fenster): Text wie bisher", gemischtPlain != nil && !words(gemischtPlain!).filter { $0.count > 3 }.contains { isUpper($0) })

func rawVerbose(_ audio: Data, splitOnWord: Bool) -> [String: Any]? {
    let boundary = "B-\(UUID().uuidString)"
    var body = Data()
    var fields = WhisperService.inferenceFields(language: .auto, wantsShout: true, prompt: nil)
    if !splitOnWord { fields.removeAll { $0.name == "split_on_word" } }
    for (n, v) in fields { body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".data(using: .utf8)!) }
    body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
    body.append(audio)
    body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
    req.httpMethod = "POST"; req.httpBody = body; req.timeoutInterval = 300
    req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    var out: [String: Any]?, done = false
    let task = URLSession.shared.dataTask(with: req) { data, response, _ in
        let reply = (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
        DispatchQueue.main.async {
            out = reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            done = true
        }
    }
    task.resume()
    let end = Date().addingTimeInterval(300)
    while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    if !done { task.cancel() }
    return out
}

// (e) Wortgrenzen am echten whisper-server: langer Satz, den die Engine bei verbose_json nach ~60 Zeichen umbricht.
let wg = work.appendingPathComponent("wortgrenzen.wav")
if let audio = try? Data(contentsOf: wg) {
    func segTexts(_ j: [String: Any]?) -> [String] { ((j?["segments"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String } }
    let rawOld = rawVerbose(audio, splitOnWord: false), rawNew = rawVerbose(audio, splitOnWord: true)
    let oldSegs = segTexts(rawOld), newSegs = segTexts(rawNew)
    let cutMidWord = oldSegs.dropFirst().contains { !$0.isEmpty && !($0.first!.isWhitespace) }
    print("   ohne split_on_word: \(oldSegs.map { "„\($0)“" }.joined(separator: " | "))")
    print("   mit split_on_word:  \(newSegs.map { "„\($0)“" }.joined(separator: " | "))")
    let oldJoined = rawOld.flatMap { ShoutText.compose(json: $0, shout: []) }?.text
    let plainWG = run("wortgrenzen", [])
    let shoutWG = run("wortgrenzen", [0...60])
    print("   json:               \(plainWG ?? "nil")\n   Rohantwort zusammengesetzt: \(oldJoined ?? "nil")\n   Schrei komplett:    \(shoutWG ?? "nil")")
    func noGaps(_ t: String?) -> Bool { guard let t = t else { return false }; return ![" ,", " .", " ?", " !"].contains { t.contains($0) } }
    check("(e1) echte Engine ohne split_on_word bricht mindestens ein Segment mitten im Wort um (Ursache reproduziert)", cutMidWord, "\(oldSegs.count) Segmente")
    check("(e2) diese Rohantwort wird nahtlos zusammengesetzt: identisch mit dem json-Text, keine Lücke vor Satzzeichen",
          oldJoined != nil && oldJoined == plainWG && noGaps(oldJoined), oldJoined ?? "nil")
    check("(e3) mit split_on_word beginnt jedes Folgesegment mit Leerzeichen (Umbruch nur an Wortgrenzen)",
          newSegs.count >= 2 && newSegs.dropFirst().allSatisfy { $0.first?.isWhitespace == true }, "\(newSegs.count) Segmente")
    check("(e4) App-Ablauf Schrei komplett (verbose_json + split_on_word): exakt der json-Text in GROSS, keine Wortlücken",
          shoutWG != nil && plainWG != nil && shoutWG == plainWG!.uppercased(with: de) && noGaps(shoutWG), shoutWG ?? "nil")
} else { check("(e) Test-WAV wortgrenzen.wav vorhanden", false) }
// (f) Dynamikprobe ohne Begrenzer (1c) Ende-zu-Ende: gebrüllter Satz Wort für Wort GROSS, ruhiger Folgesatz ab dem ersten Wort
// normal. Die Grenze ist das erste ruhige Wort in der unveränderten Transkription (unabhängig von Schreibweisen wie
// „nochmal“/„noch mal“ im gebrüllten Teil).
let e2eFiles: [(String, String)] = [("tts-anna-pause", "jetzt"), ("tts-anna-nahtlos", "jetzt"), ("tts-eddy-pause", "na"), ("tts-eddy-nahtlos", "na")]
    + kurzWords.flatMap { w, _ in [("kurz-\(w)-0", w), ("kurz-\(w)-20", w)] }
func transition(_ plain: String, _ composed: String, firstCalm: String) -> (Bool, Int?) {
    let pw = words(plain), gw = words(composed)
    guard let idx = pw.indices.first(where: { $0 >= 3 && pw[$0].lowercased(with: de) == firstCalm }),
          gw.count == pw.count, composed.uppercased(with: de) == plain.uppercased(with: de) else { return (false, nil) }
    return (gw[..<idx].allSatisfy(isUpper) && gw[idx...].allSatisfy { !isUpper($0) }, idx)
}
for (name, firstCalm) in e2eFiles {
    let url = work.appendingPathComponent("\(name).wav")
    guard let samples = AudioCapture.readWAV16(url) else { check("(f) \(name).wav vorhanden", false); continue }
    let shoutIv = AudioCapture.shoutIntervals(samples16k: samples)
    let p = run(name, []), g = run(name, shoutIv)
    guard let p = p, let g = g else { check("(f) \(name): Transkription", false); continue }
    // Anna-Folgesatz beginnt mit „Danach“ (s3), sonst mit dem genannten Wort; gesucht wird das erste Vorkommen nach Wort 3.
    let target = name.hasPrefix("tts-anna") ? "danach" : firstCalm
    let (ok, idx) = transition(p, g, firstCalm: target)
    print("   \(name): ohne „\(p)“\n   \(String(repeating: " ", count: name.count)): mit  „\(g)“")
    check("(f) \(name): gebrüllter Satz komplett GROSS, ruhiger Satz ab „\(target)“ normal", ok,
          "erstes ruhiges Wort an Position \(idx.map(String.init) ?? "–"); Fenster \(fmt(shoutIv)), erweitert \(fmt(ShoutText.padded(shoutIv)))")
}
svc.shutdown()
RunLoop.main.run(until: Date().addingTimeInterval(1.0))
check("eigene Engine beendet, Port frei", !WhisperService.isLoopbackPortInUse(port))

func checkWithoutVAD() {
    // Ein frischer Prozess braucht eigene Zustände: v1.9.5 behält bei einem VAD-Wechsel per Request die alte Segment-Map.
    guard !WhisperService.isLoopbackPortInUse(port) else { check("(g) freier Testport", false); return }
    let args = WhisperService.serverArguments(model: a[3], threads: WhisperService.threadCount, port: port, vadModel: a[4], language: .auto)
    let engine = Process()
    engine.executableURL = URL(fileURLWithPath: a[2])
    engine.arguments = Array(args.prefix(while: { $0 != "--vad" }))
    engine.standardOutput = FileHandle.nullDevice
    engine.standardError = FileHandle.nullDevice
    do { try engine.run() } catch { check("(g) Test-Engine ohne VAD gestartet", false, String(describing: error)); return }
    defer {
        if engine.isRunning { engine.terminate(); engine.waitUntilExit() }
        check("(g) Test-Engine ohne VAD beendet, Port frei", !WhisperService.isLoopbackPortInUse(port))
    }
    let deadline = Date().addingTimeInterval(120)
    while engine.isRunning && !WhisperService.isLoopbackPortInUse(port) && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    guard engine.isRunning, WhisperService.isLoopbackPortInUse(port) else { check("(g) Test-Engine ohne VAD bereit", false); return }
    func runWithoutVAD(_ name: String) -> (plain: String, composed: ShoutText.Composed)? {
        let url = work.appendingPathComponent("\(name).wav")
        guard let samples = AudioCapture.readWAV16(url), let audio = try? Data(contentsOf: url),
              let raw = rawVerbose(audio, splitOnWord: true), let plain = raw["text"] as? String,
              let composed = ShoutText.compose(json: raw, shout: AudioCapture.shoutIntervals(samples16k: samples), wav: audio) else {
            return nil
        }
        return (ShoutText.plainText(plain), composed)
    }
    let mixed = runWithoutVAD("gemischt")
    check("(g) gemischt ohne VAD: beide Übergänge korrekt, nur der mittlere Satz GROSS",
          mixed.map { $0.composed.mode == "woerter" && middleSentenceShouted($0.composed.text, $0.plain).0 } == true,
          mixed?.composed.text ?? "nil")
    for (name, firstCalm) in e2eFiles {
        let target = name.hasPrefix("tts-anna") ? "danach" : firstCalm
        let out = runWithoutVAD(name)
        check("(g) \(name) ohne VAD: gebrüllt komplett GROSS, erstes ruhiges Wort bleibt normal",
              out.map { $0.composed.mode == "woerter" && transition($0.plain, $0.composed.text, firstCalm: target).0 } == true,
              out?.composed.text ?? "nil")
    }
}
checkWithoutVAD()
finish()
