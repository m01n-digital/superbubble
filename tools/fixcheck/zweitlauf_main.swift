import Cocoa

// Prüft den Zweitlauf ohne Fenster-Kontext an unverändertem App-Code (WhisperService, DictationController, TranscriptGuard),
// dazu den Auftragswechsel mit Wiedereintritt aus einem Abbruch-Callback (Abschnitt E).
// Der Test-Listener spielt die Engine nach Skript (WHISPER_TEST_SCRIPT): echte HTTP-Anfragen auf einem isolierten
// Loopback-Port, kein Modell, kein Mikrofon, kein Fenster. Ausgeliefert wird nur in eine eigene Zwischenablage, die
// System-Zwischenablage wird nicht angefasst. Alle Texte sind frei erfunden.
// Aufruf: zweitlaufcheck <ordner-mit-whisper-server> <Resources>
let field = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let resources = URL(fileURLWithPath: CommandLine.arguments[2])
let engine = field.appendingPathComponent("whisper-server").path
L10n.resourcesRootOverride = resources
L10n.select(.de)
PasteService.testOnlyTargetBundleID = "pruefung.kein-ziel"   // es gibt in dieser Prüfung nie ein Einfügeziel
setenv("WHISPER_TEST_OWNER", String(getpid()), 1)

// Protokollzeilen (NSLog) dieses Laufs in eine Datei: am Ende wird geprüft, dass kein Diktatinhalt darin steht.
let logFile = field.appendingPathComponent("zweitlauf-protokoll.txt")
freopen(logFile.path, "w", stderr)

var passed = 0, failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if ok { passed += 1 } else { failures += 1 }
    print("\(ok ? "OK" : "FEHLER")  \(name)\(detail.isEmpty ? "" : " | \(detail)")")
}
func wait(_ seconds: Double, until condition: () -> Bool) -> Bool {
    let end = DispatchTime.now() + seconds
    while !condition() && DispatchTime.now() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    return condition()
}
func spin(_ seconds: Double) { _ = wait(seconds) { false } }

let port: Int = {
    guard let free = (18979...18989).first(where: { !WhisperService.isLoopbackPortInUse($0) }) else {
        print("FEHLER  Freier isolierter Testport"); exit(1)
    }
    return free
}()
print("Loopback-Testport \(port)")
let vad = resources.appendingPathComponent(WhisperService.vadModelName + ".bin").path
let commandVBefore = PasteService.commandVPosts

// MARK: Testdaten

let intro = "Wir treffen uns morgen am Bahnhof."
let loopSentence = "Der Zug fährt heute pünktlich."
let cleanText = "Wir treffen uns morgen am Bahnhof. Danach fahren wir gemeinsam in die Stadt."
let tripleText = "Wir treffen uns morgen am Bahnhof. Bitte prüfe das. Bitte prüfe das. Bitte prüfe das."
let loopMessage = "Die Erkennung lief in eine Wiederholungsschleife, der Text wurde verworfen"
/// Antwort im Format `json`: je Segment eine Zeile mit führendem Leerzeichen, wie die Engine sie liefert.
func plainReply(_ sentences: [String]) -> [String: Any] { ["text": sentences.map { " \($0)\n" }.joined()] }
let loopReply = plainReply([intro] + Array(repeating: loopSentence, count: 30))
let cleanReply = plainReply(["Wir treffen uns morgen am Bahnhof.", "Danach fahren wir gemeinsam in die Stadt."])
let tripleReply = plainReply([intro, "Bitte prüfe das.", "Bitte prüfe das.", "Bitte prüfe das."])
// Widerspruch: beide Läufe enden mit derselben kurzen Dreifach-Wiederholung, sagen davor aber Verschiedenes.
let deliveryReply = plainReply(["Der Liefertermin ist am Montag.", "Bitte prüfe das.", "Bitte prüfe das.", "Bitte prüfe das."])
let paymentReply = plainReply(["Die Zahlung ist am Montag.", "Bitte prüfe das.", "Bitte prüfe das.", "Bitte prüfe das."])
let paymentText = "Die Zahlung ist am Montag. Bitte prüfe das. Bitte prüfe das. Bitte prüfe das."
/// Derselbe Text wie `tripleReply`, anders geschnitten und anders geschrieben (eine Zeile, andere Großschreibung und Satzzeichen).
let tripleReshaped: [String: Any] = ["text": " wir treffen uns morgen am Bahnhof! BITTE prüfe das! Bitte prüfe das? bitte prüfe das.\n"]
let tripleReshapedText = "wir treffen uns morgen am Bahnhof! BITTE prüfe das! Bitte prüfe das? bitte prüfe das."
/// Eine Segmentzeile aus 14 Wörtern ohne Satzzeichen: über der Grenze von Regel B (12 Wörter), ohne Satzgrenze für Regel A.
let longLine = "wir fahren morgen früh mit dem ersten Zug in die große Stadt am Meer"
let longLinesReply = plainReply(Array(repeating: longLine, count: 5))
/// Schleifen, die über Segmentgrenzen laufen: die Zeilen selbst sind alle verschieden, erst der fortlaufende Text zeigt
/// die Wiederholung. `crossPhrase`: Wortgruppe ohne Satzzeichen, einmal mitten im Wort getrennt („Ber“ + „ge“).
/// `crossSentence`: ein Satz, der jedes Mal an anderer Stelle umbricht.
let crossPhrase: [String] = [" und dann über die Ber", "ge hinweg über", " die Berge hinweg über die", " Berge", " hinweg über die Berge hinweg über die Berge hinweg"]
let crossSentence: [String] = [" Der Zug fährt heute", " pünktlich. Der Zug", " fährt heute pünktlich. Der Zug fährt", " heute pünktlich. Der", " Zug fährt heute pünktlich."]
func rawReply(_ lines: [String]) -> [String: Any] { ["text": lines.map { "\($0)\n" }.joined()] }
/// `verbose_json` aus Segment-Texten. `oneLine`: der Rohtext steht in einer einzigen Zeile, die Grenzen stehen dann nur in `segments`.
func verboseReply(_ parts: [String], oneLine: Bool = false) -> [String: Any] {
    ["text": oneLine ? parts.joined() + "\n" : parts.map { "\($0)\n" }.joined(),
     "segments": parts.enumerated().map { ["text": $1, "start": 0.5 * Double($0), "end": 0.5 * Double($0) + 0.5] as [String: Any] }]
}
/// Antworten eines Zweitlaufs ohne ein einziges Wort.
let emptyReplies: [(name: String, json: [String: Any])] = [("leerer Text", ["text": ""]), ("nur Leerraum und Zeilenumbrüche", ["text": " \n \n\t\n"]),
                                                          ("nur Satzzeichen", ["text": " ...\n !\n"])]
/// Floskel, die der Halluzinationsfilter des Controllers immer verwirft.
let hallucinationReply: [String: Any] = ["text": " Vielen Dank fürs Zuschauen!\n"]
/// Antwort im Format `verbose_json` mit Schleife (Segmentzeiten, keine Wortzeiten).
let loopVerbose: [String: Any] = {
    let lines = Array(repeating: loopSentence, count: 12)
    return ["text": lines.map { " \($0)\n" }.joined(),
            "segments": lines.enumerated().map { ["text": " \($1)", "start": 0.3 * Double($0), "end": 0.3 * Double($0) + 0.3] as [String: Any] }]
}()
/// Saubere `verbose_json`-Antwort: ein Segment über 3 s, die Wörter „das ist wichtig,“ liegen im Schrei-Fenster.
let shoutWindow = [1.5...2.3]
let shoutWords: [(String, Double, Double)] = [(" Bitte", 0.30, 0.60), (" hör", 0.62, 0.80), (" zu,", 0.82, 1.00), (" das", 1.40, 1.60),
                                              (" ist", 1.62, 1.80), (" wichtig,", 1.82, 2.25), (" danke.", 2.90, 3.30)]
let shoutVerbose: [String: Any] = {
    let text = shoutWords.map(\.0).joined()
    return ["text": text + "\n",
            "segments": [["text": text, "start": 0.30, "end": 3.30,
                          "words": shoutWords.map { ["word": $0.0, "start": $0.1, "end": $0.2] as [String: Any] }] as [String: Any]]]
}()
/// VAD-Zeilen, wie whisper-server v1.9.5 sie vor der Antwort auf stderr schreibt. `shift`: Versatz der Originalzeit.
func vadTrace(shift: Double) -> String {
    ["operator(): processing '{FILE}' (64000 samples)", "whisper_vad: detected 1 speech segments",
     String(format: "whisper_vad: vad_segment_info: orig_start: %.2f, orig_end: %.2f, vad_start: 0.00, vad_end: 4.00", shift, shift + 4),
     "whisper_vad: Created time mapping table with 3 points"].joined(separator: "\n") + "\n"
}
// 4 s Ton (durchgehend hörbar), 16 kHz mono: die Aufnahme für alle Aufträge.
let wavURL = field.appendingPathComponent("zweitlauf-probe.wav")
let tone: [Int16] = (0..<64000).map { Int16(8000 * sin(2 * Double.pi * 220 * Double($0) / 16000)) }
let wavBytes: Data = {
    guard AudioCapture.writeWAV(samples: tone, sampleRate: 16000, to: wavURL), let bytes = try? Data(contentsOf: wavURL) else {
        print("FEHLER  Test-Aufnahme geschrieben"); exit(1)
    }
    return bytes
}()

// MARK: Bühne: ein eigener Listener je Fall

/// Ein Fall: eigener Skript-Ordner, eigener WhisperService mit dem echten Schleifen-Wächter, eigener Listener-Prozess.
final class Stage {
    let dir: URL
    let svc: WhisperService

    init?(_ name: String, prompt: String?, guarded: Bool = true, cohere: Bool = false) {
        dir = field.appendingPathComponent("skript-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        setenv("WHISPER_TEST_SCRIPT", dir.path, 1)
        svc = WhisperService(modelPathProvider: { field.appendingPathComponent("dummy-model").path }, engineOverride: engine, port: port,
                             vadModelOverride: vad, promptProvider: { prompt }, signalOrphan: { _, _ in -1 })
        svc.languageProvider = { .de }
        svc.usesCohere = { cohere }
        // Dieselbe Verdrahtung wie in AppDelegate.
        if guarded { svc.loopGuard = { TranscriptGuard.verdict(text: $0, units: $1, contextFree: $2, firstPass: $3, cohere: $4)?.summary } }
        var ready = false
        svc.ensureRunning { ready = $0 == nil }
        guard wait(5, until: { ready }) else { check("\(name): Listener gestartet", false, svc.state.label); return nil }
    }

    /// Legt die Antwort auf die n-te `/inference`-Anfrage fest.
    func reply(_ n: Int, _ json: [String: Any], delayMs: Int? = nil, stderr: String? = nil) {
        try! JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("reply-\(n).json"))
        if let delayMs { try! String(delayMs).write(to: dir.appendingPathComponent("reply-\(n).delay"), atomically: true, encoding: .utf8) }
        if let stderr { try! stderr.write(to: dir.appendingPathComponent("reply-\(n).stderr"), atomically: true, encoding: .utf8) }
    }

    /// Anzahl der beim Listener vollständig angekommenen `/inference`-Anfragen.
    var requests: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("request-") && $0.hasSuffix(".txt") }.count
    }

    private func raw(_ n: Int) -> String {
        (try? Data(contentsOf: dir.appendingPathComponent("request-\(n).txt"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Formularfelder der n-ten Anfrage in gesendeter Reihenfolge (ohne die Datei).
    func fields(_ n: Int) -> [(name: String, value: String)] {
        let text = raw(n) as NSString
        let re = try! NSRegularExpression(pattern: "name=\"([^\"]+)\"\r\n\r\n(.*?)\r\n--", options: [.dotMatchesLineSeparators])
        return re.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map {
            (text.substring(with: $0.range(at: 1)), text.substring(with: $0.range(at: 2)))
        }
    }

    func value(_ n: Int, _ name: String) -> String? { fields(n).first { $0.name == name }?.value }

    /// Dateiname der Aufnahme in der n-ten Anfrage.
    func filename(_ n: Int) -> String? {
        let text = raw(n) as NSString
        let re = try! NSRegularExpression(pattern: "name=\"file\"; filename=\"([^\"]+)\"")
        return re.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range(at: 1)) }
    }

    func close() {
        var done = false
        svc.shutdownAndWait(timeout: 3) { _ in done = true }
        _ = wait(4) { done && !WhisperService.isLoopbackPortInUse(port) }
    }
}

typealias Outcome = Result<WhisperService.Transcription, WhisperService.WhisperError>
func text(_ r: Outcome?) -> String? { if case .success(let t)? = r { return t.text }; return nil }
func failure(_ r: Outcome?) -> WhisperService.WhisperError? { if case .failure(let e)? = r { return e }; return nil }

/// Ein Auftrag direkt am WhisperService; wartet auf den Abschluss.
func run(_ stage: Stage, shout: [ClosedRange<Double>] = []) -> (result: Outcome?, callbacks: Int) {
    var result: Outcome?, callbacks = 0
    stage.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4, shoutIntervals: shout) { result = $0; callbacks += 1 }
    _ = wait(6) { callbacks > 0 }
    spin(0.25)   // ein verspäteter zweiter Abschluss oder eine weitere Anfrage würde hier sichtbar
    return (result, callbacks)
}

// MARK: A. WhisperService
print("== A. WhisperService gegen den Skript-Listener ==")

if let s = Stage("a1", prompt: "Kubernetes") {
    s.reply(1, loopReply); s.reply(2, cleanReply)
    let r = run(s)
    check("A1 Schleife, dann sauber: genau 2 Anfragen, ein Abschluss, sauberer Text", s.requests == 2 && r.callbacks == 1 && text(r.result) == cleanText,
          "Anfragen \(s.requests), Abschlüsse \(r.callbacks)")
    check("A1 erste Anfrage: window_context=false, Wörterbuch-Hinweis, kein max_context",
          s.value(1, "window_context") == "false" && s.value(1, "prompt") == "Kubernetes" && s.value(1, "max_context") == nil,
          s.fields(1).map { "\($0.name)=\($0.value)" }.joined(separator: " "))
    check("A1 zweite Anfrage: max_context=0 und window_context=false, sonst dieselben Felder",
          s.value(2, "max_context") == "0" && s.fields(2).filter { $0.name != "max_context" }.map { "\($0.name)=\($0.value)" }
            == s.fields(1).map { "\($0.name)=\($0.value)" },
          s.fields(2).map { "\($0.name)=\($0.value)" }.joined(separator: " "))
    check("A1 Sprache des Auftrags kommt mit dem Ergebnis zurück und steht in beiden Anfragen",
          { if case .success(let t)? = r.result { return t.language == .de }; return false }() && s.value(1, "language") == "de" && s.value(2, "language") == "de")
    check("A1 ohne Schrei-Fenster: Format json, Dateiname audio.wav in beiden Anfragen",
          s.value(1, "response_format") == "json" && s.value(2, "response_format") == "json" && s.filename(1) == "audio.wav" && s.filename(2) == "audio.wav")
    s.close()
}
if let s = Stage("a2", prompt: "Kubernetes") {
    s.reply(1, cleanReply)
    let r = run(s)
    check("A2 sauberer erster Lauf: genau 1 Anfrage, kein Zweitlauf", s.requests == 1 && r.callbacks == 1 && text(r.result) == cleanText)
    s.close()
}
if let s = Stage("a3", prompt: "Kubernetes") {
    s.reply(1, loopReply); s.reply(2, loopReply); s.reply(3, cleanReply)
    let r = run(s)
    let e = failure(r.result)
    check("A3 Schleife in beiden Läufen: genau 2 Anfragen, ein Fehler-Abschluss mit repetitionLoop, kein dritter Lauf",
          s.requests == 2 && r.callbacks == 1 && e?.repetitionLoop == true && e?.cancelled == false, "Anfragen \(s.requests)")
    check("A3 Fehlertext ist die Meldung zur Wiederholungsschleife (DE)", e?.description == loopMessage, e?.description ?? "(nichts)")
    L10n.select(.en)
    check("A3 dieselbe Meldung auf Englisch", WhisperService.WhisperError.repetitionLoopDetected.description
          == "Recognition got stuck in a repetition loop, so the text was discarded")
    L10n.select(.de)
    s.close()
}
if let s = Stage("a4", prompt: "   ") {
    s.reply(1, loopReply); s.reply(2, cleanReply)
    let r = run(s)
    check("A4 leerer Wörterbuch-Hinweis: erste Anfrage trägt schon max_context=0 und keinen prompt",
          s.value(1, "max_context") == "0" && s.value(1, "window_context") == "false" && s.value(1, "prompt") == nil)
    check("A4 Schleife ohne Fenster-Kontext: genau 1 Anfrage (ein gleicher Lauf brächte dasselbe), Fehler repetitionLoop",
          s.requests == 1 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true, "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a5", prompt: "Kubernetes") {
    s.reply(1, loopReply); s.reply(2, cleanReply, delayMs: 1500); s.reply(3, cleanReply)
    var result: Outcome?, callbacks = 0
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { result = $0; callbacks += 1 }
    check("A5 Zweitlauf ist unterwegs (zweite Anfrage beim Listener, noch kein Abschluss)", wait(5) { s.requests == 2 } && callbacks == 0)
    s.svc.cancelCurrent()
    check("A5 Abbruch im Zweitlauf: sofort genau ein Abschluss, als abgebrochen", callbacks == 1 && failure(result)?.cancelled == true
          && failure(result)?.repetitionLoop == false)
    spin(2.0)   // die verzögerte Antwort des Zweitlaufs wäre jetzt da
    check("A5 späte Antwort des Zweitlaufs verworfen: weiter ein Abschluss, keine weitere Anfrage", callbacks == 1 && s.requests == 2)
    let next = run(s)
    check("A5 neuer Auftrag danach läuft normal (dritte Anfrage, sauberer Text)", s.requests == 3 && next.callbacks == 1 && text(next.result) == cleanText
          && callbacks == 1)
    s.close()
}
if let s = Stage("a6", prompt: "Kubernetes") {
    s.reply(1, loopReply, delayMs: 1000); s.reply(2, cleanReply)
    var result: Outcome?, callbacks = 0
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { result = $0; callbacks += 1 }
    _ = wait(5) { s.requests == 1 }
    s.svc.cancelCurrent()
    spin(1.6)
    check("A6 Abbruch im ersten Lauf: ein Abschluss als abgebrochen, die Schleifen-Antwort löst keinen Zweitlauf mehr aus",
          callbacks == 1 && failure(result)?.cancelled == true && s.requests == 1, "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a6b", prompt: "Kubernetes") {
    s.reply(1, loopReply, delayMs: 300); s.reply(2, cleanReply)
    var result: Outcome?, callbacks = 0
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { result = $0; callbacks += 1 }
    _ = wait(5) { s.requests == 1 }
    Thread.sleep(forTimeInterval: 1.0)   // die Schleifen-Antwort ist jetzt da, ihre Auswertung wartet auf den Main-Thread
    s.svc.cancelCurrent()
    spin(1.0)
    check("A6b Abbruch, während die Schleifen-Antwort schon auf ihre Auswertung wartet: abgebrochen, kein Zweitlauf",
          callbacks == 1 && failure(result)?.cancelled == true && s.requests == 1, "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a7", prompt: "Kubernetes") {
    s.reply(1, tripleReply); s.reply(2, tripleReply)
    let r = run(s)
    check("A7 absichtliche kurze Dreifach-Wiederholung: Zweitlauf liefert dasselbe, Text gilt als gesprochen (2 Anfragen)",
          s.requests == 2 && r.callbacks == 1 && text(r.result) == tripleText, "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a7-cohere", prompt: "Kubernetes", cohere: true) {
    s.reply(1, tripleReply)
    let r = run(s)
    check("A7 Cohere: kurze Dreifach-Wiederholung bleibt nach einer Anfrage erhalten",
          s.requests == 1 && r.callbacks == 1 && text(r.result) == tripleText, "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a7-cohere-loop", prompt: "Kubernetes", cohere: true) {
    s.reply(1, loopReply)
    let r = run(s)
    check("A7 Cohere: große Schleife wird nach einer Anfrage verworfen",
          s.requests == 1 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true)
    s.close()
}
if let s = Stage("a8", prompt: "Kubernetes") {
    // Eine große Schleife erzwingt den Zweitlauf; dessen Dreifach-Wiederholung stand im ersten Lauf nicht.
    s.reply(1, loopReply); s.reply(2, tripleReply)
    let r = run(s)
    check("A8 Dreifach-Wiederholung nur im Zweitlauf (im ersten Lauf stand sie nicht): verworfen, repetitionLoop",
          s.requests == 2 && failure(r.result)?.repetitionLoop == true)
    s.close()
}
if let s = Stage("a9", prompt: nil) {
    s.reply(1, tripleReply); s.reply(2, tripleReply)
    let r = run(s)
    check("A9 ohne Wörterbuch-Hinweis: kurze Dreifach-Wiederholung im einzigen Lauf ist unbestätigt und wird verworfen (1 Anfrage, repetitionLoop)",
          s.requests == 1 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true && s.value(1, "max_context") == "0", "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a10", prompt: "Kubernetes", guarded: false) {
    s.reply(1, loopReply); s.reply(2, cleanReply)
    let r = run(s)
    check("A10 ohne gesetzten Wächter: genau 1 Anfrage wie bisher (der Zweitlauf hängt am Wächter, den die App setzt)",
          s.requests == 1 && r.callbacks == 1 && (text(r.result) ?? "").hasSuffix(loopSentence))
    s.close()
}

if let s = Stage("a11", prompt: "Kubernetes") {
    s.reply(1, deliveryReply); s.reply(2, paymentReply)
    let r = run(s)
    check("A11 Widerspruch: beide Läufe enden mit derselben kurzen Dreifach-Wiederholung, sagen davor Verschiedenes -> verworfen (2 Anfragen, repetitionLoop)",
          s.requests == 2 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true && text(r.result) == nil, "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a12", prompt: "Kubernetes") {
    s.reply(1, tripleReply); s.reply(2, tripleReshaped)
    let r = run(s)
    check("A12 Zweitlauf Wort für Wort gleich (nur Zeilenschnitt, Großschreibung, Satzzeichen anders): kurze Dreifach-Wiederholung gilt als gesprochen",
          s.requests == 2 && r.callbacks == 1 && text(r.result) == tripleReshapedText, text(r.result) ?? "(nichts)")
    s.close()
}
if let s = Stage("a13", prompt: "Kubernetes") {
    s.reply(1, longLinesReply); s.reply(2, cleanReply)
    let r = run(s)
    check("A13 fünf gleiche Segmentzeilen aus 14 Wörtern ohne Satzzeichen (json): erster Lauf als Schleife erkannt, Zweitlauf liefert den sauberen Text",
          s.requests == 2 && r.callbacks == 1 && text(r.result) == cleanText && s.value(1, "response_format") == "json" && s.value(2, "max_context") == "0",
          "Anfragen \(s.requests), Ergebnis \(text(r.result) == nil ? "Fehler" : "Text")")
    s.close()
}
if let s = Stage("a13b", prompt: "Kubernetes") {
    s.reply(1, longLinesReply); s.reply(2, longLinesReply)
    let r = run(s)
    check("A13b dieselben Zeilen in beiden Läufen: nichts wird ausgeliefert (2 Anfragen, repetitionLoop)",
          s.requests == 2 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true, "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("a13c", prompt: nil) {
    s.reply(1, longLinesReply)
    let r = run(s)
    check("A13c dieselben Zeilen ohne Wörterbuch-Hinweis (einziger Lauf): verworfen (1 Anfrage, repetitionLoop)",
          s.requests == 1 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true, "Anfragen \(s.requests)")
    s.close()
}
for (name, lines) in [("Wortgruppe ohne Satzzeichen, einmal mitten im Wort getrennt", crossPhrase), ("Satz, der jedes Mal anders umbricht", crossSentence)] {
    guard let s = Stage("a14", prompt: "Kubernetes") else { continue }
    s.reply(1, rawReply(lines)); s.reply(2, cleanReply)
    let r = run(s)
    check("A14 Schleife über Segmentgrenzen (\(name)): keine zwei Zeilen gleich, der fortlaufende Text verrät sie -> Zweitlauf",
          Set(lines).count == lines.count && s.requests == 2 && r.callbacks == 1 && text(r.result) == cleanText, "Anfragen \(s.requests)")
    s.close()
}
for (name, json) in emptyReplies {
    guard let s = Stage("a15", prompt: "Kubernetes") else { continue }
    s.reply(1, loopReply); s.reply(2, json); s.reply(3, cleanReply)
    let r = run(s)
    check("A15 Schleife, dann Zweitlauf ohne Text (\(name)): kein Erfolg mit leerem Text, sondern repetitionLoop (2 Anfragen, ein Abschluss)",
          s.requests == 2 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true && failure(r.result)?.cancelled == false && text(r.result) == nil,
          "Anfragen \(s.requests), Ergebnis \(text(r.result).map { "Text(\($0.count))" } ?? "Fehler")")
    s.close()
}
if let s = Stage("a16", prompt: "Kubernetes") {
    s.reply(1, ["text": ""])
    let r = run(s)
    check("A16 leerer Text ohne vorherige Schleife bleibt ein Erfolg mit leerem Text (stille Aufnahme, 1 Anfrage, nicht aus einem Zweitlauf)",
          s.requests == 1 && r.callbacks == 1 && text(r.result) == "" && { if case .success(let t)? = r.result { return !t.afterLoop }; return false }())
    s.close()
}
if let s = Stage("a17", prompt: "Kubernetes") {
    s.reply(1, loopReply); s.reply(2, cleanReply); s.reply(3, cleanReply)
    let second = run(s), first = run(s)
    check("A17 Herkunft im Ergebnis: Text aus dem Zweitlauf trägt afterLoop, Text aus einem ersten Lauf nicht",
          { if case .success(let t)? = second.result { return t.afterLoop }; return false }()
          && { if case .success(let t)? = first.result { return !t.afterLoop }; return false }() && s.requests == 3)
    s.close()
}

// MARK: B. Schrei-Modus (verbose_json + split_on_word, eigene VAD-Erwartung je Lauf)
print("== B. Schrei-Modus im Zweitlauf ==")

if let s = Stage("b1", prompt: "Kubernetes") {
    // Erster Lauf: Schleife, dazu eine VAD-Zuordnung mit 10 s Versatz. Zweitlauf: sauber, mit passender Zuordnung.
    s.reply(1, loopVerbose, stderr: vadTrace(shift: 10)); s.reply(2, shoutVerbose, stderr: vadTrace(shift: 0))
    let r = run(s, shout: shoutWindow)
    check("B1 Schrei-Modus, Schleife dann sauber: Wortzeiten des Zweitlaufs ergeben die GROSSBUCHSTABEN",
          s.requests == 2 && r.callbacks == 1 && text(r.result) == "Bitte hör zu, DAS IST WICHTIG, danke.", text(r.result) ?? "(nichts)")
    check("B1 beide Anfragen: verbose_json und split_on_word=true, Zweitlauf zusätzlich max_context=0",
          [1, 2].allSatisfy { s.value($0, "response_format") == "verbose_json" && s.value($0, "split_on_word") == "true" && s.value($0, "window_context") == "false" }
          && s.value(1, "max_context") == nil && s.value(2, "max_context") == "0")
    let names = [s.filename(1), s.filename(2)].compactMap { $0 }
    check("B1 jeder Lauf hat seinen eigenen Dateinamen für die VAD-Zuordnung",
          names.count == 2 && names[0] != names[1] && names.allSatisfy { $0.hasPrefix("Boundary-") && $0.hasSuffix(".wav") })
    s.close()
}
if let s = Stage("b2", prompt: "Kubernetes") {
    // Erster Lauf mit brauchbarer Zuordnung, Zweitlauf ohne VAD-Zeilen: die Zuordnung des ersten Laufs darf nicht gelten.
    s.reply(1, loopVerbose, stderr: vadTrace(shift: 0)); s.reply(2, shoutVerbose)
    let r = run(s, shout: shoutWindow)
    check("B2 Zweitlauf ohne eigene VAD-Zeilen: Zuordnung des ersten Laufs wird nicht wiederverwendet (Segment-Entscheidung, klein)",
          s.requests == 2 && text(r.result) == "Bitte hör zu, das ist wichtig, danke.", text(r.result) ?? "(nichts)")
    s.close()
}
if let s = Stage("b3", prompt: "Kubernetes") {
    s.reply(1, loopVerbose, stderr: vadTrace(shift: 0)); s.reply(2, loopVerbose, stderr: vadTrace(shift: 0))
    let r = run(s, shout: shoutWindow)
    check("B3 Schrei-Modus, Schleife in beiden Läufen: Fehler repetitionLoop, 2 Anfragen", s.requests == 2 && failure(r.result)?.repetitionLoop == true)
    s.close()
}

for (name, reply) in [("Rohtext zeilenweise", verboseReply(Array(repeating: " " + longLine, count: 5))),
                      ("Rohtext in einer Zeile, Grenzen nur in segments", verboseReply(Array(repeating: " " + longLine, count: 5), oneLine: true))] {
    guard let s = Stage("b4", prompt: "Kubernetes") else { continue }
    s.reply(1, reply, stderr: vadTrace(shift: 0)); s.reply(2, shoutVerbose, stderr: vadTrace(shift: 0))
    let r = run(s, shout: shoutWindow)
    check("B4 Schrei-Modus, fünf gleiche Segmente aus 14 Wörtern ohne Satzzeichen (\(name)): Schleife erkannt, Zweitlauf liefert den Text",
          s.requests == 2 && r.callbacks == 1 && text(r.result) == "Bitte hör zu, DAS IST WICHTIG, danke."
          && [1, 2].allSatisfy { s.value($0, "response_format") == "verbose_json" && s.value($0, "split_on_word") == "true" } && s.value(2, "max_context") == "0",
          "Anfragen \(s.requests), \(text(r.result) ?? "(nichts)")")
    s.close()
}
for (name, parts) in [("Wortgruppe ohne Satzzeichen, einmal mitten im Wort getrennt", crossPhrase), ("Satz, der jedes Mal anders umbricht", crossSentence)] {
    guard let s = Stage("b5", prompt: "Kubernetes") else { continue }
    s.reply(1, verboseReply(parts), stderr: vadTrace(shift: 0)); s.reply(2, shoutVerbose, stderr: vadTrace(shift: 0))
    let r = run(s, shout: shoutWindow)
    check("B5 Schrei-Modus, Schleife über Segmentgrenzen (\(name)): kein Segment doppelt, der fortlaufende Text verrät sie -> Zweitlauf",
          Set(parts).count == parts.count && s.requests == 2 && r.callbacks == 1 && text(r.result) == "Bitte hör zu, DAS IST WICHTIG, danke.", "Anfragen \(s.requests)")
    s.close()
}
if let s = Stage("b6", prompt: "Kubernetes") {
    s.reply(1, loopVerbose, stderr: vadTrace(shift: 0)); s.reply(2, ["text": "\n", "segments": [[String: Any]]()], stderr: vadTrace(shift: 0))
    let r = run(s, shout: shoutWindow)
    check("B6 Schrei-Modus, Schleife, dann Zweitlauf ohne Text: repetitionLoop statt Erfolg mit leerem Text (2 Anfragen)",
          s.requests == 2 && r.callbacks == 1 && failure(r.result)?.repetitionLoop == true, "Anfragen \(s.requests)")
    s.close()
}

// MARK: C. Diktier-Controller (History, Zwischenablage)
print("== C. Diktier-Controller gegen den Skript-Listener ==")

/// Controller mit eigenem Datenordner und eigener Zwischenablage (Inhalt „Nutzer-Inhalt“), ohne Einfügeziel.
func controller(_ stage: Stage, _ name: String) -> (ctrl: DictationController, history: HistoryStore, board: NSPasteboard, outcomes: () -> [DictationController.Outcome]) {
    let data = field.appendingPathComponent("daten-\(name)", isDirectory: true)
    try? FileManager.default.removeItem(at: data)
    try! FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let models = ModelStore(labSupportDir: data, devOverridePath: nil, defaults: MemoryDefaults())
    let history = HistoryStore(supportDir: data)
    let board = NSPasteboard.withUniqueName()
    board.clearContents(); board.setString("Nutzer-Inhalt", forType: .string)
    let ctrl = DictationController(whisper: stage.svc, models: models, history: history, restricted: true, pasteboard: board)
    ctrl.shoutUppercaseEnabled = { false }
    var seen: [DictationController.Outcome] = []
    ctrl.onOutcome = { seen.append($0) }
    return (ctrl, history, board, { seen })
}
func recordingIntact(_ history: HistoryStore) -> Bool {
    guard let e = history.entries.first, let wav = history.wavURL(for: e) else { return false }
    return (try? Data(contentsOf: wav)) == wavBytes
}

if let s = Stage("cohere-limit", prompt: nil, cohere: true) {
    let c = controller(s, "cohere-limit")
    let before = c.board.changeCount
    let partial = "Anfang […] Ende."
    try! JSONSerialization.data(withJSONObject: ["partial": partial]).write(to: s.dir.appendingPathComponent("reply-1.partial"))
    c.ctrl.transcribeFile(wavURL)
    check("Cohere-Limit: Teiltext und Audio in der History, kein Einfügen, Hinweis auf Whisper",
          wait(6) { c.ctrl.state == .idle } && c.outcomes() == [.failed] && c.board.changeCount == before
          && c.history.entries.first?.status == .failed && c.history.entries.first?.text == partial
          && c.ctrl.lastError?.contains("Whisper") == true && recordingIntact(c.history))
    s.reply(2, cleanReply)
    if let id = c.history.entries.first?.id { c.ctrl.retry(entryID: id) }
    check("Cohere-Limit: erfolgreicher Versuch ersetzt Teiltext im selben Eintrag",
          wait(6) { c.ctrl.state == .idle } && c.history.entries.count == 1 && c.history.entries.first?.status == .ok
          && c.history.entries.first?.text == cleanText && c.history.entries.first?.note == nil && recordingIntact(c.history))
    c.board.releaseGlobally()
    s.close()
}

if let s = Stage("c1", prompt: "Kubernetes") {
    s.reply(1, loopReply); s.reply(2, cleanReply)
    let c = controller(s, "c1")
    let boardBefore = c.board.changeCount
    c.ctrl.transcribeFile(wavURL)
    check("C1 Schleife, dann sauber: Controller wieder im Leerlauf, genau 2 Anfragen, zweite mit max_context=0",
          wait(6) { c.ctrl.state == .idle } && s.requests == 2 && s.value(2, "max_context") == "0", "Zustand \(c.ctrl.state.rawValue), Anfragen \(s.requests)")
    let e = c.history.entries.first
    check("C1 History: genau 1 Eintrag, in Ordnung, sauberer Text, Aufnahme erhalten",
          c.history.entries.count == 1 && e?.status == .ok && e?.text == cleanText && e?.note == nil && recordingIntact(c.history))
    check("C1 Auslieferung: der saubere Text, genau einmal, kein Fehler",
          c.board.string(forType: .string) == cleanText && c.board.changeCount > boardBefore && c.outcomes() == [.success] && c.ctrl.lastError == nil)
    c.board.releaseGlobally()
    s.close()
}
if let s = Stage("c2", prompt: "Kubernetes") {
    s.reply(1, loopReply); s.reply(2, cleanReply, delayMs: 1500)
    let c = controller(s, "c2")
    let boardBefore = c.board.changeCount
    c.ctrl.transcribeFile(wavURL)
    check("C2 Zweitlauf ist unterwegs, Controller rechnet noch", wait(5) { s.requests == 2 } && c.ctrl.state == .transcribing)
    c.ctrl.cancelFromMenu()   // derselbe Aufruf wie der Menüpunkt „Transkription abbrechen“
    check("C2 Abbruch im Zweitlauf: Controller sofort im Leerlauf, Meldung nennt Abbruch und History",
          c.ctrl.state == .idle && (c.ctrl.lastError ?? "").contains("abgebrochen") && (c.ctrl.lastError ?? "").contains("History"), c.ctrl.lastError ?? "(nichts)")
    spin(2.0)   // die verzögerte saubere Antwort wäre jetzt da
    let e = c.history.entries.first
    check("C2 danach: genau 1 Eintrag „nicht transkribiert“ ohne Text, Aufnahme erhalten, nichts ausgeliefert",
          c.history.entries.count == 1 && e?.status == .failed && e?.text == "" && recordingIntact(c.history)
          && c.board.changeCount == boardBefore && c.board.string(forType: .string) == "Nutzer-Inhalt" && c.outcomes() == [.failed] && s.requests == 2)
    c.board.releaseGlobally()
    s.close()
}
if let s = Stage("c3", prompt: "Kubernetes") {
    s.reply(1, loopReply); s.reply(2, loopReply); s.reply(3, cleanReply)
    let c = controller(s, "c3")
    let boardBefore = c.board.changeCount
    c.ctrl.transcribeFile(wavURL)
    check("C3 Schleife in beiden Läufen: Controller im Leerlauf, genau 2 Anfragen", wait(6) { c.ctrl.state == .idle } && s.requests == 2,
          "Anfragen \(s.requests)")
    let e = c.history.entries.first
    check("C3 nichts ausgeliefert: eigene Zwischenablage unberührt (Inhalt und Änderungszähler)",
          c.board.changeCount == boardBefore && c.board.string(forType: .string) == "Nutzer-Inhalt" && c.outcomes() == [.failed])
    check("C3 History: genau 1 Fehler-Eintrag ohne Text, Notiz zur Wiederholungsschleife, Aufnahme bytegleich erhalten",
          c.history.entries.count == 1 && e?.status == .failed && e?.text == "" && e?.note == loopMessage && recordingIntact(c.history), e?.note ?? "(nichts)")
    check("C3 Meldung im Menü: Schleife plus Hinweis auf die History",
          c.ctrl.lastError == loopMessage + ". Die Aufnahme liegt in der History und kann erneut transkribiert werden.", c.ctrl.lastError ?? "(nichts)")
    L10n.select(.en)
    check("C3 Notiz und Meldung erscheinen auf Englisch", L10n.display(e?.note ?? "") == "Recognition got stuck in a repetition loop, so the text was discarded"
          && L10n.display(c.ctrl.lastError ?? "") == "Recognition got stuck in a repetition loop, so the text was discarded. The recording is in History and can be transcribed again.",
          L10n.display(c.ctrl.lastError ?? ""))
    L10n.select(.de)
    // Der Eintrag bleibt erneut transkribierbar: der dritte Lauf ist sauber geskriptet.
    if let id = e?.id { c.ctrl.retry(entryID: id) }
    check("C3 „Erneut transkribieren“ desselben Eintrags: jetzt sauber, weiter genau 1 Eintrag, Aufnahme erhalten",
          wait(6) { c.ctrl.state == .idle } && s.requests == 3 && c.history.entries.count == 1 && c.history.entries.first?.status == .ok
          && c.history.entries.first?.text == cleanText && c.history.entries.first?.note == nil && recordingIntact(c.history) && c.history.entries.first?.id == e?.id)
    c.board.releaseGlobally()
    s.close()
}

/// Dateien im Aufnahme-Ordner des Controllers.
func recordings(_ history: HistoryStore) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: history.recordingsDir.path)) ?? [] }

// Frisches Diktat: erster Lauf Schleife, Zweitlauf ohne verwertbaren Text. Die Aufnahme darf nicht verschwinden.
for (index, probe) in ((emptyReplies.map { (name: "Zweitlauf liefert \($0.name)", json: $0.json) })
                       + [(name: "Zweitlauf liefert nur eine Floskel, die der Halluzinationsfilter verwirft", json: hallucinationReply)]).enumerated() {
    guard let s = Stage("c4-\(index)", prompt: "Kubernetes") else { continue }
    s.reply(1, loopReply); s.reply(2, probe.json); s.reply(3, loopReply); s.reply(4, probe.json); s.reply(5, cleanReply)
    let c = controller(s, "c4-\(index)")
    let boardBefore = c.board.changeCount, pastesBefore = PasteService.commandVPosts
    c.ctrl.transcribeFile(wavURL)
    check("C4 frisches Diktat, Schleife, dann \(probe.name): Controller im Leerlauf, genau 2 Anfragen",
          wait(6) { c.ctrl.state == .idle } && s.requests == 2, "Zustand \(c.ctrl.state.rawValue), Anfragen \(s.requests)")
    let e = c.history.entries.first
    check("C4 nichts eingefügt, eigene Zwischenablage unberührt (Inhalt und Änderungszähler), Ausgang „fehlgeschlagen“ statt „leer“",
          PasteService.commandVPosts == pastesBefore && c.board.changeCount == boardBefore && c.board.string(forType: .string) == "Nutzer-Inhalt"
          && c.outcomes() == [.failed], "Ausgänge \(c.outcomes().map(\.rawValue))")
    check("C4 genau 1 erneut transkribierbarer Fehler-Eintrag ohne Text, Notiz zur Wiederholungsschleife, genau 1 Aufnahme, bytegleich",
          c.history.entries.count == 1 && e?.status == .failed && e?.text == "" && e?.note == loopMessage && recordings(c.history).count == 1
          && recordingIntact(c.history), "Einträge \(c.history.entries.count), Aufnahmen \(recordings(c.history).count), Notiz \(e?.note ?? "(nichts)")")
    check("C4 Meldung im Menü: Schleife plus Hinweis auf die History",
          c.ctrl.lastError == loopMessage + ". Die Aufnahme liegt in der History und kann erneut transkribiert werden.", c.ctrl.lastError ?? "(nichts)")
    // Erneut transkribieren, wieder Schleife und wieder ohne Text: derselbe Eintrag bleibt mit seiner Aufnahme stehen.
    if let id = e?.id { c.ctrl.retry(entryID: id) }
    check("C4 „Erneut transkribieren“ mit demselben Verlauf: weiter genau 1 Fehler-Eintrag, Aufnahme bytegleich, nichts ausgeliefert",
          wait(6) { c.ctrl.state == .idle } && s.requests == 4 && c.history.entries.count == 1 && c.history.entries.first?.status == .failed
          && c.history.entries.first?.id == e?.id && recordingIntact(c.history) && c.board.changeCount == boardBefore && c.outcomes() == [.failed, .failed],
          "Anfragen \(s.requests)")
    // Dritter Versuch mit sauberer Antwort: derselbe Eintrag wird in Ordnung.
    if let id = e?.id { c.ctrl.retry(entryID: id) }
    check("C4 dritter Versuch sauber: derselbe Eintrag jetzt in Ordnung mit Text, Aufnahme erhalten",
          wait(6) { c.ctrl.state == .idle } && s.requests == 5 && c.history.entries.count == 1 && c.history.entries.first?.status == .ok
          && c.history.entries.first?.text == cleanText && c.history.entries.first?.id == e?.id && recordingIntact(c.history))
    c.board.releaseGlobally()
    s.close()
}
if let s = Stage("c5", prompt: "Kubernetes") {
    // Gegenprobe: leerer Text ohne vorherige Schleife ist weiter eine stille Aufnahme und wird verworfen wie bisher.
    s.reply(1, ["text": ""])
    let c = controller(s, "c5")
    let boardBefore = c.board.changeCount
    c.ctrl.transcribeFile(wavURL)
    check("C5 leerer Text ohne Schleife (stille Aufnahme): 1 Anfrage, Ausgang „leer“, kein Eintrag, keine Aufnahme, nichts ausgeliefert",
          wait(6) { c.ctrl.state == .idle } && s.requests == 1 && c.outcomes() == [.empty] && c.history.entries.isEmpty && recordings(c.history).isEmpty
          && c.board.changeCount == boardBefore && c.ctrl.lastError == nil, "Einträge \(c.history.entries.count), Aufnahmen \(recordings(c.history).count)")
    c.board.releaseGlobally()
    s.close()
}
if let s = Stage("c6", prompt: "Kubernetes") {
    s.reply(1, deliveryReply); s.reply(2, paymentReply)
    let c = controller(s, "c6")
    let boardBefore = c.board.changeCount, pastesBefore = PasteService.commandVPosts
    c.ctrl.transcribeFile(wavURL)
    check("C6 Widerspruch (Liefertermin im ersten, Zahlung im zweiten Lauf, dieselbe kurze Dreifach-Wiederholung): Leerlauf nach genau 2 Anfragen",
          wait(6) { c.ctrl.state == .idle } && s.requests == 2, "Anfragen \(s.requests)")
    let e = c.history.entries.first
    check("C6 nichts eingefügt, der Text des Zweitlaufs steht nicht in der Zwischenablage (Inhalt und Änderungszähler unverändert)",
          PasteService.commandVPosts == pastesBefore && c.board.changeCount == boardBefore && c.board.string(forType: .string) == "Nutzer-Inhalt"
          && c.board.string(forType: .string) != paymentText && c.outcomes() == [.failed])
    check("C6 genau 1 Fehler-Eintrag ohne Text mit Notiz zur Wiederholungsschleife, Aufnahme bytegleich erhalten",
          c.history.entries.count == 1 && e?.status == .failed && e?.text == "" && e?.note == loopMessage && recordings(c.history).count == 1
          && recordingIntact(c.history), e?.note ?? "(nichts)")
    c.board.releaseGlobally()
    s.close()
}
if let s = Stage("c7", prompt: "Kubernetes") {
    s.reply(1, tripleReply); s.reply(2, tripleReshaped)
    let c = controller(s, "c7")
    c.ctrl.transcribeFile(wavURL)
    check("C7 beide Läufe Wort für Wort gleich: die kurze Dreifach-Wiederholung wird ausgeliefert (2 Anfragen, Eintrag in Ordnung)",
          wait(6) { c.ctrl.state == .idle } && s.requests == 2 && c.outcomes() == [.success] && c.history.entries.first?.status == .ok
          && c.board.string(forType: .string) == tripleReshapedText, c.board.string(forType: .string) ?? "(nichts)")
    c.board.releaseGlobally()
    s.close()
}

// MARK: E. Auftragswechsel mit Wiedereintritt (Genau-einmal-Garantie)
print("== E. Auftragswechsel mit Wiedereintritt ==")

func cancelled(_ r: Outcome?) -> Bool { failure(r)?.cancelled == true }

if let s = Stage("e1", prompt: "Kubernetes") {
    // A läuft (Antwort verzögert). C löst A ab. Im synchronen Abbruch-Callback von A startet B.
    s.reply(1, cleanReply, delayMs: 1200); s.reply(2, cleanReply); s.reply(3, cleanReply)
    var countA = 0, countB = 0, countC = 0
    var resultA: Outcome?, resultB: Outcome?, resultC: Outcome?
    var startedBInsideA = false
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { r in
        countA += 1; resultA = r
        startedBInsideA = Thread.isMainThread
        s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { countB += 1; resultB = $0 }
    }
    check("E1 A ist unterwegs (erste Anfrage beim Listener, noch kein Abschluss)", wait(5) { s.requests == 1 } && countA == 0)
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { countC += 1; resultC = $0 }
    check("E1 C löst A ab: A sofort genau einmal als abgebrochen abgeschlossen, B wurde in dessen Callback auf dem Main-Thread gestartet",
          countA == 1 && cancelled(resultA) && startedBInsideA)
    check("E1 C läuft durch und liefert seinen Text", wait(6) { countC == 1 } && text(resultC) == cleanText)
    spin(1.8)   // die verzögerte Antwort für A und alles, was B noch auslösen könnte, wäre jetzt da
    check("E1 Abschlusszähler A/B/C = 1/1/1", countA == 1 && countB == 1 && countC == 1, "\(countA)/\(countB)/\(countC)")
    check("E1 B wurde als abgebrochen abgeschlossen und hat C nicht verdrängt (C: Erfolg, genau 2 Anfragen beim Listener)",
          cancelled(resultB) && failure(resultB)?.repetitionLoop == false && text(resultC) == cleanText && s.requests == 2, "Anfragen \(s.requests)")
    let next = run(s)
    check("E1 danach läuft ein neuer Auftrag normal, die Zähler bleiben 1/1/1",
          next.callbacks == 1 && text(next.result) == cleanText && countA == 1 && countB == 1 && countC == 1 && s.requests == 3)
    s.close()
}
if let s = Stage("e2", prompt: "Kubernetes") {
    // Ein Aufrufer, der in JEDEM Abbruch-Callback neu startet: keine Endlosschleife, jeder Auftrag schließt genau einmal ab.
    s.reply(1, cleanReply, delayMs: 1200); s.reply(2, cleanReply); s.reply(3, cleanReply)
    var counts: [Int] = [], restarts = 0
    func stubborn() {
        let index = counts.count
        counts.append(0)
        s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { r in
            counts[index] += 1
            if cancelled(r), restarts < 3 { restarts += 1; stubborn() }
        }
    }
    stubborn()
    _ = wait(5) { s.requests == 1 }
    var countC = 0, resultC: Outcome?
    let started = Date()
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { countC += 1; resultC = $0 }
    let blocked = Date().timeIntervalSince(started)
    spin(3.0)
    // Der erste Neustart fällt in den Auftragswechsel und wird abgebrochen; der zweite kommt danach als gewöhnlicher neuer
    // Auftrag und löst C ab (der jüngste Auftrag gewinnt). Wichtig hier: kein Hänger, und jeder Abschluss genau einmal.
    check("E2 Aufrufer startet in jedem Abbruch-Callback neu: der Start von C kehrt sofort zurück (kein Hänger)", blocked < 0.5, String(format: "%.3f s", blocked))
    check("E2 jeder gestartete Auftrag schließt genau einmal ab (auch C)", counts.count >= 2 && counts.allSatisfy { $0 == 1 } && countC == 1,
          "Aufträge \(counts), C \(countC)")
    check("E2 C wurde vom späteren Neustart regulär abgelöst oder lief durch, nie beides", cancelled(resultC) != (text(resultC) != nil))
    s.close()
}
if let s = Stage("e3", prompt: "Kubernetes") {
    // Start aus dem Callback eines normalen Abschlusses und aus dem Callback von cancelCurrent(): beides gewöhnliche neue Aufträge.
    s.reply(1, cleanReply); s.reply(2, cleanReply); s.reply(3, cleanReply, delayMs: 1200); s.reply(4, cleanReply)
    var countA = 0, countB = 0, resultB: Outcome?
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { _ in
        countA += 1
        s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { countB += 1; resultB = $0 }
    }
    check("E3 Start aus dem Callback eines normalen Abschlusses: beide Aufträge je einmal, der zweite liefert seinen Text",
          wait(6) { countB == 1 } && countA == 1 && text(resultB) == cleanText && s.requests == 2, "A \(countA), B \(countB), Anfragen \(s.requests)")
    var countD = 0, countE = 0, resultD: Outcome?, resultE: Outcome?
    s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { r in
        countD += 1; resultD = r
        s.svc.transcribeWithLanguage(wavURL: wavURL, audioSeconds: 4) { countE += 1; resultE = $0 }
    }
    _ = wait(5) { s.requests == 3 }
    s.svc.cancelCurrent()
    check("E3 Start aus dem Callback von cancelCurrent(): der alte Auftrag einmal abgebrochen, der neue läuft und liefert seinen Text",
          countD == 1 && cancelled(resultD) && wait(6) { countE == 1 } && text(resultE) == cleanText && s.requests == 4, "D \(countD), E \(countE), Anfragen \(s.requests)")
    spin(1.5)
    check("E3 nach der späten Antwort des abgebrochenen Auftrags: weiter je ein Abschluss", countA == 1 && countB == 1 && countD == 1 && countE == 1)
    s.close()
}

// MARK: D. Abschluss
print("== D. Abschluss ==")
fflush(stderr)
let log = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
let lines = log.split(separator: "\n")
check("Protokoll: Zweitlauf und verworfene Schleife sind mit Kurzbefund vermerkt",
      lines.contains { $0.contains("Wiederholungsschleife erkannt (Regel A, 30 Wiederholungen, je 5 Wörter), Zweitlauf ohne Fenster-Kontext") }
      && lines.contains { $0.contains("Wiederholungsschleife auch ohne Fenster-Kontext (Regel A, 30 Wiederholungen, je 5 Wörter), Text verworfen") },
      "\(lines.count) Zeilen")
check("Protokoll: Zweitlauf ohne Text ist ohne Diktatinhalt vermerkt",
      lines.contains { $0.contains("Zweitlauf ohne Fenster-Kontext blieb ohne Text, Aufnahme bleibt erhalten") })
let spoken = Set(TranscriptGuard.words(([intro, loopSentence, cleanText, tripleText, shoutWords.map(\.0).joined(), paymentText, longLine,
                                         "Der Liefertermin ist am Montag. Vielen Dank fürs Zuschauen!"] + crossPhrase + crossSentence).joined(separator: " ")))
let common = Set(TranscriptGuard.words("Die Erkennung lief in eine Wiederholungsschleife, der Text wurde verworfen. Die Aufnahme liegt in der History und kann erneut transkribiert werden. Transkription abgebrochen. Superbubble Regel A B Wiederholungen je Wörter erkannt Zweitlauf ohne auch Fenster-Kontext blieb Text Aufnahme bleibt erhalten"))
let leaked = lines.flatMap { TranscriptGuard.words(String($0)) }.filter { spoken.subtracting(common).contains($0) }
check("Protokoll: kein Wort aus den erkannten Texten", !log.isEmpty && leaked.isEmpty, Array(Set(leaked)).sorted().joined(separator: " "))
// Die System-Zwischenablage wird hier nie angefordert: der Controller liefert nur in die eigene Zwischenablage (`board`).
check("Kein echtes ⌘V im gesamten Prüflauf", PasteService.commandVPosts == commandVBefore)
check("Isolierter Testport danach frei", wait(3) { !WhisperService.isLoopbackPortInUse(port) })
print("zweitlaufcheck: \(passed)/\(passed + failures)")
exit(failures == 0 ? 0 : 1)
