import Foundation

let field = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let resources = URL(fileURLWithPath: CommandLine.arguments[2])
let engine = field.appendingPathComponent("whisper-server").path
L10n.resourcesRootOverride = resources
var passed = 0, failures = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passed += 1 } else { failures += 1 }
    print("\(ok ? "OK" : "FEHLER")  \(name)")
}
func wait(_ seconds: Double, until condition: () -> Bool) -> Bool {
    let end = DispatchTime.now() + seconds
    while !condition() && DispatchTime.now() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    return condition()
}

func verification() {
    typealias Snapshot = WhisperService.OrphanSnapshot
    let port = 18979
    let valid = Snapshot(pid: getpid() + 1, uid: getuid(), parent: 1, startSeconds: 100, startMicros: 1,
                         path: engine, arguments: ["--host", "127.0.0.1", "--port", String(port)])
    check("Alle fünf Kriterien erfüllt", valid.matches(engine: engine, port: port))
    func reject(_ label: String, _ change: (inout Snapshot) -> Void) {
        var snapshot = valid
        change(&snapshot)
        check(label, !snapshot.matches(engine: engine, port: port))
    }
    reject("PID 0") { $0.pid = 0 }
    reject("PID 1") { $0.pid = 1 }
    reject("Eigener Prozess") { $0.pid = getpid() }
    reject("Fremde UID") { $0.uid += 1 }
    reject("Lebender Elternprozess") { $0.parent = getpid() }
    reject("Gleichnamiges fremdes Binary") { $0.path = "/opt/homebrew/bin/whisper-server" }
    reject("Falscher Host") { $0.arguments[1] = "0.0.0.0" }
    reject("Anderer Port") { $0.arguments[3] = "18980" }
    reject("Fehlende Argumente") { $0.arguments = [] }
    reject("Wert fehlt") { $0.arguments.removeLast() }
    reject("Host und Port ohne benachbarte Werte") { $0.arguments = ["--host", "--port", "127.0.0.1", String(port)] }
    reject("Widersprüchlicher zweiter Port") { $0.arguments += ["--port", "18971"] }
    reject("Abweichender zweiter Host") { $0.arguments += ["--host=0.0.0.0"] }
    for protected in [18971, 18972] {
        var snapshot = valid
        snapshot.arguments[3] = String(protected)
        check("Geschützter Port \(protected) selbst bei passendem argv", !snapshot.matches(engine: engine, port: protected))
    }
    let service = WhisperService(modelPathProvider: { nil }, engineOverride: nil)
    L10n.select(.de)
    check("DE Port ungruppiert", service.portInUseMessage == "Port 18974 ist von einem anderen Programm belegt")
    L10n.select(.en)
    check("EN Port ungruppiert", service.portInUseMessage == "Port 18974 is in use by another program")
    L10n.select(.de)
}

func integration() throws {
    guard let port = (18979...18989).first(where: { !WhisperService.isLoopbackPortInUse($0) }) else {
        check("Freier isolierter Testport", false); return
    }
    print("Loopback-Testport \(port)")
    setenv("WHISPER_TEST_OWNER", String(getpid()), 1)
    let marker = field.appendingPathComponent("orphan.pid")
    let bootstrap = Process()
    bootstrap.executableURL = URL(fileURLWithPath: engine)
    bootstrap.arguments = ["--detach", marker.path, "--host", "127.0.0.1", "--port", String(port)]
    try bootstrap.run()
    bootstrap.waitUntilExit()
    func markerPID() -> pid_t? {
        guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    func isListener(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0 &&
               URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().path == engine
    }
    var replacement: pid_t?
    defer {
        for pid in [markerPID(), replacement].compactMap({ $0 }) where isListener(pid) { _ = kill(pid, SIGTERM) }
        check("Testprozesse beendet und isolierter Port frei", wait(2) {
            [markerPID(), replacement].compactMap { $0 }.allSatisfy { !isListener($0) } && !WhisperService.isLoopbackPortInUse(port)
        })
    }
    guard bootstrap.terminationStatus == 0, wait(2, until: { markerPID() != nil }), let orphan = markerPID() else {
        check("Doppelfork und Bind", false); return
    }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout.size(ofValue: info))
    let verified = proc_pidinfo(orphan, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_ppid == 1
        && isListener(orphan) && WhisperService.isLoopbackPortInUse(port)
    check("Echter Listener mit PPID 1 auf \(port)", verified)
    guard verified else { return }
    let vad = resources.appendingPathComponent(WhisperService.vadModelName + ".bin").path
    func service(_ signal: @escaping (pid_t, Int32) -> Int32) -> WhisperService {
        WhisperService(modelPathProvider: { field.appendingPathComponent("dummy-model").path },
                       engineOverride: engine, port: port, vadModelOverride: vad, signalOrphan: signal)
    }
    for mode in ["shutdown", "cancelCurrent", "timeout"] {
        var signals: [pid_t] = [], callbacks = 0
        var outcome: WhisperService.WhisperError?
        let svc = service { pid, sig in
            if sig == SIGTERM { signals.append(pid) }
            return 0 // Listener hält den Port bis zum echten Recovery-Lauf weiter belegt.
        }
        svc.ensureRunning { callbacks += 1; outcome = $0 }
        check("\(mode): asynchron gestartet und nur eigenen Orphan erkannt", svc.state == .starting && wait(2) { signals == [orphan] })
        if mode == "timeout" {
            var heartbeat = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { heartbeat = true }
            check("Timeout lässt die Main-Queue laufen, ein Fehlerabschluss", wait(3.5) { callbacks == 1 } && heartbeat
                  && outcome?.description == svc.portInUseMessage && svc.state == .failed(svc.portInUseMessage))
        } else {
            if mode == "shutdown" { svc.shutdown() } else { svc.cancelCurrent() }
            _ = wait(0.12) { false }
            check("\(mode): einmal abgebrochen, kein verspäteter Start",
                  callbacks == 1 && outcome?.cancelled == true && signals == [orphan] && svc.state == .stopped && svc.processID == nil)
        }
    }

    var signals: [pid_t] = []
    let svc = service { pid, sig in
        guard pid == orphan && sig == SIGTERM else { return -1 }
        signals.append(pid)
        return kill(pid, sig)
    }
    defer { svc.shutdown() }
    var callbacks = 0, ready = false
    svc.ensureRunning { callbacks += 1; ready = $0 == nil }
    svc.ensureRunning { callbacks += 1; ready = ready && $0 == nil }
    let completed = wait(5) { callbacks == 2 }
    replacement = svc.processID
    check("Genau ein SIGTERM, alter Listener beendet", signals == [orphan] && !isListener(orphan))
    guard let pid = replacement else { check("Ersatzprozess gestartet", false); return }
    let body = try? String(contentsOf: URL(string: "http://127.0.0.1:\(port)/")!, encoding: .utf8)
    check("Neuer eigener Listener antwortet mit seiner PID auf demselben Port, beide Aufrufer bereit",
          completed && ready && svc.state == .ready && pid != orphan && body == String(pid))
    var unexpected = 0
    let other = service { _, _ in unexpected += 1; return -1 }
    var foreignError: WhisperService.WhisperError?
    other.ensureRunning { foreignError = $0 }
    check("Lebendes Elternteil: kein Signal, belegter Port sauber gemeldet",
          wait(2) { foreignError != nil } && foreignError?.description == other.portInUseMessage && unexpected == 0 && svc.isProcessRunning)
}

/// `shutdownAndWait`: bestätigtes Ende der EIGENEN Engine (normal per SIGTERM, stur per SIGKILL nach halber Zeit, sonst false).
func shutdownAndWait() throws {
    guard let port = (18979...18989).first(where: { !WhisperService.isLoopbackPortInUse($0) }) else {
        check("Freier isolierter Testport (shutdownAndWait)", false); return
    }
    setenv("WHISPER_TEST_OWNER", String(getpid()), 1)
    let vad = resources.appendingPathComponent(WhisperService.vadModelName + ".bin").path
    func isListener(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return pid > 1 && proc_pidpath(pid, &path, UInt32(path.count)) > 0
            && URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().path == engine
    }
    func started(stubborn: Bool) -> (WhisperService, pid_t)? {
        if stubborn { setenv("WHISPER_TEST_IGNORE_TERM", "1", 1) } else { unsetenv("WHISPER_TEST_IGNORE_TERM") }
        defer { unsetenv("WHISPER_TEST_IGNORE_TERM") }
        let svc = WhisperService(modelPathProvider: { field.appendingPathComponent("dummy-model").path }, engineOverride: engine, port: port,
                                 vadModelOverride: vad, signalOrphan: { _, _ in -1 })
        var ready = false
        svc.ensureRunning { ready = $0 == nil }
        guard wait(5, until: { ready }), let pid = svc.processID else { return nil }
        return (svc, pid)
    }
    // 1. Normal: SIGTERM genügt, true, Port frei
    if let (svc, pid) = started(stubborn: false) {
        var result: Bool?
        let t0 = Date()
        svc.shutdownAndWait(timeout: 4) { result = $0 }
        check("shutdownAndWait: eigene Engine per SIGTERM bestätigt beendet, Port frei, ohne SIGKILL",
              wait(5) { result != nil } && result == true && !isListener(pid) && !WhisperService.isLoopbackPortInUse(port)
              && svc.processID == nil && Date().timeIntervalSince(t0) < 2)
    } else { check("shutdownAndWait: Engine gestartet", false) }
    // 2. Stur (ignoriert SIGTERM): SIGKILL an die eigene PID nach halber Zeitgrenze, dann true
    if let (svc, pid) = started(stubborn: true) {
        var result: Bool?
        let t0 = Date()
        svc.shutdownAndWait(timeout: 1.0) { result = $0 }
        var heartbeat = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { heartbeat = true }
        let ok = wait(3) { result != nil }
        let elapsed = Date().timeIntervalSince(t0)
        check("shutdownAndWait: sture Engine nach halber Zeit per SIGKILL beendet, Main-Queue lief weiter, Port frei",
              ok && result == true && heartbeat && elapsed >= 0.5 && elapsed < 1.0 && !isListener(pid) && !WhisperService.isLoopbackPortInUse(port))
    } else { check("shutdownAndWait: sture Engine gestartet", false) }
    // 3. Zeitgrenze 0: false (nicht bestätigt), danach sauber aufräumen
    if let (svc, pid) = started(stubborn: true) {
        var result: Bool?
        svc.shutdownAndWait(timeout: 0) { result = $0 }
        check("shutdownAndWait: nicht bestätigt innerhalb der Zeitgrenze -> false", wait(1) { result != nil } && result == false)
        _ = kill(pid, SIGKILL)   // eigener Testprozess
        check("Sture Test-Engine danach beendet, Port frei", wait(3) { !isListener(pid) && !WhisperService.isLoopbackPortInUse(port) })
    } else { check("shutdownAndWait: dritte Engine gestartet", false) }
    let ws = WhisperService(modelPathProvider: { nil }, engineOverride: nil)
    var none: Bool?
    ws.shutdownAndWait { none = $0 }
    check("shutdownAndWait ohne eigene Engine: sofort true", none == true)
}

/// Weg C („Ja“ -> „Yeah.“): Sprache, die eine konkrete Anfrage tatsächlich bekommt (echter WhisperService, keine Engine).
func shortDictationLanguage() {
    let svc = WhisperService(modelPathProvider: { nil }, engineOverride: "/nicht/da", port: 18999)
    svc.preferredLanguagesProvider = { ["de-DE", "en-US"] }
    func lang(_ seconds: Double, shout: Bool = false) -> String? {
        svc.requestFields(language: svc.effectiveLanguage(audioSeconds: seconds), wantsShout: shout).first { $0.name == "language" }?.value
    }
    svc.languageProvider = { .auto }
    check("Weg C: Automatisch + 0,8 s -> language=de (Systemsprache)", lang(0.8) == "de")
    check("Weg C: Automatisch + 1,99 s -> de, 2,0 s -> auto, 5,0 s -> auto", lang(1.99) == "de" && lang(2.0) == "auto" && lang(5.0) == "auto")
    check("Weg C: Automatisch + NaN -> auto", lang(.nan) == "auto")
    check("Weg C: auch im Schrei-Modus (verbose_json, split_on_word) kurz -> de", lang(0.8, shout: true) == "de"
          && svc.requestFields(language: svc.effectiveLanguage(audioSeconds: 0.8), wantsShout: true).contains { $0.name == "split_on_word" && $0.value == "true" })
    svc.languageProvider = { .en }
    check("Weg C: feste Sprache Englisch bei 0,8 s bleibt en", lang(0.8) == "en")
    svc.languageProvider = { .auto }
    svc.preferredLanguagesProvider = { ["ko-KR"] }
    check("Weg C: nicht unterstützte Systemsprache ko-KR bei 0,8 s -> auto", lang(0.8) == "auto")
}

/// Fenster-Kontext: `window_context=false` in jeder Anfrage, `max_context=0` ohne Wörterbuch-Hinweis und im Zweitlauf.
func contextFields() {
    func list(_ f: [(name: String, value: String)]) -> [String] { f.map { "\($0.name)=\($0.value)" } }
    func fields(_ prompt: String?, shout: Bool = false, retry: Bool = false) -> [String] {
        list(WhisperService.inferenceFields(language: .de, wantsShout: shout, prompt: prompt, disableContext: retry))
    }
    let base = ["temperature=0.0", "response_format=json", "language=de"]
    check("Felder mit Wörterbuch-Hinweis: …prompt, window_context=false, kein max_context",
          fields("  Kubernetes  ") == base + ["prompt=Kubernetes", "window_context=false"])
    check("Felder ohne Wörterbuch-Hinweis (nil, leer, nur Leerraum): window_context=false und max_context=0, kein prompt",
          [nil, "", "  \n\t "].allSatisfy { fields($0) == base + ["window_context=false", "max_context=0"] })
    check("Felder im Zweitlauf mit Hinweis: prompt bleibt, dazu max_context=0",
          fields("Kubernetes", retry: true) == base + ["prompt=Kubernetes", "window_context=false", "max_context=0"])
    check("Felder im Zweitlauf ohne Hinweis: max_context=0 genau einmal", fields(nil, retry: true) == base + ["window_context=false", "max_context=0"])
    check("Felder im Schrei-Modus: verbose_json, split_on_word=true, dieselben Kontext-Felder",
          fields("Kubernetes", shout: true) == ["temperature=0.0", "response_format=verbose_json", "language=de", "split_on_word=true",
                                                 "prompt=Kubernetes", "window_context=false"]
          && fields("Kubernetes", shout: true, retry: true).suffix(2) == ["window_context=false", "max_context=0"]
          && fields(nil, shout: true).suffix(2) == ["window_context=false", "max_context=0"])
    check("isContextFree erkennt genau max_context=0",
          WhisperService.isContextFree([("max_context", "0")]) && !WhisperService.isContextFree([("max_context", "64")])
          && !WhisperService.isContextFree([("window_context", "false")]) && !WhisperService.isContextFree([]))
    var prompt: String? = "Kubernetes"
    let svc = WhisperService(modelPathProvider: { nil }, engineOverride: "/nicht/da", port: 18999, promptProvider: { prompt })
    let first = list(svc.requestFields(language: .de, wantsShout: false)), retry = list(svc.requestFields(language: .de, wantsShout: false, disableContext: true))
    prompt = "   "
    let empty = list(svc.requestFields(language: .de, wantsShout: false))
    check("requestFields des Dienstes: Hinweis je Anfrage frisch gelesen; erster Lauf ohne, Zweitlauf mit max_context=0; leerer Hinweis sofort max_context=0",
          first == base + ["prompt=Kubernetes", "window_context=false"] && retry == first + ["max_context=0"]
          && empty == base + ["window_context=false", "max_context=0"])
    check("Ohne gesetzten Wächter ist der Zweitlauf aus (die App setzt ihn in AppDelegate)", svc.loopGuard == nil)
    let unitsJSON = WhisperService.guardUnits(json: ["text": " eins zwei\n drei\n"])
    let unitsVerbose = WhisperService.guardUnits(json: ["text": " eins zwei drei\n", "segments": [["text": " eins zwei"], ["text": " drei"], ["start": 1.0]]])
    check("guardUnits: json -> die Zeilen des Rohtexts; verbose_json -> zusätzlich die Segment-Texte als eigene Folge; ohne Text keine Folge",
          unitsJSON == [[" eins zwei", " drei"]] && unitsVerbose == [[" eins zwei drei"], [" eins zwei", " drei"]] && WhisperService.guardUnits(json: [:]).isEmpty)
    check("hasWords: Buchstaben oder Ziffern zählen, Leerraum und Satzzeichen nicht",
          WhisperService.hasWords("Ja.") && WhisperService.hasWords(" 7 ") && !WhisperService.hasWords("") && !WhisperService.hasWords(" \n\t ")
          && !WhisperService.hasWords("... !?"))
    check("Transcription: afterLoop ist im Normalfall false und Teil des Vergleichs",
          !WhisperService.Transcription(text: "x", language: .de).afterLoop
          && WhisperService.Transcription(text: "x", language: .de) != WhisperService.Transcription(text: "x", language: .de, afterLoop: true))
    L10n.select(.de)
    let de = WhisperService.WhisperError.repetitionLoopDetected
    L10n.select(.en)
    let en = WhisperService.WhisperError.repetitionLoopDetected
    L10n.select(.de)
    check("Fehlerfall repetitionLoopDetected: eigenes Merkmal, nicht „abgebrochen“, Meldung in DE und EN",
          de.repetitionLoop && !de.cancelled && en.repetitionLoop
          && de.description == "Die Erkennung lief in eine Wiederholungsschleife, der Text wurde verworfen"
          && en.description == "Recognition got stuck in a repetition loop, so the text was discarded"
          && !WhisperService.WhisperError(description: "x").repetitionLoop && !WhisperService.WhisperError(description: "x", cancelled: true).repetitionLoop)
}

/// Weiche Silero-VAD-Schwellen und Padding direkt hinter `--vad -vm <Modell>`.
func softVADArguments() {
    let args = WhisperService.serverArguments(model: "m.bin", threads: 6, port: 18999, vadModel: "v.bin", language: .de)
    func values(_ flag: String) -> [String] {
        args.indices.filter { args[$0] == flag && args.indices.contains($0 + 1) }.map { args[$0 + 1] }
    }
    let expected: [(String, String)] = [("-vt", "0.35"), ("-vspd", "100"), ("-vsd", "450"), ("-vo", "0.15"), ("-vp", "200")]
    let flat = expected.flatMap { [$0.0, $0.1] }
    for (flag, value) in expected { check("Weiches VAD: \(flag) \(value) genau einmal", values(flag) == [value]) }
    check("Weiche VAD-Werte und Padding stehen in softVADParameters (in dieser Reihenfolge)",
          WhisperService.softVADParameters.map { [$0.flag, $0.value] } == expected.map { [$0.0, $0.1] })
    let head = ["-m", "m.bin", "-l", DictationLanguage.de.whisperCode, "-t", "6", "--host", "127.0.0.1", "--port", "18999", "-sns", "--vad", "-vm", "v.bin"]
    check("Übrige Argumente unverändert (-m -l -t --host --port -sns --vad -vm), weiche Werte direkt dahinter",
          args == head + flat)
    check("Kein -nt (Zeitmarken bleiben an)", !args.contains("-nt"))
    check("Speech-Padding 200 ms statt Engine-Standard 30 ms", values("-vp") == ["200"] && !args.contains("--vad-speech-pad-ms"))
    check("Keine alten Engine-Standardwerte (0.50 / 250 ms Sprache / 100 ms Stille / 0.10)",
          values("-vt") != ["0.50"] && values("-vspd") != ["250"] && values("-vsd") != ["100"] && values("-vo") != ["0.10"])
    for l in DictationLanguage.allCases {
        let a = WhisperService.serverArguments(model: "m.bin", threads: 6, port: 18999, vadModel: "v.bin", language: l)
        check("Weiches VAD in jeder Sprache (\(l.rawValue))", Array(a.suffix(flat.count)) == flat)
    }
}

func vadTraceOwnership() {
    let segment1 = "whisper_vad: vad_segment_info: orig_start: 0.31, orig_end: 4.84, vad_start: 0.00, vad_end: 4.53"
    let segment2 = "whisper_vad: vad_segment_info: orig_start: 5.30, orig_end: 8.71, vad_start: 4.78, vad_end: 8.19"
    let complete = "whisper_vad: Created time mapping table with 6 points"
    let count = "whisper_vad: detected 2 speech segments"
    var parser = WhisperVADTraceParser(filename: "new.wav")
    let old = "whisper_vad: vad_segment_info: orig_start: 10.00, orig_end: 10.50, vad_start: 0.00, vad_end: 0.50"
    for line in ["operator(): processing 'old.wav' (1024 samples)", "whisper_vad: detected 1 speech segments", old, complete] { parser.consume(line) }
    check("Zeitblöcke eines abgebrochenen Auftrags werden verworfen", parser.takeTimeline(for: "old.wav").originalTime(0) == nil)
    for line in ["operator(): processing 'new.wav' (132000 samples)", count, segment1, segment2, complete] { parser.consume(line) }
    let mapped = parser.takeTimeline(for: "new.wav")
    check("Zwei Silero-Blöcke des aktuellen Auftrags übernommen",
          abs((mapped.originalTime(0.19) ?? -1) - 0.50) < 0.001 && abs((mapped.originalTime(5.03) ?? -1) - 5.55) < 0.001)
    check("Überhang und eingefügte Stille bleiben vorwärtsgeordnet",
          [4.53, 4.62, 4.67, 4.73, 4.78].compactMap(mapped.originalTime).map { Int(($0 * 100).rounded()) } == [484, 493, 498, 530, 530])
    check("Verbrauchte Zeitblöcke werden nicht wiederverwendet", parser.takeTimeline(for: "new.wav").originalTime(0) == nil)
    parser = WhisperVADTraceParser(filename: "incomplete.wav")
    for line in ["operator(): processing 'incomplete.wav' (132000 samples)", count, segment1, complete] { parser.consume(line) }
    check("Unvollständige VAD-Zuordnung bleibt unverfügbar", parser.takeTimeline(for: "incomplete.wav").originalTime(0) == nil)
}

/// Optionaler realer Check mit eigener Test-Engine + echtem Modell auf freiem Testport (nie installierte App, nie 18971/18974):
/// WHISPER_REAL_ENGINE=<whisper-server aus eigenem Arbeitsordner> WHISPER_REAL_MODEL=<ggml-*.bin>. Ohne beide: ausdrücklich übersprungen.
/// Audio per `say` (Anna): Stille und Klick müssen leer bleiben; auf 154 ms gekürzte Kurzwörter („Ja“, „Nein“, „So“, „Mit“) vor
/// 300 ms Pause und dem Satz „Klara kommt gleich vorbei.“ müssen mit weichem VAD erhalten bleiben. Die Kontrolle mit den
/// Engine-Standardwerten wird nur ausgegeben (modellabhängig), nicht geprüft. Das Modell schreibt „Klara“ oft als „Clara“.
func realVAD() {
    let env = ProcessInfo.processInfo.environment
    guard let eng = env["WHISPER_REAL_ENGINE"], let model = env["WHISPER_REAL_MODEL"] else {
        print("ÜBERSPRUNGEN  Realer VAD-Check (WHISPER_REAL_ENGINE / WHISPER_REAL_MODEL nicht gesetzt)"); return
    }
    // Wie tools/schreitextcheck/run.sh: weder Engine noch Modell aus installierten Apps oder deren Datenordnern.
    let forbidden = ["/Applications/", "Application Support/Bubblehead", "Application Support/Superbubble"]
    let resolved = [eng, model].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    guard !(([eng, model] + resolved).contains { path in forbidden.contains { path.contains($0) } }) else {
        check("Realer VAD-Check: Engine und Modell nicht aus /Applications oder den App-Datenordnern", false); return
    }
    guard FileManager.default.isExecutableFile(atPath: eng), FileManager.default.fileExists(atPath: model) else {
        check("Realer VAD-Check: Engine und Modell vorhanden", false); return
    }
    guard let port = (18979...18989).first(where: { !WhisperService.isLoopbackPortInUse($0) }) else {
        check("Realer VAD-Check: freier Testport", false); return
    }
    let vad = resources.appendingPathComponent(WhisperService.vadModelName + ".bin").path
    func say(_ text: String, _ name: String) -> [Int16]? {
        let url = field.appendingPathComponent(name)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", "Anna", "-o", url.path, "--data-format=LEI16@16000", text]
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0, let d = try? Data(contentsOf: url), d.count > 44 else { return nil }
        var i = 12
        while i + 8 <= d.count {   // RIFF-Chunks bis "data"
            let size = Int(d[i + 4]) | Int(d[i + 5]) << 8 | Int(d[i + 6]) << 16 | Int(d[i + 7]) << 24
            if String(decoding: d[i..<i + 4], as: UTF8.self) == "data" {
                let body = d[(i + 8)..<min(d.count, i + 8 + size)]
                return stride(from: body.startIndex, to: body.endIndex - 1, by: 2).map { Int16(bitPattern: UInt16(body[$0]) | UInt16(body[$0 + 1]) << 8) }
            }
            i += 8 + size + (size & 1)
        }
        return nil
    }
    func trimmed(_ a: [Int16]) -> [Int16] {
        guard let f = a.firstIndex(where: { abs(Int($0)) > 300 }), let l = a.lastIndex(where: { abs(Int($0)) > 300 }) else { return [] }
        return Array(a[f...l])
    }
    func wav(_ samples: [Int16]) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + samples.count * 2); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16); d.append(contentsOf: Array("data".utf8)); u32(samples.count * 2)
        for s in samples { withUnsafeBytes(of: s.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }
    func silence(_ s: Double) -> [Int16] { [Int16](repeating: 0, count: Int(16000 * s)) }
    guard let rest = say("Klara kommt gleich vorbei.", "real-rest.wav") else {
        check("Realer VAD-Check: Testsprache per say erzeugt", false); return
    }
    // Kurzwörter, jeweils auf 154 ms gekürzt (10 ms Ausblendung), 0,8 s Stille davor, 300 ms Pause, dann der Satz.
    // Gemessen am 30.11.2026 mit ggml-small: „Ja“, „Nein“ und „So“ schneidet das Standard-VAD hier ab, das weiche behält sie;
    // „Mit“ bleibt mit Small in beiden Einstellungen (daher nur Zusatzprüfung).
    let words = ["Ja", "Nein", "So", "Mit"]
    var cases: [(String, [Int16])] = []
    var click = silence(3); for k in 0..<80 { click[24000 + k] = Int16((k % 2 == 0 ? -20000.0 : 20000.0) * (1 - Double(k) / 80)) }
    cases.append(("silence", silence(3))); cases.append(("click", click))
    for word in words {
        guard let raw = say(word, "real-\(word).wav") else { check("Realer VAD-Check: Testsprache „\(word)“ per say erzeugt", false); return }
        var short = Array(trimmed(raw).prefix(Int(0.154 * 16000)))
        for k in 0..<min(160, short.count) { short[short.count - 1 - k] = Int16(Double(short[short.count - 1 - k]) * Double(k) / 160) }
        cases.append((word, silence(0.8) + short + silence(0.3) + trimmed(rest) + silence(0.5)))
    }
    func run(extra: Bool) -> [String: String]? {
        var args = WhisperService.serverArguments(model: model, threads: 6, port: port, vadModel: vad, language: .de)
        if !extra, let i = args.firstIndex(of: "-vm") { args = Array(args.prefix(i + 2)) }   // Kontrolle: Engine-Standardwerte
        let p = Process()
        p.executableURL = URL(fileURLWithPath: eng)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        defer { p.terminate(); p.waitUntilExit() }
        guard wait(120, until: { WhisperService.isLoopbackPortInUse(port) }) else { return nil }
        var out: [String: String] = [:]
        for (name, samples) in cases {
            let boundary = "B" + UUID().uuidString
            var body = Data()
            func add(_ s: String) { body.append(contentsOf: Array(s.utf8)) }
            for (k, v) in [("temperature", "0.0"), ("response_format", "json"), ("language", "de")] {
                add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n")
            }
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n")
            body.append(wav(samples)); add("\r\n--\(boundary)--\r\n")
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
            req.httpMethod = "POST"; req.httpBody = body; req.timeoutInterval = 120
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var reply: Data?, done = false
            URLSession.shared.dataTask(with: req) { d, _, _ in reply = d; done = true }.resume()
            _ = wait(130) { done }
            let text = (reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["text"] as? String
            out[name] = (text ?? "<keine Antwort>").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }
    if let std = run(extra: false) { print("Info (nur Kontrolle, Engine-Standardwerte): \(std)") }
    _ = wait(1) { !WhisperService.isLoopbackPortInUse(port) }
    guard let soft = run(extra: true) else { check("Realer VAD-Check: Engine mit weichem VAD gestartet", false); return }
    print("Info (weiches VAD): \(soft)")
    check("Echt: Stille bleibt leer", soft["silence"] == "")
    check("Echt: Klick bleibt leer", soft["click"] == "")
    for word in words {
        check("Echt: 154-ms-Wort „\(word)“ vor 300-ms-Pause bleibt erhalten (weiches VAD): \(soft[word] ?? "nil")",
              soft[word]?.lowercased().hasPrefix(word.lowercased()) == true && soft[word]?.lowercased().contains("kommt gleich vorbei") == true)
    }
    check("Echt: Testport danach frei", wait(3) { !WhisperService.isLoopbackPortInUse(port) })
}

verification()
softVADArguments()
vadTraceOwnership()
shortDictationLanguage()
contextFields()
do { try integration() } catch { check("Integration: \(error)", false) }
do { try shutdownAndWait() } catch { check("shutdownAndWait: \(error)", false) }
realVAD()
print("whispercheck: \(passed)/\(passed + failures)")
exit(failures == 0 ? 0 : 1)
