import Foundation

/// LAB: Abschnittsweise Großschreibung beim Schreien. Nur die gebrüllten Abschnitte eines Diktats werden GROSS geschrieben.
///
/// Zeitachse: `AudioCapture` hält fest, wann die Wut-Hüllkurve (dieselbe wie für die Figur) über der Schrei-Schwelle lag.
/// Text: `whisper-server` (v1.9.5) liefert mit `response_format=verbose_json` Segmente, deren `start`/`end` auf die
/// Original-Zeitachse der Aufnahme gemappt sind, auch mit `--vad`. Die `words` je Segment sind Teil-Token in der durch VAD
/// verdichteten Zeit; sie werden je Segment um (Segment-Start − erster Token-Start) verschoben und zu Wörtern verbunden
/// (ein neues Wort beginnt mit einem Leerzeichen). Mit `verbose_json` bricht die Engine Segmente nach etwa 60 Zeichen an
/// Token-Grenzen um (am 27.11.2026 gemessen: `" …Autistin anger"` + `"annt kam."`); die App fordert daher `split_on_word`
/// an, und `joinSegments` hängt ein Segment ohne führendes Leerzeichen trotzdem nahtlos an (Wort- bzw. Satzzeichen-
/// Fortsetzung), ein über die Grenze getrenntes Wort bleibt eine Einheit. Ergeben die Token nicht exakt den Segment-Text, ist eine Token-Zeit
/// ungültig (Ende vor Anfang, rückläufige Reihenfolge) oder liegt eine verschobene Token-Zeit außerhalb des Segments,
/// wird das ganze Segment nach seiner Überdeckung entschieden. Ist die Antwort unerwartet aufgebaut,
/// gilt der normale Text (`nil` → Aufrufer nimmt den unveränderten Text) – nie Textverlust.
enum ShoutText {
    /// Ausgleich der Hüllkurven-Verzögerung (gemessen: Einsatz ~0,1 s später, Ende ~0,05 s später als die Stimme).
    static let leadPad = 0.25, tailPad = 0.10
    /// Ein Wort/Segment gilt als gebrüllt, wenn mindestens dieser Anteil seiner Dauer in einem Schrei-Fenster liegt.
    static let minOverlap = 0.5
    /// Zulässige Abweichung verschobener Token-Zeiten vom Segment-Zeitbereich (Sekunden).
    static let tokenSlack = 0.6
    static let locale = Locale(identifier: "de_DE")

    struct Composed {
        let text: String
        /// Anzahl GROSS geschriebener Wörter bzw. Segmente (Diagnose/Tests).
        let shoutedUnits: Int
        let totalUnits: Int
        /// "woerter" (Wortzeiten genutzt), "segmente" (nur Segmentzeiten) oder "gemischt".
        let mode: String
    }

    /// Bisheriger Weg aus dem Feld `text`: je Segment eine Zeile, daraus fortlaufender Text.
    static func plainText(_ text: String) -> String {
        joinSegments(text.split(whereSeparator: \.isNewline).map(String.init))
    }

    /// Segment-Texte zu fortlaufendem Text. whisper-server beginnt jedes neue Wort mit einem Leerzeichen (BPE-Token); beginnt
    /// ein Segment ohne Leerraum, setzt es das vorige Wort oder Satzzeichen fort (`" heute V"` + `"ormittag."`,
    /// `" du"` + `", was"`) und wird nahtlos angehängt. Sonst trennt genau ein Leerzeichen. Ränder ohne Leerraum am Anfang
    /// und Ende des Ergebnisses; reine Leerraum-Segmente zählen als Wortgrenze.
    static func joinSegments(_ parts: [String]) -> String {
        var out = "", boundary = false
        for p in parts {
            let t = p.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { boundary = boundary || !p.isEmpty; continue }
            if !out.isEmpty && (boundary || isSpace(p.first)) { out += " " }
            out += t
            boundary = isSpace(p.last)
        }
        return out
    }

    /// Leerraum im Sinne von `trimmingCharacters(in: .whitespaces)` (ohne Zeilenumbrüche); nil = kein Leerraum.
    private static func isSpace(_ c: Character?) -> Bool {
        c.map { $0.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains) } ?? false
    }

    /// Fenster um die Hüllkurven-Verzögerung erweitert, sortiert und zu disjunkten Fenstern vereinigt (überlappende und
    /// aneinandergrenzende verschmelzen), damit keine Zeitspanne doppelt zählt. Nicht endliche Fenster entfallen.
    static func padded(_ intervals: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        let widened = intervals.compactMap { iv -> ClosedRange<Double>? in
            guard iv.lowerBound.isFinite, iv.upperBound.isFinite else { return nil }
            return max(0, iv.lowerBound - leadPad)...(iv.upperBound + tailPad)
        }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for iv in widened {
            if let last = merged.last, iv.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, iv.upperBound)
            } else {
                merged.append(iv)
            }
        }
        return merged
    }

    /// Anteil von [a, b] in den Fenstern. Erwartet disjunkte Fenster (`padded`), jede Zeitspanne zählt einmal.
    static func overlapFraction(_ a: Double, _ b: Double, _ intervals: [ClosedRange<Double>]) -> Double {
        guard a.isFinite, b.isFinite else { return 0 }
        if b - a < 0.02 {
            let m = (a + b) / 2
            return intervals.contains { $0.contains(m) } ? 1 : 0
        }
        var covered = 0.0
        for iv in intervals { covered += max(0, min(b, iv.upperBound) - max(a, iv.lowerBound)) }
        return min(1, covered / (b - a))
    }

    private static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { let d = n.doubleValue; return d.isFinite ? d : nil }
        return nil
    }

    /// Text mit GROSS geschriebenen Schrei-Abschnitten aus einer `verbose_json`-Antwort; nil = nicht verwertbar.
    static func compose(json: [String: Any], shout rawIntervals: [ClosedRange<Double>]) -> Composed? {
        guard let fullText = json["text"] as? String,
              let segments = json["segments"] as? [[String: Any]], !segments.isEmpty else { return nil }
        let shout = padded(rawIntervals)
        // Eine Einheit ist ein Wort (aus Teil-Token) oder ein ganzes Segment. Trennt die Engine ein Wort an der Segmentgrenze,
        // wird das Fortsetzungsstück an die vorige Einheit gehängt (gemeinsame Zeitspanne), egal ob eine Seite nur
        // Segmentzeiten hat: so wird das ganze Wort einheitlich entschieden (nie „AUTistin“).
        struct Unit { var pieces: [(seg: Int, text: String)]; var a: Double; var b: Double }
        var units: [Unit] = [], plainParts: [String] = []
        var usedWords = 0, usedSegments = 0
        // Grenzzustand wie `joinSegments`: true = der bisherige Text endet ohne Leerraum (ein Wort ist offen).
        // Ein leeres Segment ändert ihn nicht, ein reines Leerraum-Segment setzt eine Wortgrenze.
        var open = false
        // Ein reines Satzzeichen-Stück („.“, „!“, „,“), das ein Wort fortsetzt, übernimmt dessen Entscheidung, verlängert aber
        // nicht seine Zeitspanne: whisper-server legt das Satzende-Token oft ans Segmentende, bis ~0,45 s in die folgende Pause
        // (gemessen 30.11.2026: „auf“ 4,37–4,42 s, „.“ 4,88 s) – sonst fiele ein gebrülltes letztes Wort unter die Wortschwelle.
        func add(_ seg: Int, _ piece: String, _ a: Double, _ b: Double, continues: Bool) {
            if continues, !units.isEmpty {
                units[units.count - 1].pieces.append((seg, piece))
                guard piece.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return }
                units[units.count - 1].a = min(units[units.count - 1].a, a)
                units[units.count - 1].b = max(units[units.count - 1].b, b)
            } else {
                units.append(Unit(pieces: [(seg, piece)], a: a, b: b))
            }
        }
        for (i, seg) in segments.enumerated() {
            guard let text = seg["text"] as? String, let s0 = num(seg["start"]), let s1 = num(seg["end"]), s1 >= s0 else { return nil }
            plainParts.append(text)
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                if !text.isEmpty { open = false; add(i, text, s0, s1, continues: false) }   // Leerraum bleibt erhalten
                continue
            }
            let joinsPrevious = open && !isSpace(text.first)
            open = !isSpace(text.last)
            // Wörter aus Teil-Token: nur, wenn sie exakt den Segment-Text ergeben und ihre Zeiten ins Segment passen.
            var shifted: [(String, Double, Double)]? = nil
            if let toks = seg["words"] as? [[String: Any]], !toks.isEmpty {
                var ok = true, joined = ""
                var raw: [(String, Double, Double)] = []
                for t in toks {
                    // Jede Token-Zeit endlich (num), Ende nicht vor dem Anfang, Anfänge nicht rückläufig.
                    guard let w = t["word"] as? String, let a = num(t["start"]), let b = num(t["end"]), b >= a,
                          a >= (raw.last?.1 ?? -Double.infinity) else { ok = false; break }
                    joined += w
                    raw.append((w, a, b))
                }
                if ok && joined == text, let first = raw.first {
                    let offset = s0 - first.1
                    // Jede verschobene Token-Zeit muss im Segment liegen (Toleranz 0,6 s), sonst Segment-Ebene.
                    let lo = s0 - tokenSlack, hi = s1 + tokenSlack
                    if raw.allSatisfy({ $0.1 + offset >= lo && $0.2 + offset <= hi }) {
                        shifted = raw.map { ($0.0, $0.1 + offset, $0.2 + offset) }
                    }
                }
            }
            if let toks = shifted {
                usedWords += 1
                for (k, (w, ra, rb)) in toks.enumerated() {
                    add(i, w, ra, rb, continues: k == 0 ? joinsPrevious : !isSpace(w.first))
                }
            } else {
                usedSegments += 1
                if joinsPrevious, let split = text.firstIndex(where: { isSpace($0) }) {
                    // Nur die Wortfortsetzung bis zum ersten Leerraum gehört zum vorigen Wort; der Rest ist eigenständig
                    // (sonst erbte ein ruhiges Folgewort die Großschreibung des geschrienen Wortes).
                    add(i, String(text[..<split]), s0, s1, continues: true)
                    add(i, String(text[split...]), s0, s1, continues: false)
                } else {
                    add(i, text, s0, s1, continues: joinsPrevious)
                }
            }
        }
        // Sicherung: ohne Großschreibung muss exakt der bisherige Text herauskommen, sonst nichts verändern.
        guard joinSegments(plainParts) == plainText(fullText) else { return nil }
        var outs = [String](repeating: "", count: segments.count)
        var shouted = 0
        for u in units {
            let loud = overlapFraction(u.a, u.b, shout) >= minOverlap
            if loud { shouted += 1 }
            for p in u.pieces { outs[p.seg] += loud ? p.text.uppercased(with: locale) : p.text }
        }
        let mode = usedSegments == 0 ? "woerter" : (usedWords == 0 ? "segmente" : "gemischt")
        return Composed(text: joinSegments(outs), shoutedUnits: shouted, totalUnits: units.count, mode: mode)
    }
}

/// LAB: Menü-Einstellung „Schreien GROSSSCHREIBEN“ (Standard an, wird gemerkt). Grafiktest-Instanzen schreiben nie.
struct ShoutUppercaseSetting {
    static let key = "shoutUppercase"
    let defaults: UserDefaults
    let restricted: Bool

    var isEnabled: Bool { defaults.object(forKey: ShoutUppercaseSetting.key) as? Bool ?? true }

    /// false = nicht gespeichert (gesperrte Grafiktest-Instanz).
    @discardableResult
    func set(_ enabled: Bool) -> Bool {
        guard !restricted else { return false }
        defaults.set(enabled, forKey: ShoutUppercaseSetting.key)
        return true
    }
}
