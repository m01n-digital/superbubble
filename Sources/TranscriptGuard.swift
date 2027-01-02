import Foundation

/// Schleifen-Wächter für erkannten Text. whisper.cpp kann bei langen Diktaten in eine Wiederholungsschleife kippen
/// (am 10.12.2026 gemessen: 122-mal derselbe Satz, der Rest der Aufnahme fehlte). Dieser Wächter erkennt solche Texte,
/// damit `WhisperService` die Aufnahme noch einmal ohne Fenster-Kontext rechnet und nie Schleifen-Text ausliefert.
///
/// Reine Funktionen ohne Zustand und ohne Seiteneffekte, nur Foundation. Groß-/Kleinschreibung und Satzzeichen zählen
/// nicht, der Wächter arbeitet deshalb gleich auf normalem Text und auf Text mit GROSS geschriebenen Schrei-Abschnitten.
///
/// Regel A (Satz): derselbe Satz aus mindestens 2 Wörtern steht mindestens 3-mal direkt hintereinander. Ein Satz endet
/// an einem Satzzeichen, am Zeilenende und an der Grenze einer Engine-Einheit (Segment). Auch eine ganze Einheit, die
/// sich 3-mal direkt wiederholt, zählt, egal wie lang sie ist und ob sie Satzzeichen enthält.
/// Regel B (Wortgruppe): dieselbe Gruppe aus 1 bis 12 Wörtern steht mindestens 4-mal direkt hintereinander und füllt
/// dabei mindestens 8 Wörter. Sie fängt Schleifen ohne Satzzeichen und Ein-Wort-Schleifen.
///
/// Geprüft wird zweierlei: der fortlaufende Text (Schleifen, die über Segmentgrenzen laufen) und die ursprünglichen
/// Einheiten der Engine (`units`: die Zeilen des Rohtexts und die Segment-Texte). Im fortlaufenden Text allein gäbe es
/// zwischen gleichen Segmentzeilen ohne Satzzeichen keine Satzgrenze, und Regel B endet bei 12 Wörtern.
/// Nicht betroffen: „Ja, ja, ja.“, „Sehr, sehr, sehr gut.“, „Hallo. Hallo. Hallo.“, Aufzählungen, Fließtext.
enum TranscriptGuard {
    enum Rule: String { case sentence = "A", phrase = "B" }

    struct LoopFinding: Equatable {
        let rule: Rule
        /// Die wiederholte Einheit, normalisiert (Kleinbuchstaben, ohne Satzzeichen, Wörter mit einem Leerzeichen getrennt).
        /// Diktatinhalt: nur für die Entscheidung im Speicher und für Prüfungen, nie für Protokolle (dafür `summary`).
        let phrase: String
        let repetitions: Int
        let wordsPerRepetition: Int

        var coveredWords: Int { repetitions * wordsPerRepetition }

        /// Kurzbefund ohne Diktatinhalt, geeignet für Protokolle.
        var summary: String { "Regel \(rule.rawValue), \(repetitions) Wiederholungen, je \(wordsPerRepetition) Wörter" }

        /// Kurze Dreifach-Wiederholung eines Satzes, wie sie jemand absichtlich spricht („Bitte prüfe das.“ dreimal).
        /// Eine echte Schleife läuft praktisch nie nach genau drei kurzen Sätzen aus.
        var isShortTriple: Bool {
            rule == .sentence && repetitions == TranscriptGuard.minSentenceRepetitions && phrase.count <= TranscriptGuard.maxSpokenPhraseLength
        }
    }

    static let minSentenceWords = 2
    static let minSentenceRepetitions = 3
    static let maxPhraseWords = 12
    static let minPhraseRepetitions = 4
    static let minPhraseCoveredWords = 8
    /// Längste Wiederholung (normalisierte Zeichen), die noch als absichtlich gesprochen gelten kann.
    static let maxSpokenPhraseLength = 40

    /// Wörter eines Textes: Kleinbuchstaben, nur Buchstaben und Ziffern. Satzzeichen innerhalb eines Wortes entfallen.
    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).compactMap { raw in
            let word = String(String.UnicodeScalarView(raw.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
            return word.isEmpty ? nil : word
        }
    }

    /// Sätze eines Textes als Wortlisten. Ein Satz endet an `.`, `!`, `?`, `…` oder am Zeilenende.
    static func sentences(_ text: String) -> [[String]] {
        text.split(whereSeparator: { ".!?…".contains($0) || $0.isNewline }).map { words(String($0)) }.filter { !$0.isEmpty }
    }

    /// Alle Wiederholungsschleifen eines Textes, die schwerste zuerst (meiste betroffene Wörter; bei Gleichstand Regel A,
    /// dann die kürzere Einheit). Leer = sauberer Text. Jeder Befund steht höchstens einmal in der Liste.
    ///
    /// `text`: der fortlaufende Text. `units`: die ursprünglichen Einheiten der Engine, je Quelle eine Folge (Zeilen des
    /// Rohtexts, Segment-Texte aus `verbose_json`). Die Folgen werden getrennt geprüft und nie aneinandergehängt.
    static func findings(in text: String, units: [[String]] = []) -> [LoopFinding] {
        var found: [LoopFinding] = []

        // Regel A: Folgen gleicher Sätze.
        func sentenceRuns(_ all: [[String]]) {
            var start = 0
            while start < all.count {
                var end = start + 1
                while end < all.count, all[end] == all[start] { end += 1 }
                if all[start].count >= minSentenceWords, end - start >= minSentenceRepetitions {
                    let finding = LoopFinding(rule: .sentence, phrase: all[start].joined(separator: " "), repetitions: end - start,
                                              wordsPerRepetition: all[start].count)
                    if !found.contains(finding) { found.append(finding) }
                }
                start = end
            }
        }
        sentenceRuns(sentences(text))
        for sequence in units {
            sentenceRuns(sequence.flatMap { sentences($0) })               // die Grenze einer Einheit ist eine Satzgrenze
            sentenceRuns(sequence.map { words($0) }.filter { !$0.isEmpty })   // ganze Einheiten, auch mit Satzzeichen darin
        }

        // Regel B: periodische Wortfolgen. Stimmen `matches` Wörter in Folge mit dem Wort `period` Stellen davor überein,
        // dann wiederholt sich dort eine Gruppe aus `period` Wörtern (matches + period) / period-mal.
        let w = words(text)
        for period in 1...maxPhraseWords where w.count >= period * minPhraseRepetitions {
            var matches = 0
            for i in period...w.count {
                if i < w.count, w[i] == w[i - period] { matches += 1; continue }
                let repetitions = (matches + period) / period
                if repetitions >= minPhraseRepetitions, repetitions * period >= minPhraseCoveredWords {
                    let first = i - matches - period
                    found.append(LoopFinding(rule: .phrase, phrase: w[first..<(first + period)].joined(separator: " "),
                                             repetitions: repetitions, wordsPerRepetition: period))
                }
                matches = 0
            }
        }

        return found.enumerated().sorted { a, b in
            if a.element.coveredWords != b.element.coveredWords { return a.element.coveredWords > b.element.coveredWords }
            if a.element.rule != b.element.rule { return a.element.rule == .sentence }
            if a.element.wordsPerRepetition != b.element.wordsPerRepetition { return a.element.wordsPerRepetition < b.element.wordsPerRepetition }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Die schwerste Wiederholungsschleife des Textes oder nil.
    static func loop(in text: String, units: [[String]] = []) -> LoopFinding? { findings(in: text, units: units).first }

    /// Urteil über den Text eines Transkriptionslaufs. nil = der Text gilt, sonst die Schleife, die ihn verwirft.
    /// `text` und `units` wie bei `findings`; `firstPass` ist der fortlaufende Text des ersten Laufs (nil = es gab keinen).
    ///
    /// - Erster Whisper-Lauf, mit oder ohne Fenster-Kontext (`firstPass == nil`): jede Schleife verwirft den Text, auch die kurze
    ///   Dreifach-Wiederholung. Ein einzelner Lauf kann nicht belegen, dass etwas so gesprochen wurde. Mit Fenster-Kontext
    ///   rechnet der Aufrufer dieselbe Aufnahme danach noch einmal ohne Kontext.
    /// - Zweitlauf ohne Fenster-Kontext (`firstPass != nil`) ist die letzte Instanz. Sein Text gilt, wenn er sauber ist.
    ///   Eine Wiederholung darf nur stehen bleiben, wenn beide Läufe Wort für Wort denselben Text ergeben (normalisiert wie
    ///   `words`) und darin nichts als kurze Dreifach-Wiederholungen stehen (`isShortTriple`): zwei verschieden gerechnete
    ///   Läufe hören dann genau dasselbe, also wurde es so gesprochen. Weicht irgendein Wort ab, widersprechen sich die
    ///   Läufe, und der Text wird verworfen.
    /// - Cohere rechnet ohne Wörterbuch-Hinweis und ohne Zweitlauf. Kurze Dreifach-Wiederholungen dürfen
    ///   im ersten Lauf gelten. Jede andere gefundene Schleife verwirft den Text weiterhin.
    static func verdict(text: String, units: [[String]] = [], contextFree: Bool, firstPass: String?,
                        cohere: Bool = false) -> LoopFinding? {
        let found = findings(in: text, units: units)
        guard contextFree else { return found.first }
        if !cohere {
            guard let firstPass, words(text) == words(firstPass) else { return found.first }
        }
        return found.first { !$0.isShortTriple }
    }
}
