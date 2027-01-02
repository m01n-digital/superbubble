import Foundation

// Prüft den Abbruch im unveränderten WhisperService mit echter Engine und echtem Modell auf einem eigenen Port,
// danach (E bis H) den Zweitlauf ohne Fenster-Kontext: die echte Engine nimmt `window_context=false` und `max_context=0` an,
// zuletzt (I) den Auftragswechsel mit Wiedereintritt aus dem Abbruch-Callback.
// Aufruf: servicecheck <engine> <modell> <kurz.wav> <lang.wav> <port>
let a = CommandLine.arguments
guard a.count == 6, let port = Int(a[5]) else { print("Aufruf: servicecheck <engine> <modell> <kurz.wav> <lang.wav> <port>"); exit(64) }
// Wörterbuch-Hinweis: A bis D ohne (wie bisher), ab E mit einem neutralen Wort, damit der erste Lauf Fenster-Kontext hat.
var hint: String?
let svc = WhisperService(modelPathProvider: { a[2] }, engineOverride: a[1], port: port, vadModelOverride: ProcessInfo.processInfo.environment["BUBBLEHEAD_VADMODEL"],
                         promptProvider: { hint })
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
                            secondPass()
                        }
                    }
                }
            }
        }
    }
}
/// E bis H: Zweitlauf gegen die echte Engine. Der Wächter ist hier ein Prüf-Wächter, der die Schleife nur behauptet;
/// es geht um den Ablauf (zwei echte Anfragen, Felder von der Engine angenommen, Abbruch, Fehlerfall), nicht um den Text.
func secondPass() {
    hint = "Diktierfunktion"
    var passes: [(contextFree: Bool, hadFirstPass: Bool)] = []
    // E: erster Lauf gilt als Schleife, der Zweitlauf gilt
    svc.loopGuard = { _, _, contextFree, firstPass, _ in passes.append((contextFree, firstPass != nil)); return contextFree ? nil : "Prüf-Wächter" }
    var countE = 0
    svc.transcribe(wavURL: kurz, audioSeconds: 5) { r in
        countE += 1
        log("E: Rückruf Nr. \(countE): \(describe(r))")
        var ok = false; if case .success(let t) = r { ok = t.contains("Diktierfunktion") }
        check("E: erzwungener Zweitlauf an der echten Engine liefert den Text, ein Rückruf", ok && countE == 1)
        check("E: genau zwei Läufe, erst mit Fenster-Kontext, dann ohne (max_context=0) und mit dem Text des ersten Laufs",
              passes.count == 2 && passes[0] == (false, false) && passes[1] == (true, true), "\(passes)")
        // F: Abbruch, während der Zweitlauf an der echten Engine rechnet
        passes.removeAll()
        var countF = 0, resultF: Result<String, WhisperService.WhisperError>?
        svc.loopGuard = { _, _, contextFree, firstPass, _ in
            passes.append((contextFree, firstPass != nil))
            if !contextFree {
                after(0.25) {
                    log("F: cancelCurrent() im Zweitlauf (Zustand: \(svc.state.label))")
                    svc.cancelCurrent()
                    check("F: Abbruch im Zweitlauf: sofort genau ein Rückruf, als abgebrochen", countF == 1 && isCancelled(resultF))
                    after(4.0) {
                        check("F: weiterhin genau ein Rückruf, der Zweitlauf wurde nicht mehr ausgewertet",
                              countF == 1 && isCancelled(resultF) && passes.count == 1, "\(passes)")
                        doubleLoop()
                    }
                }
            }
            return contextFree ? nil : "Prüf-Wächter"
        }
        svc.transcribe(wavURL: lang, audioSeconds: 37) { r in countF += 1; resultF = r; log("F: Rückruf Nr. \(countF): \(describe(r))") }
    }
}

func doubleLoop() {
    // G: beide Läufe gelten als Schleife -> eigener Fehlerfall, kein Text, genau zwei Läufe
    var passes: [Bool] = []
    svc.loopGuard = { _, _, contextFree, _, _ in passes.append(contextFree); return "Prüf-Wächter" }
    var countG = 0
    svc.transcribe(wavURL: kurz, audioSeconds: 5) { r in
        countG += 1
        log("G: Rückruf Nr. \(countG): \(describe(r))")
        var loop = false; if case .failure(let e) = r { loop = e.repetitionLoop && !e.cancelled }
        check("G: Schleife in beiden Läufen: Fehler repetitionLoop statt Text, genau zwei Läufe, ein Rückruf", loop && countG == 1 && passes == [false, true], "\(passes)")
        // H: echter Wächter, normaler Auftrag danach
        svc.loopGuard = { TranscriptGuard.verdict(text: $0, units: $1, contextFree: $2, firstPass: $3, cohere: $4)?.summary }
        var countH = 0
        svc.transcribe(wavURL: kurz, audioSeconds: 5) { r in
            countH += 1
            log("H: Rückruf Nr. \(countH): \(describe(r))")
            var ok = false; if case .success(let t) = r { ok = t.contains("Diktierfunktion") }
            check("H: mit dem echten Schleifen-Wächter liefert ein normaler Auftrag seinen Text, einmal", ok && countH == 1)
            reentry()
        }
    }
}

/// I: Auftragswechsel mit Wiedereintritt an der echten Engine. A rechnet, C löst A ab, im synchronen Abbruch-Callback
/// von A startet B. Jeder der drei Aufträge schließt genau einmal ab, C liefert seinen Text.
func reentry() {
    var countA = 0, countB = 0, countC = 0
    var resultA: Result<String, WhisperService.WhisperError>?, resultB: Result<String, WhisperService.WhisperError>?
    svc.transcribe(wavURL: lang, audioSeconds: 37) { r in
        countA += 1; resultA = r
        log("I: A Rückruf Nr. \(countA): \(describe(r)) – startet darin B")
        svc.transcribe(wavURL: kurz, audioSeconds: 5) { r in countB += 1; resultB = r; log("I: B Rückruf Nr. \(countB): \(describe(r))") }
    }
    after(0.25) {
        log("I: C startet, während A rechnet (Zustand: \(svc.state.label))")
        svc.transcribe(wavURL: kurz, audioSeconds: 5) { r in
            countC += 1
            log("I: C Rückruf Nr. \(countC): \(describe(r))")
            var ok = false; if case .success(let t) = r { ok = t.contains("Diktierfunktion") }
            check("I: C liefert seinen eigenen Text, einmal", ok && countC == 1)
            after(4.0) {
                check("I: Abschlusszähler A/B/C = 1/1/1 (A und B abgebrochen, C mit Text)",
                      countA == 1 && countB == 1 && countC == 1 && isCancelled(resultA) && isCancelled(resultB), "\(countA)/\(countB)/\(countC)")
                finish()
            }
        }
        check("I: A wurde durch C sofort genau einmal als abgebrochen abgeschlossen", countA == 1 && isCancelled(resultA))
    }
}
// Echter Main-Thread-Runloop wie in der App (bei dispatchMain() liefen die Main-Queue-Blöcke nicht auf dem Main-Thread).
RunLoop.main.run()
