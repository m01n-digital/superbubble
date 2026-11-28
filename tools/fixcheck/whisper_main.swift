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

verification()
shortDictationLanguage()
do { try integration() } catch { check("Integration: \(error)", false) }
do { try shutdownAndWait() } catch { check("shutdownAndWait: \(error)", false) }
print("whispercheck: \(passed)/\(passed + failures)")
exit(failures == 0 ? 0 : 1)
