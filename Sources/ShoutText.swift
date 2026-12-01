import Foundation

/// LAB: Abschnittsweise Großschreibung beim Schreien. Nur die gebrüllten Abschnitte eines Diktats werden GROSS geschrieben.
///
/// Zeitachse: `AudioCapture` hält fest, wann die Wut-Hüllkurve (dieselbe wie für die Figur) über der Schrei-Schwelle lag.
/// Text: `whisper-server` (v1.9.5) liefert mit `response_format=verbose_json` Segmente, deren `start`/`end` auf die
/// Original-Zeitachse der Aufnahme gemappt sind, auch mit `--vad`. Die `words` je Segment sind Teil-Token. Mit VAD werden
/// ihre Zeiten je Silero-Block zurückgerechnet; ohne VAD gelten sie direkt. Ein neues Wort beginnt mit einem Leerzeichen.
/// Mit `verbose_json` bricht die Engine Segmente nach etwa 60 Zeichen an
/// Token-Grenzen um (am 27.11.2026 gemessen: `" …Autistin anger"` + `"annt kam."`); die App fordert daher `split_on_word`
/// an, und `joinSegments` hängt ein Segment ohne führendes Leerzeichen trotzdem nahtlos an (Wort- bzw. Satzzeichen-
/// Fortsetzung), ein über die Grenze getrenntes Wort bleibt eine Einheit. Ergeben die Token nicht exakt den Segment-Text, ist eine Token-Zeit
/// ungültig (Ende vor Anfang, rückläufige Reihenfolge) oder liegt eine verschobene Token-Zeit außerhalb des Segments,
/// wird das ganze Segment nach seiner Überdeckung entschieden. Bei gültigen Wortzeiten zählt nur der hörbare Anteil,
/// weil Whisper Wortgrenzen auch in die Stille vor oder nach dem Wort setzen kann. Ist die Antwort unerwartet aufgebaut,
/// gilt der normale Text (`nil` → Aufrufer nimmt den unveränderten Text) – nie Textverlust.
enum ShoutText {
    /// Ausgleich der Hüllkurven-Verzögerung (gemessen: Einsatz ~0,1 s später, Ende ~0,05 s später als die Stimme).
    static let leadPad = 0.25, tailPad = 0.10
    /// Ein Wort/Segment gilt als gebrüllt, wenn mindestens dieser Anteil seiner Dauer in einem Schrei-Fenster liegt.
    static let minOverlap = 0.5
    /// Zulässige Abweichung verschobener Token-Zeiten vom Segment-Zeitbereich (Sekunden).
    static let tokenSlack = 0.6
    static let locale = Locale(identifier: "de_DE")

    struct VADSpan {
        let original: ClosedRange<Double>
        let processed: ClosedRange<Double>
    }

    enum Timeline {
        case original
        case silero([VADSpan])
        case unavailable

        func originalTime(_ time: Double) -> Double? {
            switch self {
            case .original:
                return time
            case .unavailable:
                return nil
            case .silero(let spans):
                guard let last = spans.last, time <= last.processed.upperBound + tokenSlack else { return nil }
                var lo = 0, hi = spans.count
                while lo < hi {
                    let mid = lo + (hi - lo) / 2
                    if spans[mid].processed.lowerBound <= time { lo = mid + 1 } else { hi = mid }
                }
                let i = max(0, lo - 1)
                let span = spans[i]
                if time <= span.processed.upperBound {
                    let length = span.processed.upperBound - span.processed.lowerBound
                    guard length > 0 else { return span.original.lowerBound }
                    let fraction = max(0, time - span.processed.lowerBound) / length
                    return span.original.lowerBound + fraction * (span.original.upperBound - span.original.lowerBound)
                }
                guard i + 1 < spans.count else { return span.original.upperBound }
                // whisper.cpp v1.9.5 kopiert nach einem Block den Audioüberhang (-vo) und fügt dann 100 ms Nullen ein.
                // Überhang auf den Beginn des nächsten Blocks begrenzen, damit doppelt kopierte Samples die Zeit nicht umkehren.
                let next = spans[i + 1]
                let silenceStart = max(span.processed.upperBound, next.processed.lowerBound - 0.10)
                let copiedEnd = min(next.original.lowerBound, span.original.upperBound + silenceStart - span.processed.upperBound)
                if time <= silenceStart { return min(copiedEnd, span.original.upperBound + time - span.processed.upperBound) }
                return time < (silenceStart + next.processed.lowerBound) / 2 ? copiedEnd : next.original.lowerBound
            }
        }
    }

    /// Überdeckung auf der Originalaufnahme in 10-ms-RMS-Fenstern. Ruhe in einem Wortintervall erhält keine Stimme.
    private struct Activity {
        private static let frameSeconds = 0.01
        private static let halfFrame = frameSeconds / 2
        private static let searchPadding = 0.30
        private let voiced: [Bool]

        init?(wav: Data) {
            guard let voiced = wav.withUnsafeBytes({ (bytes: UnsafeRawBufferPointer) -> [Bool]? in
                func u16(_ i: Int) -> Int { Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt16.self))) }
                func u32(_ i: Int) -> Int { Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
                guard bytes.count >= 12, u32(0) == 0x46464952, u32(8) == 0x45564157 else { return nil }  // RIFF, WAVE
                var offset = 12, pcm16kMono = false
                while offset + 8 <= bytes.count {
                    let chunk = u32(offset), size = u32(offset + 4), start = offset + 8
                    guard size <= bytes.count - start else { return nil }
                    if chunk == 0x20746d66, size >= 16 {  // fmt
                        pcm16kMono = u16(start) == 1 && u16(start + 2) == 1 && u32(start + 4) == 16000 && u16(start + 14) == 16
                    } else if chunk == 0x61746164, pcm16kMono, size >= 2 {  // data
                        return stride(from: start, to: start + size - 1, by: 320).map { frameStart in
                            let frameEnd = min(frameStart + 320, start + size)
                            var sum: Int64 = 0
                            for i in stride(from: frameStart, to: frameEnd - 1, by: 2) {
                                let sample = Int64(Int16(bitPattern: UInt16(u16(i))))
                                sum += sample * sample
                            }
                            // 1 % RMS (−40 dBFS), unabhängig von der Schwelle für Schreien.
                            return sum >= Int64((frameEnd - frameStart) / 2) * 107374
                        }
                    }
                    offset = start + size + size % 2
                }
                return nil
            }) else { return nil }
            self.voiced = voiced
        }

        func overlap(_ a: Double, _ b: Double, previousEnd: Double, nextStart: Double,
                     shout: [ClosedRange<Double>]) -> Double? {
            let frame = Self.frameSeconds, half = Self.halfFrame
            func index(_ time: Double) -> Int { Int(min(Double(voiced.count), max(0, time / frame))) }
            func time(_ i: Int) -> Double { (Double(i) + 0.5) * frame }
            func loud(_ t: Double) -> Bool { shout.contains { $0.contains(t) } }
            let start = index(a), end = index(b + frame)
            var spoken = 0, shouted = 0
            for i in start..<end where voiced[i] && time(i) <= b + half {
                spoken += 1
                if loud(time(i)) { shouted += 1 }
            }
            if spoken > 0 { return Double(shouted) / Double(spoken) }

            // Ein komplett in Stille erkanntes Wort an die nächste hörbare Stelle binden, sofern kein Nachbar sie belegt.
            let candidates = index(a - Self.searchPadding)..<index(b + Self.searchPadding + frame)
            func distance(_ t: Double) -> Double { max(a - t, t - b, 0) }
            var nearest: Double?
            for i in candidates where voiced[i] {
                let t = time(i)
                if distance(t) < (nearest.map(distance) ?? Self.searchPadding) { nearest = t }
            }
            guard let t = nearest, t > previousEnd, t <= nextStart + half else { return nil }
            return loud(t) ? 1 : 0
        }
    }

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
    static func compose(json: [String: Any], shout rawIntervals: [ClosedRange<Double>],
                        timeline: Timeline = .original, wav: Data? = nil) -> Composed? {
        guard let fullText = json["text"] as? String,
              let segments = json["segments"] as? [[String: Any]], !segments.isEmpty else { return nil }
        let shout = padded(rawIntervals)
        // Eine Einheit ist ein Wort (aus Teil-Token) oder ein ganzes Segment. Trennt die Engine ein Wort an der Segmentgrenze,
        // wird das Fortsetzungsstück an die vorige Einheit gehängt (gemeinsame Zeitspanne), egal ob eine Seite nur
        // Segmentzeiten hat: so wird das ganze Wort einheitlich entschieden (nie „AUTistin“).
        struct Unit { var pieces: [(seg: Int, text: String)]; var a: Double; var b: Double; var wordTimed: Bool }
        var units: [Unit] = [], plainParts: [String] = []
        var usedWords = 0, usedSegments = 0
        // Grenzzustand wie `joinSegments`: true = der bisherige Text endet ohne Leerraum (ein Wort ist offen).
        // Ein leeres Segment ändert ihn nicht, ein reines Leerraum-Segment setzt eine Wortgrenze.
        var open = false
        // Ein reines Satzzeichen-Stück („.“, „!“, „,“), das ein Wort fortsetzt, übernimmt dessen Entscheidung, verlängert aber
        // nicht seine Zeitspanne: whisper-server legt das Satzende-Token oft ans Segmentende, bis ~0,45 s in die folgende Pause
        // (gemessen 30.11.2026: „auf“ 4,37–4,42 s, „.“ 4,88 s) – sonst fiele ein gebrülltes letztes Wort unter die Wortschwelle.
        func add(_ seg: Int, _ piece: String, _ a: Double, _ b: Double, continues: Bool, wordTimed: Bool = false) {
            if continues, !units.isEmpty {
                units[units.count - 1].pieces.append((seg, piece))
                guard piece.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return }
                units[units.count - 1].a = min(units[units.count - 1].a, a)
                units[units.count - 1].b = max(units[units.count - 1].b, b)
                units[units.count - 1].wordTimed = units[units.count - 1].wordTimed && wordTimed
            } else {
                units.append(Unit(pieces: [(seg, piece)], a: a, b: b, wordTimed: wordTimed))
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
            var wordTimes: [(String, Double, Double)] = []
            if let toks = seg["words"] as? [[String: Any]], !toks.isEmpty {
                var joined = "", lastStart = -Double.infinity
                for t in toks {
                    guard let w = t["word"] as? String, let a = num(t["start"]), let b = num(t["end"]), b >= a,
                          a >= 0, a >= lastStart, let originalA = timeline.originalTime(a), let originalB = timeline.originalTime(b),
                          originalA >= s0 - tokenSlack, originalB <= s1 + tokenSlack else { break }
                    joined += w
                    lastStart = a
                    wordTimes.append((w, originalA, originalB))
                }
                if wordTimes.count != toks.count || joined != text { wordTimes.removeAll() }
            }
            if !wordTimes.isEmpty {
                usedWords += 1
                for (k, (w, ra, rb)) in wordTimes.enumerated() {
                    add(i, w, ra, rb, continues: k == 0 ? joinsPrevious : !isSpace(w.first), wordTimed: true)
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
        let activity = shout.isEmpty ? nil : wav.flatMap(Activity.init(wav:))
        var outs = [String](repeating: "", count: segments.count)
        var shouted = 0
        for (i, u) in units.enumerated() {
            let acousticOverlap = u.wordTimed ? activity?.overlap(u.a, u.b,
                previousEnd: i > 0 ? units[i - 1].b : -.infinity,
                nextStart: i + 1 < units.count ? units[i + 1].a : .infinity, shout: shout) : nil
            let loud = (acousticOverlap ?? overlapFraction(u.a, u.b, shout)) >= minOverlap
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
