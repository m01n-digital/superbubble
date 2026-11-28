import Foundation

// Mehrsprachigkeit: App-Oberfläche (Deutsch/Englisch, leicht erweiterbar) und Diktier-Sprache (Whisper).
// Nur Foundation: diese Datei wird auch in die kompilierten Prüfwerkzeuge (tools/*) gelinkt.
//
// Schlüssel = deutscher Text (Entwicklungssprache, `CFBundleDevelopmentRegion` = de). Fehlt eine Übersetzung oder liegt
// gar kein `.lproj` vor (Prüfwerkzeug ohne App-Bundle), erscheint der deutsche Text. `build.sh` bricht ab, wenn
// `de.lproj` und `en.lproj` nicht exakt denselben Schlüsselbestand haben; `tools/fixcheck menu` prüft zusätzlich, dass
// jeder `L10n.t`/`L10n.f`-Schlüssel im Code in beiden Tabellen steht.

/// Sprache der App-Oberfläche. `auto` folgt der Systemsprache (beginnt die erste bevorzugte Sprache mit „de“ -> Deutsch, sonst Englisch).
enum AppLanguage: String, CaseIterable {
    case auto, de, en

    /// Eintrag im Auswahlmenü. Sprachnamen stehen in ihrer eigenen Sprache (wie in den Systemeinstellungen).
    var menuTitle: String {
        switch self {
        case .auto: return L10n.t("Automatisch (Systemsprache)")
        case .de: return "Deutsch"
        case .en: return "English"
        }
    }

    /// Tatsächlich angezeigte Sprache (`de` oder `en`).
    func resolved(preferredLanguages: [String]) -> L10n.Language {
        switch self {
        case .de: return .de
        case .en: return .en
        case .auto:
            guard let first = preferredLanguages.first?.lowercased() else { return .en }
            return first.hasPrefix("de") ? .de : .en
        }
    }
}

/// Gespeicherte App-Sprache (`appLanguage`). Unbekannte Werte -> `auto`. `restricted` (Grafiktest): liest nie, schreibt nie.
struct AppLanguageSetting {
    static let key = "appLanguage"
    let defaults: UserDefaults
    let restricted: Bool

    var stored: AppLanguage {
        guard !restricted, let raw = defaults.string(forKey: AppLanguageSetting.key) else { return .auto }
        return AppLanguage(rawValue: raw) ?? .auto
    }

    @discardableResult
    func set(_ l: AppLanguage) -> Bool {
        guard !restricted else { return false }
        defaults.set(l.rawValue, forKey: AppLanguageSetting.key)
        return true
    }
}

/// Sprache, in der Whisper diktiert wird. Der Code geht 1:1 als `language` an whisper-server (`auto` = automatisch erkennen).
enum DictationLanguage: String, CaseIterable {
    case auto, de, en, fr, es, it, nl, pl, pt, tr, uk, ja

    /// Neutraler Wert an genau einer Stelle: gesperrte Test-Instanzen (deterministisch) und Rückfall der Quellen.
    /// Ab Werk (nichts gespeichert) gilt die Systemsprache, siehe `systemDefault` (Produktentscheidung „Weg C“, 27.11.2026).
    static let standard: DictationLanguage = .auto

    /// Bis zu dieser Aufnahmelänge (Sekunden, exklusiv) erkennt Whisper die Sprache bei „Automatisch“ unzuverlässig
    /// (ein kurzes „Ja“ wurde als Englisch erkannt und zu „Yeah.“). Kürzere Aufnahmen nehmen dann die Systemsprache.
    static let shortAutoFallbackMaxSeconds: Double = 2.0

    /// Diktier-Sprache zur ersten bevorzugten Systemsprache (`de-DE` -> `.de`, `pt-BR` -> `.pt`); nicht unterstützt
    /// oder keine Angabe -> `.auto`.
    static func systemDefault(preferredLanguages: [String] = Locale.preferredLanguages) -> DictationLanguage {
        guard let first = preferredLanguages.first,
              let base = first.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased(),
              let l = DictationLanguage(rawValue: base), l != .auto else { return .auto }
        return l
    }

    /// Sprache, die eine Transkription tatsächlich bekommt: feste Wahl unverändert; bei „Automatisch“ und einer
    /// Aufnahme kürzer als `shortAutoFallbackMaxSeconds` die Systemsprache (Kurzdiktat-Schutz), sonst `.auto`.
    static func effectiveForInference(selected: DictationLanguage, audioSeconds: Double,
                                      preferredLanguages: [String] = Locale.preferredLanguages) -> DictationLanguage {
        guard selected == .auto else { return selected }
        if audioSeconds.isFinite && audioSeconds >= 0 && audioSeconds < shortAutoFallbackMaxSeconds {
            return systemDefault(preferredLanguages: preferredLanguages)
        }
        return .auto
    }

    /// Reihenfolge im Auswahlmenü: Automatisch, Deutsch, Englisch, Trennlinie, weitere Sprachen.
    static let primary: [DictationLanguage] = [.auto, .de, .en]
    static let more: [DictationLanguage] = [.fr, .es, .it, .nl, .pl, .pt, .tr, .uk, .ja]

    /// Wert für whisper-server (`-l` beim Start und Formularfeld `language` je Anfrage).
    var whisperCode: String { rawValue }

    var menuTitle: String {
        switch self {
        case .auto: return L10n.t("Automatisch erkennen")
        case .de: return L10n.t("Deutsch")
        case .en: return L10n.t("Englisch")
        case .fr: return L10n.t("Französisch")
        case .es: return L10n.t("Spanisch")
        case .it: return L10n.t("Italienisch")
        case .nl: return L10n.t("Niederländisch")
        case .pl: return L10n.t("Polnisch")
        case .pt: return L10n.t("Portugiesisch")
        case .tr: return L10n.t("Türkisch")
        case .uk: return L10n.t("Ukrainisch")
        case .ja: return L10n.t("Japanisch")
        }
    }

    static func parse(_ raw: String?) -> DictationLanguage? {
        guard let r = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !r.isEmpty else { return nil }
        return DictationLanguage(rawValue: r)
    }
}

/// Gespeicherte Diktier-Sprache (`dictationLanguage`). Nicht gesetzt oder unbekannt -> Systemsprache (`systemDefault`);
/// ausdrücklich gespeichert (auch „Automatisch“) -> genau diese. `restricted`: liest nie, schreibt nie, immer `.standard`.
struct DictationLanguageSetting {
    static let key = "dictationLanguage"
    let defaults: UserDefaults
    let restricted: Bool
    /// Bevorzugte Systemsprachen (austauschbar für Prüfungen).
    var preferredLanguages: () -> [String] = { Locale.preferredLanguages }

    var stored: DictationLanguage {
        guard !restricted else { return .standard }
        return DictationLanguage.parse(defaults.string(forKey: DictationLanguageSetting.key))
            ?? DictationLanguage.systemDefault(preferredLanguages: preferredLanguages())
    }

    @discardableResult
    func set(_ l: DictationLanguage) -> Bool {
        guard !restricted else { return false }
        defaults.set(l.rawValue, forKey: DictationLanguageSetting.key)
        return true
    }
}

/// Übersetzungstabellen und aktuelle Oberflächensprache.
///
/// Threadsicher: `L10n.t`/`L10n.f`/`L10n.display` werden auch von Hintergrund-Threads gerufen (URLSession-Rückrufe der
/// Sprach-Engine, Prüfsummen-Queue des Modell-Downloads), während der Hauptthread die Sprache umschaltet. Der gesamte Zustand
/// (Auswahl, Systemsprachen-Quelle, Ressourcen-Ordner, geladene Tabellen, Muster) liegt hinter einem Lock; jede Übersetzung
/// holt sich EINEN Schnappschuss (Sprache + Tabelle), sodass Formatstring und Gebietsschema immer aus derselben Wahl stammen.
/// Geladene Tabellen sind unveränderliche Wörterbücher (nach dem Laden nie mehr verändert, nur ersetzt).
enum L10n {
    enum Language: String, CaseIterable { case de, en }

    private struct State {
        var selection: AppLanguage = .auto
        var preferredLanguages: () -> [String] = { Locale.preferredLanguages }
        var root: URL?
        var tables: [Language: [String: String]] = [:]
        var patterns: [Pattern]?
        var reverse: [String: String]?
    }
    private static let lock = NSLock()
    private static var state = State()

    @inline(__always) private static func locked<T>(_ body: (inout State) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&state)
    }

    /// Nur Prüfwerkzeuge ohne App-Bundle: Ordner, der `de.lproj/` und `en.lproj/` enthält (z. B. `Resources/`).
    static var resourcesRootOverride: URL? {
        get { locked { $0.root } }
        set { locked { $0.root = newValue; $0.tables.removeAll(); $0.patterns = nil; $0.reverse = nil } }
    }
    /// Systemsprachen für `auto` (für Prüfungen ersetzbar).
    static var preferredLanguages: () -> [String] {
        get { locked { $0.preferredLanguages } }
        set { locked { $0.preferredLanguages = newValue } }
    }

    /// Gewählte Einstellung (auto/de/en) und die daraus folgende Anzeigesprache.
    static var selection: AppLanguage { locked { $0.selection } }
    static var current: Language { locked { resolved($0) } }

    private static func resolved(_ s: State) -> Language { s.selection.resolved(preferredLanguages: s.preferredLanguages()) }

    /// Setzt die Oberflächensprache. Rückgabe true, wenn sich die angezeigte Sprache oder die Auswahl geändert hat.
    @discardableResult
    static func select(_ l: AppLanguage) -> Bool {
        locked { st in
            let before = (st.selection, resolved(st))
            st.selection = l
            return before.0 != st.selection || before.1 != resolved(st)
        }
    }

    /// Pfad der Tabelle einer Sprache: Override-Ordner oder `<Bundle>/Contents/Resources/<lang>.lproj/Localizable.strings`.
    static func tableURL(_ lang: Language, file: String = "Localizable") -> URL? {
        tableURL(lang, file: file, root: resourcesRootOverride)
    }

    private static func tableURL(_ lang: Language, file: String, root: URL?) -> URL? {
        guard let url = (root ?? Bundle.main.resourceURL)?.appendingPathComponent("\(lang.rawValue).lproj/\(file).strings"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Liest eine `.strings`-Datei (Property-List-Format) als Wörterbuch; nicht lesbar -> leer.
    static func load(_ url: URL?) -> [String: String] {
        guard let url = url, let d = NSDictionary(contentsOf: url) as? [String: String] else { return [:] }
        return d
    }

    /// Tabelle aus dem Cache; beim ersten Zugriff unter dem Lock geladen.
    private static func table(_ lang: Language, _ st: inout State) -> [String: String] {
        if let t = st.tables[lang] { return t }
        let t = load(tableURL(lang, file: "Localizable", root: st.root))
        st.tables[lang] = t
        return t
    }

    static func table(_ lang: Language) -> [String: String] { locked { table(lang, &$0) } }

    /// Konsistenter Schnappschuss: Anzeigesprache und ihre Tabelle aus derselben Auswahl.
    private static func snapshot() -> (Language, [String: String]) {
        locked { st in let l = resolved(st); return (l, table(l, &st)) }
    }

    /// Übersetzung von `key` (deutscher Text) in die aktuelle Sprache; fehlt sie, der deutsche Text.
    static func t(_ key: String) -> String { snapshot().1[key] ?? key }

    static func t(_ key: String, in lang: Language) -> String { table(lang)[key] ?? key }

    /// Formatierte Übersetzung (`%@`, `%d`, `%.1f` …). Formatstring und Zahlenschreibweise aus derselben Sprachwahl.
    static func f(_ key: String, _ args: CVarArg...) -> String {
        let (lang, tab) = snapshot()
        return String(format: tab[key] ?? key, locale: locale(lang), arguments: args)
    }

    /// Gebietsschema der Anzeigesprache (Datumsangaben, Zahlen).
    static var locale: Locale { locale(current) }
    static func locale(_ l: Language) -> Locale { Locale(identifier: l == .de ? "de_DE" : "en_US") }

    // MARK: Darstellungs-Übersetzung gespeicherter eigener Meldungen

    /// Ein eigener Meldungstext mit Platzhaltern, als Muster in beiden Sprachen.
    fileprivate struct Pattern {
        let key: String
        let specs: [String]
        let regex: [(Language, NSRegularExpression)]
        let literalLength: Int
    }

    private static let specRegex = try! NSRegularExpression(pattern: "%(?:\\.\\d+)?[@df]|%%")

    /// Zahlen-Schreibweise einer Sprache, wie `String(format:locale:)` sie erzeugt: Tausendertrennzeichen (dazu geschützte
    /// Leerzeichen U+00A0/U+202F, die manche Gebietsschemata nutzen) und Dezimalzeichen.
    private static func numberMarks(_ l: Language) -> (group: String, decimal: String) {
        l == .de ? (".\u{00A0}\u{202F}", ",") : (",\u{00A0}\u{202F}", ".")
    }

    /// Zahl im Format der Ausgangssprache -> Wert (Gruppierung entfernt, Dezimalzeichen vereinheitlicht).
    fileprivate static func parseNumber(_ raw: String, _ l: Language) -> Double? {
        let marks = numberMarks(l)
        var s = raw.filter { !marks.group.contains($0) }
        if marks.decimal != "." { s = s.replacingOccurrences(of: marks.decimal, with: ".") }
        return Double(s)
    }

    private static func makePattern(_ format: String, _ lang: Language) -> (NSRegularExpression, [String], Int)? {
        let marks = numberMarks(lang)
        let g = "[" + NSRegularExpression.escapedPattern(for: marks.group) + "]"
        let dec = NSRegularExpression.escapedPattern(for: marks.decimal)
        let integer = "(?:\\d{1,3}(?:\(g)\\d{3})+|\\d+)"   // gruppiert (1.240 / 1,240) oder ungruppiert (18974)
        var pattern = "^", specs: [String] = [], literal = 0, last = format.startIndex
        let ns = format as NSString
        for m in specRegex.matches(in: format, range: NSRange(location: 0, length: ns.length)) {
            let r = Range(m.range, in: format)!
            let lit = String(format[last..<r.lowerBound])
            pattern += NSRegularExpression.escapedPattern(for: lit); literal += lit.count
            let spec = String(format[r])
            switch spec {
            case "%%": pattern += "%"; literal += 1
            case "%@": pattern += "(.+?)"; specs.append(spec)
            case "%d": pattern += "(-?" + integer + ")"; specs.append(spec)
            default: pattern += "(-?" + integer + "(?:" + dec + "\\d+)?)"; specs.append(spec)
            }
            last = r.upperBound
        }
        guard !specs.isEmpty else { return nil }
        let tail = String(format[last...])
        pattern += NSRegularExpression.escapedPattern(for: tail) + "$"
        literal += tail.count
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        return (re, specs, literal)
    }

    /// Muster und Rückwärts-Zuordnung (Text in DE oder EN -> deutscher Schlüssel), einmalig unter dem Lock gebaut.
    private static func index() -> (reverse: [String: String], patterns: [Pattern], lang: Language, table: [String: String]) {
        locked { st in
            let de = table(.de, &st), en = table(.en, &st)
            if st.reverse == nil || st.patterns == nil {
                var rev: [String: String] = [:]
                var pats: [Pattern] = []
                // Bekannte Alttexte früherer Versionen (nur noch in gespeicherten Dateien, z. B. history.json) zuordnen.
                for (old, _) in legacyTexts { rev[old] = old }
                for (old, enText) in legacyTexts { rev[enText] = rev[enText] ?? old }
                for key in de.keys where !key.contains("%") {
                    rev[key] = key
                    if let v = en[key] { rev[v] = rev[v] ?? key }
                }
                for key in de.keys where key.contains("%") {
                    var list: [(Language, NSRegularExpression)] = []
                    var specs: [String] = [], lit = 0
                    if let (re, sp, l) = makePattern(key, .de) { list.append((.de, re)); specs = sp; lit = l }
                    if let v = en[key], let (re, sp, l) = makePattern(v, .en), sp == specs { list.append((.en, re)); lit = max(lit, l) }
                    if !list.isEmpty { pats.append(Pattern(key: key, specs: specs, regex: list, literalLength: lit)) }
                }
                // Spezifischere Muster (mehr fester Text) zuerst, damit z. B. „Fehler: %@“ nicht alles verschluckt.
                pats.sort { $0.literalLength > $1.literalLength }
                st.reverse = rev
                st.patterns = pats
            }
            let l = resolved(st)
            return (st.reverse!, st.patterns!, l, table(l, &st))
        }
    }

    /// Alttexte früherer Versionen, die in gespeicherten Daten stehen können (deutsch -> englisch). Werden nie neu erzeugt,
    /// nur bei der Anzeige zugeordnet; die gespeicherten Dateien bleiben unverändert.
    static let legacyTexts: [String: String] = [
        "Die Sprach-Engine fehlt in diesem Entwicklungsbuild": "The speech engine is missing in this development build"
    ]

    /// Zeigt einen gespeicherten App-eigenen Meldungstext (Fehler, Info, History-Notiz) in der AKTUELLEN Sprache an, egal in
    /// welcher Sprache er entstand: bekannte eigene Texte (auch mit Parametern, verschachtelt) werden zugeordnet und neu
    /// formuliert; alles Unbekannte (Fehlertexte von macOS, App-Namen, Diktat-Inhalte) bleibt Zeichen für Zeichen erhalten.
    /// Niemals auf diktierten Text anwenden, nur auf Meldungen.
    static func display(_ text: String) -> String {
        let idx = index()
        return display(text, idx, depth: 0)
    }

    private static func display(_ text: String, _ idx: (reverse: [String: String], patterns: [Pattern], lang: Language, table: [String: String]),
                                depth: Int) -> String {
        if let key = idx.reverse[text] {
            if let v = idx.table[key] { return v }
            if let legacy = legacyTexts[key] { return idx.lang == .en ? legacy : key }
            return key
        }
        guard depth < 4, text.count < 2000 else { return text }
        let ns = text as NSString
        for p in idx.patterns {
            for (srcLang, re) in p.regex {
                guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges == p.specs.count + 1 else { continue }
                var args: [CVarArg] = []
                var ok = true
                for (i, spec) in p.specs.enumerated() {
                    let raw = ns.substring(with: m.range(at: i + 1))
                    switch spec {
                    case "%@" where p.key == "Port %@ ist von einem anderen Programm belegt":
                        // Alte History-Einträge enthalten die Portnummer ggf. als gruppiertes %d.
                        if let port = parseNumber(raw, srcLang), port.rounded() == port, (1...65535).contains(port) {
                            args.append(String(Int(port)))
                        } else { ok = false }
                    case "%@": args.append(display(raw, idx, depth: depth + 1))
                    case "%d": if let v = parseNumber(raw, srcLang), v == v.rounded(), abs(v) < 1e15 { args.append(Int(v)) } else { ok = false }
                    default: if let v = parseNumber(raw, srcLang) { args.append(v) } else { ok = false }
                    }
                }
                guard ok else { continue }
                return String(format: idx.table[p.key] ?? p.key, locale: locale(idx.lang), arguments: args)
            }
        }
        return text
    }
}
