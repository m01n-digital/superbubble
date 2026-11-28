import Foundation

// Prüfung der abschnittsweisen Großschreibung beim Schreien (unveränderter App-Code: AudioCapture, ShoutText, WhisperService).
//   1. Zeitachse: ruhig / gemischt / laut gesprochene WAVs durch dieselbe Verarbeitung wie das Mikrofon -> Schrei-Fenster
//   2. Zuordnung an festen verbose_json-Antworten (Wörter, Segmente, Rückfälle, ß)
//   2b. Wortgrenzen: Segmente, die die Engine mitten im Wort oder vor einem Satzzeichen umbricht, nahtlos zusammensetzen
//   3. Einstellung: Standard an, Ausschalten wird gemerkt, Grafiktest-Instanz speichert nie
//   4. Ende-zu-Ende mit echtem whisper-server auf eigenem Port: ruhig unverändert, laut komplett GROSS, gemischt nur der
//      gebrüllte Satz GROSS, Schalter aus -> unverändert; (e) Wortgrenzen am echten Umbruch der Engine
// Aufruf: schreitextcheck <arbeitsordner mit ruhig.wav gemischt.wav laut.wav> [<engine> <modell> <vad-modell> <port>]
let a = CommandLine.arguments
var failures = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1; if !ok { failures += 1 }
    print("[\(ok ? "OK  " : "FEHL")] \(name)\(detail.isEmpty ? "" : " – \(detail)")"); fflush(stdout)
}
func fmt(_ iv: [ClosedRange<Double>]) -> String { iv.map { String(format: "%.2f–%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: ", ") }
let work = URL(fileURLWithPath: a[1], isDirectory: true)
let de = Locale(identifier: "de_DE")

// Gesprochene Abschnitte der Test-WAVs (Sekunden): Satz 1, Satz 2, Satz 3; die Test-WAVs liegen bei run.sh dabei.
let sentence = (try? String(contentsOf: work.appendingPathComponent("abschnitte.txt"), encoding: .utf8))?
    .split(separator: "\n").compactMap { l -> ClosedRange<Double>? in
        let p = l.split(separator: " ").compactMap { Double($0) }; return p.count == 2 ? p[0]...p[1] : nil } ?? []
check("Abschnitte der Test-WAVs gelesen", sentence.count == 3, sentence.map { String(format: "%.2f–%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: ", "))

print("== 1. Schrei-Zeitachse (gleiche Verarbeitung wie das Mikrofon)")
var iv: [String: [ClosedRange<Double>]] = [:]
for f in ["ruhig", "gemischt", "laut"] {
    let s = AudioCapture.readWAV16(work.appendingPathComponent("\(f).wav")) ?? []
    iv[f] = AudioCapture.shoutIntervals(samples16k: s)
}
func covers(_ ivs: [ClosedRange<Double>], _ r: ClosedRange<Double>) -> Double { ShoutText.overlapFraction(r.lowerBound, r.upperBound, ShoutText.padded(ivs)) }
check("ruhig: kein Schrei-Fenster", iv["ruhig"]?.isEmpty == true, fmt(iv["ruhig"] ?? []))
if sentence.count == 3 {
    let g = iv["gemischt"] ?? [], l = iv["laut"] ?? []
    check("gemischt: nur der gebrüllte Satz 2 liegt im Schrei-Fenster", covers(g, sentence[1]) > 0.9 && covers(g, sentence[0]) == 0 && covers(g, sentence[2]) == 0,
          "Fenster \(fmt(g)); Überdeckung Satz 1/2/3 \(String(format: "%.2f/%.2f/%.2f", covers(g, sentence[0]), covers(g, sentence[1]), covers(g, sentence[2])))")
    check("laut: alle drei Sätze im Schrei-Fenster", sentence.allSatisfy { covers(l, $0) > 0.9 }, "Fenster \(fmt(l))")
}

print("== 2. Zuordnung an festen verbose_json-Antworten")
func seg(_ text: String, _ s: Double, _ e: Double, words: [(String, Double, Double)]?) -> [String: Any] {
    var d: [String: Any] = ["text": text, "start": s, "end": e]
    if let w = words { d["words"] = w.map { ["word": $0.0, "start": $0.1, "end": $0.2] } }
    return d
}
// Wie whisper-server mit --vad: Segmentzeiten echt, Token-Zeiten verdichtet (hier um 1,3 s verschoben).
let segs: [[String: Any]] = [
    seg(" Ich bin ganz ruhig.", 0.5, 2.0, words: [(" Ich", 0.0, 0.3), (" bin", 0.3, 0.6), (" ganz", 0.6, 0.9), (" ruh", 0.9, 1.1), ("ig", 1.1, 1.3), (".", 1.3, 1.4)]),
    seg(" Jetzt reicht es, du Straße!", 3.0, 5.0, words: [(" Jetzt", 1.7, 2.0), (" reicht", 2.0, 2.4), (" es", 2.4, 2.6), (",", 2.6, 2.7), (" du", 2.7, 2.9), (" Stra", 2.9, 3.2), ("ße", 3.2, 3.4), ("!", 3.4, 3.6)]),
    seg(" Und wieder leise.", 6.0, 7.5, words: [(" Und", 4.2, 4.5), (" wieder", 4.5, 4.9), (" leise", 4.9, 5.4), (".", 5.4, 5.5)])
]
let plain = segs.map { ($0["text"] as! String) + "\n" }.joined()
let resp: [String: Any] = ["text": plain, "segments": segs]
let plainJoined = ShoutText.plainText(plain)
check("ohne Schrei-Fenster: Text unverändert", ShoutText.compose(json: resp, shout: [])?.text == plainJoined)
let mixed = ShoutText.compose(json: resp, shout: [3.1...5.0])
check("gemischt: nur der gebrüllte Abschnitt GROSS (ß -> SS), über Wortzeiten",
      mixed?.text == "Ich bin ganz ruhig. JETZT REICHT ES, DU STRASSE! Und wieder leise." && mixed?.mode == "woerter", mixed?.text ?? "nil")
let all = ShoutText.compose(json: resp, shout: [0.4...7.6])
check("komplett gebrüllt: alles GROSS", all?.text == plainJoined.uppercased(with: de), all?.text ?? "nil")
// Schrei setzt mitten im Satz ein: nur die Wörter ab dem Einsatz.
let inner = ShoutText.compose(json: resp, shout: [4.15...5.0])
check("Einsatz mitten im Segment: nur die Wörter ab dem Einsatz GROSS", inner?.text == "Ich bin ganz ruhig. Jetzt reicht es, DU STRASSE! Und wieder leise.", inner?.text ?? "nil")
// Token passen nicht zum Segment-Text -> Segment-Ebene.
var bad = segs; bad[1] = seg(" Jetzt reicht es, du Straße!", 3.0, 5.0, words: [(" Jetzt", 1.7, 2.0), (" reich", 2.0, 2.4)])
let segLevel = ShoutText.compose(json: ["text": plain, "segments": bad], shout: [3.1...5.0])
check("Token unvollständig: Rückfall auf Segment-Ebene", segLevel?.text == "Ich bin ganz ruhig. JETZT REICHT ES, DU STRASSE! Und wieder leise." && segLevel?.mode == "gemischt", segLevel?.text ?? "nil")
var noWords = segs.map { s -> [String: Any] in var d = s; d.removeValue(forKey: "words"); return d }
check("ohne words: Segment-Ebene", ShoutText.compose(json: ["text": plain, "segments": noWords], shout: [3.1...5.0])?.mode == "segmente")
noWords[0]["start"] = "kaputt"
check("unlesbare Zeitstempel: nil (Aufrufer nimmt unveränderten Text)", ShoutText.compose(json: ["text": plain, "segments": noWords], shout: [3.1...5.0]) == nil)
check("keine Segmente: nil", ShoutText.compose(json: ["text": plain], shout: [3.1...5.0]) == nil)
check("Segmente passen nicht zum Text: nil", ShoutText.compose(json: ["text": "ganz anderer Text\n", "segments": segs], shout: [3.1...5.0]) == nil)
// Grenzfall aus der Gegenprüfung: zwei Fenster überlappen erst nach der Erweiterung -> nur einmal zählen.
let twoWin: [ClosedRange<Double>] = [0.65...0.82, 0.90...1.07]
let merged = ShoutText.padded(twoWin)
check("überlappende Fenster werden vereinigt", merged.count == 1 && abs(merged[0].lowerBound - 0.40) < 1e-9 && abs(merged[0].upperBound - 1.17) < 1e-9,
      fmt(merged))
let calm: [String: Any] = ["text": " ruhig\n", "segments": [seg(" ruhig", 0.0, 2.0, words: nil)]]
check("überlappende Fenster zählen nicht doppelt (38,5 % < 50 % -> bleibt klein)",
      ShoutText.compose(json: calm, shout: twoWin)?.text == "ruhig" && abs(ShoutText.overlapFraction(0, 2, merged) - 0.385) < 1e-9,
      String(format: "Überdeckung %.3f, Text %@", ShoutText.overlapFraction(0, 2, merged), ShoutText.compose(json: calm, shout: twoWin)?.text ?? "nil"))
// Grenzfall: nur das mittlere Wort hat unplausible Zeiten (nach Verschiebung 19–20 s im Segment 10–12 s) -> Segment-Ebene.
let midBad: [String: Any] = ["text": " eins zwei drei\n", "segments": [seg(" eins zwei drei", 10.0, 12.0,
    words: [(" eins", 2.0, 2.5), (" zwei", 11.0, 12.0), (" drei", 3.0, 3.4)])]]
let midBadOut = ShoutText.compose(json: midBad, shout: [19.2...20.4])
check("fehlerhafter mittlerer Wortzeitstempel: ganzes Segment entscheidet (nichts GROSS)",
      midBadOut?.text == "eins zwei drei" && midBadOut?.mode == "segmente", "\(midBadOut?.text ?? "nil") (\(midBadOut?.mode ?? "-"))")
let backwards: [String: Any] = ["text": " eins zwei drei\n", "segments": [seg(" eins zwei drei", 10.0, 12.0,
    words: [(" eins", 2.0, 2.5), (" zwei", 2.6, 3.0), (" drei", 2.2, 2.4)])]]
check("rückläufige Token-Reihenfolge: Segment-Ebene", ShoutText.compose(json: backwards, shout: [10.6...11.0])?.mode == "segmente")
let endBeforeStart: [String: Any] = ["text": " eins zwei drei\n", "segments": [seg(" eins zwei drei", 10.0, 12.0,
    words: [(" eins", 2.0, 2.5), (" zwei", 2.9, 2.6), (" drei", 3.0, 3.4)])]]
check("Token-Ende vor Anfang: Segment-Ebene", ShoutText.compose(json: endBeforeStart, shout: [10.6...11.0])?.mode == "segmente")
check("unendliche Fenstergrenze: kein Absturz, Fenster verworfen", ShoutText.compose(json: resp, shout: [1...Double.infinity])?.text == plainJoined)

print("== 2b. Wortgrenzen an Segmentgrenzen (whisper-server bricht verbose_json-Segmente an Token-Grenzen um)")
// Gemessen am 27.11.2026 (whisper-server v1.9.5, ohne split_on_word): " …Autistin anger" + "annt kam.", " …zur H" + "altestelle".
let joinCases: [(String, String, String)] = [
    ("V + ormittag", " Ich war heute V\normittag beim Arzt.\n", "Ich war heute Vormittag beim Arzt."),
    ("Aut + istin", " Das ist die Aut\nistin von nebenan.\n", "Das ist die Autistin von nebenan."),
    ("anger + annt", " Sie kam anger\nannt.\n", "Sie kam angerannt."),
    ("gegoog + elt", " Ich habe das gegoog\nelt.\n", "Ich habe das gegoogelt."),
    ("du + , was", " Weißt du\n, was ich meine?\n", "Weißt du, was ich meine?"),
    ("Satzzeichen . ! ? am Segmentanfang", " Ende\n.\n Wirklich\n!\n Echt\n?\n", "Ende. Wirklich! Echt?"),
    ("normaler Segmentwechsel mit Leerzeichen", " Erster Satz.\n Zweiter Satz.\n", "Erster Satz. Zweiter Satz."),
    ("Umbruch an Wortgrenze (split_on_word)", " Die Autistin kam\n angerannt.\n", "Die Autistin kam angerannt."),
    ("Segment endet mit Leerzeichen", " eins \nzwei\n", "eins zwei"),
    ("reines Leerraum-Segment trennt", " eins\n \nzwei\n", "eins zwei"),
    ("Japanisch ohne Leerzeichen", "今日は\nいい天気です。\n", "今日はいい天気です。"),
    ("leer", "", ""),
]
for (label, raw, want) in joinCases {
    let got = ShoutText.plainText(raw)
    check("plainText: \(label)", got == want, got)
}
func vseg(_ text: String, _ s: Double, _ e: Double, _ w: [(String, Double, Double)]?) -> [String: Any] { seg(text, s, e, words: w) }
let brokenSegs: [[String: Any]] = [
    vseg(" Ich war heute V", 0.0, 1.1, [(" Ich", 0.0, 0.3), (" war", 0.3, 0.6), (" heute", 0.6, 1.0), (" V", 1.0, 1.1)]),
    vseg("ormittag beim Arzt.", 1.1, 3.0, [("orm", 1.1, 1.4), ("itt", 1.4, 1.7), ("ag", 1.7, 2.0), (" beim", 2.0, 2.4), (" Arzt", 2.4, 2.9), (".", 2.9, 3.0)]),
    vseg(" Weißt du", 3.0, 3.6, [(" We", 3.0, 3.2), ("ißt", 3.2, 3.4), (" du", 3.4, 3.6)]),
    vseg(", was ich meine?", 3.6, 5.0, [(",", 3.6, 3.65), (" was", 3.65, 4.0), (" ich", 4.0, 4.3), (" meine", 4.3, 4.9), ("?", 4.9, 5.0)]),
]
let brokenFull = brokenSegs.map { ($0["text"] as! String) + "\n" }.joined()
let brokenResp: [String: Any] = ["text": brokenFull, "segments": brokenSegs]
let brokenPlain = "Ich war heute Vormittag beim Arzt. Weißt du, was ich meine?"
check("compose ohne Schrei: getrenntes Wort und Komma nahtlos, identisch mit plainText",
      ShoutText.plainText(brokenFull) == brokenPlain && ShoutText.compose(json: brokenResp, shout: [])?.text == brokenPlain,
      ShoutText.compose(json: brokenResp, shout: [])?.text ?? "nil")
let wholeWord = ShoutText.compose(json: brokenResp, shout: [1.25...1.9])   // erweitert 1,0 bis 2,0 = genau „Vormittag“
check("Schrei über segmentgetrenntes Wort: „VORMITTAG“ ganz GROSS, keine Lücke, Nachbarn klein",
      wholeWord?.text == "Ich war heute VORMITTAG beim Arzt. Weißt du, was ich meine?" && wholeWord?.shoutedUnits == 1 && wholeWord?.mode == "woerter",
      wholeWord?.text ?? "nil")
let halfWord = ShoutText.compose(json: brokenResp, shout: [1.25...1.3])    // erweitert 1,0 bis 1,4 = 40 % des Wortes
check("Schrei deckt nur das Stück „V“ ab: Wort als Ganzes entschieden (keine halbe Großschreibung „V“ + „ormittag“)",
      halfWord?.text == brokenPlain && halfWord?.shoutedUnits == 0, halfWord?.text ?? "nil")
let commaShout = ShoutText.compose(json: brokenResp, shout: [3.6...4.2])   // erweitert 3,35 bis 4,3
check("Schrei über „du“ + „, was“: „DU, WAS ICH“ ohne Leerzeichen vor dem Komma",
      commaShout?.text == "Ich war heute Vormittag beim Arzt. Weißt DU, WAS ICH meine?", commaShout?.text ?? "nil")
check("Einheiten: getrenntes Wort zählt einmal (Ich war heute Vormittag beim Arzt. / Weißt du, was ich meine? = 11)",
      ShoutText.compose(json: brokenResp, shout: [])?.totalUnits == 11, "\(ShoutText.compose(json: brokenResp, shout: [])?.totalUnits ?? -1)")
let segOnly: [[String: Any]] = [vseg(" Das ist die Aut", 0.0, 1.0, nil), vseg("istin, sie kam anger", 1.0, 2.5, nil), vseg("annt.", 2.5, 3.0, nil)]
let segOnlyResp: [String: Any] = ["text": segOnly.map { ($0["text"] as! String) + "\n" }.joined(), "segments": segOnly]
check("Segment-Ebene (ohne words): Fortsetzungs-Segmente nahtlos („Autistin“, „angerannt“)",
      ShoutText.compose(json: segOnlyResp, shout: [])?.text == "Das ist die Autistin, sie kam angerannt." && ShoutText.compose(json: segOnlyResp, shout: [])?.mode == "segmente")
let utf: [String: Any] = ["text": " ge-gugelt und Mädchen\n", "segments": [vseg(" ge-gugelt und Mädchen", 0.0, 2.0,
    [(" ge", 0.0, 0.2), ("-", 0.2, 0.3), ("g", 0.3, 0.4), ("ug", 0.4, 0.6), ("elt", 0.6, 0.9), (" und", 0.9, 1.2), (" Mä", 1.2, 1.6), ("dchen", 1.6, 2.0)])]]
let utfOut = ShoutText.compose(json: utf, shout: [0.25...1.9])
check("Teil-Token mit Bindestrich und Umlaut bleiben je ein Wort: „GE-GUGELT UND MÄDCHEN“ (3 Einheiten)",
      utfOut?.text == "GE-GUGELT UND MÄDCHEN" && utfOut?.totalUnits == 3, "\(utfOut?.text ?? "nil") (\(utfOut?.totalUnits ?? -1))")
// Gemischte Zeitqualität: „ Aut“ (0 bis 1 s) + „istin“ (1 bis 2 s), Schrei 0 bis 0,9 s (erweitert bis 1,0 = genau 50 % des Wortes).
// Das Wort wird immer als Ganzes entschieden, auch wenn eine oder beide Hälften nur Segmentzeiten haben.
let autWords: [(String, Double, Double)] = [(" Aut", 0.0, 1.0)], istinWords: [(String, Double, Double)] = [("istin", 1.0, 2.0)]
let splitCases: [(String, [[String: Any]])] = [
    ("beide Segmente ohne Wortzeiten", [vseg(" Aut", 0.0, 1.0, nil), vseg("istin", 1.0, 2.0, nil)]),
    ("nur das 2. Segment ohne Wortzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin", 1.0, 2.0, nil)]),
    ("nur das 1. Segment ohne Wortzeiten", [vseg(" Aut", 0.0, 1.0, nil), vseg("istin", 1.0, 2.0, istinWords)]),
    ("leeres Zwischensegment zwischen gültig datierten Hälften", [vseg(" Aut", 0.0, 1.0, autWords), vseg("", 1.0, 1.0, nil), vseg("istin", 1.0, 2.0, istinWords)]),
    ("beide mit Wortzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin", 1.0, 2.0, istinWords)]),
]
for (label, segsX) in splitCases {
    let resp: [String: Any] = ["text": segsX.map { ($0["text"] as! String) + "\n" }.joined(), "segments": segsX]
    let loud = ShoutText.compose(json: resp, shout: [0.0...0.9]), calm = ShoutText.compose(json: resp, shout: [])
    check("Segmentgetrenntes Wort, \(label): „AUTISTIN“ einheitlich (1 Einheit), ohne Schrei „Autistin“",
          loud?.text == "AUTISTIN" && loud?.totalUnits == 1 && calm?.text == "Autistin", "\(loud?.text ?? "nil") / \(calm?.text ?? "nil") (\(loud?.totalUnits ?? -1))")
}
// Segment-Rückfall: nur die Wortfortsetzung gehört zum geschrienen Wort, das ruhige Folgewort bleibt klein.
// „ Aut“ 0 bis 1 s (Schrei 0 bis 0,9 s, erweitert bis 1,0 s) + „istin kommt.“ 1 bis 2 s ruhig.
let restCases: [(String, [[String: Any]])] = [
    ("Folgesegment nur mit Segmentzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin kommt.", 1.0, 2.0, nil)]),
    ("Folgesegment mit Wortzeiten", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin kommt.", 1.0, 2.0, [("istin", 1.0, 1.4), (" kommt", 1.4, 1.9), (".", 1.9, 2.0)])]),
    ("getrennte Segmente", [vseg(" Aut", 0.0, 1.0, autWords), vseg("istin", 1.0, 1.4, nil), vseg(" kommt.", 1.4, 2.0, nil)]),
]
for (label, segsX) in restCases {
    let resp: [String: Any] = ["text": segsX.map { ($0["text"] as! String) + "\n" }.joined(), "segments": segsX]
    let loud = ShoutText.compose(json: resp, shout: [0.0...0.9])
    check("Ruhiges Folgewort nach segmentgetrenntem Schreiwort, \(label): „AUTISTIN kommt.“ (2 Einheiten)",
          loud?.text == "AUTISTIN kommt." && loud?.totalUnits == 2 && ShoutText.compose(json: resp, shout: [])?.text == "Autistin kommt.",
          "\(loud?.text ?? "nil") (\(loud?.totalUnits ?? -1))")
}
let spaceSegs: [[String: Any]] = [vseg(" laut", 0.0, 1.0, nil), vseg(" ", 1.0, 1.2, nil), vseg("leise", 1.2, 2.5, nil)]
let spaceResp: [String: Any] = ["text": spaceSegs.map { ($0["text"] as! String) + "\n" }.joined(), "segments": spaceSegs]
let spaceOut = ShoutText.compose(json: spaceResp, shout: [0.0...0.9])
check("Leerraum-Segment ist eine Wortgrenze: „LAUT“ + „ “ + „leise“ -> „LAUT leise“", spaceOut?.text == "LAUT leise", spaceOut?.text ?? "nil")
var tampered = brokenSegs; tampered[1]["text"] = "ormittag beim Arzt!"
check("Sicherung bleibt: Segmente passen nicht zum Text -> nil", ShoutText.compose(json: ["text": brokenFull, "segments": tampered], shout: []) == nil)

print("== 3. Einstellung (Standard an, gemerkt, Grafiktest speichert nie)")
let ud = MemoryDefaults()   // rein im Speicher: keine Prüf-Plist
check("Standard: an", ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled)
check("Ausschalten gespeichert", ShoutUppercaseSetting(defaults: ud, restricted: false).set(false))
check("neue Instanz liest aus (gemerkt)", ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled == false)
let locked = ShoutUppercaseSetting(defaults: ud, restricted: true)
check("Grafiktest-Instanz: Umschalten wird nicht gespeichert", locked.set(true) == false && ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled == false)
ShoutUppercaseSetting(defaults: ud, restricted: false).set(true)
check("wieder einschalten gespeichert", ShoutUppercaseSetting(defaults: ud, restricted: false).isEnabled)

func finish() -> Never {
    print(failures == 0 ? "OK: schreitextcheck \(total)/\(total)" : "FEHLER: \(failures) von \(total) Prüfungen fehlgeschlagen")
    exit(failures == 0 ? 0 : 1)
}
guard a.count == 6, let port = Int(a[5]) else { print("== 4. Ende-zu-Ende übersprungen (keine Engine angegeben)"); finish() }

print("== 4. Ende-zu-Ende mit echtem whisper-server (Port \(port))")
guard port != WhisperService.port, port != WhisperService.originalPort, !WhisperService.isLoopbackPortInUse(port) else {
    check("eigener freier Test-Port", false, "Port \(port) belegt oder reserviert"); finish()
}
let svc = WhisperService(modelPathProvider: { a[3] }, engineOverride: a[2], port: port, vadModelOverride: a[4])
func run(_ f: String, _ shout: [ClosedRange<Double>]) -> String? {
    var out: String?
    var done = false
    svc.transcribe(wavURL: work.appendingPathComponent("\(f).wav"), audioSeconds: 15, shoutIntervals: shout) { r in
        if case .success(let t) = r { out = t } else if case .failure(let e) = r { print("   Fehler: \(e)") }
        done = true
    }
    let deadline = Date().addingTimeInterval(400)
    while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    return out
}
func words(_ s: String) -> [String] { s.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 2 } }
func isUpper(_ w: String) -> Bool { w == w.uppercased(with: de) }
let ruhigPlain = run("ruhig", [])
let ruhig = run("ruhig", iv["ruhig"] ?? [])
let gemischtPlain = run("gemischt", [])
let gemischt = run("gemischt", iv["gemischt"] ?? [])
let laut = run("laut", iv["laut"] ?? [])
print("   ruhig:    \(ruhig ?? "nil")\n   gemischt: \(gemischt ?? "nil")\n   laut:     \(laut ?? "nil")\n   aus:      \(gemischtPlain ?? "nil")")
check("(a) komplett normal gesprochen: unverändert", ruhig != nil && ruhig == ruhigPlain && !words(ruhig!).contains { isUpper($0) })
check("(b) komplett gebrüllt: komplett GROSS", laut.map { !words($0).isEmpty && words($0).allSatisfy(isUpper) } == true)
if let g = gemischt, let p = gemischtPlain {
    let gw = words(g), pw = words(p)
    // Satzgrenzen am Punkt/Ausrufezeichen der unveränderten Fassung: Satz 2 = zweiter Satz.
    let sentences = p.split(whereSeparator: { ".!?".contains($0) }).map { words(String($0)) }.filter { !$0.isEmpty }
    let n1 = sentences.first?.count ?? 0, n2 = sentences.count > 1 ? sentences[1].count : 0
    let ok = gw.count == pw.count && sentences.count >= 3
        && gw[0..<n1].allSatisfy { !isUpper($0) }
        && gw[n1..<(n1 + n2)].allSatisfy(isUpper)
        && gw[(n1 + n2)...].allSatisfy { !isUpper($0) }
        && g.uppercased(with: de) == p.uppercased(with: de)
    check("(c) gemischt: nur der gebrüllte Satz GROSS, Text sonst identisch", ok, "Sätze \(sentences.count), Wörter Satz 1/2: \(n1)/\(n2)")
} else { check("(c) gemischt: Transkription", false) }
check("(d) Schalter aus (keine Schrei-Fenster): Text wie bisher", gemischtPlain != nil && !words(gemischtPlain!).filter { $0.count > 3 }.contains { isUpper($0) })

// (e) Wortgrenzen am echten whisper-server: langer Satz, den die Engine bei verbose_json nach ~60 Zeichen umbricht
let wg = work.appendingPathComponent("wortgrenzen.wav")
if FileManager.default.fileExists(atPath: wg.path) {
    // Rohantwort OHNE split_on_word (so wie vor der Korrektur angefordert) direkt von derselben Engine
    func rawVerbose(splitOnWord: Bool) -> [String: Any]? {
        let boundary = "B-\(UUID().uuidString)"
        var body = Data()
        var fields = [("temperature", "0.0"), ("response_format", "verbose_json"), ("language", "auto")]   // wie run(): Automatisch bei 15 s
        if splitOnWord { fields.append(("split_on_word", "true")) }
        for (n, v) in fields { body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".data(using: .utf8)!) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append((try? Data(contentsOf: wg)) ?? Data())
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
        req.httpMethod = "POST"; req.httpBody = body; req.timeoutInterval = 300
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var out: [String: Any]?, done = false
        URLSession.shared.dataTask(with: req) { d, _, _ in
            out = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }; done = true
        }.resume()
        let end = Date().addingTimeInterval(300)
        while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return out
    }
    func segTexts(_ j: [String: Any]?) -> [String] { ((j?["segments"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String } }
    let rawOld = rawVerbose(splitOnWord: false), rawNew = rawVerbose(splitOnWord: true)
    let oldSegs = segTexts(rawOld), newSegs = segTexts(rawNew)
    let cutMidWord = oldSegs.dropFirst().contains { !$0.isEmpty && !($0.first!.isWhitespace) }
    print("   ohne split_on_word: \(oldSegs.map { "„\($0)“" }.joined(separator: " | "))")
    print("   mit split_on_word:  \(newSegs.map { "„\($0)“" }.joined(separator: " | "))")
    let oldJoined = rawOld.flatMap { ShoutText.compose(json: $0, shout: []) }?.text
    let plainWG = run("wortgrenzen", [])
    let shoutWG = run("wortgrenzen", [0...60])
    print("   json:               \(plainWG ?? "nil")\n   Rohantwort zusammengesetzt: \(oldJoined ?? "nil")\n   Schrei komplett:    \(shoutWG ?? "nil")")
    func noGaps(_ t: String?) -> Bool { guard let t = t else { return false }; return ![" ,", " .", " ?", " !"].contains { t.contains($0) } }
    check("(e1) echte Engine ohne split_on_word bricht mindestens ein Segment mitten im Wort um (Ursache reproduziert)", cutMidWord, "\(oldSegs.count) Segmente")
    check("(e2) diese Rohantwort wird nahtlos zusammengesetzt: identisch mit dem json-Text, keine Lücke vor Satzzeichen",
          oldJoined != nil && oldJoined == plainWG && noGaps(oldJoined), oldJoined ?? "nil")
    check("(e3) mit split_on_word beginnt jedes Folgesegment mit Leerzeichen (Umbruch nur an Wortgrenzen)",
          newSegs.count >= 2 && newSegs.dropFirst().allSatisfy { $0.first?.isWhitespace == true }, "\(newSegs.count) Segmente")
    check("(e4) App-Ablauf Schrei komplett (verbose_json + split_on_word): exakt der json-Text in GROSS, keine Wortlücken",
          shoutWG != nil && plainWG != nil && shoutWG == plainWG!.uppercased(with: de) && noGaps(shoutWG), shoutWG ?? "nil")
} else { check("(e) Test-WAV wortgrenzen.wav vorhanden", false) }
svc.shutdown()
RunLoop.main.run(until: Date().addingTimeInterval(1.0))
check("eigene Engine beendet, Port frei", !WhisperService.isLoopbackPortInUse(port))
finish()
