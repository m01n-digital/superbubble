import Foundation

// Prüft den produktiven WhisperService (unveränderter App-Code) mit echter Engine, echtem Modell und dem
// echten Silero-VAD-Modell auf einem eigenen Loopback-Port. Kein Mikrofon, keine GUI, keine Zwischenablage.
//   fehlend   fehlendes / zu kleines VAD-Modell -> klarer Fehler, keine Engine gestartet, kein stiller Rückfall
//   proben    jede WAV nacheinander durch transcribe(); gibt je Datei den Text aus (leer = leerer Erfolg)
// Aufruf: vadcheck-dienst fehlend <engine> <modell> <port> <arbeitsordner>
//         vadcheck-dienst proben  <engine> <modell> <vad-modell> <port> <wav> [<wav> …]
let a = CommandLine.arguments
let t0 = Date()
var failures = 0
func log(_ s: String) { print(String(format: "%6.2f s  %@", Date().timeIntervalSince(t0), s)); fflush(stdout) }
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    log("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func after(_ s: Double, _ b: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: b) }
func waitFinish(_ svc: WhisperService) { svc.shutdown(); after(1.0) { exit(failures == 0 ? 0 : 1) } }

guard a.count >= 2 else { print("Aufruf siehe Kopfzeile"); exit(64) }
switch a[1] {
case "fehlend":
    guard a.count == 6, let port = Int(a[4]) else { exit(64) }
    let work = URL(fileURLWithPath: a[5], isDirectory: true)
    try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let wav = work.appendingPathComponent("leer.wav")
    _ = AudioCapture.writeWAV(samples: [Int16](repeating: 0, count: 16000), sampleRate: 16000, to: wav)
    let tooSmall = work.appendingPathComponent("zu-klein.bin")
    try? Data(repeating: 1, count: 1000).write(to: tooSmall)
    let cases: [(String, String)] = [("VAD-Modell fehlt", work.appendingPathComponent("gibt-es-nicht.bin").path), ("VAD-Modell hat falsche Größe", tooSmall.path)]
    var remaining = cases.count
    for (name, path) in cases {
        let svc = WhisperService(modelPathProvider: { a[3] }, engineOverride: a[2], port: port, vadModelOverride: path)
        check("\(name): vadModelPath ist nil", svc.vadModelPath == nil)
        svc.transcribe(wavURL: wav, audioSeconds: 1) { r in
            if case .failure(let e) = r {
                check("\(name): Fehler statt Text", e.description.contains("VAD-Modell"), e.description)
            } else { check("\(name): Fehler statt Text", false, "unerwarteter Erfolg") }
            check("\(name): keine Engine gestartet", !svc.isProcessRunning && !WhisperService.isLoopbackPortInUse(port))
            remaining -= 1
            if remaining == 0 { check("Bundle-Standard: ohne Override im Testprogramm kein Modell (kein Entwickler-/Umgebungsfallback)",
                                      WhisperService(modelPathProvider: { nil }, engineOverride: nil).vadModelPath == nil)
                log(failures == 0 ? "VAD-Modell fehlt/falsch: alle Prüfungen bestanden" : "\(failures) Fehler"); exit(failures == 0 ? 0 : 1) }
        }
    }
case "proben":
    guard a.count >= 7, let port = Int(a[5]) else { exit(64) }
    let svc = WhisperService(modelPathProvider: { a[3] }, engineOverride: a[2], port: port, vadModelOverride: a[4])
    check("VAD-Modell erkannt (Größe stimmt)", svc.vadModelPath == a[4])
    var files = Array(a[6...])
    func next() {
        guard !files.isEmpty else { waitFinish(svc); return }
        let f = files.removeFirst()
        let url = URL(fileURLWithPath: f)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: f)[.size] as? NSNumber)?.doubleValue ?? 0
        let t1 = Date()
        svc.transcribe(wavURL: url, audioSeconds: max(0, (bytes - 44) / 32000)) { r in
            switch r {
            case .success(let t): print("PROBE\t\(url.lastPathComponent)\tERFOLG\t\(String(format: "%.1f", Date().timeIntervalSince(t1))) s\t\(t.isEmpty ? "<leer>" : t)")
            case .failure(let e): print("PROBE\t\(url.lastPathComponent)\tFEHLER\t\(e.description)"); failures += 1
            }
            fflush(stdout)
            next()
        }
    }
    next()
default: exit(64)
}
RunLoop.main.run()
