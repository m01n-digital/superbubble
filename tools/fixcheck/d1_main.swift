import Cocoa
import CoreAudio

let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("d1-" + UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
var failures = 0, checks = 0
func check(_ label: String, _ ok: Bool) {
    checks += 1
    if !ok { failures += 1 }
    print("[\(ok ? "OK" : "FEHL")] \(label)")
}

let cases: [(String, DictationLanguage, String)] = [
    ("Ähm, ich gehe.", .de, "Ich gehe."), (", ich gehe.", .de, "Ich gehe."),
    ("Äh, öhm, wir gehen. Ähm, ich bleibe.", .de, "Wir gehen. Ich bleibe."),
    ("Ähnlich wie Ähre und ähneln. Er geht um acht.", .de, "Ähnlich wie Ähre und ähneln. Er geht um acht."),
    ("Ich gehe um acht.", .auto, "Ich gehe um acht."), ("Um, we agree.", .en, "We agree."),
    ("Uhr, Uhrzeit, Ohr, herum, Thermometer, rhythm, äh2, 3äh, früh.", .auto, "Uhr, Uhrzeit, Ohr, herum, Thermometer, rhythm, äh2, 3äh, früh."),
    ("Wir wir gehen, ich ich auch.", .de, "Wir gehen, ich auch."), ("ich, ich gehe", .de, "ich, ich gehe"),
    ("Die die der der das das had had that that", .auto, "Die die der der das das had had that that"),
    ("Ich ähm, nehme ähh meine öh öhm ehm hmm mhm uh uhm erm Tasche.", .de, "Ich nehme meine Tasche."),
    ("Well uh, I I had had tea.", .en, "Well I had had tea."), ("ähm", .de, ""),
    ("Ob sie sie gestern gesehen hat, weiß ich nicht.", .de, "Ob sie sie gestern gesehen hat, weiß ich nicht."),
    ("Gebt ihr ihr das Buch zurück.", .de, "Gebt ihr ihr das Buch zurück."),
    ("Ich habe es es gesehen", .de, "Ich habe es es gesehen"),
    ("Wir wir gehen", .de, "Wir gehen"), ("ich ich habe", .de, "ich habe"),
    ("What it is is clear.", .en, "What it is is clear."),
    ("Das Sieb Sieb bleibt.", .de, "Das Sieb bleibt."),
    ("Das war, ähm.", .de, "Das war."),
    ("Er nimmt um acht die Ähre.", .auto, "Er nimmt um acht die Ähre.")
]
for (input, language, expected) in cases {
    let result = TextCleanup.apply(input, language: language)
    check("Text \(input) → \(result)", result == expected)
}

let dict = DictionaryStore(supportDir: root, containmentRoot: root)
try dict.update(prompt: "", replacements: [.init(original: "meine Anschrift", with: "Büro"),
                                           .init(original: "meine Anschrift privat", with: " Ähm $1\r\nMusterweg 4\rOrt ")])
let reload = DictionaryStore(supportDir: root, containmentRoot: root)
let cleaned = TextCleanup.apply("meine äh Anschrift\t\tprivat", language: .de)
check("Filter vor Textbaustein, längster Auslöser, wörtliches $1, CRLF/CR und Persistenz",
      reload.apply(to: cleaned) == "Ähm $1\nMusterweg 4\nOrt")
check("Mehrwort-Auslöser über Zeilengrenze", reload.apply(to: "meine\nAnschrift") == "Büro")

final class Output: MediaOutput {
    var defaultID: AudioDeviceID = 10
    var muted: UInt32? = 0
    var level: Float32 = 0.625
    var disconnected: AudioDeviceID?
    var writable = true, restoreWorks = true
    var calls: [String] = []
    func defaultDevice() -> AudioDeviceID? { calls.append("device"); return defaultID }
    func mute(_ device: AudioDeviceID) -> UInt32? { calls.append("mute? \(device)"); return device == disconnected ? nil : muted }
    func volume(_ device: AudioDeviceID) -> Float32? { calls.append("volume? \(device)"); return device == disconnected ? nil : level }
    func setMute(_ value: UInt32, device: AudioDeviceID) -> Bool {
        calls.append("mute \(device) \(value)")
        guard writable && (value != 0 || restoreWorks) else { return false }
        muted = value
        return true
    }
    func setVolume(_ value: Float32, device: AudioDeviceID) -> Bool {
        calls.append("volume \(device) \(value)")
        guard value == 0 || restoreWorks else { return false }
        level = value
        return true
    }
}
do {
    let output = Output()
    let locked = MediaDucking(restricted: true, backend: output)
    locked.begin(); locked.restore()
    check("Testlauf berührt das Backend nie", output.calls.isEmpty)
}
do {
    let out = Output()
    let duck = MediaDucking(restricted: false, backend: out)
    out.muted = 1
    duck.begin(); duck.restore()
    check("Schon stumm bleibt stumm", out.calls == ["device", "mute? 10"] && out.muted == 1)
    out.muted = 0
    duck.begin(); duck.begin()
    check("Wiederholter Start schaltet genau einmal stumm", out.muted == 1 && out.calls.filter { $0 == "mute 10 1" }.count == 1)
    out.defaultID = 11
    out.restoreWorks = false; duck.restore(); out.restoreWorks = true; duck.restore()
    check("Wiederherstellung am ursprünglichen Gerät, auch nach temporärem Fehler", out.muted == 0 && out.calls.last == "mute 10 0")
    duck.begin(); out.muted = 0; duck.restore()
    check("Manuell entmutet: keine weitere Änderung", out.calls.last == "mute? 11")
    out.writable = false
    duck.begin()
    check("Nicht schreibbares Mute: Volume-Fallback", out.level == 0)
    out.restoreWorks = false; duck.restore()
    check("Volume bleibt nach Schreibfehler zum Wiederholen vorgemerkt", out.level == 0)
    out.restoreWorks = true; duck.restore()
    check("Volume wird exakt wiederhergestellt", out.level == 0.625)
    out.muted = nil; duck.begin(); out.level = 0.3; duck.restore()
    check("Manuelle Lautstärke bleibt erhalten", out.level == 0.3 && out.calls.last == "volume? 11")
    out.level = 0; out.calls = []; duck.begin(); duck.restore()
    check("Bereits lautlos ohne Mute-Property", out.calls == ["device", "mute? 11", "volume? 11"])
}
for useVolume in [false, true] {
    let out = Output()
    out.writable = !useVolume
    let duck = MediaDucking(restricted: false, backend: out)
    duck.begin()
    check("Gerät 10 stumm (Volume-Fallback \(useVolume))", useVolume ? out.level == 0 : out.muted == 1)
    out.disconnected = 10
    out.defaultID = 20
    out.muted = 0
    out.level = 0.75
    out.calls = []
    duck.restore()
    check("Abgezogenes Gerät nur gelesen", out.calls == [useVolume ? "volume? 10" : "mute? 10"])
    duck.begin()
    check("Neues Standardgerät 20 stumm", out.calls.last == (useVolume ? "volume 20 0.0" : "mute 20 1"))
    duck.restore()
    check("Neues Standardgerät 20 wiederhergestellt", out.muted == 0 && out.level == 0.75)
}
let board = TestRunIsolation.pasteboard(testRun: true)
defer { board.releaseGlobally() }
for path in ["stop", "cancel", "failure", "sleep", "shutdown", "deinit", "toggle", "off"] {
    let out = Output()
    let duck = MediaDucking(restricted: false, backend: out)
    var dc: DictationController? = DictationController(whisper: WhisperService(modelPathProvider: { nil }, engineOverride: nil),
        models: ModelStore(labSupportDir: root, devOverridePath: nil, defaults: MemoryDefaults()), history: HistoryStore(supportDir: root),
        restricted: true, media: duck, pasteboard: board)
    dc!.muteMediaEnabled = { path != "off" }
    dc!.recordingDidStart()
    check("Vor erstem Puffer keine Stummschaltung", out.calls.isEmpty)
    dc!.audio.onFirstBuffer?()
    check("Aufnahmestart \(path)", path == "off" ? out.calls.isEmpty : out.muted == 1)
    switch path {
    case "stop", "off": dc!.toggleFromMenu()
    case "cancel": dc!.cancelRecording(silent: false)
    case "failure": dc!.audio.onFailure?("fixture")
    case "sleep": dc!.systemInterrupted()
    case "shutdown": dc!.shutdown()
    case "deinit": dc = nil
    case "toggle": dc!.mode = .toggleOnly; dc!.hotkeyPressed()
    default: break
    }
    check("Aufnahmeende \(path)", out.muted == 0 && (path != "toggle" || dc?.state == .idle))
}
// Nullverzögerung: Der fällige Auftrag läuft erst, wenn die Main Queue wieder freigegeben wird.
for path in ["recording", "cancel", "stop", "failure", "sleep", "shutdown", "deinit", "restart", "disabled"] {
    let out = Output()
    var enabled = true
    var dc: DictationController? = DictationController(whisper: WhisperService(modelPathProvider: { nil }, engineOverride: nil),
        models: ModelStore(labSupportDir: root, devOverridePath: nil, defaults: MemoryDefaults()), history: HistoryStore(supportDir: root),
        restricted: true, media: MediaDucking(restricted: false, backend: out), pasteboard: board,
        mediaDuckDelay: 0, playStartSound: { out.calls.append("start"); return true })
    dc!.muteMediaEnabled = { enabled }
    dc!.recordingDidStart()
    dc!.audio.onFirstBuffer?()
    check("Startton vor verzögerter Stummschaltung \(path)", out.calls == ["start"])
    switch path {
    case "cancel": dc!.cancelRecording(silent: true)
    case "stop": dc!.toggleFromMenu()
    case "failure": dc!.audio.onFailure?("fixture")
    case "sleep": dc!.systemInterrupted()
    case "shutdown": dc!.shutdown()
    case "deinit": dc = nil
    case "restart":
        dc!.recordingDidStart()
        dc!.audio.onFirstBuffer?()
    case "disabled": enabled = false
    default: break
    }
    var drained = false
    DispatchQueue.main.async { drained = true }
    let timeout = Date(timeIntervalSinceNow: 2)
    while !drained && Date() < timeout { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001)) }
    let shouldDuck = path == "recording" || path == "restart"
    check("Fälliger Auftrag \(path)", drained && out.muted == (shouldDuck ? 1 : 0)
          && out.calls.filter { $0 == "device" }.count == (shouldDuck ? 1 : 0))
}
do {
    let out = Output()
    var duck: MediaDucking? = MediaDucking(restricted: false, backend: out)
    duck?.begin(); duck = nil
    check("MediaDucking.deinit", out.muted == 0)
}
let restricted = SoundEffects(restricted: true)
let disabled = SoundEffects(restricted: false)
disabled.enabled = { false }
var cues = Set<Data>()
for cue in SoundEffects.Cue.allCases {
    let bytes = SoundEffects.wav(cue)
    let file = root.appendingPathComponent("cue.wav")
    try bytes.write(to: file)
    let pcm = AudioCapture.readWAV16(file) ?? []
    func uint32(_ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian }
    }
    let peak = pcm.map { abs(Int($0)) }.max() ?? 0
    let validWave = cue == .pop
        ? pcm.count == 2640 && (11797...13762).contains(peak) && pcm.last == 0
        : (1900...2800).contains(pcm.count) && (501..<8000).contains(peak)
    if cue == .pop { print("Plopp: \(pcm.count) Samples, Peak \(peak)/32767") }
    check("PCM \(cue): RIFF, Größe, 24 kHz, Länge und weiche Amplitude", bytes.starts(with: "RIFF".utf8)
          && uint32(4) == bytes.count - 8 && uint32(24) == 24000 && uint32(40) == pcm.count * 2
          && validWave && pcm.first == 0)
    check("Kein Ton in beiden Sperren \(cue)", !restricted.play(cue) && !disabled.play(cue))
    cues.insert(bytes)
    check("Deterministische Samples \(cue)", bytes == SoundEffects.wav(cue))
}
check("Fünf unterscheidbare Klänge", cues.count == 5)
let mic = MicrophoneDevice(id: 42, uid: "usb", name: "USB")
var list = [mic], binds = 0, reads = 0, bindWorks = true
func route(_ uid: String) -> MicrophoneDevice.Route {
    MicrophoneDevice.route(uid: uid, devices: { reads += 1; return list }) { device in binds += 1; return bindWorks && device == mic }
}
check("Standard ohne Auflistung/Bindung", route("") == .system && reads == 0 && binds == 0)
check("UID explizit binden", route("usb") == .selected && binds == 1)
list = []
check("Abgezogen: Fallback ohne Bindung", route("usb") == .missing && binds == 1)
list = [mic]; bindWorks = false
check("Bindefehler: Fallback", route("usb") == .bindingFailed)
bindWorks = true
check("Wieder angeschlossen: dieselbe Wunsch-UID greift", route("usb") == .selected)
// Füllwörter in genau der Sprache, die der Auftrag an Whisper geschickt hat (Review-Befund 2): echter Controller
// (History-Retry), echter WhisperService, kleine Python-Attrappe der Engine auf freiem Testport (protokolliert das
// Formularfeld „language“ und antwortet nach 1 s). Zwischen Anfrage und Antwort wird die Sprache auf Englisch gestellt.
// Eigene Zwischenablage, Speicher-Defaults, kein Ton, nichts außerhalb des Prüfordners.
do {
    let resources = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true) : nil
    let vad = resources?.appendingPathComponent(WhisperService.vadModelName + ".bin").path
    let port = (18979...18989).first { !WhisperService.isLoopbackPortInUse($0) }
    if let vad = vad, FileManager.default.fileExists(atPath: vad), let port = port {
        let langLog = root.appendingPathComponent("sprache.log"), engine = root.appendingPathComponent("engine.py")
        let script = """
        #!/usr/bin/python3 -I
        import http.server, json, os, re, sys, threading, time
        a = sys.argv[1:]
        host, port = a[a.index("--host") + 1], int(a[a.index("--port") + 1])
        assert host == "127.0.0.1" and 18979 <= port <= 18989
        parent = os.getppid()
        def wache():
            while os.getppid() == parent: time.sleep(0.2)
            os._exit(0)
        threading.Thread(target=wache, daemon=True).start()
        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *x): pass
            def antwort(self, body, typ):
                self.send_response(200); self.send_header("Content-Type", typ); self.send_header("Content-Length", str(len(body)))
                self.end_headers(); self.wfile.write(body)
            def do_GET(self): self.antwort(b"ok", "text/plain")
            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
                m = re.search(rb'name="language"\\r\\n\\r\\n([a-z]+)\\r\\n', body)
                with open("\(langLog.path)", "a") as f: f.write((m.group(1).decode() if m else "?") + "\\n")
                time.sleep(1.0)
                self.antwort(json.dumps({"text": " Wir treffen uns um 8 Uhr.\\n"}).encode(), "application/json")
        http.server.HTTPServer((host, port), H).serve_forever()
        """
        try! script.write(to: engine, atomically: true, encoding: .utf8)
        chmod(engine.path, 0o755)
        let model = root.appendingPathComponent("attrappe.bin")
        try! Data("kein echtes Modell".utf8).write(to: model)
        let models = ModelStore(labSupportDir: root, devOverridePath: model.path, defaults: MemoryDefaults())
        let history = HistoryStore(supportDir: root)
        let whisper = WhisperService(modelPathProvider: { models.usablePath }, engineOverride: engine.path, port: port, vadModelOverride: vad)
        let pb = NSPasteboard(name: NSPasteboard.Name("superbubble-d1-" + UUID().uuidString))
        let ctrl = DictationController(whisper: whisper, models: models, history: history, restricted: true, pasteboard: pb)
        var lang = DictationLanguage.de
        whisper.languageProvider = { lang }
        ctrl.fillerCleanupEnabled = { true }
        let wav = history.newRecordingURL(id: "sprache")
        _ = AudioCapture.writeWAV(samples: [Int16](repeating: 0, count: 16000 * 5), sampleRate: 16000, to: wav)
        history.add(HistoryEntry(id: "sprache", timestamp: Date(), durationSeconds: 5, processingMs: 0, text: "",
                                 wavFile: wav.lastPathComponent, status: .failed, note: "Prüfung"))
        func logged() -> [String] { ((try? String(contentsOf: langLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func spinUntil(_ seconds: Double, _ cond: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return cond()
        }
        // 1. Anfrage mit Deutsch, während der Transkription auf Englisch umgestellt
        ctrl.retry(entryID: "sprache")
        let sent1 = spinUntil(30) { logged().count == 1 }
        lang = .en
        let done1 = spinUntil(30) { ctrl.state == .idle && logged().count == 1 }
        let text1 = history.entry(id: "sprache")?.text ?? "nil"
        check("Füllwörter: Anfrage Deutsch, danach auf Englisch umgestellt -> Bereinigung bleibt Deutsch („um“ bleibt): \(text1)",
              sent1 && done1 && logged() == ["de"] && text1 == "Wir treffen uns um 8 Uhr.")
        // 2. Gegenprobe: Anfrage von Anfang an Englisch -> englisches Füllwort „um“ wird entfernt
        ctrl.retry(entryID: "sprache")
        let done2 = spinUntil(30) { logged().count == 2 } && spinUntil(30) { ctrl.state == .idle }
        let text2 = history.entry(id: "sprache")?.text ?? "nil"
        check("Gegenprobe: Anfrage Englisch -> Bereinigung Englisch („um“ entfällt): \(text2)",
              done2 && logged() == ["de", "en"] && text2 == "Wir treffen uns 8 Uhr.")
        whisper.shutdown()
        check("Test-Engine beendet, Port \(port) frei", spinUntil(5) { !WhisperService.isLoopbackPortInUse(port) })
        pb.releaseGlobally()
    } else {
        check("Füllwort-Sprachbindung: VAD-Modell und freier Testport vorhanden", false)
    }
}
print("D1: \(checks) Prüfungen, \(failures) Fehler")
if failures > 0 { exit(1) }
