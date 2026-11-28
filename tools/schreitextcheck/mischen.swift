import Foundation

// Baut ruhig.wav, gemischt.wav und laut.wav aus s1/s2/s3.wav (16 kHz, 16 bit) und schreibt die Satzgrenzen nach abschnitte.txt.
// ruhig = −12 dB, gebrüllt = +12 dB mit weicher Begrenzung (tanh) – laut genug für die Schrei-Erkennung.
let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func load(_ n: String) -> [Int16] { AudioCapture.readWAV16(work.appendingPathComponent(n)) ?? [] }
let s = [load("s1.wav"), load("s2.wav"), load("s3.wav")]
let quiet = Float(pow(10.0, -12.0 / 20)), loud = Float(pow(10.0, 12.0 / 20))
func gain(_ x: [Int16], _ g: Float, limit: Bool) -> [Int16] {
    x.map { v in
        var f = Float(v) / 32767 * g
        if limit { f = 0.92 * tanhf(f / 0.92) }
        return Int16(max(-1, min(1, f)) * 32767)
    }
}
let gap = [Int16](repeating: 0, count: 11200)   // 0,7 s Stille
func build(_ loudMask: [Bool]) -> ([Int16], [ClosedRange<Double>]) {
    var out = gap, spans: [ClosedRange<Double>] = []
    for i in 0..<3 {
        let a = Double(out.count) / 16000
        out += loudMask[i] ? gain(s[i], loud, limit: true) : gain(s[i], quiet, limit: false)
        spans.append(a...(Double(out.count) / 16000))
        out += gap
    }
    return (out, spans)
}
let (r, spans) = build([false, false, false])
_ = AudioCapture.writeWAV(samples: r, sampleRate: 16000, to: work.appendingPathComponent("ruhig.wav"))
_ = AudioCapture.writeWAV(samples: build([false, true, false]).0, sampleRate: 16000, to: work.appendingPathComponent("gemischt.wav"))
_ = AudioCapture.writeWAV(samples: build([true, true, true]).0, sampleRate: 16000, to: work.appendingPathComponent("laut.wav"))
try! spans.map { String(format: "%.3f %.3f", $0.lowerBound, $0.upperBound) }.joined(separator: "\n").write(to: work.appendingPathComponent("abschnitte.txt"), atomically: true, encoding: .utf8)
print("Test-WAVs: ruhig, gemischt, laut – Sätze " + spans.map { String(format: "%.2f–%.2f s", $0.lowerBound, $0.upperBound) }.joined(separator: ", "))
