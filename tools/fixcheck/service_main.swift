import Foundation

// Prüft den Abbruch im unveränderten WhisperService mit echter Engine und echtem Modell auf einem eigenen Port.
// Aufruf: servicecheck <engine> <modell> <kurz.wav> <lang.wav> <port>
let a = CommandLine.arguments
guard a.count == 6, let port = Int(a[5]) else { print("Aufruf: servicecheck <engine> <modell> <kurz.wav> <lang.wav> <port>"); exit(64) }
let svc = WhisperService(modelPathProvider: { a[2] }, engineOverride: a[1], port: port, vadModelOverride: ProcessInfo.processInfo.environment["BUBBLEHEAD_VADMODEL"])
let kurz = URL(fileURLWithPath: a[3]), lang = URL(fileURLWithPath: a[4])
let t0 = Date()
var failures = 0
func log(_ s: String) { print(String(format: "%6.2f s  %@", Date().timeIntervalSince(t0), s)); fflush(stdout) }
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    log("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func after(_ s: Double, _ b: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: b) }
func describe(_ r: Result<String, WhisperService.WhisperError>) -> String {
    switch r { case .success(let t): return "Text(\(t.count) Zeichen)"; case .failure(let e): return e.cancelled ? "ABGEBROCHEN" : "Fehler: \(e)" }
}
func isCancelled(_ r: Result<String, WhisperService.WhisperError>?) -> Bool { if case .failure(let e)? = r { return e.cancelled }; return false }
func waitReady(_ then: @escaping () -> Void, _ tries: Int = 0) {
    if svc.state == .ready { then() } else if tries > 300 { check("Engine wird bereit", false, svc.state.label); finish() } else { after(0.2) { waitReady(then, tries + 1) } }
}
func finish() {
    svc.shutdown()
    after(1.0) {
        log(failures == 0 ? "Dienst-Abbruch: alle Prüfungen bestanden" : "Dienst-Abbruch: \(failures) Fehler")
        exit(failures == 0 ? 0 : 1)
    }
}

var countA = 0, resultA: Result<String, WhisperService.WhisperError>?
var countB = 0, countC = 0, resultC: Result<String, WhisperService.WhisperError>?, countD = 0

// E vorab: Abbruch ohne Auftrag
svc.cancelCurrent()
log("Abbruch ohne laufenden Auftrag: kein Absturz, kein Rückruf")

// A: Abbruch, während die Engine noch startet (Modell lädt)
log("A: Auftrag (lange Probe) angefordert, Engine-Zustand: \(svc.state.label)")
svc.transcribe(wavURL: lang, audioSeconds: 37) { r in countA += 1; resultA = r; log("A: Rückruf Nr. \(countA): \(describe(r))") }
after(0.05) {
    let stateAtCancel = svc.state
    log("A: cancelCurrent() im Zustand: \(stateAtCancel.label)")
    svc.cancelCurrent()
    check("A: Abbruch fiel in die Ladephase", stateAtCancel == .starting, stateAtCancel.label)
    check("A: sofort genau ein Rückruf, als abgebrochen", countA == 1 && isCancelled(resultA))
    waitReady {
        log("A: Engine ist jetzt bereit – 5 s warten, ob aus dem abgebrochenen Auftrag noch etwas kommt")
        after(5.0) {
            check("A: weiterhin genau ein Rückruf, kein Text aus dem abgebrochenen Auftrag", countA == 1 && isCancelled(resultA))
            // B: neuer Auftrag nach dem abgebrochenen
            svc.transcribe(wavURL: kurz, audioSeconds: 5) { r in
                countB += 1
                log("B: Rückruf Nr. \(countB): \(describe(r))")
                var ok = false; if case .success(let t) = r { ok = t.contains("Diktierfunktion") }
                check("B: neuer Auftrag liefert seinen eigenen Text, einmal", ok && countB == 1)
                check("B: der abgebrochene Auftrag A wurde dabei nicht erneut abgeschlossen", countA == 1)
                // C: Abbruch bei laufender Inferenz
                svc.transcribe(wavURL: lang, audioSeconds: 37) { r in countC += 1; resultC = r; log("C: Rückruf Nr. \(countC): \(describe(r))") }
                after(0.25) {
                    log("C: cancelCurrent() im Zustand: \(svc.state.label) (Inferenz läuft)")
                    svc.cancelCurrent()
                    check("C: sofort genau ein Rückruf, als abgebrochen", countC == 1 && isCancelled(resultC))
                    after(4.0) {
                        check("C: weiterhin genau ein Rückruf (späte Netzwerk-Antwort verworfen)", countC == 1 && isCancelled(resultC))
                        // D: normaler Auftrag danach
                        svc.transcribe(wavURL: kurz, audioSeconds: 5) { r in
                            countD += 1
                            var ok = false; if case .success(let t) = r { ok = t.contains("Diktierfunktion") }
                            log("D: Rückruf Nr. \(countD): \(describe(r))")
                            check("D: normaler Auftrag danach liefert Text, einmal", ok && countD == 1)
                            check("D: alte Aufträge unverändert (A \(countA), B \(countB), C \(countC))", countA == 1 && countB == 1 && countC == 1)
                            finish()
                        }
                    }
                }
            }
        }
    }
}
// Echter Main-Thread-Runloop wie in der App (bei dispatchMain() liefen die Main-Queue-Blöcke nicht auf dem Main-Thread).
RunLoop.main.run()
