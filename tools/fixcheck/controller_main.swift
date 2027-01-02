import Cocoa

// Prüft den Abbruch während des Modellladens auf Controller-Ebene (unveränderter App-Code, echte Engine, eigener Port,
// eigener Datenordner): Aufnahme und History-Eintrag bleiben erhalten, nichts wird später eingefügt oder kopiert.
// Danach der Fehlerfall „Wiederholungsschleife in beiden Läufen“ über den Controller: nichts wird ausgeliefert,
// die Aufnahme bleibt als Fehler-Eintrag in der History.
// Die Zwischenablage wird nur gelesen (Änderungszähler). Es wird kein Fenster geöffnet und keine Taste gesendet.
// Aufruf: controllercheck <engine> <modell> <lang.wav> <eigener-datenordner> <port>
let a = CommandLine.arguments
guard a.count == 6, let port = Int(a[5]) else { print("Aufruf: controllercheck <engine> <modell> <lang.wav> <datenordner> <port>"); exit(64) }
let dataDir = URL(fileURLWithPath: a[4], isDirectory: true)
try? FileManager.default.removeItem(at: dataDir)
try! FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
PasteService.testOnlyTargetBundleID = "pruefung.kein-ziel"   // es gibt in dieser Prüfung nie ein Einfügeziel

let models = ModelStore(labSupportDir: dataDir, devOverridePath: a[2])
let history = HistoryStore(supportDir: dataDir)
// Wörterbuch-Hinweis: für den Abbruch ohne (wie bisher), für den Schleifen-Fall ein neutrales Wort (erster Lauf mit Fenster-Kontext).
var hint: String?
let whisper = WhisperService(modelPathProvider: { models.usablePath }, engineOverride: a[1], port: port, vadModelOverride: ProcessInfo.processInfo.environment["BUBBLEHEAD_VADMODEL"],
                             promptProvider: { hint })
let ctrl = DictationController(whisper: whisper, models: models, history: history)
let source = URL(fileURLWithPath: a[3])
let clipboardBefore = NSPasteboard.general.changeCount
let t0 = Date()
var failures = 0
func log(_ s: String) { print(String(format: "%6.2f s  %@", Date().timeIntervalSince(t0), s)); fflush(stdout) }
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    log("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")")
}
func after(_ s: Double, _ b: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: b) }
func entryIntact() -> Bool {
    guard history.entries.count == 1, let e = history.entries.first, e.status == .failed, e.text.isEmpty,
          let wav = history.wavURL(for: e) else { return false }
    return (try? Data(contentsOf: wav)) == (try? Data(contentsOf: source))
}
func waitReady(_ then: @escaping () -> Void, _ tries: Int = 0) {
    if whisper.state == .ready { then() } else if tries > 300 { check("Engine wird bereit", false, whisper.state.label); then() } else { after(0.2) { waitReady(then, tries + 1) } }
}

/// Wiederholungsschleife in beiden Läufen (Prüf-Wächter behauptet sie, die echte Engine rechnet beide Läufe):
/// der Controller liefert nichts aus und legt genau einen Fehler-Eintrag mit erhaltener Aufnahme an.
func doubleLoop(_ then: @escaping () -> Void) {
    hint = "Diktierfunktion"
    var passes: [Bool] = []
    whisper.loopGuard = { _, _, contextFree, _, _ in passes.append(contextFree); return "Prüf-Wächter" }
    var outcomes: [DictationController.Outcome] = []
    ctrl.onOutcome = { outcomes.append($0) }
    ctrl.transcribeFile(source)
    log("Schleifen-Fall gestartet: Controller \(ctrl.state.rawValue)")
    func waitIdle(_ tries: Int = 0) {
        if ctrl.state != .idle && tries < 600 { after(0.2) { waitIdle(tries + 1) }; return }
        let message = "Die Erkennung lief in eine Wiederholungsschleife, der Text wurde verworfen"
        let e = history.entries.first
        check("Schleife in beiden Läufen: Controller im Leerlauf, genau zwei Läufe (mit, dann ohne Fenster-Kontext)",
              ctrl.state == .idle && passes == [false, true], "\(passes)")
        check("Schleifen-Fall: neuer Fehler-Eintrag ohne Text, Notiz zur Wiederholungsschleife, Aufnahme bytegleich erhalten",
              history.entries.count == 2 && e?.status == .failed && e?.text == "" && e?.note == message
              && e.flatMap { history.wavURL(for: $0) }.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: source)), e?.note ?? "(nichts)")
        check("Schleifen-Fall: Meldung nennt die Schleife und die History, Ausgang „fehlgeschlagen“",
              ctrl.lastError == message + ". Die Aufnahme liegt in der History und kann erneut transkribiert werden." && outcomes == [.failed], ctrl.lastError ?? "(nichts)")
        check("Schleifen-Fall: nichts ausgeliefert, Zwischenablage nicht angefasst (Änderungszähler gleich)",
              NSPasteboard.general.changeCount == clipboardBefore, "\(clipboardBefore) -> \(NSPasteboard.general.changeCount)")
        then()
    }
    waitIdle()
}

ctrl.transcribeFile(source)
log("Auftrag gestartet: Controller \(ctrl.state.rawValue), Engine \(whisper.state.label)")
after(0.05) {
    let engineState = whisper.state
    ctrl.cancelFromMenu()   // derselbe Aufruf wie der Menüpunkt „Transkription abbrechen“
    check("Abbruch fiel in die Ladephase", engineState == .starting, engineState.label)
    check("Controller sofort wieder im Leerlauf", ctrl.state == .idle, ctrl.state.rawValue)
    check("Meldung nennt den Abbruch und die History", (ctrl.lastError ?? "").contains("abgebrochen") && (ctrl.lastError ?? "").contains("History"), ctrl.lastError ?? "–")
    check("History: genau ein Eintrag „nicht transkribiert“, Aufnahme bytegleich erhalten", entryIntact(), history.entries.first?.note ?? "–")
    waitReady {
        log("Engine ist bereit – 5 s warten, ob der abgebrochene Auftrag noch etwas auslöst")
        after(5.0) {
            check("Controller weiter im Leerlauf", ctrl.state == .idle)
            check("History unverändert: weiter ein Eintrag ohne Text, Aufnahme erhalten", entryIntact())
            check("Zwischenablage nicht angefasst (Änderungszähler gleich)", NSPasteboard.general.changeCount == clipboardBefore,
                  "\(clipboardBefore) -> \(NSPasteboard.general.changeCount)")
            doubleLoop {
                ctrl.shutdown()
                after(1.0) {
                    log(failures == 0 ? "Controller-Abbruch und Schleifen-Fall: alle Prüfungen bestanden" : "Controller-Abbruch und Schleifen-Fall: \(failures) Fehler")
                    exit(failures == 0 ? 0 : 1)
                }
            }
        }
    }
}
RunLoop.main.run()
