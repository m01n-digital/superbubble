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

// Wörterbuch bei Schrei-Text (ShoutText macht gebrüllte Abschnitte GROSS): Ersetzung folgt je Treffer der Schreibweise des Treffers.
let shoutDir = root.appendingPathComponent("schrei")
let shoutDict = DictionaryStore(supportDir: shoutDir, containmentRoot: root)
try shoutDict.update(prompt: "", replacements: [
    .init(original: "Clara", with: "Klara"), .init(original: "Kaffee Maschine", with: "Kaffeemaschine"),
    .init(original: "Strasse", with: "Straße"), .init(original: "Muenchen", with: "München"),
    .init(original: "Preis", with: "$2 \\2 $0 C:\\x"), .init(original: "a", with: "ein"), .init(original: "Ok", with: "Okay"),
    .init(original: "1", with: "eins"), .init(original: "MFG", with: "Mit freundlichen Grüßen"), .init(original: "DB", with: "Datenbank"),
    .init(original: "Adresse", with: "Musterweg 4\nOrt")])
func shout(_ label: String, _ input: String, _ expected: String) {
    let got = shoutDict.apply(to: input)
    check("Schrei+Wörterbuch: \(label): \(input) → \(got)", got == expected)
}
shout("gemischt normal + geschrien", "Erst Clara, dann CLARA!", "Erst Klara, dann KLARA!")
shout("nur normal", "Ich frage Clara und clara.", "Ich frage Klara und Klara.")
shout("nur geschrien", "CLARA KOMM SOFORT HER", "KLARA KOMM SOFORT HER")
shout("gemischte Schreibweise bleibt normal", "ClARA kommt", "Klara kommt")
shout("mehrteilig", "ICH NUTZE KAFFEE MASCHINE JETZT", "ICH NUTZE KAFFEEMASCHINE JETZT")
shout("mehrteilig normal", "Ich nutze Kaffee Maschine und kaffee maschine", "Ich nutze Kaffeemaschine und Kaffeemaschine")
shout("mehrteilig über Zeilenumbruch", "KAFFEE\nMASCHINE", "KAFFEEMASCHINE")
shout("ß wie ShoutText (ß → SS)", "WOHNE IN DER STRASSE", "WOHNE IN DER STRASSE")
shout("ß normal", "Ich wohne in der Strasse", "Ich wohne in der Straße")
shout("Umlaut", "MUENCHEN IST SCHÖN", "MÜNCHEN IST SCHÖN")
shout("Umlaut normal", "muenchen ist schön", "München ist schön")
check("Konvention wie ShoutText (de_DE-Großschreibung der Ersetzung)",
      shoutDict.apply(to: "STRASSE") == "Straße".uppercased(with: ShoutText.locale))
shout("$2, \\2, $0 und Backslash wörtlich (normal)", "Der Preis stimmt", "Der $2 \\2 $0 C:\\x stimmt")
shout("$2, \\2, $0 und Backslash wörtlich (geschrien)", "DER PREIS STIMMT", "DER $2 \\2 $0 C:\\X STIMMT")
shout("1 Buchstabe am Satzanfang ist kein Schrei", "A Test", "ein Test")
shout("1 Buchstabe geschrien wird nie hochgezogen", "ICH BIN A DING", "ICH BIN ein DING")
shout("reine Zahl", "Nur 1 Stück", "Nur eins Stück")
shout("Ok normal", "Ok, gut", "Okay, gut")
shout("OK geschrien", "OK, GUT", "OKAY, GUT")
shout("Kürzel normal im normalen Satz", "Das ist die DB hier", "Das ist die Datenbank hier")
shout("Kürzel normal MFG", "Danke dir. MFG", "Danke dir. Mit freundlichen Grüßen")
shout("Kürzel im geschrienen Satz", "SCHICK MIR DIE DB SOFORT", "SCHICK MIR DIE DATENBANK SOFORT")
shout("Kürzel MFG im geschrienen Satz", "DANKE UND MFG", "DANKE UND MIT FREUNDLICHEN GRÜSSEN")
shout("Kürzel am Satzanfang im geschrienen Satz", "DB IST KAPUTT", "DATENBANK IST KAPUTT")
shout("Kürzel allein bleibt wie gespeichert", "DB", "Datenbank")
shout("Kürzel: Nachbar anderer Satz zählt nicht", "ICH HASSE ES. Die DB", "ICH HASSE ES. Die Datenbank")
shout("Kürzel mit gemischtem Umfeld bleibt normal", "SOFORT die DB", "SOFORT die Datenbank")
shout("Kürzel: Komma hinter dem Treffer", "DB, HILF MIR!", "DATENBANK, HILF MIR!")
shout("Kürzel: Komma, danach normales Wort", "DIE DB, oder?", "DIE Datenbank, oder?")
shout("Kürzel: Klammern um den Treffer", "(DB) IST KAPUTT", "(DATENBANK) IST KAPUTT")
shout("Kürzel: Klammer, Satzende danach", "DAS IST EINE (DB)!", "DAS IST EINE (DATENBANK)!")
shout("Kürzel: Zahl links wird übersprungen", "SCHICK MIR 2 DB SOFORT", "SCHICK MIR 2 DATENBANK SOFORT")
shout("Kürzel: Zahl links, Satzende rechts", "ICH WILL 1 DB", "ICH WILL eins DATENBANK")
shout("Kürzel: Zeilenumbruch ist Satzgrenze", "ICH HASSE ES.\nDB!", "ICH HASSE ES.\nDatenbank!")
shout("Kürzel: Anführungszeichen und Gedankenstrich", "»DB« – SOFORT", "»DATENBANK« – SOFORT")
shout("Kürzel: einzelner Großbuchstabe ist neutral", "ICH BIN A DB", "ICH BIN ein DATENBANK")
shout("Kürzel: normales Wort hinter Komma und Zahl", "SCHICK 2, DB, bitte", "SCHICK 2, Datenbank, bitte")
shout("Namens-Regel (nicht Kürzel) braucht keinen Kontext", "Ich sagte CLARA nicht", "Ich sagte KLARA nicht")
shout("mehrere Treffer unterschiedlicher Länge", "CLARA CLARA clara Clara", "KLARA KLARA Klara Klara")
shout("mehrzeiliges Snippet normal", "Meine Adresse", "Meine Musterweg 4\nOrt")
shout("mehrzeiliges Snippet im geschrienen Satz bleibt unverändert", "MEINE ADRESSE", "MEINE Musterweg 4\nOrt")
shout("Guillemets entfernt, Schrei bleibt", "»CLARA«", "KLARA")
shout("Nicht-BMP-Zeichen vor dem Treffer", "😀 CLARA 😀 clara", "😀 KLARA 😀 Klara")
shout("Treffer nur als ganzes Wort", "CLARAS und Claras", "CLARAS und Claras")
// Nachbesserung aus der Gegenprüfung: Umfeld aus dem Ursprungstext (nicht aus dem Ersatz früherer Regeln), Unicode-Zeilentrenner, Zahlzeichen.
func shoutWith(_ label: String, _ rules: [ReplacementRule], _ input: String, _ expected: String) {
    let dir = root.appendingPathComponent("schrei-" + UUID().uuidString)
    let store = DictionaryStore(supportDir: dir, containmentRoot: root)
    do { try store.update(prompt: "", replacements: rules) } catch { check("Schrei+Wörterbuch: \(label): update \(error)", false); return }
    let got = store.apply(to: input)
    check("Schrei+Wörterbuch: \(label): \(input.debugDescription) → \(got.debugDescription)", got == expected)
}
let dbRule = ReplacementRule(original: "DB", with: "Datenbank")
shoutWith("Befund 1A: früherer Ersatz SOFORT macht den kleinen Nachbarn nicht zum Schrei",
          [dbRule, .init(original: "durch", with: "SOFORT")], "DB durch", "Datenbank SOFORT")
shoutWith("Befund 1B: Snippet-Ersatz für geschrienen Nachbarn bleibt Schrei-Umfeld",
          [dbRule, .init(original: "Kontakt", with: "Zentrale\nZimmer 2")], "DB KONTAKT", "DATENBANK Zentrale\nZimmer 2")
shoutWith("Befund 1B links: Snippet vor dem Kürzel", [dbRule, .init(original: "Kontakt", with: "Zentrale\nZimmer 2")],
          "KONTAKT DB", "Zentrale\nZimmer 2 DATENBANK")
shoutWith("Kaskade bleibt: späterer Treffer auf den Ersatz der früheren Regel", [.init(original: "alt", with: "neu"), .init(original: "neu", with: "fertig")],
          "alt und neu", "fertig und fertig")
shoutWith("Kaskade mit Kürzel: längere Regel zuerst, Umfeld bleibt Ursprung", [.init(original: "bitte sofort", with: "jetzt"), dbRule],
          "DB bitte sofort", "Datenbank jetzt")
shoutWith("leere Ersetzung entfernt das Wort, Kürzel sieht das nächste echte Wort", [.init(original: "äh", with: ""), dbRule],
          "SCHICK äh DB SOFORT", "SCHICK  DATENBANK SOFORT")
shoutWith("leere Ersetzung eines normalen Nachbarn: Ursprung zählt nicht mehr, Rest entscheidet", [.init(original: "bitte", with: ""), dbRule],
          "DB bitte SOFORT", "DATENBANK  SOFORT")
shoutWith("Emoji und Umlaute: Spur bleibt UTF-16-synchron bei längerem Ersatz", [.init(original: "Hi", with: "Hallo zusammen"), dbRule],
          "😀 HI 😀 DB SOFORT", "😀 HALLO ZUSAMMEN 😀 DATENBANK SOFORT")
shoutWith("Emoji: früherer kleiner Nachbar mit längerem Ersatz bleibt klein", [.init(original: "Hi", with: "Hallo zusammen"), dbRule],
          "😀 Hi 😀 DB SOFORT", "😀 Hallo zusammen 😀 Datenbank SOFORT")
shoutWith("Emoji direkt vor Kürzel, normaler Satz", [.init(original: "Hi", with: "Hallo zusammen"), dbRule],
          "😀 Hi 😀 DB bitte", "😀 Hallo zusammen 😀 Datenbank bitte")
shoutWith("Befund 2: U+2028 im Snippet bleibt unverändert (geschrien)", [.init(original: "Zeile", with: "Erste\u{2028}Zweite")],
          "JETZT ZEILE", "JETZT Erste\u{2028}Zweite")
shoutWith("Befund 2: U+2029 im Snippet bleibt unverändert (geschrien)", [.init(original: "Zeile", with: "Erste\u{2029}Zweite")],
          "JETZT ZEILE", "JETZT Erste\u{2029}Zweite")
shoutWith("Befund 2: U+0085 (NEL) im Snippet bleibt unverändert (geschrien)", [.init(original: "Zeile", with: "Erste\u{0085}Zweite")],
          "JETZT ZEILE", "JETZT Erste\u{0085}Zweite")
shoutWith("Befund 2: Snippet mit U+2028 im normalen Satz", [.init(original: "Zeile", with: "Erste\u{2028}Zweite")],
          "Jetzt Zeile", "Jetzt Erste\u{2028}Zweite")
shoutWith("Befund 3: römische Zahlzeichen sind kein Schrei", [.init(original: "ⅰⅱ", with: "Zwei Zahlen")], "Nur ⅠⅡ", "Nur Zwei Zahlen")
shoutWith("Befund 3: Zahlzeichen neben echtem Schrei-Wort", [.init(original: "ⅰⅱ", with: "Zwei Zahlen")], "NUR ⅠⅡ", "NUR Zwei Zahlen")
shoutWith("Befund 3: Zahlzeichen als Umfeld sind neutral", [dbRule], "SCHICK Ⅱ DB SOFORT", "SCHICK Ⅱ DATENBANK SOFORT")
shoutWith("Zahlzeichen: echter Schrei mit Zahl bleibt Schrei", [.init(original: "Elf", with: "Zahl")], "ELF", "ZAHL")

// Abschluss-Nachbesserung: Satzenden im Ersatz bleiben Satzgrenzen, Wortgrenzen exakt wie die Regex-Grenze [\p{L}\p{N}].
shoutWith("Satzende im Ersatz: Punkt trennt den Satz", [dbRule, .init(original: "Alles gut.", with: "Erledigt.")], "Alles gut. DB HILF!", "Erledigt. DATENBANK HILF!")
shoutWith("Satzende im Ersatz: Fragezeichen", [dbRule, .init(original: "Alles klar?", with: "Verstanden?")], "Alles klar? DB HILF!", "Verstanden? DATENBANK HILF!")
shoutWith("Satzende im Ersatz: Ausrufezeichen, geschriener Treffer", [dbRule, .init(original: "Schluss!", with: "Passt!")], "SCHLUSS! DB", "PASST! Datenbank")
shoutWith("Satzende im Ersatz: Treffer wird zu Schrei-Satzende, Nachbar links", [dbRule, .init(original: "Alles gut.", with: "Erledigt.")], "DB Alles gut.", "Datenbank Erledigt.")
shoutWith("Wortgrenze: Emoji hinter dem Kürzel", [dbRule], "DB🙂", "Datenbank🙂")
shoutWith("Wortgrenze: Emoji vor dem Kürzel", [dbRule], "🙂DB", "🙂Datenbank")
shoutWith("Wortgrenze: Schrägstrich und Zahl", [dbRule], "DB/2", "Datenbank/2")
shoutWith("Wortgrenze: Unterstrich und Zahl", [dbRule], "DB_2", "Datenbank_2")
shoutWith("Wortgrenze: Kombizeichen hinter dem Kürzel", [dbRule], "DB\u{0301}", "Datenbank\u{0301}")
shoutWith("Wortgrenze: Schrei-Satz mit Emoji hinter dem Kürzel", [dbRule], "ICH WILL DB🙂", "ICH WILL DATENBANK🙂")
shoutWith("Wortgrenze: Umlaut vorkomponiert als Nachbar", [dbRule], "ÜB DB", "ÜB DATENBANK")
shoutWith("Wortgrenze: Umlaut zerlegt (NFD) als Nachbar", [dbRule], "U\u{0308}B DB", "U\u{0308}B DATENBANK")
shoutWith("Wortgrenze: Emoji dazwischen trennt, Nachbar dahinter zählt", [dbRule], "SOFORT 🙂 DB 🙂 SOFORT", "SOFORT 🙂 DATENBANK 🙂 SOFORT")
shoutWith("Wortgrenze: Emoji mit Variationsselektor am Wortrand", [dbRule], "DB\u{2764}\u{FE0F}", "Datenbank\u{2764}\u{FE0F}")
check("contextMarks: genau eine Markierung je UTF-16-Einheit (Emoji, ZWJ, NFD, Surrogate)",
      ["", "DB", "🙂DB", "👨‍👩‍👧 DB", "U\u{0308}B DB.", "\u{0301}x", "a\u{2028}b", "𝒜𝒷 ⅠⅡ"].allSatisfy {
          DictionaryStore.contextMarks(for: $0).count == ($0 as NSString).length })

// Kombination wie im Betrieb: erst ShoutText (gebrüllte Segmente GROSS), dann Wörterbuch.
let combinedJSON: [String: Any] = [
    "text": " Erst Clara,\n dann Clara!",
    "segments": [["text": " Erst Clara,", "start": 0.0, "end": 2.0], ["text": " dann Clara!", "start": 2.0, "end": 4.0]]]
let composed = ShoutText.compose(json: combinedJSON, shout: [2.0...4.0])
check("Ende-zu-Ende: ShoutText.compose schreibt nur das gebrüllte Segment GROSS (\(composed?.text ?? "nil"))",
      composed?.text == "Erst Clara, DANN CLARA!")
check("Ende-zu-Ende: danach Wörterbuch → \"Erst Klara, DANN KLARA!\"", composed.map { shoutDict.apply(to: $0.text) } == "Erst Klara, DANN KLARA!")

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
        restricted: true, media: duck, pasteboard: board, stopTailDelay: 0)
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
        mediaDuckDelay: 0, playStartSound: { out.calls.append("start"); return true }, stopTailDelay: 0)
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
check("Sechs unterscheidbare Klänge (alle Cue-Fälle)", cues.count == 6 && SoundEffects.Cue.allCases.count == 6)

// Bluetooth-Ausgabe: Leerlauf bleibt unberührt, der Startton klingt aus, Signaltöne wecken keinen ruhenden Lautsprecher.
final class LiveOutput: MediaOutput {
    var running = true, latency = 0.0
    var muted: UInt32 = 0, level: Float32 = 0.5, hasMute = true
    var writes: [String] = [], mutedAt: CFTimeInterval?
    func defaultDevice() -> AudioDeviceID? { 96 }
    func mute(_ device: AudioDeviceID) -> UInt32? { hasMute ? muted : nil }
    func volume(_ device: AudioDeviceID) -> Float32? { level }
    func setMute(_ value: UInt32, device: AudioDeviceID) -> Bool {
        writes.append("mute \(value)"); muted = value
        if value == 1 { mutedAt = CACurrentMediaTime() }
        return true
    }
    func setVolume(_ value: Float32, device: AudioDeviceID) -> Bool { writes.append("volume \(value)"); level = value; return true }
    func isRunningSomewhere(_ device: AudioDeviceID) -> Bool { running }
    func isDefaultRunning() -> Bool { running }
    func outputLatencySeconds(_ device: AudioDeviceID) -> TimeInterval { latency }
}
for hasMute in [true, false] {
    let out = LiveOutput()
    out.hasMute = hasMute; out.running = false
    let duck = MediaDucking(restricted: false, backend: out)
    duck.begin(); out.running = true; duck.restore()
    check("Leerlauf: weder Mute noch Lautstärke geschrieben, restore() ohne Wirkung (Mute-Property \(hasMute))", out.writes.isEmpty)
    duck.begin(); duck.restore()
    check("Laufender Ton: stumm und zurück (Mute-Property \(hasMute))", out.writes == (hasMute ? ["mute 1", "mute 0"] : ["volume 0.0", "volume 0.5"]))
}
do {
    let out = LiveOutput()
    out.latency = 0.1
    check("Auskunft über das Standardgerät, im Testlauf gesperrt",
          MediaDucking(restricted: false, backend: out).isDefaultOutputRunning() && MediaDucking(restricted: false, backend: out).defaultOutputLatencySeconds() == 0.1
          && !MediaDucking(restricted: true, backend: out).isDefaultOutputRunning() && MediaDucking(restricted: true, backend: out).defaultOutputID() == nil)
    check("Latenz: 4920 + 512 Frames bei 44,1 kHz = 123,2 ms, ungültige Raten = 0",
          abs(CoreAudioOutput.latencySeconds(frames: [4920, 0, 512, 0], sampleRate: 44100) - 0.12317) < 0.0001
          && [0, -1, .nan, .infinity].allSatisfy { CoreAudioOutput.latencySeconds(frames: [512], sampleRate: $0) == 0 })
}
/// Startet eine Aufnahme mit laufender Main Queue. Ergebnis: Sekunden vom Startton bis zur Stummschaltung (nil = keine in 0,9 s).
func duckAfterStart(_ out: LiveOutput, delay: TimeInterval, played: Bool = true, route: SoundEffects.PlaybackRoute?, onTone: @escaping () -> Void = {}) -> Double? {
    var toneAt = 0.0
    let dc = DictationController(whisper: WhisperService(modelPathProvider: { nil }, engineOverride: nil),
        models: ModelStore(labSupportDir: root, devOverridePath: nil, defaults: MemoryDefaults()), history: HistoryStore(supportDir: root),
        restricted: true, media: MediaDucking(restricted: false, backend: out), pasteboard: board, mediaDuckDelay: delay,
        playStartSound: { toneAt = CACurrentMediaTime(); onTone(); return played }, stopTailDelay: 0, startSoundRoute: { route })
    dc.muteMediaEnabled = { true }
    dc.recordingDidStart()
    dc.audio.onFirstBuffer?()
    let end = Date(timeIntervalSinceNow: 0.9)
    while out.mutedAt == nil && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002)) }
    let result = out.mutedAt.map { $0 - toneAt }
    dc.cancelRecording(silent: true)
    return result
}
for (delay, played) in [(0.0, true), (0.02, true), (0.02, false)] {
    let out = LiveOutput()
    out.running = false
    let muted = duckAfterStart(out, delay: delay, played: played, route: .defaultOutput(leadingSilenceMs: 120)) { out.running = true }
    check("Erst der Startton weckt das stille Gerät (Wartezeit \(delay), gespielt \(played)): keine Stummschaltung", muted == nil && out.writes.isEmpty)
}
do {
    func measured(_ route: SoundEffects.PlaybackRoute?, latency: Double = 0.123, played: Bool = true) -> Double {
        let out = LiveOutput()
        out.latency = latency
        return duckAfterStart(out, delay: 0.05, played: played, route: route) ?? -1
    }
    let cases: [(String, Double, Double)] = [
        ("Startton auf demselben Bluetooth-Gerät: Vorlauf 120 ms und Latenz 123 ms zählen mit", measured(.defaultOutput(leadingSilenceMs: 120)), 0.293),
        ("Startton auf demselben Gerät ohne Vorlauf: nur die Latenz zählt mit", measured(.defaultOutput(leadingSilenceMs: 0)), 0.173),
        ("Startton auf dem Systemton-Gerät: keine Bluetooth-Latenz", measured(.systemOutput(uid: "BuiltInSpeakerDevice")), 0.05),
        ("Unsinnig hohe Latenz ist auf 0,35 s begrenzt", measured(.defaultOutput(leadingSilenceMs: 0), latency: 30), 0.40),
        ("Kein Startton: sofort stumm", measured(.defaultOutput(leadingSilenceMs: 120), played: false), 0)
    ]
    // Nie zu früh; nach oben Luft für eine ausgelastete Main Queue.
    for (label, got, expected) in cases { check("\(label) (\(Int(got * 1000)) ms, erwartet \(Int(expected * 1000)))", got >= expected - 0.001 && got < expected + 0.1) }
}
do {
    typealias Facts = SoundEffects.OutputFacts
    let bt = kAudioDeviceTransportTypeBluetooth, builtIn = kAudioDeviceTransportTypeBuiltIn
    let desk = Facts(defaultID: 96, defaultTransport: bt, systemID: 89, systemTransport: builtIn, systemUID: "BuiltInSpeakerDevice", systemAlive: true, lidClosed: false)
    func with(_ change: (inout Facts) -> Void) -> SoundEffects.PlaybackRoute { var f = desk; change(&f); return SoundEffects.resolveRoute(f) }
    let system = SoundEffects.PlaybackRoute.systemOutput(uid: "BuiltInSpeakerDevice"), fallback = SoundEffects.PlaybackRoute.defaultOutput(leadingSilenceMs: 120)
    let routes: [(String, SoundEffects.PlaybackRoute, SoundEffects.PlaybackRoute)] = [
        ("Bluetooth, Deckel offen, eingebautes Systemton-Gerät", with { _ in }, system),
        ("Bluetooth LE ebenso", with { $0.defaultTransport = kAudioDeviceTransportTypeBluetoothLE }, system),
        ("Mac ohne Deckel", with { $0.lidClosed = nil }, system),
        ("Bluetooth, Deckel zu, eingebautes Systemton-Gerät", with { $0.lidClosed = true }, fallback),
        ("Bluetooth, Deckel zu, USB-Systemton-Gerät", with { $0.lidClosed = true; $0.systemTransport = kAudioDeviceTransportTypeUSB }, system),
        ("Systemton-Gerät ist ebenfalls Bluetooth", with { $0.systemTransport = bt }, fallback),
        ("Systemton-Gerät ist das Standardgerät", with { $0.systemID = 96 }, fallback),
        ("Systemton-Gerät lebt nicht", with { $0.systemAlive = false }, fallback),
        ("Systemton-Gerät ohne UID", with { $0.systemUID = nil }, fallback),
        ("Kein Systemton-Gerät", with { $0.systemID = nil }, fallback),
        ("Standardgerät ohne Bluetooth", with { $0.defaultTransport = builtIn }, .defaultOutput(leadingSilenceMs: 0)),
        ("Bauart des Standardgeräts unbekannt", with { $0.defaultTransport = nil }, .defaultOutput(leadingSilenceMs: 0))
    ]
    for (label, got, expected) in routes { check("Tonweg: \(label) → \(expected)", got == expected) }
    check("Tonweg: nur das Systemton-Gerät ist nicht das stummgeschaltete Gerät", !system.playsOnDefaultOutput && fallback.playsOnDefaultOutput)
}
for cue in SoundEffects.Cue.allCases {
    let plain = SoundEffects.wav(cue), padded = SoundEffects.playbackWav(cue, leadingSilenceMs: 120)
    let file = root.appendingPathComponent("vorlauf.wav")
    try padded.write(to: file)
    let pcm = AudioCapture.readWAV16(file) ?? []
    func field(_ offset: Int) -> Int { padded.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) } }
    check("Vorlauf \(cue): 2880 Null-Samples, danach unveränderter Ton, gültige Größen",
          padded.count == plain.count + 5760 && pcm.prefix(2880).allSatisfy { $0 == 0 } && padded.suffix(plain.count - 44) == plain.dropFirst(44)
          && field(4) == padded.count - 8 && field(24) == 24000 && field(40) == padded.count - 44)
    check("Ohne Vorlauf \(cue): exakt der bisherige Ton", SoundEffects.playbackWav(cue, leadingSilenceMs: 0) == plain && SoundEffects.playbackWav(cue, leadingSilenceMs: -5) == plain)
}
do {
    // Töne nur vorbereiten, nie spielen.
    let effects = SoundEffects(restricted: false)
    let system = SoundEffects.PlaybackRoute.systemOutput(uid: "BuiltInSpeakerDevice"), bluetooth = SoundEffects.PlaybackRoute.defaultOutput(leadingSilenceMs: 120)
    let first = effects.prepare(.done, route: system)
    check("Gleicher Weg: derselbe Ton aus dem Zwischenspeicher, an das Systemton-Gerät gebunden",
          first != nil && first === effects.prepare(.done, route: system) && first?.playbackDeviceIdentifier == "BuiltInSpeakerDevice" && effects.lastRoute(.done) == system)
    let second = effects.prepare(.done, route: bluetooth)
    check("Anderer Weg: neuer Ton ohne alte Gerätebindung, mit Vorlauf",
          second != nil && second !== first && second?.playbackDeviceIdentifier == nil && effects.lastRoute(.done) == bluetooth
          && abs((second?.duration ?? 0) - (first?.duration ?? 0) - 0.120) < 0.002)
    var asked = 0
    let locked = SoundEffects(restricted: true)
    locked.currentRoute = { asked += 1; return bluetooth }
    check("Testlauf: kein Ton, keine Geräteabfrage, kein vorbereiteter Ton", !locked.play(.done) && asked == 0 && locked.lastRoute(.done) == nil)
}
do {
    // Nur Eigenschaften lesen, am echten System.
    let live = CoreAudioOutput()
    for (name, id) in [("Standard", live.defaultDevice()), ("Systemton", live.defaultSystemOutputDevice())] {
        guard let id else { print("    \(name): kein Gerät"); continue }
        print("    \(name): \(live.deviceUID(id) ?? "?"), lebt \(live.isAlive(id)), Bluetooth \(CoreAudioOutput.isBluetoothTransport(live.transportType(id))), aktiv \(live.isRunningSomewhere(id)), Latenz \(Int(live.outputLatencySeconds(id) * 1000)) ms")
    }
    print("    Tonweg jetzt: \(SoundEffects.liveRoute())")
    check("Echte Latenz ist endlich und nicht negativ", live.defaultDevice().map { live.outputLatencySeconds($0).isFinite && live.outputLatencySeconds($0) >= 0 } ?? true)
}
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
