import Cocoa

// Leerer Text über den echten Diktier-Controller (History-Retry-Weg, derselbe Weg wie nach dem Aufnahmeende):
// echte Engine + echtes VAD-Modell, eigener Port, eigener Datenordner. Eine Geräusch-Aufnahme liegt als "nicht
// transkribierter" Eintrag in der History; retry() lässt sie durch den gemeinsamen Dienst laufen. Erwartet: leerer Erfolg ->
// Meldung "Kein verwertbarer Text erkannt", Eintrag bleibt ohne Text, nichts eingefügt. Die Zwischenablage wird nur gelesen
// (Änderungszähler), nie beschrieben; es gibt kein Einfügeziel.
// Aufruf: vadcheck-controller <engine> <modell> <vad-modell> <geräusch.wav> <datenordner> <port>
let a = CommandLine.arguments
guard a.count == 7, let port = Int(a[6]) else { print("Aufruf: vadcheck-controller <engine> <modell> <vad> <geraeusch.wav> <datenordner> <port>"); exit(64) }
let dataDir = URL(fileURLWithPath: a[5], isDirectory: true)
try? FileManager.default.removeItem(at: dataDir)
try! FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
PasteService.testOnlyTargetBundleID = "pruefung.kein-ziel"
let models = ModelStore(labSupportDir: dataDir, devOverridePath: a[2])
let history = HistoryStore(supportDir: dataDir)
let whisper = WhisperService(modelPathProvider: { models.usablePath }, engineOverride: a[1], port: port, vadModelOverride: a[3])
let ctrl = DictationController(whisper: whisper, models: models, history: history)
let clipboardBefore = NSPasteboard.general.changeCount
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")"); fflush(stdout)
}
let id = "pruefung-geraeusch"
let wav = history.newRecordingURL(id: id)
try! FileManager.default.copyItem(at: URL(fileURLWithPath: a[4]), to: wav)
history.add(HistoryEntry(id: id, timestamp: Date(), durationSeconds: 4, processingMs: 0, text: "", wavFile: wav.lastPathComponent, status: .failed, note: "Prüfeintrag"))
ctrl.retry(entryID: id)
check("Controller transkribiert (kein Fehler beim Start)", ctrl.state == .transcribing, ctrl.state.rawValue)
func poll(_ n: Int) {
    if ctrl.state == .idle || n > 400 {
        check("Controller wieder im Leerlauf (kein Endlosladen)", ctrl.state == .idle, ctrl.state.rawValue)
        check("Meldung: Kein verwertbarer Text erkannt", ctrl.lastInfo == "Kein verwertbarer Text erkannt", "info=\(ctrl.lastInfo ?? "–") fehler=\(ctrl.lastError ?? "–")")
        let e = history.entry(id: id)
        check("History: Eintrag ohne Text, nicht als Erfolg", e != nil && e!.text.isEmpty && e!.status == .failed, e?.note ?? "–")
        check("History: weiter genau ein Eintrag", history.entries.count == 1)
        check("Zwischenablage nicht angefasst", NSPasteboard.general.changeCount == clipboardBefore, "\(clipboardBefore) -> \(NSPasteboard.general.changeCount)")
        ctrl.shutdown()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { print(failures == 0 ? "Leerer Text über Controller: alle Prüfungen bestanden" : "\(failures) Fehler"); exit(failures == 0 ? 0 : 1) }
        return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { poll(n + 1) }
}
poll(0)
RunLoop.main.run()
