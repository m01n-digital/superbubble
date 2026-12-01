import Foundation

/// Eine Ersetzungsregel für die Nachbearbeitung von Transkripten.
struct ReplacementRule: Codable, Equatable {
    var original: String
    var with: String
}

/// Persisted Wörterbuch-Daten: optionaler Whisper-Prompt sowie Wort-Ersetzungen.
struct DictionaryData: Codable, Equatable {
    var prompt: String
    var replacements: [ReplacementRule]
}

/// Verwaltet das lokale Wörterbuch (`dictionary.json`) im Support-Ordner der App.
/// Erkennt externe Änderungen anhand von Änderungsdatum und Dateigröße automatisch.
final class DictionaryStore {
    let fileURL: URL
    private let supportDir: URL

    private(set) var prompt: String = ""
    private(set) var replacements: [ReplacementRule] = []
    private var compiledRules: [(regex: NSRegularExpression, rule: ReplacementRule)] = []
    private var lastModDate: Date?
    private var lastFileSize: NSNumber?

    var onChange: (() -> Void)?

    /// Testlauf mit eigenem `--daten`: Lesen und Schreiben nur innerhalb dieser Wurzel und nie über einen symbolischen Link.
    private let containmentRoot: URL?

    init(supportDir: URL, containmentRoot: URL? = nil) {
        self.supportDir = supportDir
        self.fileURL = supportDir.appendingPathComponent("dictionary.json")
        self.containmentRoot = containmentRoot
        load()
    }

    private var fileAllowed: Bool { containmentRoot.map { TestRunIsolation.isInsideWithoutLinks(fileURL, root: $0) } ?? true }

    struct LinkRefused: LocalizedError {
        var errorDescription: String? { L10n.t("Datei liegt hinter einem symbolischen Link (Testlauf)") }
    }

    /// Lädt die Datei neu, falls sie außerhalb der App erstellt, geändert oder gelöscht wurde.
    func reloadIfModified() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            if lastModDate != nil || lastFileSize != nil || !prompt.isEmpty || !replacements.isEmpty {
                load()
            }
            return
        }
        let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
        let mod = attrs?[.modificationDate] as? Date
        let size = attrs?[.size] as? NSNumber
        if mod != lastModDate || size != lastFileSize {
            load()
        }
    }

    func load() {
        let fm = FileManager.default
        guard fileAllowed, fm.fileExists(atPath: fileURL.path), let data = try? Data(contentsOf: fileURL) else {
            prompt = ""
            replacements = []
            compiledRules = []
            lastModDate = nil
            lastFileSize = nil
            return
        }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode(DictionaryData.self, from: data) {
            prompt = decoded.prompt
            replacements = DictionaryStore.cleanRules(decoded.replacements)
        } else if let legacy = try? decoder.decode([ReplacementRule].self, from: data) {
            prompt = ""
            replacements = DictionaryStore.cleanRules(legacy)
        } else {
            prompt = ""
            replacements = []
        }
        compileRules()
        updateFileMetadata()
    }

    /// Speichert Hinweis und Regeln. Erst schreiben, dann übernehmen: schlägt das Schreiben fehl, wird der Fehler geworfen und
    /// der bisherige (gespeicherte) Stand bleibt unverändert aktiv.
    func update(prompt: String, replacements: [ReplacementRule]) throws {
        let newPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let newRules = DictionaryStore.cleanRules(replacements)
        try write(DictionaryData(prompt: newPrompt, replacements: newRules))
        self.prompt = newPrompt
        self.replacements = newRules
        compileRules()
        onChange?()
    }

    /// Legt `dictionary.json` bei Bedarf leer an, damit die Datei im Finder gezeigt werden kann.
    func ensureFileExists() {
        guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do { try write(DictionaryData(prompt: prompt, replacements: replacements)) } catch {
            NSLog("Superbubble: Wörterbuch konnte nicht angelegt werden: \(error)")
        }
    }

    func currentPrompt() -> String {
        reloadIfModified()
        return prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Entfernt ein unnötiges äußeres `»…«`-Paar und wendet alle Wort-Ersetzungen an. Je Treffer wird einzeln entschieden,
    /// ob die Ersetzung GROSS geschrieben wird (siehe `shouldShout`), damit gebrüllte Abschnitte (`ShoutText`) GROSS bleiben.
    func apply(to input: String) -> String {
        reloadIfModified()
        var out = DictionaryStore.stripOuterGuillemets(input)
        // Schreibweise des Ursprungstextes je UTF-16-Einheit. Spätere Regeln sehen als Umfeld also, wie der Nachbar im
        // Diktat geschrieben war, nicht den Ersatztext einer früheren Regel. Die Kaskade der Ersetzungen bleibt unverändert.
        var marks = DictionaryStore.contextMarks(for: out)
        for item in compiledRules {
            // Entscheidungen immer am unveränderten Stand dieser Regel (`source`, `before`); geschrieben wird von hinten nach
            // vorn in eine Kopie, damit die Positionen der noch offenen Treffer gültig bleiben. Der Ersatztext wird wörtlich
            // eingesetzt (kein Regex-Template: `$0`, `\1` bleiben unverändert).
            let source = out as NSString
            let matches = item.regex.matches(in: out, options: [], range: NSRange(location: 0, length: source.length))
            guard !matches.isEmpty else { continue }
            let before = marks
            let result = NSMutableString(string: out)
            for m in matches.reversed() {
                let replacement = DictionaryStore.shouldShout(rule: item.rule, matched: source.substring(with: m.range), marks: before, match: m.range)
                    ? item.rule.with.uppercased(with: ShoutText.locale) : item.rule.with
                result.replaceCharacters(in: m.range, with: replacement)
                // Der Ersatz erbt die Schreibweise des ersetzten Bereichs (normal vor geschrien vor neutral). Satzenden und
                // Trenner im Ersatz (`Erledigt.`, `Passt!`) bleiben als solche erhalten.
                let covered = before[m.range.location ..< m.range.location + m.range.length]
                let summary: ContextMark = covered.contains(.normal) ? .normal : (covered.contains(.shouted) ? .shouted : .neutral)
                let replacementMarks = DictionaryStore.contextMarks(for: replacement).map { mark -> ContextMark in
                    switch mark {
                    case .sentenceEnd: return .sentenceEnd
                    case .separator: return .separator
                    case .neutral, .shouted, .normal: return summary
                    }
                }
                marks.replaceSubrange(m.range.location ..< m.range.location + m.range.length, with: replacementMarks)
            }
            out = result as String
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Schreibweise einer UTF-16-Einheit des Ursprungstextes für die Umfeld-Suche.
    enum ContextMark: UInt8 {
        case sentenceEnd   // `. ! ? …` und jeder Zeilenumbruch (auch U+2028/U+2029)
        case separator     // alles, was kein Wortbestandteil ist: Leerraum, Interpunktion, Symbole, Emoji
        case neutral       // Wort ohne Aussage (reine Zahl, einzelner Großbuchstabe) und Kombizeichen
        case shouted       // Wort ALL-CAPS mit mindestens 2 Buchstaben
        case normal        // Wort mit Kleinbuchstaben
    }

    private static let sentenceEndScalars: Set<Unicode.Scalar> = [".", "!", "?", "…", "\n", "\r", "\u{000B}", "\u{000C}", "\u{0085}", "\u{2028}", "\u{2029}"]

    /// Wortbestandteil exakt wie die Wortgrenze der Regeln (`[\p{L}\p{N}]`).
    private static func isWordScalar(_ u: Unicode.Scalar) -> Bool {
        switch u.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// Eine Markierung je UTF-16-Einheit (gleiche Länge wie `(text as NSString).length`: jeder Unicode-Skalar belegt genau
    /// `utf16.count` Einträge, auch bei Emoji, ZWJ und zerlegten Akzenten). Wörter sind Folgen von Buchstaben und Ziffern; ein
    /// Kombizeichen (`Mn`) innerhalb eines Worts gehört dazu, trägt aber nur `.neutral`, spiegelt also nie die Schreibweise des
    /// Worts zurück. Alles andere trennt (kein Selbst-Echo an Symbolen wie `🙂`, `/`, `_`).
    static func contextMarks(for text: String) -> [ContextMark] {
        var marks: [ContextMark] = []
        marks.reserveCapacity(text.utf16.count)
        var word = String.UnicodeScalarView()
        var parts: [(units: Int, isMark: Bool)] = []
        func flush() {
            guard !parts.isEmpty else { return }
            let p = caseProfile(String(word))
            let mark: ContextMark = p.hasLower ? .normal : (p.cased >= 2 ? .shouted : .neutral)
            for part in parts { marks.append(contentsOf: repeatElement(part.isMark ? ContextMark.neutral : mark, count: part.units)) }
            word = String.UnicodeScalarView(); parts = []
        }
        for u in text.unicodeScalars {
            let units = u.utf16.count
            if sentenceEndScalars.contains(u) {
                flush(); marks.append(contentsOf: repeatElement(.sentenceEnd, count: units))
            } else if isWordScalar(u) {
                word.append(u); parts.append((units, false))
            } else if u.properties.generalCategory == .nonspacingMark, !parts.isEmpty {
                word.append(u); parts.append((units, true))
            } else {
                flush(); marks.append(contentsOf: repeatElement(.separator, count: units))
            }
        }
        flush()
        return marks
    }

    /// true = diese Ersetzung GROSS schreiben (der Treffer ist gebrüllt). Voraussetzungen:
    /// - Ersatz ist kein mehrzeiliges Snippet (jeder Zeilentrenner zählt, auch `\r`, U+2028, U+2029),
    /// - der Treffer enthält keinen Kleinbuchstaben und mindestens 2 Buchstaben mit Groß-/Kleinschreibung (ein einzelnes `A`
    ///   am Satzanfang oder eine Zahl ist nie ein Schrei),
    /// - Kürzel-Schutz: ist `rule.original` selbst komplett GROSS (`MFG`, `DB`), zählt der Treffer nur im gebrüllten Umfeld
    ///   (`inShoutedContext`); ein normales `MFG` in einem normalen Satz bleibt sonst wie gespeichert.
    static func shouldShout(rule: ReplacementRule, matched: String, marks: [ContextMark], match: NSRange) -> Bool {
        guard !rule.with.contains(where: \.isNewline) else { return false }
        guard isShouted(matched) else { return false }
        return !isAllCaps(rule.original) || inShoutedContext(marks: marks, match: match)
    }

    /// Einstieg für Einzelaufrufe (Tests): Umfeld-Spur aus `text` selbst.
    static func shouldShout(rule: ReplacementRule, in text: NSString, match: NSRange) -> Bool {
        shouldShout(rule: rule, matched: text.substring(with: match), marks: contextMarks(for: text as String), match: match)
    }

    /// Buchstaben mit Groß-/Kleinschreibung und ob ein Kleinbuchstabe vorkommt (`ß` zählt als klein, `ShoutText` macht daraus `SS`).
    /// Zahlzeichen (auch römische wie `Ⅰ`, die Swift zugleich als Großbuchstabe führt) zählen nicht als Buchstabe.
    private static func caseProfile(_ s: String) -> (cased: Int, hasLower: Bool) {
        var cased = 0, lower = false
        for c in s where !c.isNumber && c.isLetter && (c.isUppercase || c.isLowercase) {
            cased += 1
            if c.isLowercase { lower = true }
        }
        return (cased, lower)
    }

    /// ALL-CAPS im Sinne eines Schreis: kein Kleinbuchstabe, mindestens 2 Buchstaben mit Groß-/Kleinschreibung.
    private static func isShouted(_ s: String) -> Bool {
        let p = caseProfile(s)
        return !p.hasLower && p.cased >= 2
    }

    /// Regel-Auslöser komplett großgeschrieben (Kürzel wie `MFG`): kein Kleinbuchstabe, mindestens ein Großbuchstabe.
    private static func isAllCaps(_ s: String) -> Bool {
        let p = caseProfile(s)
        return !p.hasLower && p.cased >= 1
    }

    /// Geschrienes Umfeld: links und rechts wird in `marks` im selben Satz (Ende bei `. ! ? …` oder Zeilenumbruch) das nächste
    /// aussagekräftige Wort gesucht. Übersprungen werden Leerraum, satzinterne Interpunktion und neutrale Wörter (reine Zahlen,
    /// einzelne Großbuchstaben). Ein Wort mit Kleinbuchstaben ist nicht geschrien, ein ALL-CAPS-Wort mit mindestens 2 Buchstaben
    /// ist geschrien. Vorhandene Nachbarn müssen alle geschrien sein, mindestens einer muss existieren.
    private static func inShoutedContext(marks: [ContextMark], match: NSRange) -> Bool {
        guard match.location >= 0, match.location + match.length <= marks.count else { return false }
        /// nil = kein aussagekräftiges Wort im Satz auf dieser Seite.
        func nearest<S: Sequence>(_ indices: S) -> Bool? where S.Element == Int {
            for i in indices {
                switch marks[i] {
                case .sentenceEnd: return nil
                case .separator, .neutral: continue
                case .shouted: return true
                case .normal: return false
                }
            }
            return nil
        }
        let known = [nearest(stride(from: match.location - 1, through: 0, by: -1)),
                     nearest(match.location + match.length ..< marks.count)].compactMap { $0 }
        return !known.isEmpty && known.allSatisfy { $0 }
    }

    /// Entfernt `»` am Anfang und `«` am Ende nur, wenn sonst keine Guillemets im Text stehen.
    static func stripOuterGuillemets(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.hasPrefix("»"), trimmed.hasSuffix("«") else {
            return trimmed
        }
        let inner = trimmed.dropFirst().dropLast()
        guard !inner.contains("»"), !inner.contains("«") else {
            return trimmed
        }
        return String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanRules(_ raw: [ReplacementRule]) -> [ReplacementRule] {
        raw.compactMap { rule in
            let orig = rule.original.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !orig.isEmpty else { return nil }
            let target = rule.with.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return ReplacementRule(original: orig, with: target)
        }
    }

    private func compileRules() {
        compiledRules = replacements.sorted { $0.original.count > $1.original.count }.compactMap { rule in
            let pattern = "(?<![\\p{L}\\p{N}])" + rule.original.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#) + "(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            return (regex: regex, rule: rule)
        }
    }

    private func write(_ payload: DictionaryData) throws {
        guard fileAllowed else { throw LinkRefused() }
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(payload).write(to: fileURL, options: .atomic)
        updateFileMetadata()
    }

    private func updateFileMetadata() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        lastModDate = attrs?[.modificationDate] as? Date
        lastFileSize = attrs?[.size] as? NSNumber
    }
}
