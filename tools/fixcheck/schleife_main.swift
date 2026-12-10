import Foundation

// Prüft den Schleifen-Wächter `TranscriptGuard` (reine Funktionen, keine Engine, kein Fenster, keine Dateien).
// Alle Texte hier sind frei erfunden; es stehen keine echten Diktate in dieser Datei.
var passed = 0, failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if ok { passed += 1 } else { failures += 1 }
    print("\(ok ? "OK" : "FEHLER")  \(name)\(detail.isEmpty ? "" : " | \(detail)")")
}
func describe(_ f: TranscriptGuard.LoopFinding?) -> String { f.map { $0.summary } ?? "kein Treffer" }
func times(_ n: Int, _ s: String) -> String { Array(repeating: s, count: n).joined(separator: " ") }

let sentence = "Der Zug fährt heute pünktlich."
let intro = "Wir treffen uns morgen am Bahnhof und fahren gemeinsam in die Stadt."
let outro = "Danach gehen wir noch kurz einkaufen."

// Langer Fließtext (über 2.000 Zeichen) mit üblichen Betonungen, Aufzählungen und wiederkehrenden Wörtern.
let prose = """
Heute möchte ich in Ruhe aufschreiben, wie wir den neuen Gemeinschaftsgarten hinter dem Haus anlegen wollen. Zuerst \
räumen wir die alte Fläche frei, und zwar gründlich, sehr, sehr gründlich, denn unter dem Laub liegen noch Steine, \
Wurzeln und ein paar vergessene Blumentöpfe. Danach messen wir alles aus. Das Beet an der Mauer wird vier Meter lang \
und einen Meter breit, das Beet am Zaun wird drei Meter lang und einen Meter breit, und in der Mitte bleibt ein Weg, \
auf dem man mit der Schubkarre bequem fahren kann. Ich habe mir überlegt, was wir pflanzen: Tomaten, Gurken, Bohnen, \
Erbsen, Zucchini und Kürbis, dazu Kräuter wie Petersilie, Schnittlauch, Basilikum und Thymian. Nein, nein, den Mais \
lassen wir dieses Jahr weg, der hat im letzten Sommer zu viel Wasser gebraucht. Ja, ja, ich weiß, die Kinder hätten \
ihn gern gehabt. Wichtig ist mir der Kompost. Der Kompost kommt in die hintere Ecke, der Kompost braucht Schatten, \
und der Kompost darf nicht austrocknen. Wer gießt, trägt sich bitte in die Liste ein: Montag, Mittwoch und Freitag \
am Morgen, Dienstag, Donnerstag und Samstag am Abend, am Sonntag macht jeder, was er kann. Wenn es regnet, gießen wir \
nicht, wenn es sehr heiß ist, gießen wir zweimal. Die Werkzeuge hängen im Schuppen, links die Spaten, rechts die \
Harken, in der Kiste liegen Handschuhe, Schnur und Schere. Bitte nach der Arbeit alles zurückhängen, alles säubern \
und die Tür schließen. Im Mai setzen wir die Jungpflanzen, im Juni binden wir die Tomaten an, im Juli ernten wir die \
ersten Gurken, im August die Bohnen und im September den Kürbis. Ich freue mich darauf, wirklich, ich freue mich sehr \
darauf. Am Ende des Sommers feiern wir ein kleines Fest mit allen Nachbarn, jeder bringt etwas mit, und wir kochen \
gemeinsam eine große Suppe aus dem, was gewachsen ist. Falls jemand Fragen hat, schreibt mir einfach, ich antworte \
so schnell ich kann. Und falls jemand eine bessere Idee für den Weg hat, dann sagt es bitte gleich, bevor wir die \
Platten kaufen. So weit der Plan für heute, morgen schreibe ich die Einkaufsliste dazu.
"""

// MARK: Regel A (Satz)
do {
    let f = TranscriptGuard.loop(in: intro + " " + times(122, sentence))
    check("Regel A: 122-mal derselbe Satz nach normalem Anfang", f?.rule == .sentence && f?.repetitions == 122 && f?.wordsPerRepetition == 5
          && f?.phrase == "der zug fährt heute pünktlich", describe(f))
    let g = TranscriptGuard.loop(in: intro + " " + times(4, "Und als Randbemerkung.") + " " + outro)
    check("Regel A: 4-mal derselbe Satz mitten im Text", g?.rule == .sentence && g?.repetitions == 4 && g?.wordsPerRepetition == 3, describe(g))
    let h = TranscriptGuard.loop(in: "Bitte prüfe das. Bitte prüfe das. Bitte prüfe das.")
    check("Regel A: genau 3-mal ein Satz aus 3 Wörtern", h?.rule == .sentence && h?.repetitions == 3, describe(h))
    let i = TranscriptGuard.loop(in: "Der Zug fährt. der zug fährt! DER ZUG, fährt?")
    check("Regel A: Großschreibung und Satzzeichen zählen nicht", i?.rule == .sentence && i?.repetitions == 3 && i?.phrase == "der zug fährt", describe(i))
    let j = TranscriptGuard.loop(in: " Der Zug fährt heute pünktlich.\n Der Zug fährt heute pünktlich.\n Der Zug fährt heute pünktlich.\n")
    check("Regel A: Segmentzeilen der Engine (Zeilenumbrüche) zählen wie Satzenden", j?.repetitions == 3, describe(j))
    check("Regel A: 2-mal derselbe Satz ist keine Schleife", TranscriptGuard.loop(in: times(2, sentence)) == nil)
    check("Regel A: 3-mal mit anderem Satz dazwischen ist keine Schleife",
          TranscriptGuard.loop(in: sentence + " " + sentence + " " + outro + " " + sentence) == nil)
}

// MARK: Ursprüngliche Einheiten der Engine (Zeilen, Segmente)
do {
    // 14 Wörter ohne Satzzeichen: über der Grenze von Regel B, und im fortlaufenden Text ohne Satzgrenze für Regel A.
    let line = "wir fahren morgen früh mit dem ersten Zug in die große Stadt am Meer"
    let five = Array(repeating: line, count: 5)
    check("Einheiten: 5 gleiche Zeilen aus 14 Wörtern sind im fortlaufenden Text allein nicht zu sehen",
          TranscriptGuard.words(line).count == 14 && TranscriptGuard.findings(in: five.joined(separator: " ")).isEmpty)
    let f = TranscriptGuard.loop(in: five.joined(separator: " "), units: [five])
    check("Einheiten: dieselben 5 Zeilen als Einheiten -> Regel A, 5 Wiederholungen, je 14 Wörter",
          f?.rule == .sentence && f?.repetitions == 5 && f?.wordsPerRepetition == 14, describe(f))
    let raw = five.map { " \($0)\n" }.joined()
    let g = TranscriptGuard.loop(in: raw)
    check("Einheiten: im Rohtext zählt der Zeilenumbruch in Regel A als Satzgrenze", g?.rule == .sentence && g?.repetitions == 5, describe(g))
    let h = TranscriptGuard.loop(in: five.joined(separator: " "), units: [[five.joined(separator: " ")], five])
    check("Einheiten: Rohtext in einer Zeile, Grenzen nur in den Segmenten -> erkannt", h?.repetitions == 5 && h?.wordsPerRepetition == 14, describe(h))
    // Ein Segment aus zwei Sätzen mit zusammen 14 Wörtern: Regel A sieht abwechselnde Sätze, Regel B endet bei 12 Wörtern.
    let two = "Wir fahren morgen früh mit dem ersten Zug. Danach gehen wir in die Stadt."
    let three = Array(repeating: two, count: 3)
    check("Einheiten: Segment aus zwei Sätzen (14 Wörter), 3-mal: im fortlaufenden Text allein nicht zu sehen",
          TranscriptGuard.words(two).count == 14 && TranscriptGuard.findings(in: three.joined(separator: " ")).isEmpty)
    let k = TranscriptGuard.loop(in: three.joined(separator: " "), units: [three])
    check("Einheiten: dasselbe als ganze Einheiten -> Regel A, 3 Wiederholungen, je 14 Wörter",
          k?.rule == .sentence && k?.repetitions == 3 && k?.wordsPerRepetition == 14, describe(k))
    let pair = ["Der Zug fährt heute pünktlich", "Der Zug fährt heute pünktlich"]
    check("Einheiten: Folgen verschiedener Quellen werden nicht aneinandergehängt (2 Zeilen und 2 Segmente sind keine 4)",
          TranscriptGuard.findings(in: pair.joined(separator: " und danach "), units: [pair, pair]).isEmpty)
    let triple = ["Bitte prüfe das.", "Bitte prüfe das.", "Bitte prüfe das."]
    let once = TranscriptGuard.findings(in: triple.joined(separator: " "), units: [triple, triple])
    check("Einheiten: derselbe Befund aus Text, Zeilen und Segmenten steht nur einmal in der Liste", once.count == 1 && once.first?.repetitions == 3,
          once.map(\.summary).joined(separator: " | "))
    // Schleifen über Segmentgrenzen: keine zwei Einheiten sind gleich, der fortlaufende Text zeigt die Wiederholung.
    let crossSentence = ["Der Zug fährt heute", "pünktlich. Der Zug", "fährt heute pünktlich. Der Zug fährt", "heute pünktlich. Der", "Zug fährt heute pünktlich."]
    let m = TranscriptGuard.loop(in: crossSentence.joined(separator: " "), units: [crossSentence])
    check("Einheiten: Satz-Schleife, die an jeder Segmentgrenze anders umbricht -> Regel A über den fortlaufenden Text",
          Set(crossSentence).count == crossSentence.count && m?.rule == .sentence && m?.repetitions == 4, describe(m))
    let crossPhrase = ["und dann über die", "Berge hinweg über", "die Berge hinweg über die", "Berge", "hinweg über die Berge hinweg über die Berge hinweg"]
    let n = TranscriptGuard.loop(in: crossPhrase.joined(separator: " "), units: [crossPhrase])
    check("Einheiten: Wortgruppen-Schleife über Segmentgrenzen -> Regel B über den fortlaufenden Text",
          Set(crossPhrase).count == crossPhrase.count && n?.rule == .phrase && n?.wordsPerRepetition == 4 && n?.repetitions == 5, describe(n))
    // Sauberer Text bleibt sauber, egal wie er in Einheiten geschnitten ist.
    let proseWords = prose.split(separator: " ").map(String.init)
    let cuts = [1, 2, 3, 5, 8, 13].map { size in stride(from: 0, to: proseWords.count, by: size).map { proseWords[$0..<min($0 + size, proseWords.count)].joined(separator: " ") } }
    check("Einheiten: langer Fließtext bleibt sauber, in Einheiten zu 1, 2, 3, 5, 8 und 13 Wörtern geschnitten und satzweise",
          TranscriptGuard.findings(in: prose, units: cuts).isEmpty
          && TranscriptGuard.findings(in: prose, units: [prose.components(separatedBy: ". ")]).isEmpty)
    check("Einheiten: „Ja, ja, ja.“ und „Hallo. Hallo. Hallo.“ bleiben auch als einzelne Einheiten frei (ein Wort je Einheit)",
          TranscriptGuard.findings(in: "Ja, ja, ja.", units: [["Ja,", "ja,", "ja."]]).isEmpty
          && TranscriptGuard.findings(in: "Hallo. Hallo. Hallo.", units: [["Hallo.", "Hallo.", "Hallo."]]).isEmpty)
}

// MARK: Regel B (Wortgruppe)
do {
    let f = TranscriptGuard.loop(in: "und dann kam der Regen " + times(6, "über die Berge hinweg"))
    check("Regel B: Wortgruppe ohne Satzzeichen, 6-mal 4 Wörter", f?.rule == .phrase && f?.repetitions == 6 && f?.wordsPerRepetition == 4
          && f?.phrase == "über die berge hinweg", describe(f))
    let g = TranscriptGuard.loop(in: times(8, "Fehler"))
    check("Regel B: 8-mal dasselbe Einzelwort", g?.rule == .phrase && g?.repetitions == 8 && g?.wordsPerRepetition == 1, describe(g))
    check("Regel B: 7-mal dasselbe Einzelwort bleibt frei (unter 8 Wörtern)", TranscriptGuard.loop(in: times(7, "Fehler")) == nil)
    let h = TranscriptGuard.loop(in: "Also " + times(4, "immer wieder") + " dasselbe")
    check("Regel B: 4-mal 2 Wörter (genau 8 Wörter)", h?.rule == .phrase && h?.repetitions == 4 && h?.wordsPerRepetition == 2, describe(h))
    check("Regel B: 3-mal 4 Wörter ohne Satzzeichen bleibt frei (unter 4 Wiederholungen)",
          TranscriptGuard.loop(in: times(3, "über die Berge hinweg")) == nil)
    let twelve = "eins zwei drei vier fünf sechs sieben acht neun zehn elf zwölf"
    let k = TranscriptGuard.loop(in: times(4, twelve))
    check("Regel B: Gruppe aus 12 Wörtern, 4-mal", k?.rule == .phrase && k?.wordsPerRepetition == 12 && k?.repetitions == 4, describe(k))
    check("Regel B: Gruppe aus 13 Wörtern liegt außerhalb der Regel", TranscriptGuard.loop(in: times(4, twelve + " dreizehn")) == nil)
    let m = TranscriptGuard.loop(in: times(5, "Das geht so, das geht so"))
    check("Regel B: Kommas unterbrechen die Wortgruppe nicht", m?.rule == .phrase && m?.wordsPerRepetition == 3 && m?.repetitions == 10, describe(m))
}

// MARK: Negativproben
do {
    let clean: [(String, String)] = [
        ("„Ja, ja, ja.“", "Ja, ja, ja."),
        ("„Sehr, sehr, sehr gut.“", "Sehr, sehr, sehr gut."),
        ("„Hallo. Hallo. Hallo.“", "Hallo. Hallo. Hallo."),
        ("„Nein, nein, nein, nein.“", "Nein, nein, nein, nein."),
        ("Aufzählung mit Zahlen", "Wir brauchen eins, zwei, drei, vier, fünf, sechs, sieben, acht Stühle."),
        ("Aufzählung mit wiederkehrendem Wort", "Erst die Äpfel, dann die Birnen, dann die Kirschen, dann die Pflaumen und dann die Nüsse."),
        ("Zählreim zweimal", "Eins, zwei, drei, eins, zwei, drei, und los."),
        ("Refrain zweimal", "Morgen kommt die Sonne wieder. Morgen kommt die Sonne wieder. Und dann gehen wir hinaus."),
        ("Gleicher Satzanfang", "Ich gehe heute einkaufen. Ich gehe heute schwimmen. Ich gehe heute früh schlafen."),
        ("Leerer Text", ""),
        ("Nur Satzzeichen", "... !!! ???"),
        ("Ein Wort", "Hallo")
    ]
    for (name, text) in clean {
        check("Sauber: \(name)", TranscriptGuard.findings(in: text).isEmpty, describe(TranscriptGuard.loop(in: text)))
    }
    check("Sauber: langer Fließtext mit \(prose.count) Zeichen (über 2.000)", prose.count > 2000 && TranscriptGuard.findings(in: prose).isEmpty,
          describe(TranscriptGuard.loop(in: prose)))
    check("Sauber: derselbe Fließtext in Großbuchstaben", TranscriptGuard.findings(in: prose.uppercased()).isEmpty)
}

// MARK: Befund
do {
    let text = intro + " " + times(122, sentence)
    let f = TranscriptGuard.loop(in: text)!
    check("Befund: schwerste Schleife zuerst, Regel A vor gleich großer Regel B", TranscriptGuard.findings(in: text).first == f && f.rule == .sentence)
    check("Befund: Kurzbefund nennt Regel, Anzahl und Wortzahl", f.summary == "Regel A, 122 Wiederholungen, je 5 Wörter", f.summary)
    let leaked = Set(TranscriptGuard.words(text)).intersection(TranscriptGuard.words(f.summary))
    check("Befund: Kurzbefund enthält kein Wort aus dem Text", leaked.isEmpty, leaked.sorted().joined(separator: " "))
    check("Befund: Text mit GROSS geschriebenen Abschnitten ergibt denselben Befund",
          TranscriptGuard.findings(in: text.uppercased()) == TranscriptGuard.findings(in: text))
    check("Befund: zweimal dieselbe Eingabe, zweimal dasselbe Ergebnis", TranscriptGuard.findings(in: text) == TranscriptGuard.findings(in: text))
    let mixed = "Bitte prüfe das. Bitte prüfe das. Bitte prüfe das. " + intro + " " + times(9, "und dann und wann")
    let all = TranscriptGuard.findings(in: mixed)
    check("Befund: kurze Dreifach-Wiederholung und große Schleife im selben Text, die große zuerst",
          all.first?.rule == .phrase && all.contains { $0.isShortTriple } && all.first?.isShortTriple == false, all.map(\.summary).joined(separator: " | "))
    let big = times(20000, "wort") + " " + prose
    let t0 = Date()
    let slow = TranscriptGuard.loop(in: big)
    let seconds = Date().timeIntervalSince(t0)
    check("Befund: 20.000 Wörter in unter 1 s", slow?.repetitions == 20000 && seconds < 1, String(format: "%.3f s", seconds))
}

// MARK: Urteil je Lauf
do {
    let triple = "Bitte prüfe das. Bitte prüfe das. Bitte prüfe das."
    let withTriple = intro + " " + triple + " " + outro
    let loop = intro + " " + times(122, sentence)
    let four = intro + " " + times(4, "Und als Randbemerkung.")
    func verdict(_ text: String, free: Bool, first: String? = nil) -> TranscriptGuard.LoopFinding? {
        TranscriptGuard.verdict(text: text, contextFree: free, firstPass: first)
    }
    check("Urteil mit Kontext: sauberer Text gilt", verdict(prose, free: false) == nil)
    check("Urteil mit Kontext: große Schleife verwirft", verdict(loop, free: false)?.repetitions == 122)
    check("Urteil mit Kontext: auch die kurze Dreifach-Wiederholung löst den Zweitlauf aus", verdict(withTriple, free: false)?.isShortTriple == true)
    check("Urteil ohne Kontext: sauberer Text gilt", verdict(prose, free: true) == nil && verdict(prose, free: true, first: loop) == nil)
    check("Urteil ohne Kontext: große Schleife verwirft, mit und ohne ersten Lauf",
          verdict(loop, free: true) != nil && verdict(loop, free: true, first: loop) != nil)
    check("Urteil ohne Kontext: 4-mal derselbe Satz verwirft, auch wenn beide Läufe gleich sind",
          verdict(four, free: true) != nil && verdict(four, free: true, first: four) != nil)
    check("Urteil ohne Kontext, einziger Lauf: kurze Dreifach-Wiederholung ist unbestätigt und verwirft",
          verdict(withTriple, free: true)?.isShortTriple == true && verdict(triple, free: true)?.isShortTriple == true)
    check("Urteil ohne Kontext, einziger Lauf: „Ja, ja, ja.“ und „Hallo. Hallo. Hallo.“ bleiben frei (ein Wort)",
          verdict("Ja, ja, ja.", free: true) == nil && verdict("Hallo. Hallo. Hallo.", free: true) == nil)
    check("Urteil im Zweitlauf: dieselbe kurze Dreifach-Wiederholung bei Wort für Wort gleichem Gesamttext gilt als gesprochen",
          verdict(withTriple, free: true, first: withTriple) == nil)
    check("Urteil im Zweitlauf: gleich heißt normalisiert gleich (Großschreibung, Satzzeichen und Zeilenumbrüche zählen nicht)",
          verdict(withTriple, free: true, first: withTriple.uppercased().replacingOccurrences(of: ". ", with: "!\n")) == nil)
    check("Urteil im Zweitlauf: weicht der übrige Text ab, verwirft die Dreifach-Wiederholung (Widerspruch der Läufe)",
          verdict(withTriple, free: true, first: "Wir treffen uns morgen am Bahnhof. " + triple + " Danach kaufen wir ein.")?.isShortTriple == true)
    check("Urteil im Zweitlauf: Liefertermin im ersten, Zahlung im zweiten Lauf, dieselbe Dreifach-Wiederholung -> verwirft, in beiden Richtungen",
          verdict("Die Zahlung ist am Montag. " + triple, free: true, first: "Der Liefertermin ist am Montag. " + triple)?.isShortTriple == true
          && verdict("Der Liefertermin ist am Montag. " + triple, free: true, first: "Die Zahlung ist am Montag. " + triple) != nil)
    check("Urteil im Zweitlauf: ein einziges abweichendes Wort genügt",
          verdict(withTriple, free: true, first: withTriple.replacingOccurrences(of: "morgen", with: "heute")) != nil)
    check("Urteil im Zweitlauf: Dreifach-Wiederholung, die im ersten Lauf fehlte, verwirft",
          verdict(withTriple, free: true, first: loop)?.isShortTriple == true && verdict(withTriple, free: true, first: prose) != nil)
    check("Urteil im Zweitlauf: erster Lauf mit großer Schleife und derselben Dreifach-Wiederholung, Zweitlauf nur noch diese -> verwirft (Texte verschieden)",
          verdict(withTriple, free: true, first: withTriple + " " + times(30, sentence))?.isShortTriple == true)
    check("Urteil im Zweitlauf: sauberer Zweitlauf gilt, egal was der erste Lauf ergab", verdict(prose, free: true, first: withTriple) == nil)
    let unitTriple = ["Bitte prüfe das", "Bitte prüfe das", "Bitte prüfe das"]
    check("Urteil mit Einheiten: Dreifach-Wiederholung nur in den Einheiten (Zeilen ohne Satzzeichen) löst den Zweitlauf aus und gilt erst bei gleichem Gesamttext",
          TranscriptGuard.verdict(text: unitTriple.joined(separator: " "), units: [unitTriple], contextFree: false, firstPass: nil)?.isShortTriple == true
          && TranscriptGuard.verdict(text: unitTriple.joined(separator: " "), units: [unitTriple], contextFree: true, firstPass: nil) != nil
          && TranscriptGuard.verdict(text: unitTriple.joined(separator: " "), units: [unitTriple], contextFree: true, firstPass: unitTriple.joined(separator: " ")) == nil
          && TranscriptGuard.verdict(text: unitTriple.joined(separator: " "), units: [unitTriple], contextFree: true, firstPass: "Und " + unitTriple.joined(separator: " ")) != nil)
    let long = "Bitte prüfe das noch einmal ganz genau bis morgen früh."
    check("Urteil ohne Kontext: Dreifach-Wiederholung über 40 Zeichen verwirft",
          TranscriptGuard.words(long).joined(separator: " ").count > 40 && verdict(times(3, long), free: true) != nil
          && verdict(times(3, long), free: true, first: times(3, long)) != nil)
    check("Urteil ohne Kontext: kurze Dreifach-Wiederholung neben großer Schleife verwirft",
          verdict(triple + " " + loop, free: true, first: triple + " " + loop)?.repetitions == 122)
    check("Schwellen wie festgelegt (A: 2 Wörter, 3-mal; B: 1 bis 12 Wörter, 4-mal, 8 Wörter; gesprochen: 3-mal, 40 Zeichen)",
          TranscriptGuard.minSentenceWords == 2 && TranscriptGuard.minSentenceRepetitions == 3 && TranscriptGuard.maxPhraseWords == 12
          && TranscriptGuard.minPhraseRepetitions == 4 && TranscriptGuard.minPhraseCoveredWords == 8 && TranscriptGuard.maxSpokenPhraseLength == 40)
}

print("schleifecheck: \(passed)/\(passed + failures)")
exit(failures == 0 ? 0 : 1)
